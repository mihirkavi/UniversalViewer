#!/bin/sh
# Build the app, put it in /Applications and get text recognition ready, so the first scan is read at once.
set -eu
cd "$(dirname "$0")/.."
app="/Applications/Universal Viewer.app"
if pgrep -f "$app/Contents/MacOS" >/dev/null; then echo "Quit Universal Viewer first."; exit 1; fi
scripts/build_app.sh
rm -rf "$app"
ditto "build/Universal Viewer.app" "$app"
rm -rf "build/Universal Viewer.app" # one copy, so macOS always opens the installed one
codesign --verify --deep --strict "$app"
echo "Installed. Preparing text recognition (up to a minute, once)..."
"$app/Contents/Helpers/uview" prepare
echo "Ready"
