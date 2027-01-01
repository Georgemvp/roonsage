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
        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 128)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                channel.pipeline.configureHTTPServerPipeline(withErrorHandling: true).flatMap {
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
        let exempt = (loopback || isTrustedPeer(peerIP))
            && HostHeader.isLocal(host: Self.headerValue("Host", in: head), origin: Self.headerValue("Origin", in: head))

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

    init(server: HTTPServer) { self.server = server }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let head):
            currentHead = head
            body.removeAll(keepingCapacity: false)
        case .body(var buf):
            if let bytes = buf.readBytes(length: buf.readableBytes), body.count + bytes.count <= 32 * 1024 * 1024 {
                body.append(contentsOf: bytes)
            }
        case .end:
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
                        if !keepAlive { channel.close(promise: nil) }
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
