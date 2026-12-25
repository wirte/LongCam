#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p Build
swiftc -swift-version 5 -target arm64-apple-macosx14.0 -suppress-warnings -O Sources/{Model,Movie,Camera}.swift Tests/Checks.swift -o Build/Tests
export LONGCAM_TEST_HOME="$PWD/Build/qa-$(uuidgen)"
echo "$LONGCAM_TEST_HOME"
Build/Tests "$@"
