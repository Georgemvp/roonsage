# Changelog

All notable changes to RoonSage are documented here.

## Native era (macOS / iOS / Analyzer)

RoonSage is now a unified native Swift/SwiftUI product. Per-release notes are published
on **[GitHub Releases](https://github.com/Georgemvp/roonsage/releases)** (the
in-app updater consumes the same feed):

- **Analyzer (Unified Server + Webapp + Linux Docker)** — `analyzer-vX.Y.Z` (current: `analyzer-v3.25.0`)
- **iOS (hybrid WKWebView shell + native SwiftUI/audio)** — `ios-vX.Y.Z` (current: `ios-v1.10.0`)
- **Android (Kotlin/Media3/NSD shell)** — `android-vX.Y.Z` (current: `android-v1.1.0`)
- **macOS desktop client** — `vX.Y.Z` (retired after `v1.10.301` and removed in v3.4.0)

The per-tag notes on GitHub are authoritative; the sections below summarise them.
Each release section has a short **For users** list (plain sentences; it feeds the
in-app What's New window and the store notes) and a **For maintainers** list that stays
on GitHub. `native/scripts/check-release-notes.sh` enforces this; older sections without
these parts stay valid. RoonSage began as a Docker web app; that
source and its changelog were removed on 2026-12-25 and are still in the git
history.

### Analyzer v3.25.0 — Start without thinking, quicker mixes and safer devices (2027-01-01)

#### For users

- The first start guides you step by step: connect Roon, see your music, choose an AI or none, and make your first mix with one tap.
- The setup of the Mac app is shorter: it suggests your music folder and shows a code for your phone.
- The sound model is a separate download of about 720 MB: one clear button, and the rest happens by itself.
- The time an analysis still needs is now right: about a day for every 10,000 songs, so days for a large library.
- Mixes start sooner, and songs you skipped lately stay away.
- Playlists get their own folder next to your music by themselves, so they appear in Roon without any setting.
- A new device shows a code that you compare in your device list, so you always approve the right phone.
- Safer: websites you visit cannot make RoonSage do anything, and only you can change the monthly limit for AI costs.
- Screens no longer jump while they load, movements are smoother, and a light phone gets a light page.
- Error messages are short and plain, and Discover marks albums that are not in your library.

#### For maintainers

- Security: cross-site writes are refused, the body of a request is only read after its credentials are checked (`LibraryShareServer.bodyGate`, `HTTPServer.bodyGate`), pairing requests are limited per address and expire, `CallerStanding` hides owner settings from guests, paid `GET` routes fall under `RequestLimiter.aiBudget`, `LLMFeature` calls all count for the budget. The data folders on the Mac are only open to their owner.
- Server: a listener that fails is tried again and shown (`LibraryShareServer.listenProblem`, a banner in the Mac app); `FeatureStore.openOrRecover` restores a damaged analysis database from its backup and keeps the damaged file; a library backup is skipped when the disk has no room for it.
- Analyzer: `LibraryWalker` counts the files beside the walk, so `total` and `etaSeconds` cover the whole round (they only covered the files found so far); a sound model that arrives halfway restarts the round with it; the download checks the free disk space first.
- Speed: migration `v66_covering_indexes` (about 40 MB for 100,000 songs, a narrower FTS trigger), `TrackFacts` keeps the text facts per track, the listen log is cached, the AI call no longer waits for the library.
- Web: the strings moved from `js/i18n.js` to `js/lang/en.js` and `js/lang/nl.js` and only one is loaded; new `css/flow.css`; heavy screens load on demand; `apiGet` shares requests that are already under way.
- Docker: `docker-entrypoint.sh` explains a folder that cannot be written; the page no longer offers a sound model download that Linux does not have.
- Bugs: `GET /api/diagnostics/bundle` has the last mix runs, the AI state and recent warnings, all redacted.
- Tests no longer touch the library, run log or settings folder of the person who runs them (`PlatformPaths.dataRoot` is temporary under XCTest).
- New guards: `native/scripts/check-pr-notes.sh` (a user-visible change needs a note) and `native/scripts/test-guards.sh`. New: `docs/PRIVACY.md` and `docs/STORE_LISTING.md`.

### iOS v1.10.0 — Mixes in the app itself and a calmer start (2027-01-01)

#### For users

- Make a mix in the app itself: type your wish, pick a mood or let RoonSage surprise you.
- You see what happens while a mix is made and how long it takes, and it goes on while your phone is locked.
- Keep the songs you like, leave out the rest, and change a mix with one sentence.
- The first start has three short pages and finds your server by itself.
- Album pages have a large cover and clear buttons, and covers load sooner.
- Search remembers what you looked for, and the library has a strip with letters to jump along.
- The player fills the whole screen, and the queue has its own buttons to change, save and shuffle it.
- Saving a file from the web version opens the share sheet.
- Paste the pairing link of your server in the server field to connect.
- The web version loads again by itself when iOS stopped it in the background.

#### For maintainers

- The app has its own bundle ID `com.roonsage.app` and app group `group.com.roonsage.app`: another app uses `com.roonsage.ios`.
- `SSEParser` in `UnifiedServerClient.swift` reads the mix stream byte by byte: `URLSession` `bytes.lines` drops the empty lines that end an event, so a mix never arrived in the native app.
- `MixStudio.swift` holds a mix in progress (steps, usual time, recovery through `/api/mix/status`); the screens are in `RoonSageUI/Mixes/`. `ServerPairing.swift` parses addresses and pairing links and finds servers with Bonjour.
- `native/scripts/ui-verify.sh` photographs the app against the made-up server `native/webtests/app-demo.mjs`.
- `WebAppBridgeView.swift`: `saveFile` in the bridge, `webViewWebContentProcessDidTerminate` reloads, `PairHandoff` passes a pairing code once to the next load.

### Android v1.1.0 — A lock screen that keeps up (2027-01-01)

#### For users

- The lock screen and the widget follow what Roon plays, also while your phone is locked, and clear when the music stops.
- Pick a file to import, and save files with the normal save screen.
- Paste the pairing link of your server in the server field to connect.
- The screen no longer reloads when dark mode, text size or language changes.

#### For maintainers

- `PlaybackService` follows the server through `NowPlayingFollow.kt`; a crash of the web view rebuilds the page (`onRenderProcessGone`); `PairLink.kt` and `SaveFileRequest.kt` are pure and unit-tested.

### Analyzer v3.24.0 — Mixes you can follow, easier setup and safer access (2027-01-01)

#### For users

- Setup is easier: the guide checks everything itself and tells you what is still missing, step by step.
- Mixes now also work without an AI: RoonSage then picks songs from your library by taste and sound, and says so.
- Set a monthly limit for AI costs in Settings; when it is reached, mixes are made without AI.
- While a mix is being made you see each step and how long it takes, and it is kept when your phone loses the connection.
- The page is calmer and smoother, and says clearly when the server cannot be reached.
- Safer: guessing an access code gets slower each time, and access through the internet always asks for approval.
- Docker: the log shows a link to pair your first device.
- Reporting a bug is a simple form, and personal details are removed before you share it.
- Android: the lock screen, headset and home-screen widget now play, pause and skip in the right room.
- Android and iPhone: links to other websites open in your browser, and iPhone lets you choose the app or the web version.

#### For maintainers

- Security: `ClientOrigin.classify` decides who is behind a proxy for both servers (`ROONSAGE_BEHIND_PROXY`, `ROONSAGE_TRUSTED_PROXIES`), `AuthThrottler` backs off up to 15 minutes, `ServerLimits` gives Linux the macOS limits (413, 431, deadline, 256 connections), `LLMRedirectGuard` keeps AI keys on one host. **`ROONSAGE_SHARE_TOKEN` must now be at least 16 characters; a shorter one is refused and a generated token is used.**
- Mixes: library mix with `ai: false` and `note` when the AI is off, fails or is over budget; `GET`/`POST /api/ai/budget`; `/api/roon/now` has `after_next`, which the page sends to `/api/dj/host` so the next story is prepared in time; `MixPool` gives the counter and the mix the same filters.
- Mix progress: `MixProgress` remembers each run by the client's `run_key`; `GET /api/mix/status` lets `js/mixes.js` fetch a mix whose stream was lost, also after a reload. The stream sends `estimate` and a new step `searching`.
- Mobile audit: origin policy for both shells (`OriginGate`, `WebShellPolicy`), Android `zone_id` and token on `/api/roon/control`, `PlaybackService` started through a `MediaController`, one-at-a-time NSD resolving, cleartext rule in code, no backup of the token, privacy manifests, Bonjour resolved through a probe connection.
- Releases: `native/scripts/check-release-notes.sh` runs on every pull request and first in each release workflow; `native/scripts/check-docs.sh` checks the paths and tests named in the AI docs; release actions are pinned to commit SHAs; the Android release is signed and published on GitHub.
- Bugs: `.github/ISSUE_TEMPLATE/bug_report.yml` is an issue form and a workflow adds an `area:` label.

### iOS v1.9.0 — The web version on your iPhone (2027-01-01)

#### For users

- Choose between the app and the web version of RoonSage the first time you open it.
- The web version finds your server on the network and shows a clear screen with Retry if it cannot be reached.
- Links to other websites open in Safari instead of inside RoonSage.
- The microphone and local network questions are now in English and Dutch and say what RoonSage really does.

#### For maintainers

- `WebAppBridgeView.swift` has a navigation delegate with the same origin policy as Android; the bridge checks `frameInfo` and builds JavaScript with a JSON-escaped string. `BonjourServerFinder` resolves host and port by opening the service once.
- `PrivacyInfo.xcprivacy` for the app and the widgets, `InfoPlist.strings` in `en.lproj` and `nl.lproj`.

### Android v1.0.0 — First release (2027-01-01)

#### For users

- RoonSage for Android: your RoonSage server in an app, found automatically on your Wi-Fi or entered by hand.
- Play, pause and skip from the lock screen, the notification, a headset and a home-screen widget.
- If the server cannot be reached you see a clear screen with Retry and Change server.
- Available in English and Dutch.

#### For maintainers

- Kotlin shell with Media3 `MediaSessionService`, `EncryptedSharedPreferences`, NSD discovery and a widget; pure logic is unit-tested (`ServerUrlResolverTest`, `OriginGateTest`, `ControlRequestTest`, `OneAtATimeTest`, `NowPlayingSnapshotTest`).
- Release: signed APK and AAB from `.github/workflows/release-android.yml`, attached to the GitHub release; versionCode is the commit count.

### Analyzer v3.23.0 — Full Audit, Speed, Security, Onboarding & Mobile (2027-01-01)

#### For users

- Safer sign-in and pairing: a device without access can no longer get at your music, artwork or settings.
- Pages and songs open faster, and RoonSage uses less memory while it analyses your library.
- Smart mixes are smarter: they use your listening history, the time of day and what your library knows about a song.
- The first-run setup guide now walks you through connecting Roon and testing your AI.
- A new "What's New" window and a bug reporter that hides personal paths and keys before you share anything.
- Phone and tablet apps: the Android app is new, and the iPhone app can show the web version.
- A new Smart-AI mix every morning, a page to look up any artist, album or song, and a better page on a phone.

#### For maintainers

- **Wave 3 — Native Mobile Bridge, iOS Hybrid Shell & Android App:** Added shared `js/native-bridge.js` (`window.RoonSageNative`), `#pair=` one-time QR ticket redemption, and automatic LAN ↔ Tailscale fallback in `js/api.js`. Added `WebAppBridgeView.swift` (opt-in `webapp` mode alongside the native Plex-first UI in `native/iosapp/` with Bonjour discovery, Keychain token storage, haptics, and App Group widget sync) plus EN/NL localization for all iOS widgets and Live Activity intents. Added a full Kotlin/Gradle Android shell in `native/android/` (NSD discovery, `EncryptedSharedPreferences`, Media3 `MediaSessionService`, Home-screen widget, EN/NL strings, unit tests) and `.github/workflows/release-android.yml`.
- **Wave 2 — Deep Security, DB/Memory Speed, Smarter AI & Beginner Setup:** Added `URLSafety` (SSRF + directory containment checks) wired into `NotificationService`, `LLMClient`, and `POST /api/config`; added `ROONSAGE_TRUSTED_PROXIES`, opt-in `ROONSAGE_REQUIRE_LOOPBACK_TOKEN`, single-use pairing tickets (`POST /api/auth/pair-ticket`, `POST /api/auth/redeem`), M3U8 newline sanitization, HTTPS + optional SHA-256 verification in `UpdateInstaller`, secret-ready `APPLE_TEAM_ID` in `release-ios.yml`, and expanded `THIRD_PARTY_NOTICES.md`. Added `v65_performance_indexes`, SQL-level `/api/filter/preview` and `/api/dj/live`, FTS5 album/artist search, 0-MB `DiscoveryCornerEngine` cached fast path via `embeddingsForTracks()`, zero-copy sonic ranking, single-query `FeatureStore` genre queues with partial indexes, dedicated I/O queue in `FilePrefetch`, Linux gzip, macOS `HTTPServer` keep-alive, and idle CLAP unload under critical memory pressure. Upgraded AI speed and intelligence with parallel `SmartMixGenerator` loads, tighter 320-candidate shortlist, cached `MixKnowledge`, Anthropic prompt caching, 0 ms `DJHost.prefetch`, multi-prototype `RadioEngine` taste islands, and `TasteModelV2` daypart affinity. Expanded Mac `OnboardingWizardView` to 5 steps (with Roon + AI Test), added one-time login QR in `DevicesNetworkView`, added `GET /api/geocode` city search in Settings, lazy-loaded secondary WebApp tabs, and generated safe maskable PWA icons.
- **Wave 1 audit — Security & Paired Devices:** Fixed broken album art and browser audio (`401`) on paired devices via signed `HttpOnly; SameSite=Strict` session cookies (`POST /api/auth/session`, `GET /api/auth/verify`, `POST /api/auth/logout`). Blocked reverse-proxied (`X-Forwarded-For`/`Forwarded`) loopback auth bypasses while preserving direct local Mac dashboard access when `TrustedNetwork` is enabled (and keeping strict LAN guest blocking on management routes), hardened `HostHeader.isLocal` against public IP literals, rejected `Transfer-Encoding`/conflicting `Content-Length`/oversized `>32 MB` bodies, enforced `RequestLimiter` on `/api/generate/stream` and `/api/journey/stream`, added Linux Analyzer security headers/throttling/artwork clamp, validated numeric Plex `playlist_id`, added native-app CORS allowlist (`capacitor://localhost`, etc.), switched Docker to non-root `USER roonsage`, secured Linux `secrets.json` creation (`0o600`), and hardened WebApp XSS/URL/CSS/ICS handling.
- **Wave 1 audit — Speed, Memory & Intelligence:** Eliminated ~37 GB inner-loop allocation churn in `LogisticRegression.fit`, added 0-MB `embeddingsSignature()` guard in `TasteModelV2`, switched `FeatureStore` incremental queries off `COALESCE(updated_at, analyzed_at)` and `contentSignature()` to `COUNT(embedding_model)`, added SQLite `temp_store=MEMORY` & `journal_size_limit`, upgraded `VectorIndex.dot` to `vDSP_dotpr`, added `StaticFileServer` in-memory caching, skipped gzip on already-compressed media, enabled immutable caching on `?v=` assets, pushed Roon zone/queue updates straight into `PlaybackEventHub`, evicted `sonicCache` and `URLCache` under memory pressure, and folded explicit `track_feedback` likes/dislikes into `TasteModelV2`.
- **Wave 1 audit — Onboarding, UX, Animations & iOS PWA:** Added a 4-step WebApp Setup Assistant (`js/onboarding.js`) with live Roon Extension approval guidance (`connection_state` + `POST /api/roon/reconnect`) and `POST /api/ai/test` button, appended `#token=` to Mac Analyzer loopback WebApp links, fixed iOS Safari Discover preview audio unlock, added a lightweight Service Worker (`sw.js`), converted `eq-dan`/`st-wave`/progress bars to GPU `transform: scaleX/Y()`, removed `dialog::backdrop` blur animation, paused idle Listening Room rAF loops, reused studio-clock SVG nodes, improved mobile touch targets (`>=44px`), `dvh` fallbacks, landscape safe areas, optimistic hearts/switches, and `boot.js` theme-color sync.
- **Wave 1 audit — Release Notes, AI Architecture & Bug Reporting:** Added `sync-release-notes.sh`, `sync-version.sh`, `GET /api/release-notes`, in-app **What's New** modal (`js/whatsnew.js`), and `AnalyzerUpdater` release-note links; fixed `release-analyzer.yml` to extract notes from `CHANGELOG.md`; added `ARCHITECTURE.md`, `GEMINI.md`, `AGENTS.md`, `docs/BUG_TRIAGE_AI.md`, updated `CLAUDE.md`/`PROJECT.md`/`check-local.sh`/templates, and added privacy-redacted `GET /api/diagnostics/bundle` plus the in-app **Report a Bug** modal (`js/bugreport.js` + `js/errors.js`) with one-click GitHub Issue and Claude/Gemini prompt copy.
- **New: Smart-AI Mixes.** Every morning a playlist about today, from your own library: albums that came out in this week, music from a country that celebrates its national day, or lyrics that suit the day and the weather. Turn it on under Scheduled. Each day costs one AI mix.
- **Mixes use the enrichment.** A song counts for more when its lyrics are about what you ask for, when its artist sounds like the one you name, or when the album's style fits. The story with a mix may use checked facts, such as the day an album came out; a sentence with a year that was not given is left out.
- **New page: Enrichment.** Look up an artist, album or song and see what each source found, what it knew nothing about and what was not fetched yet, with the full texts, dates and links. Fetch what is missing with one button. Also in the menu of a song, on the artist page and in Settings.
- **Fixed:** bands with a `,`, `/` or `&` in their name (AC/DC, Simon & Garfunkel, Earth, Wind & Fire) are looked up by their whole name. Before, they got the facts of someone else.
- **The page on a phone is better.** The player has a next button; swipe the song left or right to skip, up to open the listening room. Each page remembers how far down you were, and closing the listening room brings you back to where you came from, also on a computer. The top bar makes room while you read, and the theme moved to the menu More.
- **A phone on its side** gets the phone page, with the tabs and the player on one line, and a listening room that fits.
- Bigger buttons in the listening room, shorter track lists in a mix, and Discover shows its suggestions sooner.
- **Fixed:** the listening room opens at the line that is being sung. Before, the lyrics stood at the top until the next line came.
- **Docs:** the setup guide is new and written from the code; the old roadmap is gone.
- **Docs:** new README in English and Dutch with new pictures. `native/scripts/readme-screenshots.sh <version>` makes them again from made-up data.

### Analyzer v3.19.1 — Repairs and a calmer page (2026-12-30)

- **Fixed:** starting a second mix while the first was still loading no longer continues in the wrong zone; a command that Roon refuses is reported as failed; the DJ no longer turns birth years into founding years; the story of your year is checked against the real totals; listening numbers use your own time instead of UTC; guests on the home network can no longer change settings.
- **The page follows Roon live** over one open connection instead of asking every few seconds. One or two lost answers no longer show Roon as gone.
- **Pairing screen:** a device without access can ask for it on the page; you approve it under Devices.
- **Sound AI** opens with your earlier searches, sounds of your library and the star map. Texts from the server follow the language of the page.
- Artist pages, Your Year and the star map open faster. Browser tests run on every pull request.

Versions 3.8 to 3.19.0 are described in their GitHub releases and in `docs/STATE-archief-2026-12-30.md`.

### Analyzer v3.7.1 — Every analysed song counts (2026-12-28)

- **Tracks find their analysis by file.** Plex names a track after the album artist, the analyzer after the artist in the file, so songs on compilations looked as if they were never analysed. The file decides now, also for a second copy, and a Plex import no longer undoes it (`track_file_links`, migration `v60`). On the library it was built for: from 70,963 to 76,207 of 76,325 tracks.
- **Live recordings on the map**, with a button to hide them, and a line that says how many dots there are and how many songs are analysed. A mix of a circled area may contain live recordings.
- **Fixed:** a feature sync without new analyses counted as failed and was tried again every five minutes.

### Analyzer v3.7.0 — The listening room (2026-12-28)

Inspired by [SUB/WAVE](https://github.com/perminder-klair/subwave) (MIT).

- **Full-screen Now Playing (`#speelt`):** cover, turntable or retro display in the colours of the cover, lyrics that move along, and a DJ line about the song. The line is made from facts (`DJHost`); with an AI style the wording comes from your AI, and a line with a number or name that is not in the facts is dropped. Reading aloud happens on the device you are looking at, not on the Roon speakers.
- **The library as a sky:** `SoundMap` (UMAP) replaces the PCA map in the web app. Colour by genre, energy, year or plays, zoom, find what is playing, and circle an area to make a mix of it.
- **The week:** the schedules page shows when each playlist is refreshed, the latest and the next. A schedule can start by itself in a Roon zone (`play_zone`).
- **Better order in mixes:** tempo and key weigh more, and the order is improved as a whole after the first pick. Measured on 55 existing mixes: the average fit between songs went from 1.5 to 2.2 out of 5, with energy as close to its curve as before or closer. The fit is shown between the songs.
- **Real years:** the original release year from Deezer and MusicBrainz replaces the year of a reissue or compilation, in the background.
- **Endings:** the analyzer listens to the last seconds of each file to tell a fade from a cold stop; the DJ tools take it into account.
- **Fixed:** a background task started by hand just before it was due kept a whole processor core busy and held up the other tasks until it ended.
- Migration `v59`. English visitors see the part of the day in English.

### Analyzer v3.6.0 — WebApp Library Analyzer & Multi-Arch Linux Docker (2026-12-27)

- **Library Analyzer inside the WebApp (`#analyzer`):** Added a dedicated browser dashboard with 11-stage pipeline progress bars, animated ring gauges, start/pause/resume/re-analyze controls, per-stage run/cancel & auto-stage toggles, problem files viewer with retry action, device/network pairing controls (`token_hash` masking so raw tokens never leave the server), diagnostics summary, and database backup/vacuum/reset actions. Backed by new `GET /api/analyzer/overview`, `POST /api/analyzer/action`, `GET /api/analyzer/devices`, and `POST /api/analyzer/devices/{approve,reject,revoke,security}` routes (`Routes+Analyzer.swift`, `UnifiedAPIRouter.fallbackVersion = "3.6.0"`) with full EN + NL `i18n.js` parity and `UnifiedAPITests` coverage.
- **Cross-platform Swift-on-Linux server (`roonsage-server`):** Single shared Swift codebase now compiles and runs on Linux using `#if canImport(...)` guards, `PlatformPaths` (`ROONSAGE_DATA_DIR`), `OSAllocatedUnfairLock` and pure-Swift `vDSP_*` / Cooley-Tukey FFT shims, `ffmpeg`/`ffprobe` decoding & metadata extraction, polling folder watcher, SwiftNIO HTTP (`:5766` / `:5767`) & WebSocket (`MOO/1`) transports, and `dispatchMain()` graceful `SIGTERM`/`SIGINT` shutdown.
- **Optional ONNX Runtime CLAP backend:** Added `COnnxRuntime` C shim and `CLAPModel` Linux ONNX Runtime inference path plus `native/scripts/convert_clap_to_onnx.py` to export `CLAPAudio.onnx` / `CLAPText.onnx` and sidecars.
- **Multi-arch Docker (`linux/amd64` + `linux/arm64`):** Added multi-stage `Dockerfile` (building SQLite 3.48.0 with `FTS5` + `SNAPSHOT` for GRDB alongside ONNX Runtime `1.20.1` and `ffmpeg`), `docker-compose.yml` (`host` + documented bridge mode), `.dockerignore`, `.github/workflows/docker.yml` (GHCR multi-arch publish on tags), and [`docs/DOCKER.md`](docs/DOCKER.md). The Docker image is a **beta**; CI starts and tests it on both architectures (`native/scripts/smoke-docker.sh`).
- **Fixed before release:** `ROONSAGE_PORT` now really moves the web app; closed browser tabs no longer leave an event stream behind on Linux; the **Attributes** stage works on Linux and is part of the pipeline; the tuning form and text fields in the Library Analyzer keep what you are typing while the page refreshes.

### Analyzer v3.5.1 — Static theme & font routing fix (2026-12-27)

- Added `/themes.css` and `/fonts/*` to `LibraryShareServer`'s static bundled webapp allowlist so all 6 themes and the 3 self-hosted OFL variable fonts serve with `200 OK` (and `font/woff2`) live on `:5767` / `:5765`, backed by live HTTP `HEAD` regression checks in `UnifiedAPITests`.

### Analyzer v3.5.0 — Flagship redesign & AI-first webapp (2026-12-27)

- **MacStatus-inspired design system (`RoonSageWebApp`):** Self-hosted OFL variable fonts (*Instrument Sans*, *Jost*, *Spline Sans Mono*), **6 curated themes** (*Midnight*, *Sunset Amber*, *Aurora*, *OLED Black*, *Daylight*, *macOS Silver*) with FOUC-free persistence, frosted-glass topbar, 244px sidebar with glowing active indicator & live AI Engine footer card, spotlight card glow, and animated floating glass Now Playing bar with live equalizer.
- **AI Studio (`#maken`):** Ambient 4-cover glow hero composer, live AI model/daypart/weather/analyzed-tracks context pills, IME-safe `Enter` submit, quick track-count & arc selectors, personalized + starter prompt chips, 6-segment animated AI generation bar, AI liner notes callout, 3-tone composition bar, and vertical energy bar chart.
- **AI Music Discovery (`#ontdekken`):** New dedicated tab backed by `/api/discovery/recommendations`, `/api/discovery/run`, `/api/discovery/accept|reject`, and `/api/discovery/fragment` with vibe input, match scores, AI explanations, 30-second previews with circular progress ring, and thumbs up/down voting.
- **`⌘K` Command Palette & live AI Usage dashboard:** Instant global `⌘K` palette to launch an AI mix or Sonic AI search from any text, jump across tabs, control Roon, or switch themes. Settings now includes an interactive 30-day **AI Usage & Costs** chart (`GET /api/usage`) broken down by day, feature, and model.
- **Sonic AI & Taste Model v2:** Default sound-search view with starter CLAP prompt chips, theme-aware 2D sound map, and a Taste Intelligence hero card with animated glowing `AUC` accuracy ring.
- **macOS Dashboard AI highlight:** Added an **AI Curator** card (active model, `LibraryMode`, quick links) and **Open AI Webapp** toolbar button to `DashboardView`.
- **Docs & screenshots:** Refreshed all 5 anonymized English webapp screenshots (`docs/images/webapp/`) and rewrote `README.md` / `README.nl.md` leads to spotlight RoonSage's AI capabilities.

### Analyzer v3.4.0 — Roon-only mode & EN/NL webapp (2026-12-27)

- **Library mode option (`Roon only` / `Plex + Roon`):** Choose your mode explicitly in onboarding, macOS Settings → Integrations, or Webapp Settings (`POST /api/config` `library_mode`). **Roon only** runs mixes, scheduled playlists, and local artwork without Plex, exporting playlists atomically as `.m3u8` files to your Roon watched folder. Existing Plex setups automatically stay on **Plex + Roon**.
- **Full EN + NL webapp localization:** All 5 tabs, Roon bar, dialogs, and taste insights now support English and Dutch (auto-detecting browser language, with an explicit switcher in Settings).
- **Neutral locale & weather defaults:** Timezone uses `TimeZone.current` instead of `Europe/Amsterdam`, weather is off by default until coordinates are entered (no hardcoded De Bilt default), and mix titles/errors follow the chosen language.
- **Onboarding & cleanup:** Added an **Open Webapp** button and Roon Extension guidance to onboarding, updated release notes, added anonymized English webapp screenshots, removed dead retired `RoonSage.app` files (`Sources/RoonSage/`, `build-release.sh`, `release-macos.yml`), and removed private-repo links from public docs.

### Analyzer v3.3.1 — live playback position (2026-12-27)

- `/api/roon/now` and SSE `roon_now` report live interpolated playback position (`zonesWithLiveSeek`), while digest comparison ignores ticks to avoid needless pushes.

### Analyzer v3.3.0 — live SSE, audio streaming & covering indexes (2026-12-27)

- Added `GET/HEAD /api/audio/*` (512 KB chunked Range streaming + optional transcoding), `/api/events` SSE alias, `GET/PUT /api/wish`, `/api/analyzer/progress|unreadable|pause|resume`, covering SQLite indexes (`idx_tf_stats_cover`, `idx_tf_key_progress`, `idx_tl_found`), memory-pressure auto-pause/resume, and an AppKit `NSStatusItem` menubar controller.

### Analyzer v3.2.0 — what the AI costs (2026-12-26)

- **Usage:** every answer of the AI is counted: tokens in, repeated input, tokens out, and for what (mix, scheduled playlist, discovery, album tips). `GET /api/usage` gives it per day and model. Mistral shows this only on its own website; its usage API is for Enterprise plans. Prompts and answers are not kept.
- **Prices:** the prices of Mistral were out of date. Mistral Medium costs $1.50 in and $7.50 out per million tokens; it was counted at $0.40 and $2.00, so mixes were shown almost four times too cheap. Repeated input is counted at its lower price.
- **More models:** Mistral 5 Nano, GLM 5.3 Flash and DeepSeek V4.1 Flash are in the list, all through Mistral. Mistral Large 4 works: it spent all its room on thinking, and that was reported as a wrong model.
- **Mistral Medium is going away:** Mistral has replaced it with Large 4 and switches it off on 30 April 2027. It is marked as old in the list of models.

### Analyzer v3.1.0 — discoveries that are new, and that you can hear (2026-12-26)

- **Two groups:** *new for you* holds artists you don't have yet, each with an album to start with; *missing from your collection* holds albums by artists you already play. One tip per artist, two at most that hang on the same artist of yours, 40 in all.
- **Nothing you own:** another edition of an album (remaster, deluxe, "The" or not, a subtitle) counts as owned. A tip that you have seen stays away for three weeks.
- **More sources take part:** the AI's tips were lost when its reply was cut off, the ListenBrainz sources only worked with a token, and the artists you like were always asked in alphabetical order, so every round started from the same few. Each source now gets a fair share.
- **Sound:** the 30-second fragment of a tip is compared with your taste for 90 candidates, and weighs by rank.
- **Thumbs count:** accepting or rejecting a tip steers the next round: which artists it starts from, which genres and which sources it trusts.
- **An honest reason:** the reason says where a tip comes from ("related to Dire Straits, which you played 25 times this month"). It is put together from facts; the sentences that the AI wrote for this are gone.
- **Listen:** `GET /discovery/fragment?id=` gives a 30-second fragment of a tip.
- **Busy MusicBrainz:** a round waits when MusicBrainz pauses and asks again for the names that got no answer. Before, those candidates disappeared in silence.
- **Run status:** `GET /discovery/run-status` says `running` during a round. Before, it reported the previous round as complete, so apps stopped waiting at once.
- **ListenBrainz recommendations:** one failed request emptied them and blocked a new try for a day. They now stay, and the next try is an hour later.

### Analyzer v3.0.3 — diagnostics: mb_genres taxonomy stop & db:stats cache (2026-12-26)

- **MusicBrainz taxonomy (`mb_genres`):** `GenreEnricher.buildTaxonomy` now stops after 3 consecutive unavailable `parentGenres` replies (honoring `MusicBrainzClient.parentGenres`'s contract) and reports progress across Phase C so the `mb_genres` stage no longer triggers a false `stage_stalled` alert.
- **Database stats (`db:stats`):** `FeatureStore.stats(maxAge:)` caches recent aggregate snapshots; `analyzerHealth` polls reuse a 30 s snapshot and UI refreshes reuse a 5 s snapshot, preventing repeated full-table scans on the 517 MB database.

### Analyzer v3.0.2 — covers of scheduled playlists (2026-12-26)

- **Covers:** a scheduled playlist got a black cover with only its name, because the planner looked for the album art under the wrong key. The cover shows up to four albums of the mix again. When no album art can be read, Plex keeps the cover it has instead of getting an empty one.
- **MacStatus:** a dashboard on the same Mac can judge discoveries, start a discovery round and run a scheduled job, under `/api/discovery/accept|reject|run` and `/api/system/tasks/{name}/run`. The older addresses still ask for a token.

### Analyzer v3.0.1 — one server, one web page (2026-12-25)

MediaSage's mixes, planner and web page are part of the Analyzer. This version makes them do what MediaSage did, and tells what goes wrong.

- **Mixes:** an AI that fails, or picks too few tracks, is an error with its reason. Before, the mix was filled up in silence. Mixes hold only tracks that Plex has, with the AI's own reason for each. Demos, numbered takes and radio sessions stay out unless you ask for them. An artist appears once, twice at most, and artists you don't know yet get their share of the list the AI chooses from.
- **Live recordings:** a title counted as live when it had "live", "concert" or "acoustic" anywhere in it, so every piano concerto and "Stayin' Alive" were kept out of all mixes. About 2,600 tracks in the author's library take part again.
- **Library:** with more than one music library in Plex, the import read the first one, which could be the audiobooks. It now takes the one with the most tracks.
- **Planner:** a mix keeps its old tracks when Plex doesn't accept the new ones; switching a schedule off during a run is kept; a deleted playlist is made again.
- **Web page:** written again for phone and desktop, with covers, a player bar for Roon, searching instead of typing track numbers, adjusting a mix after it is made, and an icon for the home screen. Tabs: Maken, Automatisch, Zoeken, Smaak, Instellingen.
- **Speed:** searching went from 7 seconds to a hundredth of a second. Covers have their own request limit and stay in the browser for a week.
- **Moving from MediaSage:** a track skipped once is no longer taken over as a thumbs down.
- **Listening history:** the first import from ListenBrainz reads all 90 days, however many listens, and starts over when it was cut off.
- **MacStatus:** all fields it reads are there.

### Analyzer v2.2 — ready for other people (2026-12-25)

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
