#!/bin/sh
# Headless re-provision for the auto-sideload daemon: rebuild the minimal SignProbe app with automatic signing so
# Xcode mints a fresh Apple Development certificate + 7-day development profile for Solinear's bundle id.
# Same as the visible signprobe.command, minus the Terminal window / status / term-close. Needs the GUI session
# (login keychain) and a valid Apple ID session in Xcode. $1 = bundle id, $2 = team. Exit 0 on a fresh profile.
# The defaults below are placeholders; pass your own bundle id and 10-character Apple team id.
set -e
BID=${1:-com.solinear.client.YOURTEAMID}
TEAM=${2:-YOURTEAMID}
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
ruby "$HOME/signprobe.rb" "$HOME/signprobe" "$BID" "$TEAM"
cd "$HOME/signprobe"
xcodebuild -project SignProbe.xcodeproj -target SignProbe -configuration Debug -sdk iphoneos \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration SYMROOT="$HOME/signprobe/build" build \
  > "$HOME/signprobe-xcodebuild.log" 2>&1
app="$HOME/signprobe/build/Debug-iphoneos/SignProbe.app"
[ -f "$app/embedded.mobileprovision" ] || { echo "no profile produced (Apple ID session may need a re-login in Xcode)"; exit 1; }
security cms -D -i "$app/embedded.mobileprovision" > /tmp/signprobe-core.plist
echo "reprovisioned; new expiry $(plutil -extract ExpirationDate raw /tmp/signprobe-core.plist 2>/dev/null)"
