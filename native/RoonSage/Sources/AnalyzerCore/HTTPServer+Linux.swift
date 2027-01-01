#if os(Linux)
import AudioAnalysis
import CLAPEngine
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix

extension HTTPServer {
    func startLinuxNIO() throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: max(2, min(4, ProcessInfo.processInfo.activeProcessorCount)))
        let server = self
        let openCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 128)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                // Too many connections open at once: close this one at once, so a flood of connections cannot use up the file descriptors.
                let admitted = openCount.withLock { count -> Bool in
                    guard count < ServerLimits.maxConnections else { return false }
                    count += 1
                    return true
                }
                guard admitted else { return channel.close() }
                channel.closeFuture.whenComplete { _ in openCount.withLock { $0 -= 1 } }
                return channel.pipeline.configureHTTPServerPipeline(withErrorHandling: true).flatMap {
                    channel.pipeline.addHandler(AnalyzerNIOHandler(server: server))
                }
            }
            .childChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
        let ch = try bootstrap.bind(host: "0.0.0.0", port: Int(port)).wait()
        self.nioGroup = group
        self.nioChannel = ch
    }

    func handleLinuxRequest(method: String, target: String, head: String, body: Data, peerIP: String, loopback: Bool) async -> (String, [String: String], Data, Bool) {
        let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
        let headOnly = method == "HEAD"
        let startedAt = ContinuousClock.now
        let (exempt, peerIP) = peerStanding(head: head, loopback: loopback, peerIP: peerIP)

        func record(_ status: String) {
            let d = startedAt.duration(to: .now)
            let ms = Double(d.components.seconds) * 1_000.0 + Double(d.components.attoseconds) / 1e15
            let code = status.split(separator: " ", maxSplits: 1).first.flatMap { Int($0) } ?? 0
            AnalyzerDiagnostics.shared.recordDuration(category: "http", operation: path, durationMs: ms, isError: code >= 500)
        }

        func withSecHeaders(_ hdrs: [String: String]) -> [String: String] {
            var out: [String: String] = [
                "X-Content-Type-Options": "nosniff",
                "X-Frame-Options": "DENY",
                "Referrer-Policy": "no-referrer",
                "Cross-Origin-Resource-Policy": "same-origin",
            ]
            for (k, v) in hdrs { out[k] = v }
            return out
        }

        if path == "/health", method == "GET" || method == "HEAD" {
            let data = Self.healthBody(
                tracks: store.fastCount(),
                issues: AnalyzerIssues.shared.snapshot(),
                clapReady: clap != nil,
                alerts: AnalyzerDiagnostics.shared.activeAlertCount()
            )
            record("200 OK")
            return ("200 OK", withSecHeaders(["Content-Type": "application/json", "Cache-Control": "no-store"]), data, headOnly)
        }

        if !exempt {
            if authThrottler.isThrottled(peerIP) {
                record("429 Too Many Requests")
                return ("429 Too Many Requests", withSecHeaders(["Content-Type": "text/plain"]), Data("too many attempts; retry later".utf8), headOnly)
            }
            let provided = Self.headerValue(Self.tokenHeader, in: head)
                ?? ((path == "/audio" || path == "/artwork") ? Self.queryValue("token", in: target) : nil)
            if let token {
                guard let provided, Self.constantTimeEquals(provided, token) || isApprovedToken(provided) else {
                    authThrottler.recordFailure(peerIP)
                    record("401 Unauthorized")
                    return ("401 Unauthorized", withSecHeaders(["Content-Type": "application/json"]), Data("{\"error\":\"unauthorized\"}".utf8), headOnly)
                }
                authThrottler.recordSuccess(peerIP)
            }
        }

        if method == "POST", path == "/audio-embed" {
            guard let clap else {
                record("404 Not Found")
                return ("404 Not Found", ["Content-Type": "application/json"], Data("{\"error\":\"CLAP unavailable\"}".utf8), false)
            }
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("rs-embed-\(UUID().uuidString).audio")
            defer { try? FileManager.default.removeItem(at: tmp) }
            do {
                try body.write(to: tmp, options: .atomic)
                let vec = try clap.embed(url: tmp)
                let json = (try? JSONSerialization.data(withJSONObject: ["embedding": vec.map { Double($0) }])) ?? Data("{}".utf8)
                record("200 OK")
                return ("200 OK", ["Content-Type": "application/json"], json, false)
            } catch {
                record("500 Internal Server Error")
                return ("500 Internal Server Error", ["Content-Type": "application/json"], Data("{\"error\":\"embed failed\"}".utf8), false)
            }
        }

        guard method == "GET" || method == "HEAD" else {
            record("405 Method Not Allowed")
            return ("405 Method Not Allowed", ["Content-Type": "text/plain"], Data("method not allowed".utf8), headOnly)
        }

        switch path {
        case "/diagnostics":
            let pretty = Self.queryValue("pretty", in: target) != "0"
            record("200 OK")
            return ("200 OK", ["Content-Type": "application/json", "Cache-Control": "no-store"], AnalyzerDiagnostics.shared.exportJSON(pretty: pretty), headOnly)
        case "/features":
            let sig = store.contentSignature()
            guard sig != FeatureStore.unreadableSignature else {
                record("503 Service Unavailable")
                return ("503 Service Unavailable", ["Content-Type": "application/json"], Data("{\"error\":\"database not readable\"}".utf8), headOnly)
            }
            let etag = "\"\(sig)\""
            let since = Self.queryValue("since", in: target).flatMap { $0.isEmpty ? nil : $0 }
            if since == nil, Self.matchesETag(Self.headerValue("If-None-Match", in: head), current: etag) {
                record("304 Not Modified")
                return ("304 Not Modified", ["ETag": etag, "Cache-Control": "no-cache"], Data(), true)
            }
            let withEmbed = Self.queryValue("embed", in: target) == "1"
            let data = store.exportJSON(includeEmbedding: withEmbed, since: since)
            var hdrs = ["Content-Type": "application/json", "X-RoonSage-Signature": sig, "Cache-Control": "no-cache"]
            if since == nil { hdrs["ETag"] = etag }
            record("200 OK")
            return ("200 OK", hdrs, data, headOnly)
        case "/embeddings":
            let sig = store.contentSignature()
            let etag = "\"\(sig)\""
            let since = Self.queryValue("since", in: target).flatMap { $0.isEmpty ? nil : $0 }
            if since == nil, Self.matchesETag(Self.headerValue("If-None-Match", in: head), current: etag) {
                record("304 Not Modified")
                return ("304 Not Modified", ["ETag": etag, "Cache-Control": "no-cache"], Data(), true)
            }
            let data = store.embeddingsBlob(since: since)
            var hdrs = ["Content-Type": "application/octet-stream", "X-RoonSage-Signature": sig, "Cache-Control": "no-cache"]
            if since == nil { hdrs["ETag"] = etag }
            record("200 OK")
            return ("200 OK", hdrs, data, headOnly)
        case "/text-embed":
            guard let clap, clap.canEmbedText, let q = Self.queryValue("q", in: target), !q.isEmpty,
                  let vec = try? clap.textEmbedding(q) else {
                record("404 Not Found")
                return ("404 Not Found", ["Content-Type": "application/json"], Data("{\"error\":\"text embedding unavailable\"}".utf8), headOnly)
            }
            let data = (try? JSONSerialization.data(withJSONObject: ["embedding": vec.map { Double($0) }])) ?? Data("{}".utf8)
            record("200 OK")
            return ("200 OK", ["Content-Type": "application/json"], data, headOnly)
        case "/genres":
            record("200 OK")
            return ("200 OK", ["Content-Type": "application/json"], store.taxonomyJSON(), headOnly)
        case "/artwork":
            guard let key = Self.queryValue("matchKey", in: target) ?? Self.queryValue("match_key", in: target), !key.isEmpty else {
                record("400 Bad Request")
                return ("400 Bad Request", ["Content-Type": "application/json"], Data("{\"error\":\"missing matchKey\"}".utf8), headOnly)
            }
            let rawSize = Int(Self.queryValue("size", in: target) ?? "") ?? 512
            let size = max(32, min(1200, rawSize))
            guard let img = ArtworkProvider.artwork(matchKey: key, maxPixel: size, store: store) else {
                record("404 Not Found")
                return ("404 Not Found", ["Content-Type": "application/json"], Data("{\"error\":\"no artwork\"}".utf8), headOnly)
            }
            record("200 OK")
            return ("200 OK", ["Content-Type": img.contentType, "Cache-Control": "private, max-age=604800"], img.data, headOnly)
        case "/lyrics":
            guard let key = Self.queryValue("matchKey", in: target) ?? Self.queryValue("match_key", in: target), !key.isEmpty else {
                record("400 Bad Request")
                return ("400 Bad Request", ["Content-Type": "application/json"], Data("{\"error\":\"missing matchKey\"}".utf8), headOnly)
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
            record("200 OK")
            return ("200 OK", ["Content-Type": "application/json"], LyricsProvider.jsonBody(resolved), headOnly)
        default:
            record("404 Not Found")
            return ("404 Not Found", ["Content-Type": "text/plain"], Data("not found".utf8), headOnly)
        }
    }
}

private final class AnalyzerNIOHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private weak var server: HTTPServer?
    private var currentHead: HTTPRequestHead?
    private var body = Data()
    /// The request that is being read was refused (413/431); whatever still arrives of it is ignored.
    private var rejected = false
    private var bodyLimit = ServerLimits.maxBodyBytes
    private var deadline: Scheduled<Void>?

    init(server: HTTPServer) { self.server = server }

    /// Closes the connection when a request has not fully arrived in time: `idleTimeoutSeconds` to start one,
    /// `requestTimeoutSeconds` to finish it. Once it is complete the handler may take as long as it needs.
    private func armDeadline(_ channel: Channel, seconds: TimeInterval) {
        deadline?.cancel()
        deadline = channel.eventLoop.scheduleTask(in: .seconds(Int64(seconds))) {
            channel.close(promise: nil)
        }
    }

    private func disarmDeadline() {
        deadline?.cancel()
        deadline = nil
    }

    func handlerAdded(context: ChannelHandlerContext) {
        armDeadline(context.channel, seconds: HTTPServer.idleTimeoutSeconds)
    }

    func channelInactive(context: ChannelHandlerContext) {
        disarmDeadline()
        context.fireChannelInactive()
    }

    /// Answers without a handler and closes: the request is refused and the rest of it is not read.
    private func reject(_ channel: Channel, status: HTTPResponseStatus, answer: Data = Data()) {
        rejected = true
        currentHead = nil
        body.removeAll(keepingCapacity: false)
        disarmDeadline()
        var headers = HTTPHeaders()
        headers.replaceOrAdd(name: "Content-Length", value: String(answer.count))
        headers.replaceOrAdd(name: "Connection", value: "close")
        channel.write(HTTPServerResponsePart.head(HTTPResponseHead(version: .http1_1, status: status, headers: headers)), promise: nil)
        if !answer.isEmpty {
            var buf = channel.allocator.buffer(capacity: answer.count)
            buf.writeBytes(answer)
            channel.write(HTTPServerResponsePart.body(.byteBuffer(buf)), promise: nil)
        }
        channel.writeAndFlush(HTTPServerResponsePart.end(nil)).whenComplete { _ in channel.close(promise: nil) }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let head):
            rejected = false
            armDeadline(context.channel, seconds: ServerLimits.requestTimeoutSeconds)
            var headerBytes = head.uri.utf8.count
            for h in head.headers { headerBytes += h.name.utf8.count + h.value.utf8.count + 4 }
            if headerBytes > ServerLimits.maxHeaderBytes {
                return reject(context.channel, status: .requestHeaderFieldsTooLarge)
            }
            let declared = head.headers.first(name: "Content-Length").flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if let declared, declared > ServerLimits.maxBodyBytes {
                return reject(context.channel, status: .payloadTooLarge)
            }
            bodyLimit = ServerLimits.maxBodyBytes
            // Who may not come in is told now, before a byte of the body is kept in memory.
            let verb = head.method.rawValue.uppercased()
            if let server, (verb != "GET" && verb != "HEAD") || (declared ?? 0) > 0 {
                var ip = context.channel.remoteAddress?.ipAddress ?? ""
                if ip.hasPrefix("::ffff:") { ip = String(ip.dropFirst(7)) }
                var raw = "\(verb) \(head.uri) HTTP/\(head.version.major).\(head.version.minor)\r\n"
                for h in head.headers { raw += "\(h.name): \(h.value)\r\n" }
                let loopback = ip == "127.0.0.1" || ip == "::1" || ip.hasPrefix("127.")
                let verdict = server.bodyGate(method: verb, target: head.uri, head: raw, peerIP: ip, loopback: loopback)
                if let denial = verdict.denial {
                    return reject(context.channel, status: HTTPResponseStatus(
                        statusCode: Int(denial.status.split(separator: " ").first ?? "401") ?? 401), answer: denial.body)
                }
                if let declared, declared > verdict.maxBodyBytes { return reject(context.channel, status: .payloadTooLarge) }
                bodyLimit = verdict.maxBodyBytes
            }
            currentHead = head
            body.removeAll(keepingCapacity: false)
        case .body(var buf):
            guard !rejected else { return }
            if let bytes = buf.readBytes(length: buf.readableBytes) {
                // A body that is cut off would be handled as if it were complete: refuse it instead.
                if body.count + bytes.count > bodyLimit {
                    return reject(context.channel, status: .payloadTooLarge)
                }
                body.append(contentsOf: bytes)
            }
        case .end:
            guard !rejected else { return }
            disarmDeadline()
            guard let head = currentHead, let server else { return }
            let captured = body
            currentHead = nil
            body.removeAll(keepingCapacity: false)
            let method = head.method.rawValue.uppercased()
            let target = head.uri
            var rawHeader = "\(method) \(target) HTTP/\(head.version.major).\(head.version.minor)\r\n"
            for h in head.headers { rawHeader += "\(h.name): \(h.value)\r\n" }
            var ip = context.channel.remoteAddress?.ipAddress ?? ""
            if ip.hasPrefix("::ffff:") { ip = String(ip.dropFirst(7)) }
            let loopback = ip == "127.0.0.1" || ip == "::1" || ip.hasPrefix("127.")
            let channel = context.channel
            let keepAlive = head.isKeepAlive

            Task {
                let (status, hdrs, respBody, headOnly) = await server.handleLinuxRequest(
                    method: method, target: target, head: rawHeader, body: captured, peerIP: ip, loopback: loopback
                )
                let code = Int(status.split(separator: " ", maxSplits: 1).first ?? "200") ?? 200
                let reason = status.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
                var outHeaders = HTTPHeaders()
                outHeaders.replaceOrAdd(name: "X-Content-Type-Options", value: "nosniff")
                outHeaders.replaceOrAdd(name: "X-Frame-Options", value: "DENY")
                outHeaders.replaceOrAdd(name: "Referrer-Policy", value: "no-referrer")
                outHeaders.replaceOrAdd(name: "Cross-Origin-Resource-Policy", value: "same-origin")
                for (k, v) in hdrs { outHeaders.replaceOrAdd(name: k, value: v) }
                outHeaders.replaceOrAdd(name: "Content-Length", value: String(respBody.count))
                outHeaders.replaceOrAdd(name: "Connection", value: keepAlive ? "keep-alive" : "close")
                let respHead = HTTPResponseHead(version: .http1_1, status: HTTPResponseStatus(statusCode: code, reasonPhrase: reason), headers: outHeaders)
                channel.eventLoop.execute {
                    channel.write(HTTPServerResponsePart.head(respHead), promise: nil)
                    if !headOnly && !respBody.isEmpty {
                        var buf = channel.allocator.buffer(capacity: respBody.count)
                        buf.writeBytes(respBody)
                        channel.write(HTTPServerResponsePart.body(.byteBuffer(buf)), promise: nil)
                    }
                    let p = channel.eventLoop.makePromise(of: Void.self)
                    p.futureResult.whenComplete { _ in
                        if !keepAlive { channel.close(promise: nil) } else { self.armDeadline(channel, seconds: HTTPServer.idleTimeoutSeconds) }
                    }
                    channel.writeAndFlush(HTTPServerResponsePart.end(nil), promise: p)
                }
            }
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        context.close(promise: nil)
    }
}
#endif
