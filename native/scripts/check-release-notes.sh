#!/usr/bin/env bash
# Release notes must be right before anything ships. Run on every pull request and first in every release workflow.
#   native/scripts/check-release-notes.sh
#   native/scripts/check-release-notes.sh --release analyzer|ios|android <version>
#
# Always checks:
#   1. release-notes.json is exactly what CHANGELOG.md gives (run sync-release-notes.sh if not);
#   2. the "For users" lists are short and plain (see sync-release-notes.sh --lint);
#   3. the versions agree: the newest CHANGELOG section of each platform equals the version in the code
#      (analyzer: fallbackVersion, AnalyzerUpdater and index.html ?v=; iOS: project.yml; Android: build.gradle.kts).
# With --release also checks that this version equals the code version and has a section with user notes.
# ROOT can point at another copy of the repository (the tests of this script use that).
set -uo pipefail

ROOT="${ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
SYNC="$ROOT/native/scripts/sync-release-notes.sh"
MODE="${1:-}"
PLATFORM="${2:-}"
VERSION="${3:-}"
FAILED=0
fail() { echo "ERROR: $*" >&2; FAILED=1; }

if [[ -n "$MODE" && "$MODE" != "--release" ]]; then echo "Usage: $0 [--release analyzer|ios|android <version>]" >&2; exit 2; fi
if [[ "$MODE" == "--release" ]]; then
  [[ "$PLATFORM" =~ ^(analyzer|ios|android)$ && "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || { echo "Usage: $0 --release analyzer|ios|android <X.Y.Z>" >&2; exit 2; }
fi

JSON="$ROOT/native/RoonSage/Sources/RoonSageWebApp/Resources/release-notes.json"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

# 1. The JSON is in sync (the sync script reads the changelog of the tree it sits in).
if ! RELEASE_NOTES_OUT="$TMP/release-notes.json" "$SYNC" >/dev/null 2>"$TMP/sync.err"; then
  fail "sync-release-notes.sh failed: $(cat "$TMP/sync.err")"
elif ! diff -q "$TMP/release-notes.json" "$JSON" >/dev/null 2>&1; then
  fail "release-notes.json does not match CHANGELOG.md. Run native/scripts/sync-release-notes.sh and commit the result."
fi

# 2. Short, plain user notes
if ! "$SYNC" --lint 2>"$TMP/lint.err"; then fail "CHANGELOG user notes:"; cat "$TMP/lint.err" >&2; fi

# 3. Versions agree
python3 -I - "$ROOT" "$MODE" "$PLATFORM" "$VERSION" <<'PY' || FAILED=1
import re, subprocess, sys
from pathlib import Path

root = Path(sys.argv[1]); mode, platform, version = sys.argv[2], sys.argv[3], sys.argv[4]
bad = []

def read(rel):
    p = root / rel
    if not p.exists():
        bad.append(f"missing file {rel}"); return ""
    return p.read_text(encoding="utf-8")

def all_matches(rel, pattern):
    return re.findall(pattern, read(rel))

router = "native/RoonSage/Sources/RoonSageCore/Server/UnifiedAPIRouter.swift"
updater = "native/RoonSage/Sources/RoonSageAnalyzerApp/AnalyzerUpdater.swift"
index = "native/RoonSage/Sources/RoonSageWebApp/Resources/index.html"
code = {
    "analyzer": {
        f"fallbackVersion ({router})": all_matches(router, r'fallbackVersion = "([^"]+)"'),
        f"AnalyzerUpdater default ({updater})": all_matches(updater, r'CFBundleShortVersionString"\] as\? String \?\? "([^"]+)"'),
        f"index.html ?v= ({index})": sorted(set(all_matches(index, r'\?v=(\d+\.\d+\.\d+)'))),
    },
    "ios": {"project.yml MARKETING_VERSION": all_matches("native/iosapp/project.yml", r'MARKETING_VERSION:\s*"([^"]+)"')},
    "android": {"build.gradle.kts versionName default": all_matches("native/android/app/build.gradle.kts", r'ANDROID_VERSION_NAME"\)\s*\?:\s*"([^"]+)"')},
}

# The newest section of each platform in the changelog (they are written newest first).
top = {}
for m in re.finditer(r"^###\s+(Analyzer|iOS|Android)\s+v(\d+\.\d+\.\d+)", read("CHANGELOG.md"), re.M | re.I):
    top.setdefault(m.group(1).lower(), m.group(2))

for plat, sources in code.items():
    values = set()
    for label, found in sources.items():
        if not found:
            bad.append(f"{plat}: no version found in {label}")
        values.update(found)
        if len(set(found)) > 1:
            bad.append(f"{plat}: {label} has different versions {sorted(set(found))}")
    if len(values) > 1:
        bad.append(f"{plat}: the code has more than one version: {sorted(values)}")
    elif values:
        v = next(iter(values))
        if plat not in top:
            bad.append(f"{plat}: CHANGELOG.md has no '### {plat} vX.Y.Z' section")
        elif top[plat] != v:
            bad.append(f"{plat}: code says {v} but the newest CHANGELOG section is {top[plat]}")

if mode == "--release":
    values = set()
    for found in code[platform].values():
        values.update(found)
    if values != {version}:
        bad.append(f"{platform}: tag/version {version} does not match the code version {sorted(values)}")
    script = root / "native/scripts/sync-release-notes.sh"
    r = subprocess.run([str(script), "--users", version, platform], capture_output=True, text=True, cwd=root)
    if r.returncode != 0:
        bad.append(f"{platform} {version} has no CHANGELOG section with user notes: {r.stderr.strip()}")
    else:
        text = read("CHANGELOG.md")
        sec = re.search(r"^###\s+%s\s+v%s\b.*?(?=^###\s|^##\s|\Z)" % (platform if platform != "ios" else "iOS", re.escape(version)), text, re.M | re.I | re.S)
        if not sec or "#### For users" not in sec.group(0):
            bad.append(f"{platform} {version}: the section needs a '#### For users' list")

for b in bad:
    print("ERROR: " + b, file=sys.stderr)
sys.exit(1 if bad else 0)
PY

if [[ "$FAILED" -ne 0 ]]; then echo "Release notes check FAILED" >&2; exit 1; fi
echo "Release notes check passed${MODE:+ ($PLATFORM $VERSION)}"
