# RoonSage — Native Swift Unified Server, Audio Analyzer & Webapp

The actively-developed RoonSage: a single unified macOS app (`RoonSage Analyzer.app`) bundling the **Audio Analyzer** (`:5766`), the **Unified Intelligence Server** (`:5767` / optional `:5765` alias), and a zero-build **EN + NL ES6 Webapp**. Works in **Roon only** mode (no Plex required) or **Plex + Roon** mode. Pure Swift/SwiftUI on local **GRDB** databases — no Docker, no Python backend. For the product overview, features, and build/run instructions see the root **[README](../README.md)**.

## Layout

| Path | What it is |
|------|------------|
| `RoonSage/` | Unified SPM package. Targets: **RoonSageCore** (Roon client, optional Plex, `LibraryMode`, sync, GRDB v52–v58, Taste v2, scheduler, `LibraryShareServer` + `UnifiedAPIRouter`), **RoonSageUI** (shared SwiftUI views + EN/NL localization), **RoonSageWebApp** (bundled zero-build EN/NL ES6 webapp, `RoonSageAnalyzerApp`-only), **RoonSageMCP** (Claude Desktop stdio bridge), **AudioAnalysis** (lightweight DSP/identity, no Core ML models), **CLAPEngine** (CLAP Core ML models + single-pass decoder, Analyzer-only), **AnalyzerCore** (WAL `FeatureStore`, orchestration, HTTP v2 server, `AnalyzerDiagnostics`, calibration), and the executables (`RoonSageAnalyzerApp`, `roonsage-analyzer`, `roonsage-mcp`). |
| `RoonProtocol/` | Dependency-free Roon transport protocol codec (MOO/SOOD) + `protocol-check`. |
| `iosapp/` | The iPhone and iPad app (xcodegen — `project.yml` is the source of truth): a native version and a web version that wraps the page at `:5767`. Released as `ios-vX.Y.Z`. |
| `android/` | The Android app (Kotlin, Gradle): a thin shell around the page at `:5767`, with lock screen controls and a widget. Released as `android-vX.Y.Z`; see [`android/README.md`](android/README.md). |
| `assets/` | App icons + generators (`make-icon.swift`, `make-analyzer-icon.swift`, `make-launch-logo.swift`, `make-icns.sh`). |
| `scripts/` | Release build (`build-analyzer-release.sh`), local deploy (`deploy-analyzer-local.sh`), migration/cutover scripts, and model setup. |
| `docs/`, `SIGNING.md` | Native docs. Architecture: [`../docs/UNIFIED_ARCHITECTURE.md`](../docs/UNIFIED_ARCHITECTURE.md) and [`../docs/NATIVE_APP_AUDIT.md`](../docs/NATIVE_APP_AUDIT.md). |

## Common commands

All commands (tests, release-build check, localization, lint, packaging) are in [`../docs/COMMANDS.md`](../docs/COMMANDS.md). They are not copied here, so that they cannot drift.

## Releases

Primary release track: **`analyzer-vX.Y.Z`** → triggers `Release Analyzer App` and publishes `RoonSage-Analyzer-<version>.dmg` + CLI zip.
Retired track: **`vX.Y.Z`** (standalone macOS desktop client, retired after `v1.10.301` and removed in v3.4.0). Other tracks: **`ios-vX.Y.Z`** is not legacy: it is the current iPhone and iPad app, and **`android-vX.Y.Z`** is the Android app. Each platform has its own version and its own section in `CHANGELOG.md`.
Versions are stamped into Info.plist from the tag at build time.
