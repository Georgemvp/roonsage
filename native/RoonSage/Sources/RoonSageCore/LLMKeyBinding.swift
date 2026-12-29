import Foundation

/// Which servers may receive the key of the "Custom" AI provider.
///
/// The other providers have a fixed address. "Custom" sends its key to whatever base URL is set, and any trusted
/// device at home may change settings: without this check, one request could point the key at a stranger's server.
/// A new address therefore needs the key typed in again.
enum LLMKeyBinding {
    private static let defaultsKey = "llm_custom_key_origins"

    /// nil until the key's addresses have been recorded once.
    static var origins: Set<String>? {
        get { UserDefaults.standard.stringArray(forKey: defaultsKey).map(Set.init) }
        set { UserDefaults.standard.set(newValue.map { $0.sorted() }, forKey: defaultsKey) }
    }

    /// `scheme://host:port`, so that http instead of https counts as another address.
    static func origin(_ raw: String) -> String? {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        return "\(scheme)://\(host):\(url.port ?? (scheme == "https" ? 443 : 80))"
    }

    /// Every address the custom key goes to with these settings, switched-off functions included.
    /// An address that cannot be read is returned as it is, so it never matches a known one.
    static func destinations(base: LLMConfig, features: [LLMFeature: LLMFeatureSetting]) -> Set<String> {
        var out: Set<String> = []
        func add(_ url: String) {
            let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { out.insert(origin(trimmed) ?? trimmed) }
        }
        if base.provider == .custom { add(base.baseURL) }
        for setting in features.values {
            let name = setting.provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let provider = LLMConfig.Provider.allCases.first { $0.rawValue.lowercased() == name } ?? base.provider
            guard provider == .custom else { continue }
            let own = setting.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            add(own.isEmpty ? base.baseURL : own)
        }
        return out
    }
}
