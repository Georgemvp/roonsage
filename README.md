<div align="center">

# 🎵 RoonSage

**Unified native macOS music server, audio analyzer & webapp for Plex and Roon — CLAP sonic intelligence, Taste v2, AI mixes, scheduled playlists, and Roon playback control.**

[![Native Tests](https://github.com/Georgemvp/roonsage/actions/workflows/native-tests.yml/badge.svg?branch=main)](https://github.com/Georgemvp/roonsage/actions/workflows/native-tests.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![Swift 5.9+](https://img.shields.io/badge/Swift-5.9+-F05138.svg)](https://swift.org)
[![Platforms](https://img.shields.io/badge/Platforms-macOS%2014%20%C2%B7%20Apple%20silicon-007AFF.svg)](#platforms)
[![Analyzer](https://img.shields.io/github/v/tag/Georgemvp/roonsage?filter=analyzer-v*&label=Analyzer&color=e5a00d)](https://github.com/Georgemvp/roonsage/releases)
[![iOS (legacy)](https://img.shields.io/github/v/tag/Georgemvp/roonsage?filter=ios-v*&label=iOS%20(legacy)&color=888888)](https://github.com/Georgemvp/roonsage/releases)
[![MacStatus](https://img.shields.io/badge/Companion-MacStatus-2ea44f.svg)](https://github.com/Georgemvp/MacStatus)
[![ListenBrainz](https://img.shields.io/badge/ListenBrainz-integrated-eb743b.svg)](https://listenbrainz.org)
[![Last.fm](https://img.shields.io/badge/Last.fm-integrated-d51007.svg)](https://www.last.fm)

_Single native Swift app on Apple silicon. No Docker, no Python backend required. Pairs with [MacStatus](https://github.com/Georgemvp/MacStatus) for unified web & iPhone control._

[Nederlands](README.nl.md) · [Setup Guide](SETUP.md) · [Overview](#what-is-roonsage) · [Platforms](#platforms) · [MacStatus](#macstatus-integration) · [Features](#features) · [Architecture](#architecture) · [Audio Analyzer & Server](#audio-analyzer--unified-server-v30) · [Build & run](#build--run) · [Claude Desktop](#claude-desktop-mcp)

</div>

---

**RoonSage v3.0 (Unified Server + Audio Analyzer + Webapp)** — a single native macOS app (`RoonSage Analyzer.app`) & CLI that analyzes your local music library (BPM, learned HPCP Camelot key, BS.1770 loudness, 512-dim CLAP embeddings, zero-shot audio tags) and serves features, artwork, lyrics, diagnostics, and Range-aware audio streams over HTTP (`:5766`), alongside the unified `/api/*` intelligence server and bundled ES6 webapp (`:5767`, optional `:5765` alias).

- **Unified backend:** Replaces the former Docker/Python MediaSage stack with native Swift services: Taste v2, Affinity & ListenerBalance, ListenBrainz recs, Roon play/skip tracking, SSE AI mix & Journey SLERP generators, Dagdeelmix/Ontdekkingsmix scheduler, Dutch seasons & weather, album covers, M3U8 export, in-process calibration training, and a zero-build 5-tab ES6 webapp.
- **Fast & smooth:** Single-pass 48 kHz audio decode + in-memory downsampling, WAL-backed SQLite `DatabasePool` (with automatic passive checkpointing), batched backfills, FSEvents live folder watching, known-twin path caching, off-main CLAP loading, and zero SQLite queries on `@MainActor`.
- **Clean, self-contained:** No Qobuz dependency and no Ollama tagger in the Analyzer — audio tagging uses library-relative z-score CLAP zero-shot scoring.
- **Release-ready:** EN + NL localization, 3-step onboarding wizard, 9-stage pipeline view, Problem Files manager (with exact failure reasons), automatic **Diagnostics** tab (`GET /diagnostics`, `roonsage-analyzer diagnostics`, rotated JSONL logs, latency/error/UI-hitch/memory/WAL alerts), QR pairing, 1-click CLAP model downloader, auto-updater that only accepts this developer's signature, and full [HTTP API docs](docs/API.md).

See [`SECURITY.md`](SECURITY.md) for who can reach the servers and what is sent to online services, and [`docs/API.md`](docs/API.md) for endpoint documentation.

> Requires macOS 14 or later on a Mac with Apple silicon. Download `RoonSage-Analyzer-<version>.dmg` (plus optional `SHA256SUMS.txt` and `roonsage-analyzer-cli-<version>.zip`) from [Releases](https://github.com/Georgemvp/roonsage/releases).

### Screenshots (RoonSage Analyzer)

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

RoonSage is a **unified native Swift/SwiftUI music server, audio analyzer, and webapp** (`RoonSage Analyzer.app`) built for **macOS 14+ on Apple silicon**. It mirrors your **Plex** and/or **Roon** library into a local **GRDB** (SQLite) database, analyzes your audio files with Core ML CLAP embeddings, and serves AI mix curation, Taste v2 analytics, scheduled playlists, harmonic DJ tools, and Roon playback control over HTTP — replacing both the former Docker/MediaSage stack and the retired standalone `RoonSage.app` macOS client.

Design principles:

- **Library-first** — every suggested track exists in your Plex/local library; nothing is hallucinated.
- **Local-first** — the library, listening history, Taste v2 model, and audio features live in local SQLite databases; queries stay fast and offline-capable.
- **One daemon, multiple frontends** — use the built-in zero-build ES6 webapp directly (`:5767` / `:5765`), control everything from **[MacStatus](https://github.com/Georgemvp/MacStatus)** (web dashboard + iPhone/iPad app), or talk to it via Claude Desktop MCP (`roonsage-mcp`).
- **AI assists, you decide** — the LLM proposes with transparent reasons and surfaces errors instead of silently filling gaps; playback always goes through your real Roon zones or Plex.
- **English & Dutch localization** — RoonSage Analyzer ships with full EN + NL localization (selectable in Settings → Maintenance); the bundled webapp is in Dutch. Code, protocol/business logic, and APIs remain English (repo convention).

---

## Platforms

| Platform | Source / Link | How it ships |
|----------|---------------|--------------|
| **Unified Server, Audio Analyzer & Webapp** (`RoonSage Analyzer.app` + `roonsage-analyzer` CLI) | [`native/RoonSage`](native/RoonSage) — `RoonSageAnalyzerApp` / `roonsage-analyzer` + bundled `RoonSageWebApp` | DMG via the `analyzer-v*` tag → `Release Analyzer App` workflow |
| **Companion Dashboard & iPhone App** | **[Georgemvp/MacStatus](https://github.com/Georgemvp/MacStatus)** — web dashboard, macOS menu bar, and iPhone/iPad app (`com.roonsage.ios`) | Built & deployed from the MacStatus repo (talks to `/api/*`) |
| **Claude Desktop MCP** (`roonsage-mcp`) | [`native/RoonSage`](native/RoonSage) — stdio JSON-RPC bridge | Built with `swift build -c release --product roonsage-mcp` |

> **Retired & legacy clients:** The standalone macOS desktop client `RoonSage.app` was retired after `v1.10.301` and removed from `Package.swift`. The standalone iOS project in [`native/iosapp`](native/iosapp) (`ios-v*`, latest `ios-v1.8.0`) remains in-repo as a legacy option, while **[MacStatus](https://github.com/Georgemvp/MacStatus)**'s iOS app (`com.roonsage.ios`) replaces it on the author's setup. See [`docs/UNIFIED_ARCHITECTURE.md`](docs/UNIFIED_ARCHITECTURE.md).

---

## MacStatus Integration

RoonSage pairs tightly with **[Georgemvp/MacStatus](https://github.com/Georgemvp/MacStatus)** — the companion home-server dashboard, macOS menu bar app, and iPhone/iPad app (`com.roonsage.ios`):

- **Full RoonSage control in one app:** MacStatus exposes all 8 RoonSage music sections (*Maken*, *Automatisch*, *Zoeken*, *Ontdekken*, *Smaak*, *Geluisterd*, *Bibliotheek*, *Beheer*) plus live Roon now-playing and zone volume controls.
- **Direct `/api/*` integration:** MacStatus communicates with RoonSage over loopback or Tailscale (`:5767` / `:5765`), including the v3.0.2 local dashboard routes (`POST /api/discovery/accept|reject|run` and `POST /api/system/tasks/{name}/run`). Legacy non-`/api` routes such as `/discovery/play`, `/command`, and `/settings` remain token-gated.
- **Health & safety monitoring:** MacStatus tracks RoonSage Analyzer health, memory/swap guardrails, and failed scheduled playlist runs (with push notifications).

---

## Features

### Bundled Webapp & Roon/Plex control
- **Zero-build ES6 Webapp** (`:5767` / `:5765`) — 5 responsive tabs (*Maken*, *Automatisch*, *Zoeken*, *Smaak*, *Instellingen*) for desktop and phone, with PWA manifest/icons, album covers, live search, mix adjustment, and a persistent Roon player bar.
- **Roon transport & zone control** — zones, now-playing, play/pause, next/previous, volume, shuffle/repeat, zone transfer, and grouping via the single Roon extension hosted inside `RoonSage Analyzer.app`.
- **Plex library & artwork** — Plex-first library import (automatically selects the music library with the most tracks), artwork proxy, Range-aware audio previews, and playlist sync with rendered 4-album cover collages.

### AI curation, scheduled mixes & taste
- **Smart Mix Generator (SSE)** — describe a mood/genre/era; the LLM picks real tracks from your Plex library with per-track reasons, artist diversity caps, whole-word live filtering, and demo/studio-take filtering. Explicit errors replace silent fallbacks.
- **Scheduled mixes & moments** — *Dagdeelmix*, *Ontdekkingsmix*, custom daily/weekly schedules with Dutch seasons & weather context, automatic Plex playlists, Roon M3U8 export (`_Playlists`), and 4-album cover art generation.
- **Taste v2 & Insights** — learned affinity & balance model combining Roon play/skip events, ListenBrainz listening history, and Plex moods/votes, with held-out AUC tracking and mix run insights.
- **Journey SLERP & Album Recommender** — smooth embedding journeys between tracks/moods and grounded album suggestions.
- LLM providers: **Mistral**, **Anthropic**, **OpenAI**, **Google Gemini**, **Ollama** (local), and any **OpenAI-compatible** custom endpoint.

### Sonic intelligence (CLAP embeddings)
The sonic features run over **CLAP sonic embeddings** (512-dim vectors the analyzer extracts per track via Core ML), with a rule-based BPM/Camelot/energy/tag fallback before a track is analyzed.
- **Sonic Fingerprint** — your musical DNA as a radar chart (energy, tempo, major-key share, tempo spread, tag richness) computed from your most-played tracks; recommendations are ranked by cosine similarity in the embedding space.
- **Sonic Search** — free-text query ("dreamy ambient piano", "energetic funk with horns") → CLAP text encoder → cosine match against your library's embeddings.
- **Music Map** — a 2D scatter of every analyzed track: X/Y are a **PCA-2D projection of the CLAP embeddings** (falls back to tempo × energy before analysis), colour = Camelot key.
- **Song Paths & Sonic Adventure** — smooth nearest-neighbour bridges and journeys through the embedding space.
- **Song Alchemy** — add/subtract vector math over the embedding space to blend or steer a selection.
- **Discovery Corner** — surfaces artists and tracks you don't own yet, with accept/reject controls (also available in [MacStatus](https://github.com/Georgemvp/MacStatus)).

### DJ tools
- **DJ Set** — beatmatched, Camelot-compatible sets with a BPM curve, a fixed-scale energy arc, and a harmonic-transition strip (harmonic / same-key / tempo-only), plus an "X/Y harmonic transitions" summary.
- **Live DJ** — for the now-playing track, suggests harmonically-compatible next tracks (Camelot + BPM) with one-tap play/queue.
- **Export** a set as a readable tracklist or **M3U8** (with BPM/Camelot).

### Scrobbling & history
- Per-zone listening monitor with a gated scrobble coordinator → **ListenBrainz** + **Last.fm** (now-playing + listen submission), local `listening_history`, and a 90-day ListenBrainz backfill path.
- **Automatic Last.fm sync** — pulls new scrobbles every 15 minutes, capturing plays from ARC and other sources the Roon Extension API can't observe.

---

## Architecture

```
native/
├── RoonProtocol/                 # Roon discovery + transport, pure Swift
│   └── Sources/RoonProtocol/     #   SOOD (UDP discovery), MOO frame codec, RoonServices
├── RoonSage/                     # Unified SPM package (macOS 14 / iOS 17)
│   └── Sources/
│       ├── RoonSageCore/         #   RoonClient, Plex, GRDB (v52–v56), Taste v2, mixes, scheduler,
│       │                         #   LibraryShareServer + UnifiedAPIRouter (:5767 / :5765)
│       ├── RoonSageUI/           #   Shared SwiftUI views, Theme, Appearance
│       ├── RoonSageWebApp/       #   Bundled zero-build ES6 webapp (AnalyzerApp-only)
│       ├── AudioAnalysis/        #   BPM, key→Camelot, FFT, metadata, fuzzy matching (no Core ML)
│       ├── CLAPEngine/           #   CLAP Core ML models + single-pass decoder (Analyzer-only)
│       ├── AnalyzerCore/         #   Library walk, WAL FeatureStore, HTTP v2 (:5766), diagnostics, calibration
│       ├── RoonSageAnalyzer/     #   roonsage-analyzer CLI (analyze / serve / stats / diagnostics / ...)
│       ├── RoonSageAnalyzerApp/  #   Single macOS daemon app (Analyzer + Unified Server + Webapp)
│       └── RoonSageMCP/          #   roonsage-mcp — MCP server for Claude Desktop (stdio)
└── iosapp/                       # Legacy standalone iOS client (xcodegen; superseded by MacStatus iOS)
```

`RoonSageCore`, `RoonSageUI`, `AudioAnalysis`, `AnalyzerCore`, and `RoonProtocol` are **platform-clean** (no AppKit). `CLAPEngine` (~746 MB Core ML models) is strictly isolated from `RoonSageCore`/`RoonSageUI`, and `RoonSageWebApp` is only linked by `RoonSageAnalyzerApp`.

### Unified daemon & companion clients

`RoonSage Analyzer.app` runs both HTTP servers inside a single macOS process (see [`docs/UNIFIED_ARCHITECTURE.md`](docs/UNIFIED_ARCHITECTURE.md)):

- **Analyzer HTTP API (`:5766`)** — `AnalyzerCore`: `/features`, `/embeddings`, `/text-embed`, `/audio-embed`, `/audio`, `/artwork`, `/lyrics`, `/genres`, `/diagnostics`, and `/health`.
- **Unified Server & Webapp (`:5767`, optional `:5765` alias)** — `LibraryShareServer` + `UnifiedAPIRouter`: serves the bundled ES6 webapp at `/`, unified `/api/*` + SSE routes for mixes, schedules, Taste v2, discovery, Roon control, Sonic Lab, DJ tools, and Analyzer diagnostics, plus legacy RoonSage routes (`/library`, `/playback`, `/command`, `/playlists`, `/history`, `/settings`).
- **Companion frontends** — open the built-in webapp directly, or use **[MacStatus](https://github.com/Georgemvp/MacStatus)** (web dashboard, macOS menu bar, and iPhone/iPad app `com.roonsage.ios`) as your unified control surface.

---

## Build & run

Requires Xcode 15+ (macOS 14 SDK) and Swift 5.9+.

```bash
# Analyzer / Unified Server app DMG (signs/notarizes when signing env is set — see native/SIGNING.md)
cd native && ./scripts/build-analyzer-release.sh 3.0.2

# Run the Swift test suites
cd native/RoonProtocol && swift test
cd native/RoonSage     && ROONSAGE_CLAP_CPU_ONLY=1 swift test

# Verify localization keys & full local CI suite
./native/scripts/check-localization.sh --strict
./native/scripts/check-local.sh HEAD --no-report

# Always build release before tagging (release strict-concurrency catches more than debug)
cd native/RoonSage && swift build -c release -Xswiftc -strict-concurrency=complete
```

Build/signing details and the GitHub release secrets: [`native/SIGNING.md`](native/SIGNING.md).
Unified architecture: [`docs/UNIFIED_ARCHITECTURE.md`](docs/UNIFIED_ARCHITECTURE.md).
Roadmap: [`native/ROADMAP.md`](native/ROADMAP.md).
Architecture audit: [`docs/NATIVE_APP_AUDIT.md`](docs/NATIVE_APP_AUDIT.md).

---

## Claude Desktop (MCP)

The `roonsage-mcp` executable is a small **MCP server** (stdio JSON-RPC) that lets Claude Desktop control RoonSage. It talks to the RoonSage server and exposes tools such as:

`roon_zones` · `roon_play_pause` · `roon_next` / `roon_previous` · `roon_set_volume` · `roon_adjust_volume` · `roon_mute` · `roon_set_shuffle` · `roon_set_repeat` · `roon_transfer_zone` · `roon_search_library` · `search_qobuz` · `get_library_stats` · `get_albums` · `filter_tracks` → `curate_and_play` · `validate_playlist` · `play_album` · `save_playlist` / `list_playlists` / `play_playlist` / `delete_playlist` · `get_listening_history` · `get_top_artists` · `get_taste_profile` · `sync_library`

Build it with `swift build` (target `roonsage-mcp`) and point your `claude_desktop_config.json` at the resulting binary.

---

## Audio Analyzer & Unified Server (v3.0)

`RoonSageAnalyzerApp` (plus CLI `roonsage-analyzer`) walks your music files in a single decode pass, extracts **BPM**, **learned HPCP musical key → Camelot**, **BS.1770 LUFS loudness**, **zero-shot CLAP tags**, and a **512-dim CLAP sonic embedding** per track, and serves both the Analyzer HTTP v2 API (`:5766`) and the unified `/api/*` intelligence server + ES6 webapp (`:5767`, optional `:5765` alias). All native Swift + Core ML — no Docker, no Python at runtime, no Ollama tagger, and no Qobuz dependency in the analyzer.

- **Performance & stability:** WAL-backed `DatabasePool` (auto passive checkpoint at ≥ 64 MB), single-query stats, off-main CLAP loading, FSEvents live watching, known-twin path caching, `unreadable_files.last_error` tracking, direct in-process sync (zero localhost HTTP round-trip), signature-keyed gzip cache with `ETag`/`304` and `?since=` incremental sync, and 512 KB chunked `/audio` streaming.
- **Automatic Diagnostics:** Tracks per-operation `avg`/`p50`/`p95`/`max` latency, clusters recurring errors with normalized fingerprints and 5-minute burst alerts, monitors memory/idle-growth/WAL/HTTP-cache hit rate, detects main-thread UI hitches (`MainThreadWatchdog` ≥ 150 ms) and stalled pipeline stages, writes rotated JSONL logs, and exposes `"alerts"` in `/health` plus auth-gated `GET /diagnostics` (and `GET /api/analyzer/diagnostics`).
- **UI & UX (EN + NL):** 5-tab macOS 14+ interface (Overview, Analysis Pipeline + Problem Files with failure reasons, Devices & Network with QR code, Diagnostics with JSON export, Settings), 3-step onboarding wizard, 1-click CLAP model downloader, and a clean menubar popover.
- **CLI subcommands:** `analyze`, `tag`, `enrich`, `import-dataset`, `serve`, `stats`, `diagnostics [--url u] [--db path] [--export f] [--tail N]`, `unreadable [--clear]`, `backup <dest>`, `vacuum`, `matchcheck`, `validate`, `key`.
- **Full API reference:** [`docs/API.md`](docs/API.md).

---

## Repository layout

| Path | What |
|------|------|
| [`native/`](native/) | **Primary product** — unified Swift server, Audio Analyzer, bundled ES6 webapp, shared packages, scripts, and docs |
| [`docs/`](docs/) | Architecture (`UNIFIED_ARCHITECTURE.md`), API reference (`API.md`), audit (`NATIVE_APP_AUDIT.md`), and screenshots |

CI: `.github/workflows/native-tests.yml` (primary) runs the Swift suites; `release-analyzer.yml` builds and publishes `RoonSage-Analyzer-<version>.dmg` on `analyzer-v*` tags. (`release-macos.yml` and `release-ios.yml` remain for the retired/legacy client tracks.)

---

## License & credits

MIT — see [LICENSE](LICENSE). Licences of included software: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

- [Roon Labs](https://roon.app) for the Extension, Browse, and discovery (SOOD/MOO) APIs
- [GRDB.swift](https://github.com/groue/GRDB.swift) for the local database
- [ListenBrainz](https://listenbrainz.org) for open listening data
- [Last.fm](https://www.last.fm) for music intelligence and community tags
- [MusicBrainz](https://musicbrainz.org) for open music metadata
- [Qobuz](https://www.qobuz.com) for the lossless streaming catalogue
- [Anthropic](https://www.anthropic.com), [OpenAI](https://openai.com), [Google Gemini](https://ai.google.dev), and [Ollama](https://ollama.com) for the LLM backends
