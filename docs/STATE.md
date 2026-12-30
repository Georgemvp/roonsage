<!-- ═══ START HIER (kopieer dit als prompt voor een nieuwe sessie) ═══
Lees docs/STATE.md, docs/UNIFIED_ARCHITECTURE.md en docs/API.md. Doel: RoonSage
v3.4+ is de unified native Swift-muziekserver, audio-analyzer en gebundelde
EN/NL ES6-webapp (`RoonSage Analyzer.app`) met expliciete keuze tussen
`Roon only` en `Plex + Roon`.

Werk incrementeel: bewerken →
cd native/RoonSage && swift build -Xswiftc -strict-concurrency=complete &&
swift test && swift build -c release --product RoonSageAnalyzerApp &&
./native/scripts/check-localization.sh --strict → commit → push + tag
(analyzer-vX.Y.Z) → STATE.md bijwerken.

Die strict-concurrency-vlag is niet optioneel: zonder hem brak CI eerder
terwijl het lokaal bouwde.
═══════════════════════════════════════════════════════════════════ -->

## Goal
Eén snelle, stabiele native Swift-muziekserver en audio-analyzer (`RoonSage
Analyzer.app` op `:5766`/`:5767`/`:5765`) met Roon-only én optionele
Plex-ondersteuning (`LibraryMode`), CLAP-embeddings, Taste v2, geplande mixen
en een gebundelde EN+NL ES6-webapp.

## Now
**2026-12-30: analyzer 3.18.0 live op de mini en gepusht naar `origin/feat/audit-upgrade-3.8` — volledige Apple Intelligence-integratie (on-device provider €0, achtergrond-vertaaltaak, gratis lokale songtekstvertaling, bibliotheek-kruisverbanden in DJ Host en achtergrond-songtekstthema's).**
- **Wijzigingen (`EditorialTranslator.swift`, `LyricThemeAnalyzer.swift` nieuw, `Schema.swift`, `OriginalYears.swift`, `LLMClient.swift`, `ModelCatalog.swift`, `LibraryEnrichment.swift`, `DJHost.swift`, `Routes+SoulSyncFeatures.swift`, `Routes+ListeningRoom.swift`, `Routes+RoonAndLibrary.swift`, `UnifiedAPIRouter.swift`, `AlbumRecommender.swift`, `SmartMixGenerator.swift`, `Routes+Mixes.swift`, `SonicRadioView.swift`, `AnalyzerModel.swift`, `settings.js`, `index.html`, `ListeningRoomTests.swift`):**
  1. **Achtergrond-vertaaltaak & live-prioriteit (`EditorialTranslator.swift`, `OriginalYears.swift`, `LibraryEnrichment.swift`):** `sanitizeTranslation` stript alleen gebalanceerde buitenste aanhalingstekens (fixt `“Yellow”`/`“Ventura Highway”`), live-prioriteitsgate (`beginInteractive`/`endInteractive`/`shouldYieldBackground`) pauzeert achtergrondwerk bij live verzoeken, en taak `dj-translate-backlog` vertaalt bestaande Engelse backlog (meest gedraaid eerst) op de achtergrond via Apple Intelligence (`allowCloudFallback: false`) in `dj_tr_nl`.
  2. **Apple Intelligence als €0-provider & lokale songtekstvertaling (`LLMClient.swift`, `ModelCatalog.swift`, `Routes+SoulSyncFeatures.swift`, `settings.js`):** nieuwe `LLMConfig.Provider.appleIntelligence` (`needsAPIKey: false`, `usesBaseURL: false`, `defaultModel: "on-device"`, `$0/$0`), `LLMConfig.isConfigured` doorgetrokken door alle call sites, `'Apple Intelligence'` gratis & zonder sleutel/URL in WebApp Instellingen (`?v=3.18.0`). `POST /api/lyrics/translate` vertaalt voortaan eerst lokaal met Apple Intelligence in blokken van 15 regels met persistente `editorial_cache` (`lyr_tr_<lang>`), met automatische LLM-fallback op oudere OS'en.
  3. **Bibliotheek-kruisverbanden in DJ Host (`LibraryEnrichment.swift`, `DJHost.swift`):** `DatabaseManager.libraryCrossConnections` zoekt andere artiesten in de eigen collectie met dezelfde opnamestudio (`song_enrichment`), producer (`genius_producers_json`) of mixer (`discogs_credits_json`) en toont ze als klikbare `In jouw collectie`-kaarten (`kind: "cross_link"`) + AI-DJ-notities.
  4. **Achtergrond songtekstthema's (`Schema.swift` `v64_lyric_themes`, `LyricThemeAnalyzer.swift`, `OriginalYears.swift`, `DJHost.swift`, `Routes+RoonAndLibrary.swift`, `Routes+ListeningRoom.swift`):** achtergrondtaak `lyric-themes` extraheert 2–4 NL-thema's, sfeer en 1-zins samenvatting uit `track_lyrics` (44.053 nummers) naar `track_lyric_themes` via Apple Intelligence, zichtbaar als `Tekstthema`-kaart in DJ Host, doorzoekbaar via `/api/library/search` en gerapporteerd in `/api/enrichment/status` (`lyric_themes_enriched`/`lyric_themes_total`).
- **Bewijs:** commit `fc9ddbe`; `swift build -Xswiftc -strict-concurrency=complete` groen (`BUILD_RC=0`), 7 testsuites (`ListeningRoomTests` + `UnifiedAPITests` + `EditorialClientTests` + `MaintenanceTests` + `AlbumEditionTests` + `AIGenerationHelpersTests` + `SoulSyncFeaturesTests`) **148 uitgevoerd, 1 overgeslagen (`testRealLibraryCopy`), 0 fouten** (incl. 4 nieuwe tests); SwiftLint **0 nieuwe violations** in alle 11 gewijzigde Swift-bestanden; `node --check settings.js` OK; `check-localization.sh --strict` 0/0/0/0 op 1.651 keys; `deploy-analyzer-local.sh 3.18.0` groen (`3.17.7 → 3.18.0`, backup `/Applications/RoonSage Analyzer.app.bak-3.17.7-20261230120406`); live `PRAGMA quick_check: ok`, `track_lyric_themes` aanwezig, 2 oude quote-rijen opgeschoond; live `:5766/health` (`clapReady: true`, `alerts: 0`), `:5767/health`, `:5765/api/livez` HTTP 200, `/api/config` `version: 3.18.0` + `"Apple Intelligence"` in `llm_providers`, `/api/models` `apple intelligence: $0/$0`, `/api/enrichment/status` `apple_intelligence_available: true`, `translations_nl: 49`, `lyric_themes_total: 44053`; live `/api/dj/host` toont klikbare `In jouw collectie`-kruisverbanden op *Coldplay — Yellow* (`Rockfield Studios` → Queen/Oasis/Robert Plant, gebalanceerde quotes `“Yellow”`) en *The National — I Should Live in Salt* (`Aaron Dessner` → Taylor Swift/Big Red Machine; `Craig Silvey` → Arcade Fire/Editors/Noel Gallagher's High Flying Birds); live `POST /api/lyrics/translate` geeft NL-vertaling met `source: "Apple Intelligence"`. Gepusht naar `origin/feat/audit-upgrade-3.8`.

**2026-12-30: analyzer 3.17.7 live op de mini — zero-overlap DJ Host-kaarten (max 8) en volledige Nederlandse vertaling via on-device Apple Intelligence (`72493b3`).**
- **Wijzigingen (`EditorialTranslator.swift` nieuw, `LibraryEnrichment.swift`, `DJHost.swift`, `Routes+ListeningRoom.swift`, `ListeningRoomTests.swift`):**
  1. **Apple Intelligence vertaler (`EditorialTranslator.swift`):** platform-safe `#if canImport(FoundationModels)` + `@available(macOS 26.0, iOS 26.0, *)` + `NaturalLanguage`-taaldetectie, deterministische 128-bit FNV-1a cache-sleutel in `editorial_cache` (`dj_tr_nl`, permanent, `source: "Apple Intelligence"`), in-flight dedup, validatie tegen refusals/truncatie en optionele LLM-fallback alleen op oudere OS'en (`allowCloudFallback: false` op de achtergrond). Pre-vertaling draait mee in `LibraryEnricher.enrichBatch` zodra taal op Nederlands staat.
  2. **Deterministische NL-vertaling voor gestructureerde velden (`LibraryEnrichment.swift`):** AudioDB-moods (45+ termen, bijv. `Good Natured → Gemoedelijk`, `Sad → Weemoedig`), Discogs-creditrollen (30+ rollen, bijv. `Mixed By → Mix`, `Engineer [Assistant] → Assistent-technicus`), landen/steden (`London → Londen`, `Europe → Europa`, `US → VS`, `UK & Europe → VK & Europa`), plus grammaticafix `"het debuutalbum (1e van N studioalbums)"` en Discogs/Genius credit-dedup (`album_credits`).
  3. **Zero-overlap DJ Host (`DJHost.swift`, `Routes+ListeningRoom.swift`):** max **1** kaart per verhaalhoek (`pickBestStory` op song/album/notes/artist), Discogs-notes gedropt bij overlap met album/opname, cross-card fact-pruning op `album`, `artist`, `lineup` (≥2 leden al in bio) en `release`, AI-intro overlap-demotie, cap **`8` kaarten**, cache-key `"v9"`. `/api/dj/host` gebruikt nu `SmartMixGenerator.playlistLanguage == "dutch"` als fallback wanneer `?lang=` ontbreekt; `/api/enrichment/status` meldt `apple_intelligence_available` en `translations_nl`.
- **Bewijs:** commit `72493b3`; `swift build -Xswiftc -strict-concurrency=complete` groen (`BUILD_RC=0`), `ListeningRoomTests` + `UnifiedAPITests` + `EditorialClientTests` + `MaintenanceTests` + `AlbumEditionTests` **93 uitgevoerd, 1 overgeslagen (`testRealLibraryCopy`), 0 fouten** (incl. 3 nieuwe tests + NL/EN-asserts op `Gemoedelijk`/`Good Natured` en `Londen`/`London`); SwiftLint **0 violations** in alle 4 gewijzigde bronbestanden (`EditorialTranslator.swift`, `LibraryEnrichment.swift`, `DJHost.swift`, `Routes+ListeningRoom.swift`); `deploy-analyzer-local.sh 3.17.7` groen (`3.17.6 → 3.17.7`, backup `/Applications/RoonSage Analyzer.app.bak-3.17.6-20261230114808`); live `:5766/health` (`clapReady: true`, `alerts: 0`), `:5767/health`, `:5765/api/livez` HTTP 200, `/api/config` `version: 3.17.7`, `/api/enrichment/status` `apple_intelligence_available: true`, `translations_nl: 7` (alle 7 met `source: "Apple Intelligence"` — 0 cloud-tokens verbruikt); live `/api/dj/host` op *America — Ventura Highway*, *Coldplay — Yellow*, *The National — I Should Live in Salt* en *Nirvana — Smells Like Teen Spirit* geven elk **8 zero-overlap NL-kaarten**; warm cache (`refresh=1`) **312 ms**. Niet gepusht.

**2026-12-30: analyzer 3.17.6 live op de mini en gepusht naar `origin/feat/audit-upgrade-3.8` — Wikipedia-guard hersteld, live cache opgeschoond (40 disambiguatie-missers + 2 kale Genius-URL's) en rijkere/leukere DJ Host-kaarten & AI-prompt.**
- **Wijzigingen (`DJHost.swift`, `LibraryEnrichment.swift`, `ExtraEnrichmentClients.swift`, `DiscogsClient.swift`, `ListeningRoomTests.swift`):**
  1. **Wikipedia-guard & cache-opschoning:** `DJHost.summaryLooksMusical` herschreven met woordgrenzen, Nederlandse samenstellingen, uitgesloten niet-muzikale `-band`-woorden en openingszin-disqualifiers (land/stad/gemeente/maand/spier/dier/religie/film/etc.), plus read-time check in `cachedWikiNote` en extra disambiguatie-suffixen (`zangeres`, `rapper`, `duo`, `DJs`). Live DB opgeschoond: **40 niet-muzikale `dj_*`-rijen verwijderd** (o.a. `america`, `air`, `asia`, `berlin`, `bicep`, `camel`, `europe`, `kansas`, `nirvana`, `oasis`, `rhodes`, `september`, `sigma`, `train`) en **2 kale URL-Genius-beschrijvingen geleegd** (`mighty oaks|all i need`, `america|lonely people`); `remaining_bad = 0`, `PRAGMA quick_check = ok`.
  2. **Rijkere & leukere DJ-kaarten:** verhaal-previews `220` → `360` tekens; slimme overlap-dedup (`dedupeStoryGroup` + `storiesOverlap`) voorkomt dubbele Wiki+AudioDB-overzichten en geeft voorkeur aan NL-tekst; cache-key `"v8"`.
  3. **Nederlandse datums, relaties & schonere credits:** `formatDate` ondersteunt nu ook Engelse `"Month D, YYYY"` → `"op 4 november 1972"`; `formatRelation` vertaalt Genius-relaties (`Samplet`, `Gesampled in`, `Gecoverd door`, `Cover van`, `Interpoleert`, `Geïnterpoleerd in` + `door`), uitgebreid naar 3 items / 4 relaties; `DiscogsClient.stripDisambiguationSuffix` verwijdert `(2)`-suffixen bij labels & credits (ook read-time op bestaande DB-rijen).
  4. **Mijlpalen, sfeer & levendigere AI DJ:** debuut-/laatste studioalbum-labels, exacte releasedag-verjaardagen, rotatie-jaren (`≥ 3 jaar`), AudioDB `Sfeer`-kaart ook naast Discogs-stijlen, en AI-prompt `3–4` zinnen (`55–95` woorden, `isTrue` tot `760` tekens) gericht op concrete anekdotes i.p.v. encyclopedie-openers.
- **Bewijs:** commit `3262b8c`; `swift build -Xswiftc -strict-concurrency=complete` groen (`BUILD_RC=0`), `ListeningRoomTests` + `UnifiedAPITests` + `EditorialClientTests` + `MaintenanceTests` + `AlbumEditionTests` **90 uitgevoerd, 1 overgeslagen (`testRealLibraryCopy`), 0 fouten** (incl. 3 nieuwe tests + NL/EN-assert op `testExtraEnrichmentSourcesPersistMigrateAndFormatFacts`); SwiftLint **0 violations** in alle 4 gewijzigde bronbestanden (`DJHost.swift`, `LibraryEnrichment.swift`, `ExtraEnrichmentClients.swift`, `DiscogsClient.swift`); `deploy-analyzer-local.sh 3.17.6` groen (`3.17.5 → 3.17.6`, backup `/Applications/RoonSage Analyzer.app.bak-3.17.5-20261230113035`); live `:5766/health` (`clapReady: true`, `alerts: 0`), `:5767/health`, `:5765/api/livez` HTTP 200, `/api/config` `version: 3.17.6`; live `/api/dj/host` geverifieerd op *America — Ventura Highway* (echte bandbio i.p.v. VS, `"op 4 november 1972"`, `"Gesampled in"`, `"Sfeer: Good Natured"`), *Coldplay — Yellow* (1 albumoverzicht + Discogs notes op #4, `"debuutalbum"`, `"Andrea Wright"` zonder `(2)`), *The National — I Should Live in Salt* (360c Wiki + `"Gecoverd door: ... door Ásgeir"`), *Nirvana — Smells Like Teen Spirit* (NL bandbio i.p.v. boeddhisme, `"bestaat dit jaar 35 jaar"`, `"Sfeer: Sad"`). Gepusht naar `origin/feat/audit-upgrade-3.8`.

**2026-12-30: analyzer 3.17.5 live op de mini — alle 5 verrijkings- en DJ Host-verbeteringen doorgevoerd en geverifieerd (`ac543cc`).**
- **Wijzigingen (`DiscogsClient.swift`, `ExtraEnrichmentClients.swift`, `MusicBrainzDiscoveryClient.swift`, `LibraryEnrichment.swift`, `DJHost.swift`, `OriginalYears.swift`, `ListeningRoomTests.swift`):**
  1. **DJ Host verhaalkaarten met voorrang + 12 kaarten:** `DJHost.buildCards` zet `lead` (`ai`, `library`, `up_next`), daarna top-3 `storyCards` (`Genius story` → `Wikipedia dj_song` → `AudioDB/Wiki album` → `Discogs notes` → `Wiki/AudioDB biography`), dan `metaCards`, dan resterende verhalen (`cap: 12`, cache-key `"v7"`).
  2. **Ruimere opslaglimieten:** `AudioDBClient` bio/album (`500`/`450` → `1400`), `GeniusClient` (`450` → `1400`), `DiscogsClient.cleanNotes` (`350` → `1200`). LLM-prompt (`backgroundNotes`) blijft compact (`550`–`650` tekens).
  3. **Ruisfilters (ingest + read-time):** `DiscogsClient.cleanNotes` (`public nonisolated static`) filtert verpakkings-/persing-/copyrightzinnen per regel én per zin (`. `), met behoud van echte opnamefeiten (incl. `"Original UK pressing recorded at ..."`). `GeniusClient.sanitizeDescription` stript `http(s)://`/`www.`-URL's en weert lege/`?`-teksten en korte stubs.
  4. **MusicBrainz albummatching & eerlijke tellers:** `stripRegionalEdition` + `normalizedAlbumKey` + `lookupReleaseGroup` fallback voor live/soundtracks/EP's/regio-edities (`[US]`, `[UK]`, `[Original Motion Picture Soundtrack]`). `enrichmentOverview()` telt `mb_artists`/`mb_albums` nu op niet-lege `mbid` / `mb_rg_mbid` i.p.v. `mb_fetched_at`.
  5. **Snellere Genius-batches & achtergrond-Wikipedia voor nummers:** `DJHost.warmSongWikipedia` wordt in `enrichBatch` meegewarmd; Genius-batchbudget `25` (en `max(limit*2, 50)` zodra albums klaar zijn); retry-interval `120 s` → `60 s`.
- **Bewijs:** commit `ac543cc`; `swift build -Xswiftc -strict-concurrency=complete` groen (`BUILD_RC=0`), `ListeningRoomTests` + `UnifiedAPITests` + `EditorialClientTests` + `MaintenanceTests` + `AlbumEditionTests` **87 uitgevoerd, 1 overgeslagen (`testRealLibraryCopy`), 0 fouten**, SwiftLint **0 violations** in gewijzigde `MusicBrainzDiscoveryClient.swift` (overige 3 meldingen in `ListeningRoomTests.swift` waren voorbestaand op onaangeraakte regels), `check-localization.sh --strict` 0/0/0/0 op 1.651 keys; `deploy-analyzer-local.sh 3.17.5` groen (`3.17.4 → 3.17.5`, backup `/Applications/RoonSage Analyzer.app.bak-3.17.4-20261230111950`); live `:5766/health` (`alerts: 0`), `:5767/health`, `:5765/api/livez` HTTP 200, `/api/config` `version: 3.17.5`, `/api/enrichment/status` eerlijke tellers (`mb_artists: 1364 / 1447`, `mb_albums: 2263 / 6720`, `last_error: null`); live `/api/dj/host` toont nu `Verhaal (Genius)` op #2 voor *America — Ventura Highway*, *Coldplay — Yellow* en *The National — I Should Live in Salt* (12 kaarten), en filtert de kale YouTube-URL weg bij *Mighty Oaks — All I Need* (10 kaarten). Niet gepusht.

**2026-12-30: analyzer 3.17.4 live op de mini en gepusht naar `origin/feat/audit-upgrade-3.8` — server-hang ("hij lijkt offline") opgelost met non-blocking `kqueue`/`DispatchSource` `LoopbackPortAlias`, eigen server-queues en directe SSE-teardown.**
- **Oorzaak (`sample 79900 1`):** `LoopbackPortAlias` blokkeerde met `Darwin.accept()` (1 thread) + 2× `Darwin.read()` per TCP-verbinding op `DispatchQueue.global(qos: .userInitiated)` (63/64 threads vast in `LoopbackPortAlias.relay`, 1/64 in `LoopbackPortAlias.start`, **559 open TCP-FD's**). Zodra Tailscale Serve (`:5765`) ~31 gelijktijdige keep-alive/SSE-verbindingen openhield, blokkeerden `:5765`, `:5766`, `:5767` en de Roon-WebSocket (`:9330`) volledig.
- **Oplossing (`LibraryShareServer.swift`, `HTTPServer.swift`, `UnifiedAPITests.swift`):**
  1. `LoopbackPortAlias` herschreven naar één seriële `DispatchQueue` met non-blocking `O_NONBLOCK` sockets + `DispatchSource` (`kqueue`), 256 KB backpressure high-water mark, en `FDCloser`-sluiting (0 geblokkeerde threads, werkt naast Tailscale Serve op `100.96.122.10:5765`).
  2. Eigen `serverQueue` op `LibraryShareServer` (`nl.roonsage.share-server`) en `HTTPServer` (`nl.roonsage.http-server`) i.p.v. `.global()`.
  3. `startEventStream` annuleert bij schrijf-fout en zet een passieve `conn.receive` aan zodat een weggevallen SSE-client direct unsubscribet.
  4. Regressietest `testWebAliasHandles80ConcurrentKeepAliveConnectionsWithoutStarvation` toegevoegd (80 open keep-alive sockets op `webPort`).
- **Bewijs:** commits `b540589`, `f41a02c`; `swift build -Xswiftc -strict-concurrency=complete` groen, `UnifiedAPITests` + `ListeningRoomTests` 3/3× groen (**53 uitgevoerd, 1 opt-in skip `testRealLibraryCopy`, 0 fouten**), SwiftLint **0 violations** in `LibraryShareServer.swift` & `HTTPServer.swift`; `deploy-analyzer-local.sh 3.17.4` groen (backup `/Applications/RoonSage Analyzer.app.bak-3.17.4-20261230105806`); live alle 3 poorten `LISTEN` (`127.0.0.1:5765`, `*:5766`, `*:5767`), HTTP 200 op `:5766/health` (`alerts: 0`), `:5767/health`, `:5765/api/livez`, `https://caspers-mac-mini-1.tail2c3c4.ts.net:5765/api/livez`, `:5767/api/roon` (`Keuken`, geregistreerd bij `Caspers-Mac-mini`), `:5767/api/config` (`version: "3.17.4"`), `database quick_check: ok`; live 70-conn keep-alive stresstest op `:5765`: `:5765` 28,3 ms, `:5766` 0,9 ms, `:5767` 7,4 ms, Tailscale `:5765` 36,4 ms; post-stress `TCP_FDS = 9`. Gepusht naar `origin/feat/audit-upgrade-3.8`.

**2026-12-30: analyzer 3.17.3 live op de mini — muziekbediening (`.st-buttons`) blijft nu altijd zichtbaar op het Now Playing-scherm (`#speelt`), ook in desktop-idle. Lokaal gecommit (`d1beeee`), niet gepusht.**
- **Wijziging (`style.css`, `index.html`):** `.st-buttons` verwijderd uit de `.stage.idle`-regels zodat vorige / afspelen-pauzeren / volgende (net als scrubber en volume) nooit meer wegfaden op desktop, tablet of telefoon. Cache-buster `?v=3.17.3`.
- **Bewijs:** commit `d1beeee`; `CSS_BAL: { bal: 0, min: 0 }`; `deploy-analyzer-local.sh 3.17.3` groen (`3.17.2 → 3.17.3`, backup `/Applications/RoonSage Analyzer.app.bak-3.17.2-20261230101903`); live `:5766/health` (`alerts: 0`), `:5767/health` (`status: ok`), `:5767/` serveert `style.css?v=3.17.3`, `/api/config` `version: 3.17.3`; WebKit `DESKTOP_IDLE` (`hasIdle: true`, `btnsOpacity: "1"`, `topOpacity: "0"`, `pausedBefore: false`, `pausedAfter: true`) en `IPHONE_IDLE` (`hasIdle: true`, `btnsOpacity: "1"`, `topOpacity: "1"`, `pausedBefore: false`, `pausedAfter: true`). Niet gepusht.

**2026-12-30: analyzer 3.17.2 live op de mini — lokale iOS-bediening + doorspoelen gerepareerd en rustige editorial Luisterkamer-redesign. Lokaal gecommit (`11b1e8d`, `6c514de`, `b307f02`), niet gepusht.**
- **Oorzaken opgelost (`device.js`, `roon.js`, `nowplaying.js`, `style.css`, `i18n.js`, `index.html`, `RoonClient+ServerControl.swift`, `Routes+RoonAndLibrary.swift`, `UnifiedAPITests.swift`):**
  1. Pauze, vorige en volgende nummer reageerden niet in `#stage`: `<dialog id="stage">` droeg zelf `data-mob-view`, waardoor `e.target.closest('[data-mob-view]')` elke klik onderschepte vóór `[data-do]` → tabknoppen hernoemd naar `data-mob-pick`.
  2. Doorspoelen bestond niet op `#st-bar` of server → interactieve slider (`#st-bar`, tik/sleep/toetsenbord + tik-op-songtekstregel), `deviceSeek`, `roon.seek`, `POST /api/roon/seek` + `RoonClient.seekZone`, `audio.playsInline = true`, en volledige `MediaSession`-sync (`playbackState`, `playbackRate`, `seekbackward`/`seekforward`).
  3. Rustige, redactionele Luisterkamer & accentkleur: `.st-host` ontdaan van 6 omrande knoppen, puntjesrij en dubbele artiestchip (alleen typografisch label, stille pager + `⤢`, 2 px voortgangslijn onderaan, secundaire acties op desktop bij hover/focus); `.stage.idle`-verberging alleen nog op desktop met hover; `.st-nerds-chip` randloos links uitgelijnd met omlaag klappende popover; songtekst-offset/Vertaal in on-demand glas-popover (`#st-lyr-tools`) via `文A`-knop; mobiele view-tabs + `文A` in onderste `.st-mob-dock`; `colour()` overgestapt op 18-bin tint/hue-bucket (warm goud `hsl(44 46% 74%)` op *XSCAPE* i.p.v. paars). Desktop volumebalk-rij, mobiele `Dit apparaat`-breedte en `Hoes & DJ`-kaartmarge bijgewerkt. Cache-buster `?v=3.17.2`.
- **Bewijs:** commits `11b1e8d`, `6c514de`, `b307f02`; `swift build -Xswiftc -strict-concurrency=complete` groen, `UnifiedAPITests` + `ListeningRoomTests` **52 uitgevoerd, 1 overgeslagen (`testRealLibraryCopy`), 0 fouten**, SwiftLint 0 meldingen in gewijzigde bronbestanden (4 bestaande `optional_data_string_conversion`-waarschuwingen op onaangeraakte regels in `UnifiedAPITests.swift`); `check-localization.sh --strict` 0/0/0/0 op 1.651 keys; `node --check` alle JS OK, `i18n.js` 1.020 EN / 1.020 NL (0 missend op 832 gebruikt), `style.css` `{ bal: 0, min: 0 }`; `deploy-analyzer-local.sh 3.17.2` groen (backup `/Applications/RoonSage Analyzer.app.bak-3.17.2-20261230003154`); live `:5766/health` (`alerts: 0`) & `:5767/health` (`status: ok`), HTML serveert `style.css?v=3.17.2`, `/api/config` `version: 3.17.2`, `/api/roon/seek` 400 (ontbrekende positie) / 404 (onbekende zone); WebKit `iPhone 15` tegen live `:5767`: pause (`paused: true`, `mediaState: paused`), resume (`paused: false`, `mediaState: playing`), seek 50% (`76.4/153s`, `aria: 50`), prev >3s (`0.3s`), next (`Jealous Lover`), prev <3s (`Battle Without Honor or Humanity (From "Kill Bill")`), `DJ BOUNDS` (`fits: true`, `gapPx: 17`, `zoneW: 151`, `overflow: false`), screenshots mobiel & desktop gecontroleerd (`sameRow: true`). Niet getest op een echte iPhone. Niet gepusht.

**2026-12-29: analyzer 3.17.1 live op de mini — slimme mobiele DJ + Songtekst-indeling, popover-fix en directe AI DJ-keuze (`Auto` standaard). Lokaal gecommit (`9645983`), niet gepusht.**
- **Oorzaken opgelost (`nowplaying.js`, `roon.js`, `style.css`, `i18n.js`, `index.html`):**
  1. `.stage > :not(.st-bg)` (specificity `0,2,0`) overschreef `position: absolute` en `z-index` van `.st-controls-pop`, `.st-booth-drawer` en lagen → versmald naar `.stage > :is(.st-top, .st-mob-tabs, .st-main, .st-foot)` + expliciete `z-index: 30` / `25`.
  2. `voice` stond standaard op `'facts'` i.p.v. `'auto'` en `#st-voice` was verborgen op telefoon → default nu `'auto'` (ook in `roon.js`-whisper), `#st-voice` direct zichtbaar als pil in de mobiele topbalk, `#st-voice-mob` in het `⋯`-popover (sluit automatisch bij keuze, spraakinstellingen ingeklapt onder `<details>`) en `#st-liner-voice` in Liner Notes.
  3. AI DJ drukte songtekst op iPhone weg door gestapelde hoes + 2-rijige knoppenkop → `.st-host-head` is nu 1 strakke rij (`Spreek`, `Vernieuw`, `Uitklap`), paginering verhuisde naar `.st-host-foot` (`.st-host-pager`), en op telefoon met songtekst is er een **3-standenschakelaar (`Hoes & DJ` · `Samen` · `Songtekst`)**: in `Samen` een compacte horizontale trackbalk + compacte DJ-kaart + ruime songtekst; in `Songtekst` krimpt `.st-host` naar één glazen fluisterstrip (tik = Liner Notes). Cache-buster `?v=3.17.1`.
- **Bewijs:** commit `9645983`; `node --check` alle JS OK, `i18n.js` 1.013 EN / 1.013 NL (0 missend op 809 gebruikt), `style.css` `{ bal: 0, min: 0 }`, `ListeningRoomTests` + `UnifiedAPITests` **51/51** (1 opt-in skip, 0 fouten); `deploy-analyzer-local.sh 3.17.1` (`3.17.0 → 3.17.1`, backup `/Applications/RoonSage Analyzer.app.bak-3.17.0-20261230000250`); live smoke-test `:5767/` serveert `style.css?v=3.17.1`, `/api/config` `version: 3.17.1`, `/api/dj/host?style=auto&lang=nl` (`Once or Twice` / `Chicago`) geeft `ai: True`, `resolved: night`, 10 kaarten. Visuele browsercheck niet kunnen draaien (geen Chrome `DevToolsActivePort` op deze Mac). Niet gepusht.

**2026-12-29: analyzer 3.17.0 live op de mini — complete DJ Host-upgrade (Core, API, WebApp Luisterkamer, native macOS & iOS). Lokaal gecommit (`304a832`), niet gepusht.**
- **Kern & verrijking (`LibraryEnrichment.swift`, `WikipediaClient.swift`, `DJHost.swift`):** `EnrichedFactCard` / `DJHost.Card` uitgebreid met `kind`, `url` (MusicBrainz/Discogs/Genius/Wikipedia), `fullText` (onafgekapt voor Liner Notes) en `artists`; `similarInLibrary` kreeg een eigen klikbare `similar`-kaart; `discogsNotes`, `geniusReleaseDate`, `studioAlbumCount` en `disambiguation` worden nu benut. `DJHost` kreeg `Style.auto`, `customPersona`, `sessionMemory` (anti-herhaling per zone), `refresh: Bool`, `transitionSummary`, `up_next`-kaart en rijkere lokale feiten (`isLive`, zelfde album/artiest, tijdsprong, energiesprong, CLAP-moods/ending, jaartop-10 & album-toptrack). Bugfixes: `isTrue` normaliseert nu `50k`↔`50.000`, `2.3M`↔`2,3 miljoen` en afgeleide decennia zonder losse cijfers te lekken; `timesHeard` telt `imported_listens` mee; `trackCount(artist:)` gebruikt `primaryArtist` + `COLLATE NOCASE`.
- **API & client (`Routes+ListeningRoom.swift`, `Routes+RoonAndLibrary.swift`, `UnifiedAPIRouter.swift`, `DJHost+Client.swift`):** `GET /api/dj/host` accepteert `previous_title`/`artist`/`album`, `next`/`next_title`/`artist`/`album`, `zone`, `refresh=1` en `style=auto`, en levert `resolved_style`, `transition` en verrijkte `cards`; `GET /api/roon/now` geeft `up_next` mee uit `queueItems[1]`; `/api/config` leest/schrijft `dj_host_persona`; `RoonClient.djHostLine(...)` ondersteunt zowel remote server als lokale DB.
- **WebApp (`device.js`, `roon.js`, `settings.js`, `index.html`, `i18n.js`, `nowplaying.js`, `style.css`):** soepele auto-ducking op *Dit apparaat* (`setDeviceDuck`) + optionele Roon-ducking, slimme stemselectie (`voiceschanged`) met snelheid en timing, DJ-fluisterregel in `#roon-bar` + persona/whisper in Instellingen, look-adaptieve DJ-kaart (Vinyl/Retro/Unit/Glass/Cover/Drift), categorie-iconen + ON AIR-wave, klikbare bronlinks en artiest-chips, Pauze/Spreek/Vernieuw/Uitklap, richtingsgevoelige slide-animaties, volledige `<dialog id="st-liner">` Liner Notes-sheet (met Safari `closedby`-fallback), en `sessionStorage`-Studiolog met thumbs/badges/wis-knop. Cache-buster `?v=3.17.0`.
- **Native macOS & iOS (`DJHostCardView.swift`, `WallDisplayView.swift`, `PlayerScreen.swift`, `Localizable.strings`):** gedeelde `DJHostCardView` + `DJHostLinerNotesSheet` (`AVSpeechSynthesizer`), geïntegreerd in `WallDisplayView` en `PlayerScreen` (18 nieuwe `djHost.*`-keys in NL & EN).
- **Bewijs:** commit `304a832`; `RoonProtocol` 12/12, `RoonSage` **1.441/1.441** (10 overgeslagen, 0 fouten; `ListeningRoomTests` 39/39 met 1 opt-in skip, incl. 5 nieuwe tests), `RoonSageAnalyzerApp` & `RoonSageUI` release-builds groen, `check-localization.sh --strict` 0/0/0 op 1.651 keys, SwiftLint 0/0 op alle 10 gewijzigde Swift-bestanden, `node --check` alle JS OK, `i18n.js` 1.009 EN / 1.009 NL (0 missend op 808 gebruikt), `style.css` `{ bal: 0, min: 0 }`; `deploy-analyzer-local.sh 3.17.0` (`3.16.0 → 3.17.0`, backup `/Applications/RoonSage Analyzer.app.bak-3.16.0-20261229235002`, oude backup `3.14.2` verwijderd); live smoke-test `:5766/health` & `:5767/health` HTTP 200, HTML serveert `style.css?v=3.17.0` + `id="st-liner"`, `/api/config` `version: 3.17.0` (`dj_host_persona`), `/api/dj/host` (`So Far Away` + `up_next`) 10 kaarten (`['library', 'up_next', 'artist', 'recording', 'credits', 'lineup', 'mood', 'popularity', 'similar', 'wiki']`), `/api/roon/now` 6 zones allemaal met `up_next`. Niet gepusht.

**2026-12-29: analyzer 3.16.0 live op de mini — webapp op iPhone opnieuw vormgegeven, alle 9 pagina's. Gepusht (PR #59), tag `analyzer-v3.16.0` op `46c566b`; CI-uitslag nog niet bekeken.**
- Alles staat in één blok onderaan `style.css` ("v3.16.0 · iPhone redesign"), telefoon = `max-width: 820px`. Lange lijsten beginnen ingeklapt via `foldClass`/`foldMore` in `ui.js`.
- Fouten opgelost: songtekst had op telefoons hoogte 0 (`body.has-roon-bar main` raakte ook `.st-main`, nu `#main`); × bij smaak-uitsluitingen deed niets (`dataset.delExcl`); ruwe vertaalsleutels in activiteiten en Instellingen; HTML-codes in nieuwstitels; Jouw Jaar was 785 px breed op een scherm van 393.
- Bewijs: commit `46c566b`, `check-local.sh` groen; WebKit op 320/375/393 px in EN en NL zonder horizontaal scrollen, ook tegen de live versie; bekeken in Safari in de iOS-simulator (6 pagina's). Niet getest op een echte iPhone.

**2026-12-29: analyzer 3.15.0 live op de mini — "Dit apparaat", controle van kapotte bestanden, willekeurige klanksferen.**
- `js/device.js` speelt in de browser en is in `roon.js` een zone (`device`), ook zonder Roon. Server: `/api/player/queue` en `/api/player/listen`. Niet in de zonekeuze van schema's (`roonZones`). Een `<audio>` kan geen token sturen: werkt dus alleen op het thuisnetwerk en Tailscale. Niet getest op een echte iPhone.
- `UnreadableCheck` leest de lijst opnieuw; `AudioDecodeError` geeft de reden ("Damaged after N%"). Eerste ronde: 101 bestanden, 26 goed, 75 kapot.
- `/api/sonic/scenes/mix` trekt per klik 25 andere nummers. `VarietyEngine.distinctSongs` haalt dubbele versies uit elke speellijst; een gekozen album blijft heel.
- Fout opgelost: na een 404 op `/api/audio` gaf de server 401 op de rest van die verbinding (`LibraryShareServer.startAudioStream`).
- Bewijs: 1436 tests, 10 overgeslagen, 0 fouten; `check-local.sh` groen op `f898970`; live 8 sferen x 3 mixen, 0 dubbel; afspelen gezien in headless Chromium. Gepusht, tag `analyzer-v3.15.0` op `f898970`.
- CI-run 52595568126: SwiftLint en tests nooit gestart, GitHub had geen macOS-runner.

**2026-12-29: analyzer 3.14.2 live op de mini — een beschadigde `library.db` komt terug uit de nieuwste goede back-up.**
- `DatabaseManager.open` begon na schade leeg; nu zet hij de nieuwste gecontroleerde back-up terug. Een back-up telt pas na controle; `/health/detail` heeft een controle `backup`.
- Grens: schade die pas bij `quick_check` blijkt staat als fout in het log; terugzetten is dan handwerk.
- Bewijs: 1432 tests, 10 overgeslagen, 0 fouten; `check-local.sh` groen op `ad537ac`; live 8 controles `ok` en back-up `library-20261229-192139.db` geschreven via de nieuwe route. Herstel zelf is getest op een kopie van de echte back-up (3,1 s), niet op de live database.

**2026-12-29: analyzer 3.14.1 live op de mini — layoutfix Luisterkamer (`#speelt`) zonder lyrics.**
- Oorzaak: de nieuwe wrapper `.st-lyrics-col` werd niet verborgen onder `.no-lyrics` (alleen `.st-lyrics`), waardoor `.st-main` bij nummers zonder songtekst toch een tweede rij kreeg en zowel de bovenkant van de albumhoes als de onderkant van de AI DJ-kaart afsneed.
- Opgelost in `style.css`, `nowplaying.js` en `index.html` (`?v=3.14.1` cache-bust): `.no-lyrics .st-lyrics-col { display: none; }`, `.st-left` met `overflow: visible` en `justify-content: safe center`, kleinere hoes (`27dvh`) zodra `.st-host` zichtbaar is, gecentreerde **Stats for Nerds**-chip met opwaartse popover en samengevoegd met jaar/BPM/Camelot (geen dubbele metadata-regel meer), en donkere glass-styling op `.st-lyr-tools`.
- Bewijs: `node --check` OK, CSS `bal=0 min=0`, `UnifiedAPITests` 10/10 groen, `deploy-analyzer-local.sh 3.14.1` (backup `.bak-3.14.0-20261229195724`), live `:5767` serveert `style.css?v=3.14.1` en `nowplaying.js` met de fix.

**2026-12-29: analyzer 3.14.0 live op de mini — SoulSync-geïnspireerde muziek-, discovery- en Luisterkamer-features (15/15).**
- **Kern & database (`v63_soulsync_features`):** nieuwe tabellen `taste_exclusions`, `imported_listens`, `track_lyric_offsets`, `smart_playlists_web` + indexen (`DatabaseManager+SoulSyncFeatures.swift`); `combinedListenHistory` neemt geïmporteerde plays mee en filtert smaak-uitsluitingen; `ProviderGate.allStatuses(now:)`; `HolidayFilter` (wrap-around seizoensfilter, standaard `11-15`–`01-06`); `ListenerBalance.adjustShares(_:adventurousness:)` en `adventurousness` in `SmartMixGenerator` + holiday-filter in `SmartMixGenerator` en `/api/sonic/search`.
- **API-routes (`Routes+SoulSyncFeatures.swift`, `UnifiedAPIRouter.swift`, `Routes+Schedules.swift`):** `/api/taste/exclusions`, `/api/artist/profile`, `/api/links/resolve` (song.link + slug fallback), `/api/soulsync/wishlist` (URL in `UserDefaults`, API-key in Keychain — geen hardcoded secrets), `/api/track/nerds`, `/api/lyrics/offset`, `/api/lyrics/translate` (LLM `.host` gated + gecached), `/api/sonic/scenes` (30m cache), `/api/smart-playlists` + `/preview`, `/api/year-in-review`, `/api/activity` + `/api/providers/resume` + `/api/activity/retry`, `/api/history/imports` + `/api/history/import`, `/api/analyzer/health-inbox` + `/health-fix`, `/api/discover/concerts` (MusicBrainz op handmatige `concerts_city`), `/api/discover/news` (4 RSS-feeds, default uit); `holiday_season` in `/api/dayparts` en `exclude_from_taste` sync op schedule-PATCH.
- **WebApp (21 ES6-modules, EN/NL parity 932/932):**
  - *Shell & thema (`index.html`, `theme.js`, `artist.js`, `palette.js`, `app.js`):* `#jaar`-tab, activiteitendrawer (`#activity-btn` + `#activity-dot`), artiest-profielmodal (*Jij & deze artiest*), universele muzieklink-herkenning (`⌘K` & Zoeken), custom accentkleur + reset, aanpasbare zijbalk (`OPTIONAL_TABS`), `Don't learn taste`-actie op nummers.
  - *Views (`year.js`, `mixes.js`, `discover.js`, `taste.js`, `schedules.js`, `search.js`, `nowplaying.js`, `analyzer.js`, `settings.js`):* Jouw Jaar (heatmap, KPI's, top artiesten/tracks/genres, Speel Top 10, Bewaar als playlist, PNG-export); Adventurousness Dial + *Sounds of your library* scenes; SoulSync `+ Wishlist`-knop + concerten (`.ics`) + muzieknieuws (*Voor jou* / *Alles*); smaak-uitsluitingen + *Jouw Jaar*-banner; `exclude_from_taste` in schema-editor; `smart` regelbouwer met CLAP-seeds + opgeslagen slimme lijsten + URL-resolver; *Stats for Nerds* chip/popover + fade-marker op voortgangsbalk + lyrics offset (`−0.2s`/`+0.2s`) & *Vertaal*; Analyzer 5e sub-tab *Gezondheid* (score-ring, `j`/`k`-triage, fix-acties); Instellingen met custom accent, zijbalk-toggles, feestdagenfilter, SoulSync-brug, concertstad/nieuws-toggle en lokale Spotify/YouTube Music JSON-import (≥ 30s).
  - *Bugfixes bij eindcheck:* `apiPut` geëxporteerd in `api.js`, `link.open` toegevoegd in `i18n.js` (EN+NL), en `sm-excl-live` checkbox-semantiek rechtgezet in `search.js` (`mix.live` = inclusief live-opnames, standaard uit → `exclude_live: true`).
- **Bewijs:** `node --check` 21/21 JS OK; CSS `style.css` & `themes.css` `bal=0 min=0`; `i18n.js` 932 EN / 932 NL (`missingNL=0`, `missingEN=0`, `missingUsed=0` op 786 keys); `import/export mismatches=0`; CSP/`var(--warn)` 0 hits; `check-localization.sh --strict` 0/0/0 op 1.633 keys; `swift build -Xswiftc -strict-concurrency=complete` groen; `swift test --filter "SoulSyncFeaturesTests|UnifiedAPITests|ListeningRoomTests"` 48 uitgevoerd, 1 overgeslagen, 0 fouten (`ListeningRoomTests` 33+1 skip, `SoulSyncFeaturesTests` 4/4, `UnifiedAPITests` 10/10); `deploy-analyzer-local.sh 3.14.0` (backup `/Applications/RoonSage Analyzer.app.bak-3.13.0-20261229195021`); live smoke-test `:5767` alle 11 routes HTTP 200 (o.a. `/api/sonic/scenes` 6.162 B, `/api/year-in-review` 13.616 B, `/api/analyzer/health-inbox` score 79, `/api/activity` 4.490 B, `/js/artist.js` & `/js/year.js`).

**2026-12-29: analyzer 3.13.0 live op de mini — volledige Desktop & iOS visuele & UX-audit doorgevoerd.**
- **iOS/PWA-fixes:** safe-area op `.topbar`, `.theme-popover`, `.clock-pop` en `.palette-dialog`; `16px` form-inputs op mobiel tegen auto-zoom; `#mob-more-menu` boven `--player-h` met frosted glass; `view-transition-name: rs-mobnav` op `.bottom-nav`; `background-attachment: scroll` en `feTurbulence` grain uit op mobiel/touch; 1-tap `#speelt` vanaf `#roon-bar` op mobiel (met zone-icoon ernaast); compacte disconnected-balk; touch swipe-down op `.sheet`; `maskable` icons + 3 PWA `shortcuts` in `manifest.webmanifest`.
- **Desktop & gedeeld Design System:** contrast `--tekst-3` verhoogd in alle 6 thema's (`0.58–0.62`); dubbele `#top-ai-pill` verborgen op desktop en `⌘K`-knop verbreed; inklapbare desktop sidebar (`#sidebar-toggle`, persistent); zwevende glazen `#roon-bar` capsule met voortgangslijn, ♡ favoriet- en "Mix zoals dit"-knop; dynamisch zon/maan + accent-stip thema-icoon; shimmer skeleton-loaders; `overscroll-behavior-y: contain`; `--warn`→`--let` fix in `settings.js`; `×`-sluitknop in command palette op touch + Luisterkamer/zone-wissel/Lite snelacties.
- **Per-scherm upgrades:**
  - *AI Studio (`mixes.js`):* horizontale `#m-ideas` rail op mobiel, actieve filter-badges, potlood bij mixtitel, 1-klik Play op recente mixen, klikbare energiecurve-punten, quick-adjust chips, consistente `.ai-prompt-box` voor Muzikale reis, verwijderknop in geopende mix.
  - *Ontdekken (`discover.js`):* 1-koloms kaarten op `< 640px`, dubbele genres opgeruimd, filter- en sorteerbalk, globale sticky `#preview-bar`, "Vergelijkbaar zoeken"-knop na 👍.
  - *Automatisch (`schedules.js`):* echte `+ Nieuw schema`-knop (`POST /api/schedules`), auto-play zone badge op kaart, compacte knoppenrij in kolom 2, mobiele Ma–Zo dag-agenda (`.wk-agenda`).
  - *Klank-AI & Kaart (`search.js`, `galaxy.js`):* gegroepeerde Artiesten/Albums/Nummers resultaten, `.ai-prompt-box` consistentie, zwevende Maps-style HUD op de sterrenkaart, desktop hover-tooltip, inklapbare KeyWheel op `< 960px`, *Speel buurt* + *Mix rond dit punt*.
  - *AI Smaak (`taste.js`):* 2-koloms `.taste-bento`, klikbare genre/decennium-chips, periode-kiezer (7/30/90 dagen), as-labels & gewichten op `.weights`.
  - *Luisterkamer (`nowplaying.js`):* desktop look-pillbar (`1`–`6` sneltoetsen), compacte 3-item mobiele header met glazen `⋯`-popover, volumeregeling, swipe-gestures (art links/rechts = track, omlaag = sluiten, DJ-kaart links/rechts = feitje), grotere DJ-knoppen, responsive Unit SW-9 & Retro VFD, scroll-fade op DJ-tekst.
  - *Analyzer (`analyzer.js`):* inklapbare voltooide stappen, live `tracks/min` + ETA, mobiele event-tijdstempels behouden, `.segments` in diagnostiek.
  - *Instellingen (`settings.js`):* 4 sub-tabs (Algemeen, AI & Kosten, Verrijking, Systeem), sticky zwevende Opslaan/Herstellen-balk, responsieve gebruik-KPI's + 14d/30d-toggle, API-sleutels verborgen voor uitgeschakelde bronnen.
- **Bewijs:** `node --check` 19/19 JS OK, `i18n.js` 807 EN / 807 NL (0 missend), CSP/`var(--warn)` 0 hits, `check-localization.sh --strict` 0/0/0 op 1.633 keys, `swift build -Xswiftc -strict-concurrency=complete` groen, `UnifiedAPITests` 10/10 groen, `deploy-analyzer-local.sh 3.13.0` (backup `.bak-3.12.4-20261229192123`), live `:5767` serveert v3.13.0 assets.

**2026-12-29: analyzer 3.12.4 live op de mini — audit punt 1 en 2.**
- Sleutel: `LLMKeyBinding` onthoudt naar welke adressen de Custom-sleutel mag; een nieuw adres zonder sleutel geeft 400 (`UnifiedAPIRouter.aiSettings`). Schrijven naar `/api/config`, `/api/analyzer/action` en `/api/analyzer/devices/*` vraagt op het thuisnetwerk een token (`isManagement`); via loopback (MacStatus, Tailscale Serve) niet. Live gezien: 400, 401, 200.
- Mix: `reasoningMaxTokens` 32.000 → 24.000 (langste goede antwoord van 90: 22.913) en de tweede poging gaat naar `mistral-small-latest`. Live gezien: vangnet slaagt 3/3, ~20 s extra.
- GEMETEN, niet opnieuw proberen: "schat, niet tellen" in de quotumzin en 800 i.p.v. 2.000 kandidaten hielpen niet (samen 3 van 6 liepen vol; oude tekst met 2.000: 0 van 4).
- CLAP v2-rijen zijn geen achterstand: alle bestanden die nog bestaan hebben een v3-rij, zijn een bekend dubbel exemplaar (372) of onleesbaar (2).
- Bewijs: 1421 tests, 10 overgeslagen, 0 fouten.

**2026-12-29: analyzer 3.12.2 live op de mini — zoeklijst van de nummerkiezer (Muzikale reis) viel achter de knop en werd afgekapt.**
- Oorzaak: `.glow-aan > *` gaf alles in de kaart dezelfde `z-index`, en `.ai-hero` had `overflow: hidden`. Nu: open `.found` tilt zijn kaart op, en alleen de gloed wordt geknipt (`.hero-clip` in `mixes.js`).
- Bewijs: headless browser op de live webapp, desktop en mobiel, lijst 78/78 meetpunten zichtbaar (was 12/78 en 51/78). Vorige app: `.bak-3.12.1-*`. Client-app NIET gedeployd.

**2026-12-29: `deploy-analyzer-local.sh` ruimt na een geslaagde uitrol oude app-back-ups op en houdt de nieuwste twee `/Applications/RoonSage Analyzer.app.bak-*`.**
- `prune_backups` sorteert op de tijdstempel in de naam; namen zonder tijdstempel blijven staan. Bewijs: `bash -n` OK en getest op proefmappen; gebruikt bij de uitrol van 3.12.2. De DMG van die versie gaat daarna ook weg uit `native/build` (UNVERIFIED in een echte uitrol).

**2026-12-29, branch `feat/audit-upgrade-3.8`: analyzer 3.12.1 — overlapfix voor lange titels & DJ-hostkaart achter de voortgangsbalk.**
- **Verticale stage-overflow opgelost (`style.css`, `index.html`):** `.st-main` (`overflow: hidden; padding: 16px … 16px`), `.st-left` (flex-kolom met `height: 100%; overflow: hidden`), compactere `.st-art` (`min(100%, 33dvh, 360px)`), `.st-title` en `.st-artist` afgekapt op max. 2 regels (`-webkit-line-clamp: 2`) en `.st-sound:empty { display: none; }`. Cache-buster `/style.css?v=3.12.1`.

**2026-12-29, branch `feat/audit-upgrade-3.8`: analyzer 3.12.0 — vernieuwde glazen DJ-hostkaart die automatisch rouleert door verschillende gecategoriseerde feitjes.**
- **Gecategoriseerde feit- & triviakaarten (`LibraryEnrichment.swift`, `DJHost.swift`):** `EnrichedFactCard` / `factCards(dutch:)` / `triviaCards(dutch:)` splitsen MusicBrainz, Genius, Discogs, Deezer, Last.fm en TheAudioDB in aparte gelabelde kaartjes (*Artiest*, *Opname*, *Credits*, *Verband*, *Album*, *Uitgave*, *Albumcredits*, *Bezetting*, *Sfeer & stijl*, *Populariteit*, *Verhaal*, *Over het album*, *Biografie*). `DJHost.buildCards` combineert die met de AI-DJ-intro, *Jouw bibliotheek* en (ook gecachete) Wikipedia-kaartjes (max. 8 unieke kaarten; cache-versie `v5`).
- **API (`Routes+ListeningRoom.swift`):** `GET /api/dj/host` levert nu naast `text`/`ai` ook `cards` (`tag`, `source`, `text`, `ai`).
- **Glazen carrouselkaart (`nowplaying.js`, `style.css`, `i18n.js`, `index.html`):** compacte frosted-glass kaart met categorie- en bronbadge, `‹ / ›`-knoppen, teller (`1/7`), klikbare puntjes, subtiele voortgangsbalk (18 s voor AI-verhaal, 13 s per feitje), klik-om-door-te-gaan, automatisch pauzeren bij hover/focus, shimmer-skeleton tijdens AI-denken en `prefers-reduced-motion`-respect. Voorlezen spreekt alleen kaart 1 uit. Cache-buster `/style.css?v=3.12.0`.
- **Bewijs:** `node --check` OK, `i18n.js` 3/3 nieuwe EN/NL-sleutels, `check-localization.sh --strict` 0/0/0 op 1.633 keys, SwiftLint 0 waarschuwingen, `swift build -Xswiftc -strict-concurrency=complete` groen, `ListeningRoomTests` + `UnifiedAPITests` + `EditorialClientTests` + `MaintenanceTests`: **63/63** (1 opt-in skip, 0 fouten; incl. `testDJHostReturnsMultipleCategorizedCardsForRotation`).

**2026-12-29, branch `feat/audit-upgrade-3.8`: analyzer 3.11.3 — directe afspeelknoppen in Klank-AI (`▶ Speel alles af`, `Open in AI Studio`, en `▶` per nummer).**
- **Afspeelknop per nummer (`ui.js`, `app.js`):** nieuwe `setTrackPlay`-hook + compacte `▶`-knop (`track-play`) op elke nummerrij met `rating_key`, naast `♡` en `…`.
- **Resultaatbalk in Klank-AI (`search.js`):** boven de resultaten van *Op klank*, *Op naam*, *Klinkt als* en *Wat past hierna?* staan nu **`▶ Speel alles af`** en **`Open in AI Studio`**.
- **Vertalingen & styling (`i18n.js`, `style.css`, `index.html`):** 5 nieuwe EN/NL-sleutels, `.search-results-bar` / `.track-play:hover` en cache-buster `/style.css?v=3.11.3`.
- **Bewijs:** `node --check` OK (4 JS-bestanden), `i18n.js` 5/5 EN/NL, `check-localization.sh --strict` 0/0/0 op 1.633 keys, `UnifiedAPITests` **10/10** groen.

**2026-12-29, branch `feat/audit-upgrade-3.8`: analyzer 3.11.2 — artwork en DJ-host werken nu ook tijdens Roon Autoplay / Roon Radio (niet-bibliotheeknummers).**
- **Roon-artworkproxy (`Routes+RoonAndLibrary.swift`):** `GET /api/roon/now` geeft nu `image_key` en `art_key` (`album_key` of fallback `roon-img::<np.imageKey>`) terug. `GET /api/art/roon-img::<key>` proxyt rechtstreeks naar Roon Core's `/api/image/<key>` (strikte ASCII allowlist tegen path traversal, 5 s timeout, maat `64–1200`) en fungeert ook als laatste fallback voor `track.imageKey`.
- **DJ-host zonder `rating_key` (`Routes+ListeningRoom.swift`):** `GET /api/dj/host` valt terug op `title`/`artist`/`album` (eerst `libraryTrack`, anders synthetische `UnifiedTrackMeta` met `live::...`), zodat verrijking (Wikipedia, MusicBrainz, Discogs, Deezer, TheAudioDB, Genius) en `listening_history` ook werken bij Roon Radio/Qobuz-nummers buiten `library.db`.
- **Webapp (`nowplaying.js`, `roon.js`):** `artKeyOf()` kiest `art_key → album_key → roon-img::<image_key>`, hertekent laat binnenkomend artwork in de stage, en stuurt `title`/`artist`/`album` mee naar `/api/dj/host` ook zonder `rating_key`.
- **Bewijs:** `node --check` OK, `check-localization.sh --strict` 0/0/0 op 1.633 keys, SwiftLint 0 waarschuwingen, `swift build -Xswiftc -strict-concurrency=complete` groen, `ListeningRoomTests` + `UnifiedAPITests` + `EditorialClientTests` + `MaintenanceTests`: **62/62** (1 opt-in skip, 0 fouten; incl. `testDJHostWorksForNonLibraryAutoplayTrackViaTitleAndArtist` en path-traversal check `404`).

**2026-12-29, branch `feat/audit-upgrade-3.8`: analyzer 3.11.1 — werkelijke opslagruimte van verrijkingsdata in Instellingen + Genius-achtergrondbatches.**
- **Werkelijke verrijkingsgrootte (`LibraryEnrichment.swift`):** `DatabaseManager.enrichmentDataBytes(in:)` meet via SQLite `dbstat` (met payload-fallback) de echte paginagrootte van `artist_enrichment`, `album_enrichment`, `song_enrichment` en `dj_%`-rijen in `editorial_cache` i.p.v. de volledige 825 MB `library.db`. Toegevoegd aan `EnrichmentOverview` (`songsEnriched`, `songsTotal`, `dataBytes`) en `enrichmentSummaryCounts()`.
- **Genius op de achtergrond:** `topUnenrichedSongs(config:limit:)` + tweede lus in `LibraryEnricher.enrichBatch` (max. 15 nummers per ronde, gesorteerd op `listening_history`-plays) zodat Genius-songverhalen, opnamelocaties en credits ook automatisch in `background`-modus worden aangevuld.
- **API & Instellingen:** `GET /api/config` levert nu `enrichment_songs_count` + `enrichment_data_bytes`; `GET /api/enrichment/status` levert `songs_enriched`, `songs_total` en `data_bytes`. Webapp (`settings.js`, `i18n.js`) en macOS `AnalyzerSettingsView.swift` tonen de live opslagruimte (KB/MB) incl. aantallen artiesten/albums/nummers.
- **Bewijs:** `node --check` OK, `i18n.js` EN/NL parity OK, `check-localization.sh --strict` 0 missend/wees/geïnterpoleerd op 1.633 keys, SwiftLint 0 waarschuwingen, `swift build -Xswiftc -strict-concurrency=complete` groen, `ListeningRoomTests` + `UnifiedAPITests` + `EditorialClientTests` + `MaintenanceTests`: **61/61** (1 opt-in skip, 0 fouten; incl. `testEnrichmentDataBytesAndBackgroundGeniusTargets`).

**2026-12-29, branch `feat/audit-upgrade-3.8`: analyzer 3.11.0 — 3 nieuwe optionele verrijkingsbronnen (Deezer, TheAudioDB, Genius) voor zowel AI- als `Facts`-modus.**
- **Nieuwe API-clients (`ExtraEnrichmentClients.swift`):**
  - `DeezerFactsClient` (100% gratis, geen sleutel): haalt fan-aantallen (`nb_fan`) en verwante artiesten (`/artist/{id}/related`) op als gratis alternatief voor Last.fm Pro.
  - `AudioDBClient` (gratis met ingebouwde publieke sleutel `"123"` of eigen sleutel): levert NL/EN-artiestenbiografieën, albumbeschrijvingen, stijl, sfeer en platenlabel (2,1 s pacing).
  - `GeniusClient` (optionele gratis ontwikkelaarstoken): voegt song-niveau verhalen, opnamelocatie, schrijvers, producers en sample-/coverrelaties toe.
- **Schema & opslag (migratie `v62_extra_enrichment_sources`):** `artist_enrichment` (+9 Deezer/TheAudioDB-kolommen), `album_enrichment` (+5 TheAudioDB-kolommen) en nieuwe tabel `song_enrichment` voor Genius. Volledig meegenomen in `EnrichmentStore.ensureSchema` en `migrate` (ook bij eigen `enrichment.db`).
- **DJ-host, API & Instellingen:** `EnrichedFactBundle` gebruikt Deezer-fans/verwanten (met Last.fm voorrang als aanwezig), TheAudioDB-sfeer/stijl/label/NL-bio en Genius-songfeiten in zowel `Facts`-modus (`ai: false`) als `Warm`/`Expert`/`Night`. `GET`/`POST /api/config` en `GET /api/enrichment/status` (nieuwe tellers `deezer_artists`, `audiodb_artists`, `audiodb_albums`, `genius_songs`) gekoppeld in Webapp (`settings.js`, `i18n.js`) en macOS `AnalyzerSettingsView.swift` (zonder ooit sleutels te lekken).
- **Bewijs:** `node --check` OK, `i18n.js` 6/6 nieuwe EN/NL-sleutels, `check-localization.sh --strict` 0 missend/wees/geïnterpoleerd op 1.631 keys, SwiftLint 0 waarschuwingen, `swift build -Xswiftc -strict-concurrency=complete` groen, `ListeningRoomTests` + `UnifiedAPITests` + `EditorialClientTests` + `MaintenanceTests`: **60/60** (1 opt-in skip, 0 fouten; incl. `testExtraEnrichmentSourcesPersistMigrateAndFormatFacts`).

**2026-12-29, branch `feat/audit-upgrade-3.8`: analyzer 3.10.0 — provider/model per AI-functie, aan/uit-schakelaars tegen onbedoelde API-kosten met uitleg, en definitieve turntable/cache-bust fix.**
- **Model & provider per functie (`LLMClient.swift`):** `LLMFeature` (`mix`, `host`, `prompt`, `album`, `discovery`, `chat`), `LLMFeatureSetting` (`enabled`, `provider`, `model`, `baseURL`) en `LLMConfigStore.resolve(for:base:)` / `isEnabled(for:)` / `saveAPIKey(_:for:)`. Harde kostenblokkade (`LLMError.featureDisabled`) bovenaan `complete`, `completeWithUsage` en `chat`.
- **Alle 7 aanroepplekken gekoppeld:** `DJHost` (incl. `hostCfgTag` in cache-key), `SmartMixGenerator`, `MixScheduler`, `AlbumRecommender`, `Routes+Mixes` (prompt-analyse valt netjes terug zonder AI), `AIPicksProducer`/`RoonClient+Discovery` (slaat AI-picks + Ollama-warmup over als `discovery` uit staat) en `ChatDJSession`.
- **API & Instellingen:** `GET`/`POST /api/config` exposeert `llm_features` en `llm_provider_keys` (nooit ruwe keys) en accepteert `llm_provider_api_keys`. Webapp (`settings.js`, `i18n.js`, `style.css`) en macOS `AnalyzerSettingsView.swift` tonen voor alle 6 functies een toggle, taakuitleg (*wat wordt gevraagd / wat is nodig*), provider- en modelkeuze (incl. prijzen uit `ModelCatalog`).
- **Turntable overlay & cache-bust:** `.stage > .st-top, .stage > .st-foot { position: relative; z-index: 10; }`, `.st-main { isolation: isolate; z-index: 1; padding-top: 24px; }`, `.st-arm { top: 2%; height: 62%; }` en `/style.css?v=3.10.0` in `index.html`.
- **Bewijs:** CSS/JS OK, `i18n.js` 32/32 EN/NL, `check-localization.sh --strict` 0 missend/wees/geïnterpoleerd op 1.629 keys, SwiftLint 0 nieuwe waarschuwingen, `swift build -Xswiftc -strict-concurrency=complete` groen, `ListeningRoomTests` + `UnifiedAPITests` + `EditorialClientTests` + `LLMUsageTests` + `LLMToolCallingTests`: **63/63** (1 opt-in skip, 0 fouten; incl. `testLLMFeatureRoutingOverridesProviderModelAndDisablesCalls`).

**2026-12-29, branch `feat/audit-upgrade-3.8`: analyzer 3.9.3 — optionele eigen opslaglocatie (`enrichment.db`) voor alle verrijking (MusicBrainz, Discogs, Last.fm, Wikipedia) met automatische migratie + stage-layoutfix (`3.9.2`).**
- **Eigen opslaglocatie (`EnrichmentStore` in `LibraryEnrichment.swift`):** `EnrichmentConfig.storagePath` (`""` = standaard `library.db`, anders eigen bestand of map met `enrichment.db`). Bij wijziging valideert en opent `EnrichmentStore` de doel-database (WAL) en migreert `artist_enrichment`, `album_enrichment` en `editorial_cache` (`dj_%`) automatisch met `INSERT OR IGNORE` (zonder brondata te verwijderen).
- **Volledige routering:** `DJHost` gebruikt nu `cachedEnrichmentEditorial`/`saveEnrichmentEditorial`; `GET /api/config` en `GET /api/enrichment/status` melden `storage_path`/`enrichment_resolved_path` en `db_bytes`/`enrichment_db_bytes`. Webapp (`settings.js`, `i18n.js`) en macOS `AnalyzerSettingsView.swift` (incl. `NSOpenPanel`-mapkiezer) bieden een veld + terug-naar-standaard knop.
- **Stage-layoutfix (`3.9.2`, commit `36b4970`):** `.stage > .st-top, .stage > .st-foot { z-index: 4; }` en compactere `.st-art` (`min(100%, 38vh, 420px)`) / `.st-host` (`max-height: 18vh; overflow-y: auto`), zodat de draaitafel nooit meer voor de menu-opties staat.
- **Bewijs:** `node --check` OK, `i18n.js` 25/25 EN/NL, `check-localization.sh --strict` 0 missend/wees op 1.613 keys, SwiftLint 0 waarschuwingen, `swift build -Xswiftc -strict-concurrency=complete` groen, `ListeningRoomTests` + `UnifiedAPITests` + `EditorialClientTests` + `MaintenanceTests`: **58/58** (1 opt-in skip, 0 fouten; incl. `testCustomEnrichmentStorageMigratesAndStoresWikiAndMetadata`).

**2026-12-29, branch `feat/audit-upgrade-3.8`: analyzer 3.9.1 — onbeperkte achtergrondverrijking (hele bibliotheek, nooit verlopen), live voortgangsbewijs, Discogs/MB miss-cache en NL DJ-host betrouwbaarheid.**
- **Onbeperkt bereik & bewaartermijn:** `EnrichmentConfig` kreeg `scope` (`all` = hele bibliotheek zonder de oude 120-rijen limiet / `favorites` = top 250) en `ttlDays` (standaard `0` = onbeperkt, verloopt nooit). `DatabaseManager.cachedEditorial(maxAgeDays:)` slaat bij `<= 0` de TTL-check over en `runHousekeeping` laat `dj_%`-rijen staan bij onbeperkte retentie.
- **Achtergrondvoortgang & miss-cache:** Nieuwe `LibraryEnricherStatus`-actor + `GET /api/enrichment/status` (live `running`, `current_target`, `artists_enriched`/`artists_total`, `albums_enriched`/`albums_total`, per-bron tellers, `last_error`, `recent_log` en `TaskScheduler`-status). `DiscogsClient.lookupAlbumInfo` onderscheidt `.found`/`.notFound`/`.unavailable`, zodat niet-gevonden albums de batch niet blokkeren. Achtergrondtaak `library-enrichment` start na 60 s (i.p.v. 25 min), verrijkt per 25 (elke 2 min zolang er werk is), warmt ook Wikipedia voor, en start direct bij opslaan van `background`-modus.
- **DJ-host NL & UI:** `maxTokens` voor `.host` verhoogd van `1200` naar `2200` (voorkomt thinking-truncatie bij `mistral-5-flash`) + prompt-instructie om rangtelwoorden (`vijfde`/`vierde`) als woord te houden. Webapp (`settings.js`, `i18n.js`) en macOS `AnalyzerSettingsView.swift` kregen Bereik, Bewaartermijn, `Last.fm (Pro)`-label en live verrijkingspaneel (5 s auto-poll).
- **Bewijs:** `node --check` OK, `i18n.js` 22/22 EN/NL, `check-localization.sh --strict` 0 missend/wees op 1.610 keys, SwiftLint 0 waarschuwingen, `swift build -Xswiftc -strict-concurrency=complete` groen, `ListeningRoomTests` + `UnifiedAPITests` + `EditorialClientTests` + `MaintenanceTests`: **57/57** (1 opt-in skip, 0 fouten; incl. 2 nieuwe tests).

**2026-12-29, branch `feat/audit-upgrade-3.8`: analyzer 3.9.0 — optionele, zelf kiesbare bibliotheekverrijking (Wikipedia, MusicBrainz, Discogs, Last.fm) voor AI én `Facts`-modus.**
- **Opslag & bronnen (migratie `v61_library_enrichment`):** Nieuwe tabellen `artist_enrichment` en `album_enrichment` met merge per bron (90 dagen cache). Uitbreidingen in `MusicBrainzDiscoveryClient.artistProfile` (herkomst, actieve jaren, bandleden, `isPaused()`), `DiscogsClient.albumInfo` (label, land, stijlen, credits, notes) en `LastfmClient.getArtistDetails` (luisteraars, bio, vergelijkbare artiesten).
- **Orkestratie & keuze (`LibraryEnrichment.swift`):** `EnrichmentConfig` (`off` / `onDemand` / `background` + aparte schakelaars voor Wikipedia, MusicBrainz, Discogs en Last.fm), `LibraryEnricher.enrich`/`enrichBatch`, en achtergrondtaak `library-enrichment` in `ListeningRoomJobs` (alleen actief bij `background`). Uitschakelen van een bron stopt weergave direct.
- **DJ-host (met én zonder AI):** `DJHost` gebruikt `EnrichedFactBundle.factSentences` nu ook in `Facts`-modus (`ai: false`, zonder LLM-aanroep) en geeft alle verrijkte notities + `discogsNotes`/`lastfmBio` mee in `Warm`/`Expert`/`Night` (`cacheTag`, `clearCache()`).
- **Instellingen & API:** `GET`/`POST /api/config` (geheimen lekken niet, alleen `has_discogs_token`/`has_lastfm_api_key` + cached aantallen), `POST /api/enrichment/run`, en nieuwe secties in Webapp (`settings.js`, `i18n.js`) en macOS `AnalyzerSettingsView.swift`.
- **Bewijs:** `node --check` OK, `i18n.js` 11/11 EN/NL, `check-localization.sh --strict` 0 missend/wees op 1.603 keys, SwiftLint 0 waarschuwingen, `swift build -Xswiftc -strict-concurrency=complete` groen, `ListeningRoomTests` + `UnifiedAPITests` + `EditorialClientTests`: **41/41** (1 opt-in skip, 0 fouten; incl. 3 nieuwe tests).

**2026-12-29, branch `feat/audit-upgrade-3.8`: analyzer 3.8.4 — inhoudelijkere AI DJ-host (Wikipedia-achtergrond + lokaal label/genres).**
- **Achtergrondfeiten (`DJHost.liveContext`):** AI-stijlen (`Warm`, `Expert`, `Night`) halen naast de eigen bibliotheekfeiten nu parallel Wikipedia-samenvattingen op voor nummer, album (niet bij compilaties) en artiest (5 s timeout via `WikipediaClient`, 30 dagen cache incl. negative cache in `editorial_cache` als `dj_song`/`dj_album`/`dj_artist`), aangevuld met `track_audio_features.label` en top 3 genres (`track_genres` → `track_mb_genres` → `track_deezer_genres`). Disambiguatie- en relevantie-checks (`summaryLooksMusical`, `summaryMentionsArtist`, `trimExtract`) weren verkeerde artikelen.
- **Verhaal & vangnet:** Met achtergrondnotities vragen `Warm`/`Expert`/`Night` nu om 2–3 natuurlijke zinnen (~35–65 woorden) rond het interessantste echte feit, zonder verzinsels. `isTrue(_:to:)` verruimt de lengte naar 15–520 tekens, blijft elk getal hard afdwingen tegen feiten + notities, en laat de strikte hoofdlettercheck alleen vallen wanneer vertaalde Wikipedia-notities aanwezig zijn. Cache-key bevat `"v2"`.
- **Webapp:** `nowplaying.js` toont `'…'` tijdens het laden (en leest `'…'` niet voor) en `style.css` geeft `.st-host` iets meer ruimte (`54ch`).
- **Bewijs:** `node --check` OK, `check-localization.sh --strict` 0 missend op 1.597 keys, SwiftLint 0 waarschuwingen, `swift build -Xswiftc -strict-concurrency=complete` groen, `ListeningRoomTests` + `UnifiedAPITests` + `EditorialClientTests`: **38/38** (1 opt-in skip, 0 fouten; incl. 2 nieuwe tests).

**2026-12-29, branch `feat/audit-upgrade-3.8`: analyzer 3.8.3 — 4 audit-verbeteringen (duo-artiesten & cooldown, strakkere `build`-boog, remix-filter & eigen-bibliotheek jaartallen, `runs.jsonl` momenttitel).**
- **Artiest-spreiding & duo's:** `TrackIdentity.creditedArtists(_:)` splitst samenwerkingen (`feat.`, `&`, `+`, `and`, `,`, `;`, `/`, `×`) en laat begeleidingsbands (`& His ...`, `and the ...`, `+ The ...`) heel. `ListenerBalance`, `VarietyEngine` (`artistPenaltyPerRun` `0.6 → 1.0`, `artistPenaltyMax` `2.0 → 4.0`, `artistOlderFactor` `0.5 → 0.6`, nieuwe `recentArtists(from:withinHours:)`) en `MixSelection` gebruiken nu alle gecrediteerde artiesten; geplande mixen krijgen een zachte 24-uurs artiest-cooldown (met `wantCount * 8`-vangnet).
- **Song-level `avoid` & `recentlyHeard`:** compilatiekopieën (`songKey`) omzeilen niet langer `leaveOutKeys` of de 14-daagse luisterhistorie.
- **Remix-filter & eigen-bibliotheek jaartallen:** `TrackIdentity.looksLikeRemix(title:)` weert clubmixen/remixes/diskomiks/dubs/extended edits in `SmartMixGenerator` tenzij de prompt erom vraagt (`MixSelection.asksForRemixes`). `takeOriginalYearsFromReleaseDates()` vult `track_original_year` nu ook lokaal aan uit eerdere eigen edities (`source = 'library'`) en ruimt alleen nog op bij `HAVING MAX(t.year) <= oy.year`.
- **Strakkere `build`-boog & lognaam:** `targetEnergy` dempt de wave aan begin en eind (`sin(fraction * .pi)`), `arcPenalty` is convex (`d * 2.0 + d * d * 4.0`), en `orderByFlow`/`smoothed` houden rekening met gecrediteerde artiesten. `runs.jsonl` logt nu de nieuwe opgeloste momenttitel i.p.v. de vorige.
- **Bewijs:** SwiftLint 0 nieuwe waarschuwingen, `check-localization.sh --strict` 0 missend op 1.597 keys, `swift build -Xswiftc -strict-concurrency=complete` groen, `RoonProtocol` 12/12, `RoonSage` **1.403/1.403** (10 opt-in skips, 0 fouten; incl. 8 nieuwe tests), release build `RoonSageAnalyzerApp` groen (111,84 s).

**2026-12-29, branch `feat/audit-upgrade-3.8`: analyzer 3.8.2 — AI-playlistkwaliteit (CLAP moods/valence, timbre-cues, multi-anchor retrieval, CLAP sonic flow).**
- **Dekking gecontroleerd op de echte database:** `plex::` heeft al **76.328 / 76.357 (99,96%)** CLAP-embeddings, CLAP-moods en gekalibreerde attributes (`valence` AUC 0,842, `energy` AUC 0,917); `plex_moods` dekt maar **14.083 / 76.357 (18,4%)**. De 29 resterende Plex-rijen zijn o.a. `.opus`, testsignalen en kapotte bestanden.
- **Vier verbeteringen:**
  - `MoodCalibration` uitgebreid met `init(moodDictionaries:)`, `topMoods(_:limit:zFloor:)` en `uncalibratedTopMoods(_:limit:floor:)`.
  - `UnifiedTrackMeta` kreeg een snelle flat-JSON-parser (`parseFlatDoubleMap`, incl. negatieve/scientific floats met `JSONSerialization`-fallback) plus `attributes` en `floatMoods`.
  - `SoundAffinity.bonuses(queries:)` gebruikt nu multi-anchor retrieval (`0.7 * maxSim + 0.3 * meanSim`) per unit-genormaliseerde query i.p.v. één gemiddelde vector.
  - `SmartMixGenerator`: valt zonder `plex_moods` terug op gekalibreerde CLAP-moods (`buildMoodCalibration`, `clapMoodTargets`) en stuurt op `valence`; geeft `valence` (`v0`–`v10`), `acoustic`/`electronic`, `instrumental` en gekalibreerde CLAP-moods mee in `candidateLines()` + `curatorPrompt()`; en neemt CLAP-cosinusafstand (`sonicWeight = 0.8`) mee in `orderByFlow()`/`smoothed()` met `sonic_avg_sim` in de run-trace.
- **Bewijs:** SwiftLint op de 4 bronbestanden 0 waarschuwingen, `check-localization.sh --strict` 0 missend op 1.597 keys, `swift build -Xswiftc -strict-concurrency=complete` groen, `RoonProtocol` 12/12, `RoonSage` 1.394/1.395 in volledige run (enige fout was tie-telling in nieuwe test, daarna 1 vector/facet), daarna `UnifiedMixTests` 51/51 + `ListeningRoomTests` 19/19 (1 opt-in skip) groen, release build `RoonSageAnalyzerApp` groen (110,62 s).

**2026-12-28, branch `feat/audit-upgrade-3.8`: analyzer 3.8.1 — audit-upgrade (stabiliteit, HTTP-beveiliging, unified brand, mobiele nav, SwiftUI-polish & `RoonSageLocalization`), live op de mini.**
- **Live gezondheid hersteld (`degraded` → `healthy`, `alerts: 0`, `uiHitches: 0`):** `MainThreadWatchdog` gebruikt nu `SuspendingClock` + wake-jump guard (>1.500 ms gap reset `sentPing`); `FeatureStore.stats(maxAge:)` heeft single-flight coalescing (`statsFlightLock`, `maxAge: 0` forceert altijd verse scan); `AnalyzerModel` cachet `llmConfigured`/`llmModelLabel` off-main i.p.v. `LLMConfigStore.load()` in SwiftUI `body`; `ListenBrainzRecsError` vervangt ruwe `NSURLErrorDomain error -1011` door leesbare HTTP-statusmeldingen.
- **HTTP-beveiliging op MacStatus-niveau:** `/js/boot.js` (externe anti-FOUC theme-loader, nul inline `<script>`), centrale `securityHeaders(forContentType:)` in `LibraryShareServer` + `HTTPServer` (`Content-Security-Policy` met `script-src 'self'`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`, `COOP`, `CORP`, `Permissions-Policy`, `nosniff`), en `Sec-Fetch-Site: cross-site` → `403` CSRF-guard.
- **Design & UX:** Gedeelde design tokens met MacStatus (`tools/tokens.json`), nieuw unified indigo-violet waveform+spark icoon (`icons/icon.svg` + gerenderde PNG's), mobiele bottom-nav van 7 naar 5 ruime tabs (`11px`, `44px` tap height) + toegankelijk `#mob-more-menu`, `body.has-roon-bar` + `--player-h` bottom clearance, volledige `:focus-visible`-outlines.
- **macOS Analyzer-app polish:** Locale-consistente `AnalyzerFormatters.number/bytes/localTime`, `DashboardView` zonder `"· 0 issues"` bij 0 issues + gecachte LLM-status, `DiagnosticsView` met uitgelijnde SwiftUI `Grid`-tabel en lokale tijdstempels, en `Check`/`Controleer`-knop bij voltooide pipeline-stappen.
- **Architectuur & hygiëne:** `Localization.swift`, `LogConsoleView.swift` en `Resources/` verhuisd naar gedeeld target `RoonSageLocalization` (`RoonSageAnalyzerApp` linkt `RoonSageUI` niet meer); `PipelineCoordinator` in `AnalyzerCore` gekoppeld; los `.coverage.claude.*`-bestand weg; 31 al gemergde lokale branches opgeruimd.
- **Bewijs:** `swift build -Xswiftc -strict-concurrency=complete`, `swift test` (1.390 tests groen incl. nieuwe header/CSRF/ListenBrainz-tests), `check-localization.sh --strict` (0 missend op 1.597 keys), `deploy-analyzer-local.sh 3.8.1` (backup `.bak-3.8.0-20261228154948`), live `:5766/health` `alerts: 0`, `:5766/diagnostics` `healthy`, `:5767/` alle security headers, `/js/boot.js` & `/icons/icon.svg` `200`, cross-site `POST` `403`.

**2026-12-28, PR #57 (gemerged als `b22bc54`; PR #56 gesloten, zat erin): analyzer 3.7.1, openbaar uitgebracht en draait op de mini.**
- Vraag van de user: "Waarom heb je maar 54 duizend geanalyseerde nummers?" De kaart telde elk nummer één keer en liet live-opnames weg; en 5.244 Plex-nummers vonden hun analyse niet, omdat Plex de albumartiest als naam gebruikt en de analyzer de artiest uit het bestand.
- `DatabaseManager+FileLinks.swift` koppelt op bestandspad (ook tweede exemplaren, via `known_twins`), bewaard in `track_file_links` (migratie `v60`), want `ingestPlexTracks` zet bij elke import de sleutel van Plex terug. Loopt mee in `feature-sync`.
- RESULT live: Plex-nummers met analyse 70.963 → 76.207 van 76.325, ook na een Plex-import; 4.200 dubbele `local`-rijen weg. De laatste 118 waren vrijwel allemaal beschadigde bestanden; 89 daarvan zijn op 28-12 vervangen door dezelfde opname van Qobuz (`~/soulsync/tools/vervang-geluid.py`, buiten deze repo) → nu 76.298 van 76.325.
- Kaart: kolom `live`, tellers `analysed` en `total`, knop Live-opnames; `/api/dj/set` met `track_keys` laat live-opnames toe.
- Bewijs: `check-local.sh` op `b0f8463` alles groen, 1390 tests (10 skipped). Vorige app: `.bak-3.7.0-20261228095315`, databasekopie `RoonSage/backups/library-pre-3.7.1.db`.
- Release `analyzer-v3.7.1` gecontroleerd: controlegetallen van DMG en CLI kloppen, Docker-image `3.7.1` voor amd64 en arm64. CI op `main` groen. SwiftLint viel eerst uit omdat GitHub geen Mac vrij had; opnieuw starten was genoeg.
- `/api/sonic/galaxy` wordt 15 minuten bewaard: na `feature-sync` lopen de aantallen op de kaart dus even achter.

**2026-12-28, PR #55 (gemerged als `095c5e9`): analyzer 3.7.0, openbaar uitgebracht — de luisterkamer (ideeën uit SUB/WAVE; opdracht user: "Doe echt alles").**
- Vijf delen: Nu speelt op volledig scherm (`js/nowplaying.js`), sterrenkaart (`js/galaxy.js`, `Sonic/SoundMap.swift`), DJ-regel (`DJ/DJHost.swift`), weekrooster met vanzelf starten (`js/schedules.js`, `MixScheduler` `play_zone`), betere volgorde, echte jaartallen en eindes (`SmartMixGenerator.smoothed`, `DJ/MixFit.swift`, `Database/OriginalYears.swift`, `EndingAnalyzer`). Routes in `Routes+ListeningRoom.swift`, migratie `v59`.
- Achtergrondtaken in `ListeningRoomJobs`: `sound-map` (6 u), `original-years` (24 u, 300 albums per ronde), `track-endings` (6 u).
- Bewijs: 1386 tests (CI), 10 skipped, 0 fouten; strikte build exit 0; schermen bekeken op een kopie van de echte bibliotheek (telefoon en desktop, licht en donker, NL en EN).
- UNVERIFIED: vanzelf starten in een echte Roon-zone (alleen met tests gecontroleerd).
- UITGEROLD op de mini op 28-12 (vorige app: `.bak-3.6.0-20261228002259`, databasekopie: `RoonSage/backups/library-pre-3.7.0.db`). Live gezien: kaart met 54.312 nummers, DJ-regel met AI, 2.450 jaartallen, ~440 eindes; de eindes lopen nog ongeveer een dag door, de jaartallen langer.
- Meegerepareerd: `TaskScheduler.drive` draaide zonder pauze rond als een taak met de hand gestart was vlak voor hij aan de beurt kwam (een hele kern, andere taken stonden stil).
- Release `analyzer-v3.7.0` gecontroleerd: controlegetallen van DMG en CLI kloppen, Docker-image `3.7.0` en `latest` openbaar op te halen voor amd64 en arm64.
- MacStatus gebruikt dezelfde routes (`/api/sonic/galaxy|tracks`, `/api/dj/fit|host|set`, `/api/lyrics`, `play_zone`): een wijziging daaraan raakt ook dat dashboard en de iPhone-app.
- Beperking: voorlezen kan alleen op het apparaat met de webpagina, niet via de Roon-speakers.

**2026-12-27, PR #54 (gemerged als `4a7c98b`): vier fouten van de Codex-review opgelost; 3.6.0 openbaar uitgebracht en gecontroleerd (DMG, CLI, Docker-image voor beide architecturen).**
- `ROONSAGE_PORT` werkte niet (`RoonClient.librarySharePort`), event-streams bleven op Linux hangen (`LinuxHTTPServer` annuleert nu bij sluiten), stap `attributes` ontbrak in `HeadlessAnalyzerService`, en het tuningformulier verloor invoer bij elke verversing (`tuningDirty`, `#an-live`).
- `docker.yml` bouwt amd64 en arm64 elk op een eigen runner en draait `native/scripts/smoke-docker.sh`; pas als beide slagen krijgt het image een tag. Docker heet in de docs een bèta.
- 3.4.0, 3.5.0 en 3.5.1 zijn getagd maar nooit uitgebracht (geen vrije Mac bij GitHub, of geannuleerd); 3.6.0 bevat ze.

**2026-12-27, branch `feat/webapp-analyzer-docker`: analyzer 3.6.0 — WebApp Library Analyzer & Multi-Arch Linux Docker (`roonsage-server`).**
- **Fase 1 (live op de mini, commit `d09db9a`):** Volledig **Library Analyzer**-tabblad (`#analyzer`) in `RoonSageWebApp` (11 stages, ringmeters, start/pause/resume/re-analyze, probleembestanden + retry, devices/QR-koppeling met gemaskeerde `token_hash`, diagnostiek en back-up/vacuum/reset), plus `Routes+Analyzer.swift` (`/api/analyzer/overview|action|devices*`), `i18n.js` 585/585 EN/NL en `UnifiedAPITests`. Uitgerold op `/Applications/RoonSage Analyzer.app` (`3.6.0`, `plex_roon` behouden, `84.931` tracks, CLAP ready, `alerts: 0`).
- **Fase 2 (gedeelde Swift-codebase op Linux + Docker):** `roonsage-server` executable (`RoonSageServer`), `COnnxRuntime` + `convert_clap_to_onnx.py`, pure-Swift `vDSP_*` / FFT / `OSAllocatedUnfairLock` / `autoreleasepool` shims (`PlatformCompat.swift`), `ffmpeg`/`ffprobe` decoder & metadata-reader, polling `FolderWatcher`, SwiftNIO HTTP (`:5766`/`:5767`) en WebSocket (`MOO/1`) transports, `Dockerfile` (incl. SQLite 3.48.0 met `FTS5` + `SNAPSHOT` en ONNX Runtime `1.20.1`), `docker-compose.yml`, `.github/workflows/docker.yml` en `docs/DOCKER.md`.
- **Docker end-to-end bewijs (OrbStack `linux/arm64`):** `roonsage:test` gebouwd (`exit 0`), `ldd` schoon, `/api/livez` + `/api/health` (`3.6.0`, `library_mode: roon`) + static `HEAD` (`/`, `/style.css`, `/themes.css`, `/js/analyzer.js`) allemaal `200 OK`, echte FLAC-scan via `start_pipeline` → `:5766/health` `tracks: 1`, `/api/analyzer/overview` `stats.total: 1`, `:5766/features` geeft Camelot/BPM/energy/loudness terug, `local_addresses: ['192.168.215.2']`, en `docker stop` → `EXIT_CODE=0` (`roonsage-server shutting down gracefully…`). macOS regressie: `roonsage-server` build OK, `RoonSageCoreTests` 1.364/1.364 (9 skipped, 0 fouten, CLAP golden cosine `0.99999976`), `check-localization.sh --strict` 0/1.592 missend.

**2026-12-27, branch `fix/serve-webapp-themes-and-fonts`: analyzer 3.5.1 — `/themes.css` & `/fonts/*` static route fix.**
- Live check op `3.5.0` ving een 404 op `/themes.css` en `/fonts/*.woff2` (`LibraryShareServer.swift` allowlist). Toegevoegd inclusief live `HEAD`-regressietest in `UnifiedAPITests`.

**2026-12-27, branch `feat/macstatus-design-ai-focus`: analyzer 3.5.0 — Flagship design system & AI-first webapp (gemerged `#52` → `edd4418`, opgevolgd door `3.5.1`).**
- **Design system:** Zelfgehoste OFL-fonts (*Instrument Sans*, *Jost*, *Spline Sans Mono*), 6 thema's (`themes.css`: *Midnight*, *Sunset Amber*, *Aurora*, *OLED Black*, *Daylight*, *macOS Silver*), 244px zijbalk met live AI Engine-kaart, glazen bovenbalk met AI-pil & `⌘K`-opdrachtenpalet, spotlight-hovergloed, dialogen met `@starting-style` + `transition-behavior: allow-discrete` + Safari-fallback, en vernieuwde glazen Now Playing-balk.
- **AI-focus:** Vernieuwde **AI Studio** (`#maken`), nieuw **AI Music Discovery**-tabblad (`#ontdekken`, gekoppeld aan `/api/discovery/*` en 30s audiofragmenten), **Sonic AI** (`#zoeken`) met themagevoelige 2D-klankkaart, **AI Taste**-hero met gloeiende `AUC`-ringmeter, live 30-dagen **AI Usage & Costs**-grafiek in Instellingen (`/api/usage`), plus **AI Curator**-kaart en **Open AI Webapp**-knop in macOS `DashboardView`.
- **Bewijs:** 5 nieuwe geanonimiseerde Engelse screenshots (`docs/images/webapp/`), `i18n.js` EN/NL 100% gelijk, `check-localization.sh --strict` 0 fouten, `README.md`/`README.nl.md` AI-first bijgewerkt.

**2026-12-27, branch `feat/roon-community-readiness`: analyzer 3.4.0 — Roon-only modus, EN+NL webapp, community cleanup (gemerged `#51` → `32aa693`, tag `analyzer-v3.4.0`).**
- **LibraryMode (`roon` / `plex_roon`):** Expliciete keuze in onboarding, macOS Instellingen → Koppelingen en Webapp Instellingen (`/api/config` `library_mode`). Bestaande Plex-installaties (zoals de mini) blijven automatisch op `plex_roon`; verse installs starten op `roon` (M3U8-playlists + lokale albumhoezen via `AnalyzerBridge.artworkData`, geen Plex nodig).
- **Webapp EN + NL:** `RoonSageWebApp` volledig vertaald (`js/i18n.js`, browsertaal-detectie, schakelaar in Instellingen), lokale artwork-ondersteuning zonder `plex::`-prefix.
- **Neutrale defaults:** `TimeZone.current`, weer uit tot coördinaten zijn ingevuld (geen De Bilt/`Europe/Amsterdam` meer), `playlistLanguage` volgt systeemtaal, `MixError` tweetalig + `.noPlaylistDestination`.
- **Publieke afwerking:** 4 geanonimiseerde Engelse webapp-screenshots (`docs/images/webapp/`), dode `RoonSage.app`-bestanden verwijderd (`Sources/RoonSage/`, `build-release.sh`, `release-macos.yml`), dode privé-links naar `MacStatus` uit publieke docs gehaald, release-notes in `release-analyzer.yml` bijgewerkt en **Open Webapp** knop in onboarding.

**2026-12-27: analyzer 3.3.1 (draait op de mini; gepusht en getagd als `analyzer-v3.3.1`).** `/api/roon/now` en SSE `roon_now` gaven de positie van de laatste nummerwissel; nu via `zonesWithLiveSeek`, en `roonNowDigest` negeert `position`. 1358 tests (9 skipped, 0 fouten), live positie loopt op.

**2026-12-27: analyzer 3.3.0 — live SSE, audio-streaming, covering indexes, AppKit menubar & geheugenbescherming (draait op de mini; lokaal gecommit).**
- **API & MacStatus-koppeling:** `GET/HEAD /api/audio/*` (512 KB chunked streaming, HTTP Range `200`/`206`/`416`, optionele `?format=aac|opus&bitrate=` transcoding), `GET /api/events` alias naast `/events` met live `event: roon_now` / `mix` / `discovery` / `analyzer`, `GET/PUT /api/wish` (migratie `v58_wish_state`), `album_key` + `art_url` in `GET /api/results`, `GET /api/analyzer/progress`, `GET /api/analyzer/unreadable`, `POST /api/analyzer/pause|resume`, en `GET/HEAD`-forward voor `/api/discovery/recommendations|run-status|fragment` en `/api/system/tasks`.
- **Prestaties & geheugen:** Covering expression indexes `idx_tf_stats_cover` (integer `CASE WHEN`-expressies → 0 tabelreads; warm `~30 ms` i.p.v. `4.205 ms`), `idx_tf_key_progress` (0 tabelreads voor `/api/analyzer/progress`, live `50 ms`) en `idx_tl_found` op `track_lyrics(found)` (0 tabelreads; `1,4 ms` i.p.v. `83–1.396 ms`), dynamische `stats(maxAge:)` (5 s actief / 30 s rust), `MainThreadWatchdog` 5 s opstartmarge (0 valse bootstrap-hitches), incrementele `local_feature_sync_at`-cursor, en `DispatchSource` memory-pressure monitor (soft cache evict bij 1.500 MB, hard auto-pause bij 2.500 MB, resume onder 1.200 MB).
- **Menubar-fix (macOS 27.4):** SwiftUI `MenuBarExtra(isInserted:)` veroorzaakte op macOS 27.4 een oneindige menurecursie (107% CPU, 3,1 GB RAM, 121 UI-stalls). Vervangen door AppKit `NSStatusItem` + `NSPopover` met directe instelling (`analyzer.showMenuBarIcon`).
- **Bewijs (live op 27-12):** `RoonProtocol` 12/12, `RoonSage` 1.356/1.356 (9 skipped, 0 fouten; `AnalyzerV2ImprovementsTests` 7/7 incl. `idx_tf_stats_cover` & `idx_tl_found`), `check-localization.sh --strict` 0 missend op 1.611 keys, `deploy-analyzer-local.sh 3.3.0` (`bak-3.3.0-20261227105618`), `:5766/health` `status: "ok"`, `84.916` tracks, `clapReady: true`, **`alerts: 0`**, `:5766/diagnostics` **`overallStatus: "healthy"`**, `uiHitchCount: 0`, `slowOperationCount: 0`, `db:stats` avg `118,5 ms` / max `187,0 ms` (`0 slow`), `:5767/health` (`111.072` tracks), `GET /api/audio/92183` Range `206`, `pause`/`resume` `200`, `SSE roon_now` live.

**2026-12-26, branch `feat/ai-usage`: analyzer 3.2.0 — verbruik van de AI (draait op de mini; nog geen openbare release).**
- `LLMClient.send` telt elk antwoord in `logs/runs/usage.jsonl` (`LLMUsage`); `GET /api/usage?days=` telt op per dag, model en doel. MacStatus toont het bij Muziek > Beheer. Mistral's eigen usage-API is alleen voor Enterprise.
- Regels met `estimated` zijn eenmalig teruggerekend uit de mixlogs van MediaSage en RoonSage (19 t/m 26-12).
- Prijzen van Mistral nagelopen: Medium 3.5 kost 1,50/7,50 (stond op 0,40/2,00), is vervangen door Large 4 en verdwijnt op 30-04-2027.
- **Model op de mini: `mistral-5-flash`.** Proef met twee vaste wensen en 2.000 kandidaten, per mix: Flash $0,02 (4/4 gelukt), Medium $0,125, Large 4 (effort `low`) $0,09 en 3 tot 4 minuten, DeepSeek V4.1 Flash $0,036, GLM 5.3 Flash $0,015 maar slordig Nederlands en minder eigen smaak, Small 4 $0,012 en onsamenhangend, Nano $0,012 maar 1 van 2 mislukt (blijft denken).

**2026-12-26: analyzer 3.1.0 — Ontdekken vernieuwd (PR #47, gemerged; draait op de mini; openbaar uitgebracht als `analyzer-v3.1.0`, met 3.0.3 erin).**
- Twee groepen (`section`: `new`/`missing`), één tip per artiest, 24/16 van 40. Ook andere uitgaven tellen als bezit (`AlbumEdition`). Een getoonde tip blijft drie weken weg (`discovery_shown`, migratie `v57`).
- Duimen (`discovery_votes`) sturen startpunten, genres en bronnen. De reden komt uit feiten (`DiscoveryReason`); `DiscoveryExplanations` (LLM) is weg.
- `GET /discovery/fragment?id=` voor het luisterfragment (Deezer-adres, een kwartier geldig). Deezer's nummerzoeker mist hele artiesten; daarom daarna via de artiestpagina.
- `run-status` meldt nu echt `running`. MusicBrainz geeft hier vaak 503 (SoulSync vraagt vanaf hetzelfde adres): een ronde wacht een pauze af, vraagt onbeantwoorde namen nog eens en gaat na 4 minuten door met wat bekend is.
- ListenBrainz geeft de populariteit van albums alleen nog met een token; zonder token kiezen we op Deezer-fans.
- **Bewijs (ronde 107, 26-12):** 38 tips (21/17), 0 al in bezit, 0 eerder getoond, 50 van 55 beluisterd, 11 van de AI, 8 minuten.
- Binnenhalen doet MacStatus zelf, via het Lidarr-adres van SoulSync (`/lidarr/api/v1/album`, instelling `lidarr_compat.enabled`).

**2026-12-26, branch `fix/diagnostics-mb-genres-and-stats`: analyzer 3.0.3 — `mb_genres`-taxonomiestop en `db:stats`-cache.**
- `GenreEnricher.buildTaxonomy` stopt na 3 opeenvolgende `nil`-antwoorden van `parentGenres` (voorkomt ~1,5 uur zinloze 1 req/s calls) en meldt voortgang in fase C (`report(force: true)` bij start + `enrich.checked + enrich.albums` in `updateStageTelemetry`).
- `FeatureStore.stats(maxAge:)` hergebruikt recente tellingen (`analyzerHealth`: 30 s, `refresh()`: 5 s; mutaties blijven `maxAge: 0`).

**2026-12-26, branch `docs/audit-readme-macstatus`: audit, README/titels bijgewerkt voor v3.0 en MacStatus gelinkt.**
- `README.md`, `README.nl.md`, `SETUP.md`, `native/README.md`, `docs/API.md`, `CHANGELOG.md` en `docs/STATE.md` bijgewerkt van v2.1/losse clients naar v3.0 Unified Server + Audio Analyzer + Webapp (`analyzer-v3.0.2`), met wederzijdse links naar `Georgemvp/MacStatus`.
- Live check `analyzer-v3.0.2` op de mini: `84.915` tracks, `clapReady: true`, Taste v2 AUC `0,853`, maar `/diagnostics` meldt `degraded` (`stage_stalled: mb_genres` en trage `db:stats`).

**2026-12-26, branch `fix/playlist-cover-art`: analyzer 3.0.2 — hoezen van geplande playlists.**
- De planner gaf `uploadCover` hoessleutels (`plex::174035|artiest…`) in plaats van albumsleutels; geen enkele hoes werd gevonden en Plex kreeg een zwart vlak met de naam. `MixScheduler.coverAlbums` leest beide vormen; zonder één plaatje wordt er niets geüpload.
- Een hoes met de hand opnieuw maken: `POST /api/schedules/<id>/cover`.
- Nieuw voor MacStatus: `POST /api/discovery/accept|reject|run` en `POST /api/system/tasks/<naam>/run` (`LibraryShareServer.dashboardRoute`). Zonder `/api` vraagt loopback een token; `/discovery/play`, `/command` en `/settings` blijven bewust dicht.

**2026-12-25: analyzer 3.0.1 — gemerged, uitgerold op de mini en de enige server.**
- **Stand:** de container `mediasage` is op 25-12 om 18:38 gestopt (niet verwijderd: `docker start mediasage` is de weg terug, maar zet dan eerst de vijf mixen uit). De vijf geplande mixen staan aan in RoonSage; de Dagdeelmix is die avond echt ververst. MacStatus kopieert geen ijking meer naar de analyzer.
- **Hersteld:** AI-fouten zijn zichtbaar in plaats van stil aangevuld; alleen Plex-nummers in een mix; Plex-import las sinds 17-12 "Audiobooks" (1.391) in plaats van "Music" (76.271); live-herkenning op hele woorden (migratie `v56`, ~2.600 nummers terug); demo's en studiotakes blijven eruit; verzoeklimiet niet meer voor eigen Mac.
- **Webpagina** opnieuw geschreven (5 tabs, telefoon en desktop, manifest en iconen). Bekijken zonder iets te wijzigen: een doorgeefserver die alles behalve GET tegenhoudt.
- **iPhone:** de losse RoonSage-app wordt vervangen door de MacStatus-app (repo MacStatus, `apps/ios`, zelfde bundle-id `com.roonsage.ios`), zonder speler. `native/iosapp` staat er nog.

**2026-12-25, branch `feat/unified-native-backend` (worktree `~/Projecten/roonsage-unified`): Unified native RoonSage backend + Webapp + Plex-first iOS app gebouwd (gemerged; uitgerold als 3.0.0 en daarna 3.0.1).**
- **Backend in Swift (`RoonSage Analyzer.app`):** Alle MediaSage-logica geport naar `RoonSageCore`/`AnalyzerCore`/`AudioAnalysis` (migraties `v52`–`v55`, `TasteModelV2`, `AffinityModel`, `ListenerBalance`, `ListenBrainzRecs`, `RoonPlayTracker`, `CalibrationTrainer`, `SmartMixGenerator`, `MixScheduler`, `DiscoveryCornerEngine`, `JourneyEngine`, `DutchSeasons`, `Dayparts`, `WeatherService`, `PlaylistCoverRenderer`, `RoonM3U8Exporter`, `RunInsightsEngine`, `UnifiedAPIRouter` op `:5767` + optioneel alias `:5765`).
- **Webapp:** Zero-build ES6 SPA gebundeld als `RoonSageWebApp` (alleen gelinkt door `RoonSageAnalyzerApp`).
- **iOS app (`RoonSageiOS`):** Plex artwork-fix (`plexArtworkRatingKey`), onboarding/import-race gefixt, `refreshTrackCount()` na Plex-sync, `UnifiedServerClient` + 4 tabs (`Bibliotheek`, `Mixen`, `Zoek` incl. `Op klank`, `Meer` incl. `Smaak & inzichten`).
- **Uitgefaseerd uit build-graph (bestanden bewaard in afwachting van akkoord):** losse macOS-client `RoonSage` uit `Package.swift`, `check-local.sh` en `native-tests.yml` gehaald.
- **Migratie & cutover:** `native/scripts/migrate-from-mediasage.py` (stdlib-only, default `--dry-run`) + `native/scripts/cutover-unified.sh` (niet automatisch uitgevoerd).

**Release 2026-12-25 (PR #39 + #40): analyzer-v2.2.0 — OPENBAAR op GitHub en UITGEROLD op de mini.** PR #40 haalde de oude Docker-webapp weg (nog in de git-geschiedenis).
Rapport: `native/docs/ANALYZER_AUDIT_2026-12-24.md` (18 punten opgelost, keuzes onder *Besloten*).
- **Live:** 2.2.0 sinds 2026-12-25 03:41 (commit `ccac8df`, `deploy-analyzer-local.sh 2.2.0`; de versie van vóór deze branch is `.bak-2.1.0-20261224234047`;
  databaseback-up van vóór de reparatie: `backups/analyzer-pre-names.db`). Zonder token vanaf het thuisnetwerk: 200; vreemde `Host` of `Origin`: 401.
- **Namen hersteld:** alle tags opnieuw gelezen, 92.007 → 84.865 rijen (7.150 dubbele weg); getal als artiest 7.520 → 4 (die bestanden bestaan niet meer); Plex-nummers met analyse 49.654 → 49.871.
- **Loopt vanzelf door:** ~43.400 nummers zonder genre bij MusicBrainz, in de eerste minuten 83% treffers. Volgen: `SELECT COUNT(mb_genres), SUM(mb_checked_at IS NULL) FROM track_features` op `analyzer.db`.
- **Bewijs:** `check-local.sh HEAD --no-report` op `ccac8df`: `all checks passed in 173s`.
- **Op GitHub:** model als release `clap-coreml-v1.0.0`; release `dataset-v1` verwijderd (kopie in `~/Backups/analyzer/dataset-v1/`).
- **Release gecontroleerd:** controlegetallen kloppen; app en CLI getekend door team 5W3QDZ94FH en goedgekeurd door Apple, app en DMG dragen het goedkeuringsbewijs. De DMG zelf is niet getekend (`spctl -t open`: no usable signature); de app erin wordt geaccepteerd.
- Meldt GitHub "The job was not acquired by Runner of type hosted", dan was er geen vrije Mac: `gh run rerun <id> --failed`.

**2026-12-24, branch `docs/analyzer-v2.1-docs-screenshots`: documentatie & v2.1-screenshots bijgewerkt (nog niet gepusht).**
- 6 geanonimiseerde `@2x` SwiftUI-screenshots gerenderd via `--screenshot-demo` (gebruikt `AnalyzerModel(demoShowcase: true)` + `RoonClient(demoMode: true)`, raakt live DB/Keychain/`UserDefaults`/poorten niet) in `docs/images/analyzer/` (`overview`, `pipeline`, `diagnostics`, `network`, `settings`, `onboarding`), plus kleine UI-polish (`DiagnosticsView` 5 KPI-tegels op 1 rij, `AnalyzerUpdater.currentVersion` fallback `2.1.0`).
- `README.md`, `README.nl.md` (dubbele `## Audio Analyzer`-sectie opgeruimd), `SETUP.md` (echte paden, 4 settings-tabs, diagnostiek & CLI, geen Qobuz/Ollama-tagger in Analyzer), `native/README.md`, `docs/API.md` en `SECURITY.md` bijgewerkt.

**2026-12-24, branch `feat/analyzer-v2.1-diagnostics`: analyzer-v2.1.0 — UITGEROLD op de mini.**
- **Live uitrol:** `2.0.0 → 2.1.0` via `deploy-analyzer-local.sh 2.1.0` (vorige app: `/Applications/RoonSage Analyzer.app.bak-2.0.0-20261224220005`, DB-snapshot: `backups/analyzer-pre-2.1.0.db`, `490M`, `quick_check: ok`). 1 PID (`82976`), `/health` `:5766` → `{"status":"ok","tracks":92007,"clapReady":true,"alerts":0,"issues":{}}`, `:5767` → `tracks: 128297`. Live DB: `wal`, `quick_check: ok`, `unreadable_files.last_error`-migratie aanwezig, `92.007` rijen met `updated_at` en `calibration_version`. Live `/diagnostics` → `HTTP 200` (`status: healthy`, ving direct 5× cold-start `db:stats` van `678–681 ms` en 1× startup UI-hitch van `367 ms` tijdens `calibration` op — mooi toekomstig optimalisatiepunt!).
- **Automatische diagnostiek:** `AnalyzerCore/AnalyzerDiagnostics.swift` (p50/p95/max-latentie per bewerking, genormaliseerde foutclusters + 5-min burst-detectie, geheugen-/WAL-/idle-groei-waarschuwingen, `stage_stalled`-detectie, `MainThreadWatchdog` voor UI-haperingen ≥ 150 ms, geroteerde JSONL-logs in `RoonSageAnalyzer/diagnostics/`). Auth-beveiligd `GET /diagnostics[?pretty=1]`, `"alerts"` in `/health`, `DiagnosticsView.swift` (EN+NL) met JSON-export & badge, en `roonsage-analyzer diagnostics` (met offline JSONL-fallback).
- **Diepe auditfixes:** `unreadable_files.last_error` (echte decode-/analysefoutreden in `LibraryWalker`, UI & CLI), synchrone `NWListener.ready`-wacht in `HTTPServer.start()` (elimineert opstart-`ECONNREFUSED` en faalt direct bij bezette poort), 60 s body-timeout op `/audio-embed`, `ResponseCache`-telemetrie, automatische passieve WAL-checkpoint ≥ 64 MB, `ArtworkProvider`/`Log.swift`/`AudioTranscoder`/`LibraryWalker`/`AnalyzerModel` Swift 6- en deprecation-warnings opgelost, `LogConsoleView` off-main, en `performLocalFeatureSync` zonder stille `try?` + tussentijds geheugen vrijgeven.
- **Bewijs:** `check-local.sh HEAD --no-report` op `8213be6` 10/10 groen in `176s` (`RoonProtocol` `12/12`, `RoonSage` `1.216/1.216`, `0 missing` op `1.542` l10n-keys, alle 4 release-builds + iOS Simulator). `analyzer-v2.0.0` release staat live op GitHub.

**2026-12-24, branch `feat/analyzer-v2`: analyzer-v2.0.0 — UITGEROLD op de mini.**
- **Live uitrol:** `1.1.244 → 2.0.0` via `deploy-analyzer-local.sh 2.0.0` (vorige app: `/Applications/RoonSage Analyzer.app.bak-1.1.244-20261224213039`, DB-snapshot: `backups/analyzer-pre-2.0.0.db`, `485M`, `quick_check: ok`). 1 PID (`63082`), `/health` `:5766` → `{"status":"ok","tracks":92007,"clapReady":true,"issues":{}}`, `:5767` → `tracks: 128297`. Live DB: `wal`, `quick_check: ok`, `92.007` rijen met `updated_at` en `calibration_version`. Live HTTP v2: `/features?since=9999999999` → `200` (`2` bytes, geen wildcard CORS), `/features` gzip (`18.377.370` bytes) + `ETag` → `If-None-Match` `304`.
- **Prestaties, geheugen & opslag:** `FeatureStore` gebruikt `DatabasePool` (WAL + `PRAGMA synchronous=NORMAL`, 15 s timeout; `:memory:` blijft `DatabaseQueue`), `updated_at`-kolom + index (`?since=` incrementele export), `known_twins`-tabel, single-query `stats()` met `fastCount()`, en gebatchte backfill-writes. `AudioDecoder.decodeSinglePass` decodeert één keer op 48 kHz met `autoreleasepool` en hergebruikte buffers; SIMD-versnelling in `TempoAnalyzer`, `KeyAnalyzer` en `CLAPMel`.
- **Watcher & HTTP v2:** macOS `FSEventStream`-watcher (10 s debounce), `ResponseCache`-actor (single-flight dedup, plain+gzip, 5 min TTL, memory-pressure eviction), `ETag`/`If-None-Match` (`304`), `?since=`, 512 KB chunked `/audio`-streaming, `HEAD`, exacte path/method-matching, 30 s idle timeout, geen `Access-Control-Allow-Origin: *`, en directe in-process loopback-sync (`localFeatureSyncHandler`).
- **Opschoning:** Qobuz-serversync uitgezet in de Analyzer (`RoonClient.disableQobuzServerSync`), oude Ollama-tagger (`Tagger.swift`), `PreviewEmbeddingBackfill.swift` en verouderde settings-views verwijderd, privé-IP/volume-defaults opgeschoond, `KeepAlive` naar `SuccessfulExit: false`.
- **UI/UX, CLI, tests & docs:** Nieuwe native SwiftUI-indeling (`OnboardingWizardView`, `DashboardView`, `LibraryAnalysisView`, `DevicesNetworkView`, `AnalyzerSettingsView` incl. Discovery-bronnen en cold-launch stats-race gefixt), volledige EN+NL-lokalisatie (`0 missing` op 1.507 keys), `CLAPModelDownloader` + `AnalyzerUpdater` met SHA-256 en gepagineerde GitHub Releases, uitgebreide CLI (`stats`, `unreadable`, `backup`, `vacuum`), `AnalyzerV2ImprovementsTests` (6 tests), `docs/API.md`, `SECURITY.md`, en CI/DMG-workflows.
- **Bewijs:** `check-local.sh HEAD --no-report` 10/10 groen in `281s` (`check-localization.sh --strict` 0/1.507 missend, `RoonProtocol` 12/12, `RoonSage` 1.209/1.209 met 9 skipped en 0 fouten, CLAP golden cosine `0.9999999`, alle 4 release-builds + iOS Simulator). SwiftLint 0 fouten/waarschuwingen in nieuwe/herziene v2-bestanden (1 bestaande fout in onaangeraakte `DiscoveryDigestNotifier.swift`).

**2026-12-23, branch `fix/analyzer-unreadable`: analyzer 1.1.244, lokaal gebouwd.** De ronde onthoudt bestanden die niet te analyseren zijn
(tabel `unreadable_files`: na 2 pogingen overgeslagen tot het bestand verandert) en ziet een map als "Flux Pavilion - .Wav" niet meer als
bestand. Van de 241 mislukte is bij een steekproef ~95% echt beschadigd (`flac -t`). Titels zonder één Latijnse letter krijgen een eigen
sleutel (deelden er één per artiest). Onderzocht, geen fout: ~11.800 bestanden zonder eigen rij zijn tweede exemplaren (sleutel = artiest + titel).
MediaSage nam 16.000 klankvectoren niet over; dat zat in MediaSage zelf en is daar hersteld (56.791 → 72.693).

**Release 2026-12-22 (PR #32): analyzer-v1.1.238 — UITGEROLD** (bak-1.1.237). De walker koppelt door Beets verplaatste bestanden
opnieuw (`LibraryWalker.isMoved` + `FeatureStore.relink`); 27.625 rijen zijn al vooraf herkoppeld, back-ups in `~/Backups/analyzer/`.
`contentSignature` telt toon/kalibratie mee. Er blijven 17.788 rijen zonder bestand (6.456 met de oude driedelige sleutel).

**2026-12-22, branch `feat/analyzer-export`: analyzer 1.1.242 — UITGEROLD, lokaal gebouwd.** `/features` heeft één rij per nummer (4.983 dubbele
weg, database ongewijzigd) en gaat met gzip van 85 naar 18 MB. FLAC in gefragmenteerde MP4 (streamingdownloads) wordt nu gelezen:
AVAudioFile faalt daar op de laatste ~2.000 frames, zonder NSError (`AudioDecoder.isEndOfTrack`). `swift test`: 1196 uitgevoerd, 0 fouten.

**2026-12-22 (PR #33): analyzer 1.1.240 — vervangen door 1.1.242, lokaal gebouwd.** Toonmeting van ~430 naar ~7.200 nummers per uur: `FilePrefetch`
leest elk bestand eerst in één keer, 4 workers, en de ronde door de muziekmap wacht op de toonmeting (`waitForBackfills`, max 6 uur). Verder: auditpunten 3 t/m 6 (`native/docs/ANALYZER_AUDIT_2026-12-22.md`) in
`AnalyzerCore/AnalyzerUpkeep.swift`: dagelijkse ronde, stoppen zonder stempelen als het volume weg is, fouten in log en `/health`,
wekelijkse back-up (`~/Library/Application Support/RoonSageAnalyzer/backups`, 2 bewaard). Databasewachttijd 15 s: zonder faalde elke
schrijfactie die een lezer tegenkwam direct. `swift test`: 1191 uitgevoerd, 0 fouten. Uitrollen kan nu zonder GitHub-runner:
`native/scripts/deploy-analyzer-local.sh <versie>` (Developer ID in `~/.roonsage-signing`, geldig t/m 2028-01-21; oude versie komt terug als de nieuwe niet antwoordt).

**Release 2026-12-21 (PR #31): analyzer-v1.1.237 — UITGEROLD** (bak-1.1.235/236). KeyBackfill decodeert 2 bestanden
tegelijk; met 1 ging het na de Essentia-meting ~1.000–1.200/uur (de helft van de pogingen zijn rijen waarvan het
bestand niet meer bestaat). Essentia-meting klaar: 76.807 van 76.810.

**Release 2026-12-20 (PR #29 + #30): analyzer-v1.1.236 — UITGEROLD op de mini** (via 1.1.235; CI-DMG
geverifieerd, oude apps `.bak-1.1.234` en `.bak-1.1.235`, bootout → ditto → bootstrap; 1 PID, /health 5766+5767).
- Eigen toonsoortbepaling (`CLAPEngine/KeyAnalyzer.swift`, `model` `hpcp-learned-v1`): 36-bin HPCP, gecorreleerd met
  sjablonen geleerd uit 2.000 nummers die Essentia duidelijk mat (`KeyTemplates.swift`, gegenereerd door
  `native/scripts/key-lab/train.py`). Held-out 67% exact gelijk aan Essentia (oud 32% op dezelfde nummers), 83% bij
  zekerheid ≥ 0,7. Swift↔Python-pariteit: profielcorrelatie 0,996. Geen Essentia-code (AGPL) in de app.
- `key_confidence`/`key_model` per rij; onder een Essentia-override bewaard in `native_key_*`.
- `KeyBackfill` (na de loudness-pass, 1 bestand tegelijk, `key_checked_at`) zet oude rijen om; ontbrekende
  bestanden worden gemarkeerd en overgeslagen.
- Fix #30: de loudness-backfill decodeerde sinds 1.1.234 de 62k gekalibreerde rijen opnieuw (energie heen en
  terug). Trigger nu `tf_calibration_stale_v2`, gaat alleen af op een echte waardewijziging.
- MediaSage (d526244) vertrouwt `hpcp-learned-v1` met zekerheid ≥ 0,7 als zekere toonsoort.

**Release 2026-12-20 (PR #28): analyzer-v1.1.234 — UITGEROLD op de mini** (CI-DMG, Developer ID 5W3QDZ94FH
geverifieerd, oude app als `/Applications/RoonSage Analyzer.app.bak-1.1.233`, bootout → ditto → bootstrap; 1 PID,
/health 5766+5767 200). Kalibratie `22bac2b779e0` binnen ~2 min op alle 81.216 rijen: energy_model
clap-moods-v1 69.741, toonsoort door Essentia vervangen 25.688. De 10.789 rijen `rms-geschat-v1` hebben een
v2-vector (de koppen gelden alleen voor v3) en houden hun oude energie.
Analyzer past MediaSage's kalibratie toe (`AnalyzerCore/SoundCalibration.swift`, `CalibrationBackfill.swift`).
- Bron: `~/Library/Application Support/RoonSageAnalyzer/calibration.json`, door de statusdienst gekopieerd uit
  `~/mediasage-docker/data/analyzer-calibration.json` (MediaSage schrijft die na elke klankimport).
- energy = CLAP-kop getraind op Plex-moods (CV AUC 0,92; `energy_model` `clap-moods-v1`), attributes.valence
  = CLAP-kop (0,845 i.p.v. 0,74), BPM/toonsoort waar Essentia/Deezer ze bevestigden; eigen meting in `native_*`.
- Trigger `tf_calibration_stale`: elke andere schrijver (heranalyse, loudness-backfill, attribuutverversing)
  maakt de rij weer "te doen"; de lus draait bij start, na een analyse en elk half uur.
- Bewijs: `swift test` 1170 groen, release-build ok, l10n 0 missend. Proef op kopie van de echte analyzer.db:
  81.137 rijen in 24 s (debug), 2e ronde 0; energie per genre klassiek 0,34 … metal 0,82 (oud: 0,49 … 0,77,
  ambient boven jazz); 22.537 toonsoorten door Essentia vervangen (30% gelijk aan de analyzer).

**Release 2026-12-18 (PR #26):** v1.10.301 (macOS) — databaseback-ups: standaard 2 i.p.v. 7
(`DatabaseManager.runBackup(keep:)`, test `testRunBackupKeepsTwoByDefault`). Elke back-up is ~650 MB; de
mini liep vol. Back-ups op de mini met de hand al teruggebracht naar 2.

**Release 2026-12-11 (PR #23):** ios-v1.7.266 (TestFlight geüpload), analyzer-v1.1.233 (uitgerold op de mini,
PID-check + /health 5766/5767 ok; oude 1.1.232 als reserve in een Claude-scratchpad), v1.10.300 (macOS-DMG).
- iPhone: `SimpleRootView` (Bibliotheek · Zoek · Meer) vervangt de 4-tab-RootView; klassiek via Instellingen →
  "Eenvoudige weergave" (`ui.simpleIOS`). ContentView opent direct bij een lokale bibliotheek (geen verbindscherm).
- Dubbele bibliotheek: `ingestLocalTracks` schreef local-rijen naast Plex-rijen (174.742 rijen / 104.126 uniek,
  49.453 local∩plex). Gefixt in 1.1.233; opruiming gebeurt bij de eerstvolgende `feature-sync`.
  CONTROLEER: `sqlite3 "file:$HOME/Library/Application Support/RoonSage/library.db?mode=ro" "SELECT source,COUNT(*) FROM tracks GROUP BY source"` → local hoort ~24k.
- Xcode 27.2 + iOS 27.2-sim staan op de mini (DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer;
  xcode-select wijst nog naar CLT). `native/scripts/ui-verify.sh` → 7/7 XCUITests.
- Vervallen (2026-12-22, runner losgekoppeld: de repo is openbaar): mini als release-runner — de ≥25 GB vrije
  schijf is er sinds de opruiming van 2026-12-18 (26 GB vrij). Krap: elke build kost ~2 GB.

**Release 2026-12-10** — Mistral als AI-provider + chat-DJ (PR #10, commit `e6997a9`):
**v1.10.297** (macOS), **ios-v1.7.263** (TestFlight, build 1245) en **analyzer-v1.1.227**
(release mislukt: `codesign --timestamp` hing twee keer 25+ min → niet gepubliceerd).
Daarna op `823591f`: **analyzer-v1.1.228** (eigen apparaten op thuisnetwerk/Tailscale
zonder token, #14; codesign met herkansing) en **ios-v1.7.264** (lege pagina
"Server & diensten" opgelost, #13). iOS-releases bouwen sinds #11 op GitHub `macos-26`
(de mini heeft geen Xcode meer); Xcode 27 staat daar nog niet → vanaf april 2027 nodig.

**Op de mini (2026-12-10 23:06):** `analyzer-v1.1.228` (1 PID, /health 5766+5767 ok,
CLAP geladen uit `~/Library/Application Support/RoonSageAnalyzer/CLAP` — die map
ontbrak, het model kwam uit de dev-map). Client `RoonSage.app` **1.10.297** in
/Applications. Tokenloos vanaf de Air via Tailscale en LAN: 200; `/settings` zonder
geldig token levert geen geheimen. LLM: provider Custom → `https://api.mistral.ai`,
`mistral-small-latest` (sleutel in de analyzer-UI ingevoerd).

Plex-migratie fases 1 t/m 4a zijn af (zie hieronder).

**Wat werkt en geverifieerd is:** Plex-import (65.719/65.719), `/nearest` voor
vergelijkbare nummers en radio's, Plex-inlog per apparaat (PIN → Keychain),
serverontdekking via plex.tv (incl. het externe Remote-Access-adres), rechtstreeks
afspelen (`HTTP 206 audio/flac`), formaatweergave, hoezen via Plex' photo-transcoder.

**Wat NIET geverifieerd is:** niemand heeft de Plex-koppeling op een toestel
voltooid — dat vraagt een code intypen op plex.tv/link. Tot dat gebeurt is
"Plex-only werkt" een redenering, geen meting.

**Openstaand op de mini:** de live database heeft nog 147.692 rijen voor 79.704
unieke nummers (~68.000 duplicaten, local + plex naast elkaar). De fix zit in
`analyzer-v1.1.221+`; de opschoning gebeurt bij de eerstvolgende Plex-sync. De
cadans is gewist en de analyzer herstart, dus die zou moeten lopen — controleer met
`sqlite3 "file:$HOME/Library/Application Support/RoonSage/library.db?mode=ro" "SELECT source, COUNT(*) FROM tracks GROUP BY source;"`

## Next
**Navidrome-audit 2026-12-29:** kandidaten en afgewezen ideeën staan in `docs/NAVIDROME_AUDIT.md`; de eerste is een OpenSubsonic-API. Navidrome is GPL-3.0: geen code overnemen zolang RoonSage MIT is.

**Audit 2026-12-29, wat nog open staat:**
- Mixtijd: Flash schrijft ~10-16k tokens (vooral denkwerk), het antwoord zelf ~2,4k. `mistral-small-latest` denkt niet: ~30 s per keuze. Keuze van model is aan Casper.
- `analyzer.db` opgeruimd (2026-12-29, akkoord Casper): 6.431 rijen van verdwenen bestanden weg, 78.588 over. De overige rijen zonder bestand blijven staan, want de bibliotheek gebruikt ze nog via `match_key`; previews horen er ook. Back-up: `/Volumes/8tbDrive/Extra's/Backups/mac-mini-20261229/RoonSageAnalyzer/backups/analyzer-voor-opruimen-20261229.db`.
- B. `swift test` schrijft in het echte log; `Scanning music folder` komt in het Engels van de server; CI op PR #58 rood (oorzaak UNVERIFIED).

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
- test/build: `cd native/RoonSage && swift build && swift test`; release: `swift build -c release --product RoonSage`; lint: `swiftlint lint --config .swiftlint.yml`
- `xcode-select` wijst naar de CLT: zet `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` voor `swift test` (anders "unable to resolve module dependency: 'XCTest'") en voor swiftlint (anders mist `sourcekitdInProc`). `swift test` schrijft in het echte `~/Library/Application Support/RoonSage/logs/roonsage.log`.
- iOS: `cd native/iosapp && xcodegen generate`, dan `xcodebuild -project RoonSageiOS.xcodeproj -scheme RoonSageiOS -sdk iphonesimulator -derivedDataPath build/dd build`
- Tag-namespaces: app `vX.Y.Z` · iOS `ios-vX.Y.Z` · analyzer `analyzer-vX.Y.Z`. Laatst getagd: v1.10.301 / ios-v1.7.266 / analyzer-v3.7.1.
- Analyzer uitrollen op de mini: `native/scripts/deploy-analyzer-local.sh <versie>` (bouwt, tekent met Developer ID, zet de oude terug als de nieuwe niet antwoordt). Een tag levert een DMG, geen uitrol.
- Alle controles in één keer: `native/scripts/check-local.sh HEAD --no-report` (schone kopie van een commit, ~3 min).
- MusicBrainz antwoordt vaak 503 met `Retry-After: 1` als het druk is; dat is geen storing (`BusyRetry` in `AudioAnalysis/ProviderGate.swift`).
- GUI-verificatie: `~/bin/rs-sim` (iOS-simulator) en `~/bin/macui` (analyzer-app). Volledige route in het archief onder ## Facts.
- Metingen 2026-08-23: 85.948 regels eigen Swift / 454 bestanden · 82 views · 50 migraties · 17 externe API's · 1 dependency (GRDB) · 1074 tests.

## Open items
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
- ATTEMPT 1 [L1] (2026-12-30, `:5765` hang): `LoopbackPortAlias` vervangen door `NWListener` met `requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: 5765)` → faalde live met `POSIXErrorCode(rawValue: 48): Address already in use` omdat Tailscale Serve `100.96.122.10:5765` vasthoudt (opgelost met non-blocking `kqueue`/`DispatchSource` `LoopbackPortAlias`).
- ATTEMPT 1 [L1] (2026-08-23, jaartallen): `COALESCE(excluded.year, year)` op de ON CONFLICT-tak van `replaceAlbumTracks` → loste het niet op; details in het archief.
