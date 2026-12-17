# How work is done in this repo

These rules apply to every agent and every person. The gate and CI enforce them;
this file explains them. Roles: the **planner** writes the plan, the **builder**
changes the code, the **reviewer** reads the change and the gate report, the
**judge** gives pass or no pass on risky work.

## 1. Start with the tier

Before changing anything, and again before you hand off, run:

    python -I .agents/pipeline/gate.py tier

It prints the tier (small, normal or risky), the changed files, the features
touched and whether the change may merge on its own.

Untracked files do not count: `git add` a new file before you run it.

## 2. Follow the lane for the tier

- **small**: the builder makes the edit and runs `gate.py fast`.
- **normal**: the planner writes a short plan, the builder builds it, then runs
  `gate.py full`. The reviewer reads the change and the gate report.
- **risky**: everything in normal, plus the builder adds new tests for the
  change, a judge gives pass or no pass, and a human merges. Never auto-merge.

Features marked "needs a manual retest" in the report must be retested by hand
before merge, and the retest noted in the hand-off.

## 3. When the gate fails

- A skipped, missing or timed-out check is a fail, never a pass.
- Fix and rerun at most twice. If it still fails, go back and plan again once.
  If it fails after that, stop and ask the owner.
- Never weaken a check, a rule's `allow` list or `pipeline.json` to get green. No
  disabling tests, no raising timeouts, no narrowing paths, no ignore comments.
  If a check is wrong, say so and ask the owner.

## 4. When work is sent back

Every time work is sent back, by a gate, a reviewer, a tester or the owner:

1. Log it: `python -I .agents/pipeline/gate.py log "what was wrong" --source reviewer`
2. Turn it into a lint rule, type or test whose error message says the fix, and
   add it to a gate check. A pattern rule goes in `.agents/pipeline/rules.json`
   (checked by `gate.py rules`). Then fill in `rule` for that entry in
   `.agents/corrections.jsonl`.
3. Clean up the old instances the new rule finds.

`gate.py log --list` shows entries that still have no rule. Only a lesson that
truly needs judgment, and cannot be checked by a tool, gets a line in this file.

## Project notes

- Base branch is `rust-rewrite`. Each agent works in its own git worktree.
- Local gate builds go to `build_dir` in `pipeline.json`: cargo to `E:\solinear-build\target-<worktree folder>`, Go's cache to `E:\solinear-build\gocache` (CI keeps the defaults). A new worktree's first Rust check is a cold build (a few minutes). Only `app/src-tauri/target/win-stage`, the helper Tauri bundles, is built inside the tree.
- Go is found on PATH, else in `~/go-sdk/go/bin`.
- Rust formatting is not checked: the code was never run through rustfmt. Do not reformat files you touch.
- `rules.json` `allow` lists and the clippy `-A` flags in `pipeline.json` are existing debt. Remove an entry when you fix it; never add one.
- `solinear/` (the old Python app) is never changed. See `app/CONTRACT.md` for the host API; a new endpoint goes there in the same change.
