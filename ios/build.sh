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
(cd "$repo/app/helper" && gomobile init && \
  gomobile bind -target=ios,iossimulator -iosversion=15.0 -trimpath -ldflags='-s -w' -o "$work/Mobile.xcframework" ./mobile)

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
mkdir -p Solinear
cp "$here"/Solinear/* Solinear/
rm -rf Solinear/Mobile.xcframework
cp -R "$work/Mobile.xcframework" Solinear/
ruby "$here/project.rb" "$ml"

# 3. Build: the simulator first (quick, catches compile errors), then the phone build without signing
common="-project Moonlight.xcodeproj -scheme Solinear -configuration Release -skipPackagePluginValidation -skipMacroValidation CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="
xcodebuild $common -sdk iphonesimulator -derivedDataPath "$work/dd-sim" -destination 'generic/platform=iOS Simulator' build
xcodebuild $common -sdk iphoneos -derivedDataPath "$work/dd" -destination 'generic/platform=iOS' build

# 4. An unsigned .ipa
app=$(find "$work/dd/Build/Products/Release-iphoneos" -maxdepth 1 -name '*.app' | head -1)
rm -rf "$work/Payload" "$work/Solinear-unsigned.ipa"
mkdir "$work/Payload"
cp -R "$app" "$work/Payload/"
(cd "$work" && zip -q -r -y Solinear-unsigned.ipa Payload)
sim=$(find "$work/dd-sim/Build/Products/Release-iphonesimulator" -maxdepth 1 -name '*.app' | head -1)
(cd "$(dirname "$sim")" && zip -q -r -y "$work/Solinear-simulator.zip" "$(basename "$sim")")
echo "Built $work/Solinear-unsigned.ipa"
