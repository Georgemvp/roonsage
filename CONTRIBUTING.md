# Contributing to RoonSage

Thanks for considering a contribution. RoonSage is a Mac app and Linux
server in Swift, with a web page in plain JavaScript. The bar for a good contribution is: **does it work reliably on someone else's machine?**

## Repository layout

| Path | What |
|------|------|
| [`native/`](native/) | All code: the Swift packages, the web page, the browser tests, the scripts and an older iOS app |
| `docs/` | API reference, Docker guide, audits |

## Build and test

```bash
git clone https://github.com/Georgemvp/roonsage.git
cd roonsage/native

# Swift tests
(cd RoonProtocol && swift test)
(cd RoonSage && ROONSAGE_CLAP_CPU_ONLY=1 swift test)

# Release build: stricter than a debug build
(cd RoonSage && swift build -c release -Xswiftc -strict-concurrency=complete --product RoonSageAnalyzerApp)

# Browser tests, with a made-up library
(cd webtests && npm ci && npx playwright install chromium && npm test)
```

`native/scripts/check-local.sh HEAD --no-report` runs every check on a clean
copy of a commit. `.github/workflows/native-tests.yml` does the same on every
pull request. The tags `analyzer-v*` and `ios-v*` start a release.

### Code style (Swift)

- SwiftUI views; shared logic in `RoonSageCore`/`RoonSageUI`. GRDB for storage.
- Comments explain *why* (hidden constraints, workarounds), not *what*.
- **UI text exists in English and Dutch**; code and commit messages are English.
- Tests and pictures use made-up names and numbers, never a real library.

## Pull requests

- Keep PRs focused — one feature or fix per PR.
- Include a short description of *why* the change is needed, not just what.
- Screenshots for UI changes.
- Read [`CLAUDE.md`](CLAUDE.md) for the repository structure and Roon API
  constraints before working on anything Roon-adjacent.
