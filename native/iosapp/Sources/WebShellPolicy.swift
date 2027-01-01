import Foundation

/// The rules of the web-app shell, without any UIKit or WebKit so they can be tested on their own
/// (`native/scripts/check-shell-policy.sh` compiles this file with a small test and runs it).
///
/// - Only the saved server addresses may load in the WebView or talk to the native bridge.
/// - Plain http is for private, Tailscale and `.local` hosts; every other host needs https.
///   (iOS App Transport Security already exempts IP addresses and `.local`; this keeps the same
///   rule in one place for both platforms.)
enum WebShellPolicy {

    // MARK: Addresses

    /// `http(s)://host:port` with the port always written out, in lower case; nil for anything else.
    static func origin(of url: URL?) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(host):\(port)"
    }

    static func sameOrigin(_ a: URL?, _ b: URL?) -> Bool {
        guard let first = origin(of: a) else { return false }
        return first == origin(of: b)
    }

    /// For a `WKSecurityOrigin`, which comes as three parts. Port 0 means the default port.
    static func isAllowed(scheme: String, host: String, port: Int, allowed: [URL]) -> Bool {
        let s = scheme.lowercased()
        guard s == "http" || s == "https", !host.isEmpty else { return false }
        let p = port > 0 ? port : (s == "https" ? 443 : 80)
        let candidate = "\(s)://\(host.lowercased()):\(p)"
        return allowed.contains { origin(of: $0) == candidate }
    }

    /// A page address the shell may load. `blob:` addresses (downloads the page makes itself) count by the address inside.
    static func isAllowed(_ url: URL?, allowed: [URL]) -> Bool {
        guard let url else { return false }
        if url.scheme?.lowercased() == "blob" {
            let inner = url.absoluteString.dropFirst("blob:".count)
            return isAllowed(URL(string: String(inner)), allowed: allowed)
        }
        guard let candidate = origin(of: url) else { return false }
        return allowed.contains { origin(of: $0) == candidate }
    }

    /// `about:blank` and `about:srcdoc` frames are empty pages of the page itself.
    static func isBlankPage(_ url: URL?) -> Bool {
        url?.scheme?.lowercased() == "about"
    }

    /// Turns what a person typed into a server address: adds `http://`, drops any path, needs a host.
    static func normalizeServer(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        let hasWebScheme = lower.hasPrefix("http://") || lower.hasPrefix("https://")
        // Another scheme (ftp://, javascript:) is not a server address; without this "ftp://host" would become "http://ftp".
        if !hasWebScheme && (lower.contains("://") || lower.hasPrefix("javascript:")) { return nil }
        let withScheme = hasWebScheme ? trimmed : "http://\(trimmed)"
        guard let parsed = URL(string: withScheme), let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = parsed.host, !host.isEmpty else { return nil }
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = host
        parts.port = parsed.port
        return parts.url
    }

    /// The link the server prints and shows as a QR code: `http://<address>:5767/#pair=<ticket>`. A camera opens it in the
    /// browser, so the picker accepts it pasted: the address is saved and the page loads with the ticket after `#`,
    /// which the server never sees. Nil when the text is not such a link.
    static func pairLink(_ raw: String) -> (server: URL, ticket: String)? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let marker = text.range(of: "#pair="), marker.lowerBound > text.startIndex else { return nil }
        let ticket = String(text[marker.upperBound...])
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.~-")
        guard (4...256).contains(ticket.count),
              ticket.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              let server = normalizeServer(String(text[..<marker.lowerBound])) else { return nil }
        return (server, ticket)
    }

    /// https anywhere; http only for hosts that cannot be on the public internet.
    static func isAcceptableServer(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(), let host = url.host else { return false }
        if scheme == "https" { return true }
        return scheme == "http" && isPrivateHost(host)
    }

    static func isPrivateHost(_ rawHost: String) -> Bool {
        let host = rawHost.lowercased()
        if host.isEmpty { return false }
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".ts.net") { return true }
        if let v4 = ipv4(host) {
            let a = v4[0], b = v4[1]
            return a == 10 || a == 127 || (a == 192 && b == 168) || (a == 172 && (16...31).contains(b))
                || (a == 169 && b == 254) || (a == 100 && (64...127).contains(b))
        }
        if host.contains(":") {
            let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            if bare == "::1" { return true }
            let first = bare.split(separator: ":", omittingEmptySubsequences: false).first.map(String.init) ?? ""
            return first.hasPrefix("fc") || first.hasPrefix("fd")
                || first.hasPrefix("fe8") || first.hasPrefix("fe9") || first.hasPrefix("fea") || first.hasPrefix("feb")
        }
        return false
    }

    private static func ipv4(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var out: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let n = Int(part), n <= 255 else { return nil }
            out.append(n)
        }
        return out
    }

    /// `http://host:port` for a host and port found with Bonjour. An IPv6 zone (`%en0`) is dropped, IPv6 gets brackets.
    static func bonjourOrigin(host: String, port: Int) -> String? {
        let bare = host.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let trimmed = bare.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let shown = trimmed.contains(":") ? "[\(trimmed)]" : trimmed
        let realPort = (1...65535).contains(port) ? port : 5767
        return "http://\(shown):\(realPort)"
    }

    // MARK: Text for JavaScript

    /// A value as a JavaScript string literal, with every quote, backslash and newline escaped.
    static func jsStringLiteral(_ text: String) -> String {
        guard let data = try? JSONEncoder().encode(text), let literal = String(data: data, encoding: .utf8) else { return "\"\"" }
        // A line separator inside a string literal is fine in current JavaScript, but a closing script tag is not; keep both out.
        return literal.replacingOccurrences(of: "</", with: "<\\/")
    }

    /// A list of `[String: String]` as JSON text, which is also a valid JavaScript value.
    static func jsonLiteral(_ rows: [[String: String]]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "[]" }
        return text
    }
}
