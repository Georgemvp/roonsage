# PROJECT.md — RoonSage project rules

See [`ARCHITECTURE.md`](../../ARCHITECTURE.md) for the full topology, SPM target graph, and fast AI bug-triage map.

## Repository structure (READ FIRST)
- **`native/RoonSage/`** — Unified Swift package (macOS 14 / iOS 17 / Linux):
  - Libraries: `RoonSageCore`, `RoonSageUI`, `RoonSageLocalization`, `AudioAnalysis`, `CLAPEngine`, `AnalyzerCore`, `RoonSageWebApp`, `COnnxRuntime`.
  - Executables: `RoonSageAnalyzerApp` (macOS GUI server & analyzer), `roonsage-server` (headless Linux/Docker server), `roonsage-analyzer` (CLI), `roonsage-mcp` (Claude Desktop MCP).
- **`native/RoonProtocol/`** — Platform-independent Roon MOO/1 WebSocket + SOOD discovery package.
- **`native/iosapp/`** — Active native iOS client (XcodeGen `project.yml`, never hand-edit `.xcodeproj`).
- **`native/webtests/`** — Playwright browser tests against `fixtures.json` (`server.mjs`).
- **`native/scripts/`** — Release, localization, release-note sync, version sync, and local check scripts.
- **`Dockerfile` / `docker-compose.yml`** — Multi-arch Linux server container (`linux/amd64` + `linux/arm64`, non-root `USER roonsage`).
- **`docs/`** — `STATE.md`, `API.md`, `BUG_TRIAGE_AI.md`, `DOCKER.md`, audits, and guardrails.

## Roon API constraints
Product/domain constraints (NOT bugs — work around them):
- **No user ratings:** Roon exposes no `user_rating`.
- **No play counts via Roon:** Local play counts come from `listening_history` / `roon_play_events`.
- **No playlist creation via Roon Extension API:** Export `.m3u8` playlists (`RoonM3U8Exporter`) into a Roon watched folder, or save directly to Plex in `Plex + Roon` mode.
- **No direct track queries:** Library reads walk Browse hierarchy (Root → Library → Albums → tracks per album).
- **Subtitle parsing is fragile:** `"Artist • Year • Genre"` split on `•` may miss fields.
- **ARC zones invisible:** Roon ARC playback is not observable via the Extension API.
- **Single-session Browse API:** Concurrent browse calls interfere; serialize Browse sequences.
- **Ephemeral global search keys:** `hierarchy: "search"` keys expire on subsequent browse/search mutations.

## Native build & release
- **Tests:**
  - `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path native/RoonProtocol`
  - `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ROONSAGE_CLAP_CPU_ONLY=1 swift test --package-path native/RoonSage`
- **Strict release sanity:** `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build --package-path native/RoonSage -c release -Xswiftc -strict-concurrency=complete --product RoonSageAnalyzerApp`
- **Localization gate:** `./native/scripts/check-localization.sh --strict`
- **Browser tests:** `cd native/webtests && CHROMIUM="$(find ~/Library/Caches/ms-playwright -name chrome-headless-shell -type f 2>/dev/null | head -n 1)" npm test`
- **All local checks:** `native/scripts/check-local.sh HEAD --no-report`
- **Release DMGs:** `native/scripts/build-analyzer-release.sh [version]` (tag namespace: `analyzer-vX.Y.Z`; iOS tag namespace: `ios-vX.Y.Z`).
- **Release notes & version sync:** Update `CHANGELOG.md`, run `native/scripts/sync-release-notes.sh` and `native/scripts/sync-version.sh <X.Y.Z>`.

## Runtime topology
- `RoonSage Analyzer.app` (macOS) / `roonsage-server` (Linux Docker) runs both servers:
  - **:5767** (`LibraryShareServer`) — Unified `/api/*`, WebApp (`/`), SSE (`/api/events`), Roon extension.
  - **:5766** (`AnalyzerCore/HTTPServer`) — Feature/embedding API, audio/artwork/lyrics, `/diagnostics`.
- Local macOS Analyzer installs must be **Developer-ID signed** (ad-hoc builds hang on Keychain ACL prompts).
- Clients discover the server via Bonjour `_roonsage._tcp` + `/health`.
