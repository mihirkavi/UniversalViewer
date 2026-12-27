#!/bin/sh
# Build the sandboxed app into build/. Signed for this Mac only (ad hoc), not for distribution.
set -eu
cd "$(dirname "$0")/.."
swift build -c release --quiet
app="build/Universal Viewer.app"
mkdir -p "$app/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/UniversalViewer" "$app/Contents/MacOS/"
mkdir -p "$app/Contents/Helpers"
cp "$(swift build -c release --show-bin-path)/uview" "$app/Contents/Helpers/"
codesign --force --sign - --options runtime "$app/Contents/Helpers/uview"
cp App/Info.plist "$app/Contents/Info.plist"
mkdir -p "$app/Contents/Resources"
cp App/AppIcon.icns "$app/Contents/Resources/"
codesign --force --sign - --options runtime --entitlements App/UniversalViewer.entitlements "$app"
codesign --verify --strict "$app"
echo "Built $app"
