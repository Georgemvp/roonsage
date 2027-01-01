import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Network)
import Network
#endif

/// Everything a client needs to get onto a RoonSage server without typing a token: read what the user pasted or
/// typed, ask the server whether this device is approved yet, and trade a pairing ticket for a device key.
///
/// The server side is `LibraryShareServer`: an unknown device is filed as "waiting" (`GET /api/auth/verify` answers
/// 401 with `pending`), and `POST /api/auth/redeem` turns a single-use ticket into an approved device key. Every
/// request here goes to the one address the caller passes in, and to nowhere else.
public enum ServerPairing {

    // MARK: - Reading what the user typed

    /// A host (and maybe a port) pulled out of whatever the user typed.
    public struct Address: Equatable, Sendable {
        public let host: String
        public let port: UInt16?

        public init(host: String, port: UInt16?) {
            self.host = host
            self.port = port
        }

        /// `http://host:port`, with `fallbackPort` when the user gave none.
        public func baseURL(fallbackPort: UInt16) -> String {
            "http://\(host):\(port ?? fallbackPort)"
        }
    }

    /// A pairing link (`http://host:port/#pair=TICKET`) or just the ticket.
    public struct Pairing: Equatable, Sendable {
        /// nil when only the code was pasted: the caller then uses the server the user already chose.
        public let address: Address?
        public let ticket: String
    }

    /// `192.168.1.5`, `mac.local:5767`, `http://10.0.0.2:5767/`, `[fd00::1]:5767` become a host and a port.
    /// Anything that cannot be an address (spaces, empty, a bad port) gives nil.
    public static func parseAddress(_ text: String) -> Address? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        if let cut = s.firstIndex(where: { "/?#".contains($0) }) { s = String(s[..<cut]) }
        if let at = s.lastIndex(of: "@") { s = String(s[s.index(after: at)...]) }
        guard !s.isEmpty else { return nil }

        var host = s
        var port: UInt16?
        if s.hasPrefix("[") {
            guard let close = s.firstIndex(of: "]") else { return nil }
            host = String(s[...close])
            let rest = s[s.index(after: close)...]
            if !rest.isEmpty {
                guard rest.hasPrefix(":"), let p = validPort(String(rest.dropFirst())) else { return nil }
                port = p
            }
            let inner = host.dropFirst().dropLast()
            guard !inner.isEmpty, inner.allSatisfy({ $0.isHexDigit || $0 == ":" || $0 == "." }) else { return nil }
        } else {
            if let colon = s.lastIndex(of: ":") {
                host = String(s[..<colon])
                guard let p = validPort(String(s[s.index(after: colon)...])) else { return nil }
                port = p
            }
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
            guard !host.isEmpty, host.unicodeScalars.allSatisfy({ allowed.contains($0) }),
                  !host.hasPrefix("."), !host.hasSuffix(".") else { return nil }
        }
        return Address(host: host, port: port)
    }

    private static func validPort(_ s: String) -> UInt16? {
        guard !s.isEmpty, s.count <= 5, s.allSatisfy(\.isASCII), let p = UInt16(s), p > 0 else { return nil }
        return p
    }

    /// The single-use ticket is 24 letters and digits. A shorter or longer word is not one.
    static func looksLikeTicket(_ s: String) -> Bool {
        (16...64).contains(s.count) && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// A pairing link or a bare code. A plain address (no `#pair=`) is not a pairing: use `parseAddress`.
    public static func parsePairing(_ text: String) -> Pairing? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if let marker = s.range(of: "#pair=") {
            var ticket = String(s[marker.upperBound...])
            if let end = ticket.firstIndex(where: { $0 == "&" || $0.isWhitespace }) { ticket = String(ticket[..<end]) }
            guard looksLikeTicket(ticket) else { return nil }
            let before = String(s[..<marker.lowerBound])
            let address = before.isEmpty ? nil : parseAddress(before)
            // A link whose address cannot be read must not fall back to "some other server".
            if !before.isEmpty, address == nil { return nil }
            return Pairing(address: address, ticket: ticket)
        }
        return looksLikeTicket(s) ? Pairing(address: nil, ticket: s) : nil
    }

    // MARK: - Asking the server

    public enum PairingError: Error, Equatable, Sendable {
        /// Used already, expired, or mistyped.
        case invalidTicket
        case rateLimited
        case unreachable
        case server
    }

    /// Trades a pairing ticket for this device's key, and stores it. The ticket goes to `baseURL` only.
    @discardableResult
    public static func redeem(ticket: String, at baseURL: String, deviceName: String,
                              session: URLSession = .shared) async throws -> String {
        guard let url = URL(string: "\(baseURL)/api/auth/redeem") else { throw PairingError.unreachable }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["ticket": ticket, "device_name": deviceName])
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: req) } catch { throw PairingError.unreachable }
        guard let http = response as? HTTPURLResponse else { throw PairingError.server }
        switch http.statusCode {
        case 200:
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let token = obj["token"] as? String, !token.isEmpty else { throw PairingError.server }
            LibraryShareServer.setConfiguredToken(token)
            return token
        case 401: throw PairingError.invalidTicket
        case 429: throw PairingError.rateLimited
        default: throw PairingError.server
        }
    }

    public enum Access: Equatable, Sendable {
        case approved
        /// The server knows this device and waits for somebody to approve it. `code` is what it shows on its side.
        case waiting(code: String?)
        /// Too many devices are waiting on that server.
        case full
        case rateLimited
        case unreachable
        /// Something answered, but it is not a RoonSage server.
        case notRoonSage
    }

    /// One look at whether `token` is approved on the server at `baseURL`. Sends the key to that address only.
    public static func checkAccess(baseURL: String, token: String, deviceName: String,
                                   session: URLSession = .shared) async -> Access {
        guard let url = URL(string: "\(baseURL)/api/auth/verify") else { return .unreachable }
        var req = URLRequest(url: url, timeoutInterval: 4)
        req.setValue(token, forHTTPHeaderField: LibraryShareServer.tokenHeader)
        req.setValue(deviceName, forHTTPHeaderField: LibraryShareServer.deviceHeader)
        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse else { return .unreachable }
        let answer = interpret(status: http.statusCode, body: data)
        // A server that trusts the home network lets this device in without knowing its token, yet `verify` only
        // knows tokens and keeps answering "waiting" (or "full"). An ordinary request tells whether there is anything to wait for.
        switch answer {
        case .waiting, .full:
            return await allowsOrdinaryRequests(baseURL: baseURL, headers: req.allHTTPHeaderFields, session: session) ? .approved : answer
        default:
            return answer
        }
    }

    private static func allowsOrdinaryRequests(baseURL: String, headers: [String: String]?, session: URLSession) async -> Bool {
        guard let url = URL(string: "\(baseURL)/api/schedules") else { return false }
        var req = URLRequest(url: url, timeoutInterval: 4)
        req.allHTTPHeaderFields = headers
        guard let (_, response) = try? await session.data(for: req) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    /// Split from `checkAccess` so the answers can be tested without a network.
    static func interpret(status: Int, body: Data) -> Access {
        let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        switch status {
        case 200: return .approved
        case 401:
            guard let obj, obj["error"] != nil else { return .notRoonSage }
            if (obj["pending"] as? Bool) == true { return .waiting(code: obj["code"] as? String) }
            return .full
        case 429: return .rateLimited
        default: return .notRoonSage
        }
    }
}

// MARK: - Finding servers on the home network

/// A RoonSage server seen on the local network.
public struct FoundServer: Identifiable, Hashable, Sendable {
    public let name: String
    public let host: String
    public var id: String { host }
}

public struct ServerSearchResult: Sendable {
    public let servers: [FoundServer]
    /// iOS refused the local network: the app may not look, so an empty list says nothing.
    public let localNetworkDenied: Bool
}

#if canImport(Network)
public enum ServerFinder {
    /// Browses Bonjour for `timeout` seconds and resolves each server to an address, keeping its name.
    public static func search(timeout: TimeInterval = 3) async -> ServerSearchResult {
        let (found, denied) = await browse(timeout: timeout)
        let servers = await withTaskGroup(of: FoundServer?.self) { group -> [FoundServer] in
            for (name, endpoint) in found {
                group.addTask {
                    guard let host = await resolve(endpoint, timeout: 2) else { return nil }
                    return FoundServer(name: name, host: host)
                }
            }
            var out: [FoundServer] = []
            var seen = Set<String>()
            for await s in group {
                if let s, seen.insert(s.host).inserted { out.append(s) }
            }
            return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        return ServerSearchResult(servers: servers, localNetworkDenied: denied && servers.isEmpty)
    }

    /// DNSServiceErr_PolicyDenied: what the system reports when Local Network access is off for the app.
    private static let policyDenied = -65570

    private static func browse(timeout: TimeInterval) async -> ([(String, NWEndpoint)], Bool) {
        await withCheckedContinuation { (cont: CheckedContinuation<([(String, NWEndpoint)], Bool), Never>) in
            let state = BrowseState(cont)
            let browser = NWBrowser(for: .bonjour(type: LibraryShareServer.bonjourType, domain: nil), using: NWParameters())
            browser.browseResultsChangedHandler = { results, _ in
                state.setResults(results.compactMap { r in
                    if case let .service(name, _, _, _) = r.endpoint { return (name, r.endpoint) }
                    return nil
                })
            }
            browser.stateUpdateHandler = { s in
                switch s {
                case .waiting(let error), .failed(let error):
                    if case .dns(let code) = error, Int(code) == policyDenied { state.markDenied() }
                    if state.finish() { browser.cancel() }
                default: break
                }
            }
            browser.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if state.finish() { browser.cancel() }
            }
        }
    }

    private static func resolve(_ endpoint: NWEndpoint, timeout: TimeInterval) async -> String? {
        await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            let once = OnceBox<String?>(cont)
            let conn = NWConnection(to: endpoint, using: .tcp)
            conn.stateUpdateHandler = { s in
                switch s {
                case .ready:
                    var host: String?
                    if case let .hostPort(h, _)? = conn.currentPath?.remoteEndpoint, case .ipv4(let addr) = h {
                        // The interface scope ("10.0.0.5%en1") is not valid in a URL.
                        let text = "\(addr)".split(separator: "%").first.map(String.init) ?? "\(addr)"
                        host = text.hasPrefix("127.") ? nil : text
                    }
                    if once.resume(host) { conn.cancel() }
                case .failed, .cancelled:
                    if once.resume(nil) { conn.cancel() }
                default: break
                }
            }
            conn.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if once.resume(nil) { conn.cancel() }
            }
        }
    }
}

private final class OnceBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<T, Never>?
    init(_ c: CheckedContinuation<T, Never>) { cont = c }
    func resume(_ value: T) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let c = cont else { return false }
        cont = nil
        c.resume(returning: value)
        return true
    }
}

private final class BrowseState: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<([(String, NWEndpoint)], Bool), Never>?
    private var results: [(String, NWEndpoint)] = []
    private var denied = false
    init(_ c: CheckedContinuation<([(String, NWEndpoint)], Bool), Never>) { cont = c }
    func setResults(_ r: [(String, NWEndpoint)]) { lock.lock(); results = r; lock.unlock() }
    func markDenied() { lock.lock(); denied = true; lock.unlock() }
    /// Resumes exactly once; true for the caller that won, which then tears the browser down.
    func finish() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let c = cont else { return false }
        cont = nil
        c.resume(returning: (results, denied))
        return true
    }
}
#else
public enum ServerFinder {
    public static func search(timeout: TimeInterval = 3) async -> ServerSearchResult {
        ServerSearchResult(servers: [], localNetworkDenied: false)
    }
}
#endif
