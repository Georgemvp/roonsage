#!/usr/bin/env bash
# Guard: client targets must never import the heavy, analyzer-side modules.
#
# CLAPEngine carries the 746 MB of CoreML models — linking it into a client
# re-inflates every app bundle (measured: 793 MB iOS bundle on 2026-08-23,
# fixed by commit e464bdd). AnalyzerCore is batch/server-only by design
# (PLEX_MIGRATION fase 5). Test targets are exempt: they never ship.
#
# Usage:  native/scripts/check-client-targets.sh   (always strict, exit 1 on hit)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

CLIENT_DIRS=(
  "$ROOT/native/RoonSage/Sources/RoonSageCore"
  "$ROOT/native/RoonSage/Sources/RoonSageUI"
  "$ROOT/native/RoonSage/Sources/RoonSage"
  "$ROOT/native/RoonSage/Sources/RoonSageMCP"
  "$ROOT/native/iosapp/Sources"
  "$ROOT/native/iosapp/Shared"
  "$ROOT/native/iosapp/Widgets"
)
FORBIDDEN=(CLAPEngine AnalyzerCore RoonSageShareServer)

fail=0
for mod in "${FORBIDDEN[@]}"; do
  for dir in "${CLIENT_DIRS[@]}"; do
    [ -d "$dir" ] || continue
    if grep -rn "^import $mod\$" "$dir" --include="*.swift"; then
      echo "FORBIDDEN: ${dir#$ROOT/} imports $mod" >&2
      fail=1
    fi
  done
done

if [ "$fail" -ne 0 ]; then
  echo "Client targets may not import ${FORBIDDEN[*]} — zie native/docs/CLIENT_SLIMMING_PLAN.md" >&2
  exit 1
fi
echo "OK: no client target imports ${FORBIDDEN[*]}"
