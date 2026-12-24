#!/usr/bin/env bash
# Send a .dmg, .zip or .app to Apple's notary service and fail unless Apple accepts it.
#   APPLE_ID=… APPLE_TEAM_ID=… APPLE_APP_PASSWORD=… native/scripts/notarize.sh <file>
# An .app or .dmg gets the ticket attached, so it also opens on a Mac without internet. A .zip cannot carry one.
set -euo pipefail
FILE="${1:?usage: $0 <file.dmg|file.zip|file.app>}"
SUBMIT="$FILE"
if [[ -d "$FILE" ]]; then
  WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
  SUBMIT="$WORK/$(basename "$FILE").zip"
  ditto -c -k --keepParent "$FILE" "$SUBMIT"
fi
# notarytool also exits with 0 when Apple refuses the file, so read the verdict.
OUT="$(xcrun notarytool submit "$SUBMIT" --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" \
  --password "$APPLE_APP_PASSWORD" --wait 2>&1)" || { echo "$OUT" >&2; exit 1; }
echo "$OUT"
[[ "$OUT" == *"status: Accepted"* ]] || { echo "✗ Apple did not accept $FILE" >&2; exit 1; }
[[ "$FILE" == *.zip ]] || xcrun stapler staple "$FILE"
