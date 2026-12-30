<div align="center">

# 🎵 RoonSage

**Je eigen muziekbibliotheek, met een curator die er echt naar heeft geluisterd.**

RoonSage analyseert de klank van elk nummer dat je hebt, leert wat je mooi vindt en maakt daar mixen, ontdekkingen en een luisterkamer in je browser van. Afspelen gaat via Roon, of gewoon op het apparaat in je hand.

[![Native Tests](https://github.com/Georgemvp/roonsage/actions/workflows/native-tests.yml/badge.svg?branch=main)](https://github.com/Georgemvp/roonsage/actions/workflows/native-tests.yml)
[![Release](https://img.shields.io/github/v/tag/Georgemvp/roonsage?filter=analyzer-v*&label=Release&color=e5a00d)](https://github.com/Georgemvp/roonsage/releases)
[![Platforms](https://img.shields.io/badge/Platforms-macOS%2014%20%C2%B7%20Linux%20Docker-007AFF.svg)](#wat-heb-je-nodig)
[![Swift 5.9+](https://img.shields.io/badge/Swift-5.9+-F05138.svg)](https://swift.org)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

[English](README.md) · [Beginnen](#beginnen) · [Schermen](#rondkijken) · [Functies](#functies) · [AI en privacy](#ai-kosten-en-privacy) · [Architectuur](#architectuur) · [Ontwikkelen](#ontwikkelen) · [Installatiegids](SETUP.md) · [API](docs/API.md)

</div>

![AI Studio: beschrijf waar je zin in hebt](docs/images/webapp/studio.jpg)

- **Alleen je eigen muziek in een mix.** De AI kiest uit nummers die in je bibliotheek staan. Er wordt niets verzonnen.
- **Hij weet hoe muziek klinkt.** Elk nummer wordt op je eigen machine geanalyseerd: tempo, toonsoort, energie, luidheid en een CLAP-vingerafdruk van de klank zelf.
- **Werkt met alleen Roon.** Plex is optioneel, en betaalde AI ook: Ollama en Apple Intelligence zijn gratis.
- **Eén app, één webpagina.** Een native Mac-app (of een Docker-container) toont een pagina in het Nederlands en Engels voor computer, tablet en telefoon.

---

## Beginnen

1. Download `RoonSage-Analyzer-<versie>.dmg` bij [Releases](https://github.com/Georgemvp/roonsage/releases), sleep de app naar `/Applications` en open hem. Hij is ondertekend en door Apple gecontroleerd.
2. Volg de wizard: kies je muziekmap, kies **Alleen Roon** of **Plex + Roon** en download het klankmodel.
3. Sta de extensie toe in **Roon → Instellingen → Extensies**.
4. Open **`http://localhost:5767`**. Op een telefoon gebruik je de QR-code bij **Apparaten** en zet je de pagina op je beginscherm.

Je kunt de pagina al gebruiken terwijl de analyse loopt. Een grote bibliotheek kost tijd: elk nummer wordt helemaal gelezen.

Op Linux of een NAS:

```bash
docker compose up -d
```

De Docker-image is een **bèta**, zie de [Docker-gids](docs/DOCKER.md). De rest staat in de [installatiegids](SETUP.md) (Engels).

### Wat heb je nodig

| | |
|---|---|
| **Mac** | macOS 14 of nieuwer op een Apple-chip |
| **of Linux** | Docker op `amd64` of `arm64`; zoeken op klank vraagt het optionele ONNX-model |
| **Roon** | Elke Roon Core in je netwerk: ROCK, Nucleus, Linux, Windows of macOS |
| **Muziek** | Een lokale map, die alleen wordt gelezen en nooit gewijzigd: FLAC, ALAC, M4A, AAC, MP3, WAV, AIFF. Ogg, Opus, WMA, APE en DSD worden overgeslagen |
| **Optioneel** | Plex, een AI-sleutel, ListenBrainz, Last.fm |

---

## Rondkijken

De schermen hieronder staan in het Engels; de pagina zelf volgt de taal van je browser.

### Een mix met bij elk nummer een reden

Beschrijf een sfeer, een tijdperk of een moment. Je krijgt een mix met een kort verhaal, per nummer de reden, het energieverloop en hoe goed elk nummer overgaat in het volgende. Daarna stuur je bij in gewone taal: *rustiger*, *ouder*, *minder gitaar*.

![Een mix met verhaal, energieverloop en redenen](docs/images/webapp/mix.jpg)

### De luisterkamer

Volledig scherm, met songteksten die meelopen en een DJ die iets over het nummer vertelt. Kies uit zes weergaven: hoes, drift, platenspeler, vloeibaar glas, unit en retroscherm.

| Hoes | Platenspeler |
| :---: | :---: |
| ![Luisterkamer met hoes, DJ-kaart en songtekst](docs/images/webapp/listening-room.jpg) | ![Luisterkamer met platenspeler](docs/images/webapp/listening-room-vinyl.jpg) |

### Je bibliotheek als sterrenhemel

Elke stip is een nummer, en wat op elkaar lijkt staat dicht bij elkaar. Zoom in, kleur op genre, energie, jaar of hoe vaak je iets draait, tik op een stip om hem te horen, of omcirkel een gebied voor een mix.

![Sterrenkaart van een muziekbibliotheek, gekleurd op genre](docs/images/webapp/galaxy.jpg)

### En de rest

| Zoeken op klank | Ontdekken |
| :---: | :---: |
| ![Klank-AI: zoeken door een klank te beschrijven](docs/images/webapp/sonic-ai.jpg) | ![Ontdekken: nieuwe artiesten en missende albums](docs/images/webapp/discover.jpg) |
| **Je week vol mixen** | **Je smaak** |
| ![Geplande mixen in een weekoverzicht](docs/images/webapp/schedules.jpg) | ![Smaak: hoe goed RoonSage voorspelt wat je draait](docs/images/webapp/taste.jpg) |
| **Jouw Jaar** | **De analyzer** |
| ![Jouw Jaar met verhaal, totalen en luisterkalender](docs/images/webapp/year.jpg) | ![Library Analyzer in de browser](docs/images/webapp/analyzer.jpg) |

### Op je telefoon

<p align="center">
  <img src="docs/images/webapp/phone-studio.jpg" width="30%" alt="AI Studio op een telefoon">
  <img src="docs/images/webapp/phone-listening-room.jpg" width="30%" alt="Luisterkamer op een telefoon">
  <img src="docs/images/webapp/phone-year.jpg" width="30%" alt="Jouw Jaar op een telefoon">
</p>

### Zes thema's

Middernacht, Zonsondergang, Noorderlicht, OLED Zwart, Daglicht en macOS Zilver.

![Klank-AI in het thema Daglicht](docs/images/webapp/themes-light.jpg)

### De Mac-app

| Overzicht | Analyse |
| :---: | :---: |
| ![Mac-app: overzicht](docs/images/analyzer/overview.png) | ![Mac-app: analyse](docs/images/analyzer/pipeline.png) |
| **Apparaten** | **Diagnostiek** |
| ![Mac-app: apparaten en QR-code](docs/images/analyzer/network.png) | ![Mac-app: diagnostiek](docs/images/analyzer/diagnostics.png) |
| **Instellingen** | **Eerste start** |
| ![Mac-app: instellingen](docs/images/analyzer/settings.png) | ![Mac-app: wizard](docs/images/analyzer/onboarding.png) |

*Alle artiesten, albums, hoezen en cijfers in deze foto's zijn verzonnen.*

---

## Functies

### Mixen
- **AI Studio** maakt een mix van een beschrijving, een album van een idee, of een reis van de ene klank naar de andere.
- **Klanken van je bibliotheek** zijn kant-en-klare sferen uit je eigen collectie. Elke tik geeft een nieuwe mix.
- **Geplande mixen** verversen dagelijks, wekelijks of met elk dagdeel. Ze volgen het seizoen en, als je een locatie invult, het weer. Een mix kan vanzelf starten in een Roon-zone.
- **Eerlijke fouten.** Lukt het de AI niet of vindt hij te weinig, dan zegt hij dat. De lijst wordt nooit stilletjes aangevuld.
- **Kerstmuziek** blijft uit je mixen buiten de periode die je instelt.

### Luisteren
- **Roon bedienen**: zones, afspelen, pauze, volgende, spoelen, volume, shuffle, herhalen, verplaatsen en groeperen. De pagina volgt Roon live.
- **Dit apparaat** speelt je bestanden in de browser zelf af, zonder Roon.
- **De DJ** vertelt gecontroleerde feiten over nummer, album en artiest. Met AI aan verwoordt hij ze warm, deskundig of als nachtprogramma; een zin met een naam of getal buiten de feiten vervalt. Hij kan voorlezen op het apparaat waar je naar kijkt.
- **Songteksten** lopen mee en kunnen worden vertaald. Tik op een regel om ernaartoe te springen.
- **Playlists** gaan als `.m3u8` naar Roon, of met een hoes naar Plex.

### Muziek vinden
- **Zoeken op klank**: *"dromerige ambient piano"*, *"funk met blazers"*. Dit zoekt in het geluid, niet in de titels.
- **Alchemy** telt nummers op en trekt ze af: meer hiervan, minder daarvan.
- **DJ-sets** passen tempo en toonsoort op elkaar aan, met energieverloop en overgangen.
- **Slimme lijsten** combineren je eigen regels, en **thema's in songteksten** vinden nummers op waar ze over gaan.
- **Ontdekken** stelt nieuwe artiesten en missende albums voor, met een fragment van 30 seconden en een reden. Met duimen stuur je de volgende ronde. Het kan ook nieuws en concerten tonen en albums naar een SoulSync-wishlist sturen.

### Je smaak
- **Een smaakmodel** leert van wat je draait, overslaat en mooi vindt. Het laat zien hoe vaak zijn voorspelling klopt.
- **Jij bepaalt wat meetelt**: houd een artiest of nummer buiten wat het leert.
- **Jouw Jaar** heeft een verhaal, totalen, een kalender en een kaart om te delen.
- **Luisterhistorie** gaat naar ListenBrainz en Last.fm, en oudere nummers komen daar ook vandaan. Exports van Spotify en Google Takeout kun je importeren.

### Je bibliotheek
- **Elf analysestappen** die je vanuit de browser volgt, pauzeert en opnieuw start.
- **Een gezondheidscheck** toont nummers zonder analyse of jaartal, niet-gekoppelde nummers, dubbele en beschadigde bestanden.
- **Optionele extra bronnen**, elk met een eigen schakelaar: MusicBrainz, Discogs, Wikipedia, Deezer, TheAudioDB, Genius en Last.fm.
- **Onderhoud**: gecontroleerde back-ups, een aanbod om te herstellen na schade, diagnostiek, en updates die alleen worden geïnstalleerd als handtekening en controlegetal kloppen.

---

## AI, kosten en privacy

| Aanbieder | Waar draait het | Kosten |
|---|---|---|
| **Ollama** | Je eigen computer | Gratis |
| **Apple Intelligence** | Je Mac, macOS 26 of nieuwer | Gratis |
| **Mistral, Anthropic, OpenAI, Google Gemini** | Online, met je eigen sleutel | Betaald |
| **Custom** | Elk OpenAI-compatibel adres | Wisselt |

- Elke AI-functie heeft een **eigen schakelaar, aanbieder en model**. Uit betekent: geen aanroepen en geen kosten.
- De pagina toont de **geschatte kosten** per dag, functie en model. Vragen en antwoorden worden daarin niet bewaard.
- Je muziek, analyse, historie en smaakmodel **blijven op je eigen machine**. Een online AI krijgt alleen wat een functie nodig heeft, zoals je beschrijving, de nummers waaruit hij kiest of feiten voor de DJ. De optionele bronnen krijgen de namen die nodig zijn om iets op te zoeken.
- **Nieuwe apparaten vragen je toestemming.** Een nieuw apparaat krijgt een koppelscherm, en jij laat het toe bij **Apparaten**.

Meer in [SECURITY.md](SECURITY.md).

---

## Architectuur

Eén Swift-codebase, één proces, twee adressen:

| Poort | Wat |
|---|---|
| **`:5767`** (ook `:5765`) | De webpagina, `/api/*`, live gebeurtenissen, Roon-bediening en audio |
| **`:5766`** | De analyzer: kenmerken, embeddings, hoezen, songteksten en diagnostiek |

```
native/
├── RoonProtocol/             Roon vinden en aansturen, in pure Swift
├── RoonSage/Sources/
│   ├── RoonSageCore/         Bibliotheek, mixen, smaak, planning, Roon, Plex en de API
│   ├── AnalyzerCore/         Muziekmap doorlopen, kenmerkendatabase, analyzer-API
│   ├── AudioAnalysis/        Tempo, toonsoort, luidheid, tags, koppelen
│   ├── CLAPEngine/           Klankmodel: Core ML op Mac, ONNX Runtime op Linux
│   ├── RoonSageWebApp/       De webpagina: gewone ES6, geen bouwstap
│   ├── RoonSageAnalyzerApp/  De Mac-app
│   ├── RoonSageServer/       De server voor Linux en Docker
│   ├── RoonSageAnalyzer/     Opdrachtregelprogramma
│   ├── RoonSageMCP/          MCP-server voor Claude Desktop
│   ├── RoonSageUI/           Gedeelde SwiftUI-schermen
│   └── RoonSageLocalization/ Nederlandse en Engelse teksten van de apps
├── webtests/                 Browsertests en de foto's op deze pagina
├── scripts/                  Scripts om te bouwen, uit te brengen en te controleren
└── iosapp/                   Oudere iOS-app
```

De gegevens staan in lokale SQLite-databases via [GRDB](https://github.com/groue/GRDB.swift). Lees verder in [UNIFIED_ARCHITECTURE.md](docs/UNIFIED_ARCHITECTURE.md) en de [API-documentatie](docs/API.md).

> **Oudere apps.** De losse Mac-client stopte na `v1.10.301`. De iOS-app in [`native/iosapp`](native/iosapp) (laatste versie `ios-v1.8.0`) bestaat nog, maar op iPhone en iPad kun je beter de webpagina gebruiken.

### Claude Desktop

Met `roonsage-mcp` kan Claude Desktop Roon bedienen, je bibliotheek doorzoeken, mixen maken en bewaren, en je luisterhistorie en smaak lezen. Bouw hem met `swift build -c release --product roonsage-mcp` in `native/RoonSage` en zet hem in `claude_desktop_config.json`. De stappen en de tools staan in de [installatiegids](SETUP.md#claude-desktop-integration-mcp).

### Opdrachtregel

`roonsage-analyzer` gebruikt dezelfde techniek zonder de app:

`analyze` · `tag` · `enrich` · `import-dataset` · `serve` · `stats` · `diagnostics` · `unreadable` · `backup` · `vacuum` · `matchcheck` · `validate` · `key`

---

## Ontwikkelen

Je hebt Xcode met Swift 5.9 of nieuwer nodig, en Node voor de browsertests.

```bash
# Swift-tests
cd native/RoonProtocol && swift test
cd native/RoonSage && ROONSAGE_CLAP_CPU_ONLY=1 swift test

# Browsertests: geen Mac-app, Roon of bibliotheek nodig
cd native/webtests && npm ci && npx playwright install chromium && npm test

# Alle controles op een schone kopie van een commit
native/scripts/check-local.sh HEAD --no-report

# De app als DMG (ondertekenen: native/SIGNING.md)
native/scripts/build-analyzer-release.sh 3.19.1

# De foto's op deze pagina, met verzonnen gegevens
native/scripts/readme-screenshots.sh 3.19.1
```

GitHub draait bij elke pull request de Swift-tests, de browsertests, lint en een releasebuild. Een tag `analyzer-vX.Y.Z` draait de Swift-tests opnieuw en publiceert de ondertekende DMG, het opdrachtregelprogramma, de controlegetallen en de Docker-image.

Meer: [ondertekenen](native/SIGNING.md) · [roadmap](native/ROADMAP.md) · [changelog](CHANGELOG.md)

---

## Licentie en dank

[MIT](LICENSE). De licenties van gebruikte software staan in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

- [Roon Labs](https://roon.app) voor de extensie- en browse-API's. RoonSage is niet gemaakt of goedgekeurd door Roon Labs.
- [SUB/WAVE](https://github.com/perminder-klair/subwave) voor de ideeën achter de sterrenhemel, de luisterkamer, de DJ en de passing tussen nummers
- [LAION CLAP](https://github.com/LAION-AI/CLAP) voor het klankmodel
- [GRDB.swift](https://github.com/groue/GRDB.swift) voor de database
- [ListenBrainz](https://listenbrainz.org), [MusicBrainz](https://musicbrainz.org), [Last.fm](https://www.last.fm), [Discogs](https://www.discogs.com), [Deezer](https://www.deezer.com), [TheAudioDB](https://www.theaudiodb.com), [Genius](https://genius.com) en [Wikipedia](https://www.wikipedia.org) voor feiten over muziek
