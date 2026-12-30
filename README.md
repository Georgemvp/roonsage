<div align="center">

# 🎵 RoonSage

**Your own music library, with a curator that has actually listened to it.**

RoonSage analyses the sound of every song you own, learns what you like, and turns that into mixes, discoveries and a listening room in your browser. It plays through Roon, or straight on the device in your hand.

[![Native Tests](https://github.com/Georgemvp/roonsage/actions/workflows/native-tests.yml/badge.svg?branch=main)](https://github.com/Georgemvp/roonsage/actions/workflows/native-tests.yml)
[![Release](https://img.shields.io/github/v/tag/Georgemvp/roonsage?filter=analyzer-v*&label=Release&color=e5a00d)](https://github.com/Georgemvp/roonsage/releases)
[![Platforms](https://img.shields.io/badge/Platforms-macOS%2014%20%C2%B7%20Linux%20Docker-007AFF.svg)](#requirements)
[![Swift 5.9+](https://img.shields.io/badge/Swift-5.9+-F05138.svg)](https://swift.org)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

[Nederlands](README.nl.md) · [Get started](#get-started) · [Screens](#a-look-around) · [Features](#features) · [AI and privacy](#ai-cost-and-privacy) · [Architecture](#architecture) · [Development](#development) · [Setup guide](SETUP.md) · [API](docs/API.md)

</div>

![AI Studio: describe what you are in the mood for](docs/images/webapp/studio.jpg)

- **Only your own music in a mix.** The AI chooses from songs that exist in your library. Nothing is made up.
- **It knows how music sounds.** Every song is analysed on your own machine: tempo, key, energy, loudness and a CLAP fingerprint of the sound itself.
- **Works with Roon alone.** Plex is optional, and so is a paid AI: Ollama and Apple Intelligence are free.
- **One app, one web page.** A native Mac app (or a Docker container) serves a page in English and Dutch for computer, tablet and phone.

---

## Get started

1. Download `RoonSage-Analyzer-<version>.dmg` from [Releases](https://github.com/Georgemvp/roonsage/releases), drag the app to `/Applications` and open it. It is signed and notarized.
2. Follow the wizard: choose your music folder, choose **Roon only** or **Plex + Roon**, and download the sound model.
3. Allow the extension in **Roon → Settings → Extensions**.
4. Open **`http://localhost:5767`**. On a phone, use the QR code under **Devices** and add the page to your Home Screen.

You can use the page while the analysis runs. A large library takes its time: every song is decoded in full.

On Linux or a NAS:

```bash
docker compose up -d
```

The Docker image is a **beta**, see the [Docker guide](docs/DOCKER.md). Everything else is in the [setup guide](SETUP.md).

### Requirements

| | |
|---|---|
| **Mac** | macOS 14 or later on Apple silicon |
| **or Linux** | Docker on `amd64` or `arm64`; sound search needs the optional ONNX model |
| **Roon** | Any Roon Core on your network: ROCK, Nucleus, Linux, Windows or macOS |
| **Music** | A local folder, only read, never changed: FLAC, ALAC, M4A, AAC, MP3, WAV, AIFF. Ogg, Opus, WMA, APE and DSD are skipped |
| **Optional** | Plex, an AI key, ListenBrainz, Last.fm |

---

## A look around

### A mix with a reason for every song

Describe a mood, an era or a moment. You get a mix with a short story, the reason for each song, the energy curve, and how well each song runs into the next. Then adjust it in plain words: *calmer*, *older*, *less guitar*.

![A finished mix with story, energy curve and reasons](docs/images/webapp/mix.jpg)

### The listening room

Full screen, with lyrics that move along and a DJ who tells something about the song. Choose from six looks: cover, drift, record player, liquid glass, unit and retro display.

| Cover | Record player |
| :---: | :---: |
| ![Listening room with cover, DJ card and lyrics](docs/images/webapp/listening-room.jpg) | ![Listening room with a record player](docs/images/webapp/listening-room-vinyl.jpg) |

### Your library as a sky

Every dot is a song, and what sounds alike sits close together. Zoom, colour by genre, energy, year or plays, tap a dot to hear it, or circle an area to make a mix of it.

![Star map of a music library, coloured by genre](docs/images/webapp/galaxy.jpg)

### And the rest

| Search by sound | Discover |
| :---: | :---: |
| ![Sonic AI: search by describing a sound](docs/images/webapp/sonic-ai.jpg) | ![Discover: new artists and missing albums](docs/images/webapp/discover.jpg) |
| **Your week of mixes** | **Your taste** |
| ![Scheduled mixes in a week view](docs/images/webapp/schedules.jpg) | ![Taste: how well RoonSage predicts what you play](docs/images/webapp/taste.jpg) |
| **Your year** | **The analyzer** |
| ![Your Year with story, totals and listening calendar](docs/images/webapp/year.jpg) | ![Library Analyzer in the browser](docs/images/webapp/analyzer.jpg) |

### On your phone

<p align="center">
  <img src="docs/images/webapp/phone-studio.jpg" width="30%" alt="AI Studio on a phone">
  <img src="docs/images/webapp/phone-listening-room.jpg" width="30%" alt="Listening room on a phone">
  <img src="docs/images/webapp/phone-year.jpg" width="30%" alt="Your Year on a phone">
</p>

### Six themes

Midnight, Sunset Amber, Aurora, OLED Black, Daylight and macOS Silver.

![Sonic AI in the Daylight theme](docs/images/webapp/themes-light.jpg)

### The Mac app

| Overview | Analysis |
| :---: | :---: |
| ![Mac app: overview](docs/images/analyzer/overview.png) | ![Mac app: analysis pipeline](docs/images/analyzer/pipeline.png) |
| **Devices** | **Diagnostics** |
| ![Mac app: devices and QR code](docs/images/analyzer/network.png) | ![Mac app: diagnostics](docs/images/analyzer/diagnostics.png) |
| **Settings** | **First start** |
| ![Mac app: settings](docs/images/analyzer/settings.png) | ![Mac app: setup wizard](docs/images/analyzer/onboarding.png) |

*All artists, albums, covers and numbers in these pictures are made up.*

---

## Features

### Mixes
- **AI Studio** makes a mix from a prompt, an album from an idea, or a journey from one sound to another.
- **Sounds of your library** are ready-made moods from your own collection. Each tap gives a new mix.
- **Scheduled mixes** are refreshed daily, weekly or with every part of the day. They follow the season and, if you enter a location, the weather. A schedule can start by itself in a Roon zone.
- **Honest errors.** If the AI fails or finds too little, it says so. It never quietly fills up the list.
- **Christmas music** stays out of your mixes outside the season you set.

### Listening
- **Roon control**: zones, play, pause, skip, seek, volume, shuffle, repeat, transfer and grouping. The page follows Roon live.
- **This device** plays your files in the browser itself, without Roon.
- **The DJ** talks from checked facts about the song, the album and the artist. With AI on, it words them in a warm, expert or night style; a sentence with a name or number outside the facts is dropped. It can read aloud on the device you are looking at.
- **Lyrics** move along, can be translated, and tapping a line jumps to it.
- **Playlists** go to Roon as `.m3u8` files, or to Plex with a cover.

### Finding music
- **Search by sound**: *"dreamy ambient piano"*, *"funk with brass horns"*. It searches the audio, not the titles.
- **Alchemy** adds and subtracts songs: more of this, less of that.
- **DJ sets** match tempo and key, with an energy curve and transitions.
- **Smart lists** combine your own rules, and **lyric themes** find songs by what they are about.
- **Discover** suggests new artists and missing albums, with a 30-second preview and a reason. Thumbs steer the next round. It can also show news and concerts, and send albums to a SoulSync wishlist.

### Your taste
- **A taste model** learns from plays, skips and favourites. It shows how often its prediction is right.
- **You decide what counts**: keep an artist or a song out of what it learns.
- **Your Year** has a story, totals, a calendar and a card to share.
- **Listening history** goes to ListenBrainz and Last.fm, and older plays come in from both. Exports of Spotify and Google Takeout can be imported.

### Your library
- **Eleven analysis stages** that you can follow, pause and restart from the browser.
- **A health check** lists songs without analysis or year, unlinked songs, duplicates and damaged files.
- **Optional extra sources**, each with its own switch: MusicBrainz, Discogs, Wikipedia, Deezer, TheAudioDB, Genius and Last.fm.
- **Maintenance**: backups that are checked, an offer to restore after damage, diagnostics, and updates that are only installed when their signature and checksum are right.

---

## AI, cost and privacy

| Provider | Where it runs | Cost |
|---|---|---|
| **Ollama** | Your own computer | Free |
| **Apple Intelligence** | Your Mac, macOS 26 or later | Free |
| **Mistral, Anthropic, OpenAI, Google Gemini** | Online, with your key | Paid |
| **Custom** | Any OpenAI-compatible address | Depends |

- Every AI feature has its **own switch, provider and model**. Switched off means no calls and no cost.
- The page shows the **estimated cost** per day, feature and model. Prompts and answers are not kept in that log.
- Your music, analysis, history and taste model **stay on your own machine**. An online AI gets only what a feature needs, such as your prompt, the songs it chooses from or facts for the DJ. The optional sources get the names they need to look something up.
- **New devices need your approval.** A new device shows a pairing screen, and you let it in under **Devices**.

More in [SECURITY.md](SECURITY.md).

---

## Architecture

One Swift codebase, one process, two addresses:

| Port | What |
|---|---|
| **`:5767`** (also `:5765`) | The web page, `/api/*`, live events, Roon control and audio |
| **`:5766`** | The analyzer: features, embeddings, artwork, lyrics and diagnostics |

```
native/
├── RoonProtocol/             Roon discovery and transport in pure Swift
├── RoonSage/Sources/
│   ├── RoonSageCore/         Library, mixes, taste, schedules, Roon, Plex and the API
│   ├── AnalyzerCore/         Library walk, feature database, analyzer API
│   ├── AudioAnalysis/        Tempo, key, loudness, tags, matching
│   ├── CLAPEngine/           Sound model: Core ML on Mac, ONNX Runtime on Linux
│   ├── RoonSageWebApp/       The web page: plain ES6, no build step
│   ├── RoonSageAnalyzerApp/  The Mac app
│   ├── RoonSageServer/       The Linux and Docker server
│   ├── RoonSageAnalyzer/     Command line tool
│   ├── RoonSageMCP/          MCP server for Claude Desktop
│   ├── RoonSageUI/           Shared SwiftUI views
│   └── RoonSageLocalization/ English and Dutch texts of the apps
├── webtests/                 Browser tests and the pictures on this page
├── scripts/                  Build, release and check scripts
└── iosapp/                   Older iOS client
```

Data lives in local SQLite databases through [GRDB](https://github.com/groue/GRDB.swift). Read more in [UNIFIED_ARCHITECTURE.md](docs/UNIFIED_ARCHITECTURE.md) and the [API reference](docs/API.md).

> **Older clients.** The separate Mac client stopped after `v1.10.301`. The iOS client in [`native/iosapp`](native/iosapp) (latest `ios-v1.8.0`) still exists, but the web page is the way to go on iPhone and iPad.

### Claude Desktop

`roonsage-mcp` lets Claude Desktop control Roon, search your library, make and save mixes, and read your listening history and taste. Build it with `swift build -c release --product roonsage-mcp` in `native/RoonSage`, and add it to `claude_desktop_config.json`. See the [setup guide](SETUP.md#claude-desktop-integration-mcp) for the steps and the tools.

### Command line

`roonsage-analyzer` uses the same engine without the app:

`analyze` · `tag` · `enrich` · `import-dataset` · `serve` · `stats` · `diagnostics` · `unreadable` · `backup` · `vacuum` · `matchcheck` · `validate` · `key`

---

## Development

You need Xcode with Swift 5.9 or later, and Node for the browser tests.

```bash
# Swift tests
cd native/RoonProtocol && swift test
cd native/RoonSage && ROONSAGE_CLAP_CPU_ONLY=1 swift test

# Browser tests: no Mac app, Roon or library needed
cd native/webtests && npm ci && npx playwright install chromium && npm test

# Every check on a clean copy of a commit
native/scripts/check-local.sh HEAD --no-report

# The app as a DMG (signing: native/SIGNING.md)
native/scripts/build-analyzer-release.sh 3.19.1

# The pictures on this page, from made-up data
native/scripts/readme-screenshots.sh 3.19.1
```

GitHub runs the Swift tests, the browser tests, lint and a release build on every pull request. A tag `analyzer-vX.Y.Z` runs the Swift tests again and publishes the signed DMG, the command line tool, the checksums and the Docker image.

More: [signing](native/SIGNING.md) · [roadmap](native/ROADMAP.md) · [changelog](CHANGELOG.md)

---

## License and credits

[MIT](LICENSE). Licences of included software are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

- [Roon Labs](https://roon.app) for the extension and browse APIs. RoonSage is not made or endorsed by Roon Labs.
- [SUB/WAVE](https://github.com/perminder-klair/subwave) for the ideas behind the sky, the listening room, the DJ and the fit between songs
- [LAION CLAP](https://github.com/LAION-AI/CLAP) for the sound model
- [GRDB.swift](https://github.com/groue/GRDB.swift) for the database
- [ListenBrainz](https://listenbrainz.org), [MusicBrainz](https://musicbrainz.org), [Last.fm](https://www.last.fm), [Discogs](https://www.discogs.com), [Deezer](https://www.deezer.com), [TheAudioDB](https://www.theaudiodb.com), [Genius](https://genius.com) and [Wikipedia](https://www.wikipedia.org) for facts about music
