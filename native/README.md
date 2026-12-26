# RoonSage — Native Swift Unified Server, Audio Analyzer & Webapp

The actively-developed RoonSage: a single unified macOS app (`RoonSage Analyzer.app`) bundling the **Audio Analyzer** (`:5766`), the **Unified Intelligence Server** (`:5767` / optional `:5765` alias), and a zero-build ES6 **Webapp**. Pure Swift/SwiftUI on local **GRDB** databases — no Docker, no Python backend. Pairs with **[MacStatus](https://github.com/Georgemvp/MacStatus)** for unified web and iPhone control. For the product overview, features, and build/run instructions see the root **[README](../README.md)**.

## Layout

| Path | What it is |
|------|------------|
| `RoonSage/` | Unified SPM package. Targets: **RoonSageCore** (Roon/Plex client, sync, GRDB v52–v56, Taste v2, scheduler, `LibraryShareServer` + `UnifiedAPIRouter`), **RoonSageUI** (shared SwiftUI views), **RoonSageWebApp** (bundled zero-build ES6 webapp, `RoonSageAnalyzerApp`-only), **RoonSageMCP** (Claude Desktop stdio bridge), **AudioAnalysis** (lightweight DSP/identity, no Core ML models), **CLAPEngine** (CLAP Core ML models + single-pass decoder, Analyzer-only), **AnalyzerCore** (WAL `FeatureStore`, orchestration, HTTP v2 server, `AnalyzerDiagnostics`, calibration), and the executables (`RoonSageAnalyzerApp`, `roonsage-analyzer`, `roonsage-mcp`). *(The standalone `RoonSage` macOS desktop target has been retired from `Package.swift`.)* |
| `RoonProtocol/` | Dependency-free Roon transport protocol codec (MOO/SOOD) + `protocol-check`. |
| `iosapp/` | Legacy standalone iOS/iPadOS client (xcodegen — `project.yml` is the source of truth). Superseded on the author's setup by **[MacStatus](https://github.com/Georgemvp/MacStatus)**'s iOS app (`com.roonsage.ios`). |
| `assets/` | App icons + generators (`make-icon.swift`, `make-analyzer-icon.swift`, `make-launch-logo.swift`, `make-icns.sh`). |
| `scripts/` | Release builds (`build-analyzer-release.sh`, legacy `build-release.sh`), local deploy (`deploy-analyzer-local.sh`), migration/cutover scripts, and model setup. |
| `docs/`, `ROADMAP.md`, `SIGNING.md` | Native docs. Architecture: [`../docs/UNIFIED_ARCHITECTURE.md`](../docs/UNIFIED_ARCHITECTURE.md) and [`../docs/NATIVE_APP_AUDIT.md`](../docs/NATIVE_APP_AUDIT.md). |

## Common commands

```bash
# Tests (run from each package dir)
cd RoonSage      && ROONSAGE_CLAP_CPU_ONLY=1 swift test
cd RoonProtocol  && swift test

# Release-build sanity (CI is stricter than debug — run before tagging)
cd RoonSage && swift build -c release -Xswiftc -strict-concurrency=complete

# Localization & full local CI verification
./scripts/check-localization.sh --strict
./scripts/check-local.sh HEAD --no-report

# Lint (config at repo root)
swiftlint lint --config ../.swiftlint.yml

# Package the Analyzer / Unified Server app + DMG
./scripts/build-analyzer-release.sh 3.0.2
```

## Releases

Primary release track: **`analyzer-vX.Y.Z`** → triggers `Release Analyzer App` and publishes `RoonSage-Analyzer-<version>.dmg` + CLI zip.
Legacy/retired tracks: **`vX.Y.Z`** (standalone macOS desktop client, retired after `v1.10.301`) and **`ios-vX.Y.Z`** (legacy standalone iOS client, latest `ios-v1.8.0`; superseded by [MacStatus](https://github.com/Georgemvp/MacStatus)).
Versions are stamped into Info.plist from the tag at build time.
