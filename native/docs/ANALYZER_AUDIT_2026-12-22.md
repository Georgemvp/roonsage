# Audit RoonSage Analyzer — 2026-12-22

Gemeten op de mini (analyzer 1.1.237, 31 uur aan) en op een kopie van `analyzer.db` (505 MB, 91.732 rijen). Bewijs per punt.

## Opgelost in PR #32
| # | Bevinding | Bewijs |
|---|---|---|
| 1 | Verplaatste bestanden houden hun oude pad; toon- en loudnessmeting en `/audio` lopen daar stil op stuk | 45.413 van 85.060 rijen met een dood pad (steekproef 0 van 60 bestond nog) |
| 2 | Clients krijgen verouderde tonen: `contentSignature` telde toon en kalibratie niet mee, dus `/features` bleef uit de cache komen | 4.544 tracks met een andere toon dan de database, 4.347 daarvan door KeyBackfill nagelopen |

> Punten 3 t/m 6 zijn gebouwd in `feat/analyzer-robuust` (analyzer 1.1.239), inclusief een databasewachttijd van 15 s.
> Nog met `try?`: de netwerkverrijkers (genres, populariteit) en de tagger.

## Open, op volgorde van belang
| # | Bevinding | Bewijs | Voorstel | Omvang |
|---|---|---|---|---|
| 3 | Nieuwe muziek wordt alleen bij een (her)start geanalyseerd | enige automatische aanroep: `RoonSageAnalyzerApp.swift:51`; geen FSEvents of timer | dagelijkse ronde, of na een Beets- of SoulSync-import | klein |
| 4 | Is de muziekschijf niet aangekoppeld, dan stempelen KeyBackfill, LoudnessBackfill en LyricsBackfill alles als "geprobeerd" en proberen ze het nooit meer | geen mountcontrole in `AnalyzerCore`; `LyricsBackfill.swift:54` kiest hier bewust voor | stoppen zodra het volume ontbreekt; alleen een echte decodeerfout stempelen | klein |
| 5 | Fouten zijn onzichtbaar | ruim 20 schrijfacties met `try? store.…`; logbestand na 31 uur: 1 regel; mislukte bestanden worden geteld, niet genoemd | mislukte schrijfacties en bestanden loggen; aantallen in `/health` | klein |
| 6 | Geen automatische back-up van `analyzer.db`, terwijl hij op 2026-12-11 beschadigd raakte | `FeatureStore.backup` heeft geen automatische aanroep in de app | wekelijks `VACUUM INTO`, 2 bewaren, met `quick_check` | klein |
| 7 | Dubbele en oude rijen | 7.143 rijen met de oude driedelige sleutel; 4.983 sleutels komen dubbel in `/features` voor | eenmalig samenvoegen, na een back-up | middel |
| 8 | Elke ronde leest opnieuw de tags van alle dubbele versies | proefronde: ongeveer 15% van de bestanden is zo'n tweeling | paden van tweelingen onthouden | middel |
| 9 | `/features` is 84 MB en `/embeddings` 191 MB, zonder compressie en altijd volledig | curl met en zonder `--compressed` even groot | gzip en alleen wijzigingen sinds de vorige keer sturen | middel |
| 10 | Eén databaseverbinding in `delete`-journalmodus: lezers wachten op schrijvers | `DatabaseQueue`, `pragma journal_mode` = delete | `DatabasePool` met WAL (eerst nagaan welke andere processen meelezen) | middel |

## Onderzocht en niet de moeite waard
- Extra database-indexen: de zwaarste terugkerende query's duren 60–75 ms, verwaarloosbaar naast het decoderen van audio.
- Meer dan 2 workers voor de toonmeting: eerder gemeten als nuttig maximum.

## Snelheid
Geslaagde toonmetingen per uur: 1.500–2.400 in de avond van 21-12, 230–690 tussen 23:00 en 08:00 en 1.900–4.200 daarna. Dat dal valt
samen met het omzetvenster van FileFlows (23:00–07:00). Oorzaak niet afzonderlijk gemeten.
