# Security Policy

## Reporting a Vulnerability

Please report security issues privately via GitHub Security Advisories (do not open a public issue containing exploit details or credentials).

## Threat Model & Protections

- **Network exposure:** The Analyzer (`:5766`) and Share Server (`:5767`) listen on every network interface, without TLS. They are meant for your own network, Tailscale or ZeroTier. Do not forward these ports to the internet; put a TLS reverse proxy in front if you need that.
- **Every device needs your approval:** A new device shows up under **Devices** in the Analyzer and gets access after you approve it, or it uses the access token.
- **You can trust your own network:** With **Devices → Trust my home network and tailnet** (also in the setup wizard; off for a new installation) a device with a private address (home network, link-local, Tailscale `100.64.0.0/10`, or IPv6 on the same segment) needs **no token**. It can then read your library and listening history, stream your music files and control playback. Leave this off on a network that you share with others. Up to version 2.1 this was on by default; an existing installation keeps it on.
- **Tokens:** Devices without that trust need `X-RoonSage-Token` (or `?token=` for `/audio` and `/artwork`) for everything except `/health`. Tokens are compared in constant time, and repeated wrong tokens from one address get `429`.
- **Credentials:** API keys and account tokens are never sent to a device without a valid token, also not on your own network. Device tokens are stored as SHA-256 hashes. Synced settings seal credentials with AES-GCM (`SecretsEnvelope`), keyed by the token of the requesting device.
- **Websites in your browser:** No CORS header is sent, so a website cannot read answers from the servers. A website that points its own domain name at your Mac (DNS rebinding) needs a token: the exemption for your own network only holds when the server is addressed by IP address, by a name without dots, or under `.local`, `.lan`, `.internal`, `.home.arpa` or `.ts.net`. A command sent by a page from the internet (recognised by its `Origin` header) also needs a token.
- **Command line:** `roonsage-analyzer serve` has no token unless you set `ROONSAGE_SHARE_TOKEN`. It prints a warning at start.
- **Path traversal:** `/audio`, `/artwork`, and `/lyrics` accept only canonical `match_key` identifiers resolved server-side against `analyzer.db`.
- **Diagnostics:** `/health` exposes only counts (never paths or tokens). `/diagnostics` follows the rules above, never returns tokens or secrets, and normalizes file paths, UUIDs, timestamps and numbers when it clusters recurring errors.
- **Updates & model downloads:** A download whose published SHA-256 checksum is missing or does not match is refused. Before an update replaces the app, macOS must confirm that it is signed by the same Apple developer team as the running app. A refused update leaves the installed app in place.

## Privacy

RoonSage Analyzer has no telemetry, no account and no server of its own. Your audio files are only read, never changed and never uploaded. Analysis results, listening history and logs stay in `~/Library/Application Support/RoonSageAnalyzer` and `~/Library/Application Support/RoonSage` on your Mac.

These services do get requests, and therefore see your IP address:

| Service | What is sent | When |
|---|---|---|
| MusicBrainz, Deezer | Artist, title and album of your tracks | Genre and popularity lookups. On by default; the setup wizard and Settings can turn them off |
| GitHub | Nothing about you or your library | Daily check for a new version, and when you download the CLAP model |
| LRCLIB | Artist, title, album and length | Lyrics of songs that have none in the file, in the background for the whole library |
| Wikipedia, MusicBrainz, Deezer, TheAudioDB | Names of artists, albums and songs | Facts about what plays. Each has a switch under Settings → Enrichment |
| Deezer, MusicBrainz, ListenBrainz | Names of artists that you play | Discover |
| Open-Meteo | Your coordinates | Only after you enter them for the weather |
| Plex, Last.fm, ListenBrainz, Discogs, Genius, an AI provider | What that feature needs, such as listens or a playlist request | Only after you connect the account or enter a key |
