#!/usr/bin/env bash
# Keeps fallbackVersion, AnalyzerUpdater default, and index.html CSS cache-busters in sync (exits 1 if one is missing).
# Then add the "### Analyzer vX.Y.Z" section to CHANGELOG.md; check-release-notes.sh checks all of it.
#   native/scripts/sync-version.sh 3.22.1
set -euo pipefail

VER="${1:-}"
if [[ ! "$VER" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Usage: $0 <X.Y.Z>" >&2
  exit 1
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

python3 - "$ROOT" "$VER" << 'PY'
import re, sys
from pathlib import Path

root = Path(sys.argv[1])
ver = sys.argv[2]

files = [
    (root / "native/RoonSage/Sources/RoonSageCore/Server/UnifiedAPIRouter.swift",
     r'public static let fallbackVersion = "[^"]+"',
     f'public static let fallbackVersion = "{ver}"'),
    (root / "native/RoonSage/Sources/RoonSageAnalyzerApp/AnalyzerUpdater.swift",
     r'CFBundleShortVersionString"\] as\? String \?\? "[^"]+"',
     f'CFBundleShortVersionString"] as? String ?? "{ver}"'),
    (root / "native/RoonSage/Sources/RoonSageWebApp/Resources/index.html",
     r'\?v=[0-9]+\.[0-9]+\.[0-9]+',
     f'?v={ver}'),
]

missing = False
for path, pattern, repl in files:
    src = path.read_text(encoding="utf-8")
    updated, count = re.subn(pattern, repl, src)
    if count == 0:
        # A silent miss leaves one file on the old version, so this fails the run.
        print(f"ERROR: pattern not found in {path}", file=sys.stderr)
        missing = True
    else:
        path.write_text(updated, encoding="utf-8")
        print(f"Updated {path.relative_to(root)} ({count} replacement{'s' if count != 1 else ''}) -> {ver}")

if missing:
    sys.exit(1)
PY
