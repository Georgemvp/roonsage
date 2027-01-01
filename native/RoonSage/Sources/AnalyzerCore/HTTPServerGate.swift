import AudioAnalysis
import Foundation

extension HTTPServer {
    /// The most a request may bring when it is not the clip upload: the small JSON bodies of the few POST routes.
    static let maxSmallBodyBytes = 64 * 1024
    static let maxAudioEmbedBytes = 10 * 1024 * 1024

    /// Decides at the head of a request, before any of its body is kept in memory, whether it may come in, and how
    /// much body it may bring. The same checks as the handler makes afterwards, so that a stranger cannot fill the
    /// memory of a small server with requests that would be refused anyway (the Linux listener reads the whole body
    /// before it runs the handler). `nil` for `denial` means: let it through.
    func bodyGate(method: String, target: String, head: String, peerIP: String, loopback: Bool)
        -> (denial: (status: String, body: Data)?, maxBodyBytes: Int) {
        let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
        let limit = path == "/audio-embed" ? Self.maxAudioEmbedBytes : Self.maxSmallBodyBytes
        guard token != nil, path != "/health" else { return (nil, limit) }
        let (exempt, key) = peerStanding(head: head, loopback: loopback, peerIP: peerIP)
        if exempt { return (nil, limit) }
        if authThrottler.isThrottled(key) {
            return (("429 Too Many Requests", Data("too many attempts; retry later".utf8)), limit)
        }
        guard let token else { return (nil, limit) }
        let provided = Self.headerValue(Self.tokenHeader, in: head)
            ?? ((path == "/audio" || path == "/artwork") ? Self.queryValue("token", in: target) : nil)
        guard let provided, Self.constantTimeEquals(provided, token) || isApprovedToken(provided) else {
            authThrottler.recordFailure(key)
            return (("401 Unauthorized", Data("{\"error\":\"unauthorized\"}".utf8)), limit)
        }
        return (nil, limit)
    }
}
