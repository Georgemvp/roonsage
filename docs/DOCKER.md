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
2. Start the container:

```bash
docker compose up -d
```

This builds the image from source. To use the published image instead, replace `build: .` in `docker-compose.yml` with `image: ghcr.io/georgemvp/roonsage:latest`.

3. Open the WebApp at `http://<host-ip>:5767`, configure your AI provider in **Settings**, and authorize **RoonSage** in **Roon → Settings → Extensions**.

The server itself (`localhost`) always has access. Any other device needs an access code the first time: set `ROONSAGE_SHARE_TOKEN` to a code of your own and enter it on the page. After that you can approve new devices under **Analyzer → Devices**.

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
| `ROONSAGE_TRUST_HOME_NETWORK` | `false` | Set `"true"` to allow trusted private LAN / tailnet clients without pairing tokens |
| `ROONSAGE_SHARE_TOKEN` | *(auto)* | Optional fixed access token |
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
