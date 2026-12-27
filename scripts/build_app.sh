#!/bin/sh
# Build the sandboxed app into build/. Signed for this Mac only (ad hoc), not for distribution.
set -eu
cd "$(dirname "$0")/.."
swift build -c release --quiet
app="build/Universal Viewer.app"
mkdir -p "$app/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/UniversalViewer" "$app/Contents/MacOS/"
cp App/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - --options runtime --entitlements App/UniversalViewer.entitlements "$app"
codesign --verify --strict "$app"
echo "Built $app"
