# Checks and commands

The one list of how to check a change. Other files (`GEMINI.md`, `AGENTS.md`, `docs/BUG_TRIAGE_AI.md`, `CLAUDE.md`,
`CONTRIBUTING.md`, the pull request template) point here and do not repeat it. `native/scripts/check-docs.sh` fails
when a path, script or test class named in these files does not exist.

Where a change lives: [`ARCHITECTURE.md`](../ARCHITECTURE.md). Which checks to run is the last column of its triage map.

## Every change

```bash
native/scripts/check-localization.sh --strict
native/scripts/check-release-notes.sh
native/scripts/check-docs.sh
native/scripts/test-guards.sh
```

- `check-localization.sh` keeps the English and Dutch strings of the Swift apps and of the Android app in step.
- `test-guards.sh` tests the guard scripts themselves with small fixture trees (CI runs it).
- `check-pr-notes.sh <base>` fails a pull request that changes user-facing files without a line in `CHANGELOG.md`; the label `no-user-visible-change` skips it. CI runs it.
- `check-release-notes.sh` checks that `release-notes.json` matches `CHANGELOG.md`, that user notes are short, and that the versions agree.
- `check-docs.sh` checks the docs named above.
- A user-visible change also needs a line under `### Unreleased` in `CHANGELOG.md` (a short "For users" note), then `native/scripts/sync-release-notes.sh`.

## Swift (Mac app, server, shared code)

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path native/RoonProtocol
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ROONSAGE_CLAP_CPU_ONLY=1 swift test --package-path native/RoonSage
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build --package-path native/RoonSage -c release -Xswiftc -strict-concurrency=complete --product RoonSageAnalyzerApp
```

The last line is the release build: it is stricter than a debug build, and CI runs it.

## Web page

```bash
cd native/webtests && CHROMIUM="$(find ~/Library/Caches/ms-playwright -name chrome-headless-shell -type f 2>/dev/null | head -n 1)" npm test
```

`native/webtests/web.test.mjs` is the browser test. Any new `GET /api/...` that the page calls on load goes into `native/webtests/fixtures.json`.

## iPhone and iPad app

```bash
native/scripts/check-shell-policy.sh
cd native/iosapp && xcodegen generate
cd native/iosapp && xcodebuild -project RoonSageiOS.xcodeproj -scheme RoonSageiOS -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -configuration Debug build CODE_SIGNING_ALLOWED=NO
```

`check-shell-policy.sh` compiles `native/iosapp/Sources/WebShellPolicy.swift` with `native/scripts/shell-policy-selftest.swift` and runs it. Never edit the generated `RoonSageiOS.xcodeproj`; change `native/iosapp/project.yml`.

`native/scripts/ui-verify.sh [folder]` photographs every screen in a simulator. The app then talks to the made-up server `native/webtests/app-demo.mjs`, never to a real one: a tap on a real one could start a paid mix.

## Android app

```bash
cd native/android && gradle testDebugUnitTest assembleDebug
```

The unit tests are in `native/android/app/src/test/java/com/roonsage/android/`. They cover only the logic that needs no Android classes. Without an Android SDK nothing here can be built; CI is the check.

## Everything, on a clean copy of a commit

```bash
native/scripts/check-local.sh HEAD --no-report
```

## Releases

| Tag | What it publishes | Notes |
|---|---|---|
| `analyzer-vX.Y.Z` | Mac app, command line tool, Docker image | `.github/workflows/release-analyzer.yml`, `.github/workflows/docker.yml` |
| `ios-vX.Y.Z` | TestFlight build | `.github/workflows/release-ios.yml` |
| `android-vX.Y.Z` | signed APK and AAB | `.github/workflows/release-android.yml` |

Before tagging: `native/scripts/sync-version.sh X.Y.Z` (analyzer only), a section `### Analyzer vX.Y.Z` (or `iOS`, `Android`) in `CHANGELOG.md` with a "For users" list, `native/scripts/sync-release-notes.sh`, then `native/scripts/check-release-notes.sh --release analyzer X.Y.Z`. What the owner does by hand for the stores: [`docs/MOBILE_RELEASE.md`](MOBILE_RELEASE.md).

## Rules that hold everywhere

- Never make a check pass by weakening it.
- Never run `git push` unless the person you work for asked for it.
- Stop a process through its port (`lsof -ti :PORT -sTCP:LISTEN`), never by program name.
