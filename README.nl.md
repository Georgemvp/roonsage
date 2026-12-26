<div align="center">

# 🎵 RoonSage

**Unified native macOS-muziekserver, audio-analyzer & webapp voor Plex en Roon — CLAP-klankintelligentie, Taste v2, AI-mixen, geplande playlists en Roon-bediening.**

[![Native Tests](https://github.com/Georgemvp/roonsage/actions/workflows/native-tests.yml/badge.svg?branch=main)](https://github.com/Georgemvp/roonsage/actions/workflows/native-tests.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![Swift 5.9+](https://img.shields.io/badge/Swift-5.9+-F05138.svg)](https://swift.org)
[![Platforms](https://img.shields.io/badge/Platforms-macOS%2014%20%C2%B7%20Apple%20silicon-007AFF.svg)](#platforms)
[![Analyzer](https://img.shields.io/github/v/tag/Georgemvp/roonsage?filter=analyzer-v*&label=Analyzer&color=e5a00d)](https://github.com/Georgemvp/roonsage/releases)
[![iOS (legacy)](https://img.shields.io/github/v/tag/Georgemvp/roonsage?filter=ios-v*&label=iOS%20(legacy)&color=888888)](https://github.com/Georgemvp/roonsage/releases)
[![MacStatus](https://img.shields.io/badge/Companion-MacStatus-2ea44f.svg)](https://github.com/Georgemvp/MacStatus)
[![ListenBrainz](https://img.shields.io/badge/ListenBrainz-integrated-eb743b.svg)](https://listenbrainz.org)
[![Last.fm](https://img.shields.io/badge/Last.fm-integrated-d51007.svg)](https://www.last.fm)

_Eén native Swift-app op Apple-chip. Geen Docker, geen Python-backend nodig. Werkt samen met [MacStatus](https://github.com/Georgemvp/MacStatus) voor één web- en iPhone-overzicht._

[Engelse README](README.md) · [Installatiegids](SETUP.md) · [Overzicht](#wat-is-roonsage) · [Platforms](#platforms) · [MacStatus](#koppeling-met-macstatus) · [Functies](#functies) · [Architectuur](#architectuur) · [Audio Analyzer & Server](#audio-analyzer--unified-server-v30) · [Bouwen & draaien](#bouwen--draaien) · [Claude Desktop](#claude-desktop-mcp)

</div>

---

**RoonSage v3.0 (Unified Server + Audio Analyzer + Webapp)** — één native macOS-app (`RoonSage Analyzer.app`) & CLI die je lokale muziekbibliotheek analyseert (BPM, geleerde HPCP Camelot-toonsoort, BS.1770-loudness, 512-dim CLAP-embeddings, zero-shot audiotags) en features, hoezen, songteksten, diagnostiek en Range-aware audiostreams serveert via HTTP (`:5766`), naast de geïntegreerde `/api/*`-server en gebundelde ES6-webapp (`:5767`, optionele alias `:5765`).

Zie [`SECURITY.md`](SECURITY.md) voor wie de servers mag benaderen en wat er naar onlinediensten gaat, en [`docs/API.md`](docs/API.md) voor de endpoint-documentatie.

---

## Wat is RoonSage?

RoonSage is een **unified native Swift/SwiftUI-muziekserver, audio-analyzer en webapp** (`RoonSage Analyzer.app`) voor **macOS 14+ op Apple-chip**. De app spiegelt je **Plex**- en/of **Roon**-bibliotheek naar een lokale **GRDB**-database (SQLite), analyseert je audiobestanden met Core ML CLAP-embeddings en levert AI-mixen, Taste v2-analyse, geplande playlists, harmonische DJ-tools en Roon-afspeelbediening via HTTP — ter vervanging van zowel de vroegere Docker/MediaSage-stack als de uitgefaseerde losse macOS-client `RoonSage.app`.

Ontwerpprincipes:

- **Bibliotheek-eerst** — elke voorgestelde track bestaat in je Plex-/lokale bibliotheek; er wordt niets gehallucineerd.
- **Lokaal-eerst** — de bibliotheek, luistergeschiedenis, Taste v2-model en audio-features staan in lokale SQLite-databases; query's blijven snel.
- **Eén daemon, meerdere schermen** — gebruik de ingebouwde ES6-webapp rechtstreeks (`:5767` / `:5765`), bedien alles vanuit **[MacStatus](https://github.com/Georgemvp/MacStatus)** (webdashboard + iPhone-/iPad-app), of gebruik Claude Desktop MCP (`roonsage-mcp`).
- **AI helpt, jij beslist** — de LLM stelt voor met toelichting en meldt fouten expliciet in plaats van stil aan te vullen; afspelen gaat altijd via je echte Roon-zones of Plex.
- **Nederlands & Engels** — RoonSage Analyzer biedt volledige NL + EN-lokalisatie (kiezen in Instellingen → Onderhoud); de gebundelde webapp is Nederlands. Code, protocollen en API's blijven Engels (repo-conventie).

---

## Platforms

| Platform | Bron / Link | Hoe het uitkomt |
|----------|-------------|-----------------|
| **Unified Server, Audio Analyzer & Webapp** (`RoonSage Analyzer.app` + `roonsage-analyzer` CLI) | [`native/RoonSage`](native/RoonSage) — `RoonSageAnalyzerApp` / `roonsage-analyzer` + gebundelde `RoonSageWebApp` | DMG via de `analyzer-v*`-tag → workflow `Release Analyzer App` |
| **Companion-dashboard & iPhone-app** | **[Georgemvp/MacStatus](https://github.com/Georgemvp/MacStatus)** — webdashboard, menubalk-app en iPhone-/iPad-app (`com.roonsage.ios`) | Gebouwd en uitgerold vanuit de MacStatus-repo (praat met `/api/*`) |
| **Claude Desktop MCP** (`roonsage-mcp`) | [`native/RoonSage`](native/RoonSage) — stdio JSON-RPC-bridge | Gebouwd met `swift build -c release --product roonsage-mcp` |

> **Uitgefaseerde & legacy-clients:** De losse macOS-desktopclient `RoonSage.app` is uitgefaseerd na `v1.10.301` en uit `Package.swift` gehaald. Het losse iOS-project in [`native/iosapp`](native/iosapp) (`ios-v*`, laatste `ios-v1.8.0`) blijft als legacy in de repo staan, terwijl de iOS-app van **[MacStatus](https://github.com/Georgemvp/MacStatus)** (`com.roonsage.ios`) deze op de setup van de auteur vervangt. Zie [`docs/UNIFIED_ARCHITECTURE.md`](docs/UNIFIED_ARCHITECTURE.md).

---

## Koppeling met MacStatus

RoonSage werkt nauw samen met **[Georgemvp/MacStatus](https://github.com/Georgemvp/MacStatus)** — het companion-dashboard, de macOS-menubalk-app en de iPhone-/iPad-app (`com.roonsage.ios`):

- **Volledige bediening in één app:** MacStatus biedt alle acht RoonSage-onderdelen (*Maken*, *Automatisch*, *Zoeken*, *Ontdekken*, *Smaak*, *Geluisterd*, *Bibliotheek*, *Beheer*) plus live Roon-bediening en volume per kamer.
- **Directe `/api/*`-koppeling:** MacStatus praat met RoonSage over loopback of Tailscale (`:5767` / `:5765`), inclusief de lokale dashboard-routes uit v3.0.2 (`POST /api/discovery/accept|reject|run` en `POST /api/system/tasks/{name}/run`). Oudere routes zonder `/api` (zoals `/discovery/play`, `/command` en `/settings`) vragen bewust een token.
- **Bewaking & veiligheid:** MacStatus bewaakt de gezondheid van RoonSage Analyzer, geheugen-/swapgrenzen en mislukte geplande mix-runs (met pushmeldingen).

---

## Functies

### Gebundelde webapp & Roon-/Plex-bediening
- **Zero-build ES6-webapp** (`:5767` / `:5765`) — 5 responsieve tabs (*Maken*, *Automatisch*, *Zoeken*, *Smaak*, *Instellingen*) voor desktop en telefoon, met PWA-manifest/iconen, albumhoezen, live zoeken, bijsturen van mixen en een vaste Roon-spelerbalk.
- **Roon-transport & zonebediening** — zones, now-playing, pauze/volgende/vorige, volume, shuffle/herhalen, zone-overdracht en groeperen via de enige Roon-extensie in `RoonSage Analyzer.app`.
- **Plex-bibliotheek & hoezen** — Plex-first bibliotheekimport (kiest automatisch de muziekbibliotheek met de meeste tracks), hoezen-proxy, Range-aware audiopreviews en playlistsync met 4-album hoezencollages.

### AI-samenstelling, geplande mixen & smaak
- **Smart Mix Generator (SSE)** — beschrijf een sfeer/genre/tijdperk; de LLM kiest echte tracks uit je Plex-bibliotheek met een reden per track, artiest-variatiegrenzen, live-filter op hele woorden en demo-/studiotake-filtering. Fouten worden expliciet gemeld in plaats van stil aan te vullen.
- **Geplande mixen & momenten** — *Dagdeelmix*, *Ontdekkingsmix*, eigen dagelijkse/wekelijkse schema's met Nederlandse seizoenen & weer, automatische Plex-playlists, Roon M3U8-export (`_Playlists`) en 4-album hoezen.
- **Taste v2 & inzichten** — geleerd voorkeur- en balansmodel uit Roon play/skip-events, ListenBrainz-historie en Plex-moods/stemmen, met AUC-controle en run-inzichten.
- **Journey SLERP & albumaanbeveler** — vloeiende klankreizen tussen tracks/sferen en albumsuggesties uit je eigen bibliotheek.
- LLM-providers: **Mistral**, **Anthropic**, **OpenAI**, **Google Gemini**, **Ollama** (lokaal) en elk **OpenAI-compatibel** custom endpoint.

### Sonische intelligentie (CLAP-embeddings)
De sonische functies draaien over **CLAP-embeddings** (512-dim vectoren die de analyzer per track berekent via Core ML), met een rule-based fallback op BPM/Camelot/energie/tags zolang een track nog niet is geanalyseerd.
- **Sonic Fingerprint** — je muzikale DNA als radardiagram (energie, tempo, aandeel majeur, tempo-spreiding, tag-rijkdom) berekend uit je meest gespeelde tracks; aanbevelingen worden gerangschikt op cosine-gelijkenis in de embeddingruimte.
- **Sonic Search** — vrije-tekstquery ("dromerige ambient piano", "energieke funk met blazers") → CLAP-tekstencoder → cosine-match tegen de embeddings van je bibliotheek.
- **Music Map** — een 2D-scatter van elke geanalyseerde track: X/Y zijn een **PCA-2D-projectie van de CLAP-embeddings** (valt terug op tempo × energie vóór analyse), kleur = Camelot-toonsoort.
- **Song Paths & Sonic Adventure** — vloeiende nearest-neighbour-bruggen en klankreizen door de embeddingruimte.
- **Song Alchemy** — optellen/aftrekken met vectorrekenen over de embeddingruimte om een selectie te mengen of te sturen.
- **Ontdekken** — vindt artiesten en nummers die je nog niet hebt, met accepteren/afwijzen (ook direct in [MacStatus](https://github.com/Georgemvp/MacStatus)).

### DJ-tools
- **DJ Set** — beatgematchte, Camelot-compatibele sets met een BPM-curve, een energie-boog op vaste schaal en een harmonische-overgangenstrip (harmonisch / zelfde toonsoort / alleen tempo), plus een "X/Y harmonische overgangen"-samenvatting.
- **Live DJ** — voor de nu spelende track suggereert het harmonisch-compatibele volgende tracks (Camelot + BPM) met één tik afspelen/in wachtrij.
- **Exporteren** van een set als leesbare tracklijst of **M3U8** (met BPM/Camelot).

### Scrobbelen & historie
- Per-zone luistermonitor met een gegate scrobble-coördinator → **ListenBrainz** + **Last.fm** (now-playing + listen-inzending), lokale `listening_history` en een 90-dagen ListenBrainz-backfill.
- **Automatische Last.fm-sync** — haalt elke 15 minuten nieuwe scrobbles op en vangt zo plays op van ARC en andere bronnen die de Roon Extension-API niet kan waarnemen.

---

## Architectuur

```
native/
├── RoonProtocol/                 # Roon-discovery + transport, pure Swift
│   └── Sources/RoonProtocol/     #   SOOD (UDP-discovery), MOO-framecodec, RoonServices
├── RoonSage/                     # Unified SPM-pakket (macOS 14 / iOS 17)
│   └── Sources/
│       ├── RoonSageCore/         #   RoonClient, Plex, GRDB (v52–v56), Taste v2, mixen, scheduler,
│       │                         #   LibraryShareServer + UnifiedAPIRouter (:5767 / :5765)
│       ├── RoonSageUI/           #   gedeelde SwiftUI-views, Theme, Appearance
│       ├── RoonSageWebApp/       #   gebundelde zero-build ES6-webapp (alleen AnalyzerApp)
│       ├── AudioAnalysis/        #   BPM, toonsoort→Camelot, FFT, metadata, fuzzy matching (zonder Core ML)
│       ├── CLAPEngine/           #   CLAP Core ML-modellen + single-pass decoder (alleen Analyzer)
│       ├── AnalyzerCore/         #   library-walk, WAL FeatureStore, HTTP v2 (:5766), diagnostiek, kalibratie
│       ├── RoonSageAnalyzer/     #   CLI roonsage-analyzer (analyze / serve / stats / diagnostics / ...)
│       ├── RoonSageAnalyzerApp/  #   enige macOS-daemon-app (Analyzer + Unified Server + Webapp)
│       └── RoonSageMCP/          #   roonsage-mcp — MCP-server voor Claude Desktop (stdio)
└── iosapp/                       # Legacy losse iOS-client (xcodegen; vervangen door MacStatus iOS)
```

`RoonSageCore`, `RoonSageUI`, `AudioAnalysis`, `AnalyzerCore` en `RoonProtocol` zijn **platform-schoon** (geen AppKit). `CLAPEngine` (~746 MB Core ML-modellen) blijft strikt geïsoleerd van `RoonSageCore`/`RoonSageUI`, en `RoonSageWebApp` wordt alleen door `RoonSageAnalyzerApp` gelinkt.

### Unified daemon & companion-clients

`RoonSage Analyzer.app` draait beide HTTP-servers in één macOS-proces (zie [`docs/UNIFIED_ARCHITECTURE.md`](docs/UNIFIED_ARCHITECTURE.md)):

- **Analyzer HTTP-API (`:5766`)** — `AnalyzerCore`: `/features`, `/embeddings`, `/text-embed`, `/audio-embed`, `/audio`, `/artwork`, `/lyrics`, `/genres`, `/diagnostics` en `/health`.
- **Unified Server & Webapp (`:5767`, optionele alias `:5765`)** — `LibraryShareServer` + `UnifiedAPIRouter`: serveert de gebundelde ES6-webapp op `/`, unified `/api/*`- en SSE-routes voor mixen, schema's, Taste v2, ontdekkingen, Roon-bediening, Sonic Lab, DJ-tools en Analyzer-diagnostiek, plus legacy RoonSage-routes (`/library`, `/playback`, `/command`, `/playlists`, `/history`, `/settings`).
- **Companion-frontends** — open de ingebouwde webapp rechtstreeks, of gebruik **[MacStatus](https://github.com/Georgemvp/MacStatus)** (webdashboard, macOS-menubalk-app en iPhone-/iPad-app `com.roonsage.ios`) als centraal overzicht.

---

## Audio Analyzer & Unified Server (v3.0)

`RoonSageAnalyzerApp` (+ CLI `roonsage-analyzer`) scant je muziekbestanden in één leesronde, berekent **BPM**, **geleerde HPCP-toonsoort → Camelot**, **BS.1770 LUFS-loudness**, **zero-shot CLAP-tags** en **512-dim CLAP-vectoren**, en bedient zowel de Analyzer HTTP v2-API (`:5766`) als de unified `/api/*`-server + ES6-webapp (`:5767`, optionele alias `:5765`). Volledig native Swift + Core ML — geen Docker, geen Python tijdens gebruik, geen Ollama-tagger en geen Qobuz-afhankelijkheid in de analyzer.

- **Snel & stabiel:** WAL-backed `DatabasePool` (automatische passieve checkpoint bij ≥ 64 MB), één-query stats, off-main CLAP-laden, live FSEvents-bewaking, `known_twins`-padcache, `unreadable_files.last_error`-foutredenen, directe in-process sync zonder localhost HTTP-omweg, gzip-cache met `ETag`/`304` + `?since=` en 512 KB chunked `/audio`-streaming.
- **Automatische diagnostiek:** meet per bewerking `avg`/`p50`/`p95`/`max`-latentie, clustert terugkerende fouten met genormaliseerde fingerprints en 5-min burst-meldingen, bewaakt geheugen/idle-groei/WAL/cache-hitrate, detecteert main-thread UI-haperingen (`MainThreadWatchdog` ≥ 150 ms) en vastgelopen stages, schrijft geroteerde JSONL-logs en biedt `"alerts"` in `/health` plus auth-beveiligd `GET /diagnostics` (en `GET /api/analyzer/diagnostics`).
- **UI & UX (NL + EN):** 5-tab macOS 14+ app (Overzicht, Analyse-pijplijn + Probleembestanden met foutreden, Apparaten & Netwerk met QR-code, automatische **Diagnostiek** met JSON-export, Instellingen), onboarding-wizard, 1-klik CLAP-modeldownloader en opgeschoonde menubar.
- **CLI-commando's:** `analyze`, `tag`, `enrich`, `import-dataset`, `serve`, `stats`, `diagnostics [--url u] [--db path] [--export f] [--tail N]`, `unreadable [--clear]`, `backup <dest>`, `vacuum`, `matchcheck`, `validate`, `key`.
- **Vereist:** macOS 14 of nieuwer op een Mac met Apple-chip.
- **Privacy:** je audiobestanden blijven op je Mac. MusicBrainz en Deezer krijgen artiest, titel en album om genres en populariteit op te zoeken; dat kun je uitzetten. Zie [`SECURITY.md`](SECURITY.md).
- **Documentatie:** [`docs/API.md`](docs/API.md) · [`SECURITY.md`](SECURITY.md) · Download `RoonSage-Analyzer-<versie>.dmg` via [Releases](https://github.com/Georgemvp/roonsage/releases).

### Screenshots (RoonSage Analyzer)

| Overzicht | Analyse-pijplijn |
| :---: | :---: |
| ![Overzicht](docs/images/analyzer/overview.png) | ![Pijplijn](docs/images/analyzer/pipeline.png) |
| **Automatische diagnostiek** | **Apparaten & Netwerk (QR-koppeling)** |
| ![Diagnostiek](docs/images/analyzer/diagnostics.png) | ![Apparaten & Netwerk](docs/images/analyzer/network.png) |
| **Instellingen** | **Onboarding-wizard** |
| ![Instellingen](docs/images/analyzer/settings.png) | ![Onboarding](docs/images/analyzer/onboarding.png) |

*Rechtstreeks gerenderd uit de SwiftUI-views met geanonimiseerde demodata.*

---

## Bouwen & draaien

Vereist Xcode 15+ (macOS 14-SDK) en Swift 5.9+.

```bash
# Analyzer- / Unified Server-app-DMG (ondertekent/notariseert als de signing-env is gezet — zie native/SIGNING.md)
cd native && ./scripts/build-analyzer-release.sh 3.0.2

# Draai de Swift-testsuites
cd native/RoonProtocol && swift test
cd native/RoonSage     && ROONSAGE_CLAP_CPU_ONLY=1 swift test

# Controleer vertaalsleutels & volledige lokale CI-check
./native/scripts/check-localization.sh --strict
./native/scripts/check-local.sh HEAD --no-report

# Bouw altijd release vóór het taggen (release strict-concurrency vangt meer dan debug)
cd native/RoonSage && swift build -c release -Xswiftc -strict-concurrency=complete
```

Build-/signing-details en de GitHub-release-secrets: [`native/SIGNING.md`](native/SIGNING.md).
Unified architectuur: [`docs/UNIFIED_ARCHITECTURE.md`](docs/UNIFIED_ARCHITECTURE.md).
Roadmap: [`native/ROADMAP.md`](native/ROADMAP.md).
Architectuur-audit: [`docs/NATIVE_APP_AUDIT.md`](docs/NATIVE_APP_AUDIT.md).

---

## Claude Desktop (MCP)

Het `roonsage-mcp`-executable is een kleine **MCP-server** (stdio JSON-RPC) waarmee Claude Desktop RoonSage kan bedienen. Het praat met de RoonSage-serverbuild en biedt tools zoals:

`roon_zones` · `roon_play_pause` · `roon_next` / `roon_previous` · `roon_set_volume` · `roon_adjust_volume` · `roon_mute` · `roon_set_shuffle` · `roon_set_repeat` · `roon_transfer_zone` · `roon_search_library` · `search_qobuz` · `get_library_stats` · `get_albums` · `filter_tracks` → `curate_and_play` · `validate_playlist` · `play_album` · `save_playlist` / `list_playlists` / `play_playlist` / `delete_playlist` · `get_listening_history` · `get_top_artists` · `get_taste_profile` · `sync_library`

Bouw het met `swift build` (target `roonsage-mcp`) en wijs je `claude_desktop_config.json` naar het resulterende binary.

---

## Repo-indeling

| Pad | Wat |
|-----|-----|
| [`native/`](native/) | **Primaire product** — unified Swift-server, Audio Analyzer, gebundelde ES6-webapp, gedeelde pakketten, scripts en docs |
| [`docs/`](docs/) | Architectuur (`UNIFIED_ARCHITECTURE.md`), API-referentie (`API.md`), audit (`NATIVE_APP_AUDIT.md`) en screenshots |

CI: `.github/workflows/native-tests.yml` (primair) draait de Swift-suites; `release-analyzer.yml` bouwt en publiceert `RoonSage-Analyzer-<versie>.dmg` bij `analyzer-v*`-tags. (`release-macos.yml` en `release-ios.yml` blijven over voor de uitgefaseerde/legacy-clients.)

---

## Licentie & credits

MIT — zie [LICENSE](LICENSE). Licenties van meegeleverde software: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

- [Roon Labs](https://roon.app) voor de Extension-, Browse- en discovery-API's (SOOD/MOO)
- [GRDB.swift](https://github.com/groue/GRDB.swift) voor de lokale database
- [ListenBrainz](https://listenbrainz.org) voor open luisterdata
- [Last.fm](https://www.last.fm) voor muziekintelligentie en community-tags
- [MusicBrainz](https://musicbrainz.org) voor open muziekmetadata
- [Qobuz](https://www.qobuz.com) voor de lossless streamingcatalogus
- [Anthropic](https://www.anthropic.com), [OpenAI](https://openai.com), [Google Gemini](https://ai.google.dev) en [Ollama](https://ollama.com) voor de LLM-backends
