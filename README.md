<div align="center">

# 🎵 RoonSage

**Mixes, discoveries and a listening room, made from the music you already own.**

RoonSage analyses the sound of the songs on your disk, learns what you like to hear, and puts all of it on a web page in your home. It plays through Roon, or in the browser itself.

[![Native Tests](https://github.com/Georgemvp/roonsage/actions/workflows/native-tests.yml/badge.svg?branch=main)](https://github.com/Georgemvp/roonsage/actions/workflows/native-tests.yml)
[![Release](https://img.shields.io/github/v/tag/Georgemvp/roonsage?filter=analyzer-v*&label=Release&color=e5a00d)](https://github.com/Georgemvp/roonsage/releases)
[![Platforms](https://img.shields.io/badge/Platforms-macOS%2014%20%C2%B7%20Linux%20Docker-007AFF.svg)](#requirements)
[![Swift 5.9+](https://img.shields.io/badge/Swift-5.9+-F05138.svg)](https://swift.org)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

[Nederlands](README.nl.md) · [Install](#install) · [What it does](#what-it-does) · [AI and cost](#ai-and-cost) · [Privacy](#privacy) · [Development](#development) · [Setup guide](SETUP.md) · [API](docs/API.md)

</div>

![AI Studio: describe what you are in the mood for](docs/images/webapp/studio.jpg)

RoonSage is one program: a Mac app, or a Docker container on Linux. It runs on a computer that stays on, and you use it from any browser at home. The page is in English and Dutch.

**What works without AI:** the analysis, search by sound, the star map, sonic journeys, DJ sets, smart lists, lyrics, your listening numbers and Roon control. **What needs an AI provider:** mixes from a description, scheduled mixes, album suggestions and the DJ's own words. That provider can be free and local.

---

## Install

### Requirements

| | |
|---|---|
| **Mac** | macOS 14 or later, Apple silicon |
| **or Linux** | Docker on `amd64` or `arm64` (beta) |
| **Music** | A folder with FLAC, ALAC, M4A, AAC, MP3, WAV or AIFF. RoonSage reads these files and does not change them. Other formats are skipped |
| **Roon** | A Roon Core on your network, for playing in Roon zones |
| **Optional** | Plex, an AI provider, ListenBrainz, Last.fm |

### On a Mac

1. Download `RoonSage-Analyzer-<version>.dmg` from [Releases](https://github.com/Georgemvp/roonsage/releases), drag the app to Applications and open it.
2. Follow the four steps of the wizard: your music folder, Roon, an AI or none, and ready. The last step downloads the **sound model**, which is not part of the app: about 720 MB, one time. It installs itself. Without it tempo, key and loudness work, but search by sound does not; the button to download it later is at the top of the **Overview**.
3. In Roon, go to **Settings → Extensions** and enable RoonSage.
4. Open **`http://localhost:5767`**. For a phone, scan the QR code under **Devices** in the app.

The first analysis decodes every song in full, so count on about a day for every 10,000 songs: several days for a large library. You can use the page meanwhile, and after a restart the analysis continues where it was.

### On Linux or a NAS

1. Get this repository and open `docker-compose.yml`.
2. Replace `/path/to/your/music` and `/path/to/roon/playlists` with your own folders.
3. Run `docker compose up -d`. This builds the image; to use the ready-made one, replace `build: .` with `image: ghcr.io/georgemvp/roonsage:latest`.
4. Open `http://<address>:5767` and enable RoonSage in Roon under **Settings → Extensions**.

Search by sound needs a model that you export once. That and all variables are in the [Docker guide](docs/DOCKER.md).

The page on the server itself always opens. Another device needs a code the first time: set `ROONSAGE_SHARE_TOKEN` in `docker-compose.yml` and enter it on the page.

### On your phone: the apps

Open `http://<address>:5767` in the browser of the phone, or use the RoonSage app for iPhone and iPad or for Android. The app is a thin shell around the same page and adds the lock screen controls, a widget and a server picker. It needs your own RoonSage server: on the first start it looks for one on your Wi-Fi. A server in Docker is not found by itself, so type its address once (the container log prints it). To pair, open the pairing link that the server shows and prints, or paste it into the server field of the app. What the apps send where is in [docs/PRIVACY.md](docs/PRIVACY.md).

### After that, in Settings

- Choose an **AI provider** if you want mixes.
- Set the **Roon playlist folder** if you want to save mixes to Roon. RoonSage writes `.m3u8` files there; the folder has to be one that Roon watches.

Other services, access for devices and solutions to problems are in the [setup guide](SETUP.md).

---

## What it does

### Mixes with a reason for every song

Describe a mood, an era or a moment. The AI chooses from numbered songs out of your own library, so a song that you don't have can't end up in the mix. You see why each song is there, the energy curve and how well each song runs into the next. Then adjust it in your own words.

If the AI comes back with less than half of the songs, you get an error instead of a mix. Smaller gaps are filled with songs that sound like the rest, and the page tells you how many.

![A finished mix with story, energy curve and reasons](docs/images/webapp/mix.jpg)

The studio does two more things: it finds **whole albums** in your library that fit a description, and it makes a **sonic journey**, a path of songs from one track to another.

**Scheduled mixes** renew themselves daily, weekly or with each part of the day. They can take the season and the weather into account, and start in a Roon zone when nothing is playing there. Christmas music stays out of mixes from 7 January to 14 November, unless you ask for it or change the dates.

Mixes are saved to Roon as `.m3u8`, to Plex, or both.

![Scheduled mixes in a week view](docs/images/webapp/schedules.jpg)

### The listening room

Full screen, with lyrics that move along and a DJ who tells something about the song. There are six looks: cover, drift, record player, liquid glass, unit and retro display.

| Cover | Record player |
| :---: | :---: |
| ![Listening room with cover, DJ card and lyrics](docs/images/webapp/listening-room.jpg) | ![Listening room with a record player](docs/images/webapp/listening-room-vinyl.jpg) |

- **Lyrics**: tap a line to jump to it, shift the timing, or have them translated by the AI.
- **The DJ** can show plain facts without AI, or tell a short story in a warm, expert or late-night style. A story with a number that is not in the facts is thrown away. Other mistakes are possible. It can read aloud on the device you are looking at.
- **Playing**: choose a Roon zone and use play, pause, previous, next, seek and volume. Or choose **This device**, and the browser plays your files itself, without Roon.

### Search by sound

Type what you want to hear, such as *"dreamy ambient piano"*. RoonSage compares that with the sound of your songs, not with their titles.

![Sonic AI: search by describing a sound](docs/images/webapp/sonic-ai.jpg)

- **Alchemy**: more like this song, less like that one.
- **DJ set**: songs in an order that fits in tempo and key.
- **Smart list**: your own rules for genre, year, tempo, key and songs you haven't played for a while.
- **Lyric themes**: songs by what they are about.
- **Map**: every dot is a song, and songs that sound alike sit close together. Colour it by genre, energy, year or plays, or circle an area to make a mix of it.

![Star map of a music library, coloured by genre](docs/images/webapp/galaxy.jpg)

### Discover

New artists, and albums that are missing from artists you know, with a reason and a 30-second preview. Your thumbs up and down count in the next round. If you turn them on, there are also music news, concerts in your city and a SoulSync wishlist.

![Discover: new artists and missing albums](docs/images/webapp/discover.jpg)

### Your taste and your year

RoonSage learns from what you play, what you skip and what gets a thumbs down, and shows how well it predicts what you play. It starts learning once you have played 150 different songs. You can keep artists and songs out of it. **Your Year** has your totals, top lists, a calendar and a card to download.

| Taste | Your Year |
| :---: | :---: |
| ![Taste: how well RoonSage predicts what you play](docs/images/webapp/taste.jpg) | ![Your Year with story, totals and listening calendar](docs/images/webapp/year.jpg) |

What you play can be sent to ListenBrainz and Last.fm. Older listens come in from those two, or from an export of Spotify or YouTube Music (Google Takeout).

### Your library in order

The analyzer goes through eleven steps, from tempo and key to lyrics and genres. You can follow and pause it in the browser or in the Mac app. It also lists damaged files, duplicates, and songs without a year or analysis.

![Library Analyzer in the browser](docs/images/webapp/analyzer.jpg)

| Overview | Analysis |
| :---: | :---: |
| ![Mac app: overview](docs/images/analyzer/overview.png) | ![Mac app: analysis pipeline](docs/images/analyzer/pipeline.png) |
| **Devices** | **Diagnostics** |
| ![Mac app: devices and QR code](docs/images/analyzer/network.png) | ![Mac app: diagnostics](docs/images/analyzer/diagnostics.png) |
| **Settings** | **First start** |
| ![Mac app: settings](docs/images/analyzer/settings.png) | ![Mac app: setup wizard](docs/images/analyzer/onboarding.png) |

The Mac app backs up its analysis every week and checks each copy. It installs an update only when the checksum and the signature are right.

### On your phone, in six themes

The page adapts to a phone and can be added to the Home Screen. The themes are Midnight, Sunset Amber, Aurora, OLED Black, Daylight and macOS Silver.

<p align="center">
  <img src="docs/images/webapp/phone-studio.jpg" width="30%" alt="AI Studio on a phone">
  <img src="docs/images/webapp/phone-listening-room.jpg" width="30%" alt="Listening room on a phone">
  <img src="docs/images/webapp/phone-year.jpg" width="30%" alt="Your Year on a phone">
</p>

![Sonic AI in the Daylight theme](docs/images/webapp/themes-light.jpg)

*All artists, albums, covers and numbers in these pictures are made up.*

---

## AI and cost

| Provider | Where it runs | Cost |
|---|---|---|
| **Ollama** (default) | Your own computer; you install it yourself | Free |
| **Apple Intelligence** | Your Mac, macOS 26 or later | Free |
| **Anthropic, OpenAI, Google Gemini, Mistral** | Online, with your own key | Paid to the provider |
| **Custom** | Any OpenAI-compatible address | Depends |

Mixes, the DJ, understanding your prompt, albums, discovery and chat each have their own switch, provider and model. A feature that is off makes no AI calls. The page shows an estimate of the cost per day, feature and model, based on list prices.

---

## Privacy

Your music, the analysis, your history and what RoonSage learned about you are stored on your own machine. These things do go out:

- **To an online AI, for a mix:** your request, the list of songs it can choose from, and a short summary of your taste, such as artists you play a lot or skip. Season and weather are added when they are used. With Ollama or Apple Intelligence on your own machine, this stays there.
- **To MusicBrainz and Deezer:** artist, title and album of your songs, for genres and popularity. The wizard has a switch for this; it is on by default.
- **To other sources of facts:** names of artists, albums and songs. Wikipedia, MusicBrainz, Deezer and TheAudioDB are on and are asked when you need them; Discogs, Last.fm and Genius join once you enter a key. You can turn off each source, or all of them, under **Settings → Enrichment**. The page **Enrichment** shows what was fetched for each artist, album and song.
- **For Discover:** names of artists you play, to services such as Deezer, MusicBrainz, ListenBrainz and Last.fm. The AI gets them too, unless you turn discovery off there.
- **To ListenBrainz and Last.fm:** what you play, if you connect them.
- **To LRCLIB:** artist, title and album of songs that have no lyrics in their file. This runs in the background for your whole library.
- **To Open-Meteo:** your location, only if you enter one for the weather.
- **To song.link:** only when you paste a music link into "resolve link". The link goes to api.song.link to find the same song elsewhere.
- **To Cover Art Archive:** the MusicBrainz id of an album, to fetch a cover that your files do not have.
- **To news sites:** Discover can read the public feeds of Pitchfork, NME, Stereogum and Resident Advisor. This is off until you turn it on.
- **To GitHub:** a daily check for updates by the Mac app.

On a new installation, every device needs your approval before it gets in. You can also choose to trust your whole home network. The page uses plain HTTP, so don't open its ports to the internet. More in [SECURITY.md](SECURITY.md).

---

## Claude Desktop

`roonsage-mcp` lets Claude search your library, put together and play a list, control Roon zones, save playlists and read your listening history. Build it on the Mac that runs RoonSage:

```bash
cd native/RoonSage && swift build -c release --product roonsage-mcp
```

Then add it to `~/Library/Application Support/Claude/claude_desktop_config.json`, with the full path to your copy:

```json
{
  "mcpServers": {
    "roonsage": { "command": "/full/path/to/native/RoonSage/.build/release/roonsage-mcp" }
  }
}
```

It connects to Roon by itself, so it appears as a separate extension that you enable once.

---

## How it is built

One Swift codebase and one process with two ports: **5767** for the page, the `/api/*` addresses and audio, and **5766** for the analyzer. The page is plain JavaScript without a build step. Data is stored in SQLite.

| Folder in `native/` | What |
|---|---|
| `RoonProtocol` | Finds and talks to a Roon Core |
| `RoonSage/Sources/RoonSageCore` | Library, mixes, taste, schedules, Plex and the API |
| `RoonSage/Sources/AnalyzerCore`, `AudioAnalysis` | Reads and measures the music |
| `RoonSage/Sources/CLAPEngine` | The sound model: Core ML on a Mac, ONNX Runtime on Linux |
| `RoonSage/Sources/RoonSageWebApp` | The web page |
| `RoonSage/Sources/RoonSageAnalyzerApp`, `RoonSageServer` | The Mac app and the Linux server |
| `RoonSage/Sources/RoonSageAnalyzer`, `RoonSageMCP` | The command line tool and the Claude Desktop server |
| `webtests` | Browser tests, and the pictures on this page |
| `iosapp` | An older iOS app. The web page is newer and does more |

The command line tool `roonsage-analyzer` runs the analysis without the app; start it without arguments to see its commands. All addresses are in the [API reference](docs/API.md).

---

## Development

You need Xcode, and Node for the browser tests. Run each line from the root of the repository.

```bash
# Swift tests
(cd native/RoonProtocol && swift test)
(cd native/RoonSage && ROONSAGE_CLAP_CPU_ONLY=1 swift test)

# Browser tests, with a made-up library
(cd native/webtests && npm ci && npx playwright install chromium && npm test)

# Every check, on a clean copy of the last commit
native/scripts/check-local.sh HEAD --no-report
```

GitHub runs the tests, lint and a release build on every pull request. A tag `analyzer-vX.Y.Z` publishes the Mac app, the command line tool and the Docker image.

More: [contributing](CONTRIBUTING.md) · [signing](native/SIGNING.md) · [changelog](CHANGELOG.md)

---

## License and credits

[MIT](LICENSE). Licences of included software are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). RoonSage is an independent project. It is not made, approved or supported by Roon Labs, and it is not affiliated with them. Roon is a trademark of Roon Labs, LLC, used here only to say which product RoonSage works with.

With thanks to [SUB/WAVE](https://github.com/perminder-klair/subwave) for the ideas behind the star map, the listening room and the DJ, [LAION CLAP](https://github.com/LAION-AI/CLAP) for the sound model, [GRDB.swift](https://github.com/groue/GRDB.swift) for the database, and [MusicBrainz](https://musicbrainz.org), [ListenBrainz](https://listenbrainz.org), [LRCLIB](https://lrclib.net), [Deezer](https://www.deezer.com), [Wikipedia](https://www.wikipedia.org), [TheAudioDB](https://www.theaudiodb.com), [Discogs](https://www.discogs.com), [Last.fm](https://www.last.fm) and [Genius](https://genius.com) for facts about music.
