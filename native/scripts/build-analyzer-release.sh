#!/usr/bin/env bash
# Build "RoonSage Analyzer.app" + DMG (ad-hoc signed unless SIGN_IDENTITY set).
#   cd native && ./scripts/build-analyzer-release.sh [version]
set -euo pipefail

# Default to the latest *analyzer* tag only — an unfiltered `git describe`
# picks up the interleaved macOS-app `v*` tags (that's how it once stamped the
# analyzer as 1.10.39 instead of its real analyzer-v version).
VERSION="${1:-$(git describe --tags --abbrev=0 --match='analyzer-v[0-9]*' 2>/dev/null || echo "0.0.0")}"
VERSION="${VERSION#analyzer-v}"
VERSION="${VERSION#v}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACOS_DIR="$(dirname "$SCRIPT_DIR")"
PACKAGE_DIR="$MACOS_DIR/RoonSage"
OUTPUT_DIR="$MACOS_DIR/build"
mkdir -p "$OUTPUT_DIR"

APP_NAME="RoonSage Analyzer"
EXEC_NAME="RoonSageAnalyzerApp"
APP_PATH="$OUTPUT_DIR/$APP_NAME.app"
DMG_PATH="$OUTPUT_DIR/RoonSage-Analyzer-${VERSION}.dmg"
ENTITLEMENTS="$MACOS_DIR/AnalyzerEntitlements.plist"

echo "▶ Building $APP_NAME $VERSION"

echo "── Step 1: swift build -c release"
(cd "$PACKAGE_DIR" && swift build -c release --product "$EXEC_NAME")
BINARY="$PACKAGE_DIR/.build/release/$EXEC_NAME"

echo "── Step 2: assemble .app bundle"
rm -rf "$APP_PATH"
mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources"
cp "$BINARY" "$APP_PATH/Contents/MacOS/$EXEC_NAME"

# Copy SwiftPM resource bundles (RoonSageUI's Localizable.strings, GRDB, …). The
# analyzer links RoonSageUI, so a localized-string lookup would fatalError via
# Bundle.module if these weren't packaged. They sit next to the built binary.
BUILD_DIR="$(dirname "$BINARY")"
shopt -s nullglob
for bundle in "$BUILD_DIR"/*.bundle; do
    echo "   bundling $(basename "$bundle")"
    cp -R "$bundle" "$APP_PATH/Contents/Resources/"
done
shopt -u nullglob

# Stamp the version into both keys by name (robust: works whatever the
# template currently holds — a magic-placeholder sed silently stamps nothing
# once the template drifts, which is how it stuck at 1.0.6).
awk -v ver="$VERSION" '
  /<key>CFBundleShortVersionString<\/key>/ { print; getline; sub(/<string>[^<]*<\/string>/, "<string>" ver "</string>"); print; next }
  /<key>CFBundleVersion<\/key>/            { print; getline; sub(/<string>[^<]*<\/string>/, "<string>" ver "</string>"); print; next }
  { print }
' "$PACKAGE_DIR/Sources/RoonSageAnalyzerApp/Info.plist" \
  > "$APP_PATH/Contents/Info.plist"
ICON="$MACOS_DIR/assets/RoonSageAnalyzer.icns"
# An `&& cp` here is a latent landmine: under `set -e`, a missing icon makes the
# `[[ -f ]]` test fail, the `&&` chain returns non-zero, and the whole build
# aborts. Use an explicit if-block (matches build-release.sh).
if [[ -f "$ICON" ]]; then
  cp "$ICON" "$APP_PATH/Contents/Resources/AppIcon.icns"
else
  echo "⚠︎ no analyzer icon at $ICON — bundling without a custom icon"
fi

# The licences of the app itself and of what it contains travel with it.
cp "$MACOS_DIR/../LICENSE" "$MACOS_DIR/../THIRD_PARTY_NOTICES.md" "$APP_PATH/Contents/Resources/"

echo "── Step 3: codesign"
SIGN_IDENTITY="${SIGN_IDENTITY:-}"
NOTARIZE="${NOTARIZE:-0}"
if [[ -z "$SIGN_IDENTITY" ]]; then
  # Ad-hoc: no entitlements (the shared keychain group needs a real identity;
  # KeychainStore falls back to a group-less query on unsigned builds).
  codesign --deep --force --sign - "$APP_PATH"
elif [[ "$NOTARIZE" == "1" ]]; then
  # Notarization requires a secure timestamp.
  "$(dirname "${BASH_SOURCE[0]}")/codesign-retry.sh" --deep --force \
    --sign "$SIGN_IDENTITY" \
    --options runtime \
    --entitlements "$ENTITLEMENTS" \
    --timestamp \
    "$APP_PATH"
else
  # Local fast build without notarization: skip Apple's timestamp service so
  # builds never stall offline or during TSA hiccups.
  "$(dirname "${BASH_SOURCE[0]}")/codesign-retry.sh" --deep --force \
    --sign "$SIGN_IDENTITY" \
    --options runtime \
    --entitlements "$ENTITLEMENTS" \
    --timestamp=none \
    "$APP_PATH"
fi

CAN_NOTARIZE=0
[[ "$NOTARIZE" == "1" && -n "${APPLE_ID:-}" && -n "${APPLE_TEAM_ID:-}" && -n "${APPLE_APP_PASSWORD:-}" ]] && CAN_NOTARIZE=1
if [[ "$CAN_NOTARIZE" == "1" ]]; then
  # The app needs a ticket of its own: the one on the DMG stays behind when the app is copied out of it.
  echo "── Step 3b: notarize & staple app"
  "$SCRIPT_DIR/notarize.sh" "$APP_PATH"
fi

echo "── Step 4: create DMG"
STAGING=$(mktemp -d)
cp -R "$APP_PATH" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
# Same retry as build-release.sh: on a CI runner something can still hold the
# freshly signed bundle and `hdiutil create` fails with "Resource busy" (it killed
# analyzer-v1.1.228 on 2026-12-10 after a clean build + codesign).
for attempt in 1 2 3; do
  if hdiutil create -volname "$APP_NAME $VERSION" -srcfolder "$STAGING" -ov -format UDZO -imagekey zlib-level=9 "$DMG_PATH"; then
    break
  fi
  if [[ $attempt -eq 3 ]]; then
    echo "   ✗ hdiutil create failed after 3 attempts" >&2
    rm -rf "$STAGING"
    exit 1
  fi
  echo "   ⚠ hdiutil create failed (attempt $attempt/3) — detaching stale volumes and retrying"
  hdiutil detach "/Volumes/$APP_NAME $VERSION" -force 2>/dev/null || true
  sleep $((attempt * 5))
done
rm -rf "$STAGING"

if [[ "$CAN_NOTARIZE" == "1" ]]; then
  echo "── Step 5: notarize & staple DMG"
  "$SCRIPT_DIR/notarize.sh" "$DMG_PATH"
fi

echo "── Step 6: write SHA-256 checksum"
(cd "$OUTPUT_DIR" && shasum -a 256 "$(basename "$DMG_PATH")" > "$(basename "$DMG_PATH").sha256")

echo "✓ Done: $DMG_PATH"
ls -lh "$DMG_PATH" "${DMG_PATH}.sha256"
