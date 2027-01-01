# RoonSage Architecture & AI Bug-Triage Map

This document is the single source of truth for **human contributors, Claude, and Gemini** working on RoonSage.

## System Topology

```text
┌─────────────────────────────────────────────────────────────────────────┐
│ RoonSage Analyzer.app (macOS 14+)  /  roonsage-server (Linux Docker)   │
│                                                                         │
│  ┌──────────────────────────────┐   ┌────────────────────────────────┐  │
│  │ AnalyzerCore (:5766)         │   │ LibraryShareServer (:5767)     │  │
│  │ • Audio decoding (ffmpeg /   │   │ • Unified /api/* + SSE POST    │  │
│  │   AVFoundation)              │◄──┤ • Static WebApp (/) + sw.js    │  │
│  │ • BPM / HPCP Key / LUFS      │in-│ • Single Roon extension (MOO)  │  │
│  │ • Core ML / ONNX CLAP        │pro│ • Taste v2 / Smart-AI Mixes    │  │
│  │ • AnalyzerDiagnostics        │ces│ • Auth + roonsage_session      │  │
│  └──────────────────────────────┘   └────────────────────────────────┘  │
└─────────────────────────────────────────────────────────────────────────┘
         ▲                           ▲                         ▲
         │ :5766                     │ :5767 (LAN/VPN/TLS)     │ :5767
   [CLI / Diagnostics]     [RoonSageWebApp (PWA)]     [native/iosapp &
                                                        native/android]
```

## Swift Package Targets (`native/RoonSage/Package.swift`)

| Target | Responsibility | Hard Invariants |
|---|---|---|
| `RoonProtocol` | Roon MOO/1 WebSocket + SOOD discovery | Platform-independent (macOS, iOS, Linux) |
| `AudioAnalysis` | Track identity, Camelot, FFT shims, `HostHeader`, `URLSafety`, `AuthThrottler`, `LinearAlgebra` | Zero ML models, zero AppKit |
| `CLAPEngine` | Core ML (macOS) / ONNX (Linux) CLAP inference, audio decoding | **NEVER** depended on by `RoonSageCore` or `RoonSageUI` (~746 MB) |
| `AnalyzerCore` | `FeatureStore` (`analyzer.db`), pipeline workers, `HTTPServer` (`:5766`), `CalibrationTrainer`, `AnalyzerDiagnostics` | No AppKit |
| `RoonSageCore` | `DatabaseManager` (`library.db`, GRDB), `RoonClient`, `LibraryShareServer` (`:5767`), `UnifiedAPIRouter`, `SmartMixGenerator`, `TasteModelV2`, `DJHost`, `EnrichmentBrowser`, `PlaybackEventHub` | No AppKit, no `CLAPEngine` |
| `RoonSageLocalization` | EN + NL `.strings` catalogues (`en.lproj` / `nl.lproj`) | Exact key parity enforced by `check-localization.sh --strict` |
| `RoonSageUI` | Shared SwiftUI views for `native/iosapp` | No `CLAPEngine`, no `RoonSageWebApp` |
| `RoonSageWebApp` | Zero-build ES6 WebApp (`index.html`, `themes.css`, `css/*`, `js/*`, `sw.js`, `release-notes.json`) | Only linked by `RoonSageAnalyzerApp` & `RoonSageServer` |
| `RoonSageAnalyzerApp` | macOS GUI app (menu bar, onboarding, diagnostics, auto-updater) | Developer-ID signed for local Keychain |
| `RoonSageServer` | Headless Linux/Docker executable (`Dockerfile`, non-root `USER roonsage`) | Uses `ROONSAGE_DATA_DIR` |
| `RoonSageAnalyzer` | CLI tool (`roonsage-analyzer`) | `stats`, `diagnostics`, `analyze`, `serve`, `backup` |
| `RoonSageMCP` | MCP server for Claude Desktop (`roonsage-mcp`) | stdio JSON-RPC |

## Key Invariants

1. **Library-first:** Every track in a mix or playlist exists in the user's library or on Qobuz — never hallucinated. Discover may show music that is not there yet, and then marks it (`available: false`).
2. **EN + NL Parity:**
   - Swift `LS("...")` keys must exist in both `en.lproj` and `nl.lproj` (`native/scripts/check-localization.sh --strict`).
   - WebApp keys must exist in both `js/lang/en.js` and `js/lang/nl.js` (`web.test.mjs` compares the two; `js/i18n.js` loads only the language in use).
3. **Browser-test Fixtures:** Any new `GET /api/...` called on page load must be added to `native/webtests/fixtures.json`.
4. **Release Notes:** Every user-visible change adds a short plain line under `### Unreleased` in `CHANGELOG.md` ("For users"), then runs `native/scripts/sync-release-notes.sh` to regenerate `release-notes.json`. `native/scripts/check-release-notes.sh` runs on every pull request.
5. **Security:** Remote clients authenticate via `X-RoonSage-Token` (mutations & `/settings`) or signed `HttpOnly; SameSite=Strict` `roonsage_session` cookie (read-only media `/api/art/*`, `/api/audio/*`). Management routes never bypass auth on loopback or `TrustedNetwork`.

## Fast AI Bug-Triage Map (Symptom → Files → Tests)

| Symptom / Area | WebApp Files | Backend / Swift Files | Primary Tests |
|---|---|---|---|
| **AI Studio / Mixes (`#maken`)** | `js/mixes.js`, `css/studio.css` | `Curator/SmartMixGenerator.swift`, `Curator/MixKnowledge.swift`, `Curator/MixPool.swift`, `Curator/RunLogStore.swift`, `Server/MixProgress.swift`, `LLMClient.swift`, `Server/Routes+Mixes.swift` | `UnifiedMixTests`, `UnifiedCuratorTests`, `Audit4MixTests`, `web.test.mjs` |
| **Onboarding / First Run** | `js/onboarding.js`, `js/pair.js` | `RoonSageAnalyzerApp/OnboardingWizardView.swift`, `Server/Routes+RoonAndLibrary.swift` | `AuditWave1Tests`, `web.test.mjs` |
| **Pairing / 401 / Art & Audio** | `js/api.js`, `js/pair.js`, `js/device.js` | `LibraryShareServer.swift`, `Auth/SecretsEnvelope.swift`, `AudioAnalysis/HostHeader.swift` | `PublicReadinessTests`, `Audit3191Tests`, `AuditWave1Tests`, `TrustedNetworkTests` |
| **Discover (`#ontdekken`)** | `js/discover.js`, `css/discover.css` | `Curator/DiscoveryCornerEngine.swift`, `Server/Routes+SoulSyncFeatures.swift` | `UnifiedAPITests`, `web.test.mjs` |
| **Schedules / Smart-AI Mixes (`#automatisch`)** | `js/schedules.js`, `css/schedules.css` | `Curator/MixScheduler.swift`, `Server/Routes+Schedules.swift` | `Audit3191Tests`, `web.test.mjs` |
| **Sonic AI / Galaxy (`#zoeken`)** | `js/search.js`, `js/galaxy.js`, `css/search.css` | `Sonic/VectorIndex.swift`, `Sonic/SoundMapService.swift`, `Server/Routes+SonicAndDJ.swift` | `VectorIndexTests`, `UnifiedSearchTests` |
| **Taste (`#smaak`)** | `js/taste.js`, `css/taste.css` | `Taste/TasteModelV2.swift`, `Taste/AffinityModel.swift`, `Database/DatabaseManager+Feedback.swift` | `TasteV2Tests`, `TasteVectorTests` |
| **Your Year (`#jaar`)** | `js/year.js`, `css/year.css` | `Database/DatabaseManager+SoulSyncFeatures.swift`, `Server/Routes+TasteInsights.swift` | `Audit3191Tests`, `web.test.mjs` |
| **Enrichment (`#verrijking`)** | `js/enrichment.js`, `css/enrichment.css` | `Editorial/LibraryEnrichment.swift`, `Editorial/EnrichmentBrowser.swift`, `Server/Routes+Enrichment.swift` | `web.test.mjs` |
| **Analyzer / Memory (`#analyzer`)** | `js/analyzer.js`, `css/analyzer.css` | `AnalyzerCore/FeatureStore.swift`, `AnalyzerCore/CalibrationTrainer.swift`, `AudioAnalysis/LinearAlgebra.swift`, `RoonSageAnalyzerApp/AnalyzerModel.swift` | `SoundCalibrationTests`, `AnalyzerV2ImprovementsTests`, `IdentityStoreTests` |
| **Listening Room (`#speelt`) / DJ** | `js/nowplaying.js`, `css/stage.css` | `DJ/DJHost.swift`, `Server/Routes+ListeningRoom.swift` | `web.test.mjs` |
| **Roon Playback / Live SSE** | `js/roon.js`, `js/live.js` | `RoonClient.swift`, `PlaybackEventHub.swift`, `Server/Routes+RoonAndLibrary.swift` | `ZoneConnectionStabilityTests`, `web.test.mjs` |
| **Settings / AI Test (`#instellingen`)** | `js/settings.js`, `css/settings.css` | `Server/UnifiedAPIRouter.swift`, `LLMClient.swift` | `LLMKeyBindingTests`, `AuditWave1Tests` |
| **Release Notes / Bug Reporter** | `js/whatsnew.js`, `js/bugreport.js`, `js/errors.js` | `Server/UnifiedAPIRouter.swift`, `Server/DiagnosticsExtras.swift`, `AnalyzerCore/AnalyzerDiagnostics.swift`, `RoonSageAnalyzerApp/AnalyzerUpdater.swift` | `AuditWave1Tests`, `web.test.mjs` |
| **Lock screen / widget / headset show the wrong song** | `js/roon.js` (only caller of `syncNativeNowPlaying`), `js/live.js`, `js/native-bridge.js` | Android `PlaybackService.kt`, `NowPlayingFollow.kt`, `RoonControl.kt`, `NowPlayingWidgetProvider.kt`; iPhone `WebAppBridgeView.swift`, `NowPlayingCenter.swift` | `bridge.test.mjs`, `NowPlayingFollowTest`, `ControlRequestTest` |
| **iOS App (`native/iosapp`)** | `js/native-bridge.js` | `native/iosapp/Sources/WebAppBridgeView.swift`, `native/iosapp/Sources/WebShellPolicy.swift`, `native/iosapp/Widgets/*`, `native/iosapp/Resources/*`, `Sources/RoonSageUI/*` | iPhone and iPad checks in `docs/COMMANDS.md` |
| **Android App (`native/android`)** | `js/native-bridge.js` | `native/android/app/src/main/java/com/roonsage/android/*`, `.github/workflows/release-android.yml` | `ServerUrlResolverTest`, `OriginGateTest`, `ControlRequestTest`, `OneAtATimeTest`, `NowPlayingSnapshotTest`, `NowPlayingFollowTest`, `PairLinkTest`, `SaveFileRequestTest`; Android checks in `docs/COMMANDS.md` |

## Native bridge (web page <-> iPhone and Android shells)

`js/native-bridge.js` is the web side. The shells answer only the main frame of the configured server address; every other link opens in the browser.
Calls: `syncNowPlaying` (`title`, `artist`, `zoneId`, `zoneName`, `isPlaying`, `ratingKey`), `clearNowPlaying` (nothing plays any more), `saveFile` (name, type, base64 bytes: a blob download does nothing in a phone web view), `getPlatformInfo` (`platform`, `shell`, `version`, for the bug report), `storeToken`, `getToken`, `openExternal`, `changeServer`, plus `haptic` and `discoverServers`.
The page reports the song only while it is in front. While it is hidden the Android service follows `GET /api/roon/now` itself (every 10 seconds while playing, slower when paused or unreachable) and clears the lock screen and widget after two empty answers. iPhone cannot poll in the background, so its widget is cleared by `clearNowPlaying` only.
Pairing: a pasted or scanned `http://<address>:5767/#pair=<ticket>` works in both apps (`PairLink.kt`, `WebShellPolicy.pairLink`); the ticket stays after the `#`, so the server never sees it.
iPhone: `native/iosapp/Sources/WebAppBridgeView.swift` (rules in `native/iosapp/Sources/WebShellPolicy.swift`). Android: `native/android/app/src/main/java/com/roonsage/android/RoonSageBridge.kt` (rules in `OriginGate.kt` and `ServerUrlResolver.kt`).

## Releases and CI

| What | Where |
|---|---|
| Checks for every pull request | `.github/workflows/checks.yml`, `.github/workflows/native-tests.yml` |
| Release notes rules | `native/scripts/check-release-notes.sh`, `native/scripts/sync-release-notes.sh`, `CHANGELOG.md` |
| Releases | `.github/workflows/release-analyzer.yml`, `.github/workflows/release-ios.yml`, `.github/workflows/release-android.yml`, `.github/workflows/docker.yml` |
| Bug reports | `.github/ISSUE_TEMPLATE/bug_report.yml`, `.github/workflows/issue-area-label.yml`, `docs/BUG_TRIAGE_AI.md` (symptom table, logs, prompt) |
| Guard scripts and their tests | `native/scripts/check-pr-notes.sh`, `native/scripts/test-guards.sh` |
| Privacy and store texts | `docs/PRIVACY.md`, `docs/STORE_LISTING.md` |
| Store steps by hand | `docs/MOBILE_RELEASE.md` |

## Checks

All commands and checks are listed in [`docs/COMMANDS.md`](docs/COMMANDS.md). Nothing is repeated here.
