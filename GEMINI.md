# RoonSage — Gemini Maintainer Instructions

Read [`ARCHITECTURE.md`](ARCHITECTURE.md) and [`docs/BUG_TRIAGE_AI.md`](docs/BUG_TRIAGE_AI.md) before changing code.

## Project Facts
- **Primary product:** Native Swift package (`native/RoonSage`, macOS 14 / iOS 17 / Linux) + `native/RoonProtocol` + bundled zero-build ES6 WebApp (`native/RoonSage/Sources/RoonSageWebApp`) + Linux Docker server (`roonsage-server`).
- **Hard invariants:**
  - Never add `CLAPEngine` as a dependency of `RoonSageCore` or `RoonSageUI`.
  - Never import `AppKit` in shared modules (`RoonProtocol`, `AudioAnalysis`, `RoonSageCore`, `RoonSageUI`, `AnalyzerCore`).
  - Keep **English + Dutch** localization in sync (`en.lproj` + `nl.lproj`, and both `EN` + `NL` in `js/i18n.js`). Keep the `const NL = {` delimiter in `js/i18n.js`.
  - Update `CHANGELOG.md` and run `native/scripts/sync-release-notes.sh` for user-visible changes.
  - Keep `native/scripts/sync-version.sh <X.Y.Z>` aligned when bumping versions.

## 5-Step AI Bug-Fix Workflow
1. **Locate:** Look up the failing tab, route, or symptom in `ARCHITECTURE.md` → *Fast AI Bug-Triage Map*.
2. **Reproduce:** Write or run the smallest failing Swift test or Playwright test first.
3. **Fix minimally:** Edit only the files needed; never weaken or delete existing tests or lint rules.
4. **Verify:** Run the relevant gates below and quote fresh command output:
   ```bash
   ./native/scripts/check-localization.sh --strict
   DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path native/RoonProtocol
   DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ROONSAGE_CLAP_CPU_ONLY=1 swift test --package-path native/RoonSage
   DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build --package-path native/RoonSage -c release -Xswiftc -strict-concurrency=complete --product RoonSageAnalyzerApp
   cd native/webtests && CHROMIUM="$(find ~/Library/Caches/ms-playwright -name chrome-headless-shell -type f 2>/dev/null | head -n 1)" npm test
   ```
5. **Report:** Commit locally only when asked; **never run `git push`** unless explicitly requested. Never kill processes by image name — use `lsof -ti :PORT`.

## Key Endpoints & Safety
- `:5767` (`LibraryShareServer`): Unified `/api/*`, WebApp static shell, SSE (`/api/events`), Roon extension.
- `:5766` (`AnalyzerCore/HTTPServer`): Audio feature API, artwork, lyrics, `/diagnostics`.
- Never log or commit API keys, tokens, `.env`, or real user library paths. Use `AnalyzerDiagnostics.redactForSharing` / `UnifiedAPIRouter.redactForSharing` for shareable exports.
