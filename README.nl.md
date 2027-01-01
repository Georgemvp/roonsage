<div align="center">

# 🎵 RoonSage

**Mixen, ontdekkingen en een luisterkamer, gemaakt van de muziek die je al hebt.**

RoonSage analyseert de klank van de nummers op je schijf, leert wat je graag hoort en zet dat allemaal op een webpagina in huis. Afspelen gaat via Roon, of in de browser zelf.

[![Native Tests](https://github.com/Georgemvp/roonsage/actions/workflows/native-tests.yml/badge.svg?branch=main)](https://github.com/Georgemvp/roonsage/actions/workflows/native-tests.yml)
[![Release](https://img.shields.io/github/v/tag/Georgemvp/roonsage?filter=analyzer-v*&label=Release&color=e5a00d)](https://github.com/Georgemvp/roonsage/releases)
[![Platforms](https://img.shields.io/badge/Platforms-macOS%2014%20%C2%B7%20Linux%20Docker-007AFF.svg)](#wat-heb-je-nodig)
[![Swift 5.9+](https://img.shields.io/badge/Swift-5.9+-F05138.svg)](https://swift.org)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

[English](README.md) · [Installeren](#installeren) · [Wat het doet](#wat-het-doet) · [AI en kosten](#ai-en-kosten) · [Privacy](#privacy) · [Ontwikkelen](#ontwikkelen) · [Installatiegids](SETUP.md) · [API](docs/API.md)

</div>

![AI Studio: beschrijf waar je zin in hebt](docs/images/webapp/studio.jpg)

RoonSage is één programma: een Mac-app, of een Docker-container op Linux. Het draait op een computer die aan blijft staan, en je gebruikt het in elke browser in huis. De pagina is er in het Nederlands en Engels.

**Dit werkt zonder AI:** de analyse, zoeken op klank, de sterrenkaart, muzikale reizen, DJ-sets, slimme lijsten, songteksten, je luistercijfers en Roon bedienen. **Hiervoor heb je een AI-aanbieder nodig:** mixen op basis van een beschrijving, geplande mixen, albumsuggesties en de eigen woorden van de DJ. Dat kan gratis en op je eigen computer.

---

## Installeren

### Wat heb je nodig

| | |
|---|---|
| **Mac** | macOS 14 of nieuwer, Apple-chip |
| **of Linux** | Docker op `amd64` of `arm64` (bèta) |
| **Muziek** | Een map met FLAC, ALAC, M4A, AAC, MP3, WAV of AIFF. RoonSage leest deze bestanden en verandert ze niet. Andere formaten worden overgeslagen |
| **Roon** | Een Roon Core in je netwerk, om in Roon-zones af te spelen |
| **Optioneel** | Plex, een AI-aanbieder, ListenBrainz, Last.fm |

### Op een Mac

1. Download `RoonSage-Analyzer-<versie>.dmg` bij [Releases](https://github.com/Georgemvp/roonsage/releases), sleep de app naar Apps en open hem.
2. Volg de vier stappen van de wizard: je muziekmap, Roon, een AI of geen, en klaar. De laatste stap downloadt het **geluidsmodel**, dat niet in de app zit: ongeveer 720 MB, eenmalig. Het installeert zichzelf. Zonder het model werken tempo, toonsoort en luidheid wel, maar zoeken op geluid niet; de knop om het later te downloaden staat bovenaan het **Overzicht**.
3. Ga in Roon naar **Instellingen → Extensies** en zet RoonSage aan.
4. Open **`http://localhost:5767`**. Voor een telefoon scan je de QR-code bij **Apparaten** in de app.

De eerste analyse leest elk nummer helemaal, dus reken op ongeveer een dag per 10.000 nummers: meerdere dagen bij een grote bibliotheek. Ondertussen kun je de pagina gewoon gebruiken, en na een herstart gaat de analyse verder waar ze was.

### Op Linux of een NAS

1. Haal deze repository op en open `docker-compose.yml`.
2. Vervang `/path/to/your/music` en `/path/to/roon/playlists` door je eigen mappen.
3. Start met `docker compose up -d`. Dit bouwt de image; wil je de kant-en-klare, vervang dan `build: .` door `image: ghcr.io/georgemvp/roonsage:latest`.
4. Open `http://<adres>:5767` en zet RoonSage in Roon aan bij **Instellingen → Extensies**.

Voor zoeken op klank moet je eenmalig een model exporteren. Dat en alle variabelen staan in de [Docker-gids](docs/DOCKER.md) (Engels).

Op de server zelf opent de pagina altijd. Een ander apparaat vraagt de eerste keer om een code: vul `ROONSAGE_SHARE_TOKEN` in `docker-compose.yml` in en gebruik die op de pagina.

### Op je telefoon: de apps

Open `http://<adres>:5767` in de browser van je telefoon, of gebruik de RoonSage-app voor iPhone en iPad of voor Android. De app is een dunne schil om dezelfde pagina en voegt bediening op het vergrendelscherm, een widget en een serverkiezer toe. Je hebt je eigen RoonSage-server nodig: de app zoekt er bij de eerste start een op je wifi. Een server in Docker wordt niet vanzelf gevonden, dus typ het adres één keer in (de log van de container toont het). Om te koppelen open je de koppelingslink die de server toont en afdrukt, of plak je die in het serverveld van de app. Wat de apps waarheen sturen staat in [docs/PRIVACY.md](docs/PRIVACY.md).

### Daarna, bij Instellingen

- Kies een **AI-aanbieder** als je mixen wilt.
- Vul de **map voor Roon-playlists** in als je mixen in Roon wilt bewaren. RoonSage zet daar `.m3u8`-bestanden neer; Roon moet die map in de gaten houden.

Andere diensten, toegang voor apparaten en oplossingen voor problemen staan in de [installatiegids](SETUP.md) (Engels).

---

## Wat het doet

### Mixen met bij elk nummer een reden

Beschrijf een sfeer, een tijdperk of een moment. De AI kiest uit een genummerde lijst uit je eigen bibliotheek, dus een nummer dat je niet hebt kan niet in de mix komen. Je ziet waarom elk nummer erin zit, hoe de energie verloopt en hoe goed elk nummer overgaat in het volgende. Daarna stuur je bij in je eigen woorden.

Komt de AI met minder dan de helft van de nummers, dan krijg je een foutmelding in plaats van een mix. Kleinere gaten worden gevuld met nummers die op de rest lijken, en de pagina zegt hoeveel dat er zijn.

![Een mix met verhaal, energieverloop en redenen](docs/images/webapp/mix.jpg)

De studio doet nog twee dingen: hij zoekt **hele albums** in je bibliotheek die bij een beschrijving passen, en hij maakt een **muzikale reis**, een pad van nummers van het ene naar het andere.

**Geplande mixen** vernieuwen zichzelf dagelijks, wekelijks of met elk dagdeel. Ze kunnen rekening houden met het seizoen en het weer, en starten in een Roon-zone als daar niets speelt. Kerstmuziek blijft van 7 januari tot en met 14 november uit je mixen, tenzij je erom vraagt of de datums aanpast.

Mixen bewaar je als `.m3u8` in Roon, in Plex, of allebei.

![Geplande mixen in een weekoverzicht](docs/images/webapp/schedules.jpg)

### De luisterkamer

Volledig scherm, met songteksten die meelopen en een DJ die iets over het nummer vertelt. Er zijn zes weergaven: hoes, drift, platenspeler, vloeibaar glas, unit en retroscherm.

| Hoes | Platenspeler |
| :---: | :---: |
| ![Luisterkamer met hoes, DJ-kaart en songtekst](docs/images/webapp/listening-room.jpg) | ![Luisterkamer met platenspeler](docs/images/webapp/listening-room-vinyl.jpg) |

- **Songteksten**: tik op een regel om ernaartoe te springen, verschuif de timing, of laat ze vertalen door de AI.
- **De DJ** toont kale feiten zonder AI, of vertelt een kort verhaal: warm, deskundig of als nachtprogramma. Een verhaal met een getal dat niet in de feiten staat, wordt weggegooid. Andere fouten kunnen voorkomen. Hij kan voorlezen op het apparaat waar je naar kijkt.
- **Afspelen**: kies een Roon-zone en gebruik afspelen, pauze, vorige, volgende, spoelen en volume. Of kies **Dit apparaat**, dan speelt de browser je bestanden zelf af, zonder Roon.

### Zoeken op klank

Typ wat je wilt horen, zoals *"dromerige ambient piano"*. RoonSage vergelijkt dat met de klank van je nummers, niet met de titels.

![Klank-AI: zoeken door een klank te beschrijven](docs/images/webapp/sonic-ai.jpg)

- **Klinkt als**: meer zoals dit nummer, minder zoals dat.
- **DJ-set**: nummers in een volgorde die past in tempo en toonsoort.
- **Slimme lijst**: je eigen regels voor genre, jaar, tempo, toonsoort en nummers die je een tijd niet hebt gedraaid.
- **Thema's in songteksten**: nummers op waar ze over gaan.
- **Kaart**: elke stip is een nummer, en wat op elkaar lijkt staat dicht bij elkaar. Kleur op genre, energie, jaar of hoe vaak je iets draait, of omcirkel een gebied voor een mix.

![Sterrenkaart van een muziekbibliotheek, gekleurd op genre](docs/images/webapp/galaxy.jpg)

### Ontdekken

Nieuwe artiesten, en albums die je mist van artiesten die je kent, met een reden en een fragment van 30 seconden. Je duimen omhoog en omlaag tellen mee in de volgende ronde. Zet je ze aan, dan zijn er ook muzieknieuws, concerten in je stad en een SoulSync-wishlist.

![Ontdekken: nieuwe artiesten en missende albums](docs/images/webapp/discover.jpg)

### Je smaak en je jaar

RoonSage leert van wat je draait, wat je overslaat en wat een duim omlaag krijgt, en laat zien hoe goed het voorspelt wat je draait. Het begint met leren als je 150 verschillende nummers hebt gedraaid. Je kunt artiesten en nummers erbuiten houden. **Jouw Jaar** heeft je totalen, toplijsten, een kalender en een kaart om te downloaden.

| Smaak | Jouw Jaar |
| :---: | :---: |
| ![Smaak: hoe goed RoonSage voorspelt wat je draait](docs/images/webapp/taste.jpg) | ![Jouw Jaar met verhaal, totalen en luisterkalender](docs/images/webapp/year.jpg) |

Wat je draait kan naar ListenBrainz en Last.fm. Oudere luistergeschiedenis komt van die twee, of uit een export van Spotify of YouTube Music (Google Takeout).

### Je bibliotheek op orde

De analyzer doorloopt elf stappen, van tempo en toonsoort tot songteksten en genres. Je volgt en pauzeert ze in de browser of in de Mac-app. Je ziet er ook beschadigde bestanden, dubbele nummers, en nummers zonder jaartal of analyse.

![Library Analyzer in de browser](docs/images/webapp/analyzer.jpg)

| Overzicht | Analyse |
| :---: | :---: |
| ![Mac-app: overzicht](docs/images/analyzer/overview.png) | ![Mac-app: analyse](docs/images/analyzer/pipeline.png) |
| **Apparaten** | **Diagnostiek** |
| ![Mac-app: apparaten en QR-code](docs/images/analyzer/network.png) | ![Mac-app: diagnostiek](docs/images/analyzer/diagnostics.png) |
| **Instellingen** | **Eerste start** |
| ![Mac-app: instellingen](docs/images/analyzer/settings.png) | ![Mac-app: wizard](docs/images/analyzer/onboarding.png) |

De Mac-app maakt elke week een back-up van de analyse en controleert elke kopie. Een update wordt alleen geïnstalleerd als het controlegetal en de handtekening kloppen.

### Op je telefoon, in zes thema's

De pagina past zich aan je telefoon aan en kan op je beginscherm. De thema's zijn Middernacht, Zonsondergang, Noorderlicht, OLED Zwart, Daglicht en macOS Zilver.

<p align="center">
  <img src="docs/images/webapp/phone-studio.jpg" width="30%" alt="AI Studio op een telefoon">
  <img src="docs/images/webapp/phone-listening-room.jpg" width="30%" alt="Luisterkamer op een telefoon">
  <img src="docs/images/webapp/phone-year.jpg" width="30%" alt="Jouw Jaar op een telefoon">
</p>

![Klank-AI in het thema Daglicht](docs/images/webapp/themes-light.jpg)

*Alle artiesten, albums, hoezen en cijfers in deze foto's zijn verzonnen. De schermen staan hier in het Engels.*

---

## AI en kosten

| Aanbieder | Waar draait het | Kosten |
|---|---|---|
| **Ollama** (standaard) | Je eigen computer; je installeert het zelf | Gratis |
| **Apple Intelligence** | Je Mac, macOS 26 of nieuwer | Gratis |
| **Anthropic, OpenAI, Google Gemini, Mistral** | Online, met je eigen sleutel | Je betaalt de aanbieder |
| **Custom** | Elk OpenAI-compatibel adres | Wisselt |

Mixen, de DJ, het begrijpen van je beschrijving, albums, ontdekken en chat hebben elk een eigen schakelaar, aanbieder en model. Een functie die uit staat, roept geen AI aan. De pagina toont een schatting van de kosten per dag, functie en model, op basis van lijstprijzen.

---

## Privacy

Je muziek, de analyse, je geschiedenis en wat RoonSage over je heeft geleerd staan op je eigen machine. Dit gaat wel naar buiten:

- **Naar een online AI, voor een mix:** je beschrijving, de lijst nummers waaruit hij kan kiezen, en een korte samenvatting van je smaak, zoals artiesten die je veel draait of overslaat. Seizoen en weer gaan mee als die worden gebruikt. Met Ollama of Apple Intelligence op je eigen machine blijft dit daar.
- **Naar MusicBrainz en Deezer:** artiest, titel en album van je nummers, voor genres en populariteit. De wizard heeft hiervoor een schakelaar; die staat standaard aan.
- **Naar andere bronnen voor feiten:** namen van artiesten, albums en nummers. Wikipedia, MusicBrainz, Deezer en TheAudioDB staan aan en worden gevraagd als het nodig is; Discogs, Last.fm en Genius doen mee zodra je een sleutel invult. Je zet elke bron, of alles, uit bij **Instellingen → Verrijking**. De pagina **Verrijking** laat per artiest, album en nummer zien wat er is opgehaald.
- **Voor Ontdekken:** namen van artiesten die je draait, naar diensten als Deezer, MusicBrainz, ListenBrainz en Last.fm. De AI krijgt ze ook, tenzij je ontdekken daar uitzet.
- **Naar ListenBrainz en Last.fm:** wat je draait, als je ze koppelt.
- **Naar LRCLIB:** artiest, titel en album van nummers zonder songtekst in het bestand. Dit loopt op de achtergrond voor je hele bibliotheek.
- **Naar Open-Meteo:** je locatie, alleen als je die invult voor het weer.
- **Naar song.link:** alleen als je een muzieklink plakt bij "link omzetten". De link gaat naar api.song.link om hetzelfde nummer elders te vinden.
- **Naar Cover Art Archive:** het MusicBrainz-id van een album, om een hoes op te halen die je bestanden niet hebben.
- **Naar nieuwssites:** Ontdekken kan de openbare feeds van Pitchfork, NME, Stereogum en Resident Advisor lezen. Dit staat uit totdat je het aanzet.
- **Naar GitHub:** elke dag een controle op updates door de Mac-app.

Bij een nieuwe installatie moet je elk apparaat goedkeuren voordat het erin mag. Je kunt er ook voor kiezen om je hele thuisnetwerk te vertrouwen. De pagina gebruikt gewoon HTTP, dus zet de poorten niet open naar internet. Meer in [SECURITY.md](SECURITY.md) (Engels).

---

## Claude Desktop

Met `roonsage-mcp` kan Claude je bibliotheek doorzoeken, een lijst samenstellen en afspelen, Roon-zones bedienen, playlists bewaren en je luistergeschiedenis lezen. Bouw het op de Mac waarop RoonSage draait:

```bash
cd native/RoonSage && swift build -c release --product roonsage-mcp
```

Zet het daarna in `~/Library/Application Support/Claude/claude_desktop_config.json`, met het volledige pad naar jouw kopie:

```json
{
  "mcpServers": {
    "roonsage": { "command": "/volledig/pad/naar/native/RoonSage/.build/release/roonsage-mcp" }
  }
}
```

Het maakt zelf verbinding met Roon en verschijnt daar dus als aparte extensie, die je één keer aanzet.

---

## Hoe het in elkaar zit

Eén Swift-codebase en één proces met twee poorten: **5767** voor de pagina, de `/api/*`-adressen en audio, en **5766** voor de analyzer. De pagina is gewone JavaScript zonder bouwstap. De gegevens staan in SQLite.

| Map in `native/` | Wat |
|---|---|
| `RoonProtocol` | Vindt een Roon Core en praat ermee |
| `RoonSage/Sources/RoonSageCore` | Bibliotheek, mixen, smaak, planning, Plex en de API |
| `RoonSage/Sources/AnalyzerCore`, `AudioAnalysis` | Leest en meet de muziek |
| `RoonSage/Sources/CLAPEngine` | Het klankmodel: Core ML op een Mac, ONNX Runtime op Linux |
| `RoonSage/Sources/RoonSageWebApp` | De webpagina |
| `RoonSage/Sources/RoonSageAnalyzerApp`, `RoonSageServer` | De Mac-app en de Linux-server |
| `RoonSage/Sources/RoonSageAnalyzer`, `RoonSageMCP` | Het opdrachtregelprogramma en de server voor Claude Desktop |
| `webtests` | Browsertests, en de foto's op deze pagina |
| `iosapp` | Een oudere iOS-app. De webpagina is nieuwer en kan meer |

Het opdrachtregelprogramma `roonsage-analyzer` doet de analyse zonder de app; start het zonder iets erachter om de opdrachten te zien. Alle adressen staan in de [API-documentatie](docs/API.md) (Engels).

---

## Ontwikkelen

Je hebt Xcode nodig, en Node voor de browsertests. Start elke regel vanuit de hoofdmap van de repository.

```bash
# Swift-tests
(cd native/RoonProtocol && swift test)
(cd native/RoonSage && ROONSAGE_CLAP_CPU_ONLY=1 swift test)

# Browsertests, met een verzonnen bibliotheek
(cd native/webtests && npm ci && npx playwright install chromium && npm test)

# Alle controles, op een schone kopie van de laatste commit
native/scripts/check-local.sh HEAD --no-report
```

GitHub draait bij elke pull request de tests, lint en een releasebuild. Een tag `analyzer-vX.Y.Z` publiceert de Mac-app, het opdrachtregelprogramma en de Docker-image.

Meer: [meewerken](CONTRIBUTING.md) · [ondertekenen](native/SIGNING.md) · [changelog](CHANGELOG.md) (Engels)

---

## Licentie en dank

[MIT](LICENSE). De licenties van gebruikte software staan in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). RoonSage is een onafhankelijk project. Het is niet gemaakt, goedgekeurd of ondersteund door Roon Labs en er is geen verband mee. Roon is een handelsmerk van Roon Labs, LLC, hier alleen genoemd om aan te geven met welk product RoonSage samenwerkt.

Met dank aan [SUB/WAVE](https://github.com/perminder-klair/subwave) voor de ideeën achter de sterrenkaart, de luisterkamer en de DJ, [LAION CLAP](https://github.com/LAION-AI/CLAP) voor het klankmodel, [GRDB.swift](https://github.com/groue/GRDB.swift) voor de database, en [MusicBrainz](https://musicbrainz.org), [ListenBrainz](https://listenbrainz.org), [LRCLIB](https://lrclib.net), [Deezer](https://www.deezer.com), [Wikipedia](https://www.wikipedia.org), [TheAudioDB](https://www.theaudiodb.com), [Discogs](https://www.discogs.com), [Last.fm](https://www.last.fm) en [Genius](https://genius.com) voor feiten over muziek.
