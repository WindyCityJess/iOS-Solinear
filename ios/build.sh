#!/bin/sh
# Builds Solinear for iOS on a Mac (Xcode, Go, Python 3, the xcodeproj gem): sh ios/build.sh [work dir]
# Result: <work dir>/Solinear-unsigned.ipa (sign it to install: see ios/README.md) and a simulator build.
set -e
here=$(cd "$(dirname "$0")" && pwd)
repo=$(dirname "$here")
work=${1:-"$repo/_ios-build"}
mkdir -p "$work"
work=$(cd "$work" && pwd)

MOONLIGHT_COMMIT=58c88dcf0293e0d0859583ea35c6a8afa3223770   # moonlight-ios master, 2026-12-19
MOBILE_VERSION=v0.0.0-20261117202452-47699113848a            # golang.org/x/mobile, as in app/helper/go.mod

# 1. The network library (app/helper/mobile) for phones and the simulator
export GOBIN="$work/gobin"
export PATH="$GOBIN:$PATH"
go install "golang.org/x/mobile/cmd/gomobile@$MOBILE_VERSION" "golang.org/x/mobile/cmd/gobind@$MOBILE_VERSION"
# A Go library has no build info, so Tailscale would report its version as "<version>-ERR-BuildInfo" (seen in the
# Tailscale admin console). Stamp the version from go.mod instead.
ts_version=$(cd "$repo/app/helper" && go list -m -f '{{.Version}}' tailscale.com | sed 's/^v//')
[ -n "$ts_version" ] || { echo "could not read the tailscale.com version from go.mod" >&2; exit 1; }
(cd "$repo/app/helper" && gomobile init && \
  gomobile bind -target=ios,iossimulator -iosversion=15.0 -trimpath \
    -ldflags="-s -w -X tailscale.com/version.longStamp=$ts_version -X tailscale.com/version.shortStamp=$ts_version" \
    -o "$work/Mobile.xcframework" ./mobile)

# 2. Moonlight at the commit the patch was made on, its prebuilt libraries, our patch and sources
ml="$work/moonlight-ios"
if [ ! -d "$ml/.git" ]; then
  git clone --recurse-submodules https://github.com/moonlight-stream/moonlight-ios "$ml"
fi
cd "$ml"
git fetch -q origin
git checkout -q -f "$MOONLIGHT_COMMIT"
git clean -q -fd -e libs
git submodule update -q --init --recursive
[ -d libs ] || python3 setup-deps.py
git apply "$here/moonlight-ios.patch"
# Screenshot in the stream menu saves to Photos (add only, never read)
/usr/libexec/PlistBuddy -c "Add :NSPhotoLibraryAddUsageDescription string 'Solinear saves the screenshots you take of a stream to your photos.'" Limelight/Limelight-Info.plist
# Background audio mode: keep the stream's host audio (and so the connection) alive while the app is
# backgrounded, beyond iOS's ~30 s suspend. Pairs with the Playback audio session kept active in
# Connection.m. Note: UIBackgroundModes=audio is reviewed by the App Store and costs battery.
/usr/libexec/PlistBuddy -c "Add :UIBackgroundModes array" -c "Add :UIBackgroundModes:0 string audio" Limelight/Limelight-Info.plist
mkdir -p Solinear
cp -R "$here"/Solinear/* Solinear/
# Solinear's app icon in place of Moonlight's
rm -rf Limelight/Images.xcassets/AppIcon.appiconset
cp -R "$here/AppIcon.appiconset" Limelight/Images.xcassets/
rm -rf Solinear/Mobile.xcframework
cp -R "$work/Mobile.xcframework" Solinear/
ruby "$here/project.rb" "$ml"

# 3. Build: the simulator first (quick, catches compile errors), then the phone build without signing.
#    No -sdk: it would also build SwiftTerm's build-time tool for the phone instead of this Mac.
common="-project Moonlight.xcodeproj -scheme Solinear -configuration Release -skipPackagePluginValidation -skipMacroValidation CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="
build() { # build <log name> <derived data> <destination>: the full log goes to a file, errors to the screen
  if ! xcodebuild $common -derivedDataPath "$2" -destination "$3" build > "$work/$1.log" 2>&1; then
    grep -E "error:|error :|Undefined symbol|ld: |BUILD FAILED" "$work/$1.log" | sort -u | head -150
    tail -30 "$work/$1.log"
    exit 1
  fi
  grep -E "BUILD SUCCEEDED" "$work/$1.log"
}
build xcodebuild-sim "$work/dd-sim" 'generic/platform=iOS Simulator'
build xcodebuild-ios "$work/dd" 'generic/platform=iOS'

# 4. An unsigned .ipa
app=$(find "$work/dd/Build/Products/Release-iphoneos" -maxdepth 1 -name '*.app' | head -1)
rm -rf "$work/Payload" "$work/Solinear-unsigned.ipa"
mkdir "$work/Payload"
cp -R "$app" "$work/Payload/"
(cd "$work" && zip -q -r -y Solinear-unsigned.ipa Payload)
sim=$(find "$work/dd-sim/Build/Products/Release-iphonesimulator" -maxdepth 1 -name '*.app' | head -1)
(cd "$(dirname "$sim")" && zip -q -r -y "$work/Solinear-simulator.zip" "$(basename "$sim")")
echo "Built $work/Solinear-unsigned.ipa"
