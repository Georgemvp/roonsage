#!/usr/bin/env bash
# codesign met een tijdslimiet en herkansingen.
#
# Op 2026-12-10 bleef `codesign --timestamp` op GitHub's macos-15 twee keer
# 25+ minuten hangen (de tijdstempeldienst van Apple antwoordde niet), terwijl
# het bouwen zelf in 5 minuten klaar was. De Analyzer-release liep daardoor
# twee keer tegen zijn tijdslimiet. Een hangende poging wordt hier na
# CODESIGN_TIMEOUT seconden afgebroken en opnieuw geprobeerd.
#
#   codesign-retry.sh <alle codesign-argumenten>
#   CODESIGN_TIMEOUT=600 CODESIGN_POGINGEN=3 (standaard)
set -uo pipefail
LIMIET="${CODESIGN_TIMEOUT:-600}"
POGINGEN="${CODESIGN_POGINGEN:-3}"
for poging in $(seq 1 "$POGINGEN"); do
  # macOS heeft geen `timeout`; perl's alarm stuurt SIGALRM naar het ge-exec'te codesign.
  perl -e 'alarm shift; exec @ARGV' "$LIMIET" codesign "$@"
  status=$?
  [ $status -eq 0 ] && exit 0
  if [ $status -eq 142 ]; then
    echo "   ⚠ codesign hing langer dan ${LIMIET}s (poging $poging/$POGINGEN) — opnieuw"
  else
    echo "   ⚠ codesign faalde met code $status (poging $poging/$POGINGEN) — opnieuw"
  fi
  sleep $((poging * 10))
done
echo "::error::codesign lukte niet na $POGINGEN pogingen"
exit 1
