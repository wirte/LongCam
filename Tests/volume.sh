#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export LONGCAM_TEST_HOME="$(mktemp -d -t LongCamVolume)"
mount="$LONGCAM_TEST_HOME/Virtual"
mkdir "$mount"
trap 'if mount | grep -Fq "$mount"; then hdiutil detach "$mount" || exit 1; fi; rm -rf "$LONGCAM_TEST_HOME"' EXIT
swiftc -swift-version 5 -target arm64-apple-macosx14.0 Sources/Model.swift Tests/Volume.swift -o "$LONGCAM_TEST_HOME/Test"
hdiutil create -size 128m -volname LongCamVirtualTest -fs HFS+ -type SPARSE "$LONGCAM_TEST_HOME/sample"
hdiutil attach -nobrowse -mountpoint "$mount" "$LONGCAM_TEST_HOME/sample.sparseimage"
"$LONGCAM_TEST_HOME/Test" "$mount" write
hdiutil detach "$mount"
mkdir -p "$mount"
"$LONGCAM_TEST_HOME/Test" "$mount" removed
