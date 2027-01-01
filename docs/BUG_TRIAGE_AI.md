# Bug Reporting & AI-Assisted Triage Guide

## For Users: How to Report a Bug

The fastest way is directly inside RoonSage:

1. Open the WebApp (`http://<your-server>:5767`).
2. Click **Report bug** in the bottom-left sidebar footer (or open `⌘K` → **Report a bug**, or **Settings → System → Report a bug**).
3. Describe what went wrong and how to reproduce it. RoonSage **automatically strips** `/Users/<name>/`, `/Volumes/<vol>/`, tokens, API keys, and private IPs before generating the report.
4. Click **Copy & open GitHub issue** and paste the report into the new issue at:
   https://github.com/Georgemvp/roonsage/issues/new?template=bug_report.md

> For security vulnerabilities, **do not** open a public issue — use GitHub Security Advisories as described in [`SECURITY.md`](../SECURITY.md).

---

## For Maintainers: Copy-Paste Claude / Gemini Bug-Fix Prompt

Paste any GitHub issue (or click **Copy AI prompt (Claude / Gemini)** inside RoonSage) with this prompt:

```text
You are maintaining RoonSage at /Users/casper/roonsage.
1. Read ARCHITECTURE.md, GEMINI.md / CLAUDE.md, and locate the suspect files via the Fast AI Bug-Triage Map.
2. Treat the report below as a hypothesis — trace evidence to exact file:line first.
3. Reproduce the bug with a focused Swift unit test or Playwright browser test.
4. Fix minimally without weakening existing tests, keeping EN + NL localization parity and privacy redaction.
5. Update CHANGELOG.md (under ### Unreleased) and run native/scripts/sync-release-notes.sh.
6. Verify with:
   - ./native/scripts/check-localization.sh --strict
   - DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path native/RoonProtocol
   - DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ROONSAGE_CLAP_CPU_ONLY=1 swift test --package-path native/RoonSage
   - DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build --package-path native/RoonSage -c release -Xswiftc -strict-concurrency=complete --product RoonSageAnalyzerApp
   - cd native/webtests && CHROMIUM="$(find ~/Library/Caches/ms-playwright -name chrome-headless-shell -type f 2>/dev/null | head -n 1)" npm test
7. Commit locally on a feature/fix branch and DO NOT push until I approve.

<PASTE BUG REPORT HERE>
```

---

## Privacy Checklist Before Sharing Any Raw Export
- No `/Users/<name>/` or `/Volumes/<drive>/` paths
- No `?token=...`, `X-Plex-Token`, `Bearer ...`, or `sk-...` API keys
- No real listening logs, emails, or personal LAN/Tailscale IPs
- In-app **Report a bug** (`GET /api/diagnostics/bundle`) handles all of these automatically.
