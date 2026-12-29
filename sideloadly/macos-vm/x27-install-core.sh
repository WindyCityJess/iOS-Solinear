#!/bin/sh
# Headless sign + install for the auto-sideload daemon (auto-sideload.sh). Same steps as the visible
# x27-install.command, minus the Terminal window, status files and term-close. Runs in the GUI session (it needs
# the login keychain for codesign). $1 = bundle id, $2 = device filter (e.g. iPad / iPhone).
# Exit: 0 installed, 2 no device matching the filter (out of range), 1 anything else. Isolated signing dir so it
# never collides with a manual install. The default bundle id below is a placeholder; pass your own.
set -e
BID=${1:-com.solinear.client.YOURTEAMID}
FILT=${2:-coredevice.local}
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
W=$HOME/solinear-ios-build
src="$W/dd27/Build/Products/Release-iphoneos/Moonlight.app"
[ -d "$src" ] || { echo "no built app at $src"; exit 1; }

# device must be present first, so we do not sign for nothing when it is out of range
D=$(xcrun devicectl list devices 2>/dev/null | awk -v f="$FILT" '$0 ~ f {for(i=1;i<=NF;i++) if($i ~ /^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$/){print $i; exit}}')
[ -n "$D" ] || { echo "no device matching '$FILT' (out of range)"; exit 2; }
echo "core: $FILT found"

sig="$W/x27-signed-auto"
rm -rf "$sig" && mkdir -p "$sig" && cp -R "$src" "$sig/"
app="$sig/Moonlight.app"

prof=$(ls -t "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"/*.mobileprovision | head -1)
security cms -D -i "$prof" > /tmp/auto-profile.plist
plutil -extract Entitlements xml1 -o /tmp/auto-ent.plist /tmp/auto-profile.plist
want="$(plutil -extract com\\.apple\\.developer\\.team-identifier raw /tmp/auto-ent.plist).$BID"
[ "$(plutil -extract application-identifier raw /tmp/auto-ent.plist)" = "$want" ] || { echo "profile is not for $BID"; exit 1; }
exp=$(plutil -extract ExpirationDate raw /tmp/auto-profile.plist 2>/dev/null || true)
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BID" "$app/Info.plist"
cp "$prof" "$app/embedded.mobileprovision"

ID=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')
[ -n "$ID" ] || { echo "no Apple Development identity in the keychain"; exit 1; }
find "$app" \( -name '*.framework' -o -name '*.dylib' -o -name '*.appex' \) -depth | while read -r f; do
  codesign -f -s "$ID" --timestamp=none "$f"
done
codesign -f -s "$ID" --timestamp=none --entitlements /tmp/auto-ent.plist "$app"
echo "core: signed with $ID"

out=$(xcrun devicectl device install app --device "$D" "$app" 2>&1) || {
  echo "core: install error -> $(echo "$out" | sed -E 's/[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F-]{22}/(id)/g' | grep -iE 'error|fail|denied|locked|timed' | tail -4 | tr '\n' ' ' | cut -c1-300)"
  exit 1
}
echo "installed $(plutil -extract CFBundleVersion raw "$app/Info.plist") to $FILT (profile expires $exp)"
