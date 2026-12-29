#!/bin/sh
# Auto-sideload daemon for the macOS build VM. Runs in the GUI session as a LaunchAgent
# (com.solinear.autosideload), so codesign/devicectl have the login keychain and the Apple ID session.
# Every loop it:
#   1. keeps the free-team signing profile fresh (re-provisions ~every 6 days, before the 7-day limit), and
#   2. installs the latest finished Solinear build to each device (iPad, iPhone) the moment it is in range and
#      not already on that build.
# It never reinstalls the same build to the same device (per-device state), and it signs only when a device is
# actually reachable. Log: ~/auto-sideload.log   State: ~/.auto-sideload-state, ~/.auto-reprovision-epoch
#
# Set SOLINEAR_BUNDLE_ID / SOLINEAR_TEAM_ID (your signed bundle id and 10-character Apple team id) in the
# LaunchAgent's environment, or edit the defaults below. The placeholders will match no profile.
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
W=$HOME/solinear-ios-build
APP="$W/dd27/Build/Products/Release-iphoneos/Moonlight.app"
BID=${SOLINEAR_BUNDLE_ID:-com.solinear.client.YOURTEAMID}
TEAM=${SOLINEAR_TEAM_ID:-YOURTEAMID}
DEVICES="iPad iPhone"
LOG=$HOME/auto-sideload.log
STATE=$HOME/.auto-sideload-state
REPROV=$HOME/.auto-reprovision-epoch
SLEEP=45
REPROV_EVERY=518400   # 6 days
PC_GRACE=1800         # seconds the PC gets to install a new build before this VM does

log()    { echo "$(date '+%m-%d %H:%M:%S') $1" >> "$LOG"; }
notify() { osascript -e "display notification \"$2\" with title \"$1\"" >/dev/null 2>&1; }
builtver() { /usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$APP/Info.plist" 2>/dev/null; }
devid()  { xcrun devicectl list devices 2>/dev/null | awk -v f="$1" '$0 ~ f {for(i=1;i<=NF;i++) if($i ~ /^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$/){print $i; exit}}'; }
instver(){ xcrun devicectl device info apps --device "$1" 2>/dev/null | awk -v b="$BID" '$0 ~ b {print $NF}'; }
state_get() { grep "^$1 " "$STATE" 2>/dev/null | awk '{print $2}'; }
state_set() { touch "$STATE"; grep -v "^$1 " "$STATE" > "$STATE.tmp" 2>/dev/null; echo "$1 $2" >> "$STATE.tmp"; mv "$STATE.tmp" "$STATE"; }

reprovision_if_due() {
  now=$(date +%s)
  last=$(cat "$REPROV" 2>/dev/null || echo 0)
  [ $((now - last)) -gt $REPROV_EVERY ] || return 0
  log "signing profile refresh due -> reprovisioning"
  if sh "$HOME/signprobe-core.sh" "$BID" "$TEAM" >> "$LOG" 2>&1; then
    date +%s > "$REPROV"
    log "reprovision ok"
    notify "Solinear auto-sideload" "Signing profile renewed for the week"
  else
    # retry in ~1 h instead of waiting the full 6 days
    echo $((now - REPROV_EVERY + 3600)) > "$REPROV"
    log "reprovision failed (Apple ID session?); will retry in ~1h"
  fi
}

install_latest() {
  grep -q '^REBUILD OK' "$HOME/x27-rebuild-local.status" 2>/dev/null || return 0   # no finished build
  [ -d "$APP" ] || return 0
  # a rebuild in progress rewrites the app while the status still says OK from the last build: wait for it
  [ "$APP/Info.plist" -nt "$HOME/x27-rebuild-local.status" ] && return 0
  want=$(builtver)
  case "$want" in ''|*[!0-9.]*) return 0;; esac          # Info.plist unreadable (half-written)
  # The PC (Sideloadly, task "Sideloadly Solinear Sync") installs new builds first. This VM is the fallback:
  # it installs only when a device still lacks the build PC_GRACE seconds after the build finished.
  age=$(( $(date +%s) - $(stat -f %m "$HOME/x27-rebuild-local.status") ))
  for d in $DEVICES; do
    id=$(devid "$d"); [ -n "$id" ] || continue          # out of range
    [ "$(state_get "$d")" = "$want" ] && continue        # already on this build
    if [ "$(instver "$id")" = "$want" ]; then            # the PC (or a manual install) already did it
      state_set "$d" "$want"; log "$d: already on build $want (installed elsewhere)"; continue
    fi
    [ "$age" -ge "$PC_GRACE" ] || continue               # give the PC its turn
    log "$d in range (has ${d}=$(instver "$id" 2>/dev/null), built=$want) -> installing (PC did not within $((PC_GRACE / 60)) min)"
    if sh "$HOME/x27-install-core.sh" "$BID" "$d" >> "$LOG" 2>&1; then
      state_set "$d" "$want"
      log "$d: build $want installed"
      notify "Solinear auto-sideload" "$d updated to build $want"
    elif [ "$(instver "$id")" = "$want" ]; then          # devicectl reported an error but the app is there
      state_set "$d" "$want"
      log "$d: build $want installed (devicectl reported an error afterwards)"
      notify "Solinear auto-sideload" "$d updated to build $want"
    else
      log "$d: install failed (locked or busy?); will retry"
    fi
  done
}

log "auto-sideload started (pid $$)"
while true; do
  reprovision_if_due
  install_latest
  sleep $SLEEP
done
