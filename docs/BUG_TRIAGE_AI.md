# Bug reports and AI-assisted fixing

## For users: how to report a bug

The fastest way is inside RoonSage:

1. Open RoonSage and choose **Report a bug** (bottom of the side menu, or press the command key and K).
2. Say what went wrong and how to make it happen again.
3. Look at the report. RoonSage hides personal paths, tokens, keys and private addresses, but read it before you share it: what you type yourself is not checked.
4. Choose **Copy & open GitHub issue**. The form opens with the fields filled in. You need a GitHub account for that; without one, copy the report or save it as a file and send it to whoever runs your server.

You can also open the form yourself: [new bug report](https://github.com/Georgemvp/roonsage/issues/new?template=bug_report.yml).
For a security problem, do not open a public issue. Use a private advisory as described in [`SECURITY.md`](../SECURITY.md).

## For maintainers: from an issue to the files and the check

The form has the fields `version`, `area`, `platform`, `what`, `steps` and `report`, and a workflow turns the area into a label `area:...`.

1. Find the symptom in the table below. It names the first file to read, the test that covers it and how to reproduce it.
2. The full map of files and tests is in [`ARCHITECTURE.md`](../ARCHITECTURE.md). The checks are in [`docs/COMMANDS.md`](COMMANDS.md).
3. Read the `report` block of the issue. It holds the version, the shell (`RoonSageAndroid` or `RoonSageiOS`, with its version), the AI state without keys, the last mix runs (step reached, seconds, error) and the last warnings of the log, all redacted. The wish text and song titles are in it only when the reporter ticked the box.
4. Paste the prompt below into your AI tool, followed by the issue.

### Symptom table

| What the user sees | Where to look first | Test | How to reproduce |
|---|---|---|---|
| A mix stops halfway, or "something went wrong" after a while | `Server/MixProgress.swift` (state and step), `Curator/SmartMixGenerator.swift`, `Curator/MixPool.swift`; the run file `logs/runs/runs.jsonl` says which stage failed | `UnifiedMixTests`, `Audit4MixTests` | run the test class (docs/COMMANDS.md); in the app start a mix and read `recent_runs` in the report |
| The AI says it is not set up, or answers with an error | `LLMClient.swift`, `Server/UnifiedAPIRouter.swift` (`llm_configured`), `Curator/LLMUsage.swift` (monthly budget) | `LLMKeyBindingTests`, `LLMUsageTests` | Open Settings, press the AI test; `ai_state` in the report shows provider, model and budget without the key |
| Lock screen, widget or headset show the wrong song, or keep a song after it stopped | `js/roon.js` (`draw`, the only caller of `syncNativeNowPlaying`), `js/live.js` (stops while the page is hidden), `js/native-bridge.js`; Android `PlaybackService.kt` (follows `/api/roon/now` itself), `NowPlayingFollow.kt`, `NowPlayingWidgetProvider.kt`, `RoonControl.kt`; iPhone `WebAppBridgeView.swift`, `NowPlayingCenter.swift` | `bridge.test.mjs`, `NowPlayingFollowTest`, `ControlRequestTest` | Play in a zone, lock the phone, pause from another app, wait 30 seconds |
| The phone app shows "scanning" forever, or cannot find the server | `ServerDiscovery.kt`, `native/iosapp/Sources/WebAppBridgeView.swift` (`BonjourServerFinder`); on Docker the server does not announce itself, so type the address from the container log | `ServerUrlResolverTest`, `check-shell-policy.sh` | `docker logs <container>` prints the address; type it in the picker |
| Scanning the pairing QR code does not pair the phone | `js/pair.js`, `LibraryShareServer.swift`, `PairLink.kt`, `native/iosapp/Sources/WebShellPolicy.swift` (`pairLink`) | `PairLinkTest`, `check-shell-policy.sh`, `Audit4PairingSecurityTests` | Paste `http://<address>:5767/#pair=<ticket>` into the server field of the app |
| "Save as file" or an export does nothing in the phone app | `js/native-bridge.js` (`saveNativeFile`), `js/bugreport.js`; Android `SaveFileRequest.kt`, `MainActivity.kt`; iPhone `WebAppBridgeView.swift` (`presentSaveSheet`) | `SaveFileRequestTest`, `bridge.test.mjs` | Report a bug, choose "Save as file" |
| The phone app shows a white screen or closes by itself | Android `MainActivity.kt` (`onRenderProcessGone`, `CrashLoopGuard`); iPhone `webViewWebContentProcessDidTerminate` | `PairLinkTest` (the guard) | Hard to reproduce: open the galaxy page, switch apps for a while |
| Docker container stops at start, or no playlists appear in Roon | `Dockerfile`, `docker-entrypoint.sh`, `RoonSageServer/main.swift`; the container log names the folder that is not writable | `native/scripts/smoke-docker.sh` | Start with a data folder owned by root |
| The What's New screen or the version is wrong | `CHANGELOG.md`, `release-notes.json`, `js/whatsnew.js`, `native/scripts/check-release-notes.sh` | `native/scripts/test-guards.sh` | `native/scripts/check-release-notes.sh` |

### Where the logs and run files are

- `logs/roonsage.log` (and `roonsage.log.1`): the log, about 5 MB per file. Lines look like `[WARN ...]` and `[ERROR ...]`.
- `logs/runs/runs.jsonl`: one line per mix run with `run_id`, `outcome`, `duration_s`, `stages` (name and seconds) and `error`. The same folder holds `votes.jsonl` and the other run kinds.
- Where that is: the Mac app keeps the `logs` folder in `~/Library/Application Support/RoonSage/`, Docker in the data folder (`/data/logs` in the image). Read the newest lines first: `tail -n 100 <file>`.
- Paths, tokens, keys and addresses are redacted by `ShareRedactor` before anything goes in a report, but the files themselves are not: do not post them unread.

### The prompt

```text
You maintain RoonSage, the repository you are in.
1. Read ARCHITECTURE.md and AGENTS.md. Find the symptom in the table of docs/BUG_TRIAGE_AI.md and open the first file it names.
2. Treat the report as a guess. Find the exact file and line that shows the cause before you change anything. The report block holds recent_runs (last_stage, error), ai_state and recent_warnings: use them.
3. Reproduce it with the smallest failing test. The checks are listed in docs/COMMANDS.md.
4. Fix the cause with the smallest change. Do not weaken a test. Keep English and Dutch in step.
5. Add a short plain line under "### Unreleased" in CHANGELOG.md, as docs/COMMANDS.md says.
6. Run the checks for the part you changed (docs/COMMANDS.md) and quote their output.
7. Commit on a branch and do not push until I say so.

REPORT:
<paste the issue here>
```

## Privacy before you share a raw export

- No `/Users/<name>/`, `/home/<name>/` or drive paths.
- No `?token=...`, `Bearer ...` or API keys.
- No listening history, e-mail addresses or your own network addresses.
- The in-app reporter removes the known patterns; what you typed yourself you must read.
