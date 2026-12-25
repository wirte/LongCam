#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
src="${1:-Build/LongCam.app}"
out="${2:-Build/LongCam.dmg}"
codesign --verify --strict "$src"
stage="$(mktemp -d -t LongCamPackaging)"
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/mount"
ditto --noextattr --norsrc "$src" "$stage/mount/LongCam.app"
ln -s /Applications "$stage/mount/Applications"
hdiutil create -quiet -fs HFS+ -format UDZO -volname "LongCam" -srcfolder "$stage/mount" "$out"
hdiutil verify "$out"
