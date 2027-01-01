# RoonSage Android

Thin native Kotlin shell wrapping the unified `RoonSageWebApp` with native Android capabilities:

- **NSD auto-discovery** (`_roonsage._tcp.`) + manual LAN / Tailscale fallback URL picker (`MainActivity`, `ServerDiscovery`, `ServerUrlResolver`).
- **JS bridge** (`window.RoonSageAndroid`): haptics, server discovery, Keystore-backed token storage (`EncryptedSharedPreferences`), and live now-playing sync.
- **Media3 `MediaSessionService`** (`PlaybackService`): Lock Screen, notification, Bluetooth headset, and Android Auto transport controls relaying to `/api/roon/control`.
- **Home-screen Widget** (`NowPlayingWidgetProvider`): displays the active track with play/pause and next controls.
- **EN + NL strings** (`res/values/strings.xml`, `res/values-nl/strings.xml`).

## Build & Test

1. Open `native/android/` in Android Studio (or install Android SDK 35 + JDK 17).
2. Run unit tests: `gradle testDebugUnitTest` (or `./gradlew testDebugUnitTest` after generating the Gradle wrapper with `gradle wrapper`).
3. Build debug APK: `gradle assembleDebug`.
4. Build Google Play bundle: `gradle bundleRelease` (configure your upload keystore via Play App Signing).

## CI / Releases

[`.github/workflows/release-android.yml`](../../.github/workflows/release-android.yml) runs unit tests and builds APKs/AABs automatically on PRs touching `native/android/**` and on `android-v*` tags.
