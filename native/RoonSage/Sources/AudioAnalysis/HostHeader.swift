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

    /// True for an IP address, a name without dots, and names that only exist on a local network or tailnet. Also
    /// without a `Host` header: a browser always sends one.
    public static func isLocal(_ value: String?) -> Bool {
        guard var host = value?.trimmingCharacters(in: .whitespaces).lowercased(), !host.isEmpty else { return true }
        if host.hasPrefix("[") { return host.contains("]") }   // [::1]:5767
        if let colon = host.lastIndex(of: ":") { host = String(host[..<colon]) }
        if host.hasSuffix(".") { host.removeLast() }
        if !host.contains(".") { return !host.isEmpty }
        var address = in_addr()
        if inet_pton(AF_INET, host, &address) == 1 { return true }
        return localSuffixes.contains { host.hasSuffix($0) }
    }
}
