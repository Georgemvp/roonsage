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
                                                        future Android]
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

1. **Library-first:** Every suggested track exists in the user's library or Qobuz — never hallucinated.
2. **EN + NL Parity:**
   - Swift `LS("...")` keys must exist in both `en.lproj` and `nl.lproj` (`native/scripts/check-localization.sh --strict`).
   - WebApp keys must exist in both `EN` and `NL` inside `js/i18n.js` (keep `const NL = {` marker intact — `web.test.mjs` splits on it).
3. **Browser-test Fixtures:** Any new `GET /api/...` called on page load must be added to `native/webtests/fixtures.json`.
4. **Release Notes:** Every user-visible change updates `CHANGELOG.md` and runs `native/scripts/sync-release-notes.sh` to regenerate `release-notes.json`.
5. **Security:** Remote clients authenticate via `X-RoonSage-Token` (mutations & `/settings`) or signed `HttpOnly; SameSite=Strict` `roonsage_session` cookie (read-only media `/api/art/*`, `/api/audio/*`). Management routes never bypass auth on loopback or `TrustedNetwork`.

## Fast AI Bug-Triage Map (Symptom → Files → Tests)

| Symptom / Area | WebApp Files | Backend / Swift Files | Primary Tests |
|---|---|---|---|
| **AI Studio / Mixes (`#maken`)** | `js/mixes.js`, `css/studio.css` | `Curator/SmartMixGenerator.swift`, `Curator/MixKnowledge.swift`, `Server/Routes+Mixes.swift` | `UnifiedMixTests`, `UnifiedCuratorTests`, `web.test.mjs` |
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
| **Release Notes / Bug Reporter** | `js/whatsnew.js`, `js/bugreport.js`, `js/errors.js` | `Server/UnifiedAPIRouter.swift`, `AnalyzerCore/AnalyzerDiagnostics.swift`, `RoonSageAnalyzerApp/AnalyzerUpdater.swift` | `AuditWave1Tests`, `web.test.mjs` |
| **iOS App (`native/iosapp`)** | `js/native-bridge.js` | `native/iosapp/Sources/WebAppBridgeView.swift`, `native/iosapp/Widgets/*`, `native/iosapp/Resources/*`, `Sources/RoonSageUI/*` | `xcodegen generate && xcodebuild` |
| **Android App (`native/android`)** | `js/native-bridge.js` | `native/android/app/src/main/java/com/roonsage/android/*`, `.github/workflows/release-android.yml` | `gradle testDebugUnitTest assembleDebug` |

## Canonical Verification Commands

```bash
# Localization parity (Swift EN/NL)
./native/scripts/check-localization.sh --strict

# Swift unit tests
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path native/RoonProtocol
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ROONSAGE_CLAP_CPU_ONLY=1 swift test --package-path native/RoonSage

# Release build (matches CI strict concurrency)
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build --package-path native/RoonSage -c release -Xswiftc -strict-concurrency=complete --product RoonSageAnalyzerApp

# Browser tests (Playwright)
cd native/webtests && CHROMIUM="$(find ~/Library/Caches/ms-playwright -name chrome-headless-shell -type f 2>/dev/null | head -n 1)" npm test
```
