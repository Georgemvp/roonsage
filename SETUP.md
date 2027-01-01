# RoonSage setup guide

How to install RoonSage, connect your services and solve problems. What it does is in the [README](README.md); Docker has its [own guide](docs/DOCKER.md).

- [Install on a Mac](#install-on-a-mac)
- [Connect Roon](#connect-roon)
- [Let devices in](#let-devices-in)
- [The analysis](#the-analysis)
- [Choose an AI provider](#choose-an-ai-provider)
- [Save mixes to Roon or Plex](#save-mixes-to-roon-or-plex)
- [Other services](#other-services)
- [Claude Desktop](#claude-desktop)
- [Command line](#command-line)
- [Backups and updates](#backups-and-updates)
- [Where your data is](#where-your-data-is)
- [Problems](#problems)

---

## Install on a Mac

You need macOS 14 or later on Apple silicon. Choose a Mac that stays on.

1. Download `RoonSage-Analyzer-<version>.dmg` from [Releases](https://github.com/Georgemvp/roonsage/releases) and drag the app to Applications.
2. Open it and follow the wizard:

| Step | What you choose |
|---|---|
| 1 | Your music folder |
| 2 | Roon: enable RoonSage in Roon |
| 3 | An AI service, or none |
| 4 | Ready: a code for your phone, online lookups of genres and popularity, and the sound model |

The sound model is not part of the app. It is a one-time download of about 720 MB that starts at step 4 and installs itself; without it there is no search by sound, map or journey. If you stopped it, the button is at the top of the **Overview**.

The analysis takes about a day for every 10,000 songs, so several days for a large library. RoonSage works meanwhile, and after a restart it continues where it was.

3. Open the page with **Open Webapp**, or go to `http://localhost:5767`.

You can change every choice later. The app has its own **Settings**, and the page has **Settings** too. Turn on **Launch at login** in the app under **Settings → Server**.

The app is signed and notarized. If macOS still warns you, the download is damaged or comes from somewhere else: compare it with `SHA256SUMS.txt` in the release.

---

## Connect Roon

RoonSage searches your network for a Roon Core. In Roon, go to **Settings → Extensions** and enable **RoonSage Server**. After that it reads your library.

The search uses UDP multicast on port 9003, and the connection uses the port of your Core, usually 9330. Multicast does not pass through a VPN such as Tailscale or ZeroTier, so keep RoonSage and the Core on the same network. The Mac app has no field for the address of a Core. In Docker you can set it with `ROONSAGE_ROON_HOST`.

---

## Let devices in

The Mac that runs RoonSage always has access. Every other device needs it once:

1. Open `http://<address of the Mac>:5767` on the device, or scan the QR code under **Devices** in the app.
2. Choose **Ask for access**.
3. Approve it in the app under **Devices**, or in the browser of a paired device under **Analyzer → Devices**.

You can also enter the access code. It is in the app under **Settings → Server**.

To skip this at home, turn on **Trust my home network and tailnet** under **Devices**. Everyone on your network can then see your library and history and control Roon.

On a phone, add the page to the Home Screen. Away from home, use a VPN such as Tailscale. Don't open the ports to the internet: the connection is not encrypted.

---

## The analysis

It starts by itself and continues where it stopped. New files are found automatically. Follow it under **Analysis** in the app or **Analyzer** on the page.

Three settings matter most, under **Settings → Analysis** in the app:

- **Parallel analyses**: keep it at 3 for an external hard disk; raise it only for a fast SSD.
- **Excerpt length**: the full song by default. Shorter is faster and less precise.
- **Sound model**: download it here if you skipped it.

FLAC, ALAC, M4A, AAC, MP3, WAV and AIFF are read. Other formats are skipped.

---

## The phone apps

The page works in the browser of a phone. The RoonSage apps for iPhone, iPad and Android add lock screen controls and a widget. On the first start the app looks for your server on the Wi-Fi. A server in Docker is not found by itself: type `http://<address>:5767` once. To pair a phone, scan the code under **Devices** with the camera and open the link in the app, or paste the pairing link into the server field of the app. What the apps send where: [docs/PRIVACY.md](docs/PRIVACY.md).

## Choose an AI provider

You need one for mixes, scheduled mixes and album suggestions. Set it on the page under **Settings → AI & Costs**, or in the app under **Settings → Integrations**.

| Provider | What to fill in |
|---|---|
| **Ollama** (default) | Install [Ollama](https://ollama.com) and download a model. The address is normally `http://localhost:11434` |
| **Apple Intelligence** | Nothing. It needs macOS 26 and Apple Intelligence turned on |
| **Anthropic, OpenAI, Google Gemini, Mistral** | Your API key |
| **Custom** | The address of an OpenAI-compatible server, and its key if it has one |

A mix is the heaviest task: the AI gets a long list of songs and has to answer in a fixed form. A small local model may fail at that. You can choose another provider or model for each feature, or turn a feature off.

---

## Save mixes to Roon or Plex

**Roon:** RoonSage writes `.m3u8` files to a folder.

1. Make a folder next to your music, on the same disk.
2. In Roon, make sure that this folder is inside a folder that Roon watches.
3. Enter it on the page under **Settings → General → Roon playlist folder**.

The files refer to your music by relative path. Roon therefore has to see the playlist folder and the music in the same position to each other as RoonSage does.

**Plex:** choose **Plex + Roon** as the library mode and link Plex in the app under **Settings → Integrations**.

---

## Other services

All of these are optional.

| Service | What it adds | Where |
|---|---|---|
| **ListenBrainz** | Sends what you play, reads your listens and favourites | App: **Settings → Integrations**, with your user token |
| **Last.fm** | Sends what you play, imports your history | App: **Settings → Integrations**, with your own API key and secret |
| **Discogs, Genius, TheAudioDB** | More facts about songs and albums | Page: **Settings → Enrichment** |
| **Weather** | Scheduled mixes that follow the weather | Page: **Settings → General**, with your coordinates |
| **Spotify, YouTube Music** | Old listens from an export file | Page: **Settings** |
| **SoulSync, concerts, music news** | Extra parts of Discover | Page: **Settings** |

Which service gets what is in [SECURITY.md](SECURITY.md#privacy).

---

## Claude Desktop

Build the server on the Mac that runs RoonSage. You need Xcode.

```bash
cd native/RoonSage && swift build -c release --product roonsage-mcp
```

Add it to `~/Library/Application Support/Claude/claude_desktop_config.json` and restart Claude Desktop. Use the full path; `~` does not work here.

```json
{
  "mcpServers": {
    "roonsage": { "command": "/full/path/to/native/RoonSage/.build/release/roonsage-mcp" }
  }
}
```

It connects to Roon by itself, as a second extension that you enable once under **Settings → Extensions**. Claude does the choosing; RoonSage offers these tools:

| For | Tools |
|---|---|
| Roon zones | `roon_zones` `roon_play_pause` `roon_next` `roon_previous` `roon_set_volume` `roon_adjust_volume` `roon_mute` `roon_set_shuffle` `roon_set_repeat` `roon_transfer_zone` |
| Finding music | `roon_search_library` `search_qobuz` `filter_tracks` `get_albums` `get_genre_tree` `get_library_stats` `sync_library` |
| Playing and saving | `curate_and_play` `validate_playlist` `play_album` `save_playlist` `list_playlists` `play_playlist` `delete_playlist` |
| Your listening | `get_listening_history` `get_top_artists` `get_taste_profile` |

---

## Command line

Each release also has the command line tool `roonsage-analyzer`. Start it without arguments for all commands. Some examples:

```bash
roonsage-analyzer analyze /Volumes/Music --workers 3
roonsage-analyzer stats
roonsage-analyzer unreadable
roonsage-analyzer diagnostics --url http://127.0.0.1:5766 --export report.json
roonsage-analyzer backup ~/Desktop/analyzer.db
```

`roonsage-analyzer serve` asks for no token unless you set `ROONSAGE_SHARE_TOKEN`.

---

## Backups and updates

The app makes a copy of the analysis every week, checks it, and keeps the newest two. If the database is damaged, it offers to put back the newest good copy. You can make one yourself under **Settings → Maintenance**.

The app looks for a new version every day. It installs one only when you choose to, and only when the checksum and the signature are right.

---

## Where your data is

| What | Where |
|---|---|
| Library, history, mixes and settings of the page | `~/Library/Application Support/RoonSage/` |
| Analysis, sound model and its backups | `~/Library/Application Support/RoonSageAnalyzer/` |
| Log | `~/Library/Application Support/RoonSage/logs/roonsage.log` |

Keys and tokens are in the macOS Keychain. In Docker, everything is in the folder that you mount at `/data`, and the keys are in a file there that only the owner can read.

---

## Problems

**Roon is not found.** Check that the Core is on and on the same network, that no VPN or guest network sits between them, and that a firewall does not block UDP port 9003. Then look in Roon under **Settings → Extensions** whether RoonSage is enabled.

**The page does not open on another device.** Use the address of the Mac, not `localhost`. Allow RoonSage Analyzer in the firewall of macOS.

**No sound for "This device".** The browser can only play songs for which RoonSage has the file. Music that comes from a streaming service plays only through Roon.

**A mix fails.** The page shows the reason. Check the provider under **Settings → AI & Costs**, and try a stronger model.

**Search by sound finds nothing.** Download the sound model, and wait until enough songs have been through that step of the analysis.

**Songs are missing.** Look under **Analysis → Problem files** for files that could not be read, and try them again there. If the music is on an external disk, check that it is connected.

**The analysis is slow.** That is normal for a large library on a hard disk. The **Diagnostics** page shows what takes the time.

Still stuck? Open an [issue](https://github.com/Georgemvp/roonsage/issues) with the version and the export from **Diagnostics**. Read the export before you share it.
