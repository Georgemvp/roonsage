<div align="center">

# 🎵 RoonSage

**AI Muziekcurator & lokale CLAP neurale audio-engine voor Roon — AI Studio, AI-ontdekking, automatische AI-playlists, Klank-AI & 2D-klankkaart, Taste Model v2, volledige Library Analyzer in de browser en een vernieuwde NL + EN-webapp met 6 thema's & `⌘K`-opdrachtenpalet. Draait native op macOS (Apple-chip) en in multi-arch Linux Docker (`amd64` / `arm64`).**

[![Native Tests](https://github.com/Georgemvp/roonsage/actions/workflows/native-tests.yml/badge.svg?branch=main)](https://github.com/Georgemvp/roonsage/actions/workflows/native-tests.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![Swift 5.9+](https://img.shields.io/badge/Swift-5.9+-F05138.svg)](https://swift.org)
[![Platforms](https://img.shields.io/badge/Platforms-macOS%2014%20%C2%B7%20Linux%20Docker-007AFF.svg)](#systeemvereisten)
[![Analyzer](https://img.shields.io/github/v/tag/Georgemvp/roonsage?filter=analyzer-v*&label=Release&color=e5a00d)](https://github.com/Georgemvp/roonsage/releases)
[![ListenBrainz](https://img.shields.io/badge/ListenBrainz-integrated-eb743b.svg)](https://listenbrainz.org)
[![Last.fm](https://img.shields.io/badge/Last.fm-integrated-d51007.svg)](https://www.last.fm)

_Eén gedeelde Swift-codebase voor **alleen Roon** of **Plex + Roon** — native macOS-app of headless Linux Docker-container (`roonsage-server`). Geen Python-backend, geen Plex vereist._

[English README](README.md) · [Installatiegids](SETUP.md) · [Docker-gids](docs/DOCKER.md) · [Overzicht](#wat-is-roonsage) · [Systeemvereisten](#systeemvereisten) · [Screenshots](#screenshots) · [Functies](#functies) · [Architectuur](#architectuur) · [Bouwen & draaien](#bouwen--draaien) · [Claude Desktop](#claude-desktop-mcp) · [API](docs/API.md)

</div>

---

**RoonSage v3.7** (`RoonSage Analyzer.app`, CLI & headless Linux Docker-image `roonsage-server`) maakt van je lokale muziekbibliotheek een **AI-gedreven luisterstudio** voor **Roon**. De app combineert je eigen LLM (**Mistral**, **Anthropic**, **OpenAI**, **Google Gemini** of gratis lokaal **Ollama**) met lokale **512-dim CLAP-audio-embeddings** (Core ML op macOS, optioneel ONNX Runtime op Linux), **Taste Model v2**, een volledige **Library Analyzer** direct in de browser en een verfijnde **NL + EN-webapp met 6 thema's** (`:5767`, optioneel `:5765`) met glazen navigatie, AI Studio-composer, `⌘K`-opdrachtenpalet en live kostenoverzicht.

- **AI Studio & bijsturen in gewone taal:** Beschrijf een sfeer, tijdperk of moment — de AI schrijft een toelichting, kiest alleen echte tracks uit je bibliotheek met reden per nummer, balanceert bekende favorieten met nieuwe ontdekkingen en laat je de mix direct bijsturen (*vasthouden* / *weglaten* / *verfijnen*).
- **AI Muziekontdekking (`#ontdekken`):** Vindt nieuwe artiesten die je nog niet hebt en missende albums van artiesten die je graag draait — gescoord op je klankembeddings en luistergedrag, met 30-seconden luisterfragment en duimen om volgende rondes te sturen.
- **Automatische AI-playlists & Taste Model v2:** *Dagdeelmix*, *Ontdekkingsmix* en eigen dagelijkse/wekelijkse lijsten verversen vanzelf en bewegen mee met het dagdeel en optioneel het weer. Het geleerde smaakmodel toont zijn voorspelscore (`AUC`) in een gloeiende ringmeter.
- **Klank-AI & 2D-klankkaart:** Vrije-tekst CLAP-zoeken (*"dromerige ambient piano"*, *"funk met blazers"*), Vector Alchemy en harmonische DJ-overgangen (BPM + Camelot).
- **Je bibliotheek als sterrenhemel:** Elk nummer is een punt en wat op elkaar lijkt ligt dicht bij elkaar. Zoom in, kleur op genre, energie, jaar of hoe vaak je iets draait, tik een nummer aan om het te spelen of omcirkel een gebied voor een mix.
- **Nu speelt op volledig scherm:** Hoes, draaitafel of retroscherm, meelopende songtekst en een DJ-regel over het nummer op basis van gecontroleerde feiten (naar keuze verwoord door je AI, voorgelezen op het apparaat waar je naar kijkt).
- **Je week in één oogopslag:** Zie wanneer elke playlist ververst, wat de laatste was en wat er straks komt, en laat een mix vanzelf starten in een Roon-zone.
- **Alleen Roon of Plex + Roon:** Kies je **bibliotheekmodus** in Onboarding, macOS Instellingen of Webapp Instellingen. **Alleen Roon** vereist geen Plex — playlists gaan atomair als `.m3u8` naar je Roon watched folder met lokale hoezen. **Plex + Roon** voegt Plex-sync, stemmingen en collages toe.
- **Transparante AI-kosten & 6 thema's:** Interactief 30-dagen **AI-verbruik & kosten**-overzicht (`GET /api/usage`) per dag, onderdeel en model (gratis via Ollama). Schakel direct tussen **Middernacht**, **Zonsondergang**, **Noorderlicht**, **OLED Zwart**, **Daglicht** en **macOS Zilver**.
- **Snel, lokaal & betrouwbaar:** Single-pass 48 kHz-decode (Apple Accelerate op macOS; `ffmpeg`/`ffprobe` + pure-Swift DSP op Linux), WAL-backed SQLite `DatabasePool`, FSEvents-/polling-bewaking, automatische **Diagnostiek** (`GET /diagnostics`, `roonsage-analyzer diagnostics`), SHA-256-geverifieerde auto-updater en live SSE (`/api/events`).
- **Webapp Library Analyzer (`#analyzer`) & Linux Docker:** Volg en bedien alle 11 analysestages, bekijk probleembestanden, keur apparaten goed/af en draai back-ups, vacuum en diagnostiek direct vanuit de browser. Draait native op macOS of als multi-arch Docker-container (`linux/amd64` + `linux/arm64`) — zie [`docs/DOCKER.md`](docs/DOCKER.md).

Zie [`SECURITY.md`](SECURITY.md) voor toegangscontrole en privacy, en [`docs/API.md`](docs/API.md) voor de volledige HTTP API-documentatie.

---

## Systeemvereisten

- **macOS 14 (Sonoma) of nieuwer op Apple-chip (M1 of nieuwer)** — native `RoonSage Analyzer.app` gebruikt Core ML en Accelerate voor snelle lokale audio-analyse.
- **OF Linux Docker (`linux/amd64` / `linux/arm64`)** — headless `roonsage-server` container met `ffmpeg`/`ffprobe`, SQLite FTS5 + snapshots en optioneel **ONNX Runtime** CLAP-embeddings voor NAS, Unraid, Proxmox en Linux-servers. Zie [`docs/DOCKER.md`](docs/DOCKER.md).
- **Roon Core in hetzelfde netwerk** — werkt met **elk** Roon Core-platform (**ROCK, Nucleus, Linux, Windows of macOS**). RoonSage draait als standaard Roon-extensie naast je Core.
- **Lokale muziekmap (alleen-lezen)** — FLAC, ALAC, M4A, AAC, MP3, WAV, AIFF (optioneel als je alleen Roon-bediening/scrobbelen wilt). Ogg, Opus, WMA, APE en DSD worden overgeslagen.
- **Plex (optioneel)** — alleen nodig als je kiest voor de modus **Plex + Roon**.

> Download `RoonSage-Analyzer-<versie>.dmg` (plus `SHA256SUMS.txt` en `roonsage-analyzer-cli-<versie>.zip`) via [Releases](https://github.com/Georgemvp/roonsage/releases). Sleep naar `/Applications`, start de app, doorloop de wizard en open `http://localhost:5767`; sta de extensie daarna toe in **Roon → Instellingen → Extensies**.

---

## Screenshots

### Webapp (`http://localhost:5767` — EN + NL, 6 thema's, `⌘K`-opdrachtenpalet)

| AI Studio & Mix-composer | AI Muziekontdekking (30s previews) |
| :---: | :---: |
| ![AI Studio](docs/images/webapp/mixes.png) | ![AI Ontdekken](docs/images/webapp/discover.png) |
| **Automatische AI-playlists** | **Klank-AI & 2D-klankkaart** |
| ![Automatisch](docs/images/webapp/schedules.png) | ![Klank-AI](docs/images/webapp/search.png) |

| AI Smaakmodel v2 (`AUC`-ringmeter) |
| :---: |
| ![AI Smaak](docs/images/webapp/taste.png) |

*Gerenderd vanuit de gebundelde `RoonSageWebApp` (thema Middernacht) met geanonimiseerde demodata in alleen-Roon-modus.*

### macOS-app (`RoonSage Analyzer.app` — EN + NL)

| Overzicht | Analyse-pijplijn |
| :---: | :---: |
| ![Overzicht](docs/images/analyzer/overview.png) | ![Pijplijn](docs/images/analyzer/pipeline.png) |
| **Automatische diagnostiek** | **Apparaten & Netwerk (QR-koppeling)** |
| ![Diagnostiek](docs/images/analyzer/diagnostics.png) | ![Apparaten & Netwerk](docs/images/analyzer/network.png) |
| **Instellingen** | **Onboarding-wizard** |
| ![Instellingen](docs/images/analyzer/settings.png) | ![Onboarding](docs/images/analyzer/onboarding.png) |

*Rechtstreeks gerenderd uit de SwiftUI-views met geanonimiseerde demodata.*

---

## Wat is RoonSage?

RoonSage is een **unified native Swift/SwiftUI-muziekserver, audio-analyzer en webapp** (`RoonSage Analyzer.app`) voor **macOS 14+ op Apple-chip**. De app analyseert je lokale muziekbestanden met Core ML CLAP-embeddings, spiegelt je **Roon**- (en optionele **Plex**-)bibliotheek naar een lokale **GRDB**-database (SQLite) en levert AI-mixen, Taste v2-analyse, geplande playlists, harmonische DJ-tools en Roon-afspeelbediening via HTTP.

Ontwerpprincipes:

- **Bibliotheek-eerst** — elke voorgestelde track bestaat in je eigen bibliotheek; er wordt niets gehallucineerd.
- **Roon-eerst, Plex optioneel** — kies expliciet tussen **Alleen Roon** en **Plex + Roon** in de onboarding-wizard, macOS-instellingen of webapp-instellingen.
- **Lokaal-eerst** — bibliotheekmetadata, luistergeschiedenis, Taste v2-model en audio-features staan in lokale SQLite-databases op je Mac.
- **AI helpt, jij beslist** — de LLM stelt voor met toelichting per track en meldt fouten expliciet in plaats van stil aan te vullen; afspelen gaat altijd via je echte Roon-zones.
- **Engels & Nederlands** — zowel de macOS-app als de webapp bieden volledige EN + NL-lokalisatie (kiest automatisch je systeem-/browsetaal, altijd aanpasbaar).

---

## Functies

### Gebundelde webapp & Roon-/Plex-bediening
- **Zero-build ES6-webapp (`:5767` / `:5765`)** — 7 responsieve tabs (*Studio / Maken*, *Ontdekken*, *Automatisch*, *Zoeken*, *Smaak*, *Analyzer*, *Instellingen*) voor desktop en telefoon, met PWA-manifest/iconen, albumhoezen (Plex of lokaal embedded/sidecar), live zoeken, bijsturen van mixen, volledige analyzer-/apparaat-/diagnostiekbediening en een vaste Roon-spelerbalk.
- **Roon-transport & zonebediening** — zones, live afspeelpositie (`/api/roon/now` & SSE `/api/events`), pauze/volgende/vorige, volume, shuffle/herhalen, zone-overdracht en groeperen via één Roon-extensie.
- **M3U8-playlistexport voor Roon** — schrijft mixen en geplande playlists atomair weg in je Roon watched folder (`_Playlists`) met relatieve POSIX-paden.
- **Optionele Plex-koppeling** — in modus **Plex + Roon** synchroniseert RoonSage je Plex-muziekbibliotheek (kiest automatisch de grootste muzieksectie), proxyet hoezen, haalt stemmingen op, maakt/vernieuwt Plex-playlists met 4-album hoezencollages en synchroniseert waarderingen.

### AI-samenstelling, geplande mixen & smaak
- **Smart Mix Generator (SSE)** — beschrijf een sfeer/genre/tijdperk; de LLM kiest echte tracks uit je bibliotheek met reden per track, artiest-variatiegrenzen, live-filter op hele woorden en demo-/studiotake-filtering. Fouten worden expliciet gemeld.
- **Geplande mixen & momenten** — *Dagdeelmix*, *Ontdekkingsmix* en eigen dagelijkse/wekelijkse schema's met seizoenen & optioneel weer (standaard uit tot je coördinaten invult; gebruikt je lokale tijdzone).
- **Taste v2 & inzichten** — geleerd voorkeur- en balansmodel uit Roon play/skip-events, ListenBrainz-historie en optionele Plex-stemmingen/stemmen, met AUC-controle en run-inzichten.
- **Journey SLERP & albumaanbeveler** — vloeiende klankreizen tussen tracks/sferen en albumsuggesties uit je eigen bibliotheek.
- **Verbruik & kosten** — `GET /api/usage` telt tokens, gecachte input en geschatte kosten in USD per dag, model en doel (prompts en antwoorden worden niet bewaard).
- LLM-providers: **Ollama** (lokaal, gratis), **Mistral**, **Anthropic**, **OpenAI**, **Google Gemini** en elk **OpenAI-compatibel** custom endpoint.

### Sonische intelligentie (CLAP-embeddings)
De sonische functies draaien over **CLAP-embeddings** (512-dim vectoren per track via Core ML), met een rule-based fallback op BPM/Camelot/energie/tags zolang een track nog niet is geanalyseerd.
- **Sonic Search** — vrije-tekstquery ("dromerige ambient piano", "energieke funk met blazers") → CLAP-tekstencoder → cosine-match tegen je bibliotheek.
- **Music Map** — 2D-scatter van geanalyseerde tracks op klank gelegd (UMAP over CLAP-embeddings), gekleurd op genre, energie, jaar of hoe vaak gedraaid; omcirkel een gebied voor een mix; tik op een punt om te inspecteren of af te spelen.
- **Song Paths & Sonic Journey** — vloeiende nearest-neighbour-bruggen tussen twee tracks.
- **Song Alchemy** — optellen/aftrekken van trackvectoren om een selectie te mengen of te sturen.
- **Ontdekken** — vindt nieuwe artiesten die je nog niet hebt en ontbrekende albums van artiesten die je draait, met 30-seconden luisterfragment (`GET /discovery/fragment?id=`), feitelijke redenen en duimen om de volgende ronde te sturen.

### DJ-tools
- **DJ Set** — beatgematchte, Camelot-compatibele sets met BPM-curve, energieboog en harmonische overgangen.
- **Live DJ** — suggereert harmonisch-compatibele volgende tracks (Camelot + BPM).
- **Exporteren** als leesbare tracklijst of **M3U8** (met BPM/Camelot).

### Scrobbelen & historie
- Per-zone luistermonitor met gegate scrobble-coördinator → **ListenBrainz** + **Last.fm**, lokale `listening_history` en een 90-dagen ListenBrainz-backfill.
- **Automatische Last.fm-sync** — haalt elke 15 minuten nieuwe scrobbles op (ook uit Roon ARC).

---

## Architectuur

```
native/
├── RoonProtocol/                 # Roon-discovery + transport, pure Swift
│   └── Sources/RoonProtocol/     #   SOOD (UDP-discovery), MOO-framecodec, RoonServices
├── RoonSage/                     # Unified SPM-pakket (macOS 14 / iOS 17)
│   └── Sources/
│       ├── RoonSageCore/         #   RoonClient, optionele Plex, GRDB (v52–v58), Taste v2, mixen,
│       │                         #   LibraryMode, scheduler, LibraryShareServer + UnifiedAPIRouter (:5767 / :5765)
│       ├── RoonSageUI/           #   gedeelde SwiftUI-views, Theme, EN/NL-lokalisatie
│       ├── RoonSageWebApp/       #   gebundelde zero-build EN/NL ES6-webapp (alleen AnalyzerApp)
│       ├── AudioAnalysis/        #   BPM, toonsoort→Camelot, FFT, metadata, fuzzy matching, Linux-shims (zonder Core ML)
│       ├── COnnxRuntime/         #   optionele ONNX Runtime C API-bridge (alleen Linux)
│       ├── CLAPEngine/           #   CLAP-modellen (Core ML / ONNX Runtime) + single-pass decoder (alleen Analyzer)
│       ├── AnalyzerCore/         #   library-walk, WAL FeatureStore, HTTP v2 (:5766), diagnostiek, kalibratie
│       ├── RoonSageAnalyzer/     #   CLI roonsage-analyzer (analyze / serve / stats / diagnostics / ...)
│       ├── RoonSageAnalyzerApp/  #   enige macOS-daemon-app (Analyzer + Unified Server + Webapp)
│       ├── RoonSageServer/       #   roonsage-server headless Linux/Docker-binary (SwiftNIO + Webapp)
│       └── RoonSageMCP/          #   roonsage-mcp — MCP-server voor Claude Desktop (stdio)
└── iosapp/                       # Legacy losse iOS-client (xcodegen)
```

`RoonSageAnalyzerApp` draait beide HTTP-servers in één macOS-proces (zie [`docs/UNIFIED_ARCHITECTURE.md`](docs/UNIFIED_ARCHITECTURE.md)):

- **Analyzer HTTP-API (`:5766`)** — `AnalyzerCore`: `/features`, `/embeddings`, `/text-embed`, `/audio-embed`, `/audio`, `/artwork`, `/lyrics`, `/genres`, `/diagnostics` en `/health`.
- **Unified Server & Webapp (`:5767`, optionele alias `:5765`)** — `LibraryShareServer` + `UnifiedAPIRouter`: serveert de gebundelde ES6-webapp op `/`, unified `/api/*`- en SSE-routes (`/api/events`) voor mixen, schema's, Taste v2, ontdekkingen, Roon-bediening, Sonic Lab, DJ-tools, audio Range-streaming en Analyzer-diagnostiek.

> **Uitgefaseerde & legacy-clients:** De losse macOS-desktopclient `RoonSage.app` is uitgefaseerd na `v1.10.301` en in v3.4.0 verwijderd. Het losse iOS-project in [`native/iosapp`](native/iosapp) (`ios-v*`, laatste `ios-v1.8.0`) blijft als legacy staan; de responsieve webapp op `:5767` werkt direct op iPhone en iPad (en als PWA op het beginscherm).

---

## Bouwen & draaien

Vereist Xcode 15+ (macOS 14-SDK) en Swift 5.9+.

```bash
# Linux Docker-image bouwen & starten (zie docs/DOCKER.md voor Compose & optionele ONNX CLAP)
docker compose up -d
# Optioneel: exporteer ONNX CLAP-modellen voor Klank-AI op Linux
python3 native/scripts/convert_clap_to_onnx.py --out ./data/clap

# Analyzer- / Unified Server-app-DMG (ondertekent/notariseert als de signing-env is gezet — zie native/SIGNING.md)
cd native && ./scripts/build-analyzer-release.sh 3.7.0

# Draai de Swift-testsuites
cd native/RoonProtocol && swift test
cd native/RoonSage     && ROONSAGE_CLAP_CPU_ONLY=1 swift test

# Controleer vertaalsleutels & volledige lokale CI-check
./native/scripts/check-localization.sh --strict
./native/scripts/check-local.sh HEAD --no-report

# Bouw altijd release vóór het taggen (release strict-concurrency vangt meer dan debug)
cd native/RoonSage && swift build -c release -Xswiftc -strict-concurrency=complete
```

Build-/signing-details: [`native/SIGNING.md`](native/SIGNING.md) · Unified architectuur: [`docs/UNIFIED_ARCHITECTURE.md`](docs/UNIFIED_ARCHITECTURE.md) · API-referentie: [`docs/API.md`](docs/API.md) · Roadmap: [`native/ROADMAP.md`](native/ROADMAP.md).

---

## Claude Desktop (MCP)

Het `roonsage-mcp`-executable is een kleine **MCP-server** (stdio JSON-RPC) waarmee Claude Desktop RoonSage kan bedienen:

`roon_zones` · `roon_play_pause` · `roon_next` / `roon_previous` · `roon_set_volume` · `roon_adjust_volume` · `roon_mute` · `roon_set_shuffle` · `roon_set_repeat` · `roon_transfer_zone` · `roon_search_library` · `get_library_stats` · `get_albums` · `filter_tracks` → `curate_and_play` · `validate_playlist` · `play_album` · `save_playlist` / `list_playlists` / `play_playlist` / `delete_playlist` · `get_listening_history` · `get_top_artists` · `get_taste_profile` · `sync_library`

Bouw het met `swift build -c release --product roonsage-mcp` en wijs je `claude_desktop_config.json` naar het binary.

---

## Audio Analyzer & CLI

`roonsage-analyzer` deelt dezelfde Core ML + SQLite-engine als de macOS-app:

`analyze` · `tag` · `enrich` · `import-dataset` · `serve` · `stats` · `diagnostics [--url u] [--db path] [--export f] [--tail N]` · `unreadable [--clear]` · `backup <dest>` · `vacuum` · `matchcheck` · `validate` · `key`

Zie [`docs/API.md`](docs/API.md) voor alle `:5766`- en `:5767`-endpoints.

---

## Repo-indeling

| Pad | Wat |
|-----|-----|
| [`native/`](native/) | **Primaire product** — unified Swift-server, Audio Analyzer, gebundelde ES6-webapp, gedeelde pakketten, scripts en docs |
| [`docs/`](docs/) | Architectuur (`UNIFIED_ARCHITECTURE.md`), API-referentie (`API.md`), audit (`NATIVE_APP_AUDIT.md`) en screenshots |

CI: `.github/workflows/native-tests.yml` (primair) draait de Swift-suites; `release-analyzer.yml` bouwt, ondertekent, notariseert en publiceert `RoonSage-Analyzer-<versie>.dmg` + CLI-zip bij `analyzer-v*`-tags.

---

## Licentie & credits

MIT — zie [LICENSE](LICENSE). Licenties van meegeleverde software: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

- [Roon Labs](https://roon.app) voor de Extension-, Browse- en discovery-API's (SOOD/MOO)
- [SUB/WAVE](https://github.com/perminder-klair/subwave) voor de ideeën achter de sterrenhemel, het luisterscherm, de DJ-regel en de passing tussen nummers
- [GRDB.swift](https://github.com/groue/GRDB.swift) voor de lokale database
- [ListenBrainz](https://listenbrainz.org) voor open luisterdata
- [Last.fm](https://www.last.fm) voor muziekintelligentie en community-tags
- [MusicBrainz](https://musicbrainz.org) voor open muziekmetadata
- [Anthropic](https://www.anthropic.com), [OpenAI](https://openai.com), [Google Gemini](https://ai.google.dev), [Mistral](https://mistral.ai) en [Ollama](https://ollama.com) voor de LLM-backends
