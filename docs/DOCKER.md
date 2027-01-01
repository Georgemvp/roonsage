# Running RoonSage in Docker (Linux / NAS / Unraid / Proxmox)

RoonSage runs natively on macOS (Apple Silicon Neural Engine via Core ML), and also ships as a headless Linux server image (`roonsage-server`) for **x86_64 (`linux/amd64`)** and **ARM64 (`linux/arm64`)** hosts.

The Docker image bundles:
- The full **RoonSage AI WebApp** (`:5767`) — including the **Library Analyzer** tab (pipeline progress, problem files, device pairing, diagnostics & maintenance)
- The **Analyzer Feature API** (`:5766`)
- **Roon Core bridge** (`SOOD` discovery + `MOO/1` WebSocket transport)
- **`ffmpeg` / `ffprobe`** decoding, metadata extraction (ISRC, MBID, lyrics, cover art), BPM, Camelot key, energy, and EBU R128 loudness analysis
- **Optional ONNX Runtime CLAP backend** for Sonic AI embeddings, similarity search, and natural-language sound queries

> [!NOTE]
> On **macOS**, keep using the native `RoonSage Analyzer.app` (`.dmg`) for Apple Neural Engine speed. Docker Desktop on macOS/Windows does not reliably forward UDP multicast (`SOOD` port `9003`), so Docker is recommended for **Linux servers, Synology/QNAP NAS, Unraid, and Proxmox**.

> [!IMPORTANT]
> **The Docker image is a beta.** Every release starts and scans a test file on `amd64` and `arm64`, but it has not been proven on a large library yet. Please report problems in [Issues](https://github.com/Georgemvp/roonsage/issues).

## Quick Start (`docker compose`)

1. Edit `docker-compose.yml` to mount your music library (`/music:ro`) and Roon playlist folder (`/playlists`).
2. On Linux, give the folders on this machine to the user that RoonSage runs as (number 10001). Without this step Docker creates them for root and RoonSage cannot write:

```bash
mkdir -p data && sudo chown -R 10001:10001 data /path/to/roon/playlists
```

   Is the playlist folder shared with other programs? Leave its owner alone and add `user: "<uid>:<gid>"` of that owner to `docker-compose.yml` instead (then `data` needs the same owner). If this goes wrong, the log says which folder it is.
3. Start the container:

```bash
docker compose up -d
```

This builds the image from source. To use the published image instead, replace `build: .` in `docker-compose.yml` with `image: ghcr.io/georgemvp/roonsage:latest`.

4. Look at the log: `docker compose logs roonsage`. On the first start, when no device is paired yet and you did not set a token of your own, the log shows a block with a link such as `http://192.168.1.4:5767/#pair=...`. Open that link in your browser. It pairs that browser (it can be used once and works for 15 minutes; a fresh link is shown when it has expired) and you finish the setup there: configure your AI provider in **Settings** and authorize **RoonSage** in **Roon → Settings → Extensions**. The link never contains the master token.

Without a token or a pairing, even the container itself gets no access to settings: a request from `localhost` is only let in for plain reading (and, when you trust your home network, for the dashboard calls under `/api/`). Changing settings and managing devices always need a token or a paired browser.

To use a token of your own instead, set `ROONSAGE_SHARE_TOKEN` to at least 16 characters, for example the output of `openssl rand -hex 24`. A shorter value is refused (the log says so) and a generated token is used instead. After the first device is paired you can approve new devices under **Analyzer → Devices**.

**Trust and bridge networking do not mix.** In Docker's bridge mode (`ports:` instead of `network_mode: host`, also Docker Desktop and many NAS systems) the server sees every caller as the bridge address (for example `172.17.0.1`), and that counts as a private home address. With `ROONSAGE_TRUST_HOME_NETWORK=true` everybody who can reach the port, a port forward from the internet included, would then get in without a token. RoonSage cannot tell these callers apart, so it warns in the log at start when trust is on inside a container, and again when a caller from the `172.16.0.0/12` range is let in that way. Use host networking for trust, or leave trust off and pair each device.

Behind a reverse proxy (nginx, Caddy, Traefik, Cloudflare Tunnel): set `ROONSAGE_BEHIND_PROXY=1`, so that a request from the proxy is never taken for a caller on the same machine. Every request through the proxy then needs a token (the page and `/health` stay open). If the proxy forwards the address of the client and you want home-network devices to pass without a token, also list the proxy in `ROONSAGE_TRUSTED_PROXIES`.

Roon has to see the playlist folder and the music in the same position to each other as the container does (`/playlists` next to `/music`), because the `.m3u8` files use relative paths.

## Environment Variables

| Variable | Default | Description |
|---|---|---|
| `ROONSAGE_DATA_DIR` | `/data` | Persistent storage for databases, logs, secrets, backups, and optional CLAP ONNX models |
| `ROONSAGE_MUSIC_DIR` | `/music` | Music folder scanned by the analyzer |
| `ROONSAGE_PLAYLIST_DIR` | `/playlists` | Folder where `.m3u8` playlists are written for Roon |
| `ROONSAGE_PORT` | `5767` | WebApp & unified `/api/*` HTTP port |
| `ROONSAGE_ANALYZER_PORT` | `5766` | Analyzer Feature API port |
| `ROONSAGE_LIBRARY_MODE` | `roon` | `roon` (local folder + M3U8) or `plex_roon` (Plex + Roon) |
| `ROONSAGE_ROON_HOST` | *(auto)* | Optional explicit Roon Core IP (required in bridge networking) |
| `ROONSAGE_ROON_PORT` | `9330` | Roon Core HTTP/WebSocket port |
| `ROONSAGE_TRUST_HOME_NETWORK` | `false` | Set `"true"` to allow trusted private LAN / tailnet clients without pairing tokens. Only with `network_mode: host` (see the warning below) |
| `ROONSAGE_SHARE_TOKEN` | *(generated)* | Optional fixed access token, at least 16 characters (`openssl rand -hex 24`). A shorter one is refused and a generated one is used |
| `ROONSAGE_BEHIND_PROXY` | *(off)* | Set `1` when a reverse proxy runs on the same machine: a request from `localhost` is then never trusted on its own |
| `ROONSAGE_TRUSTED_PROXIES` | *(none)* | Comma-separated proxy addresses that may report the client address in `X-Forwarded-For` (the rightmost address that is not a listed proxy is used) |
| `ROONSAGE_LLM_API_KEY` | *(none)* | Optional AI provider API key |
| `ROONSAGE_PLEX_TOKEN` | *(none)* | Optional Plex token (when using `plex_roon`) |
| `TZ` | `UTC` | Time zone of the container, for example `Europe/Amsterdam`. Schedules have their own zone; the hours and days in your listening numbers and Your Year follow this one |
| `ROONSAGE_AUTO_START` | `true` | Automatically start the analysis pipeline on launch |

## Optional: Enable CLAP Sonic Search (ONNX Runtime)

The container starts immediately without CLAP models (scalar BPM/key/loudness/energy analysis + full AI Curator work out of the box). To enable 512-dim CLAP embeddings and natural-language Sonic Search on Linux:

1. Export the model files once using Python:

```bash
pip install torch transformers onnx onnxruntime numpy
python3 native/scripts/convert_clap_to_onnx.py --out ./data/clap
```

2. Reload CLAP from the WebApp (**Analyzer → Pipeline → Reload**), or restart the container.
