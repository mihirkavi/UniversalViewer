#!/bin/sh
# Test the extension in a temporary VS Code that shares nothing with your own settings.
# Needs vscode/bin/uview (scripts/build_extension.sh) and a checkout of Mac File Viewers.
set -eu
cd "$(dirname "$0")/.."
viewers="${MAC_FILE_VIEWERS:-$HOME/Projects/vscode-file-viewers}"
tmp="$(mktemp -d /tmp/uvx.XXXX)"
trap 'rm -rf "$tmp"' EXIT
export UV_RESULT="$tmp/result.txt"
app="/Applications/Visual Studio Code.app/Contents/MacOS"
binary="$app/$(plutil -extract CFBundleExecutable raw "$app/../Info.plist")"
env -u ELECTRON_RUN_AS_NODE -u VSCODE_IPC_HOOK_CLI perl -e 'alarm 90; exec @ARGV' "$binary" \
  --user-data-dir="$tmp/data" --extensions-dir="$tmp/ext" --disable-workspace-trust --skip-welcome --skip-release-notes \
  --disable-updates --disable-telemetry --extensionDevelopmentPath="$PWD/vscode" --extensionDevelopmentPath="$viewers" \
  --extensionTestsPath="$PWD/vscode/test/run.js" > "$tmp/log.txt" 2>&1 && code=0 || code=$?
[ -f "$UV_RESULT" ] && cat "$UV_RESULT" || tail -20 "$tmp/log.txt"
exit "$code"
