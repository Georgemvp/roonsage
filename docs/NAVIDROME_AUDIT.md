# Navidrome-audit: wat RoonSage ervan kan leren (2026-12-29)

Bekeken: [navidrome/navidrome](https://github.com/navidrome/navidrome) @ `3e8a534`: database, scrobbler, scanner-opzet en servermiddleware.

**Licentie:** Navidrome is GPL-3.0, RoonSage is MIT. Alleen ideeën overnemen, geen code (ook niet vertaald naar Swift).

## Gebouwd

| Idee uit Navidrome | In RoonSage |
|---|---|
| Een back-up controleren voordat je hem terugzet (`db/backup.go`) | `DatabaseManager.verifyBackup`: juiste tabellen plus `quick_check` |
| Een back-up kunnen terugzetten | `DatabaseManager.open` zette een beschadigde `library.db` apart en begon **leeg**, terwijl er back-ups lagen. Nu komt de nieuwste goede back-up terug. |

Daarbovenop: een nieuwe back-up telt pas na controle, zodat een kapotte kopie geen goede verdringt, en
`/health/detail` heeft een controle `backup` (te oud, ontbreekt, of er is een beschadigde database apart gezet).

Gemeten op een kopie van de echte back-up (787 MB): herstellen 3,1 s, back-up met controle 2,4 s.

Grens: herstel gebeurt alleen als SQLite het openen weigert. Schade die pas bij `quick_check` blijkt, komt als fout in
het log; terugzetten is dan handwerk, omdat automatisch terugzetten tot een dag aan nieuwe gegevens kan kosten.

## Gemeten en afgewezen

- **`ANALYZE` na onderhoud** (`db/optimize.go`). De live database heeft geen `sqlite_stat1`, dus dit leek winst. Van de
  254 vaste queries in RoonSageCore die te plannen waren krijgen er 6 een ander plan; de twee zonder parameters werden
  niet sneller. Queries die tijdens het draaien worden opgebouwd zijn niet gemeten.
- **Eigenaarsleutels per album opzoeken** bij de Roon-sync: 38 ms → 0,04 ms, maar het gebeurt één keer per 25 albums.
  Dat scheelt ongeveer 20 s op een wekelijkse sync; niet de moeite.

## Kandidaten, op volgorde

1. **OpenSubsonic-API** (`server/subsonic`). Bestaande apps voor iPhone en Android kunnen dan met RoonSage praten. Dat
   past bij de wens voor een snelle app zonder zelf een client te onderhouden. Navidrome biedt ook
   `getSonicSimilarTracks` en `findSonicPath`; daar heeft RoonSage de CLAP-gegevens al voor. Groot werk: eigen
   inlogmethode, bladeren, streamen en hoezen.
2. **Back-up op een andere schijf** (`Backup.Path`). De back-ups van `library.db` staan op dezelfde schijf als de database.
3. **Wachtrij voor scrobbles** (`core/scrobbler/buffered_scrobbler.go`). `ScrobbleCoordinator` probeert het één keer; bij
   een storing is de scrobble weg bij ListenBrainz/Last.fm (lokaal blijft hij staan). In de bewaarde logs staat geen
   enkele mislukte inzending, dus geen haast. Vraagt een migratie.
4. **`/metrics` voor Prometheus** (`core/metrics`). Alleen nuttig als er iets is dat het uitleest.

## Heeft RoonSage al

Limiet per client en op foute tokens, beveiligingsheaders en CSP, ETag/304 en gzip, live-events, mapbewaking via
FSEvents, wachten na 503 bij MusicBrainz, zoeken via FTS5, slimme afspeellijsten.
