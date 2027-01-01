#!/usr/bin/env bash
# The checks of .github/workflows/native-tests.yml on this Mac, with the result posted on the commit as "mini/checks".
#   native/scripts/check-local.sh [commit] [--no-report]
#
# Why not a self-hosted runner: this repository is public. A pull request from a fork can bring its own workflow, which
# would then run on this Mac under Casper's account. This script only runs when someone here starts it, on a commit that
# is already in this clone.
set -uo pipefail
ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
SHA="$(git -C "$ROOT" rev-parse --verify "${1:-HEAD}^{commit}")" || exit 1
REPORT=1; [[ "${2:-}" == --no-report || "${1:-}" == --no-report ]] && REPORT=0
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export ROONSAGE_CLAP_CPU_ONLY="${ROONSAGE_CLAP_CPU_ONLY:-1}"
CACHE="$HOME/Library/Caches/roonsage-checks"; LOG="$CACHE/$SHA.log"; TREE="$CACHE/tree"
mkdir -p "$CACHE"
exec 9>"$CACHE/lock"; /usr/bin/lockf -t 0 9 2>/dev/null || { echo "✗ another check is running" >&2; exit 1; }

REPO="$(git -C "$ROOT" remote get-url origin | sed -E 's#^(https://github.com/|git@github.com:)##; s#\.git$##')"
report() {
  (( REPORT )) || return 0
  gh api -X POST "repos/$REPO/statuses/$SHA" -f state="$1" -f context=mini/checks -f description="$2" >/dev/null 2>&1 \
    || echo "⚠ could not report '$1' to GitHub (is the commit pushed?)" >&2
}

# A clean checkout of exactly this commit, in a fixed place so the build cache keeps working.
if [[ -e "$TREE/.git" ]]; then git -C "$TREE" checkout -q --detach --force "$SHA" && git -C "$TREE" clean -qfd
else git -C "$ROOT" worktree add -q --detach --force "$TREE" "$SHA"; fi || { echo "✗ checkout failed" >&2; exit 1; }

report pending "Running on the mini"
: > "$LOG"; START=$SECONDS
step() {
  local name="$1" t=$SECONDS; shift
  echo "=== $name" >> "$LOG"
  if (cd "$TREE" && "$@") >> "$LOG" 2>&1; then echo "✓ $name ($((SECONDS - t))s)"; return; fi
  echo "✗ $name ($((SECONDS - t))s) — $LOG"; tail -15 "$LOG" | sed 's/^/    /'
  report failure "Failed: $name"; exit 1
}
trap 'report error "Interrupted"; exit 130' INT TERM

step "SwiftLint"             swiftlint lint --config .swiftlint.yml --lenient --quiet
step "Localization keys"     native/scripts/check-localization.sh --strict
step "Release notes"         native/scripts/check-release-notes.sh
step "Docs name real files"  native/scripts/check-docs.sh
step "iOS web shell rules"   native/scripts/check-shell-policy.sh
step "RoonProtocol tests"    swift test --package-path native/RoonProtocol
step "RoonSage tests"        swift test --package-path native/RoonSage
step "Release: RoonSageAnalyzerApp" swift build --package-path native/RoonSage -c release -Xswiftc -strict-concurrency=complete --product RoonSageAnalyzerApp
for product in roonsage-analyzer roonsage-mcp; do
  step "Release: $product"   swift build --package-path native/RoonSage -c release --product "$product"
done
step "WebApp browser tests"  bash -c 'cd native/webtests && { [ -d node_modules/playwright ] || PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1 npm ci; } && export CHROMIUM="${CHROMIUM:-$(find "$HOME/Library/Caches/ms-playwright" -name chrome-headless-shell -type f 2>/dev/null | head -n 1)}" && npm test'
step "iOS project"           bash -c 'cd native/iosapp && xcodegen generate'
step "iOS app (simulator)"   bash -c 'cd native/iosapp && xcodebuild -quiet -project RoonSageiOS.xcodeproj -scheme RoonSageiOS \
                               -sdk iphonesimulator -destination "generic/platform=iOS Simulator" -configuration Debug \
                               -derivedDataPath "$HOME/Library/Caches/roonsage-checks/ios" build CODE_SIGNING_ALLOWED=NO'

TESTS="$(grep -E 'Executed [0-9]+ tests' "$LOG" | sed -E 's/.*Executed ([0-9]+) tests.*/\1/' | sort -n | tail -1)"
report success "$TESTS tests, release builds and iOS in $((SECONDS - START))s"
echo "✓ ${SHA:0:7}: all checks passed in $((SECONDS - START))s"
ls -t "$CACHE"/*.log | tail -n +6 | while IFS= read -r old; do rm -f "$old"; done
