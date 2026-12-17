#!/usr/bin/env python3
"""Agent pipeline gate: tier a change, run its checks, log corrections.

Usage (from anywhere inside the project's git repo):
  python -I .agents/pipeline/gate.py tier [--base REF] [--config FILE]
  python -I .agents/pipeline/gate.py fast [--all] [--base REF] [--config FILE]
  python -I .agents/pipeline/gate.py full [--all] [--base REF] [--config FILE]
  python -I .agents/pipeline/gate.py rules
  python -I .agents/pipeline/gate.py log "what was wrong" [--source gate|reviewer|tester|owner]
  python -I .agents/pipeline/gate.py log --list
"""
import argparse
import datetime
import json
import os
import re
import signal
import subprocess
import sys
import time
from pathlib import Path

OUT_DIR = ".agents/out"
CONFIG = ".agents/pipeline/pipeline.json"
CORRECTIONS = ".agents/corrections.jsonl"
RULES = ".agents/pipeline/rules.json"


class GateError(Exception):
    pass


def git(root, *args):
    try:
        p = subprocess.run(["git", "-c", "core.quotepath=off", *args], cwd=root,
                           capture_output=True, encoding="utf-8", errors="replace")
    except OSError as e:
        raise GateError(f"cannot run git: {e}")
    if p.returncode != 0:
        raise GateError(f"git {' '.join(args)} failed: {p.stderr.strip()}")
    return p.stdout


def repo_root():
    return Path(git(Path.cwd(), "rev-parse", "--show-toplevel").strip())


def load_config(root, path):
    path = Path(path) if path else root / CONFIG
    try:
        return json.loads(path.read_text(encoding="utf-8-sig"))
    except FileNotFoundError:
        raise GateError(f"config not found: {path}")
    except json.JSONDecodeError as e:
        raise GateError(f"config {path} is not valid JSON: {e}")


def glob_re(pattern):
    # fnmatch lets "*" cross "/", and glob.translate / PurePath.full_match need 3.13+.
    out, i = "", 0
    while i < len(pattern):
        if pattern.startswith("**/", i):
            out, i = out + "(?:.*/)?", i + 3
        elif pattern.startswith("**", i):
            out, i = out + ".*", i + 2
        elif pattern[i] == "*":
            out, i = out + "[^/]*", i + 1
        elif pattern[i] == "?":
            out, i = out + "[^/]", i + 1
        else:
            out, i = out + re.escape(pattern[i]), i + 1
    return re.compile(out, re.S)


def matches(path, patterns):
    return any(glob_re(p).fullmatch(path) for p in patterns)


def changed_files(root, base):
    mb = git(root, "merge-base", base, "HEAD").strip()
    if not mb:
        raise GateError(f"no merge-base between {base} and HEAD")
    # --no-renames so a file moved out of a risky path still reports its old path.
    names = git(root, "diff", "--name-only", "--no-renames", "-z", mb).split("\0")
    # Untracked files are not part of the change (the owner keeps untracked folders, e.g. docs/site): git add a new file to count it.
    # The gate's own reports and the corrections log are bookkeeping, not part of the change.
    return sorted({n for n in names if n and n != CORRECTIONS
                   and not n.startswith(OUT_DIR + "/")})


def tier_info(root, cfg, base):
    files = changed_files(root, base or cfg.get("base", "origin/main"))
    t = cfg.get("tiers", {})
    risky_hits = [f for f in files if matches(f, cfg.get("risky_paths", []))]
    if risky_hits or len(files) > t.get("normal_max_files", 5):
        tier = "risky"
    elif len(files) <= t.get("small_max_files", 1):
        tier = "small"
    else:
        tier = "normal"
    features = [{"id": f["id"], "name": f.get("name", ""), "proof": f.get("proof", "manual")}
                for f in cfg.get("features", [])
                if any(matches(x, f.get("paths", [])) for x in files)]
    auto = tier != "risky" and cfg.get("auto_merge", {}).get(tier) is True
    return {"tier": tier, "files": files, "risky_hits": risky_hits,
            "features": features, "merge": "auto" if auto else "human"}


def kill_tree(p):
    if os.name == "nt":
        subprocess.run(["taskkill", "/F", "/T", "/PID", str(p.pid)], capture_output=True)
    else:
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass


def build_env(root, cfg):
    # The system drive is small: local builds go to build_dir. CI keeps the defaults its caches expect.
    env = dict(os.environ)
    d = cfg.get("build_dir")
    if d and not env.get("CI"):
        if not Path(d).is_dir():
            raise GateError(f"build_dir {d} does not exist: create it or change build_dir in {CONFIG}")
        env.setdefault("CARGO_TARGET_DIR", str(Path(d) / f"target-{root.name}"))
        env.setdefault("GOCACHE", str(Path(d) / "gocache"))
        env.setdefault("GOTMPDIR", d)  # go test links its binaries here, not in %TEMP%
    return env


def run_check(root, check, log_path, env):
    timeout = check.get("timeout_sec", 600)
    start = time.monotonic()
    group = ({"creationflags": subprocess.CREATE_NEW_PROCESS_GROUP} if os.name == "nt"
             else {"start_new_session": True})
    with open(log_path, "w", encoding="utf-8") as log:
        log.write(f"$ {check['run']}\n(cwd: {check.get('cwd', '.')})\n\n")
        log.flush()
        try:
            p = subprocess.Popen(check["run"], shell=True, cwd=root / check.get("cwd", "."),
                                 stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT, env=env,
                                 **group)
        except OSError as e:
            log.write(f"could not start: {e}\n")
            return "FAIL", f"could not start: {e}", 0.0
        try:
            code = p.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            kill_tree(p)
            p.wait()
            log.write(f"\ntimed out after {timeout}s\n")
            return "FAIL", f"timed out after {timeout}s", time.monotonic() - start
    secs = time.monotonic() - start
    # A missing tool makes the shell exit non-zero (sh 127, cmd.exe 1); the log has its message.
    return ("PASS" if code == 0 else "FAIL"), f"exit {code}", secs


def run_gate(root, cfg, gate, run_all, base):
    gates = cfg.get("gates", {})
    info = tier_info(root, cfg, base)
    env = build_env(root, cfg)
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f")
    out = root / OUT_DIR / "gate" / stamp
    out.mkdir(parents=True)
    ignore = root / OUT_DIR / ".gitignore"
    if not ignore.exists():
        ignore.write_text("*\n", encoding="utf-8")

    results = []
    if not gates.get(gate):
        print(f"FAIL  gate not configured: gates.{gate} has no checks")
        ok = False
    else:
        checks = gates.get("fast", []) + (gates.get("full", []) if gate == "full" else [])
        for n, check in enumerate(checks, 1):
            name = check.get("name", f"check {n}")
            # A check for a part that is not in this branch yet (e.g. client/) is skipped, even with --all.
            if check.get("if_exists") and not (root / check["if_exists"]).exists():
                status, detail, secs, log = "N/A", f"no {check['if_exists']}", 0.0, None
            elif not run_all and not any(matches(f, check.get("paths", ["**"])) for f in info["files"]):
                status, detail, secs, log = "N/A", "not applicable", 0.0, None
            else:
                log = f"{n:02d}-{re.sub(r'[^A-Za-z0-9._-]+', '_', name)}.log"
                status, detail, secs = run_check(root, check, out / log, env)
            results.append({"name": name, "status": status, "detail": detail,
                            "seconds": round(secs, 1), "log": log})
            print(f"{status:<5} {name}: {detail}" + (f" ({secs:.1f}s)" if log else ""))
        ok = all(r["status"] != "FAIL" for r in results)
    # A feature is proven only by a check that passed in this run; anything else is a manual retest.
    passed = {r["name"] for r in results if r["status"] == "PASS"}
    for f in info["features"]:
        f["proven"] = f["proof"] in passed

    report = {"gate": gate, "result": "PASS" if ok else "FAIL",
              "configured": bool(gates.get(gate)), **info, "checks": results}
    (out / "report.json").write_text(json.dumps(report, indent=2), encoding="utf-8")
    (out / "report.md").write_text(render_md(report), encoding="utf-8")
    print(f"{report['result']}  {gate} gate; report: {out / 'report.md'}")
    return 0 if ok else 1


def render_md(r):
    lines = [f"# {r['gate']} gate: {r['result']}", "",
             f"Tier: **{r['tier']}** ({len(r['files'])} files changed), merge: {r['merge']}", ""]
    if not r["configured"]:
        lines += [f"**gate not configured**: gates.{r['gate']} has no checks.", ""]
    if r["risky_hits"]:
        lines += ["Risky paths touched: " + ", ".join(r["risky_hits"]), ""]
    if r["checks"]:
        lines += ["| Check | Result | Detail | Log |", "|---|---|---|---|"]
        lines += [f"| {c['name']} | {c['status']} | {c['detail']} | {c['log'] or ''} |"
                  for c in r["checks"]]
        lines.append("")
    if r["features"]:
        lines.append("Affected features:")
        for f in r["features"]:
            note = f"proven by {f['proof']}" if f["proven"] else "needs a manual retest"
            lines.append(f"- {f['id']} {f['name']}: {note}")
        lines.append("")
    return "\n".join(lines)


def cmd_rules(root):
    """Project rules: a regex per past correction. Existing instances sit in `allow` as debt."""
    path = root / RULES
    try:
        rules = json.loads(path.read_text(encoding="utf-8-sig"))["rules"]
    except FileNotFoundError:
        raise GateError(f"rules not found: {path}")
    except (json.JSONDecodeError, KeyError, TypeError) as e:
        raise GateError(f"rules file {path} is not valid: {e!r}")
    files = [n for n in (git(root, "ls-files", "-z") +
                         git(root, "ls-files", "--others", "--exclude-standard", "-z")).split("\0")
             if n and not n.endswith("/")]
    bad = 0
    for rule in rules:
        rx, allow, used = re.compile(rule["pattern"]), set(rule.get("allow", [])), set()
        for f in files:
            if not matches(f, rule["files"]) or not (root / f).is_file():
                continue
            for n, line in enumerate((root / f).read_text(encoding="utf-8", errors="replace").splitlines(), 1):
                if rx.search(line):
                    key = f"{f}: {line.strip()}"
                    if key in allow:
                        used.add(key)
                    else:
                        bad += 1
                        print(f"{f}:{n}: [{rule['id']}] {rule['message']}")
        # A fixed instance must leave the allow list, so the list only ever shrinks.
        for key in sorted(allow - used):
            bad += 1
            print(f"{RULES}: [{rule['id']}] allow entry matches nothing now, remove it: {key}")
    print(f"{'FAIL' if bad else 'PASS'}  rules: {len(rules)} rules, {bad} findings")
    return 1 if bad else 0


def cmd_log(root, text, source, list_only):
    path = root / CORRECTIONS
    if list_only:
        if path.exists():
            for line in path.read_text(encoding="utf-8").splitlines():
                if line.strip() and json.loads(line).get("rule") is None:
                    print(line)
        return 0
    if not text:
        raise GateError('log needs the text: gate.py log "what was wrong"')
    path.parent.mkdir(parents=True, exist_ok=True)
    entry = {"date": datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
             "source": source, "text": text, "rule": None}
    with open(path, "a", encoding="utf-8") as f:
        f.write(json.dumps(entry, ensure_ascii=False) + "\n")
    print(f"logged to {path}")
    return 0


def main(argv=None):
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--config", help=f"config file (default: <repo>/{CONFIG})")
    common.add_argument("--base", help="base ref (default: config base)")
    ap = argparse.ArgumentParser(description="Agent pipeline gate.")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("tier", parents=[common], help="print the tier of the current change as JSON")
    for g in ("fast", "full"):
        p = sub.add_parser(g, parents=[common], help=f"run the {g} gate")
        p.add_argument("--all", action="store_true", help="run every check, ignoring paths")
    sub.add_parser("rules", help="check the project rules in rules.json")
    p = sub.add_parser("log", help="record work that was sent back")
    p.add_argument("text", nargs="?")
    p.add_argument("--source", choices=["gate", "reviewer", "tester", "owner"], default="owner")
    p.add_argument("--list", action="store_true", help="list entries with no rule yet")
    args = ap.parse_args(argv)

    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    try:
        root = repo_root()
        if args.cmd == "log":
            return cmd_log(root, args.text, args.source, args.list)
        if args.cmd == "rules":
            return cmd_rules(root)
        cfg = load_config(root, args.config)
        if args.cmd == "tier":
            print(json.dumps(tier_info(root, cfg, args.base), indent=2))
            return 0
        return run_gate(root, cfg, args.cmd, args.all, args.base)
    except GateError as e:
        print(f"gate: {e}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
