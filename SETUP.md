# RoonSage Setup & Features Guide

**Installation, configuration, and feature guide for RoonSage v3.0 — the unified native macOS music server, Audio Analyzer, bundled ES6 webapp, [MacStatus](https://github.com/Georgemvp/MacStatus) integration, and Claude Desktop MCP.**

- [Quick Start](#quick-start)
- [System Requirements](#system-requirements)
- [RoonSage Analyzer (the server)](#roonsage-analyzer-the-server)
- [macOS App (client — retired)](#macos-app-client--retired)
- [iOS App (client — legacy)](#ios-app-client--legacy)
- [Architecture: Server & Clients](#architecture-server--clients)
- [Audio Analysis & Features](#audio-analysis--features)
- [Claude Desktop Integration (MCP)](#claude-desktop-integration-mcp)
- [Optional Services](#optional-services)
- [Features Deep-Dive](#features-deep-dive)
- [Configuration](#configuration)
- [Troubleshooting](#troubleshooting)

---

## Quick Start

RoonSage v3.0 runs as **one native macOS app** (`RoonSage Analyzer.app`) with multiple frontends:

1. **RoonSage Analyzer** (the unified server — runs once, stays on)
   - Connects to your Plex library and/or Roon Core (single Roon extension)
   - Analyzes your local audio files (BPM, HPCP Camelot key, LUFS, CLAP embeddings)
   - Serves the Analyzer HTTP API (`:5766`) and the unified `/api/*` server + bundled ES6 webapp (`:5767`, optional `:5765` alias)
   - Runs AI mixes, scheduled playlists (*Dagdeelmix*, *Ontdekkingsmix*), Taste v2, album covers, and Roon M3U8 export

2. **Webapp or [MacStatus](https://github.com/Georgemvp/MacStatus)** (the clients)
   - Open the built-in zero-build ES6 webapp directly at `http://<server-ip>:5767/` (or `:5765`)
   - Or pair with **[MacStatus](https://github.com/Georgemvp/MacStatus)** for a unified web dashboard, macOS menu bar app, and iPhone/iPad app (`com.roonsage.ios`)

**Setup in 3 minutes:**

1. Download **RoonSage-Analyzer-x.y.z.dmg** from [Releases](https://github.com/Georgemvp/roonsage/releases)
2. Drag **RoonSage Analyzer** to Applications, launch, and complete the 3-step onboarding wizard (music folder, optional 1-click CLAP model download, endpoints)
3. Both servers come up automatically (`:5766` Feature API and `:5767` Unified Server & Webapp, optional `:5765` alias)
4. Open `http://127.0.0.1:5767/` in your browser, or connect **[MacStatus](https://github.com/Georgemvp/MacStatus)** / Claude Desktop MCP

---

## System Requirements

### RoonSage Analyzer (unified server — required)
- **macOS 14 (Sonoma)** or later on a Mac with **Apple silicon** (M1 or newer)
- **Always-on machine** (Mac Mini recommended, near your Roon Core / Plex server for stability)
- **Roon Core** (version 1.8+) and/or **Plex Media Server** on the same network
- **Music library** on disk (FLAC, ALAC, M4A, AAC, MP3, WAV, AIFF; optional, for audio analysis). Ogg, Opus, WMA, APE and DSD files are skipped
- ~5–15 minutes per 1000 tracks for initial audio feature extraction

### Bundled Webapp & [MacStatus](https://github.com/Georgemvp/MacStatus) (clients)
- Any modern desktop or mobile browser for the bundled ES6 webapp (`:5767` / `:5765`)
- Or **[MacStatus](https://github.com/Georgemvp/MacStatus)** (web dashboard, macOS menu bar, iPhone/iPad app `com.roonsage.ios`) on the same LAN or Tailscale/ZeroTier

---

## RoonSage Analyzer (the server)

The **RoonSage Analyzer** is the core of RoonSage v3.0. It:

- **Registers as a Roon extension** — only one Roon extension per network, so the Analyzer owns this slot
- **Syncs your Plex/Roon library** — stores everything locally in GRDB SQLite
- **Serves HTTP on port 5767 (optional `:5765` alias)** — the bundled ES6 webapp, unified `/api/*` endpoints (AI mixes, schedules, Taste v2, discovery, Roon control), and legacy RoonSage routes
- **Extracts audio features** — analyzes BPM, musical key, loudness, and CLAP embeddings from your music files; serves via HTTP `:5766`
- **Scrobbles to Last.fm / ListenBrainz** — captures plays in real-time
- **Generates AI playlists & covers** — scheduled and on-demand playlists in Plex and M3U8 in Roon

The bundled webapp, **[MacStatus](https://github.com/Georgemvp/MacStatus)**, and `roonsage-mcp` are clients that talk to the Analyzer over HTTP.

### Installation

1. **Download** `RoonSage-Analyzer-x.y.z.dmg` (and optionally `SHA256SUMS.txt`) from [Releases](https://github.com/Georgemvp/roonsage/releases)
2. **Mount the DMG** and drag `RoonSage Analyzer.app` to `/Applications`
3. **Launch** from Applications or Spotlight
4. Follow the onboarding wizard:
   - **Music folder path** — where your FLAC/MP3/M4A files live (e.g. `/Volumes/Music`)
   - **Online lookups** — genres and popularity from MusicBrainz and Deezer, which receive the artist, title and album of your tracks. On by default
   - **CLAP Sonic Engine** — 1-click download inside the app (optional; BPM/key/loudness work without it)
   - **Trust my home network** — off by default: you approve each new device once under **Devices**. Turn it on to let every device on your own network in without a token; leave it off on a network that you share
   - **Optional integrations** — Plex, optional Roon Core, LLM provider, Last.fm, ListenBrainz, Discogs (Qobuz and the legacy Ollama tagger are no longer used in the Analyzer)

The app is signed and approved by Apple, so it opens without a security warning. See a warning anyway? Then the download is damaged or not from this repository: check it against `SHA256SUMS.txt`.

What is sent where, and who can reach the servers, is described in [`SECURITY.md`](SECURITY.md).

### First Run: Roon Authorization

When you first launch the Analyzer:

1. It searches for your Roon Core on the network (via UDP multicast)
2. It discovers and shows "Roon found at `192.168.1.x:9330`"
3. Click **"Authorize"** — the Roon authorization flow opens in a browser
4. In Roon, **allow RoonSage** as an extension
5. The Analyzer registers and starts syncing your library

Once synced (5–10 minutes for a typical library), the Analyzer is ready to serve clients.

**If Roon isn't discovered:**
- Verify Roon Core is running and on the same network
- Check that your network/firewall allows UDP multicast (port 23017)
- In the Analyzer's Advanced Settings, manually enter Roon Core IP + port (default `9330`)

### Audio Analysis (optional)

The Analyzer can walk your music library and extract:
- **BPM** (tempo, in beats per minute)
- **Camelot key** (musical key mapped to the DJ wheel)
- **CLAP embeddings** (512-dimensional sonic fingerprints)

This takes time (5–15 minutes per 1000 tracks) and is **optional**:
- **Without it**: library browsing, generation, and playback work fine. Sonic features (Music Map, Song Paths, Sonic Search) are disabled.
- **With it**: the Analyzer runs the audio analysis in the background or on-demand. Results are cached and served via HTTP `:5766`.

To enable analysis:
- Set **Music folder path** in the Analyzer settings
- The Analyzer automatically starts analyzing on launch if auto-start is enabled
- Or manually click **"Analyze"** to scan the folder

The Analyzer resumes from where it left off if interrupted (analysis is resumable).

---

## macOS App (client — retired)

> **Retired in v3.0:** The standalone `RoonSage.app` macOS desktop client was retired after `v1.10.301` and removed from `Package.swift`. Use the built-in ES6 webapp (`http://<server-ip>:5767/`), **[MacStatus](https://github.com/Georgemvp/MacStatus)**, or `RoonSage Analyzer.app` directly instead.

The archived `RoonSage.app` instructions below apply only to legacy releases (`v1.10.301` and earlier):

### Installation

1. **Download** `RoonSage-x.y.z.dmg` from [Releases](https://github.com/Georgemvp/roonsage/releases)
2. **Drag to Applications**
3. **Launch** and grant Notifications permission
4. The app auto-discovers the Analyzer (via Bonjour multicast on your local network)

The app is **signed and notarized**. If you see a security warning:
- Right-click → Open → Open
- Or System Settings → Privacy & Security → allow RoonSage

### Connecting to the Analyzer

**On the same network (home WiFi):**
- The app auto-discovers the Analyzer via Bonjour
- Wait a few seconds; it should show "Connected" and list your zones

**On a different network (e.g. office, on cellular):**
- You need **ZeroTier** (free peer-to-peer VPN at [zerotier.com](https://zerotier.com))
- Install ZeroTier on both the Analyzer Mac and your Mac
- Join the same ZeroTier network on both
- In the macOS app Settings, enter the Analyzer's ZeroTier IP (e.g. `192.168.192.x`)
- The app then proxies commands through the VPN

**Manual IP entry:**
- If Bonjour doesn't work, go to Settings and manually enter the Analyzer's IP + port (default `5767`)

### Features in the macOS app

- **Library browser** — track list, albums, artists; full-text search
- **Now Playing** — large artwork, transport controls, zone switcher
- **Generate playlists** — describe a mood; LLM analyzes and picks tracks
- **Taste profile** — top artists, genres, listening heatmap
- **DJ tools** — beatmatched sets with Camelot harmony (if analyzer is running)
- **Scrobble history** — what you've played (if Last.fm/ListenBrainz is set up)
- **Auto-updates** — check for app updates via menu bar

---

## iOS App (client — legacy)

> **Note:** On the author's setup, the standalone RoonSage iOS app (`native/iosapp`, latest `ios-v1.8.0`) has been superseded by the **[MacStatus](https://github.com/Georgemvp/MacStatus)** iPhone/iPad app (same bundle ID `com.roonsage.ios`). `native/iosapp` remains in-repo as a legacy option.

The **RoonSage iOS app** is a remote control for the Analyzer on your iPhone or iPad.

### Installation

**TestFlight beta:**
- Look for the TestFlight link in [Releases](https://github.com/Georgemvp/roonsage/releases)
- Tap the link and join the beta

**Or build from source:**
```bash
cd native/iosapp
xcodegen generate
open RoonSageiOS.xcodeproj
# Build and run in Xcode
```

### Connecting

**On your home WiFi:**
- The app auto-discovers the Analyzer via Bonjour
- You see zones and live playback

**Outside your network (cellular, different WiFi):**
1. Install **ZeroTier** on your iPhone (free app) and your Analyzer Mac
2. Join the same ZeroTier network on both
3. In iOS app Settings, enter the Analyzer's ZeroTier IP
4. Commands proxy through the VPN

### iOS Features

- **Lock Screen & Control Center** — play/pause/next from lock screen
- **Dynamic Island** (iPhone 14 Pro+) — currently playing track
- **Siri** — "Hey Siri, play next" works
- **Live Activities** — upcoming tracks and album art
- **Full library browser** — all the same features as the macOS app

---

## Architecture: Server & Clients

```
Your Network
┌──────────────────────────────────────────────────────┐
│                                                      │
│  Roon Core (9330) + Plex Media Server                │
│       ▼                                              │
│  ┌─────────────────────────────────────────────────┐ │
│  │ RoonSage Analyzer App (v3.0 unified server)     │ │
│  │ (always-on server — e.g. Mac Mini)              │ │
│  │                                                 │ │
│  │ ├─ Roon WebSocket connection (direct)           │ │
│  │ ├─ LibraryShareServer (:5767, alias :5765)      │ │
│  │ │   └─ Webapp (/), unified /api/*, legacy routes│ │
│  │ └─ Audio Features Server (:5766)                │ │
│  │     └─ /features, /embeddings, /diagnostics     │ │
│  └─────────────────────────────────────────────────┘ │
│                                                      │
└──────────────────────────────────────────────────────┘

┌─ Any Device ────────────────────────────────────────┐
│  Bundled ES6 Webapp (:5767) · MacStatus (web/iOS)   │
│  Claude Desktop MCP (roonsage-mcp)                  │
│  Talks to :5767 / :5765 (no Roon extension needed)  │
└─────────────────────────────────────────────────────┘
```

**Why this design:**

1. **Only one Roon extension per network** — the Analyzer permanently holds this slot
2. **One source of truth** — the Analyzer syncs once, then all clients read the same data
3. **Remote clients anywhere** — any Mac or iPhone can browse your library via HTTP
4. **Always-on guarantee** — the server stays connected to Roon, so scrobbles/notifications are captured even when clients are off

**Control flow:**

1. macOS/iOS app: user taps "Play"
2. App sends HTTP POST `/command` to the Analyzer (with action="playPause", zoneID, etc.)
3. Analyzer's RoonClient receives the command and sends it to Roon via WebSocket
4. Roon plays the track; the Analyzer relays zone state updates back to the app via `/playback` polls

---

## Audio Analysis & Features

The Analyzer can extract audio features from your music files. This is **optional** and takes time.

### What gets analyzed

- **BPM** (tempo)
- **Camelot key** (musical key as a DJ wheel position)
- **CLAP embeddings** (512-dimensional vectors representing the "sound" of each track)

These power:
- **Music Map** — 2D scatter plot of your library (X/Y = sound similarity, color = key)
- **Song Paths** — find the smoothest sonic bridge between two tracks
- **Sonic Search** — "dreamy ambient" → search by sound, not metadata
- **DJ Set builder** — beatmatched sets with harmonic (Camelot) transitions
- **Sonic Fingerprint** — your musical DNA (radar chart of your taste)

### How to run analysis

**In the Analyzer app (easiest):**
1. Settings → Music folder path → choose your music directory
2. Click "Analyze" (or let auto-start do it on next launch)
3. Progress bar shows analysis status
4. Takes 5–15 minutes per 1000 tracks

**From the CLI:**
```bash
roonsage-analyzer analyze /Volumes/Music --workers 4
roonsage-analyzer serve --port 5766   # then serve the results
```

### Data storage

- **Library database**: `~/Library/Application Support/RoonSage/library.db` (GRDB)
- **Analyzer database**: `~/Library/Application Support/RoonSageAnalyzer/analyzer.db` (+ `-wal` / `-shm`, WAL mode)
- **CLAP Core ML model**: `~/Library/Application Support/RoonSageAnalyzer/CLAP/` (1-click download inside the app)
- **Verified weekly DB backups**: `~/Library/Application Support/RoonSageAnalyzer/backups/`
- **Automatic diagnostics logs**: `~/Library/Application Support/RoonSageAnalyzer/diagnostics/events.jsonl` (+ `.1` rotated)
- **Shared app log**: `~/Library/Application Support/RoonSage/logs/roonsage.log`

All stays on your machine.

### Automatic Diagnostics & CLI

RoonSage Analyzer (v2.1+) includes built-in telemetry that automatically flags slow operations (`p50`/`p95`/`max`), recurring error bursts, main-thread UI hitches (`≥ 150 ms`), high memory or idle memory growth, large SQLite WAL files (`≥ 64 MB`, auto-checkpointed passively), and stalled pipeline stages.

- **In the app:** open the **Diagnostics** tab to inspect alerts, slowest operations, error clusters, filterable recent events, or export a JSON report.
- **Over HTTP:** `GET /diagnostics[?pretty=0|1]` (same auth rules as `/features`; no wildcard CORS) and `"alerts"` in `GET /health`.
- **From the CLI:**
  ```bash
  roonsage-analyzer stats
  roonsage-analyzer diagnostics --url http://127.0.0.1:5766 --export report.json
  roonsage-analyzer unreadable [--clear]
  roonsage-analyzer backup ~/Backups/analyzer.db
  roonsage-analyzer vacuum
  ```
  When the live server is unreachable, `roonsage-analyzer diagnostics` automatically falls back to reading persisted `events.jsonl` logs plus database integrity and WAL size.

---

## Claude Desktop Integration (MCP)

**MCP** (Model Context Protocol) lets Claude Desktop control RoonSage via natural language.

### Setup

1. **Build the MCP server**:
   ```bash
   cd native/RoonSage && swift build -c release --product roonsage-mcp
   ```

2. **Install to your system**:
   ```bash
   mkdir -p ~/.local/bin
   cp .build/release/roonsage-mcp ~/.local/bin/
   chmod +x ~/.local/bin/roonsage-mcp
   ```

3. **Configure Claude Desktop**:
   - Open `~/Library/Application Support/Claude/claude_desktop_config.json`
   - Add:
     ```json
     {
       "mcpServers": {
         "roonsage": {
           "command": "~/.local/bin/roonsage-mcp",
           "env": {
             "ROONSAGE_SERVER_URL": "http://192.168.1.x:5767"
           }
         }
       }
     }
     ```
   - Replace `192.168.1.x` with your Analyzer's IP
   - Restart Claude Desktop

4. **Test**: In Claude, ask "What's in my library?" or "Generate an upbeat 80s funk playlist"

### Available tools

~30 tools for:
- **Playback**: play/pause, next/prev, volume, shuffle, zone transfer
- **Search**: library filter, Qobuz search
- **Generation**: AI playlist generation, album recommendations
- **Intelligence**: taste profile, listening history, top artists
- **Control**: list zones, now playing, queue

---

## Optional Services

These unlock extra features but RoonSage works fine without them.

### Qobuz (client apps only)
- **Note:** RoonSage Analyzer v2+ has **no Qobuz sync, producers, or dependency**, and no legacy Ollama tagger (tagging uses zero-shot CLAP). Optional Qobuz settings exist only in the client apps if you use them.

### ListenBrainz
- **Enables**: scrobble plays to the open-source ListenBrainz database
- **Setup**: create account at [listenbrainz.org](https://listenbrainz.org), copy your API token, paste in Analyzer Settings

### Last.fm
- **Enables**: scrobble to Last.fm; Last.fm tags appear in track metadata
- **Setup**: create account at [last.fm](https://last.fm), authorize RoonSage, enter your username in Analyzer Settings

### LLM Provider
- **Default**: Anthropic (Claude)
- **Alternatives**: OpenAI, Ollama (local), or any OpenAI-compatible endpoint
- **Setup**: API key in Analyzer Settings

---

## Features Deep-Dive

### Library & Playback

**Browse**
- Track list, albums, artists; drill-down from album/artist
- Full-text search (title, artist, album)
- Filter by genre, decade, keywords, live/studio
- Sort by title, artist, play count

**Now Playing**
- Full-bleed album artwork with dominant-color tinting
- Transport: play/pause, scrub, next/prev
- Zone switcher (move playback between rooms)
- Queue preview
- Lock screen / Control Center controls (iOS)

### AI Curation

**Generate**
- Describe a mood: "upbeat 80s funk", "mellow ambient"
- LLM analyzes intent, picks 15–50 tracks from your library
- Auto-generates a playlist title + description
- Save or play immediately

**Ask**
- One-liner vibe: "something to cook to"
- Instantly playable results

**Recommend**
- Album recommendations based on your taste
- Grounded in your library (not hallucinated)

### Sonic Intelligence (requires audio analysis)

**Sonic Fingerprint**
- Radar chart of your musical DNA
- Based on your top-played tracks
- Recommendations ranked by sound similarity

**Music Map**
- 2D scatter plot of every analyzed track
- X/Y = sound similarity, Color = Camelot key
- Tap to play any track

**Sonic Search**
- "Dreamy ambient piano", "funky bass grooves"
- Matches against embeddings, not metadata

**Song Paths**
- Smoothest sonic bridge between two tracks
- Nearest-neighbor walk + optional mood bias

**Song Alchemy**
- Vector math: add/subtract tracks to blend sounds
- "Like Track A but more energetic?"

**Sonic Radio**
- Endless artist-seeded stations (Roon library)
- AI artist radios (auto-refreshed Qobuz playlists)

### DJ Tools (requires audio analysis)

**DJ Set**
- Beatmatched sets with BPM curve + energy arc
- Harmonic transitions via Camelot wheel
- Export as M3U or tracklist

**Live DJ**
- For now-playing track, suggest harmonically-compatible next tracks

### Taste Profile & Scrobbling

**Taste Profile**
- Top artists, genres, tags
- Listening heatmap (when you listen)
- Combined from local history + Last.fm + ListenBrainz

**Scrobble**
- Automatic to Last.fm / ListenBrainz
- Captures plays in real-time

---

## Configuration

### Analyzer Settings (4 tabs)

| Tab | Key settings |
|-----|--------------|
| **Analysis** | Parallel analyses (workers), excerpt length (full track default), sample rate, FSEvents live folder watch, auto-start at launch, BPM min/max/prior, 1-click CLAP model download/folder/reload |
| **Server** | Feature API port (`:5766`) start/stop, Share Server (`:5767`) toggle, access token reveal/copy, enforce device approval, launch at login |
| **Integrations** | Plex PIN sign-in & import, optional Roon Core sync/reauthorize, LLM provider (Ollama, Anthropic, OpenAI, Gemini, Custom), ListenBrainz token/loves/playlists, Last.fm auth/history/playlists, Discogs PAT, path of a metadata database that you built yourself (`native/scripts/distill-datasets.sh`), Discovery source toggles & Discover Weekly tuning *(no Qobuz, no Ollama tagger)* |
| **Maintenance** | UI language (**System / English / Nederlands**), log level, Log Console viewer, DB size & memory usage, manual backup, vacuum, reveal data folder, SHA-256-verified app updater |

### macOS/iOS Client Settings

| Setting | What it does |
|---------|-------------|
| **Analyzer IP** | Auto-discovered via Bonjour; manual entry for different networks |
| **ZeroTier IP** | For remote access via ZeroTier VPN |
| **Theme** | Dark / Light / System |
| **Accent color** | Override the default gold |

---

## Troubleshooting

### Analyzer won't connect to Roon

**Problem**: "Roon not found" in the Analyzer.

**Solutions**:
1. Verify Roon Core is running on the same network
2. Check firewall allows UDP port 23017 (Roon discovery)
3. Try wired Ethernet on the Analyzer (more reliable)
4. In Analyzer Settings, manually enter Roon Core IP + port (default `9330`)
5. Restart both Analyzer and Roon

### macOS/iOS app can't connect to Analyzer

**Problem**: App says "Analyzer not found" or "Connection failed".

**Solutions**:
1. Verify Analyzer is running and Roon is connected (check Analyzer window)
2. Both on same WiFi? → Wait a few seconds; Bonjour discovery takes time
3. Different networks? → Set up ZeroTier on both devices and enter ZeroTier IP in app Settings
4. Check firewall on Analyzer Mac: System Settings → Firewall → allow "RoonSageAnalyzerApp"
5. Find Analyzer's IP: System Preferences → Network → copy IP, enter manually in app Settings

### Audio features not working

**Problem**: Music Map, Song Paths, Sonic Search are grayed out.

**Solutions**:
1. Is Analyzer running? → Check Analyzer app window
2. Is analysis done? → Wait for progress bar to finish
3. Did you set a music folder? → Analyzer Settings → Music folder path
4. Did you click "Analyze"? → Click it, wait for progress
5. Restart both Analyzer and the client app

### Analysis is very slow or files fail

**Problem**: Analyzing 1000 tracks takes an hour+, or some files are skipped.

**Solutions**:
1. Open the **Diagnostics** tab to inspect `Slowest Operations`, `UI Hitches`, `SQLite WAL`, and memory footprint (or run `roonsage-analyzer diagnostics --export report.json`).
2. Open **Analysis → Problem Files** (or run `roonsage-analyzer unreadable`) to see the exact decode/analysis failure reason for each skipped file and retry individual or all files.
3. Keep **Parallel analyses** at `3` for external spinning HDDs (higher only on fast SSDs).
4. Let it run overnight; analysis is resumable and FSEvents automatically picks up new files.

### Playback timeout on large playlists

**Problem**: Curating 50+ tracks times out before playback starts.

**Solutions**:
1. This is expected for very large queues (Roon queues slowly)
2. Curate fewer tracks (25–40) per batch
3. Or increase Roon queue timeout in Analyzer Settings

### Scrobbling not working

**Problem**: Last.fm or ListenBrainz shows "not scrobbling".

**Solutions**:
1. Check API key / username is correct in Analyzer Settings
2. Verify track has both artist and title (required)
3. Check internet connection
4. Refresh credentials: clear and re-paste the token/username in Settings

---

## Need Help?

- **Docs**: [README.md](README.md), [UNIFIED_ARCHITECTURE.md](docs/UNIFIED_ARCHITECTURE.md), [API.md](docs/API.md), [ROADMAP.md](native/ROADMAP.md), [Architecture Audit](docs/NATIVE_APP_AUDIT.md)
- **Companion**: [MacStatus](https://github.com/Georgemvp/MacStatus) (unified web dashboard & iPhone app)
- **Issues**: [GitHub Issues](https://github.com/Georgemvp/roonsage/issues)
- **Discussions**: [GitHub Discussions](https://github.com/Georgemvp/roonsage/discussions)

