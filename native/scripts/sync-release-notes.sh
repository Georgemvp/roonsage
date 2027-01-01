#!/usr/bin/env bash
# Reads CHANGELOG.md and
#   - writes native/RoonSage/Sources/RoonSageWebApp/Resources/release-notes.json (the What's New window), or
#   - prints one version as Markdown for a GitHub release, or just its "For users" list for a store.
#
#   native/scripts/sync-release-notes.sh                      write release-notes.json
#   native/scripts/sync-release-notes.sh --extract 3.23.0     whole section, for GitHub Releases
#   native/scripts/sync-release-notes.sh --users 1.9.0 ios    only the "For users" list, for TestFlight / Play
#   native/scripts/sync-release-notes.sh --lint               check the sections (used by check-release-notes.sh)
#
# A section heading is "### Analyzer v3.23.0 — Title (2027-01-01)", "### iOS v1.9.0 — ..." or
# "### Android v1.0.0 — ...", plus "### Unreleased". Inside it:
#   #### For users        short, plain sentences: these become What's New and the store notes
#   #### For maintainers  details that stay on GitHub
# Older sections without those parts stay valid: all their bullets count as user notes.
# The optional last argument is analyzer (default), ios or android.
# RELEASE_NOTES_OUT can point the JSON somewhere else (the check uses that to compare).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CHANGELOG="$ROOT/CHANGELOG.md"
OUT="${RELEASE_NOTES_OUT:-$ROOT/native/RoonSage/Sources/RoonSageWebApp/Resources/release-notes.json}"

python3 -I - "$CHANGELOG" "$OUT" "${1:-}" "${2:-}" "${3:-}" << 'PY'
import json, re, sys
from pathlib import Path

changelog_path = Path(sys.argv[1])
out_path = Path(sys.argv[2])
flag = sys.argv[3]
target_ver = sys.argv[4]
target_platform = (sys.argv[5] or "analyzer").lower()

MAX_USER_CHARS = 180   # one sentence a layperson reads in the What's New window
MAX_USER_BULLETS = 10
PLATFORM_NAMES = {"analyzer": "RoonSage Analyzer", "ios": "RoonSage for iOS", "android": "RoonSage for Android"}

header_re = re.compile(r"^###\s+(.+)$")
ver_re = re.compile(
    r"^(Analyzer|iOS|Android)\s+v(\d+\.\d+\.\d+)(?:\s*[—-]\s*(.+?))?(?:\s*\((\d{4}-\d{2}-\d{2})\))?$",
    re.IGNORECASE,
)
part_re = re.compile(r"^####\s+(.+?)\s*$")

sections = []
current = None
part = None
for line in changelog_path.read_text(encoding="utf-8").splitlines():
    m = header_re.match(line)
    if m:
        heading = m.group(1).strip()
        part = None
        if heading.lower() == "unreleased":
            current = {"platform": None, "version": "Unreleased", "title": "Upcoming changes", "date": ""}
        else:
            vm = ver_re.match(heading)
            if vm:
                current = {"platform": vm.group(1).lower(), "version": vm.group(2),
                           "title": (vm.group(3) or "").strip(), "date": (vm.group(4) or "").strip()}
            else:
                # Any other ### heading (for example a themed list) is not a release.
                current = {"platform": "other", "version": heading, "title": "", "date": ""}
        current.update({"raw": [], "users": [], "all": [], "has_users_part": False})
        sections.append(current)
        continue
    if current is None:
        continue
    if line.startswith("## "):
        current = None
        continue
    pm = part_re.match(line)
    if pm:
        name = pm.group(1).strip().lower()
        part = "users" if name == "for users" else ("maintainers" if name == "for maintainers" else "other")
        if part == "users":
            current["has_users_part"] = True
        current["raw"].append(line)
        continue
    current["raw"].append(line)
    stripped = line.strip()
    if line.startswith("- "):
        clean = re.sub(r"\*\*(.+?)\*\*", r"\1", stripped[2:])
        clean = re.sub(r"`([^`]+)`", r"\1", clean)
        current["all"].append(clean)
        if part == "users":
            current["users"].append(stripped[2:].strip())

def highlights(section):
    # New style: only the "For users" bullets. Old style: every bullet.
    return section["users"] if section["has_users_part"] else section["all"]

def find(platform, version):
    return next((s for s in sections if s["platform"] == platform and s["version"] == version), None)

if flag == "--lint":
    errors = []
    seen = set()
    for s in sections:
        if s["platform"] in (None, "other"):
            if s["platform"] is None and s["has_users_part"]:
                pass
            else:
                continue
        label = "Unreleased" if s["platform"] is None else f"{s['platform']} v{s['version']}"
        key = (s["platform"], s["version"])
        if key in seen:
            errors.append(f"{label}: this version has two sections")
        seen.add(key)
        if not s["has_users_part"]:
            continue  # old style, kept valid as it is
        if not s["users"] and s["platform"] is not None:
            errors.append(f"{label}: the 'For users' list is empty")
        if len(s["users"]) > MAX_USER_BULLETS:
            errors.append(f"{label}: {len(s['users'])} user notes, at most {MAX_USER_BULLETS}")
        for b in s["users"]:
            if len(b) > MAX_USER_CHARS:
                errors.append(f"{label}: a user note is {len(b)} characters, at most {MAX_USER_CHARS}: {b[:60]}...")
            if "`" in b:
                errors.append(f"{label}: a user note has code formatting (backticks): {b[:60]}...")
    for e in errors:
        print("ERROR: " + e, file=sys.stderr)
    sys.exit(1 if errors else 0)

if flag in ("--extract", "--users"):
    if not target_ver:
        print(f"Usage: sync-release-notes.sh {flag} <version> [analyzer|ios|android]", file=sys.stderr)
        sys.exit(2)
    if target_platform not in PLATFORM_NAMES:
        print(f"ERROR: unknown platform {target_platform}", file=sys.stderr)
        sys.exit(2)
    match = find(target_platform, target_ver)
    if not match:
        print(f"ERROR: No '### {target_platform} v{target_ver}' section found in CHANGELOG.md", file=sys.stderr)
        sys.exit(1)
    if flag == "--users":
        if not highlights(match):
            print(f"ERROR: the section for {target_platform} v{target_ver} has no user notes", file=sys.stderr)
            sys.exit(1)
        print("\n".join(f"- {h}" for h in highlights(match)))
        sys.exit(0)
    title = f"{PLATFORM_NAMES[target_platform]} v{match['version']}" + (f" — {match['title']}" if match["title"] else "")
    body = "\n".join(match["raw"]).strip()
    print(f"## {title}\n\n{body}\n")
    sys.exit(0)

if flag:
    print(f"ERROR: unknown option {flag}", file=sys.stderr)
    sys.exit(2)

# The What's New window shows the server (analyzer) releases that have notes. Unreleased work is not shown.
entries = [
    {
        "version": s["version"],
        "title": s["title"],
        "date": s["date"],
        "highlights": highlights(s)[:12],
    }
    for s in sections
    if s["platform"] == "analyzer" and highlights(s)
][:12]

payload = {
    "releases_url": "https://github.com/Georgemvp/roonsage/releases",
    "entries": entries,
}
out_path.write_text(json.dumps(payload, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
print(f"Wrote {len(entries)} release-note entries to {out_path}")
PY
