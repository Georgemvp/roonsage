#!/usr/bin/env bash
# Generates native/RoonSage/Sources/RoonSageWebApp/Resources/release-notes.json from CHANGELOG.md,
# or extracts a single version section as Markdown for GitHub Releases:
#   native/scripts/sync-release-notes.sh
#   native/scripts/sync-release-notes.sh --extract 3.22.1
set -euo pipefail

ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
CHANGELOG="$ROOT/CHANGELOG.md"
OUT="$ROOT/native/RoonSage/Sources/RoonSageWebApp/Resources/release-notes.json"

python3 - "$CHANGELOG" "$OUT" "${1:-}" "${2:-}" << 'PY'
import json, re, sys
from pathlib import Path

changelog_path = Path(sys.argv[1])
out_path = Path(sys.argv[2])
flag = sys.argv[3] if len(sys.argv) > 3 else ""
target_ver = sys.argv[4] if len(sys.argv) > 4 else ""

text = changelog_path.read_text(encoding="utf-8")
sections = []
current = None

header_re = re.compile(r"^###\s+(.+)$")
ver_re = re.compile(r"(?:Analyzer\s+v)?(\d+\.\d+\.\d+)(?:\s*[—-]\s*(.+?))?(?:\s*\((\d{4}-\d{2}-\d{2})\))?$", re.IGNORECASE)

for line in text.splitlines():
    m = header_re.match(line)
    if m:
        heading = m.group(1).strip()
        if heading.lower() == "unreleased":
            current = {"version": "Unreleased", "title": "Upcoming changes", "date": "", "highlights": [], "raw": []}
        else:
            vm = ver_re.match(heading)
            if vm:
                current = {
                    "version": vm.group(1),
                    "title": (vm.group(2) or "").strip(),
                    "date": (vm.group(3) or "").strip(),
                    "highlights": [],
                    "raw": [],
                }
            else:
                current = {"version": heading, "title": "", "date": "", "highlights": [], "raw": []}
        sections.append(current)
        continue
    if current is None:
        continue
    if line.startswith("## "):
        current = None
        continue
    current["raw"].append(line)
    stripped = line.strip()
    if stripped.startswith("- "):
        clean = re.sub(r"\*\*(.+?)\*\*", r"\1", stripped[2:])
        clean = re.sub(r"`([^`]+)`", r"\1", clean)
        current["highlights"].append(clean)

if flag == "--extract":
    if not target_ver:
        print("Usage: sync-release-notes.sh --extract <version>", file=sys.stderr)
        sys.exit(2)
    match = next((s for s in sections if s["version"] == target_ver), None)
    if not match:
        print(f"ERROR: No ### section for version {target_ver} found in CHANGELOG.md", file=sys.stderr)
        sys.exit(1)
    title = f"RoonSage Analyzer v{match['version']}" + (f" — {match['title']}" if match["title"] else "")
    body = "\n".join(match["raw"]).strip()
    print(f"## {title}\n\n{body}\n")
    sys.exit(0)

entries = [
    {
        "version": s["version"],
        "title": s["title"],
        "date": s["date"],
        "highlights": s["highlights"][:12],
    }
    for s in sections
    if s["highlights"]
][:12]

payload = {
    "releases_url": "https://github.com/Georgemvp/roonsage/releases",
    "entries": entries,
}
out_path.write_text(json.dumps(payload, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
print(f"Wrote {len(entries)} release-note entries to {out_path}")
PY
