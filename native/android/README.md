# RoonSage Android

Thin native Kotlin shell wrapping the unified `RoonSageWebApp` with native Android capabilities:

- **NSD auto-discovery** (`_roonsage._tcp.`) + manual LAN / Tailscale fallback URL picker (`MainActivity`, `ServerDiscovery`, `ServerUrlResolver`).
- **JS bridge** (`window.RoonSageAndroid`): haptics, server discovery, Keystore-backed token storage (`EncryptedSharedPreferences`), live now-playing sync, `openExternal` and `changeServer`. It answers only while the page is the configured server (`OriginGate`); other links open in the browser. Plain http is accepted only for private, Tailscale and `.local` hosts (`ServerUrlResolver.isAcceptableServer`).
- **Media3 `MediaSessionService`** (`PlaybackService`): Lock Screen, notification, Bluetooth headset, and Android Auto transport controls relaying to `/api/roon/control`.
- **Home-screen Widget** (`NowPlayingWidgetProvider`): displays the active track with play/pause and next controls.
- **EN + NL strings** (`res/values/strings.xml`, `res/values-nl/strings.xml`).

## Build & Test

1. Open `native/android/` in Android Studio (or install Android SDK 35 + JDK 17).
2. Run unit tests: `gradle testDebugUnitTest` (there is no Gradle wrapper in the repository; CI uses Gradle 8.11.1).
3. Build debug APK: `gradle assembleDebug`.
4. Release builds are signed from the environment: set `ANDROID_KEYSTORE_PATH`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD`, then `gradle assembleRelease bundleRelease`. Without them the release is unsigned. The steps for the stores are in [`docs/MOBILE_RELEASE.md`](../../docs/MOBILE_RELEASE.md).

## CI / Releases

[`.github/workflows/release-android.yml`](../../.github/workflows/release-android.yml) runs unit tests and builds on pull requests that touch `native/android/**`, and on an `android-vX.Y.Z` tag builds the signed APK and AAB and publishes them on GitHub with the release notes.
