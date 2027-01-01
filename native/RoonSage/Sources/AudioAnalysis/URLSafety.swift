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
            if ip.hasPrefix("::ffff:") {
                let mapped = String(ip.dropFirst(7))
                if let v4 = parseIPv4(mapped) {
                    if isAlwaysBlockedIPv4(v4) { return nil }
                    if !allowPrivateLAN && isPrivateIPv4(v4) { return nil }
                    return url
                }
            }
            if ip == "::" || ip.hasPrefix("fe80:") || ip.hasPrefix("fd00:ec2:") {
                return nil
            }
            if !allowPrivateLAN && (ip == "::1" || ip.hasPrefix("fc") || ip.hasPrefix("fd")) {
                return nil
            }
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

    private static func parseIPv4(_ s: String) -> [Int]? {
        var addr = in_addr()
        guard inet_pton(AF_INET, s, &addr) == 1 else { return nil }
        let octets = s.split(separator: ".").compactMap { Int($0) }
        return octets.count == 4 ? octets : nil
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
