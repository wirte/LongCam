#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
# Build outside cloud-managed folders, which can add Finder metadata before signing.
TEMPBUILD="$(mktemp -d -t LongCamBuild)"
trap 'rm -rf "$TEMPBUILD"' EXIT
APP="$TEMPBUILD/LongCam.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" Build
cp -X Resources/Info.plist "$APP/Contents/"
cp -X Resources/LongCam.icns "$APP/Contents/Resources/"
swiftc -target arm64-apple-macosx14.0 -swift-version 5 -O -module-name LongCam Sources/*.swift -o "$APP/Contents/MacOS/LongCam"
codesign --force --sign - --identifier local.longcam.recorder "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
OUT="${LONGCAM_OUTPUT:-$PWD/Build}"
mkdir -p "$OUT"
ditto --noextattr --norsrc "$APP" "$OUT/LongCam.app"
codesign --verify --strict --verbose=2 "$OUT/LongCam.app"
echo "$OUT/LongCam.app"
