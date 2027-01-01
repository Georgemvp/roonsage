import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Outbound URL validation (SSRF defense) and user-supplied directory containment checks.
public enum URLSafety {
    private static let blockedMetadataHosts: Set<String> = [
        "metadata.google.internal",
        "metadata.goog",
        "metadata",
        "169.254.169.254",
        "169.254.170.2",
        "fd00:ec2::254",
    ]

    private static let blockedSystemRoots: [String] = [
        "/etc",
        "/private/etc",
        "/System",
        "/usr",
        "/bin",
        "/sbin",
        "/var/root",
        "/proc",
        "/sys",
        "/dev",
    ]

    /// Validates an outbound HTTP(S) URL against unsafe schemes, cloud-metadata endpoints,
    /// link-local/unspecified addresses, and optionally loopback/RFC1918/CGNAT/ULA hosts.
    public static func validateOutboundURL(_ raw: String, allowPrivateLAN: Bool = false) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let rawHost = comps.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !rawHost.isEmpty,
              let url = comps.url else {
            return nil
        }

        let host = stripBrackets(rawHost).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !host.isEmpty else { return nil }
        if blockedMetadataHosts.contains(host) { return nil }

        // Block IPv4/IPv6 cloud metadata, link-local, and unspecified addresses unconditionally.
        let ip = host.split(separator: "%", maxSplits: 1).first.map(String.init) ?? host
        if let v4 = parseIPv4(ip) {
            if isAlwaysBlockedIPv4(v4) { return nil }
            if !allowPrivateLAN && isPrivateIPv4(v4) { return nil }
            return url
        }
        if ip.contains(":") {
            // Parsed, not compared as text: `::ffff:a9fe:a9fe`, `0:0:0:0:0:ffff:169.254.169.254` and `fe80:0::1` are
            // the same addresses as their short forms.
            var v6 = in6_addr()
            guard inet_pton(AF_INET6, ip, &v6) == 1 else { return nil }
            let b = withUnsafeBytes(of: &v6) { Array($0) }
            guard b.count == 16 else { return nil }
            let zeroPrefix = b[0..<10].allSatisfy { $0 == 0 }
            // IPv4 inside IPv6: mapped (::ffff:a.b.c.d), compatible (::a.b.c.d) and NAT64 (64:ff9b::a.b.c.d).
            let embedsV4 = (zeroPrefix && b[10] == 0xff && b[11] == 0xff)
                || (b[0..<12].allSatisfy { $0 == 0 } && b[12..<16].contains { $0 != 0 } && !(b[12...14].allSatisfy { $0 == 0 } && b[15] == 1))
                || (b[0] == 0x00 && b[1] == 0x64 && b[2] == 0xff && b[3] == 0x9b && b[4..<12].allSatisfy { $0 == 0 })
            if embedsV4 {
                let v4 = b[12..<16].map { Int($0) }
                if isAlwaysBlockedIPv4(v4) { return nil }
                if !allowPrivateLAN && isPrivateIPv4(v4) { return nil }
                return url
            }
            if b.allSatisfy({ $0 == 0 }) { return nil }                                  // ::
            if b[0] == 0xfe && (b[1] & 0xc0) == 0x80 { return nil }                       // fe80::/10 link-local
            if b[0] == 0xfd && b[1] == 0x00 && b[2] == 0x0e && b[3] == 0xc2 { return nil } // fd00:ec2::/32 AWS metadata
            let isLoopback = b[0..<15].allSatisfy { $0 == 0 } && b[15] == 1
            if !allowPrivateLAN && (isLoopback || (b[0] & 0xfe) == 0xfc) { return nil }   // ::1 and fc00::/7
            return url
        }

        if !allowPrivateLAN {
            if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host.hasSuffix(".internal") {
                return nil
            }
        }
        return url
    }

    /// Validates a user-configured directory path (empty string clears the setting).
    /// Rejects NUL/control bytes, relative traversal (`..`), non-absolute paths, and system roots.
    public static func validateUserDirectoryPath(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        guard trimmed.hasPrefix("/") else { return nil }
        if trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || $0.value == 0 }) {
            return nil
        }
        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if segments.contains("..") { return nil }

        let standardized = URL(fileURLWithPath: trimmed).standardizedFileURL.path
        for root in blockedSystemRoots {
            if standardized == root || standardized.hasPrefix(root + "/") {
                return nil
            }
        }
        return standardized
    }

    private static func stripBrackets(_ host: String) -> String {
        if host.hasPrefix("["), host.hasSuffix("]") {
            return String(host.dropFirst().dropLast())
        }
        return host
    }

    /// Any form that the system resolver reads as an IPv4 address: dotted, but also a single decimal (2852039166),
    /// hex (0xa9fea9fe), octal (0251.0376.0251.0376) or short (127.1) number. `inet_pton` only knows the dotted form,
    /// so the others passed as host names. Not an address: nil.
    private static func parseIPv4(_ s: String) -> [Int]? {
        guard !s.isEmpty, s.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == "." || $0 == "x" || $0 == "X") }) else { return nil }
        var addr = in_addr()
        guard inet_aton(s, &addr) == 1 else { return nil }
        let value = UInt32(bigEndian: addr.s_addr)
        return [Int(value >> 24), Int((value >> 16) & 0xff), Int((value >> 8) & 0xff), Int(value & 0xff)]
    }

    private static func isAlwaysBlockedIPv4(_ o: [Int]) -> Bool {
        if o[0] == 0 { return true }                       // 0.0.0.0/8 unspecified
        if o[0] == 169 && o[1] == 254 { return true }      // 169.254.0.0/16 link-local & cloud metadata
        return false
    }

    private static func isPrivateIPv4(_ o: [Int]) -> Bool {
        if o[0] == 127 || o[0] == 10 { return true }
        if o[0] == 172 && (16...31).contains(o[1]) { return true }
        if o[0] == 192 && o[1] == 168 { return true }
        if o[0] == 100 && (64...127).contains(o[1]) { return true }
        return false
    }
}

/// The one redactor for text that leaves the machine (bug reports, diagnostics bundles, the web page's own text).
/// It errs on the side of hiding too much: a report that says `<secret>` still helps, one with a key does harm.
public enum ShareRedactor {
    /// Applied in this order: a longer, more specific form first, so that a later rule does not cut it in two.
    private static let rules: [(pattern: String, template: String)] = [
        // Who and where you are
        (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}"#, "<email>"),
        (#"/Users/[^/\s:,\)\"']+"#, "/Users/<user>"),
        (#"/Volumes/[^/\s:,\)\"']+"#, "/Volumes/<vol>"),
        (#"/home/[^/\s:,\)\"']+"#, "/home/<user>"),
        (#"(?i)\b[a-z]:\\Users\\[^\\\s:,\)\"']+"#, "C:\\Users\\<user>"),
        (#"(?<![\w.])/(mnt|data|music)(?:/[^\s:,\)\"']*)?"#, "/$1/<path>"),
        (#"(?i)\b[a-z0-9-]+(?:\.[a-z0-9-]+)*\.ts\.net\b"#, "<tailnet-host>"),
        (#"(?i)\b[a-z0-9-]+(?:\.[a-z0-9-]+)*\.local\b"#, "<local-host>"),
        // Keys with a well-known start
        (#"\bsk-[A-Za-z0-9_-]{8,}"#, "sk-<redacted>"),
        (#"\bAIza[0-9A-Za-z_-]{20,}"#, "<key>"),
        (#"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}"#, "<key>"),
        (#"\bgithub_pat_[A-Za-z0-9_]{20,}"#, "<key>"),
        (#"\bxox[abprs]-[A-Za-z0-9-]{10,}"#, "<key>"),
        (#"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#, "<key>"),
        (#"\b(?:glpat|hf|pk_live|sk_live|rk_live)[_-][A-Za-z0-9_-]{16,}"#, "<key>"),
        // Tokens and passwords, in a URL, a header or a JSON text
        (#"(?i)\b(bearer|basic)\s+\S+"#, "$1 <redacted>"),
        (#"(?i)(token|x-plex-token|api_key|apikey|key|secret|password|passwd)=([^&\s]+)"#, "$1=<redacted>"),
        (#"(?i)("?(?:token|api[_-]?key|secret|password|authorization)"?\s*[:=]\s*"?)(?!<redacted>)([^"\s,&}]+)"#, "$1<redacted>"),
        // IPv6 (full, compressed, with a zone), then IPv4 on a private or tailnet network
        (#"(?i)(?<![\w:])(?:(?:[0-9a-f]{1,4}:){7}[0-9a-f]{1,4}|(?:[0-9a-f]{1,4}:){1,7}:(?:[0-9a-f]{1,4}(?::[0-9a-f]{1,4}){0,5})?|::[0-9a-f]{1,4}(?::[0-9a-f]{1,4}){0,6})(?:(?:\.\d{1,3}){3})?(?:%\w+)?(?![\w:])"#, "<ipv6>"),
        (#"\b(?:10\.\d{1,3}|192\.168|172\.(?:1[6-9]|2\d|3[01])|169\.254|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7]))\.\d{1,3}\.\d{1,3}\b"#, "<private-ip>"),
        // Any long run of letters and digits: a key, a hash or a token of a kind that is not known above
        (#"\b(?=[A-Za-z0-9+_]*\d)(?=[A-Za-z0-9+_]*[A-Za-z])[A-Za-z0-9+_]{32,}={0,2}"#, "<secret>"),
    ]

    public static func redact(_ text: String) -> String {
        var s = text
        for (pattern, template) in rules {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(s.startIndex..<s.endIndex, in: s)
            s = regex.stringByReplacingMatches(in: s, range: range, withTemplate: template)
        }
        return s
    }
}
