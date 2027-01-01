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
            return env["ROONSAGE_SHARE_TOKEN"].flatMap { $0.isEmpty ? nil : $0 }
        case "plex_token":
            return env["ROONSAGE_PLEX_TOKEN"].flatMap { $0.isEmpty ? nil : $0 }
        case "llm_api_key":
            return env["ROONSAGE_LLM_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }
        default:
            return nil
        }
    }

    private static func loadStoreLocked() -> [String: String] {
        guard let data = try? Data(contentsOf: secretsURL),
              let dict = try? JSONDecoder().decode([String: String].self, from: data)
        else { return [:] }
        return dict
    }

    private static func saveStoreLocked(_ dict: [String: String]) -> Bool {
        guard let data = try? JSONEncoder().encode(dict) else { return false }
        let url = secretsURL
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".secrets-\(UUID().uuidString).tmp")
        do {
            // Create the file with mode 0600 before writing secret bytes (avoids 0644 TOCTOU window).
            let created = FileManager.default.createFile(
                atPath: tmp.path,
                contents: data,
                attributes: [.posixPermissions: 0o600]
            )
            guard created else { return false }
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            try FileManager.default.moveItem(at: tmp, to: url)
            return true
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
    }

    @discardableResult
    public static func save(key: String, value: String) -> Bool {
        fileLock.lock(); defer { fileLock.unlock() }
        var dict = loadStoreLocked()
        dict["\(service)::\(key)"] = value
        return saveStoreLocked(dict)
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
        var dict = loadStoreLocked()
        dict.removeValue(forKey: "\(service)::\(key)")
        return saveStoreLocked(dict)
    }
    #endif
}
