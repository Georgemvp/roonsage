#!/bin/bash
# Makes every picture in the README again, from made-up data: no library, no Roon, no running server needed.
# Usage: native/scripts/readme-screenshots.sh <version>     (CHROMIUM=<path> uses a browser that is already there)
set -euo pipefail
VERSION="${1:?usage: readme-screenshots.sh <version>}"
NATIVE="$(cd "$(dirname "$0")/.." && pwd)"
IMAGES="$NATIVE/../docs/images"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

cd "$NATIVE/RoonSage"
swift build --product RoonSageAnalyzerApp
BIN="$(swift build --show-bin-path)"

# The app reads its version from its bundle, so it gets a bundle for a moment.
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/RoonSage Analyzer.app/Contents"
mkdir -p "$APP/MacOS" "$APP/Resources"
cp "$BIN/RoonSageAnalyzerApp" "$APP/MacOS/"
cp -R "$BIN"/*.bundle "$APP/Resources/"
plutil -create xml1 "$APP/Info.plist"
plutil -insert CFBundleIdentifier -string com.roonsage.screenshots "$APP/Info.plist"
plutil -insert CFBundleExecutable -string RoonSageAnalyzerApp "$APP/Info.plist"
plutil -insert CFBundleShortVersionString -string "$VERSION" "$APP/Info.plist"
"$APP/MacOS/RoonSageAnalyzerApp" --screenshot-demo "$IMAGES/analyzer"

cd "$NATIVE/webtests"
[ -d node_modules ] || npm ci
npm run screenshots
