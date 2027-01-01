import AudioAnalysis
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
#if canImport(Network)
import Network
#endif
#if os(iOS)
import UIKit
#endif

/// Minimal HTTP server the client apps talk to. Exposes the synced library (so
/// the iPhone can import it instead of an hours-long Browse walk), the synced
/// settings, and — for the playback proxy — live playback state plus a command
/// endpoint so client apps control Roon through this server (only this process
/// registers a Roon extension).
///   GET  /library  → exportLibraryJSON()
///   GET  /history  → ListenSnapshot (taste-profile totals/top-artists/recent)
///   GET  /taste-analysis → TasteAnalysis (time/genre/decade + like/dislike summary)
///   GET  /settings → SyncableSettings
///   GET  /playback?zone=… → PlaybackSnapshot (live zones/now-playing/queue)
///   GET  /events?zone=… → text/event-stream: `playback`-events zodra de snapshot
///                         wijzigt, plus een keepalive-comment elke 30 s. Vervangt
///                         de poll van elke 1,5 s per client (zie PlaybackEventHub)
///   POST /command  → RemoteCommand (play/pause/volume/curate/…)
///   POST /track-feedback → TrackFeedback (like/dislike/clear a track)
///   GET  /feedback → [FeedbackEntry] (all like/dislike verdicts)
///   GET  /playlists → [PlaylistSummary] (all saved playlists)
///   POST /playlists → SavePlaylistRequest → {"id": n} (save a new playlist)
///   DELETE /playlists?id=n → delete a saved playlist
///   GET  /playlist-tracks?id=n → [TrackRecord] (stored tracks of a playlist)
///   GET  /radio-configs → [RadioConfig] (user-composed sonic radios)
///   POST /radio-configs → RadioConfig → {"id":"…"} (create OR update; upsert)
///   DELETE /radio-configs?id=… → delete a custom radio config
///   GET  /ai-radios → AIRadioManagement (auto radios + on/off selection state)
///   POST /ai-radio-selection → AIRadioSelectionRequest (toggle a radio / master / hide)
///   GET  /radio-hidden → [String] (radio ids hidden from the main Radio's screen)
///   GET  /artist-radios → [SonicRadioPlaylist] (last synced AI radios → Qobuz)
///   GET  /discover-weekly → DiscoverWeeklyPlaylist? (library-first weekly, or null)
///   POST /discover-weekly/refresh → rebuild this week now → DiscoverWeeklyPlaylist?
///   GET  /discovery/recommendations?kind=&limit= → [RecommendationItemDTO]
///   POST /discovery/accept | /discovery/play | /discovery/reject → DiscoveryActionRequest
///   POST /discovery/run    → kick a pipeline pass ({"ok":true})
///   GET  /discovery/run-status → DiscoveryRunStatus
///   GET  /discovery/fragment?id= → {"url","title","album"}: 30 seconds of a tip (404 when Deezer has none)
///   GET  /system/tasks → [TaskScheduler.TaskInfo] (cadans + laatste uitkomst per job)
///   POST /system/tasks/{name}/run → trigger een job nu (409 als hij al draait)
///   POST /api/discovery/accept|reject|run, /api/system/tasks/{name}/run → same actions, for a dashboard on this Mac
#if canImport(Darwin)
/// Non-blocking single-queue (`kqueue` / `DispatchSource`) IPv4 loopback TCP forwarder.
/// Bound strictly to `127.0.0.1:<listenPort>` via POSIX `bind` + `SO_REUSEADDR` so it coexists
/// with Tailscale Serve holding `<tailnet-ip>:<listenPort>` (which causes `NWListener` to fail
/// with `EADDRINUSE`), while keeping zero blocked threads regardless of concurrent keep-alive/SSE count.
private final class LoopbackPortAlias: @unchecked Sendable {
    private static let highWaterMark = 256 * 1024
    private static let readChunkSize = 65536
    private static let queueKey = DispatchSpecificKey<Bool>()

    private final class SourceSlot {
        let source: any DispatchSourceProtocol
        var isSuspended = false
        var isCancelled = false

        init(_ source: any DispatchSourceProtocol) {
            self.source = source
        }

        func resume() {
            guard isSuspended, !isCancelled else { return }
            isSuspended = false
            source.resume()
        }

        func suspend() {
            guard !isSuspended, !isCancelled else { return }
            isSuspended = true
            source.suspend()
        }

        func cancel() {
            guard !isCancelled else { return }
            isCancelled = true
            source.cancel()
            if isSuspended {
                isSuspended = false
                source.resume()
            }
        }
    }

    private final class FDCloser {
        let fd: Int32
        var remaining = 2

        init(_ fd: Int32) {
            self.fd = fd
        }

        func done() {
            remaining -= 1
            if remaining == 0 { Darwin.close(fd) }
        }
    }

    private final class RelayPair {
        private let clientFD: Int32
        private let backendFD: Int32
        private let queue: DispatchQueue
        private let onClose: (ObjectIdentifier) -> Void

        private var clientRead: SourceSlot!
        private var clientWrite: SourceSlot!
        private var backendRead: SourceSlot!
        private var backendWrite: SourceSlot!

        private var toBackend = Data()
        private var toClient = Data()
        private var clientEOF = false
        private var backendEOF = false
        private var clientShutdownSent = false
        private var backendShutdownSent = false
        private var backendConnecting: Bool
        private var isTornDown = false

        init(clientFD: Int32, backendFD: Int32, backendConnecting: Bool,
             queue: DispatchQueue, onClose: @escaping (ObjectIdentifier) -> Void) {
            self.clientFD = clientFD
            self.backendFD = backendFD
            self.backendConnecting = backendConnecting
            self.queue = queue
            self.onClose = onClose
        }

        func start() {
            let cRead = DispatchSource.makeReadSource(fileDescriptor: clientFD, queue: queue)
            let cWrite = DispatchSource.makeWriteSource(fileDescriptor: clientFD, queue: queue)
            let bRead = DispatchSource.makeReadSource(fileDescriptor: backendFD, queue: queue)
            let bWrite = DispatchSource.makeWriteSource(fileDescriptor: backendFD, queue: queue)

            clientRead = SourceSlot(cRead)
            clientWrite = SourceSlot(cWrite)
            backendRead = SourceSlot(bRead)
            backendWrite = SourceSlot(bWrite)

            cRead.setEventHandler { [weak self] in self?.handleRead(fromClient: true) }
            bRead.setEventHandler { [weak self] in self?.handleRead(fromClient: false) }
            cWrite.setEventHandler { [weak self] in self?.handleWrite(toClient: true) }
            bWrite.setEventHandler { [weak self] in self?.handleWrite(toClient: false) }

            let clientCloser = FDCloser(clientFD)
            let backendCloser = FDCloser(backendFD)
            cRead.setCancelHandler { clientCloser.done() }
            cWrite.setCancelHandler { clientCloser.done() }
            bRead.setCancelHandler { backendCloser.done() }
            bWrite.setCancelHandler { backendCloser.done() }

            clientRead.source.resume()
            backendRead.source.resume()
            clientWrite.isSuspended = true
            if backendConnecting {
                backendWrite.source.resume()
            } else {
                backendWrite.isSuspended = true
            }
        }

        private func handleRead(fromClient: Bool) {
            guard !isTornDown else { return }
            let fd = fromClient ? clientFD : backendFD
            var buf = [UInt8](repeating: 0, count: LoopbackPortAlias.readChunkSize)
            while !isTornDown {
                let n = buf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                if n > 0 {
                    if fromClient {
                        toBackend.append(contentsOf: buf[0..<n])
                        if toBackend.count >= LoopbackPortAlias.highWaterMark {
                            clientRead.suspend()
                        }
                        backendWrite.resume()
                        if toBackend.count >= LoopbackPortAlias.highWaterMark { break }
                    } else {
                        toClient.append(contentsOf: buf[0..<n])
                        if toClient.count >= LoopbackPortAlias.highWaterMark {
                            backendRead.suspend()
                        }
                        clientWrite.resume()
                        if toClient.count >= LoopbackPortAlias.highWaterMark { break }
                    }
                } else if n == 0 {
                    if fromClient {
                        clientEOF = true
                        clientRead.suspend()
                        if toBackend.isEmpty { sendShutdown(toClient: false) }
                    } else {
                        backendEOF = true
                        backendRead.suspend()
                        if toClient.isEmpty { sendShutdown(toClient: true) }
                    }
                    checkFinished()
                    return
                } else {
                    if errno == EAGAIN || errno == EWOULDBLOCK { return }
                    if errno == EINTR { continue }
                    teardown()
                    return
                }
            }
        }

        private func handleWrite(toClient isClient: Bool) {
            guard !isTornDown else { return }
            if !isClient, backendConnecting {
                var sockErr: Int32 = 0
                var len = socklen_t(MemoryLayout<Int32>.size)
                if getsockopt(backendFD, SOL_SOCKET, SO_ERROR, &sockErr, &len) != 0 || sockErr != 0 {
                    teardown()
                    return
                }
                backendConnecting = false
            }

            let fd = isClient ? clientFD : backendFD
            while !isTornDown {
                let count = isClient ? toClient.count : toBackend.count
                if count == 0 {
                    if isClient {
                        clientWrite.suspend()
                        if backendEOF { sendShutdown(toClient: true) }
                    } else {
                        backendWrite.suspend()
                        if clientEOF { sendShutdown(toClient: false) }
                    }
                    checkFinished()
                    return
                }
                let written = isClient
                    ? toClient.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
                    : toBackend.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
                if written > 0 {
                    if isClient {
                        if written == toClient.count {
                            toClient.removeAll(keepingCapacity: toClient.count <= LoopbackPortAlias.readChunkSize)
                        } else {
                            toClient = Data(toClient.dropFirst(written))
                        }
                        if toClient.count < LoopbackPortAlias.highWaterMark && !backendEOF {
                            backendRead.resume()
                        }
                    } else {
                        if written == toBackend.count {
                            toBackend.removeAll(keepingCapacity: toBackend.count <= LoopbackPortAlias.readChunkSize)
                        } else {
                            toBackend = Data(toBackend.dropFirst(written))
                        }
                        if toBackend.count < LoopbackPortAlias.highWaterMark && !clientEOF {
                            clientRead.resume()
                        }
                    }
                } else if written < 0 {
                    if errno == EAGAIN || errno == EWOULDBLOCK { return }
                    if errno == EINTR { continue }
                    teardown()
                    return
                } else {
                    return
                }
            }
        }

        private func sendShutdown(toClient isClient: Bool) {
            if isClient {
                guard !clientShutdownSent else { return }
                clientShutdownSent = true
                Darwin.shutdown(clientFD, SHUT_WR)
            } else {
                guard !backendShutdownSent else { return }
                backendShutdownSent = true
                Darwin.shutdown(backendFD, SHUT_WR)
            }
        }

        private func checkFinished() {
            if clientEOF && backendEOF && toBackend.isEmpty && toClient.isEmpty {
                teardown()
            }
        }

        func teardown() {
            guard !isTornDown else { return }
            isTornDown = true
            onClose(ObjectIdentifier(self))
            clientRead?.cancel()
            clientWrite?.cancel()
            backendRead?.cancel()
            backendWrite?.cancel()
        }
    }

    private let listenPort: UInt16
    private let targetPort: UInt16
    private let queue = DispatchQueue(label: "nl.roonsage.web-alias", qos: .userInitiated)
    private var listenSource: (any DispatchSourceRead)?
    private var activePairs: [ObjectIdentifier: RelayPair] = [:]

    init(listenPort: UInt16, targetPort: UInt16) {
        self.listenPort = listenPort
        self.targetPort = targetPort
        queue.setSpecific(key: Self.queueKey, value: true)
    }

    func start() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        Self.configureSocket(fd, reuseAddr: true)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = listenPort.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)

        let bindRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EADDRINUSE
            Darwin.close(fd)
            throw POSIXError(code)
        }
        guard Darwin.listen(fd, SOMAXCONN) == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            Darwin.close(fd)
            throw POSIXError(code)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptPending(listenFD: fd) }
        source.setCancelHandler { Darwin.close(fd) }
        queue.sync { listenSource = source }
        source.resume()
        Log.info("share-server: unified web alias listening on 127.0.0.1:\(listenPort) -> 127.0.0.1:\(targetPort) (kqueue)", category: .network)
    }

    func stop() {
        let body = {
            if let source = self.listenSource {
                self.listenSource = nil
                source.cancel()
            }
            let pairs = Array(self.activePairs.values)
            self.activePairs.removeAll()
            for pair in pairs { pair.teardown() }
        }
        if DispatchQueue.getSpecific(key: Self.queueKey) == true {
            body()
        } else {
            queue.sync(execute: body)
        }
    }

    private func acceptPending(listenFD: Int32) {
        while true {
            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK { return }
                if errno == EINTR { continue }
                return
            }
            Self.configureSocket(clientFD, reuseAddr: false)
            let (backendFD, connecting) = Self.openBackendSocket(port: targetPort)
            guard backendFD >= 0 else {
                Darwin.close(clientFD)
                continue
            }
            let pair = RelayPair(
                clientFD: clientFD,
                backendFD: backendFD,
                backendConnecting: connecting,
                queue: queue
            ) { [weak self] id in
                self?.activePairs.removeValue(forKey: id)
            }
            activePairs[ObjectIdentifier(pair)] = pair
            pair.start()
        }
    }

    private static func configureSocket(_ fd: Int32, reuseAddr: Bool) {
        var one: Int32 = 1
        if reuseAddr {
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        }
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
    }

    private static func openBackendSocket(port: UInt16) -> (fd: Int32, connecting: Bool) {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return (-1, false) }
        configureSocket(fd, reuseAddr: false)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
        let res = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if res == 0 { return (fd, false) }
        if errno == EINPROGRESS { return (fd, true) }
        Darwin.close(fd)
        return (-1, false)
    }

    deinit {
        stop()
    }
}
#endif

private actor LibraryCacheStore {
    private var cache: (sig: String, data: Data)?

    func get(for sig: String) -> Data? {
        if let cache, cache.sig == sig { return cache.data }
        return nil
    }

    func set(sig: String, data: Data) {
        cache = (sig, data)
    }
}

public final class LibraryShareServer: @unchecked Sendable {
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

    /// Per-client brute-force throttle (5 consecutive bad tokens → 3 s of 429s, then doubling up to 15 minutes).
    static let authThrottler = AuthThrottler()

    /// The key the throttle counts a caller under. Behind Tailscale Serve or a proxy that the owner listed, every
    /// request comes from the proxy's own address, so that would make one bad guesser lock out everybody. For those
    /// callers it is the client address the proxy reported. Any other peer is counted under its own address, because
    /// a client can write whatever it likes in `X-Forwarded-For`.
    static func throttleKey(header: String, peerIP: String) -> String {
        caller(header: header, peerIP: peerIP).key
    }

    /// Who is knocking: the key the throttle counts, the address to show, and the way it reached us.
    struct Caller { let key: String; let ip: String; let via: String }

    static func caller(header: String, peerIP: String) -> Caller {
        let loopback = ClientOrigin.isLoopbackAddress(peerIP)
        let verdict = ClientOrigin.classify(rawHeader: header, peerIP: peerIP, peerIsLoopback: loopback,
                                            trustedProxies: trustedProxies)
        return caller(verdict: verdict, peerIP: peerIP, peerIsLoopback: loopback)
    }

    /// A proxy on this Mac that gives no client address hides everybody behind 127.0.0.1. Those callers get a key of
    /// their own ("proxy:" prefix, a higher threshold in `AuthThrottler`), so they neither share a bucket with the
    /// Mac's own page nor lock each other out.
    static func caller(verdict: ClientOrigin.Verdict, peerIP: String, peerIsLoopback: Bool) -> Caller {
        switch verdict.kind {
        case .tailscaleServe:
            return Caller(key: verdict.clientIP ?? "proxy:\(peerIP)", ip: verdict.clientIP ?? peerIP, via: "tailscale")
        case .trustedProxy:
            return Caller(key: verdict.clientIP ?? "proxy:\(peerIP)", ip: verdict.clientIP ?? peerIP, via: "proxy")
        case .needsToken:
            return Caller(key: peerIsLoopback ? "proxy:\(peerIP)" : peerIP, ip: peerIP, via: "proxy")
        case .directLoopback, .ordinary:
            return Caller(key: peerIP, ip: peerIP, via: "direct")
        }
    }

    /// Per-client request budget for callers that DO hold a valid token — the
    /// throttle above only covers guessing. See `RequestLimiter`.
    static let requestLimiter = RequestLimiter()
    private static let tokenKey = "share_token"
    /// Not private, so that a test can set a token instead of asking for the real one in the Keychain.
    static var cachedToken: String?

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
        if t.isEmpty { KeychainStore.delete(key: tokenKey); cachedToken = nil } else { KeychainStore.save(key: tokenKey, value: t); cachedToken = t }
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

        public init(tokenHash: String, name: String, approvedAt: Date) {
            self.tokenHash = tokenHash
            self.name = name
            self.approvedAt = approvedAt
        }
    }

    /// A client that has knocked with an unknown token and is awaiting approval.
    public struct PendingDevice: Codable, Sendable, Identifiable {
        public var id: String { token }
        public let token: String
        public var name: String
        public var ip: String
        public var firstSeen: Date
        public var lastSeen: Date
        /// How the request reached us: "direct", "tailscale" (Tailscale Serve) or "proxy" (any other proxy).
        public var via: String

        public init(token: String, name: String, ip: String, firstSeen: Date, lastSeen: Date, via: String = "direct") {
            self.token = token
            self.name = name
            self.ip = ip
            self.firstSeen = firstSeen
            self.lastSeen = lastSeen
            self.via = via
        }

        /// The short code the waiting device shows and the owner's list shows, so the two can be matched.
        public var code: String { LibraryShareServer.confirmationCode(token: token) }
    }

    /// Last 6 characters of the key, upper case. Not a secret: the key itself never leaves the device.
    public static func confirmationCode(token: String) -> String {
        String(token.suffix(6)).uppercased()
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
    /// One address can keep this many devices waiting; more would let a stranger bury the real ones.
    static let maxPendingPerAddress = 5
    /// A waiting device that has not asked again for this long is forgotten (stale rows from reinstalls).
    static let pendingLifetime: TimeInterval = 3600
    static let maxDeviceNameLength = 60

    enum PendingOutcome: Equatable {
        /// The key was not known before: this is the first knock.
        case added
        /// The key was already waiting: a poll, not a new guess.
        case existing
        /// Not queued: the address already has the maximum waiting.
        case refused
    }

    /// A name a device gives itself is untrusted text that the owner reads before approving: no control or invisible
    /// characters, at most 60 characters.
    static func sanitizedDeviceName(_ raw: String) -> String {
        let bad: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator,
                                                 .unassigned, .privateUse, .surrogate]
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: raw.unicodeScalars.filter { !bad.contains($0.properties.generalCategory) })
        let cleaned = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        return String(cleaned.prefix(maxDeviceNameLength)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func prunePendingLocked(now: Date) {
        _pending = _pending.filter { now.timeIntervalSince($0.value.lastSeen) < pendingLifetime }
    }

    /// File (or refresh) an unknown-token client in the pending queue.
    @discardableResult
    static func recordPending(token: String, name: String, ip: String, via: String = "direct", now: Date = Date()) -> PendingOutcome {
        deviceLock.lock(); defer { deviceLock.unlock() }
        if loadApprovedLocked()[SecretsEnvelope.tokenHash(token)] != nil { return .existing }
        prunePendingLocked(now: now)
        let cleaned = sanitizedDeviceName(name)
        let display = cleaned.isEmpty ? "Onbekend apparaat" : cleaned
        if var p = _pending[token] {
            p.lastSeen = now
            if !cleaned.isEmpty { p.name = cleaned }
            if !ip.isEmpty { p.ip = ip }
            p.via = via
            _pending[token] = p
            return .existing
        }
        // Behind a proxy that names no client everybody shares one address, so five strangers must not fill it.
        let limit = via == "proxy" && ["127.0.0.1", "::1"].contains(ip) ? maxPendingPerAddress * 5 : maxPendingPerAddress
        if !ip.isEmpty, _pending.values.filter({ $0.ip == ip && $0.via == via }).count >= limit {
            return .refused
        }
        // Evict the stalest entry when full (like AuthThrottler.maxEntries) so
        // the queue can't be flooded past a bounded size.
        if _pending.count >= Self.maxPending,
           let stalest = _pending.min(by: { $0.value.lastSeen < $1.value.lastSeen })?.key {
            _pending.removeValue(forKey: stalest)
        }
        _pending[token] = PendingDevice(token: token, name: display, ip: ip, firstSeen: now, lastSeen: now, via: via)
        return .added
    }

    /// Clients awaiting approval, oldest first.
    public static func pendingDevices() -> [PendingDevice] {
        deviceLock.lock(); defer { deviceLock.unlock() }
        prunePendingLocked(now: Date())
        return _pending.values.sorted { $0.firstSeen < $1.firstSeen }
    }

    /// Approved clients, oldest first.
    public static func approvedDevices() -> [ApprovedDevice] {
        deviceLock.lock(); defer { deviceLock.unlock() }
        return loadApprovedLocked().values.sorted { $0.approvedAt < $1.approvedAt }
    }

    /// Optional comma-separated reverse proxy IPs allowed to forward client addresses (`ROONSAGE_TRUSTED_PROXIES`).
    public static var trustedProxies: Set<String> = ClientOrigin.trustedProxiesFromEnvironment

    /// Opt-in strict mode requiring a token even for unproxied loopback `/api/*` mutations (`ROONSAGE_REQUIRE_LOOPBACK_TOKEN=1`).
    public static var requireLoopbackToken: Bool = {
        let raw = (ProcessInfo.processInfo.environment["ROONSAGE_REQUIRE_LOOPBACK_TOKEN"] ?? "").lowercased()
        return raw == "1" || raw == "true" || raw == "yes"
    }()

    private static var _pairingTickets: [String: Date] = [:]

    /// Issues a single-use, short-lived pairing ticket safe to embed in a QR code (never exposes the master token).
    public static func issuePairingTicket(ttl: TimeInterval = 300) -> String {
        deviceLock.lock(); defer { deviceLock.unlock() }
        let now = Date()
        _pairingTickets = _pairingTickets.filter { $0.value > now }
        if _pairingTickets.count >= 20, let oldest = _pairingTickets.min(by: { $0.value < $1.value })?.key {
            _pairingTickets[oldest] = nil
        }
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
        var bytes = [UInt8](repeating: 0, count: 24)
        for i in bytes.indices { bytes[i] = .random(in: .min ... .max) }
        let ticket = String(bytes.map { alphabet[Int($0) % alphabet.count] })
        _pairingTickets[ticket] = now.addingTimeInterval(max(30, ttl))
        return ticket
    }

    /// Consumes a single-use pairing ticket and registers a brand-new approved device token.
    public static func redeemPairingTicket(_ ticket: String, deviceName: String) -> String? {
        let trimmed = ticket.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        deviceLock.lock(); defer { deviceLock.unlock() }
        let now = Date()
        _pairingTickets = _pairingTickets.filter { $0.value > now }
        guard let expiry = _pairingTickets.removeValue(forKey: trimmed), expiry > now else { return nil }
        var bytes = [UInt8](repeating: 0, count: 24)
        for i in bytes.indices { bytes[i] = .random(in: .min ... .max) }
        let deviceToken = bytes.map { String(format: "%02x", $0) }.joined()
        let hash = SecretsEnvelope.tokenHash(deviceToken)
        let label = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        var map = loadApprovedLocked()
        map[hash] = ApprovedDevice(tokenHash: hash, name: sanitizedDeviceName(label).isEmpty ? "QR Device" : sanitizedDeviceName(label), approvedAt: now)
        persistApprovedLocked(map)
        return deviceToken
    }

    /// Move a pending device into the approved set. Its next poll (~1.5s) succeeds.
    /// Takes the clear-text token (the pending queue is in-memory only) and stores
    /// its hash.
    @discardableResult
    public static func approveDevice(token: String) -> Bool {
        deviceLock.lock(); defer { deviceLock.unlock() }
        prunePendingLocked(now: Date())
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
        #elseif os(macOS)
        return Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        #else
        return ProcessInfo.processInfo.hostName
        #endif
    }

    private let port: UInt16
    private let webPort: UInt16
    private let database: DatabaseManager
    public let unifiedRouter: UnifiedAPIRouter
    #if canImport(Network)
    private let serverQueue = DispatchQueue(label: "nl.roonsage.share-server", qos: .userInitiated)
    private var listener: NWListener?
    #elseif os(Linux)
    private var linuxServer: LinuxHTTPServer?
    #endif
    #if canImport(Darwin)
    private var webAlias: LoopbackPortAlias?
    #endif

    // /library is rebuilt (tens of MB for a large library) on each request, and
    // clients re-pull it whenever the /playback libraryRevision shifts (its
    // featuresRevision part changes during analysis) — though library CONTENT only
    // changes on a sync. Cache it, keyed on `last_sync`, so those re-pulls don't
    private let libCache = LibraryCacheStore()

    private let advertise: Bool

    /// `advertise: false` keeps the server out of the list that the apps discover (for tests).
    public init(
        port: UInt16 = LibraryShareServer.defaultPort,
        webPort: UInt16 = UInt16(clamping: UserDefaults.standard.integer(forKey: "unified_web_port")),
        database: DatabaseManager,
        advertise: Bool = true,
        bridge: AnalyzerBridge = .empty
    ) {
        self.port = port
        self.webPort = webPort
        self.database = database
        self.advertise = advertise
        self.unifiedRouter = UnifiedAPIRouter(database: database, bridge: bridge)
    }

    // MARK: Listening

    private static let problemLock = NSLock()
    nonisolated(unsafe) private static var _listenProblem: String?

    /// Why the server does not listen right now, in plain words, or nil while it does. The app shows it; without
    /// it a port that another process still holds looks like a running server that nobody can reach.
    public static var listenProblem: String? {
        get { problemLock.withLock { _listenProblem } }
        set { problemLock.withLock { _listenProblem = newValue } }
    }

    private let stateLock = NSLock()
    private var stopped = false
    private var retries = 0
    /// Goes up at every start and stop: a retry that was planned before belongs to an older run and does nothing.
    private var run = 0

    /// Seconds before the next attempt after `retries` failures: 5, 10, 20, 40, then every minute.
    static func retryDelay(afterFailures n: Int) -> TimeInterval { min(60, 5 * pow(2, Double(max(0, n - 1)))) }

    /// A listener that fails is logged, made visible through `listenProblem` and tried again, so that a port which
    /// the previous process still held at a restart does not leave a server that is "on" but unreachable.
    private func listenFailed(_ detail: String) {
        let (giveUp, attempt, mine) = stateLock.withLock { () -> (Bool, Int, Int) in retries += 1; return (stopped, retries, run) }
        guard !giveUp else { return }
        let delay = Self.retryDelay(afterFailures: attempt)
        Self.listenProblem = ServerText.say(
            "RoonSage kan niet luisteren op poort \(port). Draait er al een andere RoonSage? Nieuwe poging over \(Int(delay)) seconden.",
            "RoonSage cannot listen on port \(port). Is another RoonSage running? Trying again in \(Int(delay)) seconds.")
        Log.error("share-server: cannot listen on port \(port) (\(detail)); attempt \(attempt), retrying in \(Int(delay)) s", category: .network)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, self.stateLock.withLock({ !self.stopped && self.run == mine }) else { return }
            self.begin()
        }
    }

    private func listenSucceeded() {
        stateLock.withLock { retries = 0 }
        if Self.listenProblem != nil { Log.info("share-server: listening on port \(port) again", category: .network) }
        Self.listenProblem = nil
    }

    /// One attempt to open the port; a failure goes to `listenFailed` (which tries again).
    private func begin() {
        do { try openListener() } catch { listenFailed("\(error)") }
    }

    public func start() throws {
        _ = Self.currentToken()   // warm the token cache before any request
        stateLock.withLock { stopped = false; retries = 0; run += 1 }
        TrustedNetwork.warnIfTrustInContainer()
        begin()

        #if canImport(Darwin)
        // Optional secondary non-blocking alias listener (e.g. :5765 at cutover from Docker MediaSage).
        // Uses a single-queue kqueue/DispatchSource forwarder bound strictly to 127.0.0.1:<webPort>
        // because NWListener collides with Tailscale Serve holding <tailnet-ip>:5765.
        if webPort > 0, webPort != port {
            let alias = LoopbackPortAlias(listenPort: webPort, targetPort: port)
            do {
                try alias.start()
                self.webAlias = alias
            } catch {
                Log.error("share-server: unified web alias failed on 127.0.0.1:\(webPort): \(error)", category: .network)
            }
        }
        #endif
    }

    private func openListener() throws {
        #if canImport(Network)
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        // Advertise on the LAN so clients auto-discover us at our current IP even
        // after a DHCP address change (see BonjourDiscovery). Named after the
        // device so a user with several servers can tell them apart.
        if advertise { listener.service = NWListener.Service(name: Self.thisDeviceName, type: Self.bonjourType) }
        listener.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            switch state {
            case .ready: self?.listenSucceeded()
            case .failed(let error):
                listener?.cancel()
                self?.listenFailed("\(error)")
            default: break
            }
        }
        listener.start(queue: serverQueue)
        self.listener = listener
        #elseif os(Linux)
        let gate: LinuxHTTPServer.Gate = { method, target, header, peerIP, loopback, declared in
            let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
            switch LibraryShareServer.bodyGate(method: method, path: path, header: header, loopback: loopback,
                                               peerIP: peerIP, declaredLength: declared) {
            case .deny(let status, let body, let ctype): return .deny(status: status, contentType: ctype, body: body)
            case .allow(let maxBytes): return .proceed(maxBodyBytes: maxBytes)
            }
        }
        let server = LinuxHTTPServer(port: port, gate: gate) { [weak self] req in
            guard let self else {
                return .response(status: "503 Service Unavailable", contentType: "text/plain", headers: [:], body: Data(), headOnly: req.method == "HEAD")
            }
            return await self.handleLinuxRequest(req)
        }
        do { try server.start() } catch {
            server.stop()   // frees the event loop threads of the failed attempt
            throw error
        }
        self.linuxServer = server
        listenSucceeded()
        #endif
    }

    public func stop() {
        stateLock.withLock { stopped = true; run += 1 }
        Self.listenProblem = nil
        #if canImport(Network)
        listener?.cancel()
        listener = nil
        #elseif os(Linux)
        linuxServer?.stop()
        linuxServer = nil
        #endif
        #if canImport(Darwin)
        webAlias?.stop()
        webAlias = nil
        #endif
    }

    static let sessionCookieName = "roonsage_session"

    static let nativeCORSOrigins: Set<String> = [
        "capacitor://localhost",
        "app://roonsage",
    ]

    static func corsHeaders(forRequestHeader requestHeader: String) -> [String: String] {
        guard let origin = headerValue("Origin", in: requestHeader)?.trimmingCharacters(in: .whitespaces).lowercased(),
              nativeCORSOrigins.contains(origin) else { return [:] }
        return [
            "Access-Control-Allow-Origin": origin,
            "Access-Control-Allow-Credentials": "true",
            "Access-Control-Allow-Methods": "GET, POST, PUT, PATCH, DELETE, OPTIONS",
            "Access-Control-Allow-Headers": "Content-Type, X-RoonSage-Token, X-RoonSage-Device, X-RoonSage-Lang",
            "Vary": "Origin",
        ]
    }

    static func sessionCookieValue(forToken token: String) -> String? {
        let secret = currentToken()
        guard !token.isEmpty, !secret.isEmpty else { return nil }
        let hash = SecretsEnvelope.tokenHash(token)
        let mac = SecretsEnvelope.sessionMAC(forTokenHash: hash, secret: secret)
        guard !mac.isEmpty else { return nil }
        return "\(hash).\(mac)"
    }

    static func cookieValue(_ name: String, in header: String) -> String? {
        guard let raw = headerValue("Cookie", in: header) else { return nil }
        for part in raw.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1)
            if kv.count == 2, kv[0].trimmingCharacters(in: .whitespaces) == name {
                return kv[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    /// Validates an `HttpOnly; SameSite=Strict` session cookie for read-only media/page requests.
    /// Revoking a device or rotating the master token invalidates its cookie immediately.
    static func validSessionCookie(in header: String) -> Bool {
        guard let cookie = cookieValue(sessionCookieName, in: header) else { return false }
        let parts = cookie.split(separator: ".", maxSplits: 1)
        guard parts.count == 2 else { return false }
        let th = String(parts[0])
        let providedMAC = String(parts[1])
        let secret = currentToken()
        guard !secret.isEmpty else { return false }
        let expectedMAC = SecretsEnvelope.sessionMAC(forTokenHash: th, secret: secret)
        guard !expectedMAC.isEmpty, constantTimeEquals(providedMAC, expectedMAC) else { return false }
        if constantTimeEquals(th, SecretsEnvelope.tokenHash(secret)) { return true }
        deviceLock.lock(); defer { deviceLock.unlock() }
        return loadApprovedLocked()[th] != nil
    }

    static func setCookieHeader(forToken token: String, requestHeader: String) -> String? {
        guard let val = sessionCookieValue(forToken: token) else { return nil }
        let isHTTPS = headerValue("X-Forwarded-Proto", in: requestHeader)?.lowercased() == "https"
        return "\(sessionCookieName)=\(val); Path=/; HttpOnly; SameSite=Strict; Max-Age=2592000\(isHTTPS ? "; Secure" : "")"
    }

    static func clearCookieHeader(requestHeader: String) -> String {
        let isHTTPS = headerValue("X-Forwarded-Proto", in: requestHeader)?.lowercased() == "https"
        return "\(sessionCookieName)=; Path=/; HttpOnly; SameSite=Strict; Max-Age=0\(isHTTPS ? "; Secure" : "")"
    }

    /// Strict credential verification ignoring `TrustedNetwork` and loopback exemptions.
    static func verifyCredential(header: String, peerIP: String) -> (ok: Bool, token: String?, status: String, body: Data, ctype: String) {
        let who = caller(header: header, peerIP: peerIP)
        let provided = headerValue(tokenHeader, in: header).flatMap { $0.isEmpty ? nil : $0 }
        // The key of an approved device is 24 random bytes that nobody guesses, and a key that is already waiting
        // is a poll, not a guess: neither is stopped by a throttle that other callers of this address have run up.
        let approved = provided.map { isApprovedDevice($0) } ?? false
        let waiting = provided.map { isPending($0) } ?? false
        if !approved, !waiting, authThrottler.isThrottled(who.key) {
            return (false, nil, "429 Too Many Requests", Data("{\"error\":\"rate limited\"}".utf8), "application/json")
        }
        guard let provided else {
            return (false, nil, "401 Unauthorized", Data("{\"error\":\"unauthorized\"}".utf8), "application/json")
        }
        let valid = constantTimeEquals(provided, currentToken()) || approved
        if !valid {
            let deviceName = headerValue(deviceHeader, in: header) ?? ""
            let outcome = recordPending(token: provided, name: deviceName, ip: who.ip, via: who.via)
            // Asking again with the same key is not a failed login; only a new key is a new guess.
            if outcome != .existing { authThrottler.recordFailure(who.key) }
            if outcome == .refused {
                return (false, nil, "401 Unauthorized",
                        Data("{\"error\":\"unauthorized; too many devices are waiting\",\"pending\":false}".utf8), "application/json")
            }
            let code = confirmationCode(token: provided)
            return (false, nil, "401 Unauthorized",
                    Data("{\"error\":\"unauthorized; awaiting approval\",\"pending\":true,\"code\":\"\(code)\"}".utf8), "application/json")
        }
        authThrottler.recordSuccess(who.key)
        return (true, provided, "200 OK", Data("{\"ok\":true}".utf8), "application/json")
    }

    /// True while `token` waits for approval (and has not expired).
    static func isPending(_ token: String) -> Bool {
        deviceLock.lock(); defer { deviceLock.unlock() }
        guard let p = _pending[token] else { return false }
        return Date().timeIntervalSince(p.lastSeen) < pendingLifetime
    }

    static let webAppContentSecurityPolicy = "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob: https:; media-src 'self' blob: https:; connect-src 'self'; worker-src 'self'; manifest-src 'self'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'"

    /// Standard security response headers applied to all HTTP responses, matching MacStatus's nginx policy.
    static func securityHeaders(forContentType ctype: String) -> [String: String] {
        var hdrs: [String: String] = [
            "X-Content-Type-Options": "nosniff",
            "Referrer-Policy": "no-referrer",
            "X-Frame-Options": "DENY",
            "Cross-Origin-Opener-Policy": "same-origin",
            "Cross-Origin-Resource-Policy": "same-origin",
            "Permissions-Policy": "camera=(), microphone=(), geolocation=(), payment=(), usb=()",
        ]
        if ctype.lowercased().hasPrefix("text/html") {
            hdrs["Content-Security-Policy"] = webAppContentSecurityPolicy
        }
        return hdrs
    }

    static func securityHeaderLines(forContentType ctype: String) -> String {
        securityHeaders(forContentType: ctype)
            .sorted { $0.key < $1.key }
            .map { "\($0.key): \($0.value)\r\n" }
            .joined()
    }

    #if os(Linux)
    private func handleLinuxRequest(_ req: LinuxHTTPServer.Request) async -> LinuxHTTPServer.Action {
        let headOnly = req.method == "HEAD"
        let cors = Self.corsHeaders(forRequestHeader: req.rawHeader)
        func withCORS(_ h: [String: String]) -> [String: String] {
            var out = h
            for (k, v) in cors { out[k] = v }
            return out
        }
        if req.method == "OPTIONS" {
            return .response(status: cors.isEmpty ? "403 Forbidden" : "204 No Content",
                             contentType: "text/plain", headers: withCORS(Self.securityHeaders(forContentType: "text/plain")),
                             body: Data(), headOnly: true)
        }
        if req.method == "GET", req.path == "/api/auth/verify" {
            let v = Self.verifyCredential(header: req.rawHeader, peerIP: req.peerIP)
            return .response(status: v.status, contentType: v.ctype,
                             headers: withCORS(Self.securityHeaders(forContentType: v.ctype).merging(["Cache-Control": "no-store"]) { _, n in n }),
                             body: v.body, headOnly: false)
        }
        if req.method == "POST", req.path == "/api/auth/session" {
            let v = Self.verifyCredential(header: req.rawHeader, peerIP: req.peerIP)
            var hdrs = withCORS(Self.securityHeaders(forContentType: v.ctype))
            hdrs["Cache-Control"] = "no-store"
            if v.ok, let tok = v.token, let sc = Self.setCookieHeader(forToken: tok, requestHeader: req.rawHeader) {
                hdrs["Set-Cookie"] = sc
            }
            return .response(status: v.status, contentType: v.ctype, headers: hdrs, body: v.body, headOnly: false)
        }
        if req.method == "POST", req.path == "/api/auth/logout" {
            var hdrs = withCORS(Self.securityHeaders(forContentType: "application/json"))
            hdrs["Cache-Control"] = "no-store"
            hdrs["Set-Cookie"] = Self.clearCookieHeader(requestHeader: req.rawHeader)
            return .response(status: "200 OK", contentType: "application/json", headers: hdrs, body: Data("{\"ok\":true}".utf8), headOnly: false)
        }
        if req.method == "POST", req.path == "/api/auth/pair-ticket" {
            if let denial = Self.authorize(method: "POST", path: req.path, header: req.rawHeader,
                                           loopback: req.isLoopback, peerIP: req.peerIP) {
                return .response(status: denial.0, contentType: denial.2, headers: withCORS(Self.securityHeaders(forContentType: denial.2)), body: denial.1, headOnly: false)
            }
            let ticket = Self.issuePairingTicket(ttl: 300)
            var hdrs = withCORS(Self.securityHeaders(forContentType: "application/json"))
            hdrs["Cache-Control"] = "no-store"
            let json = Data("{\"ticket\":\"\(ticket)\",\"expires_in\":300}".utf8)
            return .response(status: "200 OK", contentType: "application/json", headers: hdrs, body: json, headOnly: false)
        }
        if req.method == "POST", req.path == "/api/auth/redeem" {
            var hdrs = withCORS(Self.securityHeaders(forContentType: "application/json"))
            hdrs["Cache-Control"] = "no-store"
            let client = Self.throttleKey(header: req.rawHeader, peerIP: req.peerIP)
            if Self.authThrottler.isThrottled(client) {
                return .response(status: "429 Too Many Requests", contentType: "application/json", headers: hdrs, body: Data("{\"error\":\"rate limited\"}".utf8), headOnly: false)
            }
            let d = UnifiedAPIRouter.parseJSONBody(req.body)
            let ticket = (d["ticket"] as? String) ?? ""
            let name = (d["device_name"] as? String) ?? ""
            guard let minted = Self.redeemPairingTicket(ticket, deviceName: name) else {
                Self.authThrottler.recordFailure(client)
                return .response(status: "401 Unauthorized", contentType: "application/json", headers: hdrs, body: Data("{\"error\":\"invalid or expired pairing ticket\"}".utf8), headOnly: false)
            }
            Self.authThrottler.recordSuccess(client)
            if let sc = Self.setCookieHeader(forToken: minted, requestHeader: req.rawHeader) { hdrs["Set-Cookie"] = sc }
            let resp = (try? JSONSerialization.data(withJSONObject: ["ok": true, "token": minted])) ?? Data("{\"ok\":true}".utf8)
            return .response(status: "200 OK", contentType: "application/json", headers: hdrs, body: resp, headOnly: false)
        }
        if req.path.hasPrefix("/events") || req.path.hasPrefix("/api/events") {
            if let denial = Self.authorize(method: req.method, path: req.path, header: req.rawHeader,
                                           loopback: req.isLoopback, peerIP: req.peerIP) {
                return .response(status: denial.0, contentType: denial.2, headers: withCORS(Self.securityHeaders(forContentType: denial.2)), body: denial.1, headOnly: headOnly)
            }
            let zone = Self.queryValue("zone", in: req.target)
            let nowOnly = Self.queryValue("only", in: req.target) == "now"
            var sseHdrs = withCORS(Self.securityHeaders(forContentType: "text/event-stream"))
            sseHdrs["Cache-Control"] = "no-store"
            return .sseStream(headers: sseHdrs) { send, _ in
                let subID = await PlaybackEventHub.shared.subscribe(zone: zone, nowOnly: nowOnly) { frame in
                    send(frame)
                }
                // `LinuxHTTPServer` cancels this task when the client goes away.
                while (try? await Task.sleep(for: .seconds(30))) != nil {
                    send(Data(": keepalive\n\n".utf8))
                }
                await PlaybackEventHub.shared.unsubscribe(subID)
                let open = await PlaybackEventHub.shared.subscriberCount
                Log.info("event stream closed (\(open) open)", category: .network)
            }
        }

        if req.method == "POST", req.path == "/api/generate/stream" || req.path == "/api/journey/stream" {
            let reqContentType = Self.headerValue("Content-Type", in: req.rawHeader)?.lowercased() ?? ""
            if reqContentType.split(separator: ";").first?.trimmingCharacters(in: .whitespaces) != "application/json" {
                return .response(status: "415 Unsupported Media Type", contentType: "text/plain", headers: withCORS(Self.securityHeaders(forContentType: "text/plain")), body: Data("json content-type required".utf8), headOnly: false)
            }
            if let denial = Self.authorize(method: "POST", path: req.path, header: req.rawHeader,
                                           loopback: req.isLoopback, peerIP: req.peerIP) {
                return .response(status: denial.0, contentType: denial.2, headers: withCORS(Self.securityHeaders(forContentType: denial.2)), body: denial.1, headOnly: false)
            }
            let client = Self.headerValue(Self.tokenHeader, in: req.rawHeader).map(SecretsEnvelope.tokenHash) ?? req.peerIP
            if let wait = await Self.requestLimiter.consume(client: client, path: req.path) {
                return .response(status: "429 Too Many Requests", contentType: "application/json",
                                 headers: withCORS(Self.securityHeaders(forContentType: "application/json")),
                                 body: Data("{\"error\":\"rate limited\",\"retryAfter\":\(Int(wait))}".utf8), headOnly: false)
            }
            let router = self.unifiedRouter
            let path = req.path
            let body = req.body
            let dutch = ServerText.language(of: req.rawHeader)
            var sseHdrs = withCORS(Self.securityHeaders(forContentType: "text/event-stream"))
            sseHdrs["Cache-Control"] = "no-cache"
            return .sseStream(headers: sseHdrs) { send, finish in
                // Own task: a mix that is being made is finished even if the page is closed, as on macOS.
                await ServerText.$requestDutch.withValue(dutch) {
                    await Task { _ = await router.streamPOST(path: path, body: body) { chunk in send(chunk) } }.value
                }
                finish()
            }
        }

        if req.method == "GET" || req.method == "HEAD", req.path.hasPrefix("/api/audio/") {
            if let denial = Self.authorize(method: req.method, path: req.path, header: req.rawHeader,
                                           loopback: req.isLoopback, peerIP: req.peerIP) {
                return .response(status: denial.0, contentType: denial.2, headers: [:], body: denial.1, headOnly: headOnly)
            }
            let rawID = String(req.path.dropFirst("/api/audio/".count)).removingPercentEncoding ?? ""
            guard !rawID.isEmpty, !rawID.contains(".."), !rawID.contains("\0") else {
                return .response(status: "400 Bad Request", contentType: "application/json", headers: [:], body: Data("{\"detail\":\"Invalid track ID\"}".utf8), headOnly: headOnly)
            }
            let qParams = UnifiedAPIRouter.queryParams(from: req.target)
            let format = qParams["format"]?.lowercased()
            let bitrate = TranscodeLimits.clampedKbps(Int(qParams["bitrate"] ?? "") ?? (format == "opus" ? 128 : 192),
                                                      opus: format == "opus")
            guard let sourcePath = await unifiedRouter.audioPath(rawID: rawID) else {
                return .response(status: "404 Not Found", contentType: "application/json", headers: [:], body: Data("{\"detail\":\"Audio file not found\"}".utf8), headOnly: headOnly)
            }
            var finalPath = sourcePath
            var ctype = UnifiedAPIRouter.audioMimeType(for: sourcePath)
            if let format, format == "aac" || format == "opus",
               let transcoder = unifiedRouter.bridge.transcodeAudio,
               let result = await transcoder(sourcePath, format, bitrate) {
                finalPath = result.url.path
                ctype = result.contentType
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: finalPath, isDirectory: &isDir), !isDir.boolValue,
                  let attrs = try? FileManager.default.attributesOfItem(atPath: finalPath),
                  let fileSize = attrs[.size] as? Int, fileSize > 0 else {
                return .response(status: "404 Not Found", contentType: "application/json", headers: [:], body: Data("{\"detail\":\"Audio file unreadable\"}".utf8), headOnly: headOnly)
            }
            var hdrs = Self.securityHeaders(forContentType: ctype)
            hdrs["Content-Type"] = ctype
            hdrs["Accept-Ranges"] = "bytes"
            hdrs["Cache-Control"] = "private, max-age=3600"
            if let rangeHeader = Self.headerValue("Range", in: req.rawHeader), rangeHeader.lowercased().hasPrefix("bytes=") {
                guard let slice = Self.parseByteRange(rangeHeader, totalSize: fileSize) else {
                    hdrs["Content-Range"] = "bytes */\(fileSize)"
                    return .response(status: "416 Range Not Satisfiable", contentType: ctype, headers: hdrs, body: Data(), headOnly: true)
                }
                hdrs["Content-Range"] = "bytes \(slice.lowerBound)-\(slice.upperBound - 1)/\(fileSize)"
                return .fileStream(status: "206 Partial Content", headers: hdrs, filePath: finalPath, offset: Int64(slice.lowerBound), length: Int64(slice.count), headOnly: headOnly)
            }
            return .fileStream(status: "200 OK", headers: hdrs, filePath: finalPath, offset: 0, length: Int64(fileSize), headOnly: headOnly)
        }

        let (rawStatus, rawBody, ctype) = await route(header: req.rawHeader, body: req.body, loopback: req.isLoopback, peerIP: req.peerIP)
        var status = rawStatus
        var payload = rawBody
        var hdrs = Self.securityHeaders(forContentType: ctype)
        let isCacheable = status.hasPrefix("200") && !Self.mustNotStore(req.rawHeader)
        if isCacheable, !payload.isEmpty {
            let tag = HTTPPayload.etag(for: payload)
            hdrs["ETag"] = tag
            if let inm = Self.headerValue("If-None-Match", in: req.rawHeader), inm == tag {
                status = "304 Not Modified"
                payload = Data()
            }
        }
        hdrs["Cache-Control"] = Self.cacheControl(requestHeader: req.rawHeader, ctype: ctype, status: status)
        return .response(status: status, contentType: ctype, headers: withCORS(hdrs), body: payload, headOnly: headOnly)
    }
    #endif

    static func cacheControl(requestHeader: String, ctype: String, status: String) -> String {
        if mustNotStore(requestHeader) { return "no-store" }
        guard status.hasPrefix("200") || status.hasPrefix("304") else { return "private, no-cache" }
        // The file name of a font holds its hash, so its content never changes.
        if ctype.hasPrefix("font/") { return "public, max-age=31536000, immutable" }
        let requestLine = requestHeader.split(separator: "\r\n").first.map(String.init) ?? ""
        let target = requestLine.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        // Version-busted CSS/JS assets (`?v=...`) are safe to cache immutably.
        if target.contains("?v=") || target.contains("&v="),
           ctype.hasPrefix("text/css") || ctype.hasPrefix("application/javascript") {
            return "public, max-age=31536000, immutable"
        }
        // An album's cover hardly ever changes; asking again for each of them makes a page slow.
        if ctype.hasPrefix("image/") { return "private, max-age=604800" }
        return "private, no-cache"
    }

    private static func mustNotStore(_ requestHeader: String) -> Bool {
        let requestLine = requestHeader.split(separator: "\r\n").first.map(String.init) ?? ""
        let target = requestLine.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
        return path.hasPrefix("/settings")
            || path == "/api/config"
            || path.hasPrefix("/api/analyzer/devices")
            || path == "/api/analyzer/diagnostics"
            || path == "/api/diagnostics/bundle"
            || path == "/diagnostics"
            || path.hasPrefix("/system/notifications")
            || path.hasPrefix("/api/auth/")
    }

    #if canImport(Network)

    private func handle(_ conn: NWConnection) {
        let loopback = Self.endpointIsLoopback(conn.endpoint)
        let peerIP = Self.endpointHost(conn.endpoint)
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                if let self { self.receive(conn, accumulated: Data(), loopback: loopback, peerIP: peerIP) } else { conn.cancel() }
            case .failed, .cancelled: conn.cancel()
            default: break
            }
        }
        conn.start(queue: serverQueue)
    }

    /// Whether `receive` may schedule another read when more header/body bytes
    /// are still needed. Any error, EOF (`isComplete`), or empty/nil read stops
    /// the loop instead of re-arming a broken `NWConnection`.
    static func shouldContinueReceive(data: Data?, isComplete: Bool, error: (any Error)?) -> Bool {
        error == nil && !isComplete && !(data?.isEmpty ?? true)
    }

    static let maxHeaderBytes = ServerLimits.maxHeaderBytes
    /// How long a connection may take to deliver one whole request, the idle time before it included.
    static let requestTimeoutSeconds: TimeInterval = ServerLimits.requestTimeoutSeconds

    /// Accumulate until the full request (headers + any POST body) has arrived,
    /// then route. POST bodies don't always land in the first read.
    private func receive(_ conn: NWConnection, accumulated: Data, loopback: Bool, peerIP: String) {
        let timeout = Task {
            try? await Task.sleep(for: .seconds(Self.requestTimeoutSeconds))
            if !Task.isCancelled { conn.cancel() }
        }
        receive(conn, accumulated: accumulated, loopback: loopback, peerIP: peerIP, authorized: false, timeout: timeout)
    }

    private func receive(_ conn: NWConnection, accumulated: Data, loopback: Bool, peerIP: String,
                         authorized: Bool, timeout: Task<Void, Never>) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, error == nil else { timeout.cancel(); conn.cancel(); return }
            var buf = accumulated
            if let data { buf.append(data) }
            let canContinue = Self.shouldContinueReceive(data: data, isComplete: isComplete, error: error)
            func readMore(authorized: Bool) {
                if canContinue {
                    self.receive(conn, accumulated: buf, loopback: loopback, peerIP: peerIP,
                                 authorized: authorized, timeout: timeout)
                } else { timeout.cancel(); conn.cancel() }
            }
            guard let headerEnd = Self.rangeOfHeaderEnd(buf) else {
                // A stranger must not be able to make this process hold memory without end.
                if buf.count > Self.maxHeaderBytes { timeout.cancel(); conn.cancel() } else { readMore(authorized: false) }
                return
            }
            let headerData = buf.subdata(in: buf.startIndex..<headerEnd.lowerBound)
            let header = String(data: headerData, encoding: .utf8) ?? ""
            let bodyStart = headerEnd.upperBound
            let contentLength: Int
            switch Self.parseContentLength(header) {
            case .ok(let len):
                contentLength = len
            case .transferEncodingUnsupported:
                timeout.cancel()
                self.send(conn, status: "501 Not Implemented", body: Data("transfer-encoding unsupported".utf8), ctype: "text/plain")
                return
            case .invalid:
                timeout.cancel()
                self.send(conn, status: "400 Bad Request", body: Data("invalid content-length".utf8), ctype: "text/plain")
                return
            case .tooLarge:
                timeout.cancel()
                self.send(conn, status: "413 Payload Too Large", body: Data("payload too large".utf8), ctype: "text/plain")
                return
            }
            let bodyReceived = buf.count - (bodyStart - buf.startIndex)
            if bodyReceived < contentLength {
                // Who may not come in is told before the body (up to 32 MB) is kept in memory.
                if !authorized {
                    let (method, path, _) = Self.requestTarget(header)
                    switch Self.bodyGate(method: method, path: path, header: header, loopback: loopback,
                                         peerIP: peerIP, declaredLength: contentLength) {
                    case .deny(let status, let body, let ctype):
                        timeout.cancel()
                        self.send(conn, status: status, body: body, ctype: ctype)
                        return
                    case .allow(let maxBytes):
                        if contentLength > maxBytes {
                            timeout.cancel()
                            self.send(conn, status: "413 Payload Too Large", body: Data("payload too large".utf8), ctype: "text/plain")
                            return
                        }
                    }
                }
                readMore(authorized: true)
                return
            }
            timeout.cancel()
            // `contentLength` is clamped to [0, 32 MB] (see `contentLength`), so
            // this range can never invert — a negative/overflowing header value
            // used to trap here and crash the always-on extension process.
            let bodyEnd = min(bodyStart + contentLength, buf.endIndex)
            let body = buf.subdata(in: min(bodyStart, bodyEnd)..<bodyEnd)
            // Anything after this request's body is the start of the next one on a
            // kept-alive connection (HTTP pipelining, and the ordinary case where
            // two requests land in one read).
            let leftover = bodyEnd < buf.endIndex ? buf.subdata(in: bodyEnd..<buf.endIndex) : Data()

            // The event stream never produces a single body, so it cannot go
            // through `route`/`send`; it takes the connection over entirely.
            let targetInfo = Self.requestTarget(header)
            if targetInfo.method == "OPTIONS" {
                let cors = Self.corsHeaders(forRequestHeader: header)
                let extra = cors.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)\r\n" }.joined()
                let status = cors.isEmpty ? "403 Forbidden" : "204 No Content"
                var resp = "HTTP/1.1 \(status)\r\nContent-Length: 0\r\n"
                resp += Self.securityHeaderLines(forContentType: "text/plain")
                resp += extra + "Connection: close\r\n\r\n"
                conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
                return
            }
            if targetInfo.method == "GET", targetInfo.path == "/api/auth/verify" {
                let v = Self.verifyCredential(header: header, peerIP: peerIP)
                self.send(conn, status: v.status, body: v.body, ctype: v.ctype, requestHeader: header, loopback: loopback, peerIP: peerIP)
                return
            }
            if targetInfo.method == "POST", targetInfo.path == "/api/auth/session" {
                let v = Self.verifyCredential(header: header, peerIP: peerIP)
                let sc = (v.ok && v.token != nil) ? Self.setCookieHeader(forToken: v.token!, requestHeader: header) : nil
                self.send(conn, status: v.status, body: v.body, ctype: v.ctype, requestHeader: header,
                          setCookie: sc, loopback: loopback, peerIP: peerIP)
                return
            }
            if targetInfo.method == "POST", targetInfo.path == "/api/auth/logout" {
                self.send(conn, status: "200 OK", body: Data("{\"ok\":true}".utf8), ctype: "application/json",
                          requestHeader: header, setCookie: Self.clearCookieHeader(requestHeader: header),
                          loopback: loopback, peerIP: peerIP)
                return
            }
            if targetInfo.method == "POST", targetInfo.path == "/api/auth/pair-ticket" {
                if let denial = Self.authorize(method: "POST", path: targetInfo.path, header: header,
                                               loopback: loopback, peerIP: peerIP) {
                    self.send(conn, status: denial.0, body: denial.1, ctype: denial.2, requestHeader: header, loopback: loopback, peerIP: peerIP)
                    return
                }
                let ticket = Self.issuePairingTicket(ttl: 300)
                self.send(conn, status: "200 OK", body: Data("{\"ticket\":\"\(ticket)\",\"expires_in\":300}".utf8),
                          ctype: "application/json", requestHeader: header, loopback: loopback, peerIP: peerIP)
                return
            }
            if targetInfo.method == "POST", targetInfo.path == "/api/auth/redeem" {
                let throttleClient = Self.throttleKey(header: header, peerIP: peerIP)
                if Self.authThrottler.isThrottled(throttleClient) {
                    self.send(conn, status: "429 Too Many Requests", body: Data("{\"error\":\"rate limited\"}".utf8),
                              ctype: "application/json", requestHeader: header, loopback: loopback, peerIP: peerIP)
                    return
                }
                let d = UnifiedAPIRouter.parseJSONBody(body)
                let ticket = (d["ticket"] as? String) ?? ""
                let name = (d["device_name"] as? String) ?? ""
                guard let minted = Self.redeemPairingTicket(ticket, deviceName: name) else {
                    Self.authThrottler.recordFailure(throttleClient)
                    self.send(conn, status: "401 Unauthorized", body: Data("{\"error\":\"invalid or expired pairing ticket\"}".utf8),
                              ctype: "application/json", requestHeader: header, loopback: loopback, peerIP: peerIP)
                    return
                }
                Self.authThrottler.recordSuccess(throttleClient)
                let sc = Self.setCookieHeader(forToken: minted, requestHeader: header)
                let resp = (try? JSONSerialization.data(withJSONObject: ["ok": true, "token": minted])) ?? Data("{\"ok\":true}".utf8)
                self.send(conn, status: "200 OK", body: resp, ctype: "application/json",
                          requestHeader: header, setCookie: sc, loopback: loopback, peerIP: peerIP)
                return
            }
            if targetInfo.path.hasPrefix("/events") || targetInfo.path.hasPrefix("/api/events") {
                self.startEventStream(conn, header: header, loopback: loopback, peerIP: peerIP)
                return
            }

            // Chunked Range-aware audio streaming for `/api/audio/{id}` (avoids loading large FLACs in RAM).
            if targetInfo.method == "GET" || targetInfo.method == "HEAD",
               targetInfo.path.hasPrefix("/api/audio/") {
                self.startAudioStream(conn, target: targetInfo.target, method: targetInfo.method,
                                      path: targetInfo.path, header: header, loopback: loopback, peerIP: peerIP)
                return
            }

            // POST SSE streams for unified mix/journey generation
            if targetInfo.method == "POST",
               targetInfo.path == "/api/generate/stream" || targetInfo.path == "/api/journey/stream" {
                self.startPOSTEventStream(conn, path: targetInfo.path, header: header, body: body,
                                          loopback: loopback, peerIP: peerIP)
                return
            }

            Task {
                let (status, respBody, ctype) = await self.route(header: header, body: body, loopback: loopback, peerIP: peerIP)
                self.send(conn, status: status, body: respBody, ctype: ctype,
                          requestHeader: header, leftover: leftover,
                          loopback: loopback, peerIP: peerIP)
            }
        }
    }

    #endif // canImport(Network)

    /// Method + path + full target of a raw request header.
    static func requestTarget(_ header: String) -> (method: String, path: String, target: String) {
        let requestLine = header.split(separator: "\r\n").first.map(String.init) ?? ""
        let parts = requestLine.split(separator: " ").map(String.init)
        let method = parts.first ?? "GET"
        let target = parts.count > 1 ? parts[1] : "/"
        let path = target.split(separator: "?").first.map(String.init) ?? target
        return (method, path, target)
    }

    /// True when this request may reuse the connection: HTTP/1.1 defaults to
    /// persistent, and only an explicit `Connection: close` opts out. Every poll
    /// used to pay for a fresh TCP handshake — cheap on the LAN, not over ZeroTier.
    static func wantsKeepAlive(_ header: String) -> Bool {
        let requestLine = header.split(separator: "\r\n").first.map(String.init) ?? ""
        guard requestLine.contains("HTTP/1.1") else { return false }
        let connection = headerValue("Connection", in: header)?.lowercased() ?? ""
        return !connection.contains("close")
    }

    #if canImport(Network)
    // MARK: - Server-sent events (GET /events)

    /// Hand this connection to `PlaybackEventHub` and keep it open. Auth is the
    /// same gate every other route uses; a rejection is written as a normal
    /// response and the connection closed.
    private func startEventStream(_ conn: NWConnection, header: String, loopback: Bool, peerIP: String) {
        let (method, path, target) = Self.requestTarget(header)
        if let denial = Self.authorize(method: method, path: path, header: header,
                                       loopback: loopback, peerIP: peerIP) {
            send(conn, status: denial.0, body: denial.1, ctype: denial.2, requestHeader: header,
                 loopback: loopback, peerIP: peerIP)
            return
        }
        let zone = Self.queryValue("zone", in: target)
        let nowOnly = Self.queryValue("only", in: target) == "now"

        var head = "HTTP/1.1 200 OK\r\n"
        head += "Content-Type: text/event-stream\r\n"
        head += "Cache-Control: no-store\r\n"
        head += Self.securityHeaderLines(forContentType: "text/event-stream")
        // No Content-Length: the body is open-ended. Keep the socket alive.
        head += "Connection: keep-alive\r\n\r\n"
        conn.send(content: Data(head.utf8), completion: .contentProcessed { _ in })

        Task {
            let id = await PlaybackEventHub.shared.subscribe(zone: zone, nowOnly: nowOnly) { frame in
                conn.send(content: frame, completion: .contentProcessed { err in
                    if err != nil { conn.cancel() }
                })
            }
            // The connection's own state handler is what ends the subscription:
            // a phone that walks out of Wi-Fi never sends a goodbye.
            conn.stateUpdateHandler = { state in
                switch state {
                case .failed, .cancelled:
                    Task { await PlaybackEventHub.shared.unsubscribe(id) }
                    conn.cancel()
                default: break
                }
            }
            // Arm a passive read so a remote TCP FIN cancels immediately instead of lingering until the next write.
            conn.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, isComplete, error in
                if isComplete || error != nil { conn.cancel() }
            }
            Log.info("share-server: event stream opened for \(peerIP)\(zone.map { " (zone \($0))" } ?? "")", category: .network)
        }
    }

    /// Paths whose body must never be stored anywhere, not even revalidated from
    /// a local copy — it carries credentials.
    private func startPOSTEventStream(_ conn: NWConnection, path: String, header: String, body: Data,
                                      loopback: Bool, peerIP: String) {
        let reqContentType = Self.headerValue("Content-Type", in: header)?.lowercased() ?? ""
        if reqContentType.split(separator: ";").first?.trimmingCharacters(in: .whitespaces) != "application/json" {
            Log.warning("share-server: rejected POST \(path) — non-JSON Content-Type ‘\(reqContentType)’ (CSRF guard)", category: .network)
            send(conn, status: "415 Unsupported Media Type", body: Data("json content-type required".utf8), ctype: "text/plain")
            return
        }
        if let denial = Self.authorize(method: "POST", path: path, header: header,
                                       loopback: loopback, peerIP: peerIP) {
            send(conn, status: denial.0, body: denial.1, ctype: denial.2, requestHeader: header)
            return
        }
        let client = Self.headerValue(Self.tokenHeader, in: header).map(SecretsEnvelope.tokenHash) ?? peerIP
        Task { [weak self] in
            guard let self else { conn.cancel(); return }
            if let wait = await Self.requestLimiter.consume(client: client, path: path) {
                self.send(conn, status: "429 Too Many Requests",
                          body: Data("{\"error\":\"rate limited\",\"retryAfter\":\(Int(wait))}".utf8),
                          ctype: "application/json", requestHeader: header)
                return
            }
            var head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nX-Accel-Buffering: no\r\n"
            head += Self.securityHeaderLines(forContentType: "text/event-stream")
            head += Self.corsHeaders(forRequestHeader: header).sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)\r\n" }.joined()
            head += "Connection: close\r\n\r\n"
            conn.send(content: Data(head.utf8), completion: .contentProcessed { [weak self] err in
                guard let self, err == nil else { conn.cancel(); return }
                Task {
                    _ = await ServerText.$requestDutch.withValue(ServerText.language(of: header)) {
                        await self.unifiedRouter.streamPOST(path: path, body: body) { chunk in
                            conn.send(content: chunk, completion: .contentProcessed { _ in })
                        }
                    }
                    conn.send(content: nil, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
                }
            })
        }
    }

    private func send(_ conn: NWConnection, status: String, body: Data, ctype: String,
                      requestHeader: String = "", leftover: Data = Data(),
                      setCookie: String? = nil, loopback: Bool = false, peerIP: String = "") {
        var payload = body
        var status = status
        var extraHeaders = ""
        if let setCookie { extraHeaders += "Set-Cookie: \(setCookie)\r\n" }
        extraHeaders += Self.corsHeaders(forRequestHeader: requestHeader).sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)\r\n" }.joined()

        // Conditional GET. `/library` is tens of MB and clients re-pull it on every
        // libraryRevision shift — which moves during analysis while the library
        // CONTENT only changes on a sync. A matching validator turns that into an
        // empty 304. Only for successful bodies: a 401 or 500 must never be cached.
        let isCacheable = status.hasPrefix("200") && !Self.mustNotStore(requestHeader)
        var etag: String?
        if isCacheable, !payload.isEmpty {
            let tag = HTTPPayload.etag(for: payload)
            etag = tag
            if let inm = Self.headerValue("If-None-Match", in: requestHeader), inm == tag {
                status = "304 Not Modified"
                payload = Data()
            }
        }

        // Byte-range slicing for audio previews so HTML5 <audio> can seek.
        let isAudio = ctype.hasPrefix("audio/")
        if isAudio, status.hasPrefix("200") {
            extraHeaders += "Accept-Ranges: bytes\r\n"
            if let rangeHeader = Self.headerValue("Range", in: requestHeader),
               let slice = Self.parseByteRange(rangeHeader, totalSize: payload.count) {
                let total = payload.count
                status = "206 Partial Content"
                extraHeaders += "Content-Range: bytes \(slice.lowerBound)-\(slice.upperBound - 1)/\(total)\r\n"
                payload = payload.subdata(in: slice)
            }
        }

        // gzip when the client advertised it and the body is worth compressing.
        // URLSession sends `Accept-Encoding: gzip` and decompresses transparently,
        // so this needs no client change. Skip already-compressed audio payloads.
        // Skip already-compressed payloads (audio, raster images, fonts, video); SVG stays compressible.
        let lowerCT = ctype.lowercased()
        let isCompressible = !isAudio
            && !lowerCT.hasPrefix("font/")
            && !lowerCT.hasPrefix("video/")
            && (!lowerCT.hasPrefix("image/") || lowerCT.hasPrefix("image/svg+xml"))
        if status.hasPrefix("200"), isCompressible, !payload.isEmpty,
           HTTPPayload.clientAcceptsGzip(requestHeader),
           let zipped = HTTPPayload.gzip(payload) {
            payload = zipped
            extraHeaders += "Content-Encoding: gzip\r\n"
            extraHeaders += "Vary: Accept-Encoding\r\n"
        }

        var header = "HTTP/1.1 \(status)\r\n"
        header += "Content-Type: \(ctype)\r\n"
        header += "Content-Length: \(payload.count)\r\n"
        if let etag { header += "ETag: \(etag)\r\n" }
        // Everything here is either personal (library, history, taste) or
        // credential-bearing (/settings). `/settings` may not be stored at all;
        // the rest may be held locally but must be revalidated before use, which
        // is what makes the ETag above useful. `private` keeps both out of shared
        // caches. `nosniff` stops a JSON body being re-interpreted as something
        // executable if a browser ever points at this server.
        header += "Cache-Control: \(Self.cacheControl(requestHeader: requestHeader, ctype: ctype, status: status))\r\n"
        header += Self.securityHeaderLines(forContentType: ctype)
        header += extraHeaders

        // Reuse the connection when the client speaks HTTP/1.1 and didn't ask to
        // close. Every response used to end in a teardown, so a client doing any
        // sequence of calls paid a TCP handshake each time — noticeable over
        // ZeroTier, where the round trip can be relayed.
        let keepAlive = Self.wantsKeepAlive(requestHeader)
        header += keepAlive ? "Connection: keep-alive\r\n\r\n" : "Connection: close\r\n\r\n"

        // A HEAD response carries the headers a GET would produce — including
        // Content-Length and ETag — but never a body. `route` doesn't distinguish
        // the method, so the body is dropped here, after the length is stamped.
        var out = Data(header.utf8)
        if Self.requestTarget(requestHeader).method != "HEAD" { out.append(payload) }
        conn.send(content: out, completion: .contentProcessed { [weak self] sendError in
            guard keepAlive, sendError == nil, let self else {
                if sendError != nil {
                    conn.cancel()
                } else {
                    conn.send(content: nil, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
                }
                return
            }
            // Carry any already-buffered next request straight into the next read.
            self.receive(conn, accumulated: leftover, loopback: loopback, peerIP: peerIP)
        })
    }

    /// Streams `/api/audio/{id}` in bounded 512 KB chunks with HTTP Range support and optional transcoding.
    private static let audioStreamChunkBytes = 512 * 1024

    private func startAudioStream(_ conn: NWConnection, target: String, method: String, path: String,
                                  header: String, loopback: Bool, peerIP: String) {
        if let denial = Self.authorize(method: method, path: path, header: header,
                                       loopback: loopback, peerIP: peerIP) {
            send(conn, status: denial.0, body: denial.1, ctype: denial.2, requestHeader: header,
                 loopback: loopback, peerIP: peerIP)
            return
        }
        let rawID = String(path.dropFirst("/api/audio/".count)).removingPercentEncoding ?? ""
        guard !rawID.isEmpty, !rawID.contains(".."), !rawID.contains("\0") else {
            send(conn, status: "400 Bad Request", body: Data("{\"detail\":\"Invalid track ID\"}".utf8),
                 ctype: "application/json", requestHeader: header, loopback: loopback, peerIP: peerIP)
            return
        }
        let qParams = UnifiedAPIRouter.queryParams(from: target)
        let format = qParams["format"]?.lowercased()
        let requestedBitrate = TranscodeLimits.clampedKbps(Int(qParams["bitrate"] ?? "") ?? (format == "opus" ? 128 : 192),
                                                           opus: format == "opus")
        let headOnly = method == "HEAD"
        let rangeHeader = Self.headerValue("Range", in: header)

        Task {
            guard let sourcePath = await self.unifiedRouter.audioPath(rawID: rawID) else {
                self.send(conn, status: "404 Not Found", body: Data("{\"detail\":\"Audio file not found\"}".utf8),
                          ctype: "application/json", requestHeader: header, loopback: loopback, peerIP: peerIP)
                return
            }
            var finalPath = sourcePath
            var ctype = UnifiedAPIRouter.audioMimeType(for: sourcePath)
            if let format, format == "aac" || format == "opus",
               let transcoder = self.unifiedRouter.bridge.transcodeAudio,
               let result = await transcoder(sourcePath, format, requestedBitrate) {
                finalPath = result.url.path
                ctype = result.contentType
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: finalPath, isDirectory: &isDir), !isDir.boolValue,
                  let attrs = try? FileManager.default.attributesOfItem(atPath: finalPath),
                  let fileSize = attrs[.size] as? Int, fileSize > 0 else {
                self.send(conn, status: "404 Not Found", body: Data("{\"detail\":\"Audio file unreadable\"}".utf8),
                          ctype: "application/json", requestHeader: header, loopback: loopback, peerIP: peerIP)
                return
            }
            let start: Int
            let end: Int
            let status: String
            var rangeLine = ""
            if let rangeHeader, rangeHeader.lowercased().hasPrefix("bytes=") {
                guard let slice = Self.parseByteRange(rangeHeader, totalSize: fileSize) else {
                    let resp = "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Type: \(ctype)\r\nAccept-Ranges: bytes\r\nContent-Range: bytes */\(fileSize)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in
                        conn.send(content: nil, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
                    })
                    return
                }
                start = slice.lowerBound
                end = slice.upperBound - 1
                status = "206 Partial Content"
                rangeLine = "Content-Range: bytes \(start)-\(end)/\(fileSize)\r\n"
            } else {
                start = 0
                end = fileSize - 1
                status = "200 OK"
            }
            let totalLength = end - start + 1
            var respHeader = "HTTP/1.1 \(status)\r\n"
            respHeader += "Content-Type: \(ctype)\r\n"
            respHeader += "Accept-Ranges: bytes\r\n"
            respHeader += rangeLine
            respHeader += "Content-Length: \(totalLength)\r\n"
            respHeader += "Cache-Control: private, max-age=3600\r\n"
            respHeader += Self.securityHeaderLines(forContentType: ctype)
            respHeader += "Connection: close\r\n\r\n"

            if headOnly {
                conn.send(content: Data(respHeader.utf8), completion: .contentProcessed { _ in
                    conn.send(content: nil, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
                })
                return
            }
            guard let handle = FileHandle(forReadingAtPath: finalPath) else {
                self.send(conn, status: "500 Internal Server Error", body: Data("read failed".utf8), ctype: "text/plain")
                return
            }
            do { try handle.seek(toOffset: UInt64(start)) } catch {
                try? handle.close()
                self.send(conn, status: "500 Internal Server Error", body: Data("seek failed".utf8), ctype: "text/plain")
                return
            }
            func sendNext(remaining: Int) {
                if remaining <= 0 {
                    try? handle.close()
                    conn.send(content: nil, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
                    return
                }
                let want = min(Self.audioStreamChunkBytes, remaining)
                guard let chunk = try? handle.read(upToCount: want), !chunk.isEmpty else {
                    try? handle.close()
                    conn.cancel()
                    return
                }
                conn.send(content: chunk, completion: .contentProcessed { err in
                    if err != nil { try? handle.close(); conn.cancel(); return }
                    sendNext(remaining: remaining - chunk.count)
                })
            }
            conn.send(content: Data(respHeader.utf8), completion: .contentProcessed { err in
                if err != nil { try? handle.close(); conn.cancel(); return }
                sendNext(remaining: totalLength)
            })
        }
    }
    #endif // canImport(Network)

    /// The actions of the older routes that a dashboard on this Mac may start: judging a discovery, a new round, and
    /// running a job that the scheduler already has. `authorize` opens only `/api/*` to such a dashboard, so they are
    /// repeated there one by one. `/discovery/play`, `/command` and `/settings` are left out on purpose.
    static func dashboardRoute(method: String, path: String) -> String? {
        guard path.hasPrefix("/api/") else { return nil }
        let route = String(path.dropFirst("/api".count))
        if method == "GET" || method == "HEAD" {
            if ["/discovery/recommendations", "/discovery/run-status", "/discovery/fragment", "/system/tasks"].contains(route) {
                return route
            }
            return nil
        }
        guard method == "POST" else { return nil }
        if ["/discovery/accept", "/discovery/reject", "/discovery/run"].contains(route) { return route }
        let parts = route.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 5 && route.hasPrefix("/system/tasks/") && !parts[3].isEmpty && parts[4] == "run" ? route : nil
    }

    /// Requests that change or remove what the owner set up. Playing music, votes and making a mix are not among them.
    static func isManagement(method: String, path: String) -> Bool {
        // Destination addresses are secrets themselves (an ntfy topic, a webhook with a key), so reading counts too.
        if path.hasPrefix("/system/notifications") { return true }
        guard method != "GET", method != "HEAD" else { return false }
        if path == "/api/config" || path.hasPrefix("/api/config/") || path == "/api/analyzer/action"
            || path.hasPrefix("/api/analyzer/devices/") || path == "/api/auth/pair-ticket" { return true }
        if ["/api/schedules", "/api/history/import", "/api/analyzer/health-fix", "/api/genres/groups"].contains(path) { return true }
        if path.hasPrefix("/api/analyzer/") && path != "/api/analyzer/pause" && path != "/api/analyzer/resume" { return true }
        if path.hasPrefix("/api/schedules/") { return !path.hasSuffix("/run") }
        // The AI cost limit, the connection test (it makes the server call an address that the caller names) and
        // switching a provider back on belong to the owner, not to a guest on the wifi.
        if path.hasPrefix("/api/ai/") || path.hasPrefix("/api/providers/") { return true }
        // Every DELETE, also the older routes without /api (/playlists, /radio-configs).
        return method == "DELETE"
    }

    /// A body for a route that is open to everybody is this big at most: a login, a ticket.
    /// Nobody unknown gets to make the server hold megabytes.
    static let maxBodyWithoutCredential = 64 * 1024

    enum BodyGate: Equatable {
        /// Read the body, up to this many bytes.
        case allow(maxBytes: Int)
        /// Answer this and read no more of the request.
        case deny(status: String, body: Data, contentType: String)
    }

    /// Decides at the head of a request, before any of its body is kept in memory, whether the body may come in.
    /// The same decision `route` takes afterwards (`authorize`), so that a stranger cannot fill the memory of a
    /// small server with requests that would be refused anyway. Used by both the Mac and the Linux listener.
    static func bodyGate(method: String, path: String, header: String, loopback: Bool, peerIP: String,
                         declaredLength: Int) -> BodyGate {
        // These check their own credential inside the handler (they are how a device gets one).
        let selfAuthenticating = ["/api/auth/verify", "/api/auth/session", "/api/auth/logout", "/api/auth/redeem"]
        if !selfAuthenticating.contains(path),
           let denial = authorize(method: method, path: path, header: header, loopback: loopback, peerIP: peerIP) {
            return .deny(status: denial.0, body: denial.1, contentType: denial.2)
        }
        // Who got past `authorize` is the owner, a paired device or a trusted one (a history import from the browser on
        // this Mac has no token). The routes that are open to everybody get little, whatever headers they show.
        let openToAll = selfAuthenticating.contains(path) || path == "/health" || path == "/api/livez" || isAppShell(path)
        return .allow(maxBytes: openToAll ? maxBodyWithoutCredential : maxRequestBodyBytes)
    }

    /// A token (the master one or a paired device's) or a session cookie, or the owner's own browser on this Mac. Not a
    /// guest who got in through "Trust home network" or Tailscale Serve without a token.
    static func mayReadPrivateSettings(header: String, loopback: Bool, peerIP: String) -> Bool {
        if let provided = headerValue(tokenHeader, in: header), !provided.isEmpty,
           constantTimeEquals(provided, currentToken()) || isApprovedDevice(provided) { return true }
        if validSessionCookie(in: header) { return true }
        let verdict = ClientOrigin.classify(rawHeader: header, peerIP: peerIP, peerIsLoopback: loopback, trustedProxies: trustedProxies)
        return verdict.kind == .directLoopback && HostHeader.isLocal(host: headerValue("Host", in: header),
                                                                     origin: headerValue("Origin", in: header))
    }

    /// Discovery (`/health`) tells a caller the addresses of this machine only when it came in directly from the home
    /// network or this Mac, or shows a token.
    static func mayListHosts(header: String, loopback: Bool, peerIP: String) -> Bool {
        if mayReadPrivateSettings(header: header, loopback: loopback, peerIP: peerIP) { return true }
        let verdict = ClientOrigin.classify(rawHeader: header, peerIP: peerIP, peerIsLoopback: loopback, trustedProxies: trustedProxies)
        return verdict.kind == .ordinary
            && TrustedNetwork.isHomeOrTailnet(peerIP, localIPv6Prefixes: TrustedNetwork.localIPv6Prefixes())
    }

    /// The owner clicked a link to the page from somewhere else: a top-level navigation to the page shell.
    static func isTopLevelNavigationToShell(method: String, path: String, header: String) -> Bool {
        guard method == "GET" || method == "HEAD", isAppShell(path) else { return false }
        return headerValue("Sec-Fetch-Mode", in: header)?.lowercased() == "navigate"
            && headerValue("Sec-Fetch-Dest", in: header)?.lowercased() == "document"
    }

    /// The bundled web page itself: the same public code for everybody, without a byte of the library.
    static func isAppShell(_ path: String) -> Bool {
        ["/", "/themes.css", "/favicon.ico", "/sw.js", "/release-notes.json"].contains(path)
            || ["/js/", "/css/", "/icons/", "/fonts/"].contains { path.hasPrefix($0) }
    }

    /// The token gate, shared by `route` and the `/events` stream (which cannot go
    /// through `route` — it never returns a single body). Returns the response to
    /// send when the request must be rejected, or nil when it may proceed.
    static func authorize(method: String, path: String, header: String,
                          loopback: Bool, peerIP: String) -> (String, Data, String)? {
        // /settings carries secrets, and any state-changing request (POST
        // /command, /track-feedback, /playlists, /radio-configs, /discovery/run,
        // DELETE …) can drive Roon or mutate data. HEAD counts as a read: it is
        // GET without the body, so gating it while GET is open only made
        // `curl -I` return 401 on an otherwise-public route.
        let readOnly = method == "GET" || method == "HEAD"
        let sensitive = path.hasPrefix("/settings") || path.hasPrefix("/system/notifications") || !readOnly

        // CSRF hardening (matching MacStatus nginx policy): a browser tells us where a request came from (Sec-Fetch-*).
        // A page on another site may not reach this server at all, not even with a GET: an <img> or <script> tag sends
        // one with no Origin, and a GET can cost money (stories, the DJ host) or load the Mac. The only cross-site
        // request that is fine is the owner following a link to the page itself (a top-level navigation to the page
        // shell). Native clients and curl send no Sec-Fetch headers and are not affected; the app's own web view and the
        // installed web app ask for their own server ("same-origin", or "none" when opened from the home screen).
        if let sfs = headerValue("Sec-Fetch-Site", in: header)?.lowercased() {
            let origin = headerValue("Origin", in: header)
            if sfs == "cross-site", !isTopLevelNavigationToShell(method: method, path: path, header: header),
               !(origin.map { nativeCORSOrigins.contains($0.trimmingCharacters(in: .whitespaces).lowercased()) } ?? false) {
                Log.warning("share-server: rejected cross-site \(method) \(path) from \(peerIP)", category: .network)
                return ("403 Forbidden", Data("{\"error\":\"cross-site request denied\"}".utf8), "application/json")
            }
            if sfs == "same-site", !readOnly || origin != nil {
                if !HostHeader.isLocal(host: headerValue("Host", in: header), origin: origin) {
                    Log.warning("share-server: rejected same-site mismatched origin \(method) \(path) from \(peerIP)", category: .network)
                    return ("403 Forbidden", Data("{\"error\":\"origin mismatch denied\"}".utf8), "application/json")
                }
            }
        }

        // Everything but /health needs a valid token, unless the peer is loopback
        // or we're in the grace window. A token is valid when it matches the master
        // token OR the client has been approved in the analyzer's "Apparaten" list.
        // An unknown token isn't a dead-end: it's filed in the pending queue for
        // one-tap approval.
        //
        // The loopback exemption is for a caller that really is on this machine (`ClientOrigin`): a loopback peer
        // that names a local address as Host and shows no sign of a proxy. A reverse proxy on this Mac (nginx,
        // Caddy, cloudflared, Tailscale Funnel) also connects from loopback, so a loopback peer alone proves nothing.
        // Such a request needs a token, except Tailscale Serve for a tailnet device and a proxy the owner listed
        // in ROONSAGE_TRUSTED_PROXIES, which are handled below as a trusted device.
        //
        // Plain loopback GETs that are not secret stay open, and so do the dashboard's `/api/*` calls when the owner
        // trusts the home network (LLMKeyBindingTests).
        // Exactly `/health`, not a prefix: `/health/detail` names task failures,
        // disk pressure and host addresses, so it must NOT inherit the open
        // discovery probe's exemption.
        guard path != "/health", path != "/api/livez" else { return nil }
        // A device that isn't paired yet has to be able to load the page on which it asks for access.
        if readOnly, isAppShell(path) { return nil }
        // Every exemption below holds only for a caller that used a local address (see HostHeader).
        let local = HostHeader.isLocal(host: headerValue("Host", in: header), origin: headerValue("Origin", in: header))
        let verdict = ClientOrigin.classify(rawHeader: header, peerIP: peerIP, peerIsLoopback: loopback, trustedProxies: trustedProxies)
        if local, verdict.kind == .directLoopback, !sensitive { return nil }

        // Own devices (home LAN, tailnet) need no token and no approval: that pairing
        // step was the hardest part of using RoonSage at home and protected nothing a
        // stranger could reach. See TrustedNetwork. Secrets in /settings still only go
        // to a caller with a valid token (the route checks that separately).
        // Managing the server (settings, devices, analyzer actions) does ask for one: a guest on the wifi may play
        // music, not let devices in or move files.
        if local, verdict.kind == .ordinary, !isManagement(method: method, path: path), TrustedNetwork.isTrusted(peerIP) { return nil }

        // Direct loopback `/api/*` requests from this Mac when the owner enabled TrustedNetwork (the local dashboard
        // contract in LLMKeyBindingTests), unless `ROONSAGE_REQUIRE_LOOPBACK_TOKEN=1` opts into strict loopback tokens.
        if local, verdict.kind == .directLoopback, !requireLoopbackToken, TrustedNetwork.enabled, path.hasPrefix("/api/") { return nil }

        // Through Tailscale Serve (a tailnet device) or a proxy the owner listed: the client behind it counts as
        // a trusted device, for everything but management. Funnel and every other proxy need a token.
        if local, verdict.kind == .tailscaleServe || verdict.kind == .trustedProxy,
           !isManagement(method: method, path: path),
           let client = verdict.clientIP, TrustedNetwork.isTrusted(client) { return nil }
        let viaProxy = verdict.kind == .needsToken || verdict.kind == .trustedProxy || verdict.kind == .tailscaleServe
        // The throttle counts a Serve or listed-proxy client under its own address, a proxy that names no client under a
        // key of its own, any other caller under its peer.
        let who = caller(verdict: verdict, peerIP: peerIP, peerIsLoopback: loopback)
        let peerIP = who.ip

        // Read-only non-secret requests (notably <img> /api/art/* and <audio> /api/audio/*) may authenticate
        // with a signed HttpOnly SameSite=Strict session cookie exchanged via POST /api/auth/session.
        if readOnly, !sensitive, validSessionCookie(in: header) { return nil }

        // Brute-force throttle: after 5 consecutive bad tokens an IP gets
        // 429s for a few seconds — no token comparison, no oracle.
        // A key of an approved device (24 random bytes) and a key that is already waiting for approval get through the
        // throttle: the first cannot be guessed, the second is a poll. The typed access code stays throttled.
        let provided = headerValue(tokenHeader, in: header)
        let approvedKey = provided.map { isApprovedDevice($0) } ?? false
        if !approvedKey, !(provided.map { isPending($0) } ?? false), authThrottler.isThrottled(who.key) {
            let wait = authThrottler.retryAfter(who.key)
            Log.warning("share-server: throttled \(method) \(path) from \(peerIP) (too many bad tokens)", category: .network)
            return ("429 Too Many Requests", Data("too many attempts; retry in \(wait) s".utf8), "text/plain")
        }
        // Grace mode NEVER applies to a sensitive request. Read-only GETs keep the
        // grace window only until the first device is paired, after which
        // enforcement is automatic (hasApprovedDevices), so an un-paired peer can't
        // read PII. `enforceToken` defaults to true, so the window is opt-in rather
        // than the starting state.
        let enforcing = enforceToken || hasApprovedDevices() || !local || viaProxy
        let deviceName = sanitizedDeviceName(headerValue(deviceHeader, in: header) ?? "")
        if let provided {
            let valid = constantTimeEquals(provided, currentToken()) || approvedKey
            if !valid {
                let outcome = recordPending(token: provided, name: deviceName, ip: peerIP, via: who.via)
                // The same waiting key asking again (a poll) is not a failed login; a new key is a new guess.
                if outcome != .existing {
                    authThrottler.recordFailure(who.key)
                    Log.warning("share-server: rejected \(method) \(path) — unapproved device ‘\(deviceName.isEmpty ? "?" : deviceName)’ (\(peerIP)); approve it under Apparaten", category: .network)
                }
                return ("401 Unauthorized", Data("unauthorized; awaiting approval".utf8), "text/plain")
            }
            authThrottler.recordSuccess(who.key)
        } else if enforcing || sensitive {
            let why = sensitive ? "secrets/mutation endpoint requires a token" : "pair this client via Apparaten"
            Log.warning("share-server: rejected \(method) \(path) — no token; \(why)", category: .network)
            return ("401 Unauthorized", Data("unauthorized".utf8), "text/plain")
        } else {
            Log.warning("share-server: serving \(method) \(path) WITHOUT a token (grace mode) — pair clients, then enable enforcement in Settings", category: .network)
        }
        return nil
    }

    private func route(header: String, body: Data, loopback: Bool, peerIP: String = "") async -> (String, Data, String) {
        let requestLine = header.split(separator: "\r\n").first.map(String.init) ?? ""
        let parts = requestLine.split(separator: " ").map(String.init)
        let method = parts.first ?? "GET"
        let target = parts.count > 1 ? parts[1] : "/"
        let requested = target.split(separator: "?").first.map(String.init) ?? target

        // CSRF hardening: a POST (the only CORS-"simple" state-changing method —
        // GET is read-only, DELETE is always preflighted) must declare JSON. A
        // browser cross-origin fetch with application/json triggers a CORS preflight
        // this server never answers, so a malicious web page can't drive Roon or
        // mutate data even through the loopback auth-exemption. Legit native clients
        // already send application/json on every POST.
        if method == "POST" {
            let ctype = Self.headerValue("Content-Type", in: header)?.lowercased() ?? ""
            // The type itself, not somewhere in the value: "text/plain;a=application/json" goes out without a preflight.
            if ctype.split(separator: ";").first?.trimmingCharacters(in: .whitespaces) != "application/json" {
                Log.warning("share-server: rejected POST \(requested) — non-JSON Content-Type ‘\(ctype)’ (CSRF guard)", category: .network)
                return ("415 Unsupported Media Type", Data("json content-type required".utf8), "text/plain")
            }
        }

        if let denial = Self.authorize(method: method, path: requested, header: header,
                                       loopback: loopback, peerIP: peerIP) {
            return denial
        }
        // From here on a dashboard address is the route it stands for, with that route's own request limit.
        let path = Self.dashboardRoute(method: method, path: requested) ?? requested

        // Budget check, AFTER auth so an unauthorised caller can't spend an
        // approved client's tokens. Keyed on the client's own token (falling back
        // to its IP) so one misbehaving device can't starve the others.
        let client = Self.headerValue(Self.tokenHeader, in: header).map(SecretsEnvelope.tokenHash)
            ?? peerIP
        // Everything behind Tailscale Serve and MacStatus arrives as 127.0.0.1: one shared "client" for every screen in
        // the house. Those are already trusted, so only the heavy routes keep a limit for them.
        let localLight = loopback && !["heavy", "ai"].contains(RequestLimiter.bucketClass(forPath: path))
        if !localLight, let wait = await Self.requestLimiter.consume(client: client, path: path) {
            Log.warning("share-server: budget used up for \(method) \(path) (\(peerIP)), wait \(Int(wait)) s", category: .network)
            return ("429 Too Many Requests",
                    Data("{\"error\":\"rate limited\",\"retryAfter\":\(Int(wait))}".utf8),
                    "application/json")
        }

        if method == "POST", path.hasPrefix("/command") {
            switch await RoonClient.shared.runRemoteCommandData(body) {
            case .done: return ("200 OK", Data("{\"ok\":true}".utf8), "application/json")
            case .malformed: return ("400 Bad Request", Data("bad command".utf8), "text/plain")
            case .failed(let why):
                let answer = (try? JSONEncoder().encode(CommandFailure(error: why))) ?? Data("{\"ok\":false}".utf8)
                return ("502 Bad Gateway", answer, "application/json")
            }
        }

        // Unified /api/* router (MediaSage + MacStatus + Sonic/DJ + Analyzer)
        let mayRead = Self.mayReadPrivateSettings(header: header, loopback: loopback, peerIP: peerIP)
        let apiResp = await ServerText.$requestDutch.withValue(ServerText.language(of: header)) {
            await CallerStanding.$mayReadPrivateSettings.withValue(mayRead) {
                await unifiedRouter.handle(method: method, path: path, target: target, body: body)
            }
        }
        if let apiResp {
            return apiResp
        }

        // Static bundled Webapp (/, /themes.css, /css/*, /js/*, /icons/*, /fonts/*) — HEAD supported (`send()` omits body).
        if method == "GET" || method == "HEAD", let webRoot = unifiedRouter.bridge.webAppRootURL,
           Self.isAppShell(path) {
            if let asset = StaticFileServer.serve(requestPath: path, rootURL: webRoot) {
                return (asset.status, asset.data, asset.contentType)
            }
            return ("404 Not Found", Data("not found".utf8), "text/plain")
        }
        // Server-side AI playlist generation: runs the full pipeline on the
        // server-of-record and logs its trace centrally. Token-gated (non-GET).
        if method == "POST", path.hasPrefix("/generate") {
            return await RoonClient.shared.generatePlaylistData(body)
        }
        if method == "POST", path.hasPrefix("/track-feedback") {
            guard let fb = try? JSONDecoder().decode(TrackFeedback.self, from: body), !fb.matchKey.isEmpty else {
                return ("400 Bad Request", Data("bad feedback".utf8), "text/plain")
            }
            do {
                if let kind = fb.kind, !kind.isEmpty {
                    try await database.setFeedback(matchKey: fb.matchKey, title: fb.title, artist: fb.artist, kind: kind)
                } else {
                    try await database.clearFeedback(matchKey: fb.matchKey)
                }
                return ("200 OK", Data("{\"ok\":true}".utf8), "application/json")
            } catch {
                return ("500 Internal Server Error", Data("feedback failed".utf8), "text/plain")
            }
        }
        if path.hasPrefix("/feedback") {
            if let entries = try? await database.allFeedback(),
               let body = try? JSONEncoder().encode(entries) {
                return ("200 OK", body, "application/json")
            }
            return ("500 Internal Server Error", Data("feedback failed".utf8), "text/plain")
        }
        // Favorites (starred albums/artists) — same server-of-record shape as
        // track feedback: POST one toggle, GET the whole set.
        if method == "POST", path.hasPrefix("/favorite") {
            guard let req = try? JSONDecoder().decode(FavoriteToggle.self, from: body),
                  !req.kind.isEmpty, !req.key.isEmpty else {
                return ("400 Bad Request", Data("bad favorite".utf8), "text/plain")
            }
            do {
                if req.on {
                    try await database.setFavorite(.init(kind: req.kind, key: req.key,
                                                         title: req.title, artist: req.artist))
                } else {
                    try await database.removeFavorite(kind: req.kind, key: req.key)
                }
                return ("200 OK", Data("{\"ok\":true}".utf8), "application/json")
            } catch {
                return ("500 Internal Server Error", Data("favorite failed".utf8), "text/plain")
            }
        }
        if path.hasPrefix("/favorites") {
            if let entries = try? await database.allFavorites(),
               let body = try? JSONEncoder().encode(entries) {
                return ("200 OK", body, "application/json")
            }
            return ("500 Internal Server Error", Data("favorites failed".utf8), "text/plain")
        }
        // Bookmarks ("Bewaar voor later") — same server-of-record shape as
        // favorites: POST one toggle, GET the whole set.
        if method == "POST", path.hasPrefix("/bookmark"), !path.hasPrefix("/bookmarks") {
            guard let req = try? JSONDecoder().decode(BookmarkToggle.self, from: body),
                  !req.kind.isEmpty, !req.key.isEmpty else {
                return ("400 Bad Request", Data("bad bookmark".utf8), "text/plain")
            }
            do {
                if req.on {
                    try await database.setBookmark(.init(kind: req.kind, key: req.key,
                                                         title: req.title, artist: req.artist, album: req.album))
                } else {
                    try await database.removeBookmark(kind: req.kind, key: req.key)
                }
                return ("200 OK", Data("{\"ok\":true}".utf8), "application/json")
            } catch {
                return ("500 Internal Server Error", Data("bookmark failed".utf8), "text/plain")
            }
        }
        if path.hasPrefix("/bookmarks") {
            if let entries = try? await database.allBookmarks(),
               let body = try? JSONEncoder().encode(entries) {
                return ("200 OK", body, "application/json")
            }
            return ("500 Internal Server Error", Data("bookmarks failed".utf8), "text/plain")
        }
        // Saved playlists live on the server-of-record so every client app sees
        // the same set (was client-local — each device kept its own).
        if method == "POST", path == "/playlists" {
            guard let req = try? JSONDecoder().decode(SavePlaylistRequest.self, from: body),
                  !req.name.isEmpty else {
                return ("400 Bad Request", Data("bad playlist".utf8), "text/plain")
            }
            if let id = try? await database.savePlaylist(name: req.name, tracks: req.tracks) {
                return ("200 OK", Data("{\"id\":\(id)}".utf8), "application/json")
            }
            return ("500 Internal Server Error", Data("save failed".utf8), "text/plain")
        }
        if method == "DELETE", path == "/playlists" {
            guard let id = Int64(Self.queryValue("id", in: target) ?? "") else {
                return ("400 Bad Request", Data("bad id".utf8), "text/plain")
            }
            if (try? await database.deletePlaylist(id: id)) != nil {
                return ("200 OK", Data("{\"ok\":true}".utf8), "application/json")
            }
            return ("500 Internal Server Error", Data("delete failed".utf8), "text/plain")
        }
        if method == "GET", path == "/playlists" {
            if let summaries = try? await database.listPlaylists(),
               let body = try? JSONEncoder().encode(summaries) {
                return ("200 OK", body, "application/json")
            }
            return ("500 Internal Server Error", Data("playlists failed".utf8), "text/plain")
        }
        if path.hasPrefix("/playlist-tracks") {
            guard let id = Int64(Self.queryValue("id", in: target) ?? "") else {
                return ("400 Bad Request", Data("bad id".utf8), "text/plain")
            }
            if let tracks = try? await database.playlistTracks(id: id),
               let body = try? JSONEncoder().encode(tracks) {
                return ("200 OK", body, "application/json")
            }
            return ("500 Internal Server Error", Data("playlist tracks failed".utf8), "text/plain")
        }
        // User-composed sonic radios (RadioConfig) — server-of-record like saved
        // playlists. POST doubles as create AND update (upsert on the config id),
        // so there's no need for a PUT verb (which nothing else here uses).
        if method == "POST", path == "/radio-configs" {
            guard let cfg = try? JSONDecoder().decode(RadioConfig.self, from: body),
                  !cfg.name.isEmpty, !cfg.id.isEmpty else {
                return ("400 Bad Request", Data("bad radio config".utf8), "text/plain")
            }
            if (try? await database.upsertRadioConfig(cfg)) != nil {
                return ("200 OK", Data("{\"id\":\"\(cfg.id)\"}".utf8), "application/json")
            }
            return ("500 Internal Server Error", Data("save failed".utf8), "text/plain")
        }
        if method == "DELETE", path == "/radio-configs" {
            guard let id = Self.queryValue("id", in: target), !id.isEmpty else {
                return ("400 Bad Request", Data("bad id".utf8), "text/plain")
            }
            if (try? await database.deleteRadioConfig(id: id)) != nil {
                return ("200 OK", Data("{\"ok\":true}".utf8), "application/json")
            }
            return ("500 Internal Server Error", Data("delete failed".utf8), "text/plain")
        }
        if method == "GET", path == "/radio-configs" {
            if let configs = try? await database.listRadioConfigs(),
               let body = try? JSONEncoder().encode(configs) {
                return ("200 OK", body, "application/json")
            }
            return ("500 Internal Server Error", Data("radio configs failed".utf8), "text/plain")
        }
        // AI-radio management: the auto radios' on/off (Qobuz mirror) selection,
        // exposed so any client can manage them in the unified "Mijn radio's" view.
        if method == "POST", path == "/ai-radio-selection" {
            guard let req = try? JSONDecoder().decode(AIRadioSelectionRequest.self, from: body),
                  await RoonClient.shared.applyAIRadioChange(req) else {
                return ("400 Bad Request", Data("bad selection".utf8), "text/plain")
            }
            return ("200 OK", Data("{\"ok\":true}".utf8), "application/json")
        }
        if method == "GET", path == "/ai-radios" {
            return ("200 OK", await RoonClient.shared.aiRadioManagementData(), "application/json")
        }
        if method == "GET", path == "/radio-hidden" {
            return ("200 OK", await RoonClient.shared.hiddenRadioIDsData(), "application/json")
        }
        if path.hasPrefix("/playback") {
            let zone = Self.queryValue("zone", in: target)
            let data = await RoonClient.shared.snapshotData(forZone: zone)
            return ("200 OK", data, "application/json")
        }
        if path.hasPrefix("/library") {
            let sig = ((try? database.syncStateValue(forKey: "last_sync"))) ?? ""
            if let cached = await libCache.get(for: sig) {
                return ("200 OK", cached, "application/json")
            }
            if let body = try? await database.exportLibraryJSON() {
                await libCache.set(sig: sig, data: body)
                return ("200 OK", body, "application/json")
            }
            return ("500 Internal Server Error", Data("export failed".utf8), "text/plain")
        }
        if path.hasPrefix("/history") {
            if let snap = try? await database.listenSnapshot(),
               let body = try? JSONEncoder().encode(snap) {
                return ("200 OK", body, "application/json")
            }
            return ("500 Internal Server Error", Data("history failed".utf8), "text/plain")
        }
        // Track-level play stats (content key → count + last played). Thin clients
        // have no local `listening_history`, so Sonic DNA and the personal taste
        // vector pull these from here. `since` (ISO8601) restricts the window.
        if path.hasPrefix("/play-stats") {
            let since = Self.queryValue("since", in: target)
            if let rows = try? await database.playStatsByMatchKey(since: since) {
                let stats = rows.map { SonicDNA.PlayStat(matchKey: $0.matchKey, count: $0.count, lastPlayed: $0.lastPlayed) }
                if let body = try? JSONEncoder().encode(stats) {
                    return ("200 OK", body, "application/json")
                }
            }
            return ("500 Internal Server Error", Data("play-stats failed".utf8), "text/plain")
        }
        if path.hasPrefix("/taste-analysis") {
            if let analysis = try? await database.tasteAnalysis(),
               let body = try? JSONEncoder().encode(analysis) {
                return ("200 OK", body, "application/json")
            }
            return ("500 Internal Server Error", Data("taste-analysis failed".utf8), "text/plain")
        }
        if path.hasPrefix("/year-review") {
            let year = Int(Self.queryValue("year", in: target) ?? "") ?? Calendar.current.component(.year, from: Date())
            if let stats = try? await database.yearInReview(year: year),
               let body = try? JSONEncoder().encode(stats) {
                return ("200 OK", body, "application/json")
            }
            return ("500 Internal Server Error", Data("year-review failed".utf8), "text/plain")
        }
        // "Op deze dag": plays from today's month-day in earlier years. Thin clients
        // have no local listening_history, so they pull it from the server-of-record.
        if path.hasPrefix("/on-this-day") {
            if let entries = try? await database.onThisDay(),
               let body = try? JSONEncoder().encode(entries) {
                return ("200 OK", body, "application/json")
            }
            return ("500 Internal Server Error", Data("on-this-day failed".utf8), "text/plain")
        }
        // Taste time machine: top artists per year. Thin clients pull it from the
        // server-of-record (they have no local listening_history).
        if path.hasPrefix("/taste-timemachine") {
            if let periods = try? await database.tasteTimeMachine(),
               let body = try? JSONEncoder().encode(periods) {
                return ("200 OK", body, "application/json")
            }
            return ("500 Internal Server Error", Data("taste-timemachine failed".utf8), "text/plain")
        }
        if path.hasPrefix("/settings") {
            // Seal the credential half for the caller's token (see SecretsEnvelope).
            // The route is token-gated for every peer including loopback, so a
            // token is always present here; a missing one means "no secrets in the
            // payload" rather than "secrets in the clear".
            //
            // Since TrustedNetwork, a peer on the home network reaches this route
            // without a valid token, so the token is checked here: an unknown one
            // must not get the secrets sealed for a key it chose itself.
            let callerToken = Self.headerValue(Self.tokenHeader, in: header).flatMap {
                Self.constantTimeEquals($0, Self.currentToken()) || Self.isApprovedDevice($0) ? $0 : nil
            }
            if let body = try? JSONEncoder().encode(SyncableSettings.exportCurrent(encryptingFor: callerToken)) {
                return ("200 OK", body, "application/json")
            }
            return ("500 Internal Server Error", Data("export failed".utf8), "text/plain")
        }
        if path.hasPrefix("/artist-radios") {
            let raw = Self.queryValue("category", in: target) ?? "artist"
            // "all" → every radio currently mirrored to Qobuz, across all categories.
            if raw == "all" {
                return ("200 OK", await RoonClient.shared.mirroredRadiosData(), "application/json")
            }
            let category = RoonClient.RadioCategory(rawValue: raw) ?? .artist
            let data = await RoonClient.shared.artistRadiosData(category: category)
            return ("200 OK", data, "application/json")
        }
        // "Ontdek Wekelijks" — the library-first weekly discovery playlist (see
        // RoonClient+DiscoverWeekly). GET serves the latest built playlist (or null);
        // POST .../refresh rebuilds this week now and returns the fresh set. The
        // refresh prefix is checked FIRST (it also matches "/discover-weekly").
        if method == "POST", path.hasPrefix("/discover-weekly/refresh") {
            let pl = await RoonClient.shared.refreshDiscoverWeekly()
            return ("200 OK", (try? JSONEncoder().encode(pl)) ?? Data("null".utf8), "application/json")
        }
        if path.hasPrefix("/discover-weekly") {
            return ("200 OK", await RoonClient.shared.discoverWeeklyData(), "application/json")
        }
        // Discovery engine (see RoonClient+Discovery). accept/play/reject run the
        // side-effects against the server's live Roon+Qobuz session; run kicks a
        // detached pipeline pass; recommendations/run-status serve the feed.
        if method == "POST",
           path.hasPrefix("/discovery/accept") || path.hasPrefix("/discovery/play") || path.hasPrefix("/discovery/reject") {
            let ok = await RoonClient.shared.handleDiscoveryAction(path, body: body)
            return ok ? ("200 OK", Data("{\"ok\":true}".utf8), "application/json")
                      : ("400 Bad Request", Data("bad discovery action".utf8), "text/plain")
        }
        // Scheduled-job introspection + manual trigger (TaskScheduler). Read-only
        // GET; the POST is deduped by the scheduler itself, so hammering it
        // cannot stack pipelines.
        if method == "GET", path == "/system/tasks" {
            let tasks = await TaskScheduler.shared.info()
            if let body = try? JSONEncoder().encode(tasks) {
                return ("200 OK", body, "application/json")
            }
            return ("500 Internal Server Error", Data("tasks failed".utf8), "text/plain")
        }
        if method == "POST", path.hasPrefix("/system/tasks/") {
            let name = String(path.dropFirst("/system/tasks/".count))
                .replacingOccurrences(of: "/run", with: "")
            guard !name.isEmpty else {
                return ("400 Bad Request", Data("bad task name".utf8), "text/plain")
            }
            guard await TaskScheduler.shared.isRegistered(name) else {
                return ("404 Not Found", Data("unknown task".utf8), "text/plain")
            }
            let started = await TaskScheduler.shared.runNow(name)
            return started
                ? ("200 OK", Data("{\"ok\":true}".utf8), "application/json")
                : ("409 Conflict", Data("{\"ok\":false,\"reason\":\"already running\"}".utf8), "application/json")
        }
        if method == "POST", path.hasPrefix("/discovery/run") {
            // F12a: an optional mood seed rides along in the body; fase 2: an
            // optional free-text vibe query. Absent/undecodable body → both nil,
            // identical to the pre-F12a behaviour.
            let req = try? JSONDecoder().decode(RoonClient.DiscoveryRunRequest.self, from: body)
            await RoonClient.shared.runDiscoveryNow(mood: req?.mood, textQuery: req?.textQuery)
            return ("200 OK", Data("{\"ok\":true}".utf8), "application/json")
        }
        if path.hasPrefix("/discovery/run-status") {
            return ("200 OK", await RoonClient.shared.discoveryRunStatusData(), "application/json")
        }
        if path.hasPrefix("/discovery/recommendations") {
            let kind = RecommendationKind(rawValue: Self.queryValue("kind", in: target) ?? "all")  // nil = all
            let limit = Int(Self.queryValue("limit", in: target) ?? "") ?? 60
            return ("200 OK", await RoonClient.shared.discoveryRecommendationsData(kind: kind, limit: limit), "application/json")
        }
        if method == "GET", path == "/discovery/fragment" {
            guard let id = Int64(Self.queryValue("id", in: target) ?? ""),
                  let body = await RoonClient.shared.discoveryFragmentData(itemID: id) else {
                return ("404 Not Found", Data("no fragment".utf8), "text/plain")
            }
            return ("200 OK", body, "application/json")
        }
        if path.hasPrefix("/discovery/stats") {
            return ("200 OK", await RoonClient.shared.discoveryStatsData(), "application/json")
        }
        if path.hasPrefix("/discovery/digest-status") {
            return ("200 OK", await RoonClient.shared.discoveryDigestStatusData(), "application/json")
        }
        // Songtekst-zoek (gap C) — MOET vóór de algemene "/lyrics"-prefix-check
        // staan, anders slokt die deze route op.
        if path.hasPrefix("/lyrics/search") {
            let q = Self.queryValue("q", in: target) ?? ""
            let limit = min(200, max(1, Int(Self.queryValue("limit", in: target) ?? "") ?? 60))
            let data = await RoonClient.shared.lyricsSearchData(query: q, limit: limit)
            return ("200 OK", data, "application/json")
        }
        // Lyrics for the now-playing track. The server checks its DB, fetches from
        // LRCLIB on a miss, stores the result, and returns it — so a played track is
        // populated on demand while the background backfill fills the rest.
        if path.hasPrefix("/lyrics") {
            let title = Self.queryValue("title", in: target) ?? ""
            let artist = Self.queryValue("artist", in: target)
            let album = Self.queryValue("album", in: target)
            let duration = Int(Self.queryValue("duration", in: target) ?? "")
            let data = await RoonClient.shared.lyricsData(
                title: title, artist: artist, album: album, durationSec: duration)
            return ("200 OK", data, "application/json")
        }
        // Notification destinations: list, upsert, delete, and the Test button —
        // which is the part that decides whether anyone ever configures this right.
        if method == "GET", path == "/system/notifications" {
            let list = await NotificationService.shared.destinations()
            if let body = try? JSONEncoder().encode(list) {
                return ("200 OK", body, "application/json")
            }
            return ("500 Internal Server Error", Data("notifications failed".utf8), "text/plain")
        }
        if method == "POST", path == "/system/notifications/test" {
            let id = Self.queryValue("id", in: target)
            let accepted = await NotificationService.shared.sendTest(to: id)
            return ("200 OK", Data("{\"accepted\":\(accepted)}".utf8), "application/json")
        }
        if method == "POST", path == "/system/notifications" {
            guard let dest = try? JSONDecoder().decode(NotificationDestination.self, from: body),
                  dest.hasValidURL else {
                return ("400 Bad Request", Data("bad destination".utf8), "text/plain")
            }
            await NotificationService.shared.upsert(dest)
            return ("200 OK", Data("{\"id\":\"\(dest.id)\"}".utf8), "application/json")
        }
        if method == "DELETE", path == "/system/notifications" {
            guard let id = Self.queryValue("id", in: target), !id.isEmpty else {
                return ("400 Bad Request", Data("bad id".utf8), "text/plain")
            }
            await NotificationService.shared.remove(id: id)
            return ("200 OK", Data("{\"ok\":true}".utf8), "application/json")
        }

        // Detailed condition report. Sits under /health for discoverability but is
        // token-gated unlike bare /health: it names hosts, task failures and how
        // full the disk is — useful to an operator, and to nobody else.
        if method == "GET", path.hasPrefix("/health/detail") {
            let results = await HealthCheckService.shared.results()
            if let body = try? JSONEncoder().encode(results) {
                return ("200 OK", body, "application/json")
            }
            return ("500 Internal Server Error", Data("health failed".utf8), "text/plain")
        }
        if path.hasPrefix("/health") {
            let n = (try? await database.trackCount()) ?? 0
            // Advertise every address this machine answers on (LAN + ZeroTier).
            // Clients remember them all, so a phone that leaves the house can
            // reach us on the ZeroTier address over 4G/5G — where Bonjour can't
            // help and the LAN address is dead. Addresses only, no secrets;
            // /health is deliberately token-free for discovery.
            // Only to a caller that is on this Mac or the home network, or has a token: through Serve, Funnel or a
            // tunnel the same answer would hand every private address of this machine to the internet.
            var obj: [String: Any] = ["status": "ok", "tracks": n]
            if Self.mayListHosts(header: header, loopback: loopback, peerIP: peerIP) { obj["hosts"] = Self.localIPv4Addresses() }
            let data = (try? JSONSerialization.data(withJSONObject: obj))
                ?? Data("{\"status\":\"ok\",\"tracks\":\(n)}".utf8)
            return ("200 OK", data, "application/json")
        }
        return ("404 Not Found", Data("not found".utf8), "text/plain")
    }

    /// All IPv4 addresses of active interfaces, loopback and link-local
    /// excluded. Includes VPN/overlay interfaces (ZeroTier's feth/utun), which
    /// is the point: it's the address a remote client needs when off-LAN.
    public static func localIPv4Addresses() -> [String] {
        var addresses: [String] = []
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return addresses }
        defer { freeifaddrs(first) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == sa_family_t(AF_INET),
                  (ifa.ifa_flags & UInt32(IFF_UP)) != 0,
                  (ifa.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            #if canImport(Darwin)
            let saLen = socklen_t(sa.pointee.sa_len)
            #else
            let saLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            #endif
            guard getnameinfo(sa, saLen, &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let addr = String(cString: host)
            guard !addr.isEmpty, !addr.hasPrefix("169.254.") else { continue }
            if !addresses.contains(addr) { addresses.append(addr) }
        }
        return addresses
    }

    // MARK: - Tiny HTTP parse helpers

    private static func rangeOfHeaderEnd(_ data: Data) -> Range<Data.Index>? {
        let marker = Data("\r\n\r\n".utf8)
        return data.range(of: marker)
    }

    enum ContentLengthResult: Equatable {
        case ok(Int)
        case transferEncodingUnsupported
        case invalid
        case tooLarge
    }

    static let maxRequestBodyBytes = ServerLimits.maxBodyBytes

    static func parseContentLength(_ header: String) -> ContentLengthResult {
        var found: Int?
        for line in header.split(separator: "\r\n") {
            let kv = line.split(separator: ":", maxSplits: 1)
            guard kv.count == 2 else { continue }
            let key = kv[0].trimmingCharacters(in: .whitespaces).lowercased()
            if key == "transfer-encoding" {
                return .transferEncodingUnsupported
            }
            if key == "content-length" {
                let raw = kv[1].trimmingCharacters(in: .whitespaces)
                guard !raw.isEmpty, raw.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                    return .invalid
                }
                guard let n = Int(raw), n <= maxRequestBodyBytes else { return .tooLarge }
                if let prev = found, prev != n { return .invalid }
                found = n
            }
        }
        return .ok(found ?? 0)
    }

    static func contentLength(_ header: String) -> Int {
        switch parseContentLength(header) {
        case .ok(let n): return n
        case .tooLarge: return maxRequestBodyBytes
        case .invalid, .transferEncodingUnsupported: return 0
        }
    }

    /// Constant-time string compare — plain `==`/`!=` short-circuits on the first
    /// differing byte, leaking the match length via timing. Used for the token.
    static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8), bb = Array(b.utf8)
        var diff = UInt8(ab.count == bb.count ? 0 : 1)
        for i in 0..<Swift.max(ab.count, bb.count) {
            let x = i < ab.count ? ab[i] : 0
            let y = i < bb.count ? bb[i] : 0
            diff |= (x ^ y)
        }
        return diff == 0
    }

    static func parseByteRange(_ header: String, totalSize: Int) -> Range<Int>? {
        guard totalSize > 0, header.lowercased().hasPrefix("bytes=") else { return nil }
        let spec = header.dropFirst(6).split(separator: ",").first?.trimmingCharacters(in: .whitespaces) ?? ""
        let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { return nil }
        let startStr = parts[0].trimmingCharacters(in: .whitespaces)
        let endStr = parts[1].trimmingCharacters(in: .whitespaces)
        if startStr.isEmpty {
            guard let suffix = Int(endStr), suffix > 0 else { return nil }
            let start = max(0, totalSize - suffix)
            return start..<totalSize
        }
        guard let start = Int(startStr), start >= 0, start < totalSize else { return nil }
        let end: Int
        if endStr.isEmpty {
            end = totalSize - 1
        } else if let parsedEnd = Int(endStr), parsedEnd >= start {
            end = min(parsedEnd, totalSize - 1)
        } else {
            return nil
        }
        return start..<(end + 1)
    }

    static func headerValue(_ name: String, in header: String) -> String? {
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

    #if canImport(Network)
    /// True when the connecting peer is on this machine (127.0.0.0/8, ::1, the
    /// v4-mapped loopback, or "localhost"). Such callers skip the token check.
    private static func endpointIsLoopback(_ endpoint: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let addr):
            return addr.rawValue.first == 127
        case .ipv6(let addr):
            let b = [UInt8](addr.rawValue)
            guard b.count == 16 else { return false }
            if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return true }   // ::1
            if b[10] == 0xff, b[11] == 0xff, b[12] == 127 { return true }        // ::ffff:127.x.x.x
            return false
        case .name(let name, _):
            return name == "localhost"
        @unknown default:
            return false
        }
    }

    /// Human-readable host/IP of the connecting peer, for the approval list.
    static func endpointHost(_ endpoint: NWEndpoint) -> String {
        guard case let .hostPort(host, _) = endpoint else { return "" }
        switch host {
        case .ipv4(let addr):
            return dottedIPv4([UInt8](addr.rawValue))
        case .ipv6(let addr):
            // IPv4-mapped (::ffff:a.b.c.d) reads nicer as its v4 form.
            let b = [UInt8](addr.rawValue)
            if b.count == 16, b[10] == 0xff, b[11] == 0xff {
                return dottedIPv4(Array(b[12..<16]))
            }
            return addr.debugDescription
        case .name(let name, _):
            return name
        @unknown default:
            return ""
        }
    }

    private static func dottedIPv4(_ b: [UInt8]) -> String {
        b.count == 4 ? "\(b[0]).\(b[1]).\(b[2]).\(b[3])" : ""
    }
    #endif // canImport(Network)

    private static func queryValue(_ name: String, in target: String) -> String? {
        guard let q = target.split(separator: "?").dropFirst().first else { return nil }
        for pair in q.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if kv.count == 2, kv[0] == name {
                return kv[1].removingPercentEncoding ?? String(kv[1])
            }
        }
        return nil
    }
}
