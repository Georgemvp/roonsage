# Audit RoonSage Analyzer — klaar voor publicatie? (2026-12-24)

Vraag: wat moet er gebeuren voordat anderen de analyzer 2.1.0 kunnen gebruiken? Gemeten op de mini, op kopieën van `analyzer.db`
(92.007 nummers) en op de gepubliceerde release. Bewijs per punt.

**Oordeel:** klaar om te publiceren als 2.2.0. De fouten hieronder zijn opgelost in `fix/analyzer-publicatieklaar`, de keuzes zijn gemaakt (onder *Besloten*).
Wat onder *Open* staat, houdt publicatie niet tegen.

## Opgelost
| # | Bevinding | Bewijs | Oplossing |
|---|---|---|---|
| 1 | Een storing bij MusicBrainz of Deezer werd voorgoed opgeslagen als "geen genre" | 24.615 nummers sneller afgestempeld dan MusicBrainz toestaat, allemaal zonder genre; op 21-12 1% treffers, eerder 83% | Alleen stempelen na een echt antwoord (`LookupRun`); eenmalig alle lege uitkomsten opnieuw (51.105 nummers, 8.541 albums) |
| 2 | Analyzer en ontdekfuncties telden hun verzoeken apart en gingen samen over de limiet; waarschijnlijk de oorzaak van 1 | twee losse tellers in één proces | één `ProviderGate` per dienst |
| 3 | Geheugen loopt vol tijdens een ronde: ingesloten hoezen bleven tot het einde in het geheugen | zie *Geheugen* | `autoreleasepool` per bestand in `LibraryWalker` |
| 4 | Een update hoefde niet van dezelfde ontwikkelaar te zijn | een app zonder certificaat kwam door `codesign --verify` | handtekening van hetzelfde Apple-team verplicht; test met een echte DMG |
| 5 | Een website kon via de browser zonder token bij de servers (DNS-rebinding) | verzoek met een vreemde `Host` gaf 200 | uitzondering geldt alleen voor lokale adressen (`HostHeader`) |
| 6 | Een website kon opdrachten naar de deelserver sturen: de controle op `application/json` keek of de tekst ergens in de waarde stond | Safari-engine stuurde de vermomde waarde zonder controleverzoek | exacte vergelijking, plus controle op `Origin` |
| 7 | De deelserver kende geen grens aan kopregels en wachttijd | code | 32 KB, 120 s, en weigeren vóór het inlezen van de inhoud |
| 8 | **De Nederlandse vertaling was nooit zichtbaar**, niet via Instellingen en niet op een Nederlandstalige Mac | `String(localized:bundle:locale:)` kiest geen taal; `CFBundleLocalizations` ontbrak | gekozen taal bepaalt de vertaling (ook in de Mac- en iOS-app) |
| 9 | Een beschadigde database gaf een lege app zonder melding | code | melding, met terugzetten van de nieuwste goede back-up |
| 10 | Schijf later aangekoppeld, model later klaar, of wijziging tijdens een ronde: er gebeurde niets meer | code | de ronde start alsnog |
| 11 | Mislukte CLAP-berekening wiste de bestaande vector | code en test | vector blijft staan |
| 12 | Valse melding "stage stalled" bij een bijgewerkte bibliotheek | overgeslagen bestanden telden niet als voortgang | ze tellen mee |
| 13 | De modeldownload zocht in de laatste 500 releases; een model raakt daar snel uit | 400 releases nu | zoekt op tagreeks (`ReleaseLookup`) |
| 14 | `SECURITY.md` zei dat elk verzoek een token nodig heeft; thuis is dat niet zo | verzoek vanaf het thuisnetwerk zonder token gaf 200 | documentatie klopt, schakelaar in de wizard en bij Apparaten, privacytekst |
| 15 | CLI in de release niet goedgekeurd door Apple; app zonder eigen goedkeuringsbewijs | `spctl` weigert de CLI | buildscript en workflow aangepast (**pas te bevestigen bij de volgende release**) |
| 16 | Licenties van GRDB en CLAP niet vermeld; Apple-chip niet als eis genoemd | release en README | `THIRD_PARTY_NOTICES.md`, README, SETUP |
| 17 | MusicBrainz antwoordt regelmatig "druk, probeer het over 1 s" (503, voor iedereen). De analyzer telde dat als storing en wachtte steeds langer, tot 5 minuten | na de uitrol 51.103 open nummers en geen voortgang; met korte herhalingen lukten 25 van 25 opzoekingen | dezelfde vraag opnieuw na de wachttijd die de server noemt, hooguit 6 keer (`BusyRetry`) |
| 18 | **Verkeerde namen uit de tags:** elk veld met "ARTIST" of "ALBUM" in de naam telde mee, en het eerste in het bestand won. Een Deezer-, Qobuz- of Tidal-nummer werd de artiest, de albumartiest werd het album. Zulke nummers passen nergens bij en krijgen geen genre | 7.520 rijen met een getal als artiest, 25.010 met de artiest als album | alleen de velden die de naam bevatten (`MetadataReader`); alle tags eenmalig opnieuw gelezen en de rijen hersteld (`IdentityBackfill`); opzoeken wacht daarop. Op de mini: getal-artiesten 7.520 → 4, 7.150 dubbele rijen weg, daarna 83% treffers bij de eerste 310 opzoekingen (eerst 0) |

## Geheugen
Zelfde map, zelfde database zonder `known_twins`, alleen de CLI verschilt (footprint in MB):

| Tijd | 2.1.0 | nieuw |
|---|---|---|
| 60 s | 106 | 21 |
| 240 s | 554 | 28 |
| 480 s | 1.045 | 49 |
| 720 s | 2.223 | 17 |
| 900 s | 4.205 | 125 |

Beide na 15 minuten gestopt. De oude versie had toen 6.198 dubbele bestanden vastgelegd, de nieuwe 10.658; de tweede meting kan hebben
geprofiteerd van bestanden die nog in het geheugen van macOS stonden, dus dit zegt niets over de snelheid.

## Besloten
| Punt | Wat er is gedaan |
|---|---|
| **CLAP-model stond nergens**, dus de knop "Download" werkte voor niemand | release `clap-coreml-v1.0.0` (720 MB, Apache-2.0, licentietekst in het archief). Getest als nieuwe gebruiker met een lege thuismap: gevonden, gecontroleerd en geïnstalleerd in 33 s; dezelfde uitkomsten als het originele model |
| **`dataset-v1` was openbaar**: 115 MB metadata van derden, verspreidingsrecht niet nagegaan | release verwijderd, knop en downloadcode weg. Het zelf maken met `distill-datasets.sh` blijft |
| **Thuisnetwerk vertrouwen** stond standaard aan | uit bij een nieuwe installatie; een bestaande houdt het aan (`TrustedNetwork.settleDefault`) |
| LICENSE noemde alleen Eric Wilson | nu Casper Jansen. De oude webapp in `legacy-docker/` begon als zijn werk en houdt zijn eigen MIT-tekst |

## Open
| Punt | Waarom |
|---|---|
| `/features?since=` meldt geen verwijderde nummers | een client die alleen wijzigingen haalt, houdt ze |
| ≈15.300 rijen zonder bestand | uit eerdere verplaatsingen |
| Ogg, Opus, WMA, APE en DSD | worden overgeslagen; staat nu in SETUP |
| Mac- en iOS-app | missen `CFBundleLocalizations`: zonder keuze in Instellingen volgen ze de systeemtaal niet |
| README van het geheel | belooft "No server required", SETUP zegt dat de server verplicht is |
| `CLAUDE.md.pre-migration-…`, `docs/gemini-free-credit-guide.md` | horen niet in een publieke repo |

## In orde
- Geen sleutels of tokens in de volledige git-geschiedenis; geen persoonlijke paden in de gepubliceerde app.
- Geheimen gaan nooit naar een apparaat zonder geldig token, ook niet thuis.
- In rust 0% processor en ongeveer 200 MB geheugen. Checksums van de release kloppen, app en DMG zijn door Apple goedgekeurd.
