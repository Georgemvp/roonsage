import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Which address a caller used to reach a share server.
///
/// The servers let this Mac and the home network in without a token. A web page must not profit from that: its script
/// can point a name of its own ("evil.example") at a private address and read the answers from the victim's browser
/// (DNS rebinding). The browser then sends that public name in the `Host` header, and that is what gives it away. So
/// the exemption only holds for an address that nobody else can own; for any other name a token is needed.
///
/// A page can also send a command blindly to the real address, without reading the answer. Browsers add `Origin` to
/// such a request, with the site that the page came from.
public enum HostHeader {
    /// The check for a request: used through a local address, and not sent by a page from the internet.
    public static func isLocal(host: String?, origin: String?) -> Bool {
        guard isLocal(host) else { return false }
        guard let origin = origin?.trimmingCharacters(in: .whitespaces), !origin.isEmpty else { return true }
        // "null" (a sandboxed page) has no host and can be anybody.
        guard let site = URLComponents(string: origin)?.host else { return false }
        return isLocal(site)
    }

    private static let localSuffixes = [".local", ".localhost", ".localdomain", ".lan", ".internal", ".home.arpa", ".ts.net"]

    /// True for a loopback/private/tailnet IP address, a name without dots, and names that only exist on a local
    /// network or tailnet. Also without a `Host` header: a browser always sends one. Public IPv4/IPv6 literals return false.
    public static func isLocal(_ value: String?) -> Bool {
        guard var host = value?.trimmingCharacters(in: .whitespaces).lowercased(), !host.isEmpty else { return true }
        if host.hasPrefix("[") {
            guard let close = host.firstIndex(of: "]") else { return false }
            let ip6 = String(host[host.index(after: host.startIndex)..<close])
            return isLocalIPv6(ip6)
        }
        if let colon = host.lastIndex(of: ":") { host = String(host[..<colon]) }
        if host.hasSuffix(".") { host.removeLast() }
        if !host.contains(".") { return !host.isEmpty }
        var address = in_addr()
        if inet_pton(AF_INET, host, &address) == 1 {
            return isLocalIPv4(host)
        }
        return localSuffixes.contains { host.hasSuffix($0) }
    }

    private static func isLocalIPv4(_ ip: String) -> Bool {
        let octets = ip.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4 else { return false }
        let (a, b) = (octets[0], octets[1])
        if a == 127 || a == 10 { return true }                      // loopback, RFC1918
        if a == 172 && (16...31).contains(b) { return true }        // RFC1918
        if a == 192 && b == 168 { return true }                     // RFC1918
        if a == 169 && b == 254 { return true }                     // link-local
        if a == 100 && (64...127).contains(b) { return true }       // CGNAT / Tailscale
        return false
    }

    private static func isLocalIPv6(_ raw: String) -> Bool {
        let ip = raw.split(separator: "%", maxSplits: 1).first.map(String.init) ?? raw
        if ip == "::1" { return true }
        if ip.hasPrefix("::ffff:") {
            let v4 = String(ip.dropFirst(7))
            return isLocalIPv4(v4)
        }
        if ip.hasPrefix("fe80:") || ip.hasPrefix("fc") || ip.hasPrefix("fd") {
            return true
        }
        return false
    }
}

/// Who is really on the other end of a connection, given that a reverse proxy may sit in between.
///
/// A proxy on this Mac connects from 127.0.0.1, so "the peer is loopback" says nothing about the person behind it.
/// This is the one decision that both share servers (macOS and Linux, port 5767 and 5766) use. It is pure: the
/// caller gives the raw request header and the peer, and applies its own rules (TrustedNetwork, management routes)
/// to the answer.
public enum ClientOrigin {
    public enum Kind: Equatable, Sendable {
        /// This Mac (or container) itself: a loopback peer, a local address literal as Host, and no sign of a proxy.
        case directLoopback
        /// Tailscale Serve on this machine, for a device on the tailnet (`clientIP` is that device).
        case tailscaleServe
        /// A proxy that the owner listed in `ROONSAGE_TRUSTED_PROXIES` (`clientIP` is its client, when it said so).
        case trustedProxy
        /// A loopback peer that is not a direct caller, or a peer that forwards for somebody else and is not listed.
        /// Only a token lets it in.
        case needsToken
        /// A peer that is not loopback and shows no sign of a proxy: the ordinary LAN or tailnet device.
        case ordinary
    }

    public struct Verdict: Equatable, Sendable {
        public let kind: Kind
        /// The client behind the proxy, for `.tailscaleServe` and `.trustedProxy`. nil otherwise.
        public let clientIP: String?
    }

    /// A request carrying one of these was handled by a proxy. A client can send them too, but then it only
    /// loses the exemptions.
    public static let forwardingHeaders = [
        "x-forwarded-for", "forwarded", "x-real-ip", "x-forwarded-host", "x-forwarded-proto",
        "cf-connecting-ip", "via", "tailscale-user-login",
    ]

    /// `ROONSAGE_BEHIND_PROXY=1`: a proxy fronts this server, so a loopback peer is never trusted by itself.
    public static var behindProxyFromEnvironment: Bool {
        ProcessInfo.processInfo.environment["ROONSAGE_BEHIND_PROXY"] == "1"
    }

    /// `ROONSAGE_TRUSTED_PROXIES`: comma-separated addresses of reverse proxies that may report a client address.
    public static var trustedProxiesFromEnvironment: Set<String> {
        let raw = ProcessInfo.processInfo.environment["ROONSAGE_TRUSTED_PROXIES"] ?? ""
        return Set(raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
    }

    public static func classify(rawHeader: String, peerIP: String, peerIsLoopback: Bool,
                                trustedProxies: Set<String>,
                                behindProxy: Bool = ClientOrigin.behindProxyFromEnvironment) -> Verdict {
        let headers = parse(rawHeader)
        let forwarded = forwardingHeaders.contains { headers[$0] != nil }
        let forwardedFor = addresses(headers["x-forwarded-for"] ?? [])

        // A proxy the owner named: its client is the rightmost address that is not itself one of the owner's proxies.
        // The first entry is whatever the client wrote, so it is never used. Without any forwarding header the peer
        // is not acting as a proxy, so it is judged like every other peer below.
        if forwarded, trustedProxies.contains(peerIP) {
            let client = forwardedFor.last { !trustedProxies.contains($0) }
            return Verdict(kind: .trustedProxy, clientIP: client)
        }

        guard peerIsLoopback else {
            return Verdict(kind: forwarded ? .needsToken : .ordinary, clientIP: nil)
        }
        if behindProxy { return Verdict(kind: .needsToken, clientIP: nil) }

        let host = headers["host"]?.first
        if !forwarded, isLocalLiteral(host) { return Verdict(kind: .directLoopback, clientIP: nil) }

        // Tailscale Serve: Host is the tailnet name, Serve names the user, and the last address Serve appended is a
        // tailnet device. Funnel (public) does not send the user header; a client cannot pass a tailnet address as
        // the last entry through any proxy that appends its own peer.
        if let host, hostName(host).hasSuffix(".ts.net"),
           let login = headers["tailscale-user-login"]?.first, !login.isEmpty,
           let last = forwardedFor.last, isTailnet(last) {
            return Verdict(kind: .tailscaleServe, clientIP: last)
        }
        return Verdict(kind: .needsToken, clientIP: nil)
    }

    /// Host for a direct caller: missing, `localhost`, 127.0.0.0/8, `[::1]`, or another local address literal (the
    /// dashboard container on this Mac reaches the server by its own LAN address). Names are never accepted: a
    /// name is what a proxy or a tunnel brings along.
    static func isLocalLiteral(_ host: String?) -> Bool {
        guard let host, !host.trimmingCharacters(in: .whitespaces).isEmpty else { return true }
        let name = hostName(host)
        if name == "localhost" { return true }
        if name.hasPrefix("[") { return HostHeader.isLocal(host) }
        var v4 = in_addr()
        return inet_pton(AF_INET, name, &v4) == 1 && HostHeader.isLocal(host)
    }

    /// Lower-case host without port and trailing dot; IPv6 literals keep their brackets.
    static func hostName(_ host: String) -> String {
        var h = host.trimmingCharacters(in: .whitespaces).lowercased()
        if h.hasPrefix("[") {
            if let close = h.firstIndex(of: "]") { h = String(h[...close]) }
            return h
        }
        if let colon = h.lastIndex(of: ":") { h = String(h[..<colon]) }
        if h.hasSuffix(".") { h.removeLast() }
        return h
    }

    /// 100.64.0.0/10 or fd7a:115c:a1e0::/48, also as an IPv4-mapped address.
    public static func isTailnet(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        var v4 = in_addr()
        if inet_pton(AF_INET, s, &v4) == 1 {
            let b = withUnsafeBytes(of: &v4) { Array($0) }
            return b.count == 4 && b[0] == 100 && (64...127).contains(Int(b[1]))
        }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, s, &v6) == 1 else { return false }
        let b = withUnsafeBytes(of: &v6) { Array($0) }
        guard b.count == 16 else { return false }
        if b[0..<10].allSatisfy({ $0 == 0 }), b[10] == 0xff, b[11] == 0xff {
            return b[12] == 100 && (64...127).contains(Int(b[13]))
        }
        return b[0] == 0xfd && b[1] == 0x7a && b[2] == 0x11 && b[3] == 0x5c && b[4] == 0xa1 && b[5] == 0xe0
    }

    /// True for 127.0.0.0/8, `::1` and the IPv4-mapped form, as the servers write a peer address.
    public static func isLoopbackAddress(_ ip: String) -> Bool {
        let s = ip.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        return s == "::1" || s.hasPrefix("127.") || s.hasPrefix("::ffff:127.")
    }

    /// Header names in lower case, each with all of its values in order.
    static func parse(_ raw: String) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for line in raw.split(separator: "\r\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            out[name, default: []].append(value)
        }
        return out
    }

    /// The comma-separated addresses of every `X-Forwarded-For` line, left to right.
    static func addresses(_ lines: [String]) -> [String] {
        lines.flatMap { $0.split(separator: ",") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
