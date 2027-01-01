import AudioAnalysis
import Foundation
#if canImport(os)
import os
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Is a peer on the user's own network: the home LAN or the tailnet?
///
/// Pairing every phone and Mac with a token (and approving it under "Apparaten")
/// turned out to be the hardest part of using RoonSage at home: on 2026-12-10 an
/// iPhone sat on the connect screen for an hour because the only place to paste
/// a token was a settings page that rendered blank. On a network with only your
/// own devices, a token adds a step without adding protection.
///
/// That only holds when nobody else is on the network, so the owner decides: the
/// switch is off for a new install, and the setup wizard offers it. When it is on,
/// a peer on a private network is trusted without a token:
///   - IPv4 private ranges (10/8, 172.16/12, 192.168/16), link-local 169.254/16
///   - 100.64/10: the carrier-grade-NAT range Tailscale hands out to tailnet devices
///   - IPv6 link-local fe80::/10 and unique-local fc00::/7 (Tailscale uses fd7a:115c:a1e0::/48)
///   - a global IPv6 address on the same /64 as one of this machine's own
///     interfaces, i.e. a device on the same LAN segment
///
/// Anything else (the public internet, a port forward) still needs a token.
/// Secrets in `/settings` are never sent to a trusted-but-tokenless peer: they are
/// only sealed for a caller that presents a valid token (see `SecretsEnvelope`).
public enum TrustedNetwork {
    static let key = "share_trust_home_network"

    /// Off by default: every device needs a token or an approval.
    public static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// Records the choice once, at the first start of a version with this rule. Up to
    /// analyzer 2.1 the switch was on unless the user turned it off, and devices that
    /// came in that way have no approval: an existing install therefore keeps it on.
    static func settleDefault(existingInstall: Bool, in defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: key) == nil else { return }
        defaults.set(existingInstall, forKey: key)
    }

    /// True when `ip` (as the share servers render a peer: dotted IPv4, or IPv6
    /// with an optional `%scope` and optional brackets) is on the user's own network.
    public static func isTrusted(_ ip: String) -> Bool {
        guard enabled else { return false }
        let trusted = isHomeOrTailnet(ip, localIPv6Prefixes: localIPv6Prefixes())
        if trusted, isDockerBridgeAddress(ip) { warnAboutBridgeOnce() }
        return trusted
    }

    /// 172.16.0.0/12, where Docker's bridge network puts the gateway that every caller appears to come from.
    static func isDockerBridgeAddress(_ raw: String) -> Bool {
        let parts = raw.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 172 && (16...31).contains(parts[1])
    }

    /// Whether this process runs in a container (the file Docker puts in every one).
    static var runsInContainer: Bool { FileManager.default.fileExists(atPath: "/.dockerenv") }

    private static let bridgeWarned = OSAllocatedUnfairLock<Bool>(initialState: false)

    /// Said once, with no address in it: a caller from Docker's bridge range was let in without a token because trust is
    /// on. With bridge networking that can be anybody who reaches the port (a port forward too).
    static func warnAboutBridgeOnce() {
        guard runsInContainer, !bridgeWarned.withLock({ let was = $0; $0 = true; return was }) else { return }
        Log.warning("Trust home network is on and a caller from the Docker bridge range (172.16.0.0/12) was let in without a token. "
                    + "With bridge networking every caller looks like that. Use network_mode: host, or turn trust off and pair each device.",
                    category: .network)
    }

    /// At start: trust inside a container is only safe with host networking, and the server cannot see which one it has.
    public static func warnIfTrustInContainer() {
        guard enabled, runsInContainer else { return }
        Log.warning("Trust home network is on inside a container. This is only safe with network_mode: host; with bridge networking "
                    + "(ports:) every caller looks like the private bridge address and is let in without a token.", category: .network)
    }

    /// The pure decision, with the machine's own /64 prefixes passed in (testable).
    static func isHomeOrTailnet(_ raw: String, localIPv6Prefixes: [[UInt8]]) -> Bool {
        var s = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        if let pct = s.firstIndex(of: "%") { s = String(s[..<pct]) }
        guard !s.isEmpty else { return false }

        var v4 = in_addr()
        if inet_pton(AF_INET, s, &v4) == 1 {
            return isPrivateV4(withUnsafeBytes(of: &v4) { Array($0) })
        }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, s, &v6) == 1 else { return false }
        let b = withUnsafeBytes(of: &v6) { Array($0) }
        guard b.count == 16 else { return false }

        // IPv4-mapped ::ffff:a.b.c.d
        if b[0..<10].allSatisfy({ $0 == 0 }), b[10] == 0xff, b[11] == 0xff {
            return isPrivateV4(Array(b[12..<16]))
        }
        if b[0] == 0xfe, (b[1] & 0xc0) == 0x80 { return true }     // fe80::/10 link-local
        if (b[0] & 0xfe) == 0xfc { return true }                     // fc00::/7 unique-local (incl. Tailscale)
        // A global address on one of our own /64s is a device on the same LAN.
        let prefix = Array(b[0..<8])
        return localIPv6Prefixes.contains(prefix)
    }

    static func isPrivateV4(_ a: [UInt8]) -> Bool {
        guard a.count == 4 else { return false }
        switch (a[0], a[1]) {
        case (10, _):           return true
        case (172, 16...31):    return true
        case (192, 168):        return true
        case (169, 254):        return true
        case (100, 64...127):   return true    // 100.64.0.0/10 — Tailscale
        default:                return false
        }
    }

    // MARK: - This machine's global IPv6 /64 prefixes (cached briefly)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cachedPrefixes: [[UInt8]] = []
    nonisolated(unsafe) private static var cachedAt: Date = .distantPast

    static func localIPv6Prefixes() -> [[UInt8]] {
        lock.lock(); defer { lock.unlock() }
        if Date().timeIntervalSince(cachedAt) < 60 { return cachedPrefixes }
        var out: [[UInt8]] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&list) == 0, let first = list {
            var p: UnsafeMutablePointer<ifaddrs>? = first
            while let cur = p {
                if let sa = cur.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET6) {
                    let bytes: [UInt8] = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                        var a = $0.pointee.sin6_addr
                        return withUnsafeBytes(of: &a) { Array($0) }
                    }
                    // Global unicast only (2000::/3); link-local and ULA are covered above.
                    if bytes.count == 16, (bytes[0] & 0xe0) == 0x20 {
                        let prefix = Array(bytes[0..<8])
                        if !out.contains(prefix) { out.append(prefix) }
                    }
                }
                p = cur.pointee.ifa_next
            }
            freeifaddrs(first)
        }
        cachedPrefixes = out
        cachedAt = Date()
        return out
    }
}
