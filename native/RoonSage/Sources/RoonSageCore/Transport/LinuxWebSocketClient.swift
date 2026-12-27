#if os(Linux)
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOWebSocket

/// Minimal RFC 6455 binary WebSocket client powered by SwiftNIO for Linux.
/// Reassembles fragmented binary frames, answers ping with pong, and exposes
/// async-friendly callbacks matching `RoonTransport`'s expectations.
final class LinuxWebSocketClient: @unchecked Sendable {
    private let group: EventLoopGroup
    private let ownsGroup: Bool
    private let lock = NSLock()
    private var channel: (any Channel)?
    private var closed = false

    var onOpen: (@Sendable () -> Void)?
    var onBinary: (@Sendable (Data) -> Void)?
    var onClose: (@Sendable () -> Void)?

    init(group: EventLoopGroup? = nil) {
        if let group {
            self.group = group
            self.ownsGroup = false
        } else {
            self.group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
            self.ownsGroup = true
        }
    }

    func connect(host: String, port: UInt16, path: String = "/api") {
        let upgrader = NIOWebSocketClientUpgrader(
            requestKey: Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString(),
            maxFrameSize: 16 * 1024 * 1024,
            automaticErrorHandling: true,
            upgradePipelineHandler: { [weak self] channel, _ in
                guard let self else { return channel.eventLoop.makeSucceededVoidFuture() }
                let handler = WebSocketDataHandler(owner: self)
                return channel.pipeline.addHandler(handler).map {
                    self.setChannel(channel)
                    self.onOpen?()
                }
            }
        )

        let bootstrap = ClientBootstrap(group: group)
            .channelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .channelOption(ChannelOptions.connectTimeout, value: .seconds(15))
            .channelInitializer { [weak self] channel in
                let httpHandler = HTTPInitialRequestHandler(host: host, port: port, path: path)
                let config: NIOHTTPClientUpgradeConfiguration = (
                    upgraders: [upgrader],
                    completionHandler: { _ in
                        channel.pipeline.removeHandler(httpHandler, promise: nil)
                    }
                )
                return channel.pipeline.addHTTPClientHandlers(
                    leftOverBytesStrategy: .forwardBytes,
                    withClientUpgrade: config
                ).flatMap {
                    channel.pipeline.addHandler(httpHandler)
                }.flatMapError { [weak self] err in
                    self?.fireCloseOnce()
                    return channel.eventLoop.makeFailedFuture(err)
                }
            }

        bootstrap.connect(host: host, port: Int(port)).whenComplete { [weak self] result in
            switch result {
            case .success(let ch):
                ch.closeFuture.whenComplete { _ in
                    self?.fireCloseOnce()
                }
            case .failure:
                self?.fireCloseOnce()
            }
        }
    }

    func sendBinary(_ data: Data) async throws {
        guard let ch = getChannel() else {
            throw URLError(.notConnectedToInternet)
        }
        var buf = ch.allocator.buffer(capacity: data.count)
        buf.writeBytes(data)
        let frame = WebSocketFrame(fin: true, opcode: .binary, maskKey: WebSocketMaskingKey.random(), data: buf)
        try await ch.writeAndFlush(frame).get()
    }

    func close() {
        let ch = lock.withLock { () -> (any Channel)? in
            closed = true
            let c = channel
            channel = nil
            return c
        }
        if let ch {
            var buf = ch.allocator.buffer(capacity: 2)
            buf.write(webSocketErrorCode: .normalClosure)
            let frame = WebSocketFrame(fin: true, opcode: .connectionClose, maskKey: WebSocketMaskingKey.random(), data: buf)
            ch.writeAndFlush(frame).whenComplete { _ in
                ch.close(promise: nil)
            }
        }
        if ownsGroup {
            group.shutdownGracefully { _ in }
        }
    }

    private func setChannel(_ ch: any Channel) {
        lock.withLock { channel = ch }
    }

    private func getChannel() -> (any Channel)? {
        lock.withLock { channel }
    }

    fileprivate func fireCloseOnce() {
        let shouldFire = lock.withLock { () -> Bool in
            if closed { return false }
            closed = true
            channel = nil
            return true
        }
        if shouldFire {
            if ownsGroup {
                group.shutdownGracefully { _ in }
            }
            onClose?()
        }
    }
}

private final class HTTPInitialRequestHandler: ChannelInboundHandler, RemovableChannelHandler, @unchecked Sendable {
    typealias InboundIn = HTTPClientResponsePart
    typealias OutboundOut = HTTPClientRequestPart

    private let host: String
    private let port: UInt16
    private let path: String

    init(host: String, port: UInt16, path: String) {
        self.host = host
        self.port = port
        self.path = path
    }

    func channelActive(context: ChannelHandlerContext) {
        var headers = HTTPHeaders()
        headers.add(name: "Host", value: "\(host):\(port)")
        headers.add(name: "Content-Length", value: "0")
        let head = HTTPRequestHead(version: .http1_1, method: .GET, uri: path, headers: headers)
        context.write(wrapOutboundOut(.head(head)), promise: nil)
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        context.close(promise: nil)
    }
}

private final class WebSocketDataHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = WebSocketFrame
    typealias OutboundOut = WebSocketFrame

    private weak var owner: LinuxWebSocketClient?
    private var fragmentBuffer = Data()
    private var expectingContinuation = false

    init(owner: LinuxWebSocketClient) {
        self.owner = owner
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let frame = unwrapInboundIn(data)
        switch frame.opcode {
        case .binary:
            var payload = frame.unmaskedData
            let bytes = payload.readBytes(length: payload.readableBytes) ?? []
            if frame.fin {
                owner?.onBinary?(Data(bytes))
                fragmentBuffer.removeAll(keepingCapacity: false)
                expectingContinuation = false
            } else {
                fragmentBuffer = Data(bytes)
                expectingContinuation = true
            }
        case .continuation:
            guard expectingContinuation else { return }
            var payload = frame.unmaskedData
            let bytes = payload.readBytes(length: payload.readableBytes) ?? []
            fragmentBuffer.append(contentsOf: bytes)
            if frame.fin {
                let complete = fragmentBuffer
                fragmentBuffer.removeAll(keepingCapacity: false)
                expectingContinuation = false
                owner?.onBinary?(complete)
            }
        case .ping:
            let pong = WebSocketFrame(fin: true, opcode: .pong, maskKey: WebSocketMaskingKey.random(), data: frame.unmaskedData)
            context.writeAndFlush(wrapOutboundOut(pong), promise: nil)
        case .connectionClose:
            context.close(promise: nil)
            owner?.fireCloseOnce()
        default:
            break
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        owner?.fireCloseOnce()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        context.close(promise: nil)
        owner?.fireCloseOnce()
    }
}
#endif
