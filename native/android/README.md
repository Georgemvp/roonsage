# RoonSage Android

Thin native Kotlin shell wrapping the unified `RoonSageWebApp` with native Android capabilities:

- **NSD auto-discovery** (`_roonsage._tcp.`) + manual LAN / Tailscale fallback URL picker (`MainActivity`, `ServerDiscovery`, `ServerUrlResolver`).
- **JS bridge** (`window.RoonSageAndroid`): haptics, server discovery, Keystore-backed token storage (`EncryptedSharedPreferences`), live now-playing sync, `openExternal` and `changeServer`. It answers only while the page is the configured server (`OriginGate`); other links open in the browser. Plain http is accepted only for private, Tailscale and `.local` hosts (`ServerUrlResolver.isAcceptableServer`).
- **Media3 `MediaSessionService`** (`PlaybackService`): Lock Screen, notification and Bluetooth headset transport controls relaying to `/api/roon/control`. While the page is hidden the service follows `/api/roon/now` itself and clears the lock screen when nothing plays. (Android Auto is not supported: there is no car app descriptor.)
- **Files and pairing:** the page's file inputs open the system picker; "save as file" goes through the bridge (`SaveFileRequest`) to the system save screen; a pairing link pasted in the server field pairs the app (`PairLink`). A crashed WebView process is reloaded at most twice a minute (`CrashLoopGuard`).
- **Home-screen Widget** (`NowPlayingWidgetProvider`): displays the active track with play/pause and next controls.
- **EN + NL strings** (`res/values/strings.xml`, `res/values-nl/strings.xml`).

## Build & Test

Open `native/android/` in Android Studio (Android SDK 35, JDK 17). The commands for the unit tests and the debug and release builds are in [`../../docs/COMMANDS.md`](../../docs/COMMANDS.md). There is no Gradle wrapper in the repository; CI uses Gradle 8.11.1. Release builds are signed from the environment (`ANDROID_KEYSTORE_PATH`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`); without them the release is unsigned. The unit tests were written without an Android SDK at hand, so CI is their first real run.

## CI / Releases

[`.github/workflows/release-android.yml`](../../.github/workflows/release-android.yml) runs unit tests and builds on pull requests that touch `native/android/**`, and on an `android-vX.Y.Z` tag builds the signed APK and AAB and publishes them on GitHub with the release notes.
