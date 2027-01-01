# Mobile releases: what the owner does by hand

CI builds and signs, and publishes notes on GitHub. A few things only the owner can do. Do each once, then tag.

## Both stores

1. Write the notes first: a section `### iOS vX.Y.Z` or `### Android vX.Y.Z` in `CHANGELOG.md` with a short "For users" list, then `native/scripts/sync-release-notes.sh`. `native/scripts/check-release-notes.sh --release ios X.Y.Z` (or `android`) must pass. Store "What's new" text: `native/scripts/sync-release-notes.sh --users X.Y.Z ios` (or `android`).
2. Store texts must say that RoonSage is an independent project, not made, approved or supported by Roon Labs, and that Roon is a trademark of Roon Labs. The README has the sentence to copy. Decide the final public name; the name contains "Roon", and a store may ask you to change it.
3. Publish the privacy policy: [`docs/PRIVACY.md`](PRIVACY.md) (GitHub renders it, and its address is the policy link in both stores). It is honest per app: the Android app and the iPhone web version talk only to the server you enter; the native iPhone version also contacts plex.tv, LRCLIB and Open-Meteo from the device. Keep it in step with the code.
3b. The store texts in English and Dutch are in [`docs/STORE_LISTING.md`](STORE_LISTING.md). Screenshots, the 512 px Play icon and the feature graphic still have to be made by hand.
4. Reviewers have no server. Give them either a demo server they can reach, or clear review notes that say the app needs a server you run, with an address and a token you supply for the review.

## iPhone and iPad (App Store Connect)

1. Apple Developer Program membership (team ID is in `native/iosapp/project.yml`).
2. In App Store Connect: create the app with bundle ID `com.roonsage.app`, and the widget ID `com.roonsage.app.widgets`.
3. Create an API key (App Store Connect, Users and Access, Integrations). Save the secrets `ASC_KEY_ID`, `ASC_KEY_ISSUER_ID` and `ASC_KEY_CONTENT` (the `.p8` file, base64). Optional: `APPLE_DISTRIBUTION_CERTIFICATE`, `APPLE_DISTRIBUTION_CERTIFICATE_PASSWORD`, `KEYCHAIN_PASSWORD`, `APPLE_TEAM_ID`.
4. Fill in the App Privacy answers (no data collected; the app ships `PrivacyInfo.xcprivacy`), age rating, screenshots and the review notes from step 4 above.
5. Tag `ios-vX.Y.Z`. The build goes to TestFlight; paste the "What to Test" text that the release job prints. Submit for review from App Store Connect.
6. Apple needs the iOS 27 SDK for uploads from April 2027; the workflow stops with a message if the Xcode on the runner is too old.

## Android (Google Play)

1. Google Play Console account. Create the app with package name `com.roonsage.android`.
2. Make an upload key once and keep it safe (lose it and you must ask Google to reset it):
   `keytool -genkeypair -v -keystore upload.jks -alias roonsage -keyalg RSA -keysize 4096 -validity 10000`
3. Save four repository secrets: `ANDROID_KEYSTORE_BASE64` (`base64 -i upload.jks`), `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`. A tag without them fails with a message that names the missing ones.
4. In Play Console: declare the foreground service type `mediaPlayback` (text in [`docs/PRIVACY.md`](PRIVACY.md), section for the store forms), turn on Play App Signing, fill in the Data safety form (no data collected, data stays on the device and the server you enter), content rating, target audience, the privacy policy link, screenshots and the review notes.
5. Tag `android-vX.Y.Z`. CI attaches the signed `.apk` and `.aab` and their checksums to a GitHub release. Upload the `.aab` in Play Console (Production, or Internal testing first) and paste the user notes.
6. Every upload needs a higher version code. CI uses the number of commits, so this holds as long as history is not rewritten.

## If the build fails

- "A release tag needs these repository secrets": add the named secrets, then move the tag or push a new one.
- "Release notes check FAILED": read the lines above it; the usual cause is a missing section for the version or a stale `release-notes.json`.
