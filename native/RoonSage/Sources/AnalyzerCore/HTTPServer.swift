import AudioAnalysis
import CLAPEngine
import Foundation
#if canImport(Network)
import Network
#elseif os(Linux)
import NIOCore
import NIOHTTP1
import NIOPosix
#endif
#if canImport(os)
import os
#endif
/// Single-flight, signature-keyed response cache with idle TTL eviction so
/// concurrent `/features` or `/embeddings` requests never duplicate 100-200 MB
/// buffers and idle memory is automatically returned to the OS.
private actor ResponseCache {
    struct Entry {
        let sig: String
        let data: Data
        var lastAccess: Date
    }

    static let idleTTL: TimeInterval = 5 * 60
    private var entries: [String: Entry] = [:]
    private var inFlight: [String: Task<Data, Never>] = [:]
    private var hits = 0
    private var misses = 0
    private var coalesced = 0

    func get(key: String, sig: String, build: @escaping @Sendable () -> Data) async -> Data {
        evictExpired()
        if var hit = entries[key], hit.sig == sig {
            hit.lastAccess = Date()
            entries[key] = hit
            hits += 1
            return hit.data
        }
        let flightKey = "\(key)|\(sig)"
        if let existing = inFlight[flightKey] {
            coalesced += 1
            return await existing.value
        }
        misses += 1
        let task = Task.detached(priority: .userInitiated) {
            build()
        }
        inFlight[flightKey] = task
        let data = await task.value
        inFlight[flightKey] = nil
        entries[key] = Entry(sig: sig, data: data, lastAccess: Date())
        return data
    }

    func stats() -> (entries: Int, bytes: Int, hits: Int, misses: Int, coalesced: Int) {
        evictExpired()
        let bytes = entries.values.reduce(0) { $0 + $1.data.count }
        return (entries.count, bytes, hits, misses, coalesced)
    }

    func clear() {
        entries.removeAll()
    }

    private func evictExpired(now: Date = Date()) {
        entries = entries.filter { now.timeIntervalSince($0.value.lastAccess) < Self.idleTTL }
    }
}

/// Minimal HTTP/1.1 server (Network framework, no deps) exposing analyzed
/// features so clients can pull them over LAN/Tailscale/ZeroTier.
///   GET  /features[?embed=1&since=<iso>] → JSON array (gzip, ETag/304)
///   GET  /genres → genre taxonomy [{genre, parent?, mbid?}]
///   GET  /embeddings[?since=<iso>] → binary RSEB bundle (ETag/304)
///   GET  /text-embed?q=… → {"embedding":[…]}  (text→vector for search)
///   POST /audio-embed → {"embedding":[…]}     (audio clip→vector)
///   GET/HEAD /audio?match_key=… → Range-aware chunked stream (optional transcode)
///   GET  /artwork?match_key=…&size=… → embedded/sidecar cover art
///   GET  /lyrics?matchKey=… → `.lrc`-sidecar / embedded SYLT-USLT lyrics
///   GET  /diagnostics[?pretty=1] → automatic diagnostics & latency report (auth-gated)
///   GET/HEAD /health → non-blocking status (track count + issue counts + alerts + clapReady)
///
/// Security: no wildcard CORS headers (prevents arbitrary web pages from reading
/// loopback endpoints). When `token` is set, every endpoint except `/health`
/// requires a valid token in `X-RoonSage-Token` (or `?token=` for `/audio` &
/// `/artwork`), unless the peer is loopback or on a trusted private/tailnet network.
public final class HTTPServer: @unchecked Sendable {
    public static let tokenHeader = "X-RoonSage-Token"
    static let maxHeaderBytes = ServerLimits.maxHeaderBytes
    static let streamChunkBytes = 512 * 1024
    static let idleTimeoutSeconds: TimeInterval = 30

    let port: UInt16
    let store: FeatureStore
    let token: String?
    let isApprovedToken: @Sendable (String) -> Bool
    let isTrustedPeer: @Sendable (String) -> Bool
    private let clapLock = NSLock()
    private var _clap: CLAPModel?
    var clap: CLAPModel? {
        clapLock.lock(); defer { clapLock.unlock() }; return _clap
    }
    #if canImport(Network)
    private let serverQueue = DispatchQueue(label: "nl.roonsage.http-server", qos: .userInitiated)
    private var listener: NWListener?
    private var memoryPressureSource: (any DispatchSourceMemoryPressure)?
    #elseif os(Linux)
    var nioGroup: EventLoopGroup?
    var nioChannel: (any Channel)?
    #endif
    private let responseCache = ResponseCache()
    /// Internal, not private: `HTTPServer+Linux.swift` throttles with the same counter.
    let authThrottler = AuthThrottler()

    public init(port: UInt16, store: FeatureStore, clap: CLAPModel? = nil, token: String? = nil,
                isApprovedToken: @escaping @Sendable (String) -> Bool = { _ in false },
                isTrustedPeer: @escaping @Sendable (String) -> Bool = { _ in false }) {
        self.port = port
        self.store = store
        self._clap = clap
        self.token = (token?.isEmpty == false) ? token : nil
        self.isApprovedToken = isApprovedToken
        self.isTrustedPeer = isTrustedPeer
    }

    public func attachCLAP(_ model: CLAPModel?) {
        clapLock.lock(); _clap = model; clapLock.unlock()
    }

    public func cacheStats() async -> (entries: Int, bytes: Int, hits: Int, misses: Int, coalesced: Int) {
        await responseCache.stats()
    }

    public func clearCaches() {
        let cache = responseCache
        Task { await cache.clear() }
        ArtworkProvider.clearCache()
    }

    public func start() throws {
        if token == nil {
            FileHandle.standardError.write(Data("⚠︎ analyzer HTTP server on \(port) is UNAUTHENTICATED (no token) — anyone on the network can read features/embeddings. Set ROONSAGE_SHARE_TOKEN.\n".utf8))
        }
        #if canImport(Network)
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        let readySem = DispatchSemaphore(value: 0)
        let startupOutcome = OSAllocatedUnfairLock<Result<Void, Error>?>(initialState: nil)
        let listenPort = port

        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                let shouldSignal = startupOutcome.withLock { current -> Bool in
                    guard current == nil else { return false }
                    current = .success(())
                    return true
                }
                if shouldSignal { readySem.signal() }
            case .failed(let error):
                let shouldSignal = startupOutcome.withLock { current -> Bool in
                    guard current == nil else { return false }
                    current = .failure(error)
                    return true
                }
                if shouldSignal {
                    readySem.signal()
                } else {
                    AnalyzerIssues.shared.record("http", "listener failed on :\(listenPort): \(error)")
                }
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
        listener.start(queue: serverQueue)
        if readySem.wait(timeout: .now() + 2.0) == .timedOut {
            listener.cancel()
            throw NSError(domain: "com.roonsage.http", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "HTTP listener timed out binding port \(port)"])
        }
        if case .failure(let error)? = startupOutcome.withLock({ $0 }) {
            listener.cancel()
            throw error
        }
        self.listener = listener
        installMemoryPressureHandler()
        #elseif os(Linux)
        try startLinuxNIO()
        #endif
    }

    public func stop() {
        #if canImport(Network)
        memoryPressureSource?.cancel()
        memoryPressureSource = nil
        listener?.cancel()
        listener = nil
        #elseif os(Linux)
        try? nioChannel?.close().wait()
        nioChannel = nil
        try? nioGroup?.syncShutdownGracefully()
        nioGroup = nil
        #endif
        clearCaches()
    }

    #if canImport(Network)
    private func installMemoryPressureHandler() {
        memoryPressureSource?.cancel()
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        src.setEventHandler { [weak self] in
            self?.clearCaches()
        }
        src.resume()
        memoryPressureSource = src
    }

    private func handle(_ conn: NWConnection) {
        let loopback = Self.endpointIsLoopback(conn.endpoint)
        let peerIP = Self.endpointIP(conn.endpoint)
        let timeoutTask = Task {
            try? await Task.sleep(for: .seconds(Self.idleTimeoutSeconds))
            guard !Task.isCancelled else { return }
            conn.cancel()
        }

        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.readRequestHead(conn, buffer: Data(), loopback: loopback, peerIP: peerIP, timeout: timeoutTask)
            case .failed, .cancelled:
                timeoutTask.cancel()
                conn.cancel()
            default:
                break
            }
        }
        conn.start(queue: serverQueue)
    }

    /// Buffers incoming bytes across TCP segments until `\r\n\r\n` arrives (capped at 32 KB).
    private func readRequestHead(_ conn: NWConnection, buffer: Data, loopback: Bool,
                                 peerIP: String, timeout: Task<Void, Never>) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, error == nil else {
                timeout.cancel(); conn.cancel(); return
            }
            var acc = buffer
            if let data { acc.append(data) }
            if let split = acc.range(of: Data("\r\n\r\n".utf8)) {
                timeout.cancel()
                guard let head = String(data: acc[..<split.lowerBound], encoding: .utf8) else {
                    conn.cancel(); return
                }
                let rest = Data(acc[split.upperBound...])
                self.dispatchRequest(conn, head: head, firstBody: rest, loopback: loopback, peerIP: peerIP)
                return
            }
            if isComplete || acc.count >= Self.maxHeaderBytes {
                timeout.cancel()
                conn.cancel()
                return
            }
            self.readRequestHead(conn, buffer: acc, loopback: loopback, peerIP: peerIP, timeout: timeout)
        }
    }

    private func dispatchRequest(_ conn: NWConnection, head: String, firstBody: Data,
                                 loopback: Bool, peerIP: String) {
        guard let firstLine = head.split(separator: "\r\n", maxSplits: 1).first else {
            conn.cancel(); return
        }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else { conn.cancel(); return }
        let method = String(parts[0]).uppercased()
        let target = String(parts[1])
        let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
        let startedAt = ContinuousClock.now
        // This Mac and the home network need no token, but only when addressed as such (see HostHeader).
        let (exempt, throttleKey) = peerStanding(head: head, loopback: loopback, peerIP: peerIP)

        if method == "POST", path == "/audio-embed" {
            receiveAudioEmbed(conn, head: head, firstBody: firstBody, exempt: exempt, peerIP: throttleKey, startedAt: startedAt)
            return
        }

        if method == "POST", path == "/calibration" {
            receiveCalibration(conn, head: head, firstBody: firstBody, exempt: exempt, peerIP: throttleKey, startedAt: startedAt)
            return
        }

        if path == "/health", method == "GET" || method == "HEAD" {
            let body = Self.healthBody(tracks: store.fastCount(),
                                       issues: AnalyzerIssues.shared.snapshot(),
                                       clapReady: clap != nil,
                                       alerts: AnalyzerDiagnostics.shared.activeAlertCount())
            let keep = Self.wantsKeepAlive(head)
            sendRaw(conn, status: "200 OK",
                    headers: ["Content-Type": "application/json", "Cache-Control": "no-store"],
                    body: body, headOnly: method == "HEAD",
                    keepAlive: keep ? (loopback, peerIP, firstBody) : nil)
            Self.recordHTTP(path: "/health", status: "200 OK", startedAt: startedAt)
            return
        }

        guard method == "GET" || method == "HEAD" else {
            sendRaw(conn, status: "405 Method Not Allowed",
                    headers: ["Content-Type": "text/plain"],
                    body: Data("method not allowed".utf8))
            Self.recordHTTP(path: path, status: "405 Method Not Allowed", startedAt: startedAt)
            return
        }

        if path == "/diagnostics" {
            Task.detached {
                let (status, headers, body) = self.diagnosticsResponse(target: target, request: head, exempt: exempt, peerIP: throttleKey)
                self.sendRaw(conn, status: status, headers: headers, body: body, headOnly: method == "HEAD")
                Self.recordHTTP(path: "/diagnostics", status: status, startedAt: startedAt)
            }
            return
        }

        if path == "/audio" {
            Task {
                await self.serveAudio(conn, target: target, request: head,
                                      exempt: exempt, peerIP: throttleKey, headOnly: method == "HEAD", startedAt: startedAt)
            }
            return
        }

        if path == "/artwork" {
            Task.detached {
                let (status, headers, body) = self.artworkResponse(target: target, request: head,
                                                                   exempt: exempt, peerIP: throttleKey)
                self.sendRaw(conn, status: status, headers: headers, body: body, headOnly: method == "HEAD")
                Self.recordHTTP(path: "/artwork", status: status, startedAt: startedAt)
            }
            return
        }

        if path == "/features" || path == "/embeddings" {
            Task {
                await self.serveCorpus(conn, path: path, target: target, request: head,
                                       exempt: exempt, peerIP: throttleKey, headOnly: method == "HEAD", startedAt: startedAt)
            }
            return
        }

        let keep = Self.wantsKeepAlive(head)
        Task.detached {
            let (status, body, ctype) = self.routeSimple(path: path, target: target, request: head,
                                                         exempt: exempt, peerIP: throttleKey)
            self.sendRaw(conn, status: status, headers: ["Content-Type": ctype], body: body,
                         headOnly: method == "HEAD",
                         keepAlive: keep ? (loopback, peerIP, firstBody) : nil)
            Self.recordHTTP(path: path, status: status, startedAt: startedAt)
        }
    }

    private func diagnosticsResponse(target: String, request: String, exempt: Bool, peerIP: String)
    -> (String, [String: String], Data) {
        if token != nil, !exempt, authThrottler.isThrottled(peerIP) {
            return ("429 Too Many Requests", ["Content-Type": "application/json", "Cache-Control": "no-store"],
                    Data("{\"error\":\"too many attempts\"}".utf8))
        }
        guard isAuthorized(path: "/diagnostics", request: request, exempt: exempt, peerIP: peerIP) else {
            return ("401 Unauthorized", ["Content-Type": "application/json", "Cache-Control": "no-store"],
                    Data("{\"error\":\"unauthorized\"}".utf8))
        }
        let pretty = Self.queryValue("pretty", in: target) != "0"
        return ("200 OK", ["Content-Type": "application/json", "Cache-Control": "no-store"],
                AnalyzerDiagnostics.shared.exportJSON(pretty: pretty))
    }

    private static func recordHTTP(path: String, status: String, startedAt: ContinuousClock.Instant) {
        let d = startedAt.duration(to: .now)
        let ms = Double(d.components.seconds) * 1_000.0 + Double(d.components.attoseconds) / 1e15
        let code = status.split(separator: " ", maxSplits: 1).first.flatMap { Int($0) } ?? 0
        let isServerError = code >= 500
        AnalyzerDiagnostics.shared.recordDuration(category: "http", operation: path, durationMs: ms, isError: isServerError)
        if isServerError {
            AnalyzerDiagnostics.shared.recordError(category: "http", kind: "http_5xx", message: "\(path) -> \(status)")
        }
    }

    // MARK: - Corpus endpoints (/features, /embeddings) with ETag/304, gzip & ?since=

    private func serveCorpus(_ conn: NWConnection, path: String, target: String, request: String,
                             exempt: Bool, peerIP: String, headOnly: Bool,
                             startedAt: ContinuousClock.Instant) async {
        if token != nil, !exempt, authThrottler.isThrottled(peerIP) {
            sendRaw(conn, status: "429 Too Many Requests", headers: ["Content-Type": "application/json"],
                    body: Data("{\"error\":\"too many attempts\"}".utf8))
            Self.recordHTTP(path: path, status: "429 Too Many Requests", startedAt: startedAt)
            return
        }
        guard isAuthorized(path: path, request: request, exempt: exempt, peerIP: peerIP) else {
            sendRaw(conn, status: "401 Unauthorized", headers: ["Content-Type": "application/json"],
                    body: Data("{\"error\":\"unauthorized\"}".utf8))
            Self.recordHTTP(path: path, status: "401 Unauthorized", startedAt: startedAt)
            return
        }

        let sig = store.contentSignature()
        guard sig != FeatureStore.unreadableSignature else {
            // An empty list with a 200 would tell the client that the library is gone.
            sendRaw(conn, status: "503 Service Unavailable", headers: ["Content-Type": "application/json"],
                    body: Data("{\"error\":\"database not readable\"}".utf8), headOnly: headOnly)
            Self.recordHTTP(path: path, status: "503 Service Unavailable", startedAt: startedAt)
            return
        }
        let etag = "\"\(sig)\""
        let since = Self.queryValue("since", in: target).flatMap { $0.isEmpty ? nil : $0 }

        if since == nil, Self.matchesETag(Self.headerValue("If-None-Match", in: request), current: etag) {
            sendRaw(conn, status: "304 Not Modified",
                    headers: ["ETag": etag, "Cache-Control": "no-cache"], body: Data(), headOnly: true)
            Self.recordHTTP(path: path, status: "304 Not Modified", startedAt: startedAt)
            return
        }

        if path == "/embeddings" {
            let data: Data
            if let since {
                data = store.embeddingsBlob(since: since)
            } else {
                let storeRef = store
                data = await responseCache.get(key: "embeddings", sig: sig) {
                    storeRef.embeddingsBlob()
                }
            }
            var headers = [
                "Content-Type": "application/octet-stream",
                "X-RoonSage-Signature": sig,
                "Cache-Control": "no-cache",
            ]
            if since == nil { headers["ETag"] = etag }
            sendRaw(conn, status: "200 OK", headers: headers, body: data, headOnly: headOnly)
            Self.recordHTTP(path: path, status: "200 OK", startedAt: startedAt)
            return
        }

        let withEmbed = Self.queryValue("embed", in: target) == "1"
        let wantsGzip = Gzip.isAccepted(Self.headerValue("Accept-Encoding", in: request))
        let body: Data
        let isGzipped: Bool

        if let since {
            let plain = store.exportJSON(includeEmbedding: withEmbed, since: since)
            if wantsGzip, let packed = Gzip.compress(plain) {
                body = packed; isGzipped = true
            } else {
                body = plain; isGzipped = false
            }
        } else {
            let storeRef = store
            let variantKey = withEmbed ? "embed1" : "embed0"
            if wantsGzip {
                let packed = await responseCache.get(key: "features-gz|\(variantKey)", sig: sig) {
                    let plain = storeRef.exportJSON(includeEmbedding: withEmbed)
                    return Gzip.compress(plain) ?? Data()
                }
                if !packed.isEmpty {
                    body = packed; isGzipped = true
                } else {
                    body = storeRef.exportJSON(includeEmbedding: withEmbed); isGzipped = false
                }
            } else {
                body = await responseCache.get(key: "features-plain|\(variantKey)", sig: sig) {
                    storeRef.exportJSON(includeEmbedding: withEmbed)
                }
                isGzipped = false
            }
        }

        var headers = [
            "Content-Type": "application/json",
            "Vary": "Accept-Encoding",
            "X-RoonSage-Signature": sig,
            "Cache-Control": "no-cache",
        ]
        if since == nil { headers["ETag"] = etag }
        if isGzipped { headers["Content-Encoding"] = "gzip" }
        sendRaw(conn, status: "200 OK", headers: headers, body: body, headOnly: headOnly)
        Self.recordHTTP(path: path, status: "200 OK", startedAt: startedAt)
    }

    // MARK: - Response writers

    private static let securityHeaders: [String: String] = [
        "X-Content-Type-Options": "nosniff",
        "Referrer-Policy": "no-referrer",
        "X-Frame-Options": "DENY",
        "Cross-Origin-Resource-Policy": "same-origin",
        "Permissions-Policy": "camera=(), microphone=(), geolocation=(), payment=(), usb=()",
    ]

    static func wantsKeepAlive(_ head: String) -> Bool {
        let firstLine = head.split(separator: "\r\n", maxSplits: 1).first ?? ""
        guard firstLine.contains("HTTP/1.1") else { return false }
        let connHdr = Self.headerValue("Connection", in: head)?.lowercased() ?? ""
        return !connHdr.contains("close")
    }

    private func sendRaw(_ conn: NWConnection, status: String, headers: [String: String],
                         body: Data, headOnly: Bool = false,
                         keepAlive: (loopback: Bool, peerIP: String, leftover: Data)? = nil) {
        var header = "HTTP/1.1 \(status)\r\n"
        for (k, v) in headers { header += "\(k): \(v)\r\n" }
        for (k, v) in Self.securityHeaders where headers[k] == nil {
            header += "\(k): \(v)\r\n"
        }
        header += "Content-Length: \(body.count)\r\n"
        header += (keepAlive != nil) ? "Connection: keep-alive\r\nKeep-Alive: timeout=30\r\n\r\n" : "Connection: close\r\n\r\n"
        var out = Data(header.utf8)
        if !headOnly { out.append(body) }
        conn.send(content: out, completion: .contentProcessed { [weak self] err in
            guard err == nil, let self, let next = keepAlive else {
                conn.send(content: nil, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
                return
            }
            let timeout = Task {
                try? await Task.sleep(for: .seconds(Self.idleTimeoutSeconds))
                guard !Task.isCancelled else { return }
                conn.cancel()
            }
            self.readRequestHead(conn, buffer: next.leftover, loopback: next.loopback, peerIP: next.peerIP, timeout: timeout)
        })
    }

    /// Streams a byte range `[start, end]` from disk in bounded 512 KB chunks so
    /// serving large FLACs never allocates the entire file in RAM.
    private func sendFileStream(_ conn: NWConnection, status: String, headers: [String: String],
                                path: String, start: Int, end: Int) {
        let totalLength = end - start + 1
        guard let handle = FileHandle(forReadingAtPath: path) else {
            sendRaw(conn, status: "500 Internal Server Error",
                    headers: ["Content-Type": "text/plain"], body: Data("read failed".utf8))
            return
        }
        do {
            try handle.seek(toOffset: UInt64(start))
        } catch {
            try? handle.close()
            sendRaw(conn, status: "500 Internal Server Error",
                    headers: ["Content-Type": "text/plain"], body: Data("seek failed".utf8))
            return
        }

        var header = "HTTP/1.1 \(status)\r\n"
        for (k, v) in headers { header += "\(k): \(v)\r\n" }
        for (k, v) in Self.securityHeaders where headers[k] == nil {
            header += "\(k): \(v)\r\n"
        }
        header += "Content-Length: \(totalLength)\r\n"
        header += "Connection: close\r\n\r\n"

        func sendNext(remaining: Int) {
            if remaining <= 0 {
                try? handle.close()
                conn.send(content: nil, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
                return
            }
            let want = min(Self.streamChunkBytes, remaining)
            guard let chunk = try? handle.read(upToCount: want), !chunk.isEmpty else {
                try? handle.close()
                conn.cancel()
                return
            }
            conn.send(content: chunk, completion: .contentProcessed { error in
                if error != nil {
                    try? handle.close()
                    conn.cancel()
                    return
                }
                sendNext(remaining: remaining - chunk.count)
            })
        }

        conn.send(content: Data(header.utf8), completion: .contentProcessed { error in
            if error != nil {
                try? handle.close()
                conn.cancel()
                return
            }
            sendNext(remaining: totalLength)
        })
    }

    // MARK: - Search by recording

    static let maxAudioEmbedBytes = 10 * 1024 * 1024
    static let maxCalibrationBytes = 25 * 1024 * 1024

    private func receiveCalibration(_ conn: NWConnection, head: String, firstBody: Data,
                                    exempt: Bool, peerIP: String, startedAt: ContinuousClock.Instant) {
        @Sendable func reply(_ status: String, _ json: String) {
            sendRaw(conn, status: status, headers: ["Content-Type": "application/json"], body: Data(json.utf8))
            Self.recordHTTP(path: "/calibration", status: status, startedAt: startedAt)
        }
        if token != nil, !exempt, authThrottler.isThrottled(peerIP) {
            return reply("429 Too Many Requests", "{\"error\":\"too many attempts\"}")
        }
        guard isAuthorized(path: "/calibration", request: head, exempt: exempt, peerIP: peerIP) else {
            return reply("401 Unauthorized", "{\"error\":\"unauthorized\"}")
        }
        guard let length = Self.headerValue("Content-Length", in: head).flatMap(Int.init), length > 0 else {
            return reply("411 Length Required", "{\"error\":\"Content-Length required\"}")
        }
        guard length <= Self.maxCalibrationBytes else {
            return reply("413 Payload Too Large", "{\"error\":\"calibration payload too large\"}")
        }
        let bodyTimeout = Task {
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { return }
            conn.cancel()
        }
        readBody(conn, have: firstBody, need: length) { [weak self] body in
            bodyTimeout.cancel()
            guard let self else { conn.cancel(); return }
            guard let body else { return reply("400 Bad Request", "{\"error\":\"incomplete body\"}") }
            Task.detached {
                guard let parsed = try? JSONDecoder().decode(SoundCalibration.self, from: body),
                      parsed.format == 1 else {
                    return reply("422 Unprocessable Entity", "{\"error\":\"invalid calibration json\"}")
                }
                let path = SoundCalibration.defaultPath()
                let url = URL(fileURLWithPath: path)
                do {
                    try FileManager.default.createDirectory(
                        at: url.deletingLastPathComponent(), withIntermediateDirectories: true
                    )
                    try body.write(to: url, options: .atomic)
                } catch {
                    return reply("500 Internal Server Error", "{\"error\":\"failed to persist calibration\"}")
                }
                let outcome = await CalibrationBackfill(store: self.store, path: path).run()
                let resp: [String: Any] = [
                    "version": parsed.version,
                    "updated": outcome.updated,
                    "error": outcome.error as Any,
                ]
                let data = (try? JSONSerialization.data(withJSONObject: resp)) ?? Data("{}".utf8)
                self.sendRaw(conn, status: "200 OK", headers: ["Content-Type": "application/json"], body: data)
                Self.recordHTTP(path: "/calibration", status: "200 OK", startedAt: startedAt)
            }
        }
    }

    private func receiveAudioEmbed(_ conn: NWConnection, head: String, firstBody: Data,
                                   exempt: Bool, peerIP: String, startedAt: ContinuousClock.Instant) {
        @Sendable func reply(_ status: String, _ json: String) {
            sendRaw(conn, status: status, headers: ["Content-Type": "application/json"], body: Data(json.utf8))
            Self.recordHTTP(path: "/audio-embed", status: status, startedAt: startedAt)
        }
        if token != nil, !exempt, authThrottler.isThrottled(peerIP) {
            return reply("429 Too Many Requests", "{\"error\":\"too many attempts\"}")
        }
        guard isAuthorized(path: "/audio-embed", request: head, exempt: exempt, peerIP: peerIP) else {
            return reply("401 Unauthorized", "{\"error\":\"unauthorized\"}")
        }
        guard let length = Self.headerValue("Content-Length", in: head).flatMap(Int.init), length > 0 else {
            return reply("411 Length Required", "{\"error\":\"Content-Length required\"}")
        }
        guard length <= Self.maxAudioEmbedBytes else {
            return reply("413 Payload Too Large", "{\"error\":\"clip too large\"}")
        }
        let ext = Self.audioExtension(for: Self.headerValue("Content-Type", in: head))
        let bodyTimeout = Task {
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { return }
            conn.cancel()
        }
        readBody(conn, have: firstBody, need: length) { [weak self] body in
            bodyTimeout.cancel()
            guard let self else { conn.cancel(); return }
            guard let body else { return reply("400 Bad Request", "{\"error\":\"incomplete body\"}") }
            Task.detached {
                guard let clap = self.clap else {
                    return reply("404 Not Found", "{\"error\":\"audio embedding unavailable\"}")
                }
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("roonsage-clip-\(UUID().uuidString).\(ext)")
                defer { try? FileManager.default.removeItem(at: url) }
                guard (try? body.write(to: url)) != nil, let vec = try? clap.embed(url: url), !vec.isEmpty,
                      let json = try? JSONSerialization.data(withJSONObject: ["embedding": vec.map { Double($0) }])
                else { return reply("422 Unprocessable Entity", "{\"error\":\"could not decode or embed the clip\"}") }
                self.sendRaw(conn, status: "200 OK", headers: ["Content-Type": "application/json"], body: json)
                Self.recordHTTP(path: "/audio-embed", status: "200 OK", startedAt: startedAt)
            }
        }
    }

    private func readBody(_ conn: NWConnection, have: Data, need: Int,
                          done: @escaping @Sendable (Data?) -> Void) {
        if have.count >= need { return done(have.prefix(need)) }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] data, _, _, error in
            guard let self, error == nil, let data, !data.isEmpty else { return done(nil) }
            var more = have
            more.append(data)
            self.readBody(conn, have: more, need: need, done: done)
        }
    }

    static func audioExtension(for contentType: String?) -> String {
        switch (contentType ?? "").lowercased().split(separator: ";").first.map(String.init) ?? "" {
        case "audio/wav", "audio/x-wav", "audio/wave": return "wav"
        case "audio/x-caf": return "caf"
        case "audio/aiff", "audio/x-aiff": return "aiff"
        case "audio/mpeg", "audio/mp3": return "mp3"
        default: return "m4a"
        }
    }

    // MARK: - Auth

    private func isAuthorized(path: String, request: String, exempt: Bool, peerIP: String) -> Bool {
        guard let token, path != "/health", !exempt else { return true }
        guard let provided = Self.headerValue(Self.tokenHeader, in: request) else {
            authThrottler.recordFailure(peerIP)
            return false
        }
        let ok = Self.constantTimeEquals(provided, token) || isApprovedToken(provided)
        if ok { authThrottler.recordSuccess(peerIP) } else { authThrottler.recordFailure(peerIP) }
        return ok
    }

    // MARK: - Artwork

    private func artworkResponse(target: String, request: String, exempt: Bool, peerIP: String)
    -> (String, [String: String], Data) {
        func err(_ status: String, _ msg: String) -> (String, [String: String], Data) {
            (status, ["Content-Type": "text/plain"], Data(msg.utf8))
        }
        if let token, !exempt {
            if authThrottler.isThrottled(peerIP) {
                return err("429 Too Many Requests", "too many attempts; retry later")
            }
            let provided = Self.headerValue(Self.tokenHeader, in: request) ?? Self.queryValue("token", in: target)
            guard let provided, Self.constantTimeEquals(provided, token) || isApprovedToken(provided) else {
                authThrottler.recordFailure(peerIP)
                return err("401 Unauthorized", "unauthorized")
            }
            authThrottler.recordSuccess(peerIP)
        }
        guard let key = Self.queryValue("match_key", in: target), !key.isEmpty else {
            return err("400 Bad Request", "missing match_key")
        }
        let requested = Int(Self.queryValue("size", in: target) ?? "") ?? 300
        let maxPixel = min(max(requested, 32), 1200)
        guard let image = ArtworkProvider.artwork(matchKey: key, maxPixel: maxPixel, store: store) else {
            return err("404 Not Found", "no artwork for this track")
        }
        return ("200 OK", [
            "Content-Type": image.contentType,
            "Cache-Control": "private, max-age=86400",
        ], image.data)
    }

    // MARK: - Audio streaming (chunked, Range-aware, optional transcode)

    private func serveAudio(_ conn: NWConnection, target: String, request: String,
                            exempt: Bool, peerIP: String, headOnly: Bool,
                            startedAt: ContinuousClock.Instant) async {
        func fail(_ status: String, _ msg: String) {
            sendRaw(conn, status: status, headers: ["Content-Type": "text/plain"], body: Data(msg.utf8), headOnly: headOnly)
            Self.recordHTTP(path: "/audio", status: status, startedAt: startedAt)
        }
        if let token, !exempt {
            if authThrottler.isThrottled(peerIP) {
                return fail("429 Too Many Requests", "too many attempts; retry later")
            }
            let provided = Self.headerValue(Self.tokenHeader, in: request) ?? Self.queryValue("token", in: target)
            guard let provided, Self.constantTimeEquals(provided, token) || isApprovedToken(provided) else {
                authThrottler.recordFailure(peerIP)
                return fail("401 Unauthorized", "unauthorized")
            }
            authThrottler.recordSuccess(peerIP)
        }
        guard let key = Self.queryValue("match_key", in: target), !key.isEmpty else {
            return fail("400 Bad Request", "missing match_key")
        }
        guard let sourcePath = store.filePath(forMatchKey: key) else {
            return fail("404 Not Found", "no local file for this track")
        }
        guard AudioStreaming.isAllowedExtension((sourcePath as NSString).pathExtension) else {
            return fail("415 Unsupported Media Type", "unsupported audio type")
        }
        var path = sourcePath
        var ctypeOverride: String?
        if let requested = Self.queryValue("format", in: target)?.lowercased(),
           let codec = AudioTranscoder.Codec(rawValue: requested) {
            let kbps = AudioTranscoder.clampedKbps(Int(Self.queryValue("bitrate", in: target) ?? "")
                ?? (codec == .opus ? 128 : 256), codec: codec)
            if AudioTranscoder.shouldTranscode(sourcePath: sourcePath, requestedKbps: kbps),
               let result = await AudioTranscoder.shared.transcoded(
                   sourcePath: sourcePath, kbps: kbps, codec: codec) {
                path = result.url.path
                ctypeOverride = result.codec.contentType
            }
        }
        guard let size = AudioStreaming.fileSize(path: path), size > 0 else {
            return fail("404 Not Found", "file missing")
        }
        let ctype = ctypeOverride ?? AudioStreaming.contentType(forPath: path)
        switch AudioStreaming.parseRange(Self.headerValue("Range", in: request), fileSize: size) {
        case .unsatisfiable:
            sendRaw(conn, status: "416 Range Not Satisfiable",
                    headers: ["Content-Type": ctype, "Accept-Ranges": "bytes", "Content-Range": "bytes */\(size)"],
                    body: Data(), headOnly: true)
            Self.recordHTTP(path: "/audio", status: "416 Range Not Satisfiable", startedAt: startedAt)
        case .full:
            if headOnly {
                let header = "HTTP/1.1 200 OK\r\nContent-Type: \(ctype)\r\nAccept-Ranges: bytes\r\nContent-Length: \(size)\r\nConnection: close\r\n\r\n"
                conn.send(content: Data(header.utf8), completion: .contentProcessed { _ in
                    conn.send(content: nil, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
                })
                Self.recordHTTP(path: "/audio", status: "200 OK", startedAt: startedAt)
                return
            }
            if size > Self.streamChunkBytes {
                sendFileStream(conn, status: "200 OK",
                               headers: ["Content-Type": ctype, "Accept-Ranges": "bytes"],
                               path: path, start: 0, end: size - 1)
                Self.recordHTTP(path: "/audio", status: "200 OK", startedAt: startedAt)
            } else if let data = AudioStreaming.readSlice(path: path, start: 0, end: size - 1) {
                sendRaw(conn, status: "200 OK", headers: ["Content-Type": ctype, "Accept-Ranges": "bytes"], body: data)
                Self.recordHTTP(path: "/audio", status: "200 OK", startedAt: startedAt)
            } else {
                fail("500 Internal Server Error", "read failed")
            }
        case let .partial(start, end):
            let len = end - start + 1
            let headers = ["Content-Type": ctype, "Accept-Ranges": "bytes", "Content-Range": "bytes \(start)-\(end)/\(size)"]
            if headOnly {
                var header = "HTTP/1.1 206 Partial Content\r\n"
                for (k, v) in headers { header += "\(k): \(v)\r\n" }
                header += "Content-Length: \(len)\r\nConnection: close\r\n\r\n"
                conn.send(content: Data(header.utf8), completion: .contentProcessed { _ in
                    conn.send(content: nil, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
                })
                Self.recordHTTP(path: "/audio", status: "206 Partial Content", startedAt: startedAt)
                return
            }
            if len > Self.streamChunkBytes {
                sendFileStream(conn, status: "206 Partial Content", headers: headers, path: path, start: start, end: end)
                Self.recordHTTP(path: "/audio", status: "206 Partial Content", startedAt: startedAt)
            } else if let data = AudioStreaming.readSlice(path: path, start: start, end: end) {
                sendRaw(conn, status: "206 Partial Content", headers: headers, body: data)
                Self.recordHTTP(path: "/audio", status: "206 Partial Content", startedAt: startedAt)
            } else {
                fail("500 Internal Server Error", "read failed")
            }
        }
    }

    // MARK: - Simple JSON routes

    private func routeSimple(path: String, target: String, request: String,
                             exempt: Bool, peerIP: String) -> (String, Data, String) {
        if token != nil, !exempt, authThrottler.isThrottled(peerIP) {
            return ("429 Too Many Requests", Data("{\"error\":\"too many attempts\"}".utf8), "application/json")
        }
        if !isAuthorized(path: path, request: request, exempt: exempt, peerIP: peerIP) {
            return ("401 Unauthorized", Data("{\"error\":\"unauthorized\"}".utf8), "application/json")
        }
        switch path {
        case "/text-embed":
            guard let clap, clap.canEmbedText, let q = Self.queryValue("q", in: target), !q.isEmpty,
                  let vec = try? clap.textEmbedding(q) else {
                return ("404 Not Found", Data("{\"error\":\"text embedding unavailable\"}".utf8), "application/json")
            }
            let body = (try? JSONSerialization.data(withJSONObject: ["embedding": vec.map { Double($0) }])) ?? Data("{}".utf8)
            return ("200 OK", body, "application/json")
        case "/genres":
            return ("200 OK", store.taxonomyJSON(), "application/json")
        case "/lyrics":
            guard let key = Self.queryValue("matchKey", in: target) ?? Self.queryValue("match_key", in: target),
                  !key.isEmpty else {
                return ("400 Bad Request", Data("{\"error\":\"missing matchKey\"}".utf8), "application/json")
            }
            let resolved: LyricsProvider.Resolved?
            if let stored = store.lyrics(matchKey: key) {
                resolved = stored
            } else {
                let fresh = LyricsProvider.lyrics(matchKey: key, store: store)
                AnalyzerIssues.shared.write("lyrics \(key)") {
                    try store.setLyrics(matchKey: key, lyrics: fresh, checkedAt: Date().ISO8601Format())
                }
                resolved = fresh
            }
            return ("200 OK", LyricsProvider.jsonBody(resolved), "application/json")
        default:
            return ("404 Not Found", Data("not found".utf8), "text/plain")
        }
    }

    #endif // canImport(Network)

    /// Whether this caller needs no token, and the key that its failed tries are counted under. A loopback peer is
    /// this machine only when nothing shows a proxy (see `ClientOrigin`); a home or tailnet peer needs the owner's
    /// trust switch. Behind Tailscale Serve or a proxy the owner listed, the client behind it is judged, and counted.
    func peerStanding(head: String, loopback: Bool, peerIP: String) -> (exempt: Bool, throttleKey: String) {
        let host = Self.headerValue("Host", in: head)
        guard HostHeader.isLocal(host: host, origin: Self.headerValue("Origin", in: head)) else { return (false, peerIP) }
        let verdict = ClientOrigin.classify(rawHeader: head, peerIP: peerIP, peerIsLoopback: loopback,
                                            trustedProxies: ClientOrigin.trustedProxiesFromEnvironment)
        switch verdict.kind {
        case .directLoopback: return (true, peerIP)
        case .ordinary: return (isTrustedPeer(peerIP), peerIP)
        case .tailscaleServe, .trustedProxy:
            guard let client = verdict.clientIP else { return (false, peerIP) }
            return (isTrustedPeer(client), client)
        case .needsToken: return (false, peerIP)
        }
    }

    // MARK: - Helpers

    /// `issues` holds counts per kind since launch, never paths: `/health` is public.
    static func healthBody(tracks: Int, issues: [String: Int], clapReady: Bool? = nil, alerts: Int? = nil) -> Data {
        let list = issues.sorted { $0.key < $1.key }.map { "\"\($0.key)\":\($0.value)" }.joined(separator: ",")
        var fields = ["\"status\":\"ok\"", "\"tracks\":\(tracks)"]
        if let clapReady { fields.append("\"clapReady\":\(clapReady)") }
        if let alerts { fields.append("\"alerts\":\(alerts)") }
        fields.append("\"issues\":{\(list)}")
        return Data("{\(fields.joined(separator: ","))}".utf8)
    }

    static func matchesETag(_ header: String?, current: String) -> Bool {
        guard let header, !header.isEmpty else { return false }
        let bare = current.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return header.split(separator: ",").contains { part in
            let token = part.trimmingCharacters(in: .whitespaces)
            return token == "*" || token == current || token == "W/\(current)" || token == bare
        }
    }

    static func headerValue(_ name: String, in request: String) -> String? {
        let lname = name.lowercased()
        for line in request.split(separator: "\r\n") {
            let kv = line.split(separator: ":", maxSplits: 1)
            if kv.count == 2, kv[0].lowercased() == lname {
                let v = kv[1].trimmingCharacters(in: .whitespaces)
                return v.isEmpty ? nil : v
            }
        }
        return nil
    }

    static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8), bb = Array(b.utf8)
        var diff = UInt8(ab.count == bb.count ? 0 : 1)
        for i in 0..<Swift.max(ab.count, bb.count) {
            diff |= (i < ab.count ? ab[i] : 0) ^ (i < bb.count ? bb[i] : 0)
        }
        return diff == 0
    }

    #if canImport(Network)
    static func endpointIsLoopback(_ endpoint: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let addr): return addr.rawValue.first == 127
        case .ipv6(let addr):
            let b = [UInt8](addr.rawValue)
            guard b.count == 16 else { return false }
            if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return true }   // ::1
            if b[10] == 0xff, b[11] == 0xff, b[12] == 127 { return true }        // ::ffff:127.x
            return false
        case .name(let name, _): return name == "localhost"
        @unknown default: return false
        }
    }

    static func endpointIP(_ endpoint: NWEndpoint) -> String {
        guard case let .hostPort(host, _) = endpoint else { return "" }
        let raw = "\(host)"
        return raw.split(separator: "%").first.map(String.init) ?? raw
    }
    #endif

    static func queryValue(_ name: String, in path: String) -> String? {
        guard let q = path.split(separator: "?", maxSplits: 1).dropFirst().first else { return nil }
        for pair in q.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            guard kv.first.map(String.init) == name, kv.count == 2 else { continue }
            return String(kv[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding
        }
        return nil
    }
}
