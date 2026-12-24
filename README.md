<div align="center">

# 🎵 RoonSage

**Native macOS & iOS apps for Roon — browse your library, control playback, curate playlists with AI, and explore your music's sonic DNA.**

[![Native Tests](https://github.com/Georgemvp/roonsage/actions/workflows/native-tests.yml/badge.svg?branch=main)](https://github.com/Georgemvp/roonsage/actions/workflows/native-tests.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![Swift 5.9+](https://img.shields.io/badge/Swift-5.9+-F05138.svg)](https://swift.org)
[![Platforms](https://img.shields.io/badge/Platforms-macOS%2014%20%C2%B7%20iOS%2017-007AFF.svg)](#platforms)
[![macOS](https://img.shields.io/github/v/tag/Georgemvp/roonsage?filter=v*&label=macOS&color=e5a00d)](https://github.com/Georgemvp/roonsage/releases)
[![iOS](https://img.shields.io/github/v/tag/Georgemvp/roonsage?filter=ios-v*&label=iOS&color=e5a00d)](https://github.com/Georgemvp/roonsage/releases)
[![Analyzer](https://img.shields.io/github/v/tag/Georgemvp/roonsage?filter=analyzer-v*&label=Analyzer&color=e5a00d)](https://github.com/Georgemvp/roonsage/releases)
[![ListenBrainz](https://img.shields.io/badge/ListenBrainz-integrated-eb743b.svg)](https://listenbrainz.org)
[![Last.fm](https://img.shields.io/badge/Last.fm-integrated-d51007.svg)](https://www.last.fm)

_Connects directly to your Roon Core. No server, no Docker, no Python backend required._

[Nederlands](README.nl.md) · [Setup Guide](SETUP.md) · [Overview](#what-is-roonsage) · [Platforms](#platforms) · [Features](#features) · [Architecture](#architecture) · [Build & run](#build--run) · [Claude Desktop](#claude-desktop-mcp) · [Analyzer](#audio-analyzer) · [Legacy](#legacy-docker-web-app-deprecated)

</div>

---

**RoonSage Analyzer v2.1** — a native macOS app & CLI that analyzes your local music library (BPM, learned HPCP Camelot key, BS.1770 loudness, 512-dim CLAP embeddings, zero-shot audio tags) and serves features, artwork, lyrics, diagnostics, and Range-aware audio streams over HTTP (`:5766`), alongside the optional companion share server (`:5767`).

- **Fast & smooth:** Single-pass 48 kHz audio decode + in-memory downsampling, WAL-backed SQLite `DatabasePool` (with automatic passive checkpointing), batched backfills, FSEvents live folder watching, known-twin path caching, off-main CLAP loading, and zero SQLite queries on `@MainActor`.
- **Clean, self-contained:** No Qobuz dependency and no Ollama tagger — audio tagging uses library-relative z-score CLAP zero-shot scoring.
- **GitHub-ready:** EN + NL localization, 3-step onboarding wizard, 9-stage pipeline view, Problem Files manager (with exact failure reasons), automatic **Diagnostics** tab (`GET /diagnostics`, `roonsage-analyzer diagnostics`, rotated JSONL logs, latency/error/UI-hitch/memory/WAL alerts), QR pairing, 1-click CLAP model downloader, auto-updater that only accepts this developer's signature, and full [HTTP API docs](docs/API.md).

See [`SECURITY.md`](SECURITY.md) for who can reach the servers and what is sent to online services, and [`docs/API.md`](docs/API.md) for endpoint documentation.

> Requires macOS 14 or later on a Mac with Apple silicon. Download `RoonSage-Analyzer-<version>.dmg` (plus optional `SHA256SUMS.txt` and `roonsage-analyzer-cli-<version>.zip`) from [Releases](https://github.com/Georgemvp/roonsage/releases).

### Screenshots (RoonSage Analyzer v2.1)

| Overview | Analysis Pipeline |
| :---: | :---: |
| ![Overview](docs/images/analyzer/overview.png) | ![Pipeline](docs/images/analyzer/pipeline.png) |
| **Automatic Diagnostics** | **Devices & Network (QR Pairing)** |
| ![Diagnostics](docs/images/analyzer/diagnostics.png) | ![Devices & Network](docs/images/analyzer/network.png) |
| **Settings** | **Onboarding Wizard** |
| ![Settings](docs/images/analyzer/settings.png) | ![Onboarding](docs/images/analyzer/onboarding.png) |

*Rendered directly from the SwiftUI views using sanitized demo data.*

---

## What is RoonSage?

RoonSage is a pair of **native Swift/SwiftUI apps** — one for **macOS**, one for **iOS/iPadOS** — that talk to your Roon Core and turn it into a smart, AI-assisted music system. They mirror your library into a local **GRDB** (SQLite) database, then layer on AI playlist curation, taste analytics, audio-feature analysis, and harmonic DJ tools — all on top of your own library and Qobuz.

Design principles:

- **Library-first** — every suggested track exists in your Roon library or on Qobuz; nothing is hallucinated.
- **One codebase, two platforms** — macOS and iOS share `RoonSageCore` + `RoonSageUI`; the iOS app is a UI/packaging layer, not a fork.
- **Local-first** — the library, listening history, and audio features live in a local database; queries never re-hit Roon.
- **AI assists, you decide** — the LLM proposes; playback always goes through your real Roon zones.
- **English & Dutch localization** — RoonSage Analyzer ships with full EN + NL localization (selectable in Settings → Maintenance); the Mac/iOS client apps default to Dutch with English support. Code, protocol/business logic, and APIs remain English (repo convention).

---

## Platforms

| Platform | Source | How it ships |
|----------|--------|--------------|
| **macOS** (14 Sonoma+) | [`native/RoonSage`](native/RoonSage) — `RoonSage` app target | Signed/notarized **DMG** via the `v*` tag → `Release macOS DMG` workflow (in-app updater picks it up) |
| **iOS / iPadOS** (17+) | [`native/iosapp`](native/iosapp) — xcodegen project | **TestFlight** via the `ios-v*` tag → `Release iOS TestFlight` workflow |
| **Audio Analyzer** | [`native/RoonSage`](native/RoonSage) — `RoonSageAnalyzerApp` / `roonsage-analyzer` CLI | DMG via the `analyzer-v*` tag → `Release Analyzer App` workflow |

> The three tag schemes are **separate** and never share a namespace: Mac app `vX.Y.Z`, analyzer `analyzer-vX.Y.Z`, iOS/TestFlight `ios-vX.Y.Z`. Pushing a tag triggers the matching release workflow.

---

## Features

### Library & playback
- **Browse** your full library as a track list, **albums grid**, or **artists grid**, with drill-down from album/artist into tracks. FTS5 full-text search; sort and filter by genre, decade, artist, keywords.
- **Immersive Now Playing** — full-bleed blurred album-art backdrop tinted by the art's dominant colour, large transport, scrubber, and a zone switcher.
- **Queue** view, transport, volume, shuffle/repeat, **zone transfer**, and grouping — all driven through your real Roon outputs.
- **Lock Screen / Control Center / CarPlay / AirPods** controls on iOS (`MPNowPlayingInfoCenter` + remote command center), plus **Live Activities** (lock screen + Dynamic Island) and **Siri Shortcuts**.

### AI curation & search
- **Generate** — describe a mood/genre/era; the LLM analyses it into filters (sub-styles are mapped onto Roon's coarse genres), picks tracks from your library, and stops at a finished playlist with an **AI title + description**, auto-saved locally — you then pick a zone and play. Warns when a genre intent couldn't be honoured by the library.
- **Ask** — a lightweight vibe prompt → one LLM call → instantly-playable results (play now / queue next / play all).
- **Recommend** — album recommendations grounded in your library.
- **Playlists** — curated sets save locally, survive a resync, and replay (or push to Qobuz) any time.
- **Save to Qobuz** — push a curated set to a real Qobuz playlist.
- LLM providers: **Ollama** (local, default), **Anthropic**, **OpenAI**, **Google Gemini**, and any **OpenAI-compatible** custom endpoint.

### Sonic intelligence (CLAP embeddings)
The sonic features run over **CLAP sonic embeddings** (512-dim vectors the analyzer extracts per track via Core ML), with a rule-based BPM/Camelot/energy/tag fallback before a track is analyzed.
- **Sonic Fingerprint** — your musical DNA as a radar chart (energy, tempo, major-key share, tempo spread, tag richness) computed from your most-played tracks; recommendations are ranked by cosine similarity in the embedding space.
- **Sonic Search** — free-text query ("dreamy ambient piano", "energetic funk with horns") → CLAP text encoder → cosine match against your library's embeddings.
- **Music Map** — a 2D scatter of every analyzed track: X/Y are a **PCA-2D projection of the CLAP embeddings** (falls back to tempo × energy before analysis), colour = Camelot key; tap a point to play it.
- **Song Paths** — the smoothest sonic bridge between two tracks (nearest-neighbour walk / graph search over the embedding space).
- **Song Alchemy** — add/subtract vector math over the embedding space to blend or steer a selection.
- **Sonic Radio** — daily, endless artist-seeded stations that refill as they drain, plus a handful of **AI artist radios** saved as stable, auto-refreshed Qobuz playlists (AI-generated titles, genre-coherent ordering).
- **Sonic Adventure** — a one-shot *journey* (not a station) that starts from the now-playing track and drifts through sonic space to a deliberately distant destination, every hop a smooth transition (reuses the Song Paths walker over the embedding index).
- **Discovery** — an "Ontdek" hub surfacing library insights: tracks per decade, top genres, and entry points into the sonic features.
- **Taste Profile** — top artists, genres, tags, and listening stats combining local history with ListenBrainz/Last.fm.
- **Year in Review** — a recap of your listening (works on thin clients too — pulled from the server).

### DJ tools
- **DJ Set** — beatmatched, Camelot-compatible sets with a BPM curve, a fixed-scale energy arc, and a harmonic-transition strip (harmonic / same-key / tempo-only), plus an "X/Y harmonic transitions" summary.
- **Live DJ** — for the now-playing track, suggests harmonically-compatible next tracks (Camelot + BPM) with one-tap play/queue.
- **Export** a set as a readable tracklist or **M3U** (with BPM/Camelot) via a share sheet.

### Scrobbling & history
- Per-zone listening monitor with a gated scrobble coordinator → **ListenBrainz** + **Last.fm** (now-playing + listen submission), local `listening_history`, and a backfill path.
- **Automatic Last.fm sync** — the server build pulls new scrobbles every 15 minutes, capturing plays from ARC and other sources the Roon Extension API can't observe.

### Design
- System/Light/Dark themes, an accent picker (Roon gold default), album-art-driven dynamic colour, skeleton loaders, empty states, and haptics on iOS.

---

## Architecture

```
native/
├── RoonProtocol/                 # Roon discovery + transport, pure Swift
│   └── Sources/RoonProtocol/     #   SOOD (UDP discovery), MOO frame codec, RoonServices
├── RoonSage/                     # the shared SPM package (one Package.swift, macOS + iOS)
│   └── Sources/
│       ├── RoonSageCore/         #   RoonClient, GRDB database, sync, browse, playback,
│       │                         #   LLM/Qobuz/ListenBrainz/Last.fm clients, share/proxy server
│       ├── RoonSageUI/           #   all SwiftUI views (shared by Mac + iOS), Theme, Appearance
│       ├── AudioAnalysis/        #   BPM, key→Camelot, FFT, metadata, fuzzy matching (no Core ML models)
│       ├── CLAPEngine/           #   CLAP Core ML models + single-pass decoder (Analyzer-only target)
│       ├── AnalyzerCore/         #   library walk, WAL FeatureStore, HTTP v2 server, AnalyzerDiagnostics
│       ├── RoonSageAnalyzer/     #   roonsage-analyzer CLI (analyze / serve / stats / diagnostics / ...)
│       ├── RoonSageAnalyzerApp/  #   standalone 5-tab Analyzer macOS app + onboarding + diagnostics UI
│       ├── RoonSageMCP/          #   roonsage-mcp — MCP server for Claude Desktop (stdio)
│       └── RoonSage/             #   the macOS app shell (App/MenuBar/Settings/Update)
└── iosapp/                       # iOS app target (xcodegen) → reuses RoonSageUI + RoonSageCore
    ├── Sources/                  #   @main + NowPlayingCenter (MPNowPlayingInfoCenter)
    ├── Widgets/                  #   RoonSageWidgets (Live Activity, Dynamic Island)
    └── Shared/                   #   App Intents (play/pause/next/prev) shared with the widget
```

`RoonSageCore`, `RoonSageUI`, `AudioAnalysis`, `AnalyzerCore`, and `RoonProtocol` are **platform-clean** (no AppKit) — that's what lets the iOS app reuse them. macOS-only chrome (DMG updater, menu-bar extra, `NSAlert`) is isolated behind `#if os(macOS)`.

### Server / client split

Only one device registers a Roon extension. RoonClient runs in one of two modes (`RoonControlMode`):

- **`direct`** — the **always-on server build** (typically the Mac mini next to your Roon Core): registers the Roon extension, syncs the library, runs the analyzer, and exposes a small HTTP server (`LibraryShareServer`, port `5767`):
  - `GET /library` — the synced library (so an iPhone imports it instead of an hours-long Browse walk)
  - `GET /settings` — synced settings
  - `GET /playback?zone=…` — live zones / now-playing / queue
  - `POST /command` — play / pause / volume / curate / … (the **playback proxy**)
  - `GET` / `POST` / `DELETE /playlists` — list, save, and delete locally-stored curated playlists
  - `GET /history` — listening history (so thin clients render history, radios, and taste)
  - `GET /year-review?year=…` — Year in Review stats
  - `GET /health`
- **`server`** — the **Mac/iOS client apps**: no Roon extension on the device; they pull the library and settings, show live playback, and proxy every transport/curation command through the server. Playback still happens per-device-targeted Roon zones.

The **analyzer** runs its own HTTP server (`AnalyzerCore`, port `5766`) that the apps pull audio analysis from: `GET /features` (BPM/key/scalars), `GET /embeddings` (binary CLAP vectors), `GET /text-embed?q=…` (CLAP text encoder for Sonic Search), and `GET /health`.

The analyzer is the **server of record** for sync, settings, and audio analyses; the Mac and iOS apps are thin clients that pull everything (library, settings, history, features, and embeddings). (Discovery on iOS uses ZeroTier + a saved host, since SOOD multicast needs Apple's multicast entitlement.)

---

## Build & run

Requires Xcode 15+ (macOS 14 SDK / iOS 17 SDK) and Swift 5.9+.

```bash
# macOS app + DMG (signs/notarizes when signing env is set — see native/SIGNING.md)
cd native && ./scripts/build-release.sh 1.0.0

# Analyzer app DMG
cd native && ./scripts/build-analyzer-release.sh 1.0.0

# iOS app → generate the Xcode project, then build/run in Xcode
cd native/iosapp && xcodegen generate && open RoonSageiOS.xcodeproj

# Run the Swift test suites
cd native/RoonProtocol && swift test
cd native/RoonSage     && ROONSAGE_CLAP_CPU_ONLY=1 swift test

# Verify localization keys & full local CI suite (clean checkout, all 4 release builds + iOS sim)
./native/scripts/check-localization.sh --strict
./native/scripts/check-local.sh HEAD --no-report

# Always build release before tagging (release strict-concurrency catches more than debug)
cd native/RoonSage && swift build -c release -Xswiftc -strict-concurrency=complete
```

Build/signing details and the GitHub release secrets: [`native/SIGNING.md`](native/SIGNING.md).
Roadmap: [`native/ROADMAP.md`](native/ROADMAP.md).
Architecture audit: [`docs/NATIVE_APP_AUDIT.md`](docs/NATIVE_APP_AUDIT.md).

---

## Claude Desktop (MCP)

The `roonsage-mcp` executable is a small **MCP server** (stdio JSON-RPC) that lets Claude Desktop control RoonSage. It talks to the RoonSage server build and exposes tools such as:

`roon_zones` · `roon_play_pause` · `roon_next` / `roon_previous` · `roon_set_volume` · `roon_adjust_volume` · `roon_mute` · `roon_set_shuffle` · `roon_set_repeat` · `roon_transfer_zone` · `roon_search_library` · `search_qobuz` · `get_library_stats` · `get_albums` · `filter_tracks` → `curate_and_play` · `validate_playlist` · `play_album` · `save_playlist` / `list_playlists` / `play_playlist` / `delete_playlist` · `get_listening_history` · `get_top_artists` · `get_taste_profile` · `sync_library`

Build it with `swift build` (target `roonsage-mcp`) and point your `claude_desktop_config.json` at the resulting binary.

---

## Audio Analyzer (v2.1)

The analyzer (CLI `roonsage-analyzer` + the `RoonSageAnalyzerApp` macOS app) walks your music files in a single decode pass, extracts **BPM**, **learned HPCP musical key → Camelot**, **BS.1770 LUFS loudness**, **zero-shot CLAP tags**, and a **512-dim CLAP sonic embedding** per track, then serves them over HTTP (port `5766`: `/features`, `/embeddings`, `/text-embed`, `/audio-embed`, `/audio`, `/artwork`, `/lyrics`, `/genres`, `/diagnostics`, `/health`). All native Swift + Core ML — no Python at runtime, no Ollama tagger, and no Qobuz dependency in the analyzer.

- **Performance & stability:** WAL-backed `DatabasePool` (auto passive checkpoint at ≥ 64 MB), single-query stats, off-main CLAP loading, FSEvents live watching, known-twin path caching, `unreadable_files.last_error` tracking, direct in-process sync into the companion database (zero localhost HTTP round-trip), signature-keyed gzip cache with `ETag`/`304` and `?since=` incremental sync, and 512 KB chunked `/audio` streaming.
- **Automatic Diagnostics:** Tracks per-operation `avg`/`p50`/`p95`/`max` latency, clusters recurring errors with normalized fingerprints and 5-minute burst alerts, monitors memory/idle-growth/WAL/HTTP-cache hit rate, detects main-thread UI hitches (`MainThreadWatchdog` ≥ 150 ms) and stalled pipeline stages, writes rotated JSONL logs, and exposes `"alerts"` in `/health` plus auth-gated `GET /diagnostics`.
- **UI & UX (EN + NL):** 5-tab macOS 14+ interface (Overview, Analysis Pipeline + Problem Files with failure reasons, Devices & Network with QR code, Diagnostics with JSON export, Settings), 3-step onboarding wizard, 1-click CLAP model downloader, and a clean menubar popover.
- **CLI subcommands:** `analyze`, `tag`, `enrich`, `import-dataset`, `serve`, `stats`, `diagnostics [--url u] [--db path] [--export f] [--tail N]`, `unreadable [--clear]`, `backup <dest>`, `vacuum`, `matchcheck`, `validate`, `key`.
- **Full API reference:** [`docs/API.md`](docs/API.md).

---

## Legacy Docker web-app (deprecated)

> ⚠️ The original self-hosted **FastAPI web app + MCP server** is **deprecated and no longer maintained**. Its full source now lives under [`legacy-docker/`](legacy-docker/) and is kept for reference only. See [`legacy-docker/README.md`](legacy-docker/README.md).

That stack connected to a Roon Core as an Extension, mirrored the library into a SQLite cache, and exposed ~69 MCP tools so Claude Desktop could curate, discover, and control Roon via a web UI. Everything it did is being reimplemented natively. If you're running it, the legacy README has the Docker/config/API reference.

---

## Repository layout

| Path | What |
|------|------|
| [`native/`](native/) | **Primary product** — the macOS & iOS apps, shared packages, analyzer, scripts, and docs |
| [`legacy-docker/`](legacy-docker/) | Deprecated Docker/FastAPI web app + Python MCP server (reference only) |
| [`docs/`](docs/) | Native audit (`NATIVE_APP_AUDIT.md`) and other docs |
| `data/` | Runtime data (databases, caches) — git-ignored |

CI: `.github/workflows/native-tests.yml` (primary) runs the Swift suites; the `release-macos` / `release-ios` / `release-analyzer` workflows are tag-triggered. `.github/workflows/test.yml` is path-filtered to `legacy-docker/**`.

---

## License & credits

MIT — see [LICENSE](LICENSE). Licences of included software: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

The retired web app in `legacy-docker/`, the guides `docs/synology-setup-guide.md` and `docs/gemini-free-credit-guide.md`, and the older screenshots of that web app started from work by Eric Wilson. That part keeps its own MIT notice: [legacy-docker/LICENSE](legacy-docker/LICENSE).

- [Roon Labs](https://roon.app) for the Extension, Browse, and discovery (SOOD/MOO) APIs
- [GRDB.swift](https://github.com/groue/GRDB.swift) for the local database
- [ListenBrainz](https://listenbrainz.org) for open listening data
- [Last.fm](https://www.last.fm) for music intelligence and community tags
- [MusicBrainz](https://musicbrainz.org) for open music metadata
- [Qobuz](https://www.qobuz.com) for the lossless streaming catalogue
- [Anthropic](https://www.anthropic.com), [OpenAI](https://openai.com), [Google Gemini](https://ai.google.dev), and [Ollama](https://ollama.com) for the LLM backends
