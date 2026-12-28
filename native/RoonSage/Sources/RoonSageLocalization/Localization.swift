import RoonSageCore
import SwiftUI

// MARK: - Localization (C7 scaffolding)
//
// RoonSage shipped fully in Dutch with hardcoded literals. This establishes the
// mechanism to translate it: a `nl` (default) + `en` string catalogue lives in
// `Resources/*.lproj/Localizable.strings`, and lookups MUST go through
// `Bundle.module` — the classic SPM-library gotcha: a bare `Text("key")` or
// `String(localized:)` resolves against `Bundle.main` (the app), not the
// library bundle where these strings live, so it would silently fall back to the
// key. `LS`/`LT` below pin `.module`.
//
// Migration pattern (do this incrementally, screen by screen):
//   Text("Nu speelt")            → LT("nav.nowPlaying")
//   let s = "Instellingen"       → let s = LS("nav.settings")
// then add the key to both `nl.lproj` and `en.lproj`.

/// In-app language override. `system` follows the OS; the others force a locale
/// so the user can flip the app's language without changing their whole Mac/phone
/// — the switch is live because `LS` reads this on every call and `LT`/`Text`
/// resolve against the `\.locale` environment we pin at the root.
public enum LocalePreference: String, CaseIterable, Identifiable, Sendable {
    case system, nl, en

    public var id: String { rawValue }

    /// Label for the settings picker (shown in the *current* UI language).
    public var label: String {
        switch self {
        case .system: LS("lang.system")
        case .nl:     "Nederlands"
        case .en:     "English"
        }
    }

    /// The forced locale, or `nil` to follow the system.
    public var locale: Locale? {
        switch self {
        case .system: nil
        case .nl:     Locale(identifier: "nl")
        case .en:     Locale(identifier: "en")
        }
    }

    /// Current stored preference (read straight from UserDefaults so free
    /// functions like `LS` can honour it without a SwiftUI environment).
    public static var current: LocalePreference {
        LocalePreference(rawValue: UserDefaults.standard.string(forKey: "appLanguage") ?? "system") ?? .system
    }
}

/// Marker class so `Bundle(for:)` resolves the RoonSageUI module bundle.
private final class BundleToken {}

/// The RoonSageUI resource bundle, found DEFENSIVELY. `Bundle.module`'s generated
/// accessor calls `fatalError` when the SwiftPM resource bundle isn't beside the
/// executable at runtime — which crashed the whole app at launch when the release
/// script packaged the binary into a .app without copying `RoonSage_RoonSageUI.bundle`
/// (now fixed in build-release.sh). We replicate SwiftPM's own search but fall back
/// to `.main` so a missing/misplaced bundle degrades to the base (Dutch) strings
/// instead of a SIGTRAP at launch.
public let uiBundle: Bundle = {
    let bundleNames = ["RoonSage_RoonSageLocalization", "RoonSage_RoonSageUI"]
    let candidates = [
        Bundle.main.resourceURL,                                   // .app/Contents/Resources
        Bundle(for: BundleToken.self).resourceURL,
        Bundle.main.bundleURL,
        Bundle(for: BundleToken.self).bundleURL,
        Bundle.main.executableURL?.deletingLastPathComponent(),    // .app/Contents/MacOS
        Bundle(for: BundleToken.self).resourceURL?.deletingLastPathComponent(),
        Bundle(for: BundleToken.self).bundleURL.deletingLastPathComponent(),   // next to the .xctest
    ]
    for bundleName in bundleNames {
        for base in candidates.compactMap({ $0 }) {
            if let bundle = Bundle(url: base.appendingPathComponent("\(bundleName).bundle")) {
                return bundle
            }
        }
    }
    return .main
}()

private let languageBundles: [String: Bundle] = ["nl", "en"].reduce(into: [:]) { bundles, language in
    bundles[language] = uiBundle.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:))
}

/// The strings of the language chosen in Settings; without a choice, those of the system language. The `locale` of
/// `String(localized:bundle:locale:)` does not choose a translation, it only formats numbers and dates.
private var catalogue: Bundle {
    LocalePreference.current.locale.flatMap { languageBundles[$0.identifier] } ?? uiBundle
}

/// Localized `String`, resolved against the RoonSageUI bundle and honouring the
/// in-app language override.
public func LS(_ key: String.LocalizationValue) -> String {
    String(localized: key, bundle: catalogue, locale: LocalePreference.current.locale ?? .current)
}

/// Hands Core a way to localise the error toasts it produces.
///
/// Core sits below this target and cannot reach the string catalogue, so its
/// messages were hardcoded Dutch and appeared untranslated in an English UI —
/// the same class of bug as `localOutputLabel` below, and equally invisible to
/// `check-localization.sh` until it learned to read `CoreStrings` calls too.
///
/// Deliberately NOT `LS`: that takes a compile-time `LocalizationValue` and
/// returns the key itself when it is missing, which is precisely the "raw key
/// on screen" failure. A bundle lookup with a sentinel default returns nil for
/// an unknown key instead, so `CoreStrings` falls back to its Dutch literal.
///
/// Register once at launch; the closure re-reads the language preference on
/// every call, so switching language in Settings takes effect immediately.
public func installCoreStringsTranslator() {
    CoreStrings.register { LSDynamic($0) }
}

/// Look up a key that is only known at runtime, returning nil when it is absent.
///
/// `LS` takes a compile-time `String.LocalizationValue` and renders the key
/// itself on a miss — the "raw key on screen" failure. Callers who build a key
/// from data (`"playlistTemplate.\(id)"` over 63 generated ids) need the miss to
/// be visible as nil so they can fall back to something readable.
///
/// Note for `check-localization.sh`: keys reached this way are invisible to a
/// grep of the source, so their prefixes are listed in that script.
public func LSDynamic(_ key: String) -> String? {
    let missing = "\u{0}"
    let value = catalogue.localizedString(forKey: key, value: missing, table: nil)
    return value == missing ? nil : value
}

/// Localized name for the on-device output ("dit apparaat" / "deze Mac").
///
/// Lives here rather than in Core on purpose: `LS` resolves against the
/// RoonSageUI bundle and Core cannot reach it, which is exactly why
/// `localOutputLabel` was hardcoded Dutch — and why it escaped the
/// localization gate. It is not a key, so `check-localization.sh` could not see
/// it, and an English-language app still said "Dit apparaat".
public var localOutputLabel: String {
    #if os(macOS)
    LS("output.thisMac")
    #else
    LS("output.thisDevice")
    #endif
}

/// Localized `Text`, resolved against the RoonSageUI bundle. Respects the
/// `\.locale` environment (pinned at the root by `.appLanguage()`).
public func LT(_ key: LocalizedStringKey) -> Text {
    Text(key, bundle: uiBundle)
}

/// Pins the app's `\.locale` from the stored language override. Reactive: changing the preference builds everything
/// beneath it again, because a view that calls `LS` does not depend on `\.locale`. Apply once at the root, and keep
/// state that must survive the change (such as the selected tab) above it.
private struct AppLanguageModifier: ViewModifier {
    @AppStorage("appLanguage") private var lang: LocalePreference = .system
    func body(content: Content) -> some View {
        content
            .environment(\.locale, lang.locale ?? .autoupdatingCurrent)
            .id(lang)
    }
}

public extension View {
    /// Apply the in-app language override at the app root.
    func appLanguage() -> some View { modifier(AppLanguageModifier()) }
}
