#if os(Linux)
import AudioAnalysis
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix

/// Reusable SwiftNIO HTTP/1.1 server for Linux (`LibraryShareServer` & `AnalyzerCore.HTTPServer`).
/// Supports buffered requests (up to 32 MB), open-ended chunked SSE streams, and file streaming. It keeps the same
/// limits as the macOS server (`ServerLimits`): 413 for a body that is too large, 431 for a header that is too large,
/// a time limit per request and a cap on open connections.
public final class LinuxHTTPServer: @unchecked Sendable {
    public struct Request: Sendable {
        public let method: String
        public let target: String
        public let path: String
        public let headers: [(String, String)]
        public let rawHeader: String
        public let body: Data
        public let peerIP: String
        public let isLoopback: Bool
    }

    public enum Action: Sendable {
        case response(status: String, contentType: String, headers: [String: String], body: Data, headOnly: Bool)
        case sseStream(headers: [String: String], run: @Sendable (@escaping @Sendable (Data) -> Void, @escaping @Sendable () -> Void) async -> Void)
        case fileStream(status: String, headers: [String: String], filePath: String, offset: Int64, length: Int64, headOnly: Bool)
    }

    public typealias Handler = @Sendable (Request) async -> Action

    /// What to do with a request once its head has arrived, before any of its body is kept in memory.
    public enum GateResult: Sendable {
        /// Read the body, but no more than this many bytes.
        case proceed(maxBodyBytes: Int)
        /// Answer this and read no more of the request.
        case deny(status: String, contentType: String, body: Data)
    }

    /// (method, target, raw header, peer address, peer is loopback, declared Content-Length or -1).
    public typealias Gate = @Sendable (String, String, String, String, Bool, Int) -> GateResult

    private let host: String
    private let port: UInt16
    private let maxBodyBytes: Int
    private let handler: Handler
    private let gate: Gate?
    private let group: EventLoopGroup
    private let lock = NSLock()
    private var channel: (any Channel)?

    public init(host: String = "0.0.0.0", port: UInt16, maxBodyBytes: Int = ServerLimits.maxBodyBytes,
                gate: Gate? = nil, handler: @escaping Handler) {
        self.gate = gate
        self.host = host
        self.port = port
        self.maxBodyBytes = maxBodyBytes
        self.handler = handler
        self.group = MultiThreadedEventLoopGroup(numberOfThreads: max(2, min(8, ProcessInfo.processInfo.activeProcessorCount)))
    }

    public func start() throws {
        let handler = self.handler
        let maxBody = self.maxBodyBytes
        let gate = self.gate
        let openCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 256)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                // Too many connections open at once: close this one at once, before it costs anything.
                let admitted = openCount.withLock { count -> Bool in
                    guard count < ServerLimits.maxConnections else { return false }
                    count += 1
                    return true
                }
                guard admitted else { return channel.close() }
                channel.closeFuture.whenComplete { _ in openCount.withLock { $0 -= 1 } }
                return channel.pipeline.configureHTTPServerPipeline(withErrorHandling: true).flatMap {
                    channel.pipeline.addHandler(NIOBridgeHandler(maxBodyBytes: maxBody, gate: gate, handler: handler))
                }
            }
            .childChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.maxMessagesPerRead, value: 16)

        let ch = try bootstrap.bind(host: host, port: Int(port)).wait()
        lock.withLock { channel = ch }
    }

    public func stop() {
        let ch = lock.withLock { () -> (any Channel)? in
            let c = channel
            channel = nil
            return c
        }
        try? ch?.close().wait()
        try? group.syncShutdownGracefully()
    }

    static func statusFromString(_ raw: String) -> HTTPResponseStatus {
        let code = Int(raw.split(separator: " ", maxSplits: 1).first ?? "200") ?? 200
        let reason = raw.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
        return HTTPResponseStatus(statusCode: code, reasonPhrase: reason)
    }

    static func peerInfo(from address: SocketAddress?) -> (ip: String, loopback: Bool) {
        guard let address else { return ("", false) }
        var ip = address.ipAddress ?? ""
        if ip.hasPrefix("::ffff:") { ip = String(ip.dropFirst(7)) }
        let loopback = ip == "127.0.0.1" || ip == "::1" || ip.hasPrefix("127.")
        return (ip, loopback)
    }
}

private final class NIOBridgeHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let maxBodyBytes: Int
    private let gate: LinuxHTTPServer.Gate?
    private let handler: LinuxHTTPServer.Handler
    /// The most that the request being read may bring (lower than `maxBodyBytes` for a caller without a credential).
    private var bodyLimit: Int
    private var currentHead: HTTPRequestHead?
    private var body = Data()
    /// The request that is being read was refused (413/431); whatever still arrives of it is ignored.
    private var rejected = false
    private var deadline: Scheduled<Void>?

    init(maxBodyBytes: Int, gate: LinuxHTTPServer.Gate?, handler: @escaping LinuxHTTPServer.Handler) {
        self.maxBodyBytes = maxBodyBytes
        self.bodyLimit = maxBodyBytes
        self.gate = gate
        self.handler = handler
    }

    /// Closes the connection when the current request has not fully arrived in time (slow-loris). Only the time
    /// that a request takes to arrive counts: once it is complete the handler may take as long as it needs, and an
    /// open event stream is never cut off.
    private func armDeadline(_ channel: Channel) {
        deadline?.cancel()
        deadline = channel.eventLoop.scheduleTask(in: .seconds(Int64(ServerLimits.requestTimeoutSeconds))) {
            channel.close(promise: nil)
        }
    }

    private func disarmDeadline() {
        deadline?.cancel()
        deadline = nil
    }

    func handlerAdded(context: ChannelHandlerContext) {
        armDeadline(context.channel)
    }

    func channelInactive(context: ChannelHandlerContext) {
        disarmDeadline()
        context.fireChannelInactive()
    }

    /// Answers without a handler and closes: the request is refused and the rest of it is not read.
    private func reject(_ channel: Channel, status: HTTPResponseStatus, contentType: String? = nil, answer: Data = Data()) {
        rejected = true
        currentHead = nil
        body.removeAll(keepingCapacity: false)
        disarmDeadline()
        var headers = HTTPHeaders()
        headers.replaceOrAdd(name: "Content-Length", value: String(answer.count))
        if let contentType { headers.replaceOrAdd(name: "Content-Type", value: contentType) }
        headers.replaceOrAdd(name: "Connection", value: "close")
        channel.write(HTTPServerResponsePart.head(HTTPResponseHead(version: .http1_1, status: status, headers: headers)), promise: nil)
        if !answer.isEmpty {
            var buf = channel.allocator.buffer(capacity: answer.count)
            buf.writeBytes(answer)
            channel.write(HTTPServerResponsePart.body(.byteBuffer(buf)), promise: nil)
        }
        channel.writeAndFlush(HTTPServerResponsePart.end(nil)).whenComplete { _ in channel.close(promise: nil) }
    }

    /// The request line and headers as text, the form that `LibraryShareServer.authorize` reads.
    private static func rawHeader(of head: HTTPRequestHead, method: String) -> String {
        var raw = "\(method) \(head.uri) HTTP/\(head.version.major).\(head.version.minor)\r\n"
        for h in head.headers { raw += "\(h.name): \(h.value)\r\n" }
        return raw
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let part = unwrapInboundIn(data)
        switch part {
        case .head(let head):
            rejected = false
            armDeadline(context.channel)
            var headerBytes = head.uri.utf8.count
            for h in head.headers { headerBytes += h.name.utf8.count + h.value.utf8.count + 4 }
            if headerBytes > ServerLimits.maxHeaderBytes {
                return reject(context.channel, status: .requestHeaderFieldsTooLarge)
            }
            let declared = head.headers.first(name: "Content-Length").flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if let declared, declared > maxBodyBytes {
                return reject(context.channel, status: .payloadTooLarge)
            }
            bodyLimit = maxBodyBytes
            // Who may not come in is told now, before a byte of the body is kept: 256 connections that each
            // announce 32 MB must not be able to fill the memory of a small server.
            let method = head.method.rawValue.uppercased()
            if let gate, (method != "GET" && method != "HEAD" && method != "OPTIONS") || (declared ?? 0) > 0 {
                let peer = LinuxHTTPServer.peerInfo(from: context.channel.remoteAddress)
                switch gate(method, head.uri, Self.rawHeader(of: head, method: method), peer.ip, peer.loopback, declared ?? -1) {
                case .deny(let status, let contentType, let answer):
                    return reject(context.channel, status: LinuxHTTPServer.statusFromString(status),
                                  contentType: contentType, answer: answer)
                case .proceed(let limit):
                    if let declared, declared > limit { return reject(context.channel, status: .payloadTooLarge) }
                    bodyLimit = min(limit, maxBodyBytes)
                }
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
            guard let head = currentHead else { return }
            let capturedBody = body
            currentHead = nil
            body.removeAll(keepingCapacity: false)

            let peer = LinuxHTTPServer.peerInfo(from: context.channel.remoteAddress)
            let method = head.method.rawValue.uppercased()
            let target = head.uri
            let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
            let hdrs = head.headers.map { ($0.name, $0.value) }
            let rawHeader = Self.rawHeader(of: head, method: method)
            let req = LinuxHTTPServer.Request(
                method: method, target: target, path: path,
                headers: hdrs, rawHeader: rawHeader, body: capturedBody,
                peerIP: peer.ip, isLoopback: peer.loopback
            )
            let channel = context.channel
            let h = self.handler
            let keepAlive = head.isKeepAlive

            Task {
                let action = await h(req)
                switch action {
                case .response(let status, let ctype, let extraHeaders, let respBody, let headOnly):
                    var respHeaders = HTTPHeaders()
                    let lowerCT = ctype.lowercased()
                    let compressible = lowerCT.hasPrefix("application/json")
                        || lowerCT.hasPrefix("text/")
                        || lowerCT.hasPrefix("application/javascript")
                        || lowerCT.hasPrefix("image/svg+xml")
                    let acceptsGzip = head.headers.first(name: "Accept-Encoding")?.lowercased().contains("gzip") == true
                    var outBody = respBody
                    if !headOnly, acceptsGzip, compressible, respBody.count >= 1024,
                       extraHeaders["Content-Encoding"] == nil,
                       let gz = HTTPPayload.gzip(respBody), gz.count < respBody.count {
                        outBody = gz
                        respHeaders.replaceOrAdd(name: "Content-Encoding", value: "gzip")
                        respHeaders.replaceOrAdd(name: "Vary", value: "Accept-Encoding")
                    }
                    respHeaders.replaceOrAdd(name: "Content-Type", value: ctype)
                    respHeaders.replaceOrAdd(name: "Content-Length", value: String(outBody.count))
                    respHeaders.replaceOrAdd(name: "Connection", value: keepAlive ? "keep-alive" : "close")
                    for (k, v) in extraHeaders { respHeaders.replaceOrAdd(name: k, value: v) }
                    let respHead = HTTPResponseHead(version: .http1_1, status: LinuxHTTPServer.statusFromString(status), headers: respHeaders)
                    channel.eventLoop.execute {
                        channel.write(HTTPServerResponsePart.head(respHead), promise: nil)
                        if !headOnly && !outBody.isEmpty {
                            var buf = channel.allocator.buffer(capacity: outBody.count)
                            buf.writeBytes(outBody)
                            channel.write(HTTPServerResponsePart.body(.byteBuffer(buf)), promise: nil)
                        }
                        let endPromise = channel.eventLoop.makePromise(of: Void.self)
                        endPromise.futureResult.whenComplete { _ in
                            if !keepAlive { channel.close(promise: nil) } else { self.armDeadline(channel) }
                        }
                        channel.writeAndFlush(HTTPServerResponsePart.end(nil), promise: endPromise)
                    }

                case .sseStream(let extraHeaders, let run):
                    var respHeaders = HTTPHeaders()
                    respHeaders.replaceOrAdd(name: "Content-Type", value: "text/event-stream")
                    respHeaders.replaceOrAdd(name: "Cache-Control", value: "no-cache")
                    respHeaders.replaceOrAdd(name: "X-Accel-Buffering", value: "no")
                    respHeaders.replaceOrAdd(name: "Connection", value: "close")
                    for (k, v) in extraHeaders { respHeaders.replaceOrAdd(name: k, value: v) }
                    let respHead = HTTPResponseHead(version: .http1_1, status: .ok, headers: respHeaders)
                    channel.eventLoop.execute {
                        channel.writeAndFlush(HTTPServerResponsePart.head(respHead), promise: nil)
                    }
                    let closedFlag = OSAllocatedUnfairLock<Bool>(initialState: false)
                    channel.closeFuture.whenComplete { _ in closedFlag.withLock { $0 = true } }
                    let stream = Task {
                        await run({ chunk in
                            guard !closedFlag.withLock({ $0 }) else { return }
                            channel.eventLoop.execute {
                                var buf = channel.allocator.buffer(capacity: chunk.count)
                                buf.writeBytes(chunk)
                                channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(buf)), promise: nil)
                            }
                        }, {
                            guard !closedFlag.withLock({ $0 }) else { return }
                            channel.eventLoop.execute {
                                channel.writeAndFlush(HTTPServerResponsePart.end(nil)).whenComplete { _ in
                                    channel.close(promise: nil)
                                }
                            }
                        })
                    }
                    // Without this an open-ended stream keeps its subscription and channel after the client left.
                    channel.closeFuture.whenComplete { _ in stream.cancel() }
                    await stream.value

                case .fileStream(let status, let extraHeaders, let filePath, let offset, let length, let headOnly):
                    var respHeaders = HTTPHeaders()
                    respHeaders.replaceOrAdd(name: "Content-Length", value: String(length))
                    respHeaders.replaceOrAdd(name: "Connection", value: "close")
                    for (k, v) in extraHeaders { respHeaders.replaceOrAdd(name: k, value: v) }
                    let respHead = HTTPResponseHead(version: .http1_1, status: LinuxHTTPServer.statusFromString(status), headers: respHeaders)
                    channel.eventLoop.execute {
                        channel.writeAndFlush(HTTPServerResponsePart.head(respHead), promise: nil)
                        if headOnly || length <= 0 {
                            channel.writeAndFlush(HTTPServerResponsePart.end(nil)).whenComplete { _ in
                                channel.close(promise: nil)
                            }
                            return
                        }
                    }
                    if headOnly || length <= 0 { return }
                    guard let fh = FileHandle(forReadingAtPath: filePath) else {
                        channel.eventLoop.execute { channel.close(promise: nil) }
                        return
                    }
                    defer { try? fh.close() }
                    try? fh.seek(toOffset: UInt64(max(0, offset)))
                    var remaining = length
                    while remaining > 0 && channel.isActive {
                        let want = Int(min(512 * 1024, remaining))
                        guard let chunk = try? fh.read(upToCount: want), !chunk.isEmpty else { break }
                        remaining -= Int64(chunk.count)
                        let p = channel.eventLoop.makePromise(of: Void.self)
                        channel.eventLoop.execute {
                            var buf = channel.allocator.buffer(capacity: chunk.count)
                            buf.writeBytes(chunk)
                            channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(buf)), promise: p)
                        }
                        if (try? await p.futureResult.get()) == nil { break }
                    }
                    channel.eventLoop.execute {
                        channel.writeAndFlush(HTTPServerResponsePart.end(nil)).whenComplete { _ in
                            channel.close(promise: nil)
                        }
                    }
                }
            }
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        context.close(promise: nil)
    }
}
#endif
