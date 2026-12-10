import AudioAnalysis
import Foundation
#if os(iOS)
import UIKit
#endif

/// Token-, device-approval- and header-constants of the library share server.
/// Kept in RoonSageCore so CLIENT apps can pair and call the server without
/// linking the server itself (which lives in RoonSageShareServer and is linked
/// only by the analyzer/server app — see native/docs/CLIENT_SLIMMING_PLAN.md).
public enum ShareServerAuth {

    public static func headerValue(_ name: String, in header: String) -> String? {
        let lname = name.lowercased()
        for line in header.split(separator: "\r\n") {
            let kv = line.split(separator: ":", maxSplits: 1)
            if kv.count == 2, kv[0].lowercased() == lname {
                let v = kv[1].trimmingCharacters(in: .whitespaces)
                return v.isEmpty ? nil : v
            }
        }
        return nil
    }
    public static let defaultPort: UInt16 = 5767   // 5766 is the analyzer

    /// Bonjour service type this server advertises on the LAN so clients can find
    /// it by name instead of a hard-coded IP — a browse resolves to our *current*
    /// address, so a changed DHCP lease no longer strands the clients.
    public static let bonjourType = "_roonsage._tcp"

    // MARK: - Access token
    //
    // The server exposes the full library AND the synced settings — which carry
    // secrets (API keys, Last.fm session, Qobuz password). Binding on all
    // interfaces with no auth would hand those to anyone on the network. Every
    // endpoint but /health requires a shared secret, sent in `tokenHeader` (kept
    // out of the URL so it never lands in access logs). Same-machine (loopback)
    // callers are exempt; see `route`.

    /// Header a client sends its shared secret in.
    public static let tokenHeader = "X-RoonSage-Token"

    /// Per-IP brute-force throttle (5 consecutive bad tokens → 3 s of 429s).
    public static let authThrottler = AuthThrottler()

    /// Per-client request budget for callers that DO hold a valid token — the
    /// throttle above only covers guessing. See `RequestLimiter`.
    public static let requestLimiter = RequestLimiter()
    private static let tokenKey = "share_token"
    private static var cachedToken: String?

    /// The server's shared secret — generated once and persisted in the Keychain.
    /// Warmed in `start()` so request handling is a cache hit.
    public static func currentToken() -> String {
        if let c = cachedToken { return c }
        if let t = KeychainStore.load(key: tokenKey), !t.isEmpty { cachedToken = t; return t }
        var bytes = [UInt8](repeating: 0, count: 24)
        for i in bytes.indices { bytes[i] = .random(in: .min ... .max) }
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        KeychainStore.save(key: tokenKey, value: token)
        cachedToken = token
        return token
    }

    /// Token configured on this device — the server's generated one, or (on a
    /// client) the value the user pasted from the server. nil if unset.
    public static var configuredToken: String? { KeychainStore.load(key: tokenKey) }

    /// Set/clear the token on this device (client pairing UI).
    public static func setConfiguredToken(_ value: String) {
        let t = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { KeychainStore.delete(key: tokenKey); cachedToken = nil }
        else { KeychainStore.save(key: tokenKey, value: t); cachedToken = t }
    }

    /// When false unauthenticated requests are still served but logged — a grace
    /// window so existing clients keep working until they're paired. A *wrong*
    /// token is always rejected.
    ///
    /// Defaults to **true**: a fresh install must not hand `/library` and
    /// `/history` (the full listening profile) to anyone on the network while the
    /// user has not paired a device yet. The pending-approval queue is the
    /// intended way in — an unknown client is queued, not stranded. Same
    /// `object(forKey:) as? Bool ?? default` shape as `library_share_enabled`
    /// (RoonClient.swift), because `bool(forKey:)` cannot express "unset".
    public static var enforceToken: Bool {
        get { UserDefaults.standard.object(forKey: "share_token_enforce") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "share_token_enforce") }
    }

    // MARK: - Device approval (zero-config pairing)
    //
    // Instead of copy-pasting the master token onto every client, each client
    // mints its OWN random token (see `ensureDeviceToken`) and sends it plus a
    // friendly name in `deviceHeader`. An unknown token isn't a dead-end 401 any
    // more: the server files it in a pending queue that the analyzer app shows,
    // where the user taps "Accepteer" to move it into the approved set. The
    // master token still validates (existing paired clients keep working).

    /// Header a client sends its human-readable device name in.
    public static let deviceHeader = "X-RoonSage-Device"

    /// A client token the user has approved on the server. Stores only the
    /// SHA-256 of the token: the server never needs the clear text (it only ever
    /// *compares*), so a leaked store yields nothing usable.
    public struct ApprovedDevice: Codable, Sendable, Identifiable {
        public var id: String { tokenHash }
        public let tokenHash: String
        public var name: String
        public var approvedAt: Date
    }

    /// A client that has knocked with an unknown token and is awaiting approval.
    public struct PendingDevice: Codable, Sendable, Identifiable {
        public var id: String { token }
        public let token: String
        public var name: String
        public var ip: String
        public var firstSeen: Date
        public var lastSeen: Date
    }

    private static let deviceLock = NSLock()
    private static var _pending: [String: PendingDevice] = [:]
    /// Keyed on token hash, never on the token itself.
    private static var _approvedCache: [String: ApprovedDevice]?
    private static let approvedKey = "approved_devices"

    /// Caller must hold `deviceLock`.
    ///
    /// Devices approved by an older build were stored with their clear-text
    /// token; those are hashed in place on first read — a one-way migration that
    /// runs at most once and keeps every already-paired client working.
    ///
    /// Deliberately still UserDefaults, not the Keychain: once only the hash is
    /// stored, a reader of the store learns nothing usable (authenticating needs
    /// the pre-image), while a Keychain read on this path — which
    /// `isApprovedDevice` hits per request — risks the blocking SecurityAgent ACL
    /// prompt documented in `KeychainStore`. The master token stays in the
    /// Keychain because it IS a usable credential.
    private static func loadApprovedLocked() -> [String: ApprovedDevice] {
        if let c = _approvedCache { return c }
        let raw = UserDefaults.standard.data(forKey: approvedKey)
        var map: [String: ApprovedDevice] = [:]
        if let raw, let arr = try? JSONDecoder().decode([ApprovedDevice].self, from: raw) {
            map = Dictionary(arr.map { ($0.tokenHash, $0) }, uniquingKeysWith: { a, _ in a })
            _approvedCache = map
            return map
        }
        if let raw, let legacy = try? JSONDecoder().decode([LegacyApprovedDevice].self, from: raw) {
            for d in legacy where !d.token.isEmpty {
                let hash = SecretsEnvelope.tokenHash(d.token)
                map[hash] = ApprovedDevice(tokenHash: hash, name: d.name, approvedAt: d.approvedAt)
            }
            persistApprovedLocked(map)          // rewrites the store hashed-only
            Log.info("share-server: \(map.count) goedgekeurde apparaten omgezet naar hash-opslag", category: .network)
            return map
        }
        _approvedCache = map
        return map
    }

    /// The pre-migration on-disk shape: clear-text token. Decoded only to migrate.
    private struct LegacyApprovedDevice: Codable {
        let token: String
        var name: String
        var approvedAt: Date
    }

    /// Caller must hold `deviceLock`.
    private static func persistApprovedLocked(_ map: [String: ApprovedDevice]) {
        _approvedCache = map
        if let data = try? JSONEncoder().encode(Array(map.values)) {
            UserDefaults.standard.set(data, forKey: approvedKey)
        }
    }

    /// True when `token` has been approved on this server. Compares hashes, so
    /// the clear-text token is never stored anywhere to compare against.
    public static func isApprovedDevice(_ token: String) -> Bool {
        deviceLock.lock(); defer { deviceLock.unlock() }
        return loadApprovedLocked()[SecretsEnvelope.tokenHash(token)] != nil
    }

    /// True once at least one client has been paired. After the first approval the
    /// read grace window closes: every non-/health request then needs a valid
    /// token, so an un-paired peer can no longer read the library/history at all.
    public static func hasApprovedDevices() -> Bool {
        deviceLock.lock(); defer { deviceLock.unlock() }
        return !loadApprovedLocked().isEmpty
    }

    /// Hard cap on the pending-approval queue so an attacker rotating tokens/IPs
    /// can't grow it without bound (memory + a flooded "Apparaten" list).
    private static let maxPending = 50

    /// File (or refresh) an unknown-token client in the pending queue.
    public static func recordPending(token: String, name: String, ip: String) {
        deviceLock.lock(); defer { deviceLock.unlock() }
        if loadApprovedLocked()[SecretsEnvelope.tokenHash(token)] != nil { return }
        let now = Date()
        let display = name.isEmpty ? "Onbekend apparaat" : name
        if var p = _pending[token] {
            p.lastSeen = now
            if !name.isEmpty { p.name = name }
            if !ip.isEmpty { p.ip = ip }
            _pending[token] = p
        } else {
            // Evict the stalest entry when full (like AuthThrottler.maxEntries) so
            // the queue can't be flooded past a bounded size.
            if _pending.count >= Self.maxPending,
               let stalest = _pending.min(by: { $0.value.lastSeen < $1.value.lastSeen })?.key {
                _pending.removeValue(forKey: stalest)
            }
            _pending[token] = PendingDevice(token: token, name: display, ip: ip,
                                            firstSeen: now, lastSeen: now)
        }
    }

    /// Clients awaiting approval, oldest first.
    public static func pendingDevices() -> [PendingDevice] {
        deviceLock.lock(); defer { deviceLock.unlock() }
        return _pending.values.sorted { $0.firstSeen < $1.firstSeen }
    }

    /// Approved clients, oldest first.
    public static func approvedDevices() -> [ApprovedDevice] {
        deviceLock.lock(); defer { deviceLock.unlock() }
        return loadApprovedLocked().values.sorted { $0.approvedAt < $1.approvedAt }
    }

    /// Move a pending device into the approved set. Its next poll (~1.5s) succeeds.
    /// Takes the clear-text token (the pending queue is in-memory only) and stores
    /// its hash.
    @discardableResult
    public static func approveDevice(token: String) -> Bool {
        deviceLock.lock(); defer { deviceLock.unlock() }
        guard let p = _pending[token] else { return false }
        let hash = SecretsEnvelope.tokenHash(token)
        var map = loadApprovedLocked()
        map[hash] = ApprovedDevice(tokenHash: hash, name: p.name, approvedAt: Date())
        persistApprovedLocked(map)
        _pending[token] = nil
        return true
    }

    /// Drop a device from the pending queue without approving it.
    public static func rejectDevice(token: String) {
        deviceLock.lock(); defer { deviceLock.unlock() }
        _pending[token] = nil
    }

    /// Revoke a previously approved device (it drops back to 401 on its next
    /// poll). Keyed on the stored hash — the UI has the `ApprovedDevice`, not the
    /// token.
    public static func revokeDevice(tokenHash: String) {
        deviceLock.lock(); defer { deviceLock.unlock() }
        var map = loadApprovedLocked()
        map[tokenHash] = nil
        persistApprovedLocked(map)
    }

    /// This device's token for talking to a server: the configured one (master on
    /// the server, or a previously-set value on a client), or a freshly minted
    /// random client token persisted for next time. Lets clients pair with zero
    /// manual token entry — they just show up as "pending" on the server.
    public static func ensureDeviceToken() -> String {
        if let t = configuredToken, !t.isEmpty { return t }
        var bytes = [UInt8](repeating: 0, count: 24)
        for i in bytes.indices { bytes[i] = .random(in: .min ... .max) }
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        setConfiguredToken(token)
        return token
    }

    /// Friendly name this device advertises to the server for the approval list.
    public static var thisDeviceName: String {
        #if os(iOS)
        return UIDevice.current.name
        #else
        return Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        #endif
    }
}

/// Instance-side handle so RoonSageCore can start/stop the share server without
/// linking it: the analyzer app registers the factory, pure clients leave it nil.
public protocol ShareServerHost: AnyObject {
    func start() throws
    func stop()
}

public enum ShareServerHostFactory {
    public static var make: ((UInt16, DatabaseManager) -> ShareServerHost?)?
}
