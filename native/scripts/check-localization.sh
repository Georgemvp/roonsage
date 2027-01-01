#!/usr/bin/env bash
# Report LS()/LT() dot-keys used in RoonSageUI that are missing from a string
# catalogue. A missing key is not a compile error — SwiftUI silently renders the
# key itself, so "localNowPlaying.nothingPlaying" shows up in the UI as literal
# text. Found the hard way on 2026-08-10 from a user screenshot.
#
# Usage:  native/scripts/check-localization.sh [--strict]
#         --strict  exit 1 when anything is missing, when a key is interpolated,
#                   or when the two catalogues disagree. Live in CI.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
UI="$ROOT/native/RoonSage/Sources/RoonSageUI"
CORE="$ROOT/native/RoonSage/Sources/RoonSageCore"
RES="$ROOT/native/RoonSage/Sources/RoonSageLocalization/Resources"

# Every target that can call LS()/LT(), not just the shared UI library.
#
# The two app shells were outside this gate entirely, and it showed: the macOS
# menu bar, the menubar extra and the whole updater dialog were 25 hard-coded
# Dutch literals with not one LS() among them, on top of a 1000-key catalogue.
# The checker reported "0 missing" the whole time — it simply never looked
# there. A gate whose scope is narrower than the thing it guards reads as a
# clean bill of health.
LS_DIRS=("$UI" "$ROOT/native/RoonSage/Sources/RoonSageLocalization"
         "$ROOT/native/RoonSage/Sources/RoonSage"
         "$ROOT/native/RoonSage/Sources/RoonSageAnalyzerApp"
         "$ROOT/native/iosapp")

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Only dot-keys: bare-literal LS("Speel alles") calls are a separate, deliberate
# migration backlog (see the header of Localization.swift), not a rendering bug.
grep -rhoE '\bL[ST]\("[a-zA-Z][a-zA-Z0-9]*(\.[a-zA-Z0-9]+)+"\)' --include='*.swift' "${LS_DIRS[@]}" \
  | sed -E 's/^L[ST]\("//; s/"\)$//' | sort -u > "$tmp/used"

# Core cannot call LS (the catalogue is a RoonSageUI resource), so its own error
# messages go through CoreStrings.s/f with an injected translator. Those keys are
# just as able to go missing, and the gate was blind to them until now.
#
# Python, not grep: the key routinely lands on the line AFTER the call, and a
# line-oriented match silently found only 15 of 22 keys when this was written —
# a checker with a blind spot is worse than no checker.
python3 - "$CORE" >> "$tmp/used" <<'PYEOF'
import pathlib, re, sys
keys = set()
for path in pathlib.Path(sys.argv[1]).rglob("*.swift"):
    for m in re.finditer(r'CoreStrings\.[sf]\(\s*"([a-zA-Z][a-zA-Z0-9]*(?:\.[a-zA-Z0-9]+)+)"',
                         path.read_text(encoding="utf-8")):
        keys.add(m.group(1))
print("\n".join(sorted(keys)))
PYEOF
# Keys looked up through a computed name, which no grep can see.
#
# `PlaylistTemplate.displayName` builds "playlistTemplate.<id>" from the template
# id — 63 generated ids, so writing them out at the call site would just be the
# same list twice. Without this the gate reported all 71 as orphans, and a gate
# that cries wolf about its own design gets ignored. Anything matching one of
# these prefixes counts as used; a genuinely dead one shows up as a template that
# renders its Dutch fallback, not as a raw key.
DYNAMIC_PREFIXES=("playlistTemplate." "playlistCategory.")
for prefix in "${DYNAMIC_PREFIXES[@]}"; do
    grep -h "^\"$prefix" "$RES/nl.lproj/Localizable.strings" \
        | sed -E 's/^"([^"]+)".*/\1/' >> "$tmp/used" || true
done

sort -u -o "$tmp/used" "$tmp/used"

status=0
for lang in nl en; do
    grep -hoE '^"[^"]+"' "$RES/$lang.lproj/Localizable.strings" | tr -d '"' | sort -u > "$tmp/$lang"
    missing=$(comm -23 "$tmp/used" "$tmp/$lang")
    count=$(printf '%s' "$missing" | grep -c . || true)
    echo "── $lang.lproj: $count missing of $(wc -l < "$tmp/used" | tr -d ' ') used keys"
    if [[ -n "$missing" ]]; then
        printf '%s\n' "$missing" | sed 's/^/     /'
        status=1
    fi
done

# Interpolated keys: LS("Bibliotheek (\(count))"). These CANNOT resolve — the
# value is baked into the key, so the lookup always misses and SwiftUI renders
# the key itself, which is the Dutch literal. On an English phone that shows as
# one Dutch line between English ones; the app's own main heading did exactly
# that until a screenshot from native/scripts/ui-verify.sh caught it.
#
# GATED since 2026-08-22: the backlog is empty (was 61), so a new one is a
# regression rather than a known debt, and the reason not to gate — "a gate that
# fails from day one gets ignored" — no longer applies. The fix is always the
# same shape:
#   String(format: LS("some.key"), value)   met %d / %@ in de catalogus.
# Note this greps the SOURCE, so an example written out in a comment counts as a
# real call. Describe the pitfall in prose instead of pasting an LS( literal.
interp=$(grep -rhoE '\bL[ST]\("[^"]*\\\([^"]*"' --include='*.swift' "${LS_DIRS[@]}" | sort -u || true)
interp_count=$(printf '%s' "$interp" | grep -c . || true)
echo "── interpolated keys (kunnen nooit oplossen, vallen terug op het Nederlands): $interp_count"
if [[ "$interp_count" -gt 0 ]]; then
    printf '%s\n' "$interp" | sed 's/^/     /'
    status=1
fi

# Orphans: defined but no longer referenced. Harmless at runtime, but they hide
# real drift — two of them (from a deleted component) are what made the missing
# count not add up when this script was first written.
orphans=$(comm -13 "$tmp/used" "$tmp/nl" || true)
orphan_count=$(printf '%s' "$orphans" | grep -c . || true)
echo "── orphaned keys (defined, never used): $orphan_count"
[[ -n "$orphans" ]] && printf '%s\n' "$orphans" | sed 's/^/     /'

# Keys defined in one catalogue but not the other — a language falling back
# silently to the key is the same failure in a different disguise.
if ! diff -q "$tmp/nl" "$tmp/en" >/dev/null; then
    echo "── catalogues out of sync (nl vs en):"
    diff "$tmp/nl" "$tmp/en" | sed 's/^/     /'
    status=1
fi

# Lowercase \uXXXX escapes. Apple's .strings format does NOT understand them
# (only \UXXXX with a capital U), so the backslash is eaten and the digits are
# rendered as text: "Couldn’t" reached the phone as "Couldnu2019t", live on
# a user's Now Playing screen on 2026-08-11. Nothing in the build or the tests
# notices — the string is present and non-empty, it just reads as gibberish.
# This repo's convention is literal UTF-8 characters, so flag any escape at all.
for lang in nl en; do
    bad=$(grep -nE '\\u[0-9A-Fa-f]{4}' "$RES/$lang.lproj/Localizable.strings" || true)
    if [[ -n "$bad" ]]; then
        echo "── $lang.lproj: \\uXXXX escapes (use the literal character):"
        printf '%s\n' "$bad" | sed 's/^/     /'
        status=1
    fi
done

# The Android app: every string in values/ must exist in values-nl/ and the other way round, or a Dutch phone
# shows English (or nothing) for it. Same failure as above, in the Android resource format.
ANDROID_RES="$ROOT/native/android/app/src/main/res"
if [[ -f "$ANDROID_RES/values/strings.xml" && -f "$ANDROID_RES/values-nl/strings.xml" ]]; then
    android_diff=$(python3 -I - "$ANDROID_RES" <<'PYEOF'
import re, sys
res = sys.argv[1]
def names(path):
    return set(re.findall(r'<string\s+name="([^"]+)"', open(path, encoding="utf-8").read()))
en, nl = names(res + "/values/strings.xml"), names(res + "/values-nl/strings.xml")
for n in sorted(en - nl): print("missing in values-nl: " + n)
for n in sorted(nl - en): print("missing in values: " + n)
PYEOF
)
    if [[ -n "$android_diff" ]]; then
        echo "── Android strings out of sync (values vs values-nl):"
        printf '%s\n' "$android_diff" | sed 's/^/     /'
        status=1
    fi
fi

if [[ "${1:-}" == "--strict" ]]; then exit $status; fi
exit 0
