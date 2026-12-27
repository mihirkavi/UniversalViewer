#!/bin/sh
# Build build/universal-viewer.vsix, with the uview tool inside.
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product uview --quiet
mkdir -p vscode/bin build
cp "$(swift build -c release --show-bin-path)/uview" vscode/bin/uview
strip -x vscode/bin/uview 2>/dev/null
codesign --force --sign - vscode/bin/uview 2>/dev/null
cd vscode
npx --yes @vscode/vsce package --no-dependencies --skip-license --target darwin-arm64 --out ../build/universal-viewer.vsix
