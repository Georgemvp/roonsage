import AudioAnalysis
import CLAPEngine
import Foundation
import Network

/// Minimal HTTP/1.1 server (Network framework, no deps) exposing analyzed
/// features so the app can pull them over ZeroTier.
///   GET /features → JSON array (keyed by match_key, incl. mb_genres)
///   GET /genres → genre taxonomy [{genre, parent?, mbid?}]
///   GET /embeddings → binary RSEB bundle
///   GET /text-embed?q=… → {"embedding":[…]}  (text→vector for search)
///   GET /audio?match_key=… → the track's on-disk file (Range-aware) for
///       local playback on the phone
///   GET /artwork?match_key=…&size=… → embedded/sidecar cover art, for library
///       rows the analyser contributed (they have no Roon image_key)
///   GET /lyrics?matchKey=… → `.lrc`-sidecar / embedded SYLT-USLT lyrics, or
///       `null` when the file carries none (the app then asks LRCLIB)
///   GET /health → status
///
/// When `token` is set, every endpoint but `/health` requires it in the
/// `X-RoonSage-Token` header (loopback callers are exempt) — this server hands
/// out the full feature/embedding corpus and runs CPU-bound text inference, so
/// over ZeroTier/LAN it must not be open. `token == nil` keeps it open (local
/// dev) but logs a warning at start.
public final class HTTPServer {
    /// Header a client sends its shared secret in (matches LibraryShareServer).
    public static let tokenHeader = "X-RoonSage-Token"

    private let port: UInt16
    private let store: FeatureStore
    private let token: String?
    /// Second gate beside the master `token`: returns true for a client token the
    /// user approved in the analyzer's "Apparaten" list. The share server (5767)
    /// already accepts approved device tokens; without this the analyzer server
    /// (5766) would reject them, so a zero-config-paired phone gets 401 on
    /// `/audio` + `/features` even though the rest of the app works. Injected
    /// (AnalyzerCore can't import RoonSageCore where the approval store lives).
    private let isApprovedToken: @Sendable (String) -> Bool
    /// True for a peer on the user's own network (home LAN, tailnet): no token
    /// needed. Injected for the same reason as `isApprovedToken` — the rule lives
    /// in RoonSageCore (`TrustedNetwork`), which AnalyzerCore cannot import.
    private let isTrustedPeer: @Sendable (String) -> Bool
    private let clapLock = NSLock()
    private var _clap: CLAPModel?
    private var clap: CLAPModel? {
        clapLock.lock(); defer { clapLock.unlock() }; return _clap
    }
    private var listener: NWListener?

    // Response cache: building the full /features JSON (or /embeddings blob) for
    // 24-50k tracks allocates 15-100 MB and was redone on EVERY request — stacking
    // on concurrent polls. Cache the built Data, keyed on the corpus signature, so
    // a request only rebuilds when analyses actually changed. The build runs
    // OUTSIDE the lock (it can take seconds) so requests don't serialize on it.
    private let cacheLock = NSLock()
    private var featuresCache: [String: Data] = [:]   // "sig|embed=0/1" → JSON
    private var featuresCacheSig = ""
    private var embeddingsCache: Data?
    private var embeddingsCacheSig = ""
    private var gzipCache: (plain: Data, packed: Data)?

    private func cachedFeatures(includeEmbedding: Bool) -> Data {
        let sig = store.contentSignature()
        let key = "\(sig)|\(includeEmbedding ? 1 : 0)"
        cacheLock.lock()
        if featuresCacheSig == sig, let hit = featuresCache[key] { cacheLock.unlock(); return hit }
        cacheLock.unlock()
        let data = store.exportJSON(includeEmbedding: includeEmbedding)
        cacheLock.lock()
        if featuresCacheSig != sig { featuresCache.removeAll(); featuresCacheSig = sig }   // corpus changed → drop stale variants
        featuresCache[key] = data
        cacheLock.unlock()
        return data
    }

    /// Compressing takes a moment on ~80 MB, so the last result is kept with the body it belongs to.
    private func gzipped(_ body: Data) -> Data? {
        cacheLock.lock()
        if let hit = gzipCache, hit.plain == body { cacheLock.unlock(); return hit.packed }
        cacheLock.unlock()
        guard let packed = Gzip.compress(body) else { return nil }
        cacheLock.lock(); gzipCache = (body, packed); cacheLock.unlock()
        return packed
    }

    private func cachedEmbeddings() -> Data {
        let sig = store.contentSignature()
        cacheLock.lock()
        if embeddingsCacheSig == sig, let hit = embeddingsCache { cacheLock.unlock(); return hit }
        cacheLock.unlock()
        let data = store.embeddingsBlob()
        cacheLock.lock()
        embeddingsCache = data; embeddingsCacheSig = sig
        cacheLock.unlock()
        return data
    }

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

    /// Attach (or replace) the CLAP model on a running server without rebinding
    /// the port — lets the server come up instantly for /features + /embeddings
    /// and enable /text-embed once the model finishes loading off-main.
    public func attachCLAP(_ model: CLAPModel?) {
        clapLock.lock(); _clap = model; clapLock.unlock()
    }

    public func start() throws {
        if token == nil {
            FileHandle.standardError.write(Data("⚠︎ analyzer HTTP server on \(port) is UNAUTHENTICATED (no token) — anyone on the network can read features/embeddings. Set ROONSAGE_SHARE_TOKEN.\n".utf8))
        }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        listener.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
        listener.start(queue: .global())
        self.listener = listener
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handle(_ conn: NWConnection) {
        let loopback = Self.endpointIsLoopback(conn.endpoint)
        let peerIP = Self.endpointIP(conn.endpoint)
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.receive(conn, loopback: loopback, peerIP: peerIP)
            case .failed, .cancelled: conn.cancel()
            default: break
            }
        }
        conn.start(queue: .global())
    }

    private func receive(_ conn: NWConnection, loopback: Bool, peerIP: String) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self, let data else { conn.cancel(); return }
            // POST /audio-embed carries a binary audio body, so it is split off
            // BEFORE the request is read as UTF-8 (a binary body would fail that and
            // drop the connection).
            if let split = data.range(of: Data("\r\n\r\n".utf8)),
               let head = String(data: data[..<split.lowerBound], encoding: .utf8),
               head.hasPrefix("POST /audio-embed") {
                self.receiveAudioEmbed(conn, head: head, firstBody: Data(data[split.upperBound...]),
                                       loopback: loopback, peerIP: peerIP)
                return
            }
            guard let req = String(data: data, encoding: .utf8) else { conn.cancel(); return }
            let target = req.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            let path = target.split(separator: "?").first.map(String.init) ?? target
            // /audio needs Range-aware status + headers (206/416/Content-Range),
            // so it bypasses the plain-body `route()` path. Async because a
            // first-hit transcode encodes to the disk cache before serving.
            if path == "/audio" {
                Task {
                    let (status, headers, body) = await self.audioResponse(target: target, request: req, loopback: loopback, peerIP: peerIP)
                    self.sendRaw(conn, status: status, headers: headers, body: body)
                }
                return
            }
            // /artwork needs its own Content-Type and a long Cache-Control, so it
            // bypasses `route()` too. Off the receive queue: decoding a cover out
            // of a FLAC touches the music volume.
            if path == "/artwork" {
                Task.detached {
                    let (status, headers, body) = self.artworkResponse(target: target, request: req, loopback: loopback, peerIP: peerIP)
                    self.sendRaw(conn, status: status, headers: headers, body: body)
                }
                return
            }
            let (status, plain, ctype) = self.route(target, request: req, loopback: loopback, peerIP: peerIP)
            // The feature list is JSON of ~80 MB; the vectors are random floats and do not get smaller.
            let packed = status == "200 OK" && path == "/features" && Gzip.isAccepted(Self.headerValue("Accept-Encoding", in: req))
                ? self.gzipped(plain) : nil
            let body = packed ?? plain
            var header = "HTTP/1.1 \(status)\r\n"
            header += "Content-Type: \(ctype)\r\n"
            if packed != nil { header += "Content-Encoding: gzip\r\n" }
            if path == "/features" { header += "Vary: Accept-Encoding\r\n" }
            header += "Content-Length: \(body.count)\r\n"
            header += "Access-Control-Allow-Origin: *\r\n"
            header += "Connection: close\r\n\r\n"
            var out = Data(header.utf8); out.append(body)
            conn.send(content: out, completion: .contentProcessed { _ in
                conn.send(content: nil, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
            })
        }
    }

    /// Send a response with an arbitrary header set (used by `/audio` for
    /// Range/Content-Range headers). Content-Length is always appended here.
    private func sendRaw(_ conn: NWConnection, status: String, headers: [String: String], body: Data) {
        var header = "HTTP/1.1 \(status)\r\n"
        for (k, v) in headers { header += "\(k): \(v)\r\n" }
        header += "Content-Length: \(body.count)\r\n"
        header += "Connection: close\r\n\r\n"
        var out = Data(header.utf8); out.append(body)
        conn.send(content: out, completion: .contentProcessed { _ in
            conn.send(content: nil, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
        })
    }

    // MARK: - Search by recording

    /// Largest audio body `/audio-embed` accepts: a 20 s AAC clip is ~0.3 MB, a
    /// 20 s 48 kHz WAV ~4 MB; anything far beyond that is not a recording clip.
    static let maxAudioEmbedBytes = 10 * 1024 * 1024

    /// `POST /audio-embed` — the body is a short audio clip (m4a/aac, wav or caf, as
    /// `Content-Type` says). Returns `{"embedding":[…]}` in CLAP space, exactly like
    /// `/text-embed`, so a client ranks its own library index against it: "which of
    /// my songs sounds like what the microphone just heard".
    private func receiveAudioEmbed(_ conn: NWConnection, head: String, firstBody: Data,
                                   loopback: Bool, peerIP: String) {
        @Sendable func reply(_ status: String, _ json: String) {
            sendRaw(conn, status: status, headers: ["Content-Type": "application/json"], body: Data(json.utf8))
        }
        if token != nil, !loopback, !isTrustedPeer(peerIP), authThrottler.isThrottled(peerIP) {
            return reply("429 Too Many Requests", "{\"error\":\"too many attempts\"}")
        }
        guard isAuthorized(path: "/audio-embed", request: head, loopback: loopback, peerIP: peerIP) else {
            return reply("401 Unauthorized", "{\"error\":\"unauthorized\"}")
        }
        guard let length = Self.headerValue("Content-Length", in: head).flatMap(Int.init), length > 0 else {
            return reply("411 Length Required", "{\"error\":\"Content-Length required\"}")
        }
        guard length <= Self.maxAudioEmbedBytes else {
            return reply("413 Payload Too Large", "{\"error\":\"clip too large\"}")
        }
        let ext = Self.audioExtension(for: Self.headerValue("Content-Type", in: head))
        readBody(conn, have: firstBody, need: length) { [weak self] body in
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
            }
        }
    }

    /// Keep receiving until `need` body bytes are in (or the peer goes away → nil).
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

    /// File extension AVFoundation needs to pick the decoder for a clip.
    static func audioExtension(for contentType: String?) -> String {
        switch (contentType ?? "").lowercased().split(separator: ";").first.map(String.init) ?? "" {
        case "audio/wav", "audio/x-wav", "audio/wave": return "wav"
        case "audio/x-caf": return "caf"
        case "audio/aiff", "audio/x-aiff": return "aiff"
        case "audio/mpeg", "audio/mp3": return "mp3"
        default: return "m4a"
        }
    }

    /// Per-IP brute-force throttle (5 consecutive bad tokens → 3 s of 429s).
    private let authThrottler = AuthThrottler()

    /// True when the request may proceed: `/health` and loopback callers are
    /// exempt; otherwise a correct token is required. Mirrors the gate `route()`
    /// applies, factored so `/audio` reuses it. Feeds the throttle: failures
    /// count, a success clears the IP.
    private func isAuthorized(path: String, request: String, loopback: Bool, peerIP: String) -> Bool {
        guard let token, !path.hasPrefix("/health"), !loopback, !isTrustedPeer(peerIP) else { return true }
        guard let provided = Self.headerValue(Self.tokenHeader, in: request) else {
            authThrottler.recordFailure(peerIP)
            return false
        }
        let ok = Self.constantTimeEquals(provided, token) || isApprovedToken(provided)
        if ok { authThrottler.recordSuccess(peerIP) } else { authThrottler.recordFailure(peerIP) }
        return ok
    }

    /// Album art for an analyser-sourced library row.
    ///   GET /artwork?match_key=<key>&size=<px>
    ///
    /// Roon rows resolve artwork through the Roon Core's image API by
    /// `image_key`; rows the analyser contributed have no such key, so the cover
    /// comes out of the file (or a sidecar beside it) here. Same shape as
    /// `/audio`: the client names a track, never a path, and the path is
    /// resolved server-side from the analyser's own DB.
    private func artworkResponse(target: String, request: String, loopback: Bool, peerIP: String)
    -> (String, [String: String], Data) {
        func err(_ status: String, _ msg: String) -> (String, [String: String], Data) {
            (status, ["Content-Type": "text/plain"], Data(msg.utf8))
        }
        // Auth mirrors /audio: header OR `token` query param, because an image
        // loader (AsyncImage / SDWebImage) can't attach a custom header either.
        if let token, !loopback, !isTrustedPeer(peerIP) {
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
        // Clamped: `size` decides a decode + encode, so an unbounded value is an
        // easy way to make the server-of-record chew CPU. 1200 covers the
        // full-screen artwork view (PlayerScreen asks for 1200).
        let requested = Int(Self.queryValue("size", in: target) ?? "") ?? 300
        let maxPixel = min(max(requested, 32), 1200)
        guard let image = ArtworkProvider.artwork(matchKey: key, maxPixel: maxPixel, store: store) else {
            return err("404 Not Found", "no artwork for this track")
        }
        return ("200 OK", [
            "Content-Type": image.contentType,
            // Artwork for a given key+size only changes if the file is retagged.
            // Immutable would be a lie; a day is long enough that scrolling a
            // library doesn't re-fetch, short enough that a retag lands.
            "Cache-Control": "private, max-age=86400",
            "Access-Control-Allow-Origin": "*",
        ], image.data)
    }

    /// Stream a library track's on-disk audio for local playback on the phone.
    ///   GET /audio?match_key=<key>   (honours a `Range` header)
    /// The client only ever supplies a match key — the file path is resolved
    /// server-side from the analyser DB (paths the analyser itself walked), so
    /// there is no client-controlled path to traverse. Extension + existence
    /// checks are defence in depth.
    private func audioResponse(target: String, request: String, loopback: Bool, peerIP: String) async -> (String, [String: String], Data) {
        func err(_ status: String, _ msg: String) -> (String, [String: String], Data) {
            (status, ["Content-Type": "text/plain"], Data(msg.utf8))
        }
        // Auth: accept the shared secret in the header OR a `token` query param.
        // AVPlayer can't attach a custom header without private API, so the
        // client passes the token in the URL for this (non-secret) endpoint.
        if let token, !loopback, !isTrustedPeer(peerIP) {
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
        guard let sourcePath = store.filePath(forMatchKey: key) else {
            return err("404 Not Found", "no local file for this track")
        }
        guard AudioStreaming.isAllowedExtension((sourcePath as NSString).pathExtension) else {
            return err("415 Unsupported Media Type", "unsupported audio type")
        }
        // Optional transcode (`format=aac|opus` + `bitrate=<kbps>`) for remote/
        // cellular clients. Smart no-op: an already-lossy source at or below
        // the requested bitrate is served untouched; a failed encode falls
        // back to the original file rather than erroring the stream.
        //
        // The Content-Type comes from the codec that was actually produced, not
        // the one requested — asking for Opus on a machine without ffmpeg gets
        // AAC, and labelling those bytes `audio/ogg` would hand the client a
        // decode error that reads like a corrupt download.
        var path = sourcePath
        var ctypeOverride: String?
        if let requested = Self.queryValue("format", in: target)?.lowercased(),
           let codec = AudioTranscoder.Codec(rawValue: requested) {
            // 256 is the AAC default; Opus is transparent far lower, and a
            // client asking for Opus without naming a bitrate wants the saving.
            let kbps = Int(Self.queryValue("bitrate", in: target) ?? "")
                ?? (codec == .opus ? 128 : 256)
            if AudioTranscoder.shouldTranscode(sourcePath: sourcePath, requestedKbps: kbps),
               let result = await AudioTranscoder.shared.transcoded(
                   sourcePath: sourcePath, kbps: kbps, codec: codec) {
                path = result.url.path
                ctypeOverride = result.codec.contentType
            }
        }
        guard let size = AudioStreaming.fileSize(path: path) else {
            return err("404 Not Found", "file missing")
        }
        let ctype = ctypeOverride ?? AudioStreaming.contentType(forPath: path)
        switch AudioStreaming.parseRange(Self.headerValue("Range", in: request), fileSize: size) {
        case .unsatisfiable:
            return ("416 Range Not Satisfiable",
                    ["Content-Type": ctype, "Accept-Ranges": "bytes", "Content-Range": "bytes */\(size)"],
                    Data())
        case .full:
            guard let data = AudioStreaming.readSlice(path: path, start: 0, end: size - 1) else {
                return err("500 Internal Server Error", "read failed")
            }
            return ("200 OK", ["Content-Type": ctype, "Accept-Ranges": "bytes"], data)
        case let .partial(start, end):
            guard let data = AudioStreaming.readSlice(path: path, start: start, end: end) else {
                return err("500 Internal Server Error", "read failed")
            }
            return ("206 Partial Content",
                    ["Content-Type": ctype, "Accept-Ranges": "bytes", "Content-Range": "bytes \(start)-\(end)/\(size)"],
                    data)
        }
    }

    private func route(_ path: String, request: String, loopback: Bool, peerIP: String) -> (String, Data, String) {
        // Auth: everything but /health requires the token unless the peer is on
        // this machine. A missing or wrong token is rejected; an IP hammering
        // bad tokens gets throttled before any comparison happens.
        if token != nil, !loopback, !path.hasPrefix("/health"), authThrottler.isThrottled(peerIP) {
            return ("429 Too Many Requests", Data("{\"error\":\"too many attempts\"}".utf8), "application/json")
        }
        if !isAuthorized(path: path, request: request, loopback: loopback, peerIP: peerIP) {
            return ("401 Unauthorized", Data("{\"error\":\"unauthorized\"}".utf8), "application/json")
        }
        if path.hasPrefix("/text-embed") {
            guard let clap, clap.canEmbedText, let q = Self.queryValue("q", in: path), !q.isEmpty,
                  let vec = try? clap.textEmbedding(q) else {
                return ("404 Not Found", Data("{\"error\":\"text embedding unavailable\"}".utf8), "application/json")
            }
            let body = (try? JSONSerialization.data(withJSONObject: ["embedding": vec.map { Double($0) }])) ?? Data("{}".utf8)
            return ("200 OK", body, "application/json")
        }
        if path.hasPrefix("/embeddings") {
            return ("200 OK", cachedEmbeddings(), "application/octet-stream")
        }
        if path.hasPrefix("/features") {
            let withEmbedding = path.contains("embed=1")
            return ("200 OK", cachedFeatures(includeEmbedding: withEmbedding), "application/json")
        }
        if path.hasPrefix("/genres") {
            // The MusicBrainz genre hierarchy: [{genre, parent?, mbid?}]. Small
            // (~2000 rows), so it's served whole and rebuilt cheaply per request.
            return ("200 OK", store.taxonomyJSON(), "application/json")
        }
        if path.hasPrefix("/lyrics") {
            // The words the library already owns: a `.lrc` beside the file or an
            // embedded SYLT/USLT frame, harvested by `LyricsBackfill`. Answers
            // `null` when the track has none, which is a real answer — the app
            // falls through to LRCLIB on it.
            //
            // `matchKey` and `match_key` are both accepted: every other endpoint
            // here spells it `match_key`, and rejecting the camelCase form would
            // make this the one that behaves differently.
            guard let key = Self.queryValue("matchKey", in: path) ?? Self.queryValue("match_key", in: path),
                  !key.isEmpty else {
                return ("400 Bad Request", Data("{\"error\":\"missing matchKey\"}".utf8), "application/json")
            }
            // The stored row first (including a stored "none"), so a hit costs
            // one indexed lookup. Only an unchecked track touches the volume.
            let resolved: LyricsProvider.Resolved?
            if let stored = store.lyrics(matchKey: key) {
                resolved = stored
            } else {
                let fresh = LyricsProvider.lyrics(matchKey: key, store: store)
                try? store.setLyrics(matchKey: key, lyrics: fresh,
                                     checkedAt: ISO8601DateFormatter().string(from: Date()))
                resolved = fresh
            }
            return ("200 OK", LyricsProvider.jsonBody(resolved), "application/json")
        }
        if path.hasPrefix("/health") { return ("200 OK", Self.healthBody(tracks: store.count(), issues: AnalyzerIssues.shared.snapshot()), "application/json") }
        return ("404 Not Found", Data("not found".utf8), "text/plain")
    }

    /// `issues` holds counts per kind since launch, never paths: `/health` is public.
    static func healthBody(tracks: Int, issues: [String: Int]) -> Data {
        let list = issues.sorted { $0.key < $1.key }.map { "\"\($0.key)\":\($0.value)" }.joined(separator: ",")
        return Data("{\"status\":\"ok\",\"tracks\":\(tracks),\"issues\":{\(list)}}".utf8)
    }

    /// Read a header value (case-insensitive) from the raw request string.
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

    /// Constant-time compare — plain `==` leaks match length via timing.
    static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8), bb = Array(b.utf8)
        var diff = UInt8(ab.count == bb.count ? 0 : 1)
        for i in 0..<Swift.max(ab.count, bb.count) {
            diff |= (i < ab.count ? ab[i] : 0) ^ (i < bb.count ? bb[i] : 0)
        }
        return diff == 0
    }

    /// True when the connecting peer is on this machine (loopback) — exempt from
    /// the token check.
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

    /// Peer address as a stable throttle key ("" when unknown). The %en0-style
    /// interface scope is stripped so one host doesn't fan out over keys.
    static func endpointIP(_ endpoint: NWEndpoint) -> String {
        guard case let .hostPort(host, _) = endpoint else { return "" }
        let raw = "\(host)"
        return raw.split(separator: "%").first.map(String.init) ?? raw
    }

    /// Extract + percent-decode a query parameter from a request path.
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
