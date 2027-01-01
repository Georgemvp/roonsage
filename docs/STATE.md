<!-- ═══ START HIER (kopieer dit als prompt voor een nieuwe sessie) ═══
Lees docs/STATE.md, docs/UNIFIED_ARCHITECTURE.md en docs/API.md. Doel: RoonSage
v3.4+ is de unified native Swift-muziekserver, audio-analyzer en gebundelde
EN/NL ES6-webapp (`RoonSage Analyzer.app`) met expliciete keuze tussen
`Roon only` en `Plex + Roon`.

Werk incrementeel: bewerken →
cd native/RoonSage && swift build -Xswiftc -strict-concurrency=complete &&
swift test && swift build -c release --product RoonSageAnalyzerApp &&
./native/scripts/check-localization.sh --strict → browsertests
(`native/webtests`, zie Facts) → commit → push + tag (analyzer-vX.Y.Z) alleen op
verzoek → STATE.md bijwerken.

Die strict-concurrency-vlag is niet optioneel: zonder hem brak CI eerder
terwijl het lokaal bouwde.
═══════════════════════════════════════════════════════════════════ -->

## Goal
Eén snelle, stabiele native Swift-muziekserver en audio-analyzer (`RoonSage
Analyzer.app` op `:5766`/`:5767`/`:5765`) met Roon-only én optionele
Plex-ondersteuning (`LibraryMode`), CLAP-embeddings, Taste v2, geplande mixen
en een gebundelde EN+NL ES6-webapp.

## Now
**2027-01-01: derde, diepere audit op branch `feat/audit-4` (bovenop `feat/audit-3` = PR #67, zelfde worktree `~/roonsage-audit3`), versie 3.25.0 / iOS 1.10.0 / Android 1.1.0. "Doe nogmaals een diepere een audit van Roonsage … een leek moet dit kunnen gebruiken" (Casper).** Gepusht met concept-PR #68 (basis `feat/audit-3`), GitHub-controles groen op `887987d`. 3.25.0 draait op de mini, iOS 1.10.0 (build 1342) staat in TestFlight.
- **Gewone iPhone-app beter dan de webversie** ("deze moet dus beter worden dan de webapp van ios omdat hij native is", Casper): mixen maken werkte in de gewone app nooit, want `URLSession` `bytes.lines` slaat lege regels over en daarop knipte `UnifiedServerClient` zijn berichten. Nu `SSEParser` en `RoonSageCore/MixStudio.swift` (voortgang, herstel via `/api/mix/status`); schermen in `RoonSageUI/Mixes/`.
- Op de iPhone van Casper staat MacStatus onder `com.roonsage.ios`. RoonSage heet daarom `com.roonsage.app` (app-groep `group.com.roonsage.app`) en komt ernaast. Nooit iets met `com.roonsage.ios` installeren.
- Server: `bodyGate` beslist vóór het lezen van een verzoek, koppelcode, `CallerStanding`, `openOrRecover`, `listenProblem`, standaardmap voor playlists.
- Snelheid: migratie `v66_covering_indexes`, `TrackFacts`, AI-vraag start samen met het laden.
- Webpagina: teksten in `js/lang/en.js` en `js/lang/nl.js`, `css/flow.css`, nieuwe beginnersgids. Mac-gids: vier stappen, haalt het geluidsmodel zelf op.
- Geluidsmodel en analysetijd (Casper: "volgens mij kost dat eerder een aantal dagen … ergens duidelijk staan met een duidelijke download knop en automatische import"): los te downloaden (720 MB), knop bovenaan het Overzicht van de Mac-app, in de webgids, bij Zoeken en op de Analyzer-pagina; komt het model halverwege een ronde, dan begint die ronde opnieuw mét model (`restartWalkWithCLAP`). De resterende tijd telt nu de hele muziekmap (`LibraryWalker.remaining`). Gemeten op de mini: 1.500-2.000 nummers per uur op zijn best, beste dag 15.895, dus ongeveer een dag per 10.000.
- Tests en de plaatjesmaker gebruiken een tijdelijke gegevensmap (`PlatformPaths.testRoot`). Vóór die reparatie heeft een test `v66` op de echte bibliotheek gezet: alleen drie extra indexen en een smallere FTS-trigger; 3.24.0 draait er gewoon mee.
- UNVERIFIED: Linux-server, Docker-image en Android zijn hier niet te bouwen; alleen CI kan dat nagaan.

**2027-01-01: tweede volledige audit op branch `feat/audit-3` in de worktree `~/roonsage-audit3` (gepusht, concept-PR). "Nee merg die vorige en doe dit nu weer" (Casper): PR #65 is samengevoegd; PR #66 (`feat/audit-2`) is van de Gemini-sessie in `~/roonsage` en zit ook in deze branch.**
- Beveiliging: `ClientOrigin` (wie zit er achter een proxy), oplopende wachttijd bij foute toegangscodes, Linux-limieten gelijk aan de Mac, `ROONSAGE_SHARE_TOKEN` minstens 16 tekens, koppellink in het Docker-log (`FirstRunPairing`).
- Mixen zonder AI komen uit de bibliotheek met `ai: false` en `note`; maandlimiet via `/api/ai/budget` en Instellingen.
- Mobiel: Android- en iOS-schil met origin-beleid en bediening in de juiste zone; winkelstappen in `docs/MOBILE_RELEASE.md`.
- Onderhoud: `docs/COMMANDS.md` is de enige lijst met controles; bugformulier `.github/ISSUE_TEMPLATE/bug_report.yml`.
- Voortgang van een mix (2027-01-01, Casper: "dit moet verder omhoog staan … meer uitleg wat hij precies doet en hoelang het ongeveer gaat duren"): kaart direct onder de wens, vijf uitgelegde stappen, tijd uit `runs.jsonl`. `MixProgress.swift` en `GET /api/mix/status` halen een mix terug als de telefoon de verbinding verliest. Nog niet op de mini uitgerold.
- UNVERIFIED: Android-code en Linux-code zijn hier niet gebouwd (alleen in CI te controleren).

**2027-01-01: Volledige audit + Wave 1, Wave 2 en Wave 3 afgerond op branch `feat/audit-wave1` (lokaal gecommit, niet gepusht).**
- **Wave 1 (`47c7b16`):** `roonsage_session` cookie (media-auth fix), `HostHeader.isLocal` publieke IP-blokkade, HTTP-smuggling guards, `LogisticRegression.fit` churn-fix, `embeddingsSignature()`, `FeatureStore` PRAGMA's/`COALESCE`-fix, `TasteModelV2` likes/dislikes, 4-staps WebApp setup-assistent, GPU `scaleX/Y` animaties, `sw.js`, `sync-release-notes.sh`/`sync-version.sh`, What's New & privacy-geschoonde Bug Reporter, `ARCHITECTURE.md`/`GEMINI.md`/`AGENTS.md`.
- **Wave 2:** `URLSafety` (SSRF + dir containment) in `NotificationService`, `LLMClient`, `POST /api/config`; `ROONSAGE_TRUSTED_PROXIES`, opt-in `ROONSAGE_REQUIRE_LOOPBACK_TOKEN`, eenmalige QR pairing tickets (`POST /api/auth/pair-ticket` + `/api/auth/redeem`); `RoonM3U8Exporter` newline-sanitization; `UpdateInstaller` HTTPS + SHA-256; `APPLE_TEAM_ID` secret fallback; `THIRD_PARTY_NOTICES.md`. DB/geheugen: `v65_performance_indexes`, SQL-level `/api/filter/preview` & `/api/dj/live`, FTS5 album/artist search, 0-MB `DiscoveryCornerEngine` via `embeddingsForTracks()`, zero-copy `rankByVector`, `FeatureStore` single-query `json_group_array` + partial indexes, `FilePrefetch` eigen I/O-queue, Linux gzip, macOS `HTTPServer` keep-alive, idle CLAP unload bij kritieke geheugendruk. AI: parallel `SmartMixGenerator`, 320-kandidaten shortlist, `MixKnowledgeCache` per `pool.path`, Anthropic prompt caching, `DJHost.prefetch`, multi-prototype `RadioEngine`, `TasteModelV2.daypartBonuses`. UX: 5-staps Mac `OnboardingWizardView`, eenmalige login-QR in `DevicesNetworkView`, `GET /api/geocode` stad-zoeker in Instellingen, lazy-loaded WebApp tabs, veilige maskable PWA-iconen.
- **Wave 3:** gedeelde `js/native-bridge.js` (`window.RoonSageNative`), `#pair=` ticket-inwisseling en LAN↔Tailscale fallback in `js/api.js`; opt-in `webapp` WKWebView-shell (`WebAppBridgeView.swift`) + EN/NL widget/intent-lokalisatie in `native/iosapp/`; complete Kotlin/Gradle Android-app in `native/android/` (NSD, `EncryptedSharedPreferences`, Media3, widget, EN/NL strings, unit tests) + `.github/workflows/release-android.yml`.

**2026-12-31: "ga daarna na hoe met deze verrijking de ai mixes beter gemaakt kunnen worden? En er automatische slimme playlists gemaakt kunnen worden op basis van dag en context" (Casper) — op branch `fix/artist-names`, samen met de reparatie van de artiestnamen.**
- Live op de mini als 3.22.1; Smart-AI Mixes staat aan (dagelijks 6 uur, schema `dagmix`). Naar `main` via een pull request van `fix/artist-names` (akkoord Casper: "Ja doe alles en zet aan").
- 35 afgeknipte namen ("ac", "simon", …) zijn uit de verrijking gehaald; de achtergrondtaak haalt ze opnieuw op. Back-up: `~/Library/Application Support/RoonSage/backups/library-voor-artiestnamen-20261231.db`.
- `Curator/MixKnowledge.swift`: mixen wegen songtekstthema's, verwante artiesten en albumstijl mee; het verhaal krijgt gecontroleerde feiten. Thema's die in meer dan 30% van de teksten staan tellen niet mee.
- Smart-AI Mixes (`DayMix`, veld `day_mix`, `POST /api/today/playlist`): elke dag een aanleiding uit de bibliotheek. Op de echte bibliotheek had elke dag van 2027 er een.

**2026-12-31: "ik wil graag een view zien waarbij ik per artiest, nummer of album kan inzien wat er binnen is gehaald qua verrijking" (Casper) — pagina Verrijking (`#verrijking`), samengevoegd met `main` als `5ff5028` (PR #63).**
- Server: `Editorial/EnrichmentBrowser.swift` (lijst en details) en `Server/Routes+Enrichment.swift` (`/api/enrichment/items`, `GET`/`POST /api/enrichment/item`). Pagina: `js/enrichment.js`, `css/enrichment.css`. Ook te openen vanuit het nummermenu, de artiestpagina en Instellingen.
- Per bron: gevonden, niets gevonden (wel gevraagd) of nog niet opgehaald. De lijst van de hele bibliotheek blijft 2 minuten in het geheugen.

**2026-12-31: "Maak de mobiele webversie beter" (Casper) — als 3.20.0 live op de mini; samengevoegd met `main` (PR #62). Na een snelle veeg slikte de browser de volgende tik in; opgelost met `touchmove` in `wireSwipes`. Vegen is alleen met nagebootste aanrakingen getest, nog niet op een echte telefoon.**
- Spelerbalk met volgende-knop en vegen (`wireSwipes` in `js/roon.js`), plek per pagina onthouden (`places` in `js/app.js`), sluiten van de luisterkamer gaat terug naar de pagina eronder (`leave` in `js/nowplaying.js`), bovenbalk schuift weg (`tucked`), thema in het menu Meer.
- Liggende telefoon krijgt de telefoonpagina: elke telefoonregel heeft nu `(max-width: 820px), (max-height: 500px) and (hover: none)`; in JS is dat `isPhone()` uit `js/ui.js`. Nieuwe telefoonregels moeten dezelfde vraag stellen.
- Vijf nieuwe browsertests; `check-local.sh` groen op `abcfa1d`.

**2026-12-30: "Fix alles!" (Casper) — alles uit de audit van RoonSage in analyzer 3.19.1, samengevoegd met `main` als `1082d8a` (PR #59).**
- Zes reparaties (`6e0cd77`): een nieuwere wachtrij stopt de oudere per zone, mislukt afspelen meldt een fout (`502`), DJ-feiten, controle op het verhaal van Jouw Jaar, cijfers in eigen tijd in plaats van UTC, rechten van gasten op het thuisnetwerk.
- Webapp (`521922d`): live bijwerken via `/api/events?only=now` (`js/live.js`), koppelscherm (`js/pair.js`), servertekst in de taal van de pagina (`ServerText.swift`), rustiger spelerbalk, Klank-AI-beginscherm, snellere artiest- en jaarpagina's, sterrenkaart klaargezet bij de start.
- `style.css` is gesplitst in `css/base.css` plus één bestand per scherm.
- Live op de mini en openbaar uitgebracht als `analyzer-v3.19.1`.

**2026-12-30: "Update de Readme helemaal, zet er ook nieuwe foto's bij" (Casper) — via een pull request van `docs/readme-3.19.1` naar `main`.**
- Daarna helemaal opnieuw geschreven op basis van de code ("Schrijf hem helemaal opnieuw op basis van een audit van de code"): fout waren o.a. aanvullen van mixen, Roon-knoppen, albums, smaaksignalen, controle van de DJ, Docker-stappen en wat er naar buiten gaat.
- `README.md` en `README.nl.md` nieuw, 15 foto's van de webpagina en 6 van de Mac-app, met verzonnen bibliotheek (`native/webtests/demo.mjs`).
- Meegenomen: songtekst opent bij de gezongen regel (`loadLyrics` in `js/nowplaying.js`), nog niet uitgerold op de mini; echte tellingen en tijdstippen uit `fixtures.json` gehaald.

**2026-12-30: "Fix alles" (Casper) — `SETUP.md` opnieuw geschreven op basis van de code, `native/ROADMAP.md` weg (staat in git), `CONTRIBUTING.md`, `SECURITY.md` en `docs/DOCKER.md` bijgewerkt via `docs/setup-guide`. Daarna 3.19.2 op de mini voor de songtekstreparatie, zonder openbare release.**

## Next
0. Casper installeert iOS 1.10.0 via TestFlight; zijn bevindingen op een echte iPhone verwerken. Daarna PR #67 en #68 samenvoegen (alleen na zijn akkoord).
0. De Docker-, Android- en iOS-controles van de concept-PR van `feat/audit-3` nalopen. De Docker-rooktest faalde op #66 omdat ffmpeg als uid 10001 niet in de tijdelijke map mocht schrijven; `native/scripts/smoke-docker.sh` gebruikt nu de eigen uid.
**Navidrome-audit 2026-12-29:** kandidaten en afgewezen ideeën staan in `docs/NAVIDROME_AUDIT.md`; de eerste is een OpenSubsonic-API. Navidrome is GPL-3.0: geen code overnemen zolang RoonSage MIT is.

**Audit 2026-12-29, wat nog open staat:**
- Mixtijd: Flash schrijft ~10-16k tokens (vooral denkwerk), het antwoord zelf ~2,4k. `mistral-small-latest` denkt niet: ~30 s per keuze. Keuze van model is aan Casper.
- `analyzer.db` opgeruimd (2026-12-29, akkoord Casper): 6.431 rijen van verdwenen bestanden weg, 78.588 over. De overige rijen zonder bestand blijven staan, want de bibliotheek gebruikt ze nog via `match_key`; previews horen er ook. Back-up: `/Volumes/8tbDrive/Extra's/Backups/mac-mini-20261229/RoonSageAnalyzer/backups/analyzer-voor-opruimen-20261229.db`.
- B. `Scanning music folder` komt in het Engels van de server; CI op PR #58 rood (oorzaak UNVERIFIED).

0. **AudioMuse-pariteit (gevraagd door Casper, 2026-12-10)** — eigen implementaties,
   géén AudioMuse-code of DCLAP-gewichten (AGPL-3.0; RoonSage is MIT). Volgorde:
   a. Energie zoals AudioMuse v3.4.0 — PR #15 (tempo/toonsoort waren al goed).
   b. Luister mee / zoeken op opname via CLAP — PR #16 (op toestel testen).
   c. Album maken (samenhangend album van 10-12 nummers uit thema of startnummers).
   d. Concept-gewichten + zoeken op voorbeeldnummer (DCLAP-idee, met eigen CLAP).
   e. Songteksten zoeken op betekenis (`gte-multilingual-base`, Apache-2.0, → Core ML).
   f. Smart Fade (beat-gesynchroniseerde overgangen; alleen lokaal afspelen).
   g. Hyperbolic Explorer + Path.
1. **Plex koppelen op een echt toestel** en de standalone-modus end-to-end doorlopen.
   Zonder die stap staat alles hierboven op aannames.
2. Duplicaten op de mini bevestigen als opgeruimd (zie hierboven).
3. Uit de audit, punt A: zichtbare Instellingen-knop, schermtitel niet afkappen,
   "Mood"-chips tonen genres, palet-kopjes lokaliseren.
4. Uit de audit, punt B: artiest- en album-radio via `/nearest` op de artiest/album-
   ratingKey; wachtrij-top-up via `/nearest` op de laatst gespeelde track.
5. Uit de audit, punt C: crossfade, equalizer, CarPlay.
6. Uit de audit, punt D: historie/feedback/playlists lokaal op de client (nu leven
   die alleen op de mini — zonder dat vergeet een standalone toestel alles).
7. Fase 4b (artwork/offline/transcode volledig van Plex) en fase 5 (share-server van
   vereiste naar uitbreiding).

## Constraints
- "1 wil ik en deze moet dus beter worden dan de webapp van ios omdat hij native is" — RoonSage naast MacStatus op de iPhone, met een eigen app-ID (user, 2027-01-01)
- "Ik zit nu niet op mijn Mac, maar op de iPhone dus kan niet bij xcode" (user, 2027-01-01)
- "Ik wil de music control wel op de now playing screen houden" (user, 2026-12-30)
- "Geen Apple TV / tvOS (scope is strikt macOS 14+ en iOS 17+)" (user, 2026-08-23)
- "Alle UI-teksten/labels zijn in het Nederlands, code/symbolen/commentaren/APIs in het Engels" (user, 2026-08-23)
- "Geen AppKit in gedeelde modules (RoonSageCore, RoonSageUI, AudioAnalysis, AnalyzerCore); houd RoonProtocol en RoonSageCore platform-onafhankelijk" (user, 2026-08-23)
- "Zelfs als Roon wegvalt moet alles gewoon werken. Roon control is dan iets ernaast" — Roon is uitvoer, geen catalogus. Niets mag een werkende Roon-verbinding vereisen om de bibliotheek te tonen (user, 2026-08-23)
- "als je de ios client start, moet je de eerste keer worden gevraagd in te loggen op plex en dan moet de app werkende zijn. En daar waar je de analyzer voor nodig hebt, de roonprotocl etc krijg je een melding om te verbinden met de anlayzer" + "En de analyzer is dus optioneel" — Plex-first opstart; de app moet volledig bruikbaar zijn met ALLEEN een Plex-koppeling, en analyzer-afhankelijke functies tonen een verbind-melding in plaats van de app te blokkeren (user, 2026-08-23)
- "De Ios client van RoonSage is sloom en buggy. De app moet veel simpeler en sneller" (user, 2026-12-11)
- "Ik wil echt toe naar een snelle plexamp/symphonica app want de roonsage app op ios is te sloom en te bugged" (user, 2026-08-23)
- "Behalve lord of the rings trilogie, die moeten in hdr etc blijven" — FileFlows op /Volumes/8tbDrive: LOTR nooit aanraken (user, 2026-07-29)
- "Test alle functies in RoonSage iOS, gebruik enkel max mini als zone" (user, 2026-07-22)
- "Ik vind het niet erg als het dagen duurt … zoals bij audiomuse" — analysekwaliteit gaat vóór analyseduur (user, 2026-07-13)
- "maak gebruik van een external drive" — zwaar datasetwerk op /Volumes/Elements (user, 2026-07-08)
- Commit + push + tag per geverifieerde batch, alle drie de namespaces (user, 2026-07-06)
- NIET tests verzwakken om ze groen te krijgen (hard stop)
- ~~Nooit de client-app op de mini deployen — alleen de analyzer~~ VERVALLEN: "wil ik laten vervallen" (user, 2026-12-10) — de gebruiker installeert beide apps op de mini
- CLAPEngine mag NOOIT een dependency van RoonSageCore/RoonSageUI worden: dat blaast elke client weer op met ~746 MB

## Decisions
- DECISION: `UpdateInstaller.swift` (ongebruikt) en het oude `bug_report.md` verwijderd; `feat/audit-3` gepusht met een concept-PR (user: "Ja doe alles", 2027-01-01).
- DECISION: de dagelijkse playlist met een aanleiding van vandaag heet "Smart-AI Mixes", in beide talen (user: "Deze laatste functie wil ik smart-ai mixes noemen", 2026-12-31).
- DECISION: `TrackIdentity.actName` (vaste lijst van bandnamen) is voor opzoeken en tonen, `primaryArtist` blijft voor `match_key` — een andere `match_key` verliest de koppeling met de analyse (2026-12-31).
- DECISION: 3 extra optionele verrijkingsbronnen toegevoegd — Deezer (gratis, geen API-sleutel; vervangt Last.fm Pro voor fans & verwante artiesten), TheAudioDB (gratis met publieke sleutel `"123"` of eigen sleutel voor NL/EN-bio, albumbeschrijving, stijl/sfeer/label) en Genius (optionele gratis token voor nummer-verhalen, schrijvers/producers en samples), allemaal per bron schakelbaar (user: "Ja", 2026-12-29).
- DECISION: elke AI-functie (`mix`, `host`, `prompt`, `album`, `discovery`, `chat`) heeft een eigen aan/uit-schakelaar (harde kostenblokkade in `LLMClient`) plus optionele provider- en modeloverride met uitleg in Instellingen (user: "Voor alles ja en ik wil ook ergens toggles zodat je optioneel de functies aan en uit kan zetten en niet onbewust api kostern krijgt", 2026-12-29).
- DECISION: alle verrijking (MusicBrainz, Discogs, Last.fm, Wikipedia `dj_%`) mag desgewenst naar een eigen `enrichment.db`-locatie in Instellingen met automatische, verliesvrije heen-en-terug migratie (user: "ja beide", 2026-12-29).
- DECISION: bibliotheekverrijking ondersteunt nu ook hele-bibliotheekbereik (`all`, geen 120-rijen limiet) en onbeperkte bewaartermijn (`ttlDays = 0`), met live voortgang in `/api/enrichment/status` en de instellingenpagina; Last.fm is gelabeld als `Last.fm (Pro)` omdat een API-key nu een betaald abonnement vereist (user, 2026-12-29).
- DECISION: bibliotheekverrijking (Wikipedia, MusicBrainz, Discogs, Last.fm) is volledig optioneel en per bron + modus (`off` / `onDemand` / `background`) kiesbaar door de gebruiker; de opgeslagen feiten werken ook in `Facts`-modus zonder AI (user: "Ik heb ruimte zat op de hdd, maar ik wil voor gebruikers dat ze hier zelf een optie kunnen selecteren wat ze willen", 2026-12-29).
- DECISION: de AI DJ-host (`Warm`/`Expert`/`Night`) mag naast bibliotheekfeiten ook gecachete Wikipedia-samenvattingen (nummer, album, artiest) en lokaal label/genres gebruiken voor een inhoudelijk miniverhaal van 2–3 zinnen; elk getal blijft hard gecontroleerd (user: "Ik wil de Ai Dj-host inhoudelijker hebben. Het is super leuk om allemaal feiten over artietsen en nummers en albums te horen", 2026-12-29).
- DECISION: een Plex-nummer zonder analyse krijgt de sleutel van het bestand (`tracks.match_key`), geen kopie van de analyse — zelfde aanpak als `reconcileFeatureMatches`, en Roon gebruikt ook de naam uit het bestand (2026-12-28).
- DECISION: mixvolgorde weegt passing met factor 0,6 tegen energie 2,0 — op 55 echte mixen ging de passing van 1,5 naar 2,2 van 5 zonder de energieboog te schaden (2026-12-28).
- DECISION: een AI-zin van de DJ met een getal of naam buiten de feiten wordt vervangen door de feitzin (voorstel "alleen gecontroleerde feiten", user: "Doe echt alles", 2026-12-27).
- DECISION: namen komen alleen uit de tags die een naam bevatten (ARTIST, ALBUMARTIST, ALBUM, TITLE), nooit uit een veld dat ARTIST of ALBUM alleen in zijn naam heeft — een Deezer-nummer werd zo de artiest (2026-12-25).
- DECISION: "Thuisnetwerk vertrouwen" uit bij nieuwe installaties, aan bij bestaande (`TrustedNetwork.settleDefault`) — een nieuwe gebruiker keurt zijn apparaten zelf goed (user: "doe alles", 2026-12-24).
- DECISION: geen openbare dataset meer, wel het CLAP-model als eigen release — verspreidingsrecht van de metadata is niet nagegaan, het model is Apache-2.0 (user: "doe alles", 2026-12-24).
- DECISION: LICENSE op naam van Casper Jansen (user: "Roonsage is van mijn niet van Eric Wilson", 2026-12-24). De oude Docker-webapp met alles eromheen is uit de repo (user: "haal de oude webapp eruit en de rest allemaal", 2026-12-25); laatste versie in git: `949c324`.
- DECISION: kalibratie leeft in MediaSage, de analyzer past alleen toe (dot product per rij) — trainen vraagt
  Plex-moods en Essentia, die de analyzer niet heeft; toepassen kost geen model en geen geheugen.
- **BESLIST 2026-08-23 (user: "Ja"):** Alchemy, Song Paths en Sonic DNA blijven → CLAPEngine blijft, de analyzer krimpt tot batchjob i.p.v. server, en vergelijkbaar/radio delegeert naar Plex. Plan: `native/docs/PLEX_MIGRATION.md`. Getoetst: Plex' `/nearest` geeft HTTP 200 vanuit een gewone client (99,94% van de tracks geanalyseerd), maar levert géén BPM/toonsoort/loudness en géén ruwe vectoren.
- Sonic-fit CLAP zit achter `SonicFitScoring`; alleen `ClapSonicFit` in de analyzer-app registreert. Client = provider nil = pre-sonische ordening (2026-08-23).

## Facts
- iOS naar TestFlight: `gh workflow run release-ios.yml --ref <branch> -f version=X.Y.Z -f runner=macos-26 -f upload=true` (`upload=false` is een proef met ondertekening). App-ID `com.roonsage.app`, door Casper aangemaakt; een nieuwe upload vraagt zijn akkoord.
- test/build: `cd native/RoonSage && swift build && swift test`; release: `swift build -c release --product RoonSageAnalyzerApp`; lint: `swiftlint lint --config .swiftlint.yml`
- `xcode-select` wijst naar de CLT: zet `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` voor `swift test` (anders "unable to resolve module dependency: 'XCTest'") en voor swiftlint (anders mist `sourcekitdInProc`).
- iOS: `cd native/iosapp && xcodegen generate`, dan `xcodebuild -project RoonSageiOS.xcodeproj -scheme RoonSageiOS -sdk iphonesimulator -derivedDataPath build/dd build`
- Tag-namespaces: app `vX.Y.Z` · iOS `ios-vX.Y.Z` · analyzer `analyzer-vX.Y.Z`. Laatst getagd: v1.10.301 / ios-v1.7.266 / analyzer-v3.19.1 (ook op GitHub uitgebracht).
- Analyzer uitrollen op de mini: `native/scripts/deploy-analyzer-local.sh <versie>` (bouwt, tekent met Developer ID, zet de oude terug als de nieuwe niet antwoordt). Een tag levert een DMG, geen uitrol.
- Alle controles in één keer: `native/scripts/check-local.sh HEAD --no-report` (schone kopie van een commit, ~3 min).
- MusicBrainz antwoordt vaak 503 met `Retry-After: 1` als het druk is; dat is geen storing (`BusyRetry` in `AudioAnalysis/ProviderGate.swift`).
- GUI-verificatie: `~/bin/rs-sim` (iOS-simulator) en `~/bin/macui` (analyzer-app). Volledige route in het archief onder ## Facts.
- Metingen 2026-08-23: 85.948 regels eigen Swift / 454 bestanden · 82 views · 50 migraties · 17 externe API's · 1 dependency (GRDB) · 1074 tests.
- Browsertests: `cd native/webtests && npm ci && npx playwright install chromium && npm test`; een al aanwezige browser met `CHROMIUM=<pad>`. `PROXY=http://127.0.0.1:5767 PORT=4174 node server.mjs` toont de lokale pagina met echte gegevens, alleen lezen. `fixtures.json` bevat verzonnen namen: nooit echte antwoorden vastleggen.
- README-foto's: `native/scripts/readme-screenshots.sh <versie>` (met `CHROMIUM=<pad>` voor een browser die er al is); `DEMO=1 node server.mjs` toont de verzonnen bibliotheek.
- CSS: een regel hoort in het bestand van zijn scherm; gebruiken meer schermen hem, dan in `css/base.css`. Dat wordt eerst geladen, `themes.css` als laatste.

## Done
- 3.25.0 op de mini (2027-01-01) — RESULT: `deploy-analyzer-local.sh` -> "analyzer 3.24.0 → 3.25.0, both servers answer"; webpagina via Tailscale 200. Vorige app: `.bak-3.24.0-20270101101855`.
- iOS 1.10.0 (build 1342) naar TestFlight geüpload (2027-01-01) — RESULT: run 53114510550, "Upload succeeded". Nog niet op een echte iPhone geprobeerd.
- Gewone iPhone-app op beeld getest (2027-01-01) — RESULT: `native/scripts/ui-verify.sh` tegen de verzonnen server: 9 tests, 0 fouten, met een mix van wens tot resultaat. Proefbouw met ondertekening op GitHub (run 53110473000) geslaagd.
- Audit 4 op `feat/audit-4` (2027-01-01) — RESULT: `swift test` 1667 uitgevoerd, 10 overgeslagen, 0 fouten; browsertests 73/73.
- Audit 3 op `feat/audit-3` (2027-01-01) — RESULT: `swift test` 1590 uitgevoerd, 10 overgeslagen, 0 fouten; browsertests 47/47; strikte release-build, iOS-simulatorbuild en swiftlint exit 0.
- Audit Waves 1–3 on `feat/audit-wave1` (2027-01-01) — RESULT: `node --check` OK; `sync-release-notes.sh` 12 entries; `check-localization.sh --strict` 0 missing/1671 keys, 0 orphaned; `RoonProtocol` 12/12; `RoonSage` 1523 executed, 10 skipped, 0 failures; `RoonSageAnalyzerApp` release build (`-strict-concurrency=complete`) complete (exit 0); `RoonSageiOS` simulator `xcodebuild` `BUILD SUCCEEDED`; Playwright `webtests` 24/24 pass, 0 fail. Android Gradle build niet uitgevoerd (geen Android SDK op deze Mac).
- Release `analyzer-v3.19.1` (2026-12-30) — RESULT: CI op PR #59 en `main` groen (ook de browsertests), controlegetallen van DMG en CLI kloppen, app getekend met Developer ID, Docker-image `3.19.1` en `latest` voor amd64 en arm64. De browsertests draaien op `ubuntu-24.04`: Playwright 1.59 kent Ubuntu 26.04 niet.
- Audit in 3.19.1 uitgerold (2026-12-30) — RESULT: `check-local.sh` groen op `b7d67f4` (1480 tests, 10 overgeslagen, 0 fouten; 11 browsertests), CSS-splitsing gelijk op 350.430 elementen, live: sterrenkaart 0,11 s kort na herstart (was 3,9 s), Jouw Jaar 0,20 s en daarna 0,001 s, artiestpagina 0,28 s en daarna 0,002 s, sferen met 32 verschillende hoezen, diagnostiek `healthy`. Vorige app: `.bak-3.19.0-20261230161353`.
- Geschiedenis van 3.6.0 t/m 3.19.0 — RESULT: staat volledig in `docs/STATE-archief-2026-12-30.md`.

## Open items
- Apple weigert vanaf april 2027 uploads die niet met de iOS 27 SDK (Xcode 27) zijn gebouwd: `release-ios.yml` moet dan op een GitHub-machine met Xcode 27 draaien (waarschuwing bij de upload van 2027-01-01).
- Vaste Nederlandse teksten in de gewone app (niet vertaald in de Engelse versie): `SonicFingerprintView`, `TasteProfileView`, `TrackInfoSheet`, `SonicRadioView`, `SonicSearchView` (2027-01-01).
- `AutomaticMixesSection.kind(of:)` herkent een zelfgemaakte wekelijkse ontdekkingsmix niet, want `/api/schedules` stuurt geen soort mee; aanzetten maakt geen tweede aan (`MixScheduler` hergebruikt de bestaande) (2027-01-01).
- De simulator van `ui-verify.sh` is rechtstreeks gekoppeld met de echte Roon Core en heeft de echte bibliotheek: beelden uit `/tmp/roonsage-ui` nooit publiceren, en geen test op een Roon-zone laten afspelen (2027-01-01).
- UNVERIFIED: het herstarten van een lopende ronde zodra het geluidsmodel binnen is (`AnalyzerModel.restartWalkWithCLAP`) is gebouwd maar niet met een echte download doorlopen; er is geen test voor het app-doel (2027-01-01).
- Uit audit 4 niet gedaan: mDNS-aankondiging op Linux, iPhone-widget in de juiste zone bij de webversie, Android targetSdk 36, weigeren van een database die nieuwer is dan het programma (S17), adrescontrole op het moment van verbinden (S11), "Geavanceerd" op het AI-tabblad van Instellingen (2027-01-01).
- Keuzes voor Casper: sneller AI-model (`mistral-small-latest`, kost een paar cent om te vergelijken), GitHub-instellingen (branch protection, secret scanning), winkelaccounts en Android-sleutels (2027-01-01).
- `AlbumRecommender.swift:91` heeft nog geen terugval zonder AI, `RoonSageAnalyzer/main.swift:85` controleert de lengte van `ROONSAGE_SHARE_TOKEN` niet, en er is geen Gradle-wrapper (2027-01-01).
- Tailscale Serve is alleen met nagebootste headers getest: controleer na uitrol of de webpagina via `:5765` nog zonder code opent (2027-01-01).
- De openbare geschiedenis bevat in `1082d8a` nog de oude `fixtures.json` met echte tellingen (aantal nummers, keer gespeeld per dag, AI-kosten; geen namen of adressen). Alleen weg te halen door de geschiedenis te herschrijven; keuze aan Casper (2026-12-30).
- 3.19.1 met de hand proberen: play/pauze/volgende in een echte Roon-zone (er speelde niets tijdens de controle) en het koppelscherm op een telefoon die niet vertrouwd is; beide zijn alleen met tests gecontroleerd (2026-12-30).
- Klanksferen: de titels van Apple Intelligence zijn soms krom ("Zachte klanken zacht"); overweeg een controle op herhaalde woorden in `EditorialTranslator` (2026-12-30).
- `css/base.css` is nog 1.985 regels en er staan ~45 regels met `!important` in de CSS; ze hangen af van de toestand van de pagina, dus alleen per stuk weghalen (2026-12-30).
- `GET /api/artist/story` (on-device Apple Intelligence): bij de live test op *Coldplay* noemde het `@Generable`-portret `Radiohead` terwijl `cross_connections` alleen *Dire Straits/Yes/Mike + The Mechanics* en *Queen/Oasis/Robert Plant* bevatte; overweeg een optionele grounding-check op artiestnamen in `artistPortrait`/`yearStory` (2026-12-30).
- 11 `.m4a`-bestanden (o.a. America - Homecoming) bevatten FLAC: ze spelen goed, maar `MetadataReader` vindt geen artiest/titel ("empty track identity key"), dus staan ze na de controle weer op de probleemlijst. Oplossing: tags lezen naar inhoud in plaats van extensie, en deze reden vertalen in `analyzer.js`.
- FLAKE: `NotificationServiceTests.testRejectedDeliveryIsCountedNotSwallowed` — faalde één keer in de volledige suite, 3/3 groen geïsoleerd (2026-08-23)
- Feed: "Beste albums van de 2000's" en "Meer in pop/rock" ontbreken — er is geen generator voor (2026-08-23)
- Qobuz `playlist/get` geeft 503 → AI-radio-sync landt niet (sinds 2026-07-19)
- `dedup-migrate.sql` moet periodiek herdraaien tot de walker updatet i.p.v. dupliceert; `markAllForReanalysis` (FeatureStore.swift:428) maakt duplicaten
- SoulSync-nestelbug: verplaatsing gedaan, 86 GB opruimen nog niet (2026-07-18)
- Vijf tags zonder GitHub-release: v1.10.173/174/180/181/182 (2026-07-18)
- Sidecar-bloat: metadata.db 423 → 800 MB; `explicit` is NULL voor alle rijen (CSV-parsebug)
- SEC-M2: cleartext secrets over 5766/5767 — TLS of ZeroTier-only, architectuurbeslissing
- `searchTracks` conflateert hard-fail en leeg naar `resolveTrackID`
- Skip re-steer vangt alleen skips via de app-`next()`, niet Roon-zijdige
- `CLAPEmbeddingTests.testEmbeddingMatchesGolden` crasht onder geheugendruk (MPSGraph); env-vlag `ROONSAGE_CLAP_CPU_ONLY` is de workaround
- Tweede analyzer-autostart bestaat nog maar is onschadelijk; bron niet vastgesteld (2026-08-22)

## Failed attempts
- ATTEMPT 1 [L1] (2026-12-30, `:5765` hang): `LoopbackPortAlias` vervangen door `NWListener` met `requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: 5765)` → faalde live met `POSIXErrorCode(rawValue: 48): Address already in use` omdat Tailscale Serve `<tailscale-ip>:5765` vasthoudt (opgelost met non-blocking `kqueue`/`DispatchSource` `LoopbackPortAlias`).
- ATTEMPT 1 [L1] (2026-08-23, jaartallen): `COALESCE(excluded.year, year)` op de ON CONFLICT-tak van `replaceAlbumTracks` → loste het niet op; details in het archief.
