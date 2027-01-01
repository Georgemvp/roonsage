#!/usr/bin/env bash
# The docs that tell a person or an AI where things are must not name anything that does not exist.
#   native/scripts/check-docs.sh
#
# For ARCHITECTURE.md, docs/COMMANDS.md, CLAUDE.md, GEMINI.md, AGENTS.md, CONTRIBUTING.md, docs/BUG_TRIAGE_AI.md,
# docs/MOBILE_RELEASE.md and the pull request template it checks that
#   1. every file, folder and script they name exists (in backticks, in code blocks and in links);
#   2. every test class in backticks is declared in a test folder;
#   3. they hold no personal paths (/Users/name) and, apart from docs/COMMANDS.md, no copies of its commands;
#   4. GEMINI.md, AGENTS.md and docs/BUG_TRIAGE_AI.md point to ARCHITECTURE.md and docs/COMMANDS.md.
# ROOT can point at another copy of the repository (the tests of this script use that).
set -uo pipefail
ROOT="${ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"

python3 -I - "$ROOT" <<'PY'
import os, re, sys
from pathlib import Path

root = Path(sys.argv[1])
DOCS = ["ARCHITECTURE.md", "docs/COMMANDS.md", "CLAUDE.md", "GEMINI.md", "AGENTS.md", "CONTRIBUTING.md",
        "docs/BUG_TRIAGE_AI.md", "docs/MOBILE_RELEASE.md", ".github/PULL_REQUEST_TEMPLATE.md",
        "native/README.md", "native/android/README.md", "docs/PRIVACY.md", "docs/STORE_LISTING.md"]
POINTERS = ["GEMINI.md", "AGENTS.md", "docs/BUG_TRIAGE_AI.md"]
NO_COMMANDS = [d for d in DOCS if d != "docs/COMMANDS.md"]
COMMAND_RE = re.compile(r"swift (test|build)|npm (test|ci)\b|xcodebuild|xcodegen generate|\bgradle ")
EXTS = ("swift", "kt", "kts", "js", "mjs", "md", "sh", "yml", "yaml", "json", "py", "plist", "xcprivacy", "strings", "html", "css", "xml")
SKIP_DIRS = {".git", "node_modules", ".build", "build", "DerivedData"}

paths, dirs = set(), set()
for base, dnames, fnames in os.walk(root):
    dnames[:] = [d for d in dnames if d not in SKIP_DIRS]
    rel_base = Path(base).relative_to(root).as_posix()
    if rel_base != ".":
        dirs.add(rel_base)
    for f in fnames:
        paths.add(f if rel_base == "." else f"{rel_base}/{f}")
roots = {p.split("/")[0] for p in paths} | {"Sources", "Tests"}

def exists(token):
    t = token
    if "*" in t:
        t = t.split("*")[0]
    t = t.rstrip("/")
    if not t:
        return True
    if t in paths or t in dirs:
        return True
    suffix = "/" + t
    if any(p.endswith(suffix) for p in paths) or any(d.endswith(suffix) for d in dirs):
        return True
    return any(("/" + t + "/") in ("/" + p) for p in paths)

TOKEN_SPLIT = re.compile(r"[\s`'\"(),;<>\[\]]+")
PATHISH = re.compile(r"^[A-Za-z0-9_.@+-]+(/[A-Za-z0-9_.@+*-]+)*/?\*{0,2}$")

def candidates(text):
    tokens = set()
    for m in re.finditer(r"\]\(([^)\s]+)\)", text):       # markdown link targets
        tokens.add(m.group(1))
    for m in re.finditer(r"`([^`\n]+)`", text):           # inline code
        tokens.update(TOKEN_SPLIT.split(m.group(1)))
    for m in re.finditer(r"```.*?```", text, re.S):       # code blocks
        tokens.update(TOKEN_SPLIT.split(m.group(0)))
    return tokens

def clean(tok):
    tok = tok.strip().rstrip(".:,;!?")
    tok = tok.split("#")[0].split("?")[0]
    while tok.startswith("./") or tok.startswith("../"):
        tok = tok.split("/", 1)[1]
    return tok

errors = []
for doc in DOCS:
    p = root / doc
    if not p.exists():
        errors.append(f"{doc}: the file itself is missing")
        continue
    text = p.read_text(encoding="utf-8")
    # 1. paths
    for raw in sorted(candidates(text)):
        tok = clean(raw)
        if not tok or "://" in tok or tok.startswith(("/", "~", "-", "$", "#", "mailto:")):
            continue
        if any(c in tok for c in "$={}|\\:&@") and not tok.endswith(EXTS):
            continue
        if not PATHISH.match(tok) or tok.startswith("."):
            if not tok.startswith(".github/"):
                continue
        ext = tok.rsplit(".", 1)[-1] if "." in tok.rsplit("/", 1)[-1] else ""
        first = tok.split("/")[0]
        has_slash = "/" in tok
        pathlike = (has_slash and (first in roots or ext in EXTS)) or (not has_slash and ext in EXTS)
        if not pathlike:
            continue
        if re.search(r"[A-Z]\.[A-Z]$|X\.Y\.Z", tok):      # placeholders such as vX.Y.Z
            continue
        if not exists(tok):
            errors.append(f"{doc}: names '{tok}', which does not exist")
    # 2. test classes
    for m in re.finditer(r"`([A-Z][A-Za-z0-9]*Tests?)`", text):
        name = m.group(1)
        decl = re.compile(r"\b(class|struct|actor|object)\s+%s\b" % re.escape(name))
        found = False
        for tp in paths:
            if tp.endswith((".swift", ".kt")) and ("/Tests/" in "/" + tp or "/src/test/" in tp or "UITests/" in tp):
                if decl.search((root / tp).read_text(encoding="utf-8", errors="ignore")):
                    found = True
                    break
        if not found:
            errors.append(f"{doc}: names the test class '{name}', which is not declared in any test folder")
    # 3. personal paths
    for m in re.finditer(r"/(Users|home)/[A-Za-z][\w.-]*/", text):
        if "<" not in m.group(0):
            errors.append(f"{doc}: has a personal path '{m.group(0)}'")
    # 3b. commands live in docs/COMMANDS.md only
    if doc in NO_COMMANDS:
        for i, line in enumerate(text.splitlines(), 1):
            if COMMAND_RE.search(line):
                errors.append(f"{doc}:{i}: repeats a command; it belongs in docs/COMMANDS.md only: {line.strip()[:70]}")

# 4. pointers
for doc in POINTERS:
    p = root / doc
    if p.exists():
        text = p.read_text(encoding="utf-8")
        for need in ("ARCHITECTURE.md", "docs/COMMANDS.md" if doc != "docs/BUG_TRIAGE_AI.md" else "COMMANDS.md"):
            if need not in text:
                errors.append(f"{doc}: does not point to {need}")

for e in errors:
    print("ERROR: " + e, file=sys.stderr)
if errors:
    print(f"Docs check FAILED ({len(errors)} problems)", file=sys.stderr)
    sys.exit(1)
print("Docs check passed")
PY
