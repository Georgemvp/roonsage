#!/usr/bin/env bash
# Build, sign and install the analyzer on this Mac, without waiting for a GitHub runner.
#   native/scripts/deploy-analyzer-local.sh cert ~/Downloads/developerID_application.cer   (once)
#   native/scripts/deploy-analyzer-local.sh <version> [--build-only]
# The Developer ID key lives in its own keychain in ~/.roonsage-signing (mode 700), never in the repo.
set -euo pipefail
KEYS="$HOME/.roonsage-signing"; CHAIN="$KEYS/signing.keychain-db"; TEAM=5W3QDZ94FH
LABEL=nl.roonsage.analyzer; PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
TARGET="/Applications/RoonSage Analyzer.app"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; NATIVE="$(dirname "$HERE")"
die() { echo "✗ $*" >&2; exit 1; }
unlock() { security unlock-keychain -p "$(cat "$KEYS/wachtwoord")" "$CHAIN"; }
# codesign only finds identities in keychains on the search list; keep the existing ones.
search_list() {
  local list=(); while IFS= read -r k; do list+=("$k"); done < <(security list-keychains -d user | sed 's/^ *"//; s/"$//')
  [[ $'\n'"$(printf '%s\n' "${list[@]}")"$'\n' == *$'\n'"$CHAIN"$'\n'* ]] || security list-keychains -d user -s "${list[@]}" "$CHAIN"
}
identity() { security find-identity -v -p codesigning "$CHAIN" | awk '/Developer ID Application/ {print $2; exit}'; }

if [[ "${1:-}" == cert ]]; then
  cer="${2:?usage: $0 cert <file.cer>}"
  work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
  openssl x509 -inform DER -in "$cer" -out "$work/c.pem" 2>/dev/null || cp "$cer" "$work/c.pem"
  subject="$(openssl x509 -in "$work/c.pem" -noout -subject)"
  [[ "$subject" == *"Developer ID Application"* && "$subject" == *"$TEAM"* ]] || die "Not a Developer ID Application certificate of team $TEAM: $subject"
  [[ "$(openssl x509 -in "$work/c.pem" -noout -pubkey)" == "$(openssl rsa -in "$KEYS/sleutel.pem" -pubout 2>/dev/null)" ]] \
    || die "This certificate was not made from $KEYS/RoonSage-mini.certSigningRequest"
  pw="$(cat "$KEYS/wachtwoord")"
  [[ -f "$CHAIN" ]] || security create-keychain -p "$pw" "$CHAIN"
  security set-keychain-settings "$CHAIN"; unlock
  security import "$KEYS/sleutel.pem" -k "$CHAIN" -T /usr/bin/codesign >/dev/null 2>&1 || true
  security import "$work/c.pem" -k "$CHAIN" -T /usr/bin/codesign >/dev/null 2>&1 || true
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pw" "$CHAIN" >/dev/null
  search_list
  [[ -n "$(identity)" ]] || die "Certificate imported, but there is no valid identity"
  echo "✓ $(security find-identity -v -p codesigning "$CHAIN" | grep 'Developer ID')"; exit 0
fi

VERSION="${1:?usage: $0 <version> [--build-only]}"; VERSION="${VERSION#analyzer-v}"
# Release notes first: a build whose What's New is missing or stale must not be installed.
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Version must look like 3.24.1, got '$VERSION'"
"$HERE/check-release-notes.sh" --release analyzer "$VERSION" \
  || die "The release notes or the version are not ready: run sync-version.sh $VERSION and sync-release-notes.sh, then try again"
[[ -f "$CHAIN" ]] || die "No certificate yet: run '$0 cert <file.cer>' first"
unlock; search_list; ID="$(identity)"; [[ -n "$ID" ]] || die "No valid Developer ID identity"
[[ -z "$(git -C "$NATIVE" status --porcelain)" ]] || echo "⚠ building with uncommitted changes"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
(cd "$NATIVE" && SIGN_IDENTITY="$ID" ./scripts/build-analyzer-release.sh "$VERSION")
APP="$NATIVE/build/RoonSage Analyzer.app"
codesign --verify --deep --strict "$APP"
# No `codesign | grep -q`: grep stops at the first match, codesign gets SIGPIPE and pipefail calls that a failure.
[[ "$(codesign -dvv "$APP" 2>&1)" == *"Authority=Developer ID Application"* ]] || die "Not signed with Developer ID"
[[ "${2:-}" == --build-only ]] && { echo "✓ built $VERSION: $APP"; exit 0; }

running() { pgrep -f "RoonSage Analyzer.app/Contents/MacOS/RoonSageAnalyzerApp" >/dev/null; }
healthy() { curl -sf -m 5 http://127.0.0.1:5766/health >/dev/null && curl -sf -m 5 http://127.0.0.1:5767/health >/dev/null; }
stop() { launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true; for _ in $(seq 1 60); do running || return 0; sleep 1; done; return 1; }
start() { sleep 2; launchctl bootstrap "gui/$(id -u)" "$PLIST"; for _ in $(seq 1 60); do healthy && return 0; sleep 2; done; return 1; }
# Keep the newest two backups (~0.8 GB each). Sorted on the timestamp in the name: versions sort wrong (3.10 < 3.9) and mv keeps the old mtime.
prune_backups() {
  local b
  for b in "$TARGET".bak-*; do
    [[ -d "$b" && ! -L "$b" && "$b" =~ -([0-9]{14})$ ]] && printf '%s\t%s\n' "${BASH_REMATCH[1]}" "$b"
  done | sort -r | tail -n +3 | cut -f2- | while IFS= read -r b; do
    if rm -rf "$b"; then echo "  removed old backup: $b"; else echo "⚠ could not remove $b" >&2; fi
  done
}
# A new version may migrate the database. An older version cannot always read a migrated database, so keep a copy
# from before the switch (VACUUM INTO only reads the live file). The newest two copies stay.
snapshot_database() {
  local db="$HOME/Library/Application Support/RoonSage/library.db" dir="$HOME/Library/Application Support/RoonSage/backups-before-update"
  [[ -f "$db" ]] && command -v sqlite3 >/dev/null || return 0
  mkdir -p "$dir" && chmod 700 "$dir"
  local copy="$dir/library-$(date +%Y%m%d%H%M%S).db"
  if sqlite3 "$db" "VACUUM INTO '$copy'" 2>/dev/null; then echo "  database copy: $copy"; else rm -f "$copy"; echo "⚠ could not copy the database" >&2; fi
  ls -1t "$dir"/library-*.db 2>/dev/null | tail -n +3 | while IFS= read -r old; do rm -f "$old"; done
}
OLD="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$TARGET/Contents/Info.plist")"
BAK="$TARGET.bak-$OLD-$(date +%Y%m%d%H%M%S)"
stop || { launchctl bootstrap "gui/$(id -u)" "$PLIST" 2>/dev/null || true; die "The analyzer does not stop; nothing replaced"; }
snapshot_database
mv "$TARGET" "$BAK"
if ditto "$APP" "$TARGET" && start; then echo "✓ analyzer $OLD → $VERSION, both servers answer (previous: $BAK)"; prune_backups || true
  rm -f "$NATIVE/build/RoonSage-Analyzer-$VERSION.dmg"{,.sha256} || true  # 0.7 GB, only releases need it
  exit 0
fi
echo "✗ $VERSION does not come up; putting $OLD back" >&2
stop || true; rm -rf "$TARGET"; mv "$BAK" "$TARGET"; start || die "$OLD does not answer either"
exit 1
