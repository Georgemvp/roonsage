# Unified Architecture: RoonSage Analyzer + MediaSage

> Status: Target architecture implemented incrementally on branch `feat/unified-native-backend`.
> Base commit: `6a3e684` (analyzer-v2.2.0).

## 1. Goals

1. **One native Swift backend** inside `RoonSage Analyzer.app` — retiring the Python/Docker `mediasage` stack and removing the duplicate Roon extension, 292 MB SQLite dump loop, and MacStatus file-copy glue.
2. **One bundled Webapp** (`RoonSageWebApp`) served natively by the Swift backend — zero build steps, ES6 modules, Plexamp/Roon-gold aesthetic, covering mixes, schedules, library browsing, Sonic Lab, DJ tools, Taste v2/Insights, and Analyzer Diagnostics.
3. **One fast native iOS app** (`RoonSageiOS`) — Plex-first direct FLAC playback + Roon zone control + unified MediaSage mixes (`Dagdeelmix`, `Ontdekkingsmix`, scheduled mixes, AI prompt & Journey SSE), Taste v2/Insights, Sonic Search, Luister mee, and DJ tools.
4. **Retire the standalone macOS desktop client** (`RoonSage.app`) — keeping `RoonSage Analyzer.app` as the sole macOS application, plus the Webapp and iOS app.

## 2. Runtime Topology

```text
┌─────────────────────────────────────────────────────────────────────────┐
│ Mac mini — RoonSage Analyzer.app (single macOS daemon)                  │
│                                                                         │
│  ┌──────────────────────────────┐   ┌────────────────────────────────┐  │
│  │ AnalyzerCore (:5766)         │   │ LibraryShareServer (:5767)     │  │
│  │ • Audio decoding (single-pass│   │ • Optional alias (:5765)       │  │
│  │ • BPM / HPCP Key / LUFS      │◄──┤ • Unified /api/* + SSE POST    │  │
│  │ • Core ML CLAP embeddings    │in-│ • Legacy RoonSage HTTP routes  │  │
│  │ • FSEvents folder watcher    │pro│ • Static Webapp (/)            │  │
│  │ • Diagnostics + WAL pool     │ces│ • Single Roon extension        │  │
│  │ • In-process calibration     │   │ • Taste v2 / Affinity / Balance│  │
│  │ • POST /calibration          │   │ • MixScheduler + Covers + M3U8 │  │
│  └──────────────────────────────┘   └────────────────────────────────┘  │
└─────────────────────────────────────────────────────────────────────────┘
         ▲                           ▲                         ▲
         │ :5766 (direct/LAN/TS)     │ :5767 / :5765           │ :5767 / :5765
    [Diagnostics /               [Unified Webapp]        [RoonSageiOS]
     Optional overrides]         (Safari / desktop)      (Plex-first + Roon)
```

## 3. SPM Target Dependency Graph & Isolation Rules

Hard constraints enforced by `native/RoonSage/Package.swift`:

- **`CLAPEngine` (~746 MB models) MUST NEVER be a dependency of `RoonSageCore` or `RoonSageUI`.**
- **`RoonSageWebApp` (bundled HTML/CSS/JS) MUST ONLY be a dependency of `RoonSageAnalyzerApp`.**
- **No AppKit** in `RoonProtocol`, `AudioAnalysis`, `RoonSageCore`, `RoonSageUI`, or `AnalyzerCore` (macOS 14 + iOS 17 compatible).
- **No deprecated CLAPACK**: SPD linear systems use a pure-Swift Cholesky solver + Accelerate `vDSP`.

```text
RoonProtocol
AudioAnalysis
CLAPEngine       ──► AudioAnalysis
AnalyzerCore     ──► AudioAnalysis, CLAPEngine, GRDB
RoonSageCore     ──► AudioAnalysis, RoonProtocol, GRDB
RoonSageUI       ──► RoonSageCore
RoonSageWebApp   ──► (resources only — HTML/CSS/JS)
RoonSageAnalyzer ──► AnalyzerCore, AudioAnalysis, CLAPEngine
RoonSageMCP      ──► RoonSageCore
RoonSageAnalyzerApp ──► AnalyzerCore, AudioAnalysis, CLAPEngine,
                        RoonSageCore, RoonSageUI, RoonSageWebApp
```

Capabilities requiring `CLAPEngine` or `AnalyzerCore` (`textEmbed`, `audioEmbed`, `audioStreamURL`, `analyzerHealth`, `analyzerDiagnostics`, `runCalibration`, `webAppRootURL`) are injected into `LibraryShareServer` through the `@Sendable` `AnalyzerBridge` struct from `RoonSageAnalyzerApp`.

## 4. Database Schema Additions (`v52`–`v56`)

Appended cleanly to `native/RoonSage/Sources/RoonSageCore/Database/Schema.swift` after `v51_tracks_file_path`:

- **`v52_unified_plays_and_moods`**: `plex_moods`, `roon_play_events`, `listenbrainz_recs`
- **`v53_taste_v2_and_discovery`**: `taste_model_v2`, `taste_history_v2`, `discovery_clusters_v2`, `discovery_centroids_v2`, `discovery_history_v2`, `discovery_meta_v2`
- **`v54_scheduled_mixes_and_presets`**: `scheduled_mixes`, `schedule_runs`, `mix_presets`, `mix_results`, `mix_votes`
- **`v55_genre_groups_and_calibration`**: `genre_groups`, `calibration_state`
- **`v56_live_flag_by_word`**: judges `tracks.is_live` again, by whole words

## 5. Unified HTTP + SSE Endpoint Map (`:5767`, optional alias `:5765`)

| Group | Endpoints |
|---|---|
| Health & Config | `GET /api/livez`, `GET /api/health`, `GET/POST /api/config`, `GET /api/models` |
| Library & Media | `GET /api/library/stats`, `/stats/cached`, `/artists`, `/albums`, `/search`, `POST /api/library/sync`, `GET /api/art/{id}`, `GET /api/audio/{id}` |
| Mixes & Generation | `POST /api/analyze/prompt`, `POST /api/analyze/track`, `POST /api/filter/preview`, `POST /api/generate/stream` (SSE), `POST /api/journey/stream` (SSE), `POST /api/playlist`, `POST /api/playlist/update`, `GET /api/plex/playlists`, `GET /api/plex/clients`, `POST /api/play-queue` |
| Schedules & Moments | `GET/POST /api/schedules`, `PATCH/DELETE /api/schedules/{id}`, `POST /api/schedules/{id}/run`, `GET /api/schedules/{id}/history`, `GET /api/schedules/{id}/tracks`, `POST /api/schedules/{id}/cover`, `GET /api/dayparts`, `POST /api/dayparts/playlist`, `GET /api/seasons/now`, `GET /api/discovery`, `POST /api/discovery/playlist` |
| Album Recommender | `GET/POST /api/recommend/albums/preview`, `POST /api/recommend/analyze-prompt`, `POST /api/recommend/questions`, `POST /api/recommend/switch-mode`, `POST /api/recommend/generate` |
| Results / Presets / Votes | `GET/DELETE /api/results`, `GET /api/results/{id}`, `GET/POST/DELETE /api/presets`, `GET/POST /api/genres/groups`, `POST /api/feedback` (`up`/`down`/`allow`) |
| Taste, Listening & Insights | `GET /api/listening`, `/listening/ideas`, `/listening/recent`, `/listening/week`, `GET /api/taste/profile`, `GET /api/tracks/taste?keys=`, `GET /api/tracks/sound?keys=`, `GET /api/insights`, `GET /api/logs/{kind}` |
| Roon Control | `GET /api/roon`, `GET /api/roon/now`, `GET /api/roon/playlist`, `POST /api/roon/play`, `POST /api/roon/control`, `POST /api/roon/volume`, `POST /api/roon/play-album` |
| Sonic Lab & DJ | `POST /api/sonic/search`, `POST /api/sonic/listen`, `POST /api/sonic/alchemy`, `GET /api/sonic/music-map`, `GET /api/sonic/galaxy`, `POST /api/sonic/tracks`, `POST /api/dj/set`, `GET /api/dj/live`, `POST /api/dj/fit`, `GET /api/dj/host`, `GET /api/lyrics` (`Routes+ListeningRoom.swift`) |
| Analyzer & Calibration | `GET /api/analyzer/status`, `GET /api/analyzer/diagnostics`, `POST /api/analyzer/calibrate`, `POST /api/moods/sync` |
| Webapp | `GET /`, `/themes.css`, `/css/*`, `/js/*`, `/icons/*` (path-traversal hardened) |
| Legacy RoonSage | All existing `/health`, `/library`, `/playback`, `/command`, `/playlists`, `/history`, `/settings`, `/events`, etc. preserved |

## 6. Six-Phase Rollout & Migration

- **Phase 0**: Worktree + architecture doc + passing baseline tests.
- **Phase 1**: GRDB `v52`–`v55`, Accelerate/Cholesky ML primitives, Plex CRUD/moods/ratings/posters, in-process `CalibrationTrainer` + `POST /calibration`, `RoonPlayTracker`, `TasteModelV2`, `AffinityModel`, `ListenerBalance`, `ListenBrainzRecs`.
- **Phase 2**: `Dayparts`, `DutchSeasons`, `WeatherService`, `VarietyEngine`, `DiscoveryCornerEngine`, `JourneyEngine`, `SmartMixGenerator`, `AlbumRecommender`, `RoonM3U8Exporter`, `PlaylistCoverRenderer`, `MixScheduler`, `RunLogStore`, `RunInsightsEngine`.
- **Phase 3**: `AnalyzerBridge`, modular `/api/*` routers, POST SSE streaming, `StaticFileServer`, optional `:5765` alias port, wiring into `RoonSageAnalyzerApp` + settings UI.
- **Phase 4**: `RoonSageWebApp` zero-build ES6 page (5 tabs: Maken, Automatisch, Zoeken, Smaak, Instellingen).
- **Phase 5**: `RoonSageiOS` Plex-first fixes (album artwork key, onboarding copy, defer bulk `/library` import, post-sync overview refresh), `UnifiedServerClient`, 4-tab shell (Bibliotheek, Mixen, Zoek, Meer + Smaak & Inzichten).
- **Phase 6**: Retire standalone macOS `RoonSage` target, add `migrate-from-mediasage.py` + `cutover-unified.sh`, run full `check-local.sh HEAD --no-report`.
