#!/bin/sh
# Visible job on the Tahoe VM: put new versions of the auto-sideload scripts in place and restart the agent.
# The new files are copied to ~/autosideload-new/ first (scp from the PC). Old versions go to
# ~/autosideload-old/. Writes ~/autosideload-update.status and .log; also removes the three wifisync helper
# files the PC session "Sideloadly" left in the home folder on 12/25.
N=autosideload-update
LOG=$HOME/$N.log
: > "$LOG"
say() { echo "$(date '+%H:%M:%S') $1" | tee -a "$LOG"; }
fail() { say "FAILED: $1"; echo "FAILED $1" > "$HOME/$N.status"; sh "$HOME/bin/term-close-done.sh" 20; exit 1; }
echo RUNNING > "$HOME/$N.status"

NEW=$HOME/autosideload-new
OLD=$HOME/autosideload-old
for f in auto-sideload.sh x27-install-core.sh; do
  [ -f "$NEW/$f" ] || fail "missing $NEW/$f"
  sh -n "$NEW/$f" || fail "syntax error in $f"
done
say "syntax ok"
mkdir -p "$OLD"
for f in auto-sideload.sh x27-install-core.sh; do
  cp -p "$HOME/$f" "$OLD/$f" && cp "$NEW/$f" "$HOME/$f" || fail "copy $f"
  say "$f replaced (old one in $OLD)"
done
rm -f "$HOME/wifisync.py" "$HOME/wifisync_check.sh" "$HOME/wifisync_where.sh"
say "wifisync helper files removed"

P=$HOME/Library/LaunchAgents/com.solinear.autosideload.plist
launchctl bootout "gui/$(id -u)" "$P" 2>>"$LOG"
sleep 2
launchctl bootstrap "gui/$(id -u)" "$P" 2>>"$LOG" || fail "agent did not start"
sleep 50
launchctl list | grep -q com.solinear.autosideload || fail "agent not listed"
say "agent restarted; end of its log:"
tail -4 "$HOME/auto-sideload.log" | tee -a "$LOG"
rm -rf "$NEW"
echo "OK $(date '+%H:%M:%S')" > "$HOME/$N.status"
say "done"
sh "$HOME/bin/term-close-done.sh" 20
