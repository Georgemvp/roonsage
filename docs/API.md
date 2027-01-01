# RoonSage HTTP API (`:5766` Analyzer & `:5767` / `:5765` Unified Server)

The Analyzer serves analyzed audio features, CLAP embeddings, artwork, lyrics, and Range-aware audio streams over HTTP/1.1 using Apple's `Network` framework.

## Authentication & Security

- **`GET /health` and `HEAD /health`** are always public and return cached counts without blocking on SQLite writes.
- All other endpoints ask every device for a token:
  - Header: `X-RoonSage-Token: <master-or-approved-device-token>`
  - Query parameter (for media loaders only): `?token=<token>` on `/audio` and `/artwork`
- Loopback is exempt. **Devices → Trust my home network and tailnet** also exempts devices on your own network or tailnet (off for a new installation; an installation from before 2.2 keeps it on).
- The exemption only holds for a request with a local `Host`: an IP address, a name without dots, or a name under `.local`, `.localhost`, `.localdomain`, `.lan`, `.internal`, `.home.arpa` or `.ts.net`. Behind a reverse proxy with a public name, send the token. A request with an `Origin` from outside those names needs a token too.
- `503 Service Unavailable` on `/features` and `/embeddings` means that the database could not be read. Keep the data you have and try again later.
- Brute-force throttling returns `429 Too Many Requests` after repeated failed attempts from an untrusted IP.
- **No wildcard CORS header** (`Access-Control-Allow-Origin: *`) is sent, preventing arbitrary browser tabs from querying loopback endpoints.

## Endpoints

| Method | Path | Auth | Purpose |
|--------|------|------|---------|
| `GET`/`HEAD` | `/health` | Public | Fast non-blocking status (`tracks`, `clapReady`, `alerts`, `issues`) |
| `GET`/`HEAD` | `/diagnostics` | Token/LAN | Live automatic diagnostics snapshot (`pretty=0\|1`, `no-store`) |
| `GET`/`HEAD` | `/features` | Token/LAN | Deduplicated JSON features (`embed=1`, `since=<ISO>`, gzip, `ETag`/`304` on full export) |
| `GET`/`HEAD` | `/embeddings` | Token/LAN | Binary RSEB v1 vector bundle (`since=<ISO>`, `ETag`/`304`) |
| `GET` | `/genres` | Token/LAN | MusicBrainz genre hierarchy |
| `GET` | `/text-embed?q=…` | Token/LAN | 512-dim CLAP text embedding |
| `POST` | `/audio-embed` | Token/LAN | 512-dim CLAP embedding for uploaded clip (max 10 MB, 60 s timeout) |
| `GET`/`HEAD` | `/audio?match_key=…` | Token/LAN | Range-aware 512 KB chunked stream (optional `format=aac\|opus&bitrate=<kbps>`) |
| `GET` | `/artwork?match_key=…&size=…` | Token/LAN | Downscaled embedded/sidecar cover art |
| `GET` | `/lyrics?matchKey=…` | Token/LAN | `.lrc` sidecar or embedded lyrics JSON |

### `GET /health` · `HEAD /health`
Returns server status, cached track count, CLAP readiness, active diagnostic alert count, and issue counts since launch (never exposes file paths).

```json
{
  "status": "ok",
  "tracks": 92007,
  "clapReady": true,
  "alerts": 0,
  "issues": {
    "analysis": 0,
    "volume": 0
  }
}
```

### `GET /diagnostics` · `HEAD /diagnostics`
Auth-gated identically to `/features` (loopback, trusted peer, or valid `X-RoonSage-Token`; never sends wildcard CORS). Returns the live automatic diagnostics snapshot (`overallStatus`, `activeAlerts`, `metrics`, `slowestOperations`, `errorClusters`, `recentEvents`, and `samples`).

- Query parameter: `pretty=0` for compact single-line JSON (defaults to pretty-printed).
- Response header: `Cache-Control: no-store`.

### `GET /features` · `HEAD /features`
Returns a deduplicated JSON array (one row per canonical `match_key`).

- Query parameters:
  - `embed=1`: include base64-encoded 512-dim float32 embedding per row (large; prefer `/embeddings`)
  - `since=<ISO8601>`: incremental delta export (`COALESCE(updated_at, analyzed_at) > since`)
- Headers:
  - Supports `Accept-Encoding: gzip` (cached by corpus signature)
  - Supports `ETag` and `If-None-Match` → returns `304 Not Modified` when unchanged *(full `/features` only; omitted for `?since=` delta responses)*
  - Includes `X-RoonSage-Signature`

### `GET /embeddings` · `HEAD /embeddings`
Returns the binary **RSEB v1** vector bundle.

- Query parameter: `since=<ISO8601>` for incremental updates
- Supports `ETag` / `If-None-Match` → `304 Not Modified`
- Format (little-endian):
  - Magic: `"RSEB"` (4 bytes)
  - Version: `UInt8` (`1`)
  - Dimension: `UInt32` (`512`)
  - Count: `UInt32`
  - Repeated `count` times: `keyLen: UInt16` | `key: UTF-8` | `dim * Float32`

### `GET /genres`
Returns the MusicBrainz genre hierarchy as `[{ "genre": "...", "parent": "...", "mbid": "..." }]`.

### `GET /text-embed?q=<query>`
Encodes free text into CLAP's 512-dim shared audio/text space: `{ "embedding": [0.01, ...] }`. Returns `404` if CLAP text model is unavailable.

### `POST /audio-embed`
Accepts a short raw audio clip body (`audio/mp4`, `audio/wav`, `audio/x-caf`, `audio/aiff`, `audio/mpeg`, max 10 MB) and returns `{ "embedding": [0.01, ...] }`.

### `GET /audio?match_key=<key>` · `HEAD /audio?match_key=<key>`
Streams the track's audio file from disk in bounded 512 KB chunks (never buffers full FLACs in memory).

- Supports HTTP `Range` requests (`200`, `206 Partial Content`, `416 Range Not Satisfiable`)
- Optional transcoding: `format=aac|opus&bitrate=<kbps>` (smart no-op for lossy sources below target bitrate; Opus uses `ffmpeg` when installed and falls back to AAC otherwise)
- Path resolution is strictly server-side from `analyzer.db` (no client-supplied filesystem paths).

### `GET /artwork?match_key=<key>&size=<px>`
Returns embedded or sidecar cover art downscaled to `size` px (clamped `32...1200`), cached in memory with `Cache-Control: private, max-age=86400`.

### `GET /lyrics?matchKey=<key>`
Returns `.lrc` sidecar or embedded `SYLT`/`USLT`/Vorbis lyrics as JSON, or `null` if none exist. Accepts both `matchKey` and `match_key`.

---

## Unified Webapp & Intelligence API (`:5767`, optional alias `:5765`)

Served by `LibraryShareServer` + `UnifiedAPIRouter` inside `RoonSage Analyzer.app`. All `/api/*` routes share the same auth gate (loopback, trusted LAN/tailnet peer, or `X-RoonSage-Token`), except `GET /api/livez` (public). All `POST` endpoints (including SSE streams) require `Content-Type: application/json`. With `X-RoonSage-Lang: nl` or `en` the sentences the server writes itself (errors, progress) come in that language.

**[RoonSage Webapp & local dashboards]** — the bundled ES6 webapp (`RoonSageWebApp`) and any local dashboard or script can consume `/api/*`. Since v3.0.2, loopback access without a token is allowed for `/api/*` dashboard routes including `POST /api/discovery/accept|reject|run` and `POST /api/system/tasks/{name}/run`, while legacy non-`/api` routes such as `/discovery/play`, `/command`, and `/settings` still require a token.

| Method | Path | Purpose |
|--------|------|---------|
| `GET` | `/`, `/themes.css`, `/css/*`, `/js/*`, `/icons/*`, `/fonts/*` | Bundled zero-build ES6 Webapp (`RoonSageWebApp`). Open to every device, because it holds nothing of the library; a device without access gets the pairing screen |
| `GET` | `/api/livez` | Public liveness probe |
| `GET` | `/api/health` | Unified backend health (library, Taste v2, calibration, analyzer, Roon plays) |
| `GET`/`POST` | `/api/config`, `/api/models` | Configuration & model catalog |
| `GET` | `/api/usage?days=62` | What the AI calls used: one row per day, model and purpose with calls, input, cached and output tokens and cost in USD at the list price. `since` is the first call that was counted; `unpriced_calls` have no known price; `limits` holds the provider's latest rate-limit headers |
| `POST` | `/api/generate/stream`, `/api/journey/stream` | SSE-streaming smart mix & Journey SLERP generation. A mix first sends `estimate` (`low_s`, `high_s`: how long recent mixes took) and accepts `run_key` (16-64 letters and digits, made by the client) |
| `GET` | `/api/mix/status?run=<run_key>` | How that mix is doing: `state` is `running`, `done`, `failed` or `unknown` (also after a restart), with `step`, `result_id` and `message`. For a client that lost the stream; the mix itself is finished |
| `POST` | `/api/analyze/prompt`, `/api/analyze/track`, `/api/filter/preview` | Prompt/track analysis & filter preview |
| `POST` | `/api/playlist`, `/api/playlist/update` | Save/update Plex playlist + optional Roon M3U8 export |
| `GET`/`POST`/`PATCH`/`DELETE` | `/api/schedules`, `/api/schedules/{id}`, `/api/schedules/{id}/run` | Scheduled mixes CRUD & manual trigger |
| `POST` | `/api/schedules/{id}/cover` | Rebuild and upload a scheduled playlist's 4-album cover art |
| `GET`/`POST` | `/api/dayparts`, `/api/dayparts/playlist`, `/api/discovery`, `/api/discovery/playlist`, `/api/today/playlist`, `/api/seasons/now` | Dagdeelmix, Ontdekkingsmix, Smart-AI Mixes (`POST` with `hour` and `track_count`), Dutch seasons & weather |
| `POST` | `/api/discovery/accept`, `/api/discovery/reject`, `/api/discovery/run` | Judge discoveries or start a discovery round from a local dashboard |
| `GET` | `/discovery/recommendations?kind=&limit=` | The tips of the latest round. `section` is `new` (artists you don't have, with an album to start with) or `missing` (albums by artists you play) |
| `GET` | `/discovery/fragment?id=` | `{url, title, album}`: a 30-second fragment of a tip. The address works for about 15 minutes; 404 when there is none |
| `GET` | `/discovery/run-status` | `running` during a round, else the state of the latest one |
| `POST` | `/api/system/tasks/{name}/run` | Trigger a scheduled background task from a local dashboard |
| `GET`/`POST`/`DELETE` | `/api/presets`, `/api/results`, `/api/genres/groups` | Presets, mix result history & genre groups |
| `POST` | `/api/feedback` | Up / down / allow vote (`mix_votes` + Plex rating) |
| `GET` | `/api/taste/profile`, `/api/tracks/taste`, `/api/tracks/sound`, `/api/insights`, `/api/listening/*`, `/api/logs/*` | Taste v2, listener balance, insights & JSONL logs |
| `GET`/`POST` | `/api/library/*`, `/api/art/{id}`, `/api/audio/{id}` | Library search/stats, Plex/local artwork proxy & Range-aware audio streaming |
| `GET`/`POST` | `/api/roon`, `/api/roon/now`, `/api/roon/play`, `/api/roon/control`, `/api/roon/volume`, `/api/roon/play-album` | Roon zone status & playback control. `/api/roon/now` includes `up_next` from the active zone queue when subscribed. When Roon refuses a command the answer is `502` with the reason, also on `POST /command` |
| `GET` | `/api/events` | Server-sent events: `roon_now` with the zones on every change, plus playback events. `?only=now` leaves out everything else; the server says something at least every 30 seconds |
| `POST` | `/api/player/queue` | Tracks for the player in the browser ("This device"). Takes `track_keys`, `scene`, `schedule_id` (the latest run) or `artist` with `album` or `title`. Gives `tracks` that have a file, every song once (an album stays whole), and `missing`, the number without one |
| `POST` | `/api/player/listen` | `{"rating_key", "started_at"}`: records a play in the browser, sent after half the track or four minutes |
| `GET`/`POST` | `/api/sonic/scenes`, `/api/sonic/scenes/mix` | Moods of the library as cards; `mix` with `{"id"}` draws 25 other random songs each time. `/api/roon/play` takes the id as `scene` |
| `POST` | `/api/analyzer/action` with `{"action": "check_unreadable"}` | Decodes every file on the problem list in the background, stores the reason and takes healthy files off it. `"status": true` only gives `running`, `done`, `total`, `healthy` |
| `POST`/`GET` | `/api/sonic/search`, `/api/sonic/listen`, `/api/sonic/alchemy`, `/api/sonic/music-map`, `/api/dj/set`, `/api/dj/live` | CLAP Sonic Search, Luister mee, Alchemy, Music Map & DJ tools. `/api/dj/set` takes an optional `track_keys` list as its pool |
| `GET` | `/api/sonic/galaxy` | The whole library as a map, in columns (`ids`, `x`, `y` from 0 to 4095, `energy`, `year`, `genre` as an index into `genres`, `plays`, `days_ago`, `live` = 1 when there is only a live recording). `analysed` and `total` count every track; a song on several albums is one dot. `building: true` with `count: 0` while the map is being made |
| `POST` | `/api/sonic/tracks` | Track details for `track_keys`, a list of ids from the map (at most 500) |
| `POST` | `/api/dj/fit` | `{"track_keys": [...]}` → `fits`: for each pair in order `fit` 1 to 5, `tempo_change` in bpm, `key_relation` (`same`, `near`, `far`) and `ending` (`fade`, `cold`) |
| `GET` | `/api/dj/host?key=&title=&artist=&album=&previous=&previous_title=&previous_artist=&previous_album=&next=&next_title=&next_artist=&next_album=&zone=&refresh=&style=&lang=` | Categorized DJ Host story and Liner Notes cards (`text`, `ai`, `resolved_style`, `transition`, `cards[{tag, kind, source, text, full_text, url, artists, ai}]`). `style`: `facts` (no AI), `auto` (adaptive), `warm`, `expert`, `night`. `refresh=1` asks for a fresh angle; `zone` tracks session anti-repetition memory. Localized counts and derived decades pass the grounding check while invented numbers or ungrounded names are dropped |
| `GET` | `/api/auth/verify` | Checks `X-RoonSage-Token`. An unapproved key answers `401 {"error":"unauthorized; awaiting approval","pending":true,"code":"AB12CD"}` (the last 6 characters of the key, upper case); asking again with the same key is a poll and is not throttled. `pending:false` with "too many devices are waiting" when the address already has 5 waiting |
| `GET` | `/api/analyzer/devices` | `pending` entries carry `code` and `via` (`direct`, `tailscale` or `proxy`) next to `name`, `ip` and the times (management) |
| `POST` | `/api/roon/reconnect` | Optional body `{"host":"192.168.1.20","port":9330}` connects to that Roon Core (owner only; `400` for an invalid or link-local address); without a body it searches again |
| `GET`/`POST` | `/api/config` | `llm_configured` is true only when the AI can be used (a provider with a key, Apple Intelligence when available, or a provider without a key that was saved on purpose). `roon_playlist_dir` is what was set; `roon_playlist_dir_default` is the folder used when it is empty (`RoonSage Playlists` inside the music folder on a Mac, `/playlists` in Docker), `roon_playlist_dir_in_use` the one that is used and `roon_playlist_dir_is_default` whether it is the default; it is made at the first save. A caller without a token gets coordinates, folders and addresses blank and `redacted: true`. `POST` checks every field before it writes any, and answers `500` when a key cannot be stored. Includes `dj_host_persona` (optional 240-char tone/focus instruction for AI DJ Host; clears host cache on save) |
| `GET` | `/api/lyrics?title=&artist=&album=&duration=` | Lyrics of a song, with times when known |
| `GET` | `/api/enrichment/status` | How far the enrichment is, totals per source and where it is stored |
| `POST` | `/api/enrichment/run` | Fetches the next batch now |
| `GET` | `/api/enrichment/items?kind=artist\|album\|song&q=&state=found\|empty\|missing&source=&sort=recent\|name&offset=&limit=` | The library with, per source, `found`, `empty` (asked, knew nothing) or `missing` (never asked), plus counts for the filters |
| `GET` | `/api/enrichment/item?kind=&artist=&title=&lang=` | Everything stored for one artist, album or song, per source, with the date and Dutch translations. `title` is not needed for an artist |
| `POST` | `/api/enrichment/item` `{kind, artist, title}` | Asks the sources that were not asked yet and returns the same answer; `409` when enrichment is off |
| `GET`/`POST` | `/api/analyzer/status`, `/api/analyzer/diagnostics`, `/api/analyzer/calibrate`, `/api/moods/sync` | In-process Analyzer status, diagnostics, calibration & Plex mood sync |
