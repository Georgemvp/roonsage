# RoonSage — guide for any coding agent

Works for Claude Code, Gemini, Codex and Cursor. This file holds the rules. The rest is one step away and not repeated:

- Where things live, and the triage map from symptom to files to tests: [`ARCHITECTURE.md`](ARCHITECTURE.md)
- Which checks to run, and how: [`docs/COMMANDS.md`](docs/COMMANDS.md)
- Bug reports and the fix prompt: [`docs/BUG_TRIAGE_AI.md`](docs/BUG_TRIAGE_AI.md)
- API: [`docs/API.md`](docs/API.md). Security policy: [`SECURITY.md`](SECURITY.md)
- Claude Code has its own guardrails in [`CLAUDE.md`](CLAUDE.md)

## Rules

1. Never weaken, skip or delete a test to make a check pass.
2. Never run `git push` unless the person you work for asks for it. Never delete files or branches without their approval.
3. Keep English and Dutch in step (the Swift catalogues, and `js/lang/en.js` with `js/lang/nl.js`).
4. Every user-visible change adds a short plain line under `### Unreleased` in `CHANGELOG.md`, as `docs/COMMANDS.md` says.
5. Run the checks for the part you changed, and quote the output.
6. Never log or commit keys, tokens or real library paths. Use the redactors for anything that gets shared.
7. Change the doc that names a file when you rename the file: `native/scripts/check-docs.sh` checks it.
