# Contributing to RoonSage

Thanks for considering a contribution. RoonSage is a Mac app and Linux
server in Swift, with a web page in plain JavaScript. The bar for a good contribution is: **does it work reliably on someone else's machine?**

## Repository layout

| Path | What |
|------|------|
| [`native/`](native/) | All code: the Swift packages, the web page, the browser tests, the scripts, the iPhone app and the Android app |
| `docs/` | API reference, Docker guide, audits |

## Build and test

```bash
git clone https://github.com/Georgemvp/roonsage.git
cd roonsage
```

Every check, with its command, is in [`docs/COMMANDS.md`](docs/COMMANDS.md). `native/scripts/check-local.sh HEAD --no-report`
runs them on a clean copy of a commit, and the workflows in `.github/workflows` run them on every pull request.
Where a change belongs is in [`ARCHITECTURE.md`](ARCHITECTURE.md).

### Code style (Swift)

- SwiftUI views; shared logic in `RoonSageCore`/`RoonSageUI`. GRDB for storage.
- Comments explain *why* (hidden constraints, workarounds), not *what*.
- **UI text exists in English and Dutch**; code and commit messages are English.
- Tests and pictures use made-up names and numbers, never a real library.

## Pull requests

- Keep PRs focused — one feature or fix per PR.
- Include a short description of *why* the change is needed, not just what.
- Screenshots for UI changes.
- Add a short plain line under `### Unreleased` in [`CHANGELOG.md`](CHANGELOG.md) for anything a user can see.
- Read [`AGENTS.md`](AGENTS.md) for the rules and `docs/guardrails/PROJECT.md` for the Roon API
  constraints before working on anything Roon-adjacent.
