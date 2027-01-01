#if os(Linux)
import AudioAnalysis
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix

/// Reusable SwiftNIO HTTP/1.1 server for Linux (`LibraryShareServer` & `AnalyzerCore.HTTPServer`).
/// Supports buffered requests (up to 32 MB), open-ended chunked SSE streams, and file streaming.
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

    private let host: String
    private let port: UInt16
    private let maxBodyBytes: Int
    private let handler: Handler
    private let group: EventLoopGroup
    private let lock = NSLock()
    private var channel: (any Channel)?

    public init(host: String = "0.0.0.0", port: UInt16, maxBodyBytes: Int = 32 * 1024 * 1024, handler: @escaping Handler) {
        self.host = host
        self.port = port
        self.maxBodyBytes = maxBodyBytes
        self.handler = handler
        self.group = MultiThreadedEventLoopGroup(numberOfThreads: max(2, min(8, ProcessInfo.processInfo.activeProcessorCount)))
    }

    public func start() throws {
        let handler = self.handler
        let maxBody = self.maxBodyBytes
        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 256)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                channel.pipeline.configureHTTPServerPipeline(withErrorHandling: true).flatMap {
                    channel.pipeline.addHandler(NIOBridgeHandler(maxBodyBytes: maxBody, handler: handler))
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
    private let handler: LinuxHTTPServer.Handler
    private var currentHead: HTTPRequestHead?
    private var body = Data()

    init(maxBodyBytes: Int, handler: @escaping LinuxHTTPServer.Handler) {
        self.maxBodyBytes = maxBodyBytes
        self.handler = handler
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let part = unwrapInboundIn(data)
        switch part {
        case .head(let head):
            currentHead = head
            body.removeAll(keepingCapacity: false)
        case .body(var buf):
            if let bytes = buf.readBytes(length: buf.readableBytes) {
                if body.count + bytes.count <= maxBodyBytes {
                    body.append(contentsOf: bytes)
                }
            }
        case .end:
            guard let head = currentHead else { return }
            let capturedBody = body
            currentHead = nil
            body.removeAll(keepingCapacity: false)

            let peer = LinuxHTTPServer.peerInfo(from: context.channel.remoteAddress)
            let method = head.method.rawValue.uppercased()
            let target = head.uri
            let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
            let hdrs = head.headers.map { ($0.name, $0.value) }
            var rawHeader = "\(method) \(target) HTTP/\(head.version.major).\(head.version.minor)\r\n"
            for (k, v) in hdrs { rawHeader += "\(k): \(v)\r\n" }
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
                            if !keepAlive { channel.close(promise: nil) }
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
