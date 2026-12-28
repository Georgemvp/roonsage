<div align="center">

# 🎵 RoonSage

**AI Music Curator & local CLAP neural audio engine for Roon — AI Studio, AI Discovery, autonomous scheduled playlists, Sonic AI search & 2D sound map, Taste Model v2, full web Library Analyzer, and a redesigned EN + NL webapp with 6 curated themes & `⌘K` command palette. Runs natively on macOS (Apple silicon) and in multi-arch Linux Docker (`amd64` / `arm64`).**

[![Native Tests](https://github.com/Georgemvp/roonsage/actions/workflows/native-tests.yml/badge.svg?branch=main)](https://github.com/Georgemvp/roonsage/actions/workflows/native-tests.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![Swift 5.9+](https://img.shields.io/badge/Swift-5.9+-F05138.svg)](https://swift.org)
[![Platforms](https://img.shields.io/badge/Platforms-macOS%2014%20%C2%B7%20Linux%20Docker-007AFF.svg)](#requirements)
[![Analyzer](https://img.shields.io/github/v/tag/Georgemvp/roonsage?filter=analyzer-v*&label=Release&color=e5a00d)](https://github.com/Georgemvp/roonsage/releases)
[![ListenBrainz](https://img.shields.io/badge/ListenBrainz-integrated-eb743b.svg)](https://listenbrainz.org)
[![Last.fm](https://img.shields.io/badge/Last.fm-integrated-d51007.svg)](https://www.last.fm)

_Single shared Swift codebase for **Roon only** or **Plex + Roon** — native macOS app or headless Linux Docker container (`roonsage-server`). No Python backend, no Plex required._

[Nederlands](README.nl.md) · [Setup Guide](SETUP.md) · [Docker Guide](docs/DOCKER.md) · [Overview](#what-is-roonsage) · [Requirements](#requirements) · [Screenshots](#screenshots) · [Features](#features) · [Architecture](#architecture) · [Build & run](#build--run) · [Claude Desktop](#claude-desktop-mcp) · [API](docs/API.md)

</div>

---

**RoonSage v3.7** (`RoonSage Analyzer.app`, CLI & headless Linux Docker image `roonsage-server`) turns your local music library into an **AI-powered listening studio** for **Roon**. It pairs your own LLM (**Mistral**, **Anthropic**, **OpenAI**, **Google Gemini**, or free local **Ollama**) with local **512-dim CLAP audio embeddings** (Core ML on macOS, optional ONNX Runtime on Linux), **Taste Model v2**, a full **Library Analyzer** dashboard right inside the browser, and a sleek **6-theme EN + NL webapp** (`:5767`, optional `:5765` alias) featuring a frosted glass shell, glowing AI Studio composer, `⌘K` command palette, and real-time cost tracking.

- **AI Studio & mix refinement:** Describe a mood, era, or listening moment — the AI writes custom liner notes, picks only real tracks from your library with per-track reasons, balances familiar favorites with fresh discoveries, and lets you refine mixes in plain language (*keep* / *exclude* / *tweak*).
- **AI Music Discovery (`#ontdekken`):** Surfaces new artists you don't own yet and missing albums from artists you love — scored against your audio embeddings and listening habits, with 30-second audio previews and thumbs up/down feedback that steers future rounds.
- **Autonomous AI Schedules & Taste Model v2:** *Daypart Mix*, *Discovery Mix*, and custom daily/weekly playlists rebuild on schedule while adapting to time of day and optional weather. The learned Taste v2 model tracks held-out accuracy (`AUC`) in a live ring gauge and exposes every signal driving your picks.
- **Sonic AI & 2D Sound Map:** Free-text CLAP sound search (*"dreamy ambient piano"*, *"funk with brass horns"*), Vector Alchemy (add/subtract tracks), and Harmonic DJ transitions (BPM + Camelot).
- **Your library as a sky:** Every song is a dot and what sounds alike sits close together. Zoom in, colour by genre, energy, year or plays, tap a song to play it, or circle an area to make a mix of it.
- **Full-screen Now Playing:** Cover, turntable or retro display, lyrics that move along, and a DJ line about the song built from checked facts (optionally worded by your AI, read aloud on the device you are looking at).
- **A week at a glance:** See when each playlist is refreshed, what was latest and what is next, and let a mix start by itself in a Roon zone.
- **Roon only or Plex + Roon:** Choose your **Library mode** in Onboarding, macOS Settings, or Webapp Settings. **Roon only** needs no Plex at all — exporting playlists atomically as `.m3u8` files to your Roon watched folder with local artwork fallback. **Plex + Roon** adds full Plex sync, moods, and collages.
- **Transparent AI spend & 6 curated themes:** Interactive 30-day **AI Usage & Costs** dashboard (`GET /api/usage`) breaks down estimated cost by day, feature, and model (free with Ollama). Switch anytime between **Midnight**, **Sunset Amber**, **Aurora**, **OLED Black**, **Daylight**, and **macOS Silver**.
- **Fast, local & reliable:** Single-pass 48 kHz decode (Apple Accelerate on macOS; `ffmpeg`/`ffprobe` + pure-Swift DSP on Linux), WAL-backed SQLite `DatabasePool`, FSEvents / polling watcher, automatic **Diagnostics** (`GET /diagnostics`, `roonsage-analyzer diagnostics`), SHA-256-verified auto-updater, and live SSE (`/api/events`).
- **WebApp Library Analyzer (`#analyzer`) & Linux Docker:** Monitor and control all 11 analysis stages, inspect problem files, approve/revoke paired devices, and run database backups, vacuum, and diagnostics directly in the browser. Run natively on macOS or deploy anywhere via multi-arch Docker (`linux/amd64` + `linux/arm64`) — see [`docs/DOCKER.md`](docs/DOCKER.md).

See [`SECURITY.md`](SECURITY.md) for network access controls and privacy details, and [`docs/API.md`](docs/API.md) for the HTTP API reference (including integration endpoints for custom dashboards).

---

## Requirements

- **macOS 14 (Sonoma) or later on Apple silicon (M1 or newer)** — native `RoonSage Analyzer.app` uses Core ML and Accelerate for fast local audio analysis.
- **OR Linux Docker (`linux/amd64` / `linux/arm64`)** — headless `roonsage-server` container with `ffmpeg`/`ffprobe`, SQLite FTS5 + snapshots, and optional **ONNX Runtime** CLAP embeddings for NAS, Unraid, Proxmox, and Linux servers. See [`docs/DOCKER.md`](docs/DOCKER.md).
- **Roon Core on the same network** — works with **any** Roon Core platform (**ROCK, Nucleus, Linux, Windows, or macOS**). RoonSage runs as a standard Roon Extension next to your Core.
- **Local music folder (read-only)** — FLAC, ALAC, M4A, AAC, MP3, WAV, AIFF (optional if you only want Roon transport/scrobbling). Ogg, Opus, WMA, APE, and DSD files are skipped.
- **Plex (optional)** — only needed if you choose **Plex + Roon** mode.

> Download `RoonSage-Analyzer-<version>.dmg` (plus `SHA256SUMS.txt` and `roonsage-analyzer-cli-<version>.zip`) from [Releases](https://github.com/Georgemvp/roonsage/releases). Drag to `/Applications`, launch, complete the 3-step wizard, then open `http://localhost:5767` and authorize the extension in **Roon → Settings → Extensions**.

---

## Screenshots

### Webapp (`http://localhost:5767` — EN + NL, 6 Themes, `⌘K` Command Palette)

| AI Studio & Mix Composer | AI Music Discovery (30s Previews) |
| :---: | :---: |
| ![AI Studio](docs/images/webapp/mixes.png) | ![AI Discovery](docs/images/webapp/discover.png) |
| **Autonomous Scheduled AI Mixes** | **Sonic AI & 2D Sound Map** |
| ![Scheduled AI](docs/images/webapp/schedules.png) | ![Sonic AI](docs/images/webapp/search.png) |

| AI Taste Model v2 (`AUC` Accuracy Ring) |
| :---: |
| ![AI Taste](docs/images/webapp/taste.png) |

*Captured from the bundled `RoonSageWebApp` (Midnight theme) using anonymized demo data in Roon-only mode.*

### macOS App (`RoonSage Analyzer.app` — EN + NL)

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

RoonSage is a **unified native Swift/SwiftUI music server, audio analyzer, and webapp** (`RoonSage Analyzer.app`) built for **macOS 14+ on Apple silicon**. It analyzes your local music files with Core ML CLAP embeddings, mirrors your **Roon** (and optional **Plex**) library into a local **GRDB** (SQLite) database, and delivers AI mix curation, Taste v2 analytics, scheduled playlists, harmonic DJ tools, and Roon playback control over HTTP.

Design principles:

- **Library-first** — every suggested track exists in your own library; nothing is hallucinated.
- **Roon-first, Plex-optional** — switch explicitly between **Roon only** and **Plex + Roon** at any time in Onboarding, macOS Settings, or Webapp Settings.
- **Local-first** — library metadata, listening history, Taste v2 model, and audio features live in local SQLite databases on your Mac.
- **AI assists, you decide** — the LLM proposes with per-track reasons and surfaces errors honestly instead of silently filling gaps; playback always goes through your real Roon zones.
- **English & Dutch localization** — both the macOS app and the bundled webapp ship with full EN + NL localization (auto-detecting system/browser language, overridable anytime).

---

## Features

### Bundled Webapp & Roon/Plex control
- **Zero-build ES6 Webapp (`:5767` / `:5765`)** — 7 responsive tabs (*Studio / Mixes*, *Discover*, *Scheduled*, *Search / Sonic AI*, *Taste*, *Analyzer*, *Settings*) for desktop and phone, with PWA manifest/icons, album covers (Plex or local embedded/sidecar art), live search, mix adjustment, full analyzer/device/diagnostics controls, and a persistent Roon player bar.
- **Roon transport & zone control** — zones, live now-playing position (`/api/roon/now` & SSE `/api/events`), play/pause, next/previous, volume, shuffle/repeat, zone transfer, and grouping via a single Roon Extension.
- **M3U8 playlist export for Roon** — saves mixes and scheduled playlists atomically to your Roon watched folder (`_Playlists`) with relative POSIX paths.
- **Optional Plex integration** — when set to **Plex + Roon**, syncs your Plex music library (auto-selecting the largest music section), proxies artwork, fetches moods, creates/updates Plex playlists with 4-album cover collages, and syncs ratings.

### AI curation, scheduled mixes & taste
- **Smart Mix Generator (SSE)** — describe a mood/genre/era; the LLM picks real tracks from your library with per-track reasons, artist diversity caps, whole-word live filtering, and demo/studio-take filtering. Explicit errors replace silent fallbacks.
- **Scheduled mixes & moments** — *Daypart Mix* (*Dagdeelmix*), *Discovery Mix* (*Ontdekkingsmix*), and custom daily/weekly schedules with season & optional weather context (disabled by default until you enter coordinates; uses your local timezone).
- **Taste v2 & Insights** — learned affinity & balance model combining Roon play/skip events, ListenBrainz listening history, and optional Plex moods/votes, with held-out AUC tracking and mix run insights.
- **Journey SLERP & Album Recommender** — smooth embedding journeys between tracks/moods and grounded album suggestions.
- **Usage & cost tracking** — `GET /api/usage` logs tokens, cached input, and estimated USD cost per day, model, and purpose (prompts and answers are never stored).
- LLM providers: **Ollama** (local, free), **Mistral**, **Anthropic**, **OpenAI**, **Google Gemini**, and any **OpenAI-compatible** custom endpoint.

### Sonic intelligence (CLAP embeddings)
The sonic features run over **CLAP sonic embeddings** (512-dim vectors extracted per track via Core ML), with a rule-based BPM/Camelot/energy/tag fallback before analysis completes.
- **Sonic Search** — free-text query ("dreamy ambient piano", "energetic funk with horns") → CLAP text encoder → cosine match against your library.
- **Music Map** — 2D scatter of analyzed tracks laid out by sound (UMAP over CLAP embeddings), colored by genre, energy, year or plays; tap any dot to inspect or play, or circle an area to make a mix.
- **Song Paths & Sonic Journey** — smooth nearest-neighbor bridges between two tracks through the embedding space.
- **Song Alchemy** — add/subtract track vectors to blend or steer a selection.
- **Discovery Corner** — surfaces new artists you don't own yet and missing albums from artists you play, with 30-second audio previews (`GET /discovery/fragment?id=`), honest factual reasons, and accept/reject feedback.

### DJ tools
- **DJ Set** — beatmatched, Camelot-compatible sets with a BPM curve, energy arc, and harmonic transitions.
- **Live DJ** — for any seed track, suggests harmonically-compatible next tracks (Camelot + BPM).
- **Export** sets as readable tracklists or **M3U8** (with BPM/Camelot).

### Scrobbling & history
- Per-zone listening monitor with a gated scrobble coordinator → **ListenBrainz** + **Last.fm** (now-playing + listen submission), local `listening_history`, and a 90-day ListenBrainz backfill path.
- **Automatic Last.fm sync** — pulls new scrobbles every 15 minutes, capturing plays from Roon ARC and other sources.

---

## Architecture

```
native/
├── RoonProtocol/                 # Roon discovery + transport, pure Swift
│   └── Sources/RoonProtocol/     #   SOOD (UDP discovery), MOO frame codec, RoonServices
├── RoonSage/                     # Unified SPM package (macOS 14 / iOS 17)
│   └── Sources/
│       ├── RoonSageCore/         #   RoonClient, optional Plex, GRDB (v52–v58), Taste v2, mixes,
│       │                         #   LibraryMode, scheduler, LibraryShareServer + UnifiedAPIRouter (:5767 / :5765)
│       ├── RoonSageUI/           #   Shared SwiftUI views, Theme, EN/NL localization
│       ├── RoonSageWebApp/       #   Bundled zero-build EN/NL ES6 webapp (AnalyzerApp-only)
│       ├── AudioAnalysis/        #   BPM, key→Camelot, FFT, metadata, fuzzy matching, Linux shims (no Core ML)
│       ├── COnnxRuntime/         #   Optional ONNX Runtime C API bridge (Linux only)
│       ├── CLAPEngine/           #   CLAP models (Core ML / ONNX Runtime) + single-pass decoder (Analyzer-only)
│       ├── AnalyzerCore/         #   Library walk, WAL FeatureStore, HTTP v2 (:5766), diagnostics, calibration
│       ├── RoonSageAnalyzer/     #   roonsage-analyzer CLI (analyze / serve / stats / diagnostics / ...)
│       ├── RoonSageAnalyzerApp/  #   Single macOS daemon app (Analyzer + Unified Server + Webapp)
│       ├── RoonSageServer/       #   roonsage-server headless Linux/Docker binary (SwiftNIO + Webapp)
│       └── RoonSageMCP/          #   roonsage-mcp — MCP server for Claude Desktop (stdio)
└── iosapp/                       # Legacy standalone iOS client (xcodegen)
```

`RoonSageAnalyzerApp` hosts both HTTP servers in one macOS process (see [`docs/UNIFIED_ARCHITECTURE.md`](docs/UNIFIED_ARCHITECTURE.md)):

- **Analyzer HTTP API (`:5766`)** — `AnalyzerCore`: `/features`, `/embeddings`, `/text-embed`, `/audio-embed`, `/audio`, `/artwork`, `/lyrics`, `/genres`, `/diagnostics`, and `/health`.
- **Unified Server & Webapp (`:5767`, optional `:5765` alias)** — `LibraryShareServer` + `UnifiedAPIRouter`: serves the bundled ES6 webapp at `/`, unified `/api/*` + SSE routes (`/api/events`) for mixes, schedules, Taste v2, discovery, Roon control, Sonic Lab, DJ tools, audio Range streaming, and Analyzer diagnostics. Open to any local client or custom home-server dashboard.

> **Retired & legacy clients:** The standalone macOS desktop client `RoonSage.app` was retired after `v1.10.301` and removed in v3.4.0. The standalone iOS project in [`native/iosapp`](native/iosapp) (`ios-v*`, latest `ios-v1.8.0`) remains as a legacy option; the responsive webapp at `:5767` works on iPhone and iPad directly (and can be added to the Home Screen as a PWA).

---

## Build & run

Requires Xcode 15+ (macOS 14 SDK) and Swift 5.9+.

```bash
# Build & run Linux Docker image (see docs/DOCKER.md for Compose & optional ONNX CLAP setup)
docker compose up -d
# Optional: export ONNX CLAP models for Sonic AI on Linux
python3 native/scripts/convert_clap_to_onnx.py --out ./data/clap

# Analyzer / Unified Server app DMG (signs/notarizes when signing env is set — see native/SIGNING.md)
cd native && ./scripts/build-analyzer-release.sh 3.7.0

# Run the Swift test suites
cd native/RoonProtocol && swift test
cd native/RoonSage     && ROONSAGE_CLAP_CPU_ONLY=1 swift test

# Verify localization keys & full local CI suite
./native/scripts/check-localization.sh --strict
./native/scripts/check-local.sh HEAD --no-report

# Always build release before tagging (release strict-concurrency catches more than debug)
cd native/RoonSage && swift build -c release -Xswiftc -strict-concurrency=complete
```

Build/signing details: [`native/SIGNING.md`](native/SIGNING.md) · Unified architecture: [`docs/UNIFIED_ARCHITECTURE.md`](docs/UNIFIED_ARCHITECTURE.md) · API reference: [`docs/API.md`](docs/API.md) · Roadmap: [`native/ROADMAP.md`](native/ROADMAP.md).

---

## Claude Desktop (MCP)

The `roonsage-mcp` executable is a small **MCP server** (stdio JSON-RPC) that lets Claude Desktop control RoonSage:

`roon_zones` · `roon_play_pause` · `roon_next` / `roon_previous` · `roon_set_volume` · `roon_adjust_volume` · `roon_mute` · `roon_set_shuffle` · `roon_set_repeat` · `roon_transfer_zone` · `roon_search_library` · `get_library_stats` · `get_albums` · `filter_tracks` → `curate_and_play` · `validate_playlist` · `play_album` · `save_playlist` / `list_playlists` / `play_playlist` / `delete_playlist` · `get_listening_history` · `get_top_artists` · `get_taste_profile` · `sync_library`

Build it with `swift build -c release --product roonsage-mcp` and point your `claude_desktop_config.json` at the binary.

---

## Audio Analyzer & CLI

`roonsage-analyzer` shares the same Core ML + SQLite engine as the macOS app and provides:

`analyze` · `tag` · `enrich` · `import-dataset` · `serve` · `stats` · `diagnostics [--url u] [--db path] [--export f] [--tail N]` · `unreadable [--clear]` · `backup <dest>` · `vacuum` · `matchcheck` · `validate` · `key`

See [`docs/API.md`](docs/API.md) for all `:5766` and `:5767` endpoints.

---

## Repository layout

| Path | What |
|------|------|
| [`native/`](native/) | **Primary product** — unified Swift server, Audio Analyzer, bundled ES6 webapp, shared packages, scripts, and docs |
| [`docs/`](docs/) | Architecture (`UNIFIED_ARCHITECTURE.md`), API reference (`API.md`), audit (`NATIVE_APP_AUDIT.md`), and screenshots |

CI: `.github/workflows/native-tests.yml` (primary) runs the Swift suites; `release-analyzer.yml` builds, signs, notarizes, and publishes `RoonSage-Analyzer-<version>.dmg` + CLI zip on `analyzer-v*` tags.

---

## License & credits

MIT — see [LICENSE](LICENSE). Licences of included software: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

- [Roon Labs](https://roon.app) for the Extension, Browse, and discovery (SOOD/MOO) APIs
- [SUB/WAVE](https://github.com/perminder-klair/subwave) for the ideas behind the sky, the listening screen, the DJ line and the mix fit
- [GRDB.swift](https://github.com/groue/GRDB.swift) for the local database
- [ListenBrainz](https://listenbrainz.org) for open listening data
- [Last.fm](https://www.last.fm) for music intelligence and community tags
- [MusicBrainz](https://musicbrainz.org) for open music metadata
- [Anthropic](https://www.anthropic.com), [OpenAI](https://openai.com), [Google Gemini](https://ai.google.dev), [Mistral](https://mistral.ai), and [Ollama](https://ollama.com) for the LLM backends
