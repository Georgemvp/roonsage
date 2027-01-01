#!/usr/bin/env bash
# A pull request that changes what people see or do must say so in CHANGELOG.md ("### Unreleased").
#   native/scripts/check-pr-notes.sh [base-ref]        base-ref defaults to origin/main
# Skip it for a change nobody notices (a refactor, a test, a doc): set NO_USER_CHANGE=1, which the workflow does for
# pull requests with the label "no-user-visible-change".
# ROOT can point at another copy of the repository and CHANGED_FILES (one path per line) replaces git (tests use both).
set -uo pipefail
ROOT="${ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
BASE="${1:-origin/main}"

if [[ -n "${CHANGED_FILES:-}" ]]; then
  files="$CHANGED_FILES"
else
  files="$(git -C "$ROOT" diff --name-only "$BASE"...HEAD 2>/dev/null)" || { echo "ERROR: cannot compare with $BASE" >&2; exit 2; }
fi

# What people see: the web page, the server answers, both phone apps, the Mac app. Tests, scripts and docs do not count.
user_facing='^native/RoonSage/Sources/RoonSageWebApp/Resources/(js/|css/|index\.html|themes\.css)|^native/RoonSage/Sources/RoonSageCore/Server/Routes\+|^native/RoonSage/Sources/RoonSageAnalyzerApp/|^native/iosapp/(Sources|Widgets|Resources|Shared)/|^native/android/app/src/main/|^Dockerfile$|^docker-entrypoint\.sh$'
hits="$(printf '%s\n' "$files" | grep -E "$user_facing" || true)"

if [[ -z "$hits" ]]; then echo "No user-facing files changed: no note needed."; exit 0; fi
if printf '%s\n' "$files" | grep -qx 'CHANGELOG.md'; then echo "User-facing files changed and CHANGELOG.md changed too."; exit 0; fi
if [[ "${NO_USER_CHANGE:-}" == "1" ]]; then echo "Marked as a change nobody notices: no note needed."; exit 0; fi

echo "ERROR: these files change what people see, but CHANGELOG.md has no new line:" >&2
printf '%s\n' "$hits" | head -10 | sed 's/^/  /' >&2
echo "Add a short plain line under \"### Unreleased\" (see docs/COMMANDS.md), or give the pull request the label \"no-user-visible-change\"." >&2
exit 1
