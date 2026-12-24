# Changelog

All notable changes to RoonSage are documented here.

## Native era (macOS / iOS / Analyzer)

RoonSage is now a native Swift/SwiftUI product. Per-release notes are published
on **[GitHub Releases](https://github.com/Georgemvp/roonsage/releases)** (the
in-app updater consumes the same feed), across three independent tag tracks:

- **macOS** — `vX.Y.Z` (current: `v1.10.183`)
- **iOS** — `ios-vX.Y.Z` (current: `ios-v1.7.148`)
- **Analyzer** — `analyzer-vX.Y.Z` (current: `analyzer-v1.1.159`)

The per-tag notes on GitHub are authoritative; the themed highlights below
summarise the major native milestones. (The `legacy-docker/` entries further
down document the **deprecated** Docker/Python web app, kept for reference only.)

### Analyzer v2.2 — ready for other people (unreleased)

Result of the audit in `native/docs/ANALYZER_AUDIT_2026-12-24.md`.

- **Lookups:** an outage or a refused request is no longer stored as "this track has no genre". Such tracks stay open and are looked up again; a pass stops after three unanswered requests in a row and continues within the hour. When MusicBrainz is busy for everybody, a request is repeated after the wait that it asks for. The analyzer and the discovery features now share one request limit per service. The first start after this update asks again for every track without a result.
- **Names:** the artist, album and title come only from the tags that hold them. An artist id of Deezer, Qobuz or Tidal could end up as the artist, and the album artist as the album, so those tracks matched nothing and no genre was found. The first start after this update reads all tags once more, corrects the names and asks again for the genres.
- **Library walk:** reading tags no longer keeps embedded artwork in memory until the walk ends. A failed embedding keeps the vector that a track already had. Files that are skipped count as progress, so a walk is no longer reported as stalled.
- **App:** a damaged database is reported, with an offer to restore the newest good backup. Work continues after the music drive is mounted, after the model is loaded, and after a change during a running round. A failed update explains why.
- **Updates:** an update must carry the signature of the same developer team, and a published checksum must be readable and match. The app checks once a day.
- **Access:** token-free access from this Mac and the home network no longer works for a website in a browser (DNS rebinding, and commands sent with a disguised content type). A new installation asks your approval for every device, also at home. The setup wizard and **Devices** have a switch for trusting the home network; an existing installation keeps that trust. The share server limits header size and request time.
- **Model download:** the first model release is there, so the download button works. It finds the newest model release however many app releases came after it, and refuses a model without a readable checksum.
- **Dataset:** the button that downloaded a ready-made metadata database is gone, and so is that public release. `native/scripts/distill-datasets.sh` still builds one yourself.
- **Language:** the choice in Settings and the system language now decide the texts. Before, the app was always in English. The setting in the Mac and iOS apps works too.
- **Release:** the command line tool is signed and approved by Apple, the app carries its own approval ticket, and both contain the licence texts.

### Analyzer v2.1 — Automatic Diagnostics & Audit Polish (2026-12-24)

- Added `AnalyzerDiagnostics` telemetry engine (`AnalyzerDiagnostics.swift`): tracks per-operation latencies (avg/p50/p95/max), clusters recurring errors with normalized fingerprints and 5-minute burst detection, monitors memory footprint, idle memory growth, SQLite WAL size, HTTP cache hit rate/coalescing, main-thread UI hitches (`MainThreadWatchdog`), and stalled pipeline stages. Writes rotated JSONL logs (`events.jsonl` + `events.jsonl.1`) off-thread.
- Added `GET /diagnostics[?pretty=1]` endpoint (auth-gated, no wildcard CORS) and extended `GET /health` with `"alerts"` count.
- Added native **Diagnostics** tab (`DiagnosticsView.swift`) with EN/NL localization, sidebar alert badge, dashboard/menu bar banners, JSON export, log folder shortcut, and session reset.
- Added `roonsage-analyzer diagnostics [--url u] [--db path] [--export f] [--tail N]` CLI command with offline fallback to persisted JSONL events and DB integrity/WAL inspection.
- Added `last_error` column on `unreadable_files`, displaying exact decode/analysis failure reasons in `LibraryAnalysisView` and `roonsage-analyzer unreadable`.
- Hardened `HTTPServer.start()` to wait synchronously for `NWListener.ready` (throws immediately on occupied ports, eliminates startup `ECONNREFUSED` races), added 60 s body-read timeout on `POST /audio-embed`, and instrumented `ResponseCache` telemetry.
- Eliminated remaining compiler/Swift 6 warnings across `AnalyzerCore`, `RoonSageAnalyzerApp`, `RoonSageCore/Log.swift`, and `AudioTranscoder.swift`; moved `LogConsoleView` disk reads off `@MainActor`; replaced silent `try?` in `performLocalFeatureSync` with logged error reporting, phased buffer release, and `malloc_zone_pressure_relief`.

### Analyzer v2.0 (2026-12-24)

**Performance, memory & storage.**
- Switched `FeatureStore` from serialized `DatabaseQueue` (`delete` journal mode) to WAL-backed `DatabasePool` (keeping `DatabaseQueue` for `:memory:` tests).
- Added single-pass audio decoding (`AudioDecoder.decodeSinglePass`): decodes each file once at 48 kHz, streaming CLAP windows while downsampling in-memory to 22.05 kHz for BPM/key/energy/loudness.
- Added chunk-level `autoreleasepool` + output-buffer reuse in `AudioDecoder`, and SIMD/vDSP optimizations in `TempoAnalyzer`, `KeyAnalyzer`, and `CLAPMel`.
- Batched database commits in `KeyBackfill`, `LoudnessBackfill`, `IdentityBackfill`, `LyricsBackfill`, and `LibraryWalker.backfillAttributes`.
- Added `known_twins` table to skip duplicate/twin paths without re-reading tags, plus macOS `FSEventStream` live folder watching (`FolderWatcher`).
- Replaced the self-HTTP loopback sync (`127.0.0.1:5766`) inside `RoonSageAnalyzerApp` with direct in-process `FeatureStore` → `DatabaseManager` batch sync (`exportForLocalSync()` + `forEachEmbeddingBatch()`).
- Rebuilt `HTTPServer`: signature-keyed gzip cache (fixing the 85 MB byte-compare under lock), single-flight deduplication, memory-pressure + 5-min idle TTL eviction, 512 KB chunked `/audio` streaming, `ETag`/`If-None-Match` (`304`), `?since=` incremental exports, non-blocking `/health`, exact route/method matching, `HEAD` support, multi-packet header buffering with 30 s idle timeout, and removed wildcard CORS headers.

**Cleanup.**
- Removed superseded Ollama tagger (`Tagger.swift` + all dead UI/model fields) and Qobuz preview backfill (`PreviewEmbeddingBackfill.swift`, `SonicRadioSettingsView.swift`).
- Added `RoonClient.disableQobuzServerSync` so the Analyzer runs zero Qobuz background syncs/producers/mirrors.
- Removed hardcoded personal ZeroTier IP and disk paths from settings placeholders and helper scripts.
- Added missing `MusicVolume.isMissing` guard to `IdentityBackfill`, replaced remaining `try?` DB writes in workers with `AnalyzerIssues.shared.write`, and replaced unsynchronized `cancelled` booleans with thread-safe `AtomicFlag`.

**UI/UX, localization & release engineering.**
- Replaced fragmented views with a cohesive 4-tab macOS 14+ UI (Overview, Analysis Pipeline + Problem Files, Devices & Network with QR code, Settings), a 3-step onboarding wizard, a 1-click CLAP model downloader (`CLAPModelDownloader`), and a streamlined menubar popover.
- Added full EN + NL localization (`analyzer.*` keys) verified by `check-localization.sh --strict`.
- Hardened `AnalyzerUpdater` and `DatasetFetcher` with paginated GitHub release lookup, SHA-256 checksum verification, `codesign --verify --deep --strict`, and clean `launchd` handover.
- Added CLI subcommands (`stats` coverage report, `unreadable [--clear]`, `backup`, `vacuum`), `docs/API.md`, `SECURITY.md`, GitHub issue/PR templates, and optional notarization + `SHA256SUMS.txt` in `release-analyzer.yml`.

### Native highlights

**Full-track analysis (AudioMuse parity).** CLAP now covers the *whole* track —
10s windows at a 5s hop, mean-pooled and L2-normalised — instead of three sampled
excerpts, and the scalar pass (BPM, key, loudness) no longer stops at the first
120 seconds. The decoder reads in chunks, so hi-res files no longer need a
gigabyte-sized input buffer. The embedding model version moved to `-v3`, which
re-embeds the library automatically, and a "Re-analyse everything" action forces
a full recompute while leaving enrichment (tags, MusicBrainz genres, popularity)
intact. Deliberately *not* adopted from AudioMuse: a supervised mood head (CLAP
zero-shot suffices) and Whisper lyrics (LRCLIB lookup is cheaper and better).

**Re-analysis correctness.** Two bugs kept a full re-analysis from ever
finishing. The walk decided skip-or-analyse on `(file_path, file_mtime)` while
storage conflicts on `match_key`: files that normalise to one key (24bit/16bit
versions, live vs studio, album + compilation — 13,100 files over 5,743 keys)
each missed the other's row and overwrote it in turn, so progress stalled at zero
while the analyser churned. Separately, sub-second file mtimes don't round-trip
bit-stable through `Date.timeIntervalSince1970`, re-analysing 27% of rows every
pass. The walk now decides on `match_key`, with path+mtime kept as a cheap fast
path. An earlier full pass that ran *without* the CLAP model — wiping embeddings
to `NULL` — was fixed by making the walk await model load and log an explicit
degradation when it can't.

**Sonic engine (AudioMuse gaps).** Clustering picks its own *k* through a
deterministic sweep scored on silhouette, mood purity and diversity, instead of a
fixed formula. Song Paths interpolates waypoints along the line from A to B for
an even gradient rather than greedily hopping to the nearest neighbour. Song
Alchemy gained a subtract gate (candidates closer to what you removed than to
what you added are dropped) and a seeded Remix control. Lyrics are searchable
through an FTS5 index over stored lyrics, surfaced alongside sonic matches. Mood
stations are calibrated against your own library's distribution, cancelling
CLAP's built-in label bias.

**Discovery engine.** Outward discovery stopped converging on the same picks:
surfaces now de-duplicate against each other, ~20% of seeds come from the
periphery of your taste rather than its core, and a "dormant albums" shelf ranks
on play depth instead of taste proximity. ListenBrainz is fully used (personal
Weekly Exploration + fresh releases as real discovery sources; the adventurousness
dial finally reaches LB Radio), Deezer's related-artist graph joins Last.fm and
ListenBrainz as a third collaborative signal, and final selection balances
relevance against similarity to what's already chosen, so one artist or genre no
longer dominates a batch. Candidates you don't own — and therefore have never
been analysed — are re-ranked on *actual sound* via a CLAP embedding of a preview
clip, and a free-text vibe query can steer a batch. Known limit: re-ranking can
only reorder what the producers propose, so vibes far from your collection stay
noisy.

**Information architecture.** The sidebar went from ~23 items to 15, grouped by
intent (Play, Create, Stations, Explore, You, System). Related screens merged into
hubs with a mode picker — Sonic Lab, Taste, Stations, Create — leaving the engines
underneath untouched. Two screens that were unreachable (DJ Modes, Sonic Journeys)
became visible, and the inverted naming was corrected: "New for you" is what you
*don't* own, "Rediscover" what you do.

**DJ modes and Sonic Journeys.** Six personas (The Purist, The Wanderer, The Vibe,
The Superfan, The Timekeeper, The Daredevil) sit as a thin preset over the radio
engine, each setting adventurousness, arc and seed gate differently, with optional
autoplay when the queue runs low. Three station types joined them: Album Radio
(endless, seeded on an album), Time Machine (a finite chronological journey, old →
new) and The Bridge (the renamed Song Paths); the ones with a fixed tracklist
mirror to Qobuz.

**Sonic embeddings (CLAP).** The whole sonic suite — Sonic Fingerprint, Music
Map, Similar, Song Paths, Song Alchemy, and Sonic Radio — was rewired onto
**512-dim CLAP embeddings** that the analyzer extracts per track via Core ML,
with a rule-based BPM/Camelot/energy/tag fallback before analysis. A brute-force
cosine `VectorIndex` powers k-NN; Music Map switched to a PCA-2D projection of
the embeddings; and a new **Sonic Search** view matches free-text queries through
the analyzer's CLAP **text encoder** (`/text-embed`). The Core ML conversion was
hardened to exact bicubic mel-resize (cosine parity 0.94 → **1.0000**) with
multi-window embedding across the track body; the embedding model version is
tracked so a bump re-embeds without recomputing scalars.

**Sonic Radio.** Daily, endless artist-seeded stations that refill as they drain,
plus a handful of **AI artist radios** persisted as stable, auto-refreshed Qobuz
playlists — AI-generated titles (cached so the playlist identity stays stable),
nearest-first genre-coherent ordering, and clickable cards with a tracklist sheet.
Refresh/sync runs on the server build; thin clients seed from the server's top
artists.

**Generate → playlist.** The Generate flow now stops at a finished playlist with
an AI title + description and auto-saves it locally; you then pick a zone and play.
Genre sub-styles are mapped onto Roon's coarse genres, with a warning when an
intent can't be honoured by the library.

**Server / thin-client architecture.** One device registers the Roon extension
(`direct` server build) and exposes `LibraryShareServer` (port 5767:
`/library`, `/settings`, `/playback`, `/command`, `/history`, `/year-review`,
`/health`); the analyzer serves `/features`, `/embeddings`, and `/text-embed`
(port 5766). The Mac/iOS apps run as thin clients (`server` mode) pulling
everything and proxying commands. Year in Review and Taste now work on thin
clients by reading from the server. Token-gated HTTP servers.

**Automatic Last.fm sync.** The server build pulls new scrobbles every 15 minutes,
capturing plays from ARC and other sources the Roon Extension API can't observe.

**Async database layer.** `DatabaseManager` was migrated to a fully async GRDB
pool (sync/history/filter/discovery/tracks/audio-features/share), removing the
`Task.detached` wrappers and tightening error propagation.

**Claude Desktop (MCP).** `roonsage-mcp` (stdio) exposes ~26 tools — transport,
zones, library/Qobuz search, filter → curate, playlist save/list/play/delete,
albums, history, taste, and sync.

---

## [13.2.0] - 2026-06-01 _(legacy Docker/Python)_

### Added

- **Background AI enrichment system** — unified AI enrichment pipeline for free/local providers (Ollama, custom). Six independent tasks running continuously in trickle mode:
  - **Vibe & Context Tagging** — LLM assigns 2–4 listening contexts ("late night coding", "Sunday cleaning") and 1–2 mood labels ("melancholic", "euphoric") to every library track. Stored in `track_vibes`.
  - **Lyrics Theme Extraction** — extracts themes, emotional arc, language and abstraction level from embedded lyrics. Stored in `track_lyrics_themes`.
  - **Discovery AI Descriptions** — proactively generates tagline + description for Deep Cuts, Forgotten Favorites and Genre Explorer sections. Cached in `discovery_descriptions`, refreshed every 24 h. Displayed immediately on the Discovery tab without a page reload.
  - **Cluster AI Labels** — generates vivid names, descriptions and color hints for each sonic cluster after clustering runs. Stored in `cluster_ai_labels`.
  - **Song Path Narratives** — writes a short narrative about the sonic journey for each Song Path. Generated on-demand after a path is computed; cached by MD5 of the path parameters in `song_path_narratives`.
  - **Template Suggestions** — proposes 3 new playlist templates weekly based on listening patterns. Cached in `template_suggestions_cache`.

- **Trickle mode scheduling** — batches run continuously (not just at night). Pause between batches is time-of-day aware: 8 s / 15 s at night (01:00–07:00), 90 s / 120 s during the day, so Gemma 4 is never overwhelmed during active hours.

- **Global LLM semaphore** — `asyncio.Semaphore(1)` across all background AI tasks guarantees no concurrent Ollama calls regardless of which tasks are triggered simultaneously.

- **Background AI settings dashboard** (`/settings` → Background AI section) — unified control panel with:
  - Toggle to enable/disable background AI (persisted to `config.user.yaml`; disabled automatically for paid providers)
  - Provider badge showing the active LLM provider
  - Active task widget with live progress bar and `done / total` counter
  - Per-task cards showing schedule, state badge (running / queued / failed / complete / partial / idle), and progress bar derived from DB counts
  - Manual "Nu starten" / "Genereren" trigger buttons per task

- **Notification enrichment** — the event bus optionally personalises notification messages with an AI-written summary + emoji when the notification type is `playlist_generated`, `new_release_found` or `listening_milestone`. Uses a 5 s timeout so it never blocks a notification.

- **AI playlist descriptions** — after a playlist is saved to history (`/api/generate` or refine), a fire-and-forget call generates a short AI description + tags and persists them in the `results` table (`ai_description`, `ai_tags` columns). Shown as the subtitle in the Playlists view.

- **Background task tracker** (`backend/background_tasks.py`) — thread-safe in-memory tracker that records status, progress percentage, elapsed time and error for every background AI task. Exposed via `/api/background-ai/status`.

- **New API endpoints** (`/api/background-ai/`):
  - `GET /config` — current enabled state + provider
  - `POST /config` — persist enabled toggle
  - `GET /status` — unified status for all 6 tasks (DB progress + task_tracker state)
  - `POST /start-vibes` / `POST /start-lyrics-themes` — manual triggers
  - `POST /generate-cluster-labels` / `POST /generate-template-suggestions` — manual triggers
  - `GET /song-path-narrative/{cache_key}` — cached narrative lookup
  - `GET /template-suggestions` — cached suggestions
  - `POST /describe-playlist` — on-demand playlist description

- **New DB tables**: `cluster_ai_labels`, `song_path_narratives`, `template_suggestions_cache`.

- **`results` table extended** with `ai_description TEXT` and `ai_tags TEXT` (JSON) columns for AI-generated playlist metadata.

### Changed

- **Vibe & lyrics loops** replaced from nightly one-shot (`_sleep_until_night()` → run all → sleep 24 h) to continuous trickle (`max_batches=1` per tick, time-of-day pause). Tasks always make progress; full speed at night, gentle pace during the day.
- **Clustering** (`/api/clustering/run`) now automatically fires `generate_cluster_labels()` after a successful cluster run.
- **Song Paths** (`/api/song-path`) now generates and caches a narrative for every computed path when background AI is enabled.
- **Scheduler + Automation Engine** now respect `is_background_ai_enabled()` — generation tasks are skipped (not errored) when background AI is disabled for paid providers.
- **Playlists view** shows `ai_description` as subtitle when available, falling back to the stored subtitle.
- **Taste profile stat cards** improved: hours now estimated from LB scrobble count (avg 4 min/track) when more complete than local Roon-logged hours; unique tracks and artist count use best available source across profile, LB and stats objects; top genre and peak hour chips populated.
- **Analysis Tasks panel** extended with vibe tagging and lyrics themes status + trigger controls (in addition to the unified Background AI section).

## [13.1.0] - 2026-05-26

### Added
- **Sonic Fingerprint** — computes the user's musical DNA from listening history: averages the audio-feature profile of their top-played tracks and ranks the full library by cosine similarity. Unplayed tracks are boosted for discovery. Radar chart visualisation (Chart.js). REST endpoints: `GET /api/sonic-fingerprint/profile`, `GET /api/sonic-fingerprint/recommendations`, `POST /api/sonic-fingerprint/play`. Two new MCP tools: `get_sonic_fingerprint`, `play_sonic_fingerprint`.
- **Mood-aware Song Paths** — optional `mood` parameter for `/api/song-path` biases the greedy walk and Dijkstra graph toward mood centroids. Eight moods defined in `data/mood_centroids.json`: calm, energetic, happy, melancholic, aggressive, dreamy, groovy, dark. Mood dropdown added to the Song Paths frontend view and `find_song_path` MCP tool.

### Fixed
- Docker build: split requirements into `requirements.txt` (core, compiled by uv) and `requirements-ml.txt` (torch/torchaudio CPU wheels + umap-learn, hdbscan, laion-clap, transformers). The builder stage now installs them in two separate layers so Docker can cache the large ML layer independently.
- `sqlite3.Row` does not support `.get()` — fixed `AttributeError` in `backend/discovery.py` (`get_lb_top_releases_in_library`).

## [12.0] - 2026-05-22

### Added
- **Audio feature analysis** — new `backend/audio_features/` subsystem (analyzer, worker, camelot mapper, DJ set generator, path resolver). Background worker extracts BPM, musical key (Camelot wheel), energy, danceability, valence, instrumentalness, acousticness, tempo confidence per track using librosa. Stored in `track_audio_features` table; queue table `audio_features_queue` drives processing
- **DJ set builder** — beatmatched, harmonically mixed playlist generator with configurable BPM curve (flat / ramp_up / ramp_down / peak / valley), Camelot-compatible transitions, and optional seed track. Frontend "DJ Set" view + MCP tool `build_dj_set`
- **Audio-feature filters** — `filter_tracks_by_audio` MCP tool (BPM range, Camelot keys, energy/valence/danceability/instrumentalness windows) returns same session-based shape as `filter_tracks`
- **Live scan progress in UI** — Audio Features view shows a phase banner (walking / matching / complete) with file-count, throughput, and ETA while the filesystem walk runs
- **67 MCP tools** (up from 62) — adds `get_audio_features_status`, `get_track_audio_features`, `filter_tracks_by_audio`, `build_dj_set`, plus expanded template engine with category tabs in the UI
- **63 playlist templates** with category tabs in the UI
- **PWA support** — installable on mobile and desktop (manifest + service worker + SVG icons)
- **Taste profile everywhere** — `use_taste_profile` toggle applied across all generation flows
- **125 new tests** — covering 7 previously untested subsystems (coverage gate ≥ 40 %)
- **Enrichment speed options** — `ENRICHMENT_SKIP_MB=true` for Last.fm-only mode (~50× faster on large libraries); persistent dedup cache across batches; MB tag-fetch skipped when Last.fm is active
- **Self-healing SQLite** — `repair_corrupt_indexes()` runs `PRAGMA integrity_check` on every startup and rebuilds affected tables when uvicorn-reload or container kills leave broken indexes; orphaned `processing` / `analyzing` rows in the enrichment + audio-features queues are reset to `pending`
- **`NUMBA_CACHE_DIR` + `MPLCONFIGDIR`** mapped to `/app/data/.numba_cache` / `.mpl_cache` so librosa's numba JIT can cache inside the container

### Changed
- **Discovery / polling / retries / watchlist** — discovery queries refactored (caching + smaller fan-out), polling intervals tuned, retry/back-off normalized in `lastfm_client` + `listenbrainz_client`, watchlist scan made more conservative
- **Audio-features worker concurrency** raised from 2 → 4 (analysis is CPU-bound; tune down if the host saturates)
- **Path resolver** is now single-flight (thread lock) and non-blocking from the REST API; concurrent scan attempts back off

### Fixed
- `closeBottomSheet` moved to `window`; raw `fetch` calls migrated to `apiCall`
- Track number prefix stripping and navigation-item filtering in album browse
- Exact title match instead of `LOWER()` for album enrichment
- Track→album matching on `(title, artist)` instead of `item_key` (Phase 4 sync); subsequent fix narrows the match to title-only when the artist column has been normalised differently
- Discovery deep-cuts + forgotten-favorites capped at 2 tracks/artist, randomised

---

## [11.0]

### Added
- Discovery engine uses ListenBrainz `top_releases` + loved tracks with 1-per-artist diversity
- Filter sessions (server-side `key_map`) — saves 10–20 k tokens per curation flow
- AcoustID fingerprint verification for Qobuz tracks
- Automation engine (trigger-action workflows)
- Scheduled playlist regeneration (cron-based, 60 s tick)
- Enrichment worker — MusicBrainz + Last.fm background metadata pipeline
- Watchlist scanner — monitors Qobuz for new releases from favourite artists
- Notifications — Discord / Telegram / webhook event bus

---

## [10.0]

### Added
- Scrobble import (one-time backfill from ListenBrainz and Last.fm)
- Taste profile — unified profile combining local listening history, LB stats, and Last.fm stats
- MusicBrainz client + AcoustID client
- Qobuz direct API for playlist save (`app_id` auto-detected)
- HTTP Basic Auth (`ROONSAGE_PASSWORD`)
- slowapi rate-limiter on LLM endpoints (30 req/h/IP)

---

## [9.0] and earlier

Early development — Roon library sync, SQLite cache, initial MCP server (FastMCP), web UI, ListenBrainz and Last.fm scrobbling.
