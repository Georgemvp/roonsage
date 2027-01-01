#!/usr/bin/env bash
# Compiles the web-shell rules of the iOS app (WebShellPolicy.swift) with their test and runs it.
# Needs only the Swift compiler, no simulator and no Xcode project.
#   native/scripts/check-shell-policy.sh
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
# The test driver must be called main.swift for top-level code; a copy keeps the repository file name readable.
cp "$ROOT/native/scripts/shell-policy-selftest.swift" "$WORK/main.swift"
swiftc -o "$WORK/selftest" "$ROOT/native/iosapp/Sources/WebShellPolicy.swift" "$WORK/main.swift"
"$WORK/selftest"
