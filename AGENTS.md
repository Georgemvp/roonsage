# RoonSage — Shared AI Agent Guide

Canonical instructions for **any** coding agent (Claude Code, Gemini, Codex, Cursor).

- **Architecture & Bug-Triage Map:** [`ARCHITECTURE.md`](ARCHITECTURE.md)
- **Bug Reporting & AI Debugging Prompts:** [`docs/BUG_TRIAGE_AI.md`](docs/BUG_TRIAGE_AI.md)
- **Claude Code Guardrails:** [`CLAUDE.md`](CLAUDE.md)
- **Gemini Instructions:** [`GEMINI.md`](GEMINI.md)
- **API Reference:** [`docs/API.md`](docs/API.md)
- **Security Policy:** [`SECURITY.md`](SECURITY.md)

## Non-Negotiable Rules
1. Never weaken, skip, or delete tests to make checks pass.
2. Never run `git push` unless the user explicitly asks to push.
3. Never delete files or branches without explicit approval.
4. Keep EN + NL localization parity (`check-localization.sh --strict` and `js/i18n.js`).
5. Update `CHANGELOG.md` + run `native/scripts/sync-release-notes.sh` whenever shipping features or fixes.
6. Run `check-localization.sh --strict`, `swift test` (with `ROONSAGE_CLAP_CPU_ONLY=1`), release build (`-Xswiftc -strict-concurrency=complete`), and `native/webtests` (`npm test`) after changes.
