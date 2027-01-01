## Why
<!-- Briefly explain why this change is needed (and link any issue). -->

## What changed
- 

## Checklist
- [ ] Updated `CHANGELOG.md` (under `### Unreleased`) and ran `native/scripts/sync-release-notes.sh` (if user-visible)
- [ ] Kept EN + NL localization parity (`./native/scripts/check-localization.sh --strict` and `js/i18n.js`)
- [ ] `swift test` passes for `native/RoonProtocol` and `native/RoonSage` (`ROONSAGE_CLAP_CPU_ONLY=1`)
- [ ] Release build passes with `-Xswiftc -strict-concurrency=complete`
- [ ] Browser tests pass (`cd native/webtests && npm test`)
- [ ] Screenshots attached for UI changes (desktop + phone if applicable)
