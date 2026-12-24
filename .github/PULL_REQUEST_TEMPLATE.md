## Summary
Describe the change and why it matters.

## Verification
- [ ] `native/scripts/check-localization.sh --strict`
- [ ] `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ROONSAGE_CLAP_CPU_ONLY=1 swift test --package-path native/RoonSage`
- [ ] `swift build --package-path native/RoonSage -c release -Xswiftc -strict-concurrency=complete --product RoonSageAnalyzerApp`
- [ ] No private IPs, credentials, or personal paths introduced
