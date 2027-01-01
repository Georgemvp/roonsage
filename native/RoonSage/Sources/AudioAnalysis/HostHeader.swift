import Foundation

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
