import AudioAnalysis
import Foundation
#if canImport(Security)
import Security
#endif

public enum KeychainStore {
    /// Per-process keychain service namespace. The always-on server build sets
    /// this to its own value so it never reads credential items created by a
    /// differently-signed sibling app (the Mac/iOS clients) — a cross-app read
    /// triggers a blocking SecurityAgent ACL prompt, which on the main thread
    /// freezes the app (it froze `RoonClient.handleOpen` reading the Roon token).
    /// Clients keep the default namespace, so their existing items stay readable.
    public static var serviceOverride: String?
    private static var service: String { serviceOverride ?? "com.roonsage.native" }

    /// A token that the owner sets in `ROONSAGE_SHARE_TOKEN` must be at least this long. A short one ("change-me")
    /// can be guessed over the network in hours; a generated token is 48 characters.
    public static let minimumShareTokenLength = 16

    /// The owner's `ROONSAGE_SHARE_TOKEN`, or nil when it is not set or too weak to use.
    public static func usableShareToken(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        return raw.count >= minimumShareTokenLength ? raw : nil
    }

    #if canImport(Security)
    /// Stores `value` under `key`. Returns false if the Keychain write failed
    /// (e.g. permission/disk error) so callers can surface lost-credential state
    /// instead of silently "succeeding".
    @discardableResult
    public static func save(key: String, value: String) -> Bool {
        let data = Data(value.utf8)
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key,
        ]
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData] = data
        // Device-only, post-first-unlock: the Roon token and scrobble keys
        // must not sync via iCloud Keychain or end up in device backups,
        // and background tasks (scrobbling) may need them while locked.
        attrs[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attrs as CFDictionary, nil)
        return status == errSecSuccess
    }

    public static func load(key: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    public static func delete(key: String) -> Bool {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
    #else
    private static let fileLock = NSLock()

    private static var secretsURL: URL {
        let dir = PlatformPaths.directory("config")
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        return dir.appendingPathComponent("secrets.json")
    }

    private static func envOverride(for key: String) -> String? {
        let env = ProcessInfo.processInfo.environment
        switch key {
        case "share_token":
            let raw = env["ROONSAGE_SHARE_TOKEN"]
            if let token = usableShareToken(raw) { return token }
            if let raw, !raw.isEmpty { warnAboutWeakShareToken(length: raw.count) }
            return nil
        case "plex_token":
            return env["ROONSAGE_PLEX_TOKEN"].flatMap { $0.isEmpty ? nil : $0 }
        case "llm_api_key":
            return env["ROONSAGE_LLM_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }
        default:
            return nil
        }
    }

    private static let weakTokenWarned = OSAllocatedUnfairLock<Bool>(initialState: false)

    /// Said once per start, never with the value itself.
    private static func warnAboutWeakShareToken(length: Int) {
        guard !weakTokenWarned.withLock({ let was = $0; $0 = true; return was }) else { return }
        Log.warning("ROONSAGE_SHARE_TOKEN is refused: it has \(length) characters and at least \(minimumShareTokenLength) are needed. "
                    + "A generated token is used instead. Make a good one with: openssl rand -hex 24", category: .network)
    }

    private static func loadStoreLocked() -> [String: String] {
        if case .ok(let dict) = SecretsFileStore.read(at: secretsURL) { return dict }
        return [:]
    }

    @discardableResult
    public static func save(key: String, value: String) -> Bool {
        fileLock.lock(); defer { fileLock.unlock() }
        return SecretsFileStore.update(at: secretsURL) { $0["\(service)::\(key)"] = value }
    }

    public static func load(key: String) -> String? {
        if let env = envOverride(for: key) { return env }
        fileLock.lock(); defer { fileLock.unlock() }
        let dict = loadStoreLocked()
        return dict["\(service)::\(key)"]
    }

    @discardableResult
    public static func delete(key: String) -> Bool {
        fileLock.lock(); defer { fileLock.unlock() }
        return SecretsFileStore.update(at: secretsURL) { $0.removeValue(forKey: "\(service)::\(key)") }
    }
    #endif
}

/// The secrets file of the Linux and Docker build (`config/secrets.json`), and the rules for keeping it safe. It has no
/// platform code, so it is tested on every platform.
///
/// - A file that is missing is an empty store. A file that cannot be read is NOT: writing then would replace all other
///   secrets (AI key, Plex token, paired devices) with the one new value, so the write is refused.
/// - A file that is there but is not valid JSON is kept next to the new one as `secrets.json.corrupt-<time>` before a
///   new one is started, so nothing is lost for good.
/// - The new file is written complete under a temporary name and moved over the old one in one step, so a crash
///   leaves the old file or the new one, never none.
enum SecretsFileStore {
    enum ReadResult {
        case missing
        case ok([String: String])
        /// The file exists but cannot be read now (permissions, I/O error).
        case unreadable
        /// The file is there and was read, but is not a valid store.
        case corrupt
    }

    static func read(at url: URL) -> ReadResult {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let data = try? Data(contentsOf: url) else { return .unreadable }
        guard let dict = try? JSONDecoder().decode([String: String].self, from: data) else { return .corrupt }
        return .ok(dict)
    }

    /// Applies `change` to the stored secrets and writes them back. False when nothing could be written.
    @discardableResult
    static func update(at url: URL, _ change: (inout [String: String]) -> Void) -> Bool {
        var dict: [String: String]
        switch read(at: url) {
        case .missing: dict = [:]
        case .ok(let d): dict = d
        case .unreadable:
            Log.error("secrets: \(url.lastPathComponent) cannot be read; not writing over it", category: .network)
            return false
        case .corrupt:
            let kept = url.deletingLastPathComponent()
                .appendingPathComponent("\(url.lastPathComponent).corrupt-\(Int(Date().timeIntervalSince1970))")
            guard (try? FileManager.default.copyItem(at: url, to: kept)) != nil else {
                Log.error("secrets: \(url.lastPathComponent) is damaged and could not be kept aside; not writing over it", category: .network)
                return false
            }
            Log.error("secrets: \(url.lastPathComponent) is damaged; kept as \(kept.lastPathComponent) and started a new one", category: .network)
            dict = [:]
        }
        change(&dict)
        return write(dict, to: url)
    }

    static func write(_ dict: [String: String], to url: URL) -> Bool {
        guard let data = try? JSONEncoder().encode(dict) else { return false }
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".secrets-\(UUID().uuidString).tmp")
        // Created with mode 0600 before any secret byte is written (no 0644 window).
        guard FileManager.default.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return false }
        // rename(2) replaces the old file atomically.
        guard rename(tmp.path, url.path) == 0 else {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
        return true
    }
}
