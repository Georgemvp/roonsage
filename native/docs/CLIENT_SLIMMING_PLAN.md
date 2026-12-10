# Client-afslankplan — van 62k regels naar een Plexamp/Symfonium-achtige speler

Opgesteld 2026-12-10 naar aanleiding van de app-audit. Alle getallen gemeten
in de bron (Linux-container, geen Swift-build): RoonSageCore 39.711 regels,
RoonSageUI 21.461 regels (53 views), AudioAnalysis 584, RoonProtocol 327 + GRDB
extern. Beide clients (macOS `RoonSage.app` en iOS via `iosapp/project.yml`)
linken RoonSageCore + RoonSageUI. De 746 MB CLAP-model zit al correct in
CLAPEngine (bundel 793 → 96 MB, commit e464bdd) — dat blijft onaantastbaar.

## Doel

- Bundle en geheugen van de clients flink kleiner (richting ~50 MB; nu 96 MB).
- Snellere cold start en soepele UI op iOS ("te sloom en te bugged").
- Architectuur uit fase 5 van PLEX_MIGRATION.md: de share-server wordt een
  uitbreiding, nooit een vereiste; analyzer-analyse is standalone.

## Stappen (volgorde = dependency order)

### 1. LibraryShareServer uit RoonSageCore halen (grootste winst,laagste risico)
`RoonSageCore/LibraryShareServer.swift` (1.172 regels, ~44 HTTP-endpoints) zit
in élke client. Verplaats naar een eigen target `ShareServer` dat alleen de
analyzer/server linkt. Clients houden een dunne client-zijde API over.
Gate: `swift build -c release --product RoonSage` + iOS-build; clients mogen
geen `import ShareServer` krijgen (CI-check via grep, zoals CLAPEngine).

### 2. RoonClient splitsen: transport vs curatie
`RoonClient*.swift` = 13.616 regels. Roon is per beslissing "alleen uitvoer".
Splits in:
- `RoonTransport` (zones, /command, /playback, /events — klein, client houdt dit);
- de curatie/server-zijde (discovery, generate, radio-sync, AI-radios — 30 van
  de 44 endpoints) verhuist naar de server/analyzer.
Client zonder server: Plex-bibliotheek + Plex `/nearest` + RoonTransport.

### 3. Database-laag in de client beperken tot lokale state
`Database/` = 6.652 regels (GRDB). In de client alleen: history, feedback,
playlists, offline, lokale instellingen (audit punt D — nu alleen op de mini).
Analyzer-features (embeddings, tags, genres) komen via de analyzer-API/sidecar,
niet via een gedeelde library.db. Plex-sync loopt via `PlexClient`
(`DatabaseManager+PlexLibrary.swift`).

### 4. UI-afslanking (21.461 regels, 53 views)
- `LibraryView.swift` (1.983) en `SettingsView.swift` (1.156) splitsen in
  subviews; virtualized/lazy lijsten voor grote bibliotheken.
- Zware views lazy initialiseren (Discover/DJ/Sonic pas bij eerste gebruik).
- Geen AppKit in gedeelde modules (bestaande constraint) — SwiftUI/SwiftUI-only.

### 5. Analyzer standalone (fase 5)
- `roonsage-analyzer analyze <map>` is al standalone; GUI-app koppelt nu nog
  via `RoonClient.useServerIdentity()` (RoonSageAnalyzerApp.swift). Maak de
  Roon-extensie/server-rol optioneel; analyse + backfills draaien zonder Roon.
- Preview-backfill leest al de lokale library.db (source-agnostisch), dus die
  werkt zonder Roon-verbinding.

### 6. Meten en gate
- Per stap: `swift build -c release --product RoonSage`, bundlegrootte loggen,
  iOS-bundlegrootte via xcodebuild, startup-tijd meten.
- CI-gate: bundlegrootte limiet + grep-gates (CLAPEngine/ShareServer niet in
  client-targets). Tests mogen NOOIT verzwakt worden om groen te krijgen.

## Risico's

- CLAPEngine mag NOOIT een dependency van RoonSageCore/RoonSageUI worden
  (~746 MB per client). Blijft gehandhaafd.
- `/nearest` van Plex is ongedocumenteerd — `RadioEngine` blijft terugval.
- Elke stap eindigt groen: `swift build -Xswiftc -strict-concurrency=complete`,
  `swift test`, `check-localization.sh --strict`, release-build.
