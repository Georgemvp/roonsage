#!/usr/bin/env bash
# Tests of the guard scripts themselves: a guard that matches nothing would pass every change without anyone noticing.
# Each case builds a small copy of the files a guard reads in a temporary folder (the ROOT override) and checks the
# answer for a good tree and for a broken one. Runs in CI (checks.yml).
#   native/scripts/test-guards.sh
set -uo pipefail
REAL="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
FAILS=0; CASES=0

expect() { # expect <0|1> <name> <command...>
  local want="$1" name="$2"; shift 2
  local out code
  out="$("$@" 2>&1)"; code=$?
  CASES=$((CASES + 1))
  if [[ "$want" == "0" && $code -eq 0 ]] || [[ "$want" != "0" && $code -ne 0 ]]; then
    echo "  ok   $name"
  else
    echo "  FAIL $name (exit $code, wanted $([[ "$want" == 0 ]] && echo 0 || echo non-zero))"; echo "$out" | sed 's/^/       /' | head -8
    FAILS=$((FAILS + 1))
  fi
}

# A copy of the files that check-release-notes.sh reads: the notes, the versions and the sync script.
notes_tree() {
  local dest="$1"; mkdir -p "$dest"
  (cd "$REAL" && rsync -aR \
    CHANGELOG.md \
    native/scripts/sync-release-notes.sh \
    native/RoonSage/Sources/RoonSageWebApp/Resources/release-notes.json \
    native/RoonSage/Sources/RoonSageWebApp/Resources/index.html \
    native/RoonSage/Sources/RoonSageCore/Server/UnifiedAPIRouter.swift \
    native/RoonSage/Sources/RoonSageAnalyzerApp/AnalyzerUpdater.swift \
    native/iosapp/project.yml native/android/app/build.gradle.kts "$dest/")
}

echo "check-release-notes.sh"
notes_tree "$WORK/n1"
expect 0 "a consistent tree passes" env ROOT="$WORK/n1" "$REAL/native/scripts/check-release-notes.sh"

notes_tree "$WORK/n2"
sed -i.bak 's/fallbackVersion = "[^"]*"/fallbackVersion = "0.0.1"/' "$WORK/n2/native/RoonSage/Sources/RoonSageCore/Server/UnifiedAPIRouter.swift"
expect 1 "a code version that differs from the changelog fails" env ROOT="$WORK/n2" "$REAL/native/scripts/check-release-notes.sh"

notes_tree "$WORK/n3"
printf '\n' >> "$WORK/n3/native/RoonSage/Sources/RoonSageWebApp/Resources/release-notes.json"
expect 1 "release-notes.json that is not what the changelog gives fails" env ROOT="$WORK/n3" "$REAL/native/scripts/check-release-notes.sh"

expect 1 "a release version without a section fails" env ROOT="$WORK/n1" "$REAL/native/scripts/check-release-notes.sh" --release analyzer 99.99.99
expect 2 "a wrong argument is refused" env ROOT="$WORK/n1" "$REAL/native/scripts/check-release-notes.sh" --nonsense

echo "check-docs.sh"
mkdir -p "$WORK/d1/docs" "$WORK/d1/native/scripts" "$WORK/d1/native/android" "$WORK/d1/.github"
for f in native/README.md native/android/README.md docs/PRIVACY.md docs/STORE_LISTING.md ARCHITECTURE.md CLAUDE.md GEMINI.md AGENTS.md CONTRIBUTING.md docs/BUG_TRIAGE_AI.md docs/MOBILE_RELEASE.md docs/COMMANDS.md; do
  printf 'See ARCHITECTURE.md and docs/COMMANDS.md. Script: `native/scripts/real.sh`.\n' > "$WORK/d1/$f"
done
touch "$WORK/d1/native/scripts/real.sh"
printf "See ARCHITECTURE.md.\n" > "$WORK/d1/.github/PULL_REQUEST_TEMPLATE.md"
expect 0 "docs that name existing files pass" env ROOT="$WORK/d1" "$REAL/native/scripts/check-docs.sh"
printf 'See ARCHITECTURE.md and docs/COMMANDS.md. Script: `native/scripts/ghost.sh`.\n' > "$WORK/d1/GEMINI.md"
expect 1 "a doc that names a missing script fails" env ROOT="$WORK/d1" "$REAL/native/scripts/check-docs.sh"
printf 'See ARCHITECTURE.md and docs/COMMANDS.md. Run swift test now.\n' > "$WORK/d1/GEMINI.md"
expect 1 "a doc that copies a command fails" env ROOT="$WORK/d1" "$REAL/native/scripts/check-docs.sh"

echo "check-pr-notes.sh"
PR="$REAL/native/scripts/check-pr-notes.sh"
expect 1 "a phone app change without a note fails" env CHANGED_FILES=$'native/iosapp/Sources/A.swift' "$PR"
expect 1 "a web page change without a note fails" env CHANGED_FILES=$'native/RoonSage/Sources/RoonSageWebApp/Resources/js/mixes.js' "$PR"
expect 0 "the same change with a note passes" env CHANGED_FILES=$'native/iosapp/Sources/A.swift\nCHANGELOG.md' "$PR"
expect 0 "a change nobody notices, marked as such, passes" env NO_USER_CHANGE=1 CHANGED_FILES=$'native/android/app/src/main/java/x.kt' "$PR"
expect 0 "tests and docs need no note" env CHANGED_FILES=$'docs/COMMANDS.md\nnative/RoonSage/Tests/RoonSageCoreTests/A.swift\nnative/webtests/web.test.mjs' "$PR"

echo
if [[ $FAILS -eq 0 ]]; then echo "Guard tests passed ($CASES cases)"; else echo "Guard tests FAILED ($FAILS of $CASES)"; exit 1; fi
