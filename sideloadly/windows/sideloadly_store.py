"""Point Sideloadly's saved Solinear installations at a new .ipa, so its daemon installs that build.

Sideloadly keeps, per device, an "installation" row that refers to one cached .ipa
(%LOCALAPPDATA%\\cache\\sideloadly\\<md5>.ipa, table stored_files). Its daemon re-signs and re-installs that
file when the installation is due (last_updated + refresh_at_hours) and the device is reachable (USB or Wi-Fi).

Found by trial 2026-12-25 (Sideloadly 0.80, undocumented): the daemon never acts on iOS 27.4 ("Installed apps: 0"),
but Sideloadly signs + installs a row's file when the row is queued (enqueued_at + enqueue_token set) and it is
started as `sideloadly.exe --silent --enqueue <token>`.

  status                      print the saved installations (read-only)
  list-json                   the same for scripts
  set-ipa IPA [--force]       swap the cached file for IPA; --force also sets last_updated into the past
  queue-one ID / unqueue ID   set / clear the queue mark of one installation; queue-one prints the token

Exit codes: 0 changed, 3 already on that file, 1 error. The database is backed up before every change.
Used by Sync-SideloadlyIpa.ps1.

Set SOLINEAR_BUNDLE_ID to your signed Solinear bundle id (its suffix is your 10-character Apple team id),
e.g. com.solinear.client.ABCDE12345. The default below is a placeholder and will match no installation.
"""
import argparse
import datetime
import hashlib
import json
import os
import shutil
import sqlite3
import sys

LOCAL = os.environ["LOCALAPPDATA"]
DB = os.path.join(LOCAL, "Sideloadly", "installations.db")
CACHE = os.path.join(LOCAL, "cache", "sideloadly")
BUNDLE = os.environ.get("SOLINEAR_BUNDLE_ID", "com.solinear.client.YOURTEAMID")
KEEP_BACKUPS = 5


def go_time(dt):
    """Same text form Sideloadly (Go) writes: 2026-12-23 13:10:00.0506499-06:00."""
    off = dt.strftime("%z")
    return dt.strftime("%Y-%m-%d %H:%M:%S.%f") + "0" + off[:3] + ":" + off[3:]


def rows(con):
    return con.execute(
        "select i.id, i.device_udid, d.name, i.ipa_id, i.last_updated, i.refresh_at_hours, i.last_error, "
        "i.failures_count, s.stored_name, s.nickname, s.size, s.hash "
        "from installations i join stored_files s on s.id = i.ipa_id left join devices d on d.udid = i.device_udid "
        "where i.final_bundle_id = ? and i.deleted_at is null",
        (BUNDLE,),
    ).fetchall()


def cmd_status(con, _args):
    for r in rows(con):
        print(
            f"installation {r[0]}: device '{r[2]}' ...{r[1][-6:]}, file {r[9]} ({r[8]}, {r[10]} bytes), "
            f"last installed {r[4]}, refresh after {r[5]} h, failures {r[7]} {r[6]}"
        )
    return 0


def cmd_set_ipa(con, args):
    data = open(args.ipa, "rb").read()
    md5 = hashlib.md5(data).hexdigest()
    found = rows(con)
    if not found:
        print(f"no saved Sideloadly installation for {BUNDLE}; install once from the Sideloadly window first")
        return 1
    file_ids = sorted({r[3] for r in found})
    for r in found:  # the layout this tool assumes: file name = md5 of the file, hash column = raw md5
        if r[11] != bytes.fromhex(os.path.splitext(r[8])[0]):
            print("stored_files layout is not what this tool expects (hash != name); nothing changed")
            return 1
    if all(r[8] == md5 + ".ipa" for r in found):
        print(f"already on {md5}.ipa")
        return 3

    os.makedirs(args.backups, exist_ok=True)
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    bak = sqlite3.connect(os.path.join(args.backups, f"installations-{stamp}.db"))
    con.backup(bak)
    bak.close()
    old = sorted(f for f in os.listdir(args.backups) if f.startswith("installations-"))
    for f in old[:-KEEP_BACKUPS]:
        os.remove(os.path.join(args.backups, f))

    target = os.path.join(CACHE, md5 + ".ipa")
    if not os.path.exists(target):
        shutil.copyfile(args.ipa, target)

    now = datetime.datetime.now().astimezone()
    with con:
        for fid in file_ids:
            con.execute(
                "update stored_files set stored_name = ?, nickname = ?, size = ?, hash = ?, updated_at = ? where id = ?",
                (md5 + ".ipa", os.path.basename(args.ipa), len(data), bytes.fromhex(md5), go_time(now), fid),
            )
        if args.force:
            for r in found:
                due = now - datetime.timedelta(hours=(r[5] or 96) + 1)
                con.execute(
                    "update installations set last_updated = ?, last_error = '', failures_count = 0 where id = ?",
                    (go_time(due), r[0]),
                )

    # cached files this tool added earlier and that nothing refers to any more
    ledger = os.path.join(args.backups, "added-files.json")
    added = json.load(open(ledger)) if os.path.exists(ledger) else []
    in_use = {r[0] for r in con.execute("select stored_name from stored_files")}
    for name in list(added):
        if name not in in_use:
            try:
                os.remove(os.path.join(CACHE, name))
            except OSError:
                pass
            added.remove(name)
    if md5 + ".ipa" not in added:
        added.append(md5 + ".ipa")
    json.dump(added, open(ledger, "w"))

    print(f"Sideloadly now holds {os.path.basename(args.ipa)} ({md5}) for {len(found)} device(s)"
          + ("; marked due now" if args.force else ""))
    return 0


def cmd_enqueue(con, args):
    """Mark the installation(s) for the given device(s) as queued, the way Sideloadly's daemon does before it
    starts `sideloadly.exe --silent --enqueue`. Prints the ids it queued."""
    import uuid

    now = go_time(datetime.datetime.now().astimezone())
    ids = [r[0] for r in rows(con) if r[1] in args.udid]
    with con:
        for i in ids:
            con.execute("update installations set enqueued_at = ?, enqueue_token = ? where id = ?",
                        (now, str(uuid.uuid4()), i))
    print("queued installation ids:", ids)
    return 0 if ids else 1


def go_epoch(text):
    """Seconds since 1970 for a time Sideloadly wrote ('2026-12-25 13:58:46.4076732-06:00'); 0 if unset."""
    import re

    m = re.match(r"(\d{4}-\d\d-\d\d)[ T](\d\d:\d\d:\d\d)(?:\.(\d+))?\s*(Z|[+-]\d\d:\d\d)?", text or "")
    if not m or m.group(1).startswith("0001"):
        return 0
    frac = (m.group(3) or "0")[:6].ljust(6, "0")
    off = "+00:00" if m.group(4) in (None, "Z") else m.group(4)
    return int(datetime.datetime.fromisoformat(f"{m.group(1)}T{m.group(2)}.{frac}{off}").timestamp())


def cmd_list_json(con, _args):
    """Machine-readable installations for Sync-SideloadlyIpa.ps1."""
    print(json.dumps([
        {"id": r[0], "udid": r[1], "device": r[2], "md5": os.path.splitext(r[8])[0], "file": r[9],
         "last_updated": go_epoch(r[4]), "refresh_hours": r[5] or 96, "failures": r[7] or 0, "last_error": r[6] or ""}
        for r in rows(con)
    ]))
    return 0


def cmd_queue_one(con, args):
    """Queue one installation id; prints the token to hand to `sideloadly.exe --silent --enqueue <token>`."""
    import uuid

    token = str(uuid.uuid4())
    with con:
        n = con.execute("update installations set enqueued_at = ?, enqueue_token = ? where id = ?",
                        (go_time(datetime.datetime.now().astimezone()), token, args.id)).rowcount
    print(token)
    return 0 if n else 1


def cmd_unqueue(con, args):
    """Clear a queue mark that Sideloadly did not pick up (after a failed or timed-out run)."""
    with con:
        con.execute("update installations set enqueued_at = '0001-01-01 00:00:00+00:00', enqueue_token = '' "
                    "where id = ?", (args.id,))
    return 0


def cmd_enqueued(con, _args):
    for r in con.execute("select id, device_udid, enqueued_at, enqueue_token, last_updated, last_error, "
                         "failures_count from installations where deleted_at is null"):
        print(f"installation {r[0]} ...{r[1][-6:]}: enqueued_at={r[2]} token={'set' if r[3] else 'none'} "
              f"last_updated={r[4]} failures={r[6]} {r[5]}")
    return 0


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("status")
    sub.add_parser("enqueued")
    sub.add_parser("list-json")
    for name in ("queue-one", "unqueue"):
        q = sub.add_parser(name)
        q.add_argument("id", type=int)
    e = sub.add_parser("enqueue")
    e.add_argument("udid", nargs="+")
    s = sub.add_parser("set-ipa")
    s.add_argument("ipa")
    s.add_argument("--force", action="store_true")
    s.add_argument("--backups", required=True)
    args = ap.parse_args()
    con = sqlite3.connect(DB, timeout=20)
    try:
        return {"status": cmd_status, "set-ipa": cmd_set_ipa, "enqueue": cmd_enqueue,
                "enqueued": cmd_enqueued, "list-json": cmd_list_json, "queue-one": cmd_queue_one,
                "unqueue": cmd_unqueue}[args.cmd](con, args)
    finally:
        con.close()


if __name__ == "__main__":
    sys.exit(main())
