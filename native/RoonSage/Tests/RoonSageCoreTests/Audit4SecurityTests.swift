import XCTest
@testable import AnalyzerCore
@testable import AudioAnalysis
@testable import RoonSageCore

/// Audit 4, security: who counts as "this Mac" behind a reverse proxy, the throttle, weak tokens, the redactor,
/// the first-run pairing notice and the limits that the Linux servers share with macOS.
final class Audit4SecurityTests: XCTestCase {

    // MARK: - Helpers

    private var savedTrust: Any?
    private var savedEnforce = true
    private var savedProxies: Set<String> = []
    private var savedRequireLoopback = false

    override func setUp() {
        super.setUp()
        savedTrust = UserDefaults.standard.object(forKey: TrustedNetwork.key)
        savedEnforce = LibraryShareServer.enforceToken
        savedProxies = LibraryShareServer.trustedProxies
        savedRequireLoopback = LibraryShareServer.requireLoopbackToken
        LibraryShareServer.enforceToken = true
        LibraryShareServer.requireLoopbackToken = false
        LibraryShareServer.trustedProxies = []
        LibraryShareServer.cachedToken = "audit4-master-token-0123456789"
    }

    override func tearDown() {
        UserDefaults.standard.set(savedTrust, forKey: TrustedNetwork.key)
        LibraryShareServer.enforceToken = savedEnforce
        LibraryShareServer.trustedProxies = savedProxies
        LibraryShareServer.requireLoopbackToken = savedRequireLoopback
        LibraryShareServer.cachedToken = nil
        super.tearDown()
    }

    /// `nil` when the request is let in, the status line when it is refused.
    private func verdict(_ method: String = "GET", _ path: String = "/library", headers: [String], loopback: Bool = true,
                         peer: String = "127.0.0.1") -> String? {
        let head = "\(method) \(path) HTTP/1.1\r\n" + headers.map { $0 + "\r\n" }.joined()
        return LibraryShareServer.authorize(method: method, path: path, header: head, loopback: loopback, peerIP: peer)?.0
    }

    private func kind(_ headers: [String], peer: String = "127.0.0.1", loopback: Bool = true,
                      proxies: Set<String> = [], behindProxy: Bool = false) -> ClientOrigin.Verdict {
        ClientOrigin.classify(rawHeader: "GET / HTTP/1.1\r\n" + headers.map { $0 + "\r\n" }.joined(),
                              peerIP: peer, peerIsLoopback: loopback, trustedProxies: proxies, behindProxy: behindProxy)
    }

    private let serve = ["Host: mini.tail0abcde.ts.net", "Tailscale-User-Login: owner@example.com",
                         "X-Forwarded-For: 100.101.102.104"]

    // MARK: - The pure decision

    func testDirectLoopbackNeedsALocalHostAndNoSignOfAProxy() {
        XCTAssertEqual(kind(["Host: 127.0.0.1:5767"]).kind, .directLoopback)
        XCTAssertEqual(kind(["Host: localhost:5767"]).kind, .directLoopback)
        XCTAssertEqual(kind(["Host: [::1]:5767"]).kind, .directLoopback)
        XCTAssertEqual(kind(["Host: 127.0.0.2"]).kind, .directLoopback)
        XCTAssertEqual(kind([]).kind, .directLoopback, "a missing Host keeps working")
        XCTAssertEqual(kind(["Host: 192.168.178.51:5767"]).kind, .directLoopback, "the dashboard on this Mac names its LAN address")
        for names in ["mini.tail0abcde.ts.net", "mini", "mini.local", "evil.example"] {
            XCTAssertEqual(kind(["Host: \(names)"]).kind, .needsToken, names)
        }
        for header in ["X-Forwarded-For: 1.2.3.4", "Forwarded: for=1.2.3.4", "X-Real-IP: 1.2.3.4", "X-Forwarded-Host: a.example",
                       "X-Forwarded-Proto: https", "CF-Connecting-IP: 1.2.3.4", "Via: 1.1 proxy", "Tailscale-User-Login: a@b.c",
                       "x-forwarded-for: 1.2.3.4", "X-Forwarded-For:"] {
            XCTAssertEqual(kind(["Host: 127.0.0.1:5767", header]).kind, .needsToken, header)
        }
    }

    func testBehindProxyTurnsLoopbackTrustOff() {
        XCTAssertEqual(kind(["Host: 127.0.0.1:5767"], behindProxy: true).kind, .needsToken)
        XCTAssertEqual(kind([], behindProxy: true).kind, .needsToken)
        XCTAssertEqual(kind(serve, behindProxy: true).kind, .needsToken, "the Serve headers can be written by any proxy")
        XCTAssertEqual(kind(["Host: 192.168.1.4"], peer: "192.168.1.9", loopback: false, behindProxy: true).kind, .ordinary)
    }

    func testTailscaleServeIsRecognisedOnlyWithAllItsSigns() {
        let ok = kind(serve)
        XCTAssertEqual(ok.kind, .tailscaleServe)
        XCTAssertEqual(ok.clientIP, "100.101.102.104")
        // Funnel: public, and it does not send the user header.
        XCTAssertEqual(kind(["Host: mini.tail0abcde.ts.net", "X-Forwarded-For: 203.0.113.7"]).kind, .needsToken)
        XCTAssertEqual(kind(["Host: mini.tail0abcde.ts.net", "X-Forwarded-For: 100.101.102.104"]).kind, .needsToken, "no user header")
        // Host *.ts.net without any of the headers.
        XCTAssertEqual(kind(["Host: mini.tail0abcde.ts.net"]).kind, .needsToken)
        // The rightmost address is the one the proxy saw; the first is the client's own word.
        XCTAssertEqual(kind(["Host: mini.tail0abcde.ts.net", "Tailscale-User-Login: a@b.c",
                             "X-Forwarded-For: 100.101.102.104, 203.0.113.7"]).kind, .needsToken)
        XCTAssertEqual(kind(["Host: mini.tail0abcde.ts.net", "Tailscale-User-Login: a@b.c",
                             "X-Forwarded-For: 203.0.113.7, fd7a:115c:a1e0::1"]).clientIP, "fd7a:115c:a1e0::1")
        // Only a loopback peer can be Serve.
        XCTAssertEqual(kind(serve, peer: "192.168.1.9", loopback: false).kind, .needsToken)
    }

    func testTrustedProxyClientIsTheRightmostAddressThatIsNotAProxy() {
        let proxies: Set<String> = ["127.0.0.1", "10.0.0.2"]
        // A client that forges the first entry cannot choose who it is.
        XCTAssertEqual(kind(["X-Forwarded-For: 192.168.1.5, 203.0.113.9"], proxies: proxies).clientIP, "203.0.113.9")
        XCTAssertEqual(kind(["X-Forwarded-For: 203.0.113.9, 192.168.1.5"], proxies: proxies).clientIP, "192.168.1.5")
        XCTAssertEqual(kind(["X-Forwarded-For: 192.168.1.5, 10.0.0.2"], proxies: proxies).clientIP, "192.168.1.5")
        XCTAssertEqual(kind(["X-Forwarded-For: 10.0.0.2"], proxies: proxies).clientIP, nil)
        XCTAssertEqual(kind(["X-Forwarded-For: 1.1.1.1", "X-Forwarded-For: 192.168.1.5"], proxies: proxies).clientIP, "192.168.1.5",
                       "two header lines are read as one list")
        XCTAssertEqual(kind(["X-Forwarded-For: 192.168.1.5"], proxies: proxies).kind, .trustedProxy)
        // A listed proxy that forwards nothing is just a caller.
        XCTAssertEqual(kind(["Host: 127.0.0.1:5767"], proxies: proxies).kind, .directLoopback)
        // Not listed: the header is ignored.
        XCTAssertEqual(kind(["X-Forwarded-For: 192.168.1.5"]).kind, .needsToken)
    }

    // MARK: - authorize

    func testDirectLoopbackKeepsToday() {
        XCTAssertNil(verdict(headers: ["Host: 127.0.0.1:5767"]))
        XCTAssertNil(verdict(headers: []))
        XCTAssertEqual(verdict("GET", "/settings", headers: ["Host: 127.0.0.1:5767"]), "401 Unauthorized")
        XCTAssertEqual(verdict("POST", "/command", headers: ["Host: 127.0.0.1:5767"]), "401 Unauthorized")
        TrustedNetwork.enabled = true
        XCTAssertNil(verdict("POST", "/api/feedback", headers: ["Host: 127.0.0.1:5767"]))
        XCTAssertNil(verdict("POST", "/api/config", headers: ["Host: 127.0.0.1:5767"]), "the local dashboard, as before")
    }

    func testAProxiedGetNeedsAToken() {
        for trust in [false, true] {
            TrustedNetwork.enabled = trust
            // nginx with a default proxy_pass to a name that is not a loopback literal.
            XCTAssertEqual(verdict(headers: ["Host: mini.example.com", "X-Forwarded-For: 203.0.113.9"]), "401 Unauthorized")
            // Host rewritten to the upstream, but a header that shows the proxy.
            for header in ["X-Forwarded-For: 203.0.113.9", "X-Real-IP: 203.0.113.9", "CF-Connecting-IP: 203.0.113.9",
                           "X-Forwarded-Proto: https", "X-Forwarded-Host: mini.example.com", "Via: 1.1 caddy", "Forwarded: for=203.0.113.9"] {
                XCTAssertEqual(verdict(headers: ["Host: 127.0.0.1:5767", header]), "401 Unauthorized", header)
            }
            // A proxy that sends nothing and keeps a name as Host.
            XCTAssertEqual(verdict(headers: ["Host: mini.example.com"]), "401 Unauthorized")
        }
    }

    func testAProxiedRequestWithATokenIsLetIn() {
        XCTAssertNil(verdict(headers: ["Host: mini.example.com", "X-Forwarded-For: 203.0.113.9",
                                       "X-RoonSage-Token: audit4-master-token-0123456789"]))
    }

    func testTheAppShellAndHealthStayPublicBehindAProxy() {
        let proxied = ["Host: mini.example.com", "X-Forwarded-For: 203.0.113.9"]
        XCTAssertNil(verdict("GET", "/", headers: proxied))
        XCTAssertNil(verdict("GET", "/js/app.js", headers: proxied))
        XCTAssertNil(verdict("GET", "/health", headers: proxied))
    }

    func testFunnelNeedsAToken() {
        TrustedNetwork.enabled = true
        let funnel = ["Host: mini.tail0abcde.ts.net", "X-Forwarded-For: 203.0.113.9", "X-Forwarded-Proto: https"]
        XCTAssertEqual(verdict(headers: funnel), "401 Unauthorized")
        XCTAssertEqual(verdict("POST", "/api/feedback", headers: funnel), "401 Unauthorized")
        XCTAssertEqual(verdict("POST", "/api/config", headers: funnel), "401 Unauthorized")
    }

    func testHostTsNetWithoutTheServeHeadersNeedsAToken() {
        TrustedNetwork.enabled = true
        XCTAssertEqual(verdict(headers: ["Host: mini.tail0abcde.ts.net"]), "401 Unauthorized")
        XCTAssertEqual(verdict("POST", "/api/feedback", headers: ["Host: mini.tail0abcde.ts.net"]), "401 Unauthorized")
    }

    func testTailscaleServeKeepsWorkingForATailnetDevice() {
        TrustedNetwork.enabled = true
        XCTAssertNil(verdict(headers: serve))
        XCTAssertNil(verdict("POST", "/api/feedback", headers: serve + ["Origin: https://mini.tail0abcde.ts.net"]))
        // Managing the server still asks for a token, as for any guest.
        XCTAssertEqual(verdict("POST", "/api/config", headers: serve), "401 Unauthorized")
        XCTAssertEqual(verdict("POST", "/api/analyzer/devices/approve", headers: serve), "401 Unauthorized")
        XCTAssertEqual(verdict("DELETE", "/api/schedules/x", headers: serve), "401 Unauthorized")
        // With the switch off it is an ordinary remote caller.
        TrustedNetwork.enabled = false
        XCTAssertEqual(verdict(headers: serve), "401 Unauthorized")
    }

    func testAForgedFirstForwardedAddressDoesNotLetAnyoneIn() {
        TrustedNetwork.enabled = true
        // Serve appends the real peer on the right; the client wrote the left.
        XCTAssertEqual(verdict(headers: ["Host: mini.tail0abcde.ts.net", "Tailscale-User-Login: a@b.c",
                                         "X-Forwarded-For: 100.101.102.104, 203.0.113.9"]), "401 Unauthorized")
        LibraryShareServer.trustedProxies = ["127.0.0.1"]
        XCTAssertEqual(verdict("POST", "/api/feedback", headers: ["Host: 127.0.0.1:5767", "X-Forwarded-For: 192.168.1.55, 203.0.113.9"]),
                       "401 Unauthorized")
        XCTAssertNil(verdict("POST", "/api/feedback", headers: ["Host: 127.0.0.1:5767", "X-Forwarded-For: 203.0.113.9, 192.168.1.55"]))
        XCTAssertEqual(verdict("POST", "/api/config", headers: ["Host: 127.0.0.1:5767", "X-Forwarded-For: 192.168.1.55"]),
                       "401 Unauthorized", "management never goes through a proxy on trust")
    }

    func testAProxyOnAnotherMachineIsNotTrustedByItsAddress() {
        TrustedNetwork.enabled = true
        // A LAN peer that forwards for somebody is a proxy, and the LAN address rule is for the device itself.
        XCTAssertEqual(verdict(headers: ["Host: 192.168.1.4:5767", "X-Forwarded-For: 203.0.113.9"], loopback: false, peer: "192.168.1.9"),
                       "401 Unauthorized")
        XCTAssertNil(verdict(headers: ["Host: 192.168.1.4:5767"], loopback: false, peer: "192.168.1.9"))
    }

    // MARK: - Throttle key

    func testTheThrottleCountsTheClientBehindAListedProxyOnly() {
        LibraryShareServer.trustedProxies = ["10.0.0.2"]
        func key(_ headers: [String], peer: String) -> String {
            LibraryShareServer.throttleKey(header: "GET / HTTP/1.1\r\n" + headers.map { $0 + "\r\n" }.joined(), peerIP: peer)
        }
        XCTAssertEqual(key(["X-Forwarded-For: 203.0.113.9"], peer: "10.0.0.2"), "203.0.113.9")
        XCTAssertEqual(key(["X-Forwarded-For: 1.1.1.1, 203.0.113.9"], peer: "10.0.0.2"), "203.0.113.9")
        XCTAssertEqual(key(["X-Forwarded-For: 203.0.113.9"], peer: "192.168.1.9"), "192.168.1.9", "not a listed proxy: a client can write anything")
        XCTAssertEqual(key(["X-Forwarded-For: 203.0.113.9"], peer: "127.0.0.1"), "proxy:127.0.0.1",
                       "a proxy on this Mac that names no client has a key of its own, apart from the Mac's own page")
        XCTAssertEqual(key(["Host: 127.0.0.1:5767"], peer: "127.0.0.1"), "127.0.0.1")
        XCTAssertEqual(key(serve, peer: "127.0.0.1"), "100.101.102.104", "Tailscale Serve names its client")
    }

    func testOneBadGuesserBehindServeDoesNotLockOutTheOthers() {
        TrustedNetwork.enabled = false
        func guesser(_ n: Int) -> [String] {
            ["Host: mini.tail0abcde.ts.net", "Tailscale-User-Login: a@b.c", "X-Forwarded-For: 100.64.9.9", "X-RoonSage-Token: wrong-\(n)"]
        }
        // Each new wrong key is a new guess. The same key asked again is a poll of a device that waits (audit 4, S1).
        for n in 0..<6 { _ = verdict(headers: guesser(n)) }
        XCTAssertEqual(verdict(headers: guesser(99)), "429 Too Many Requests")
        let other = ["Host: mini.tail0abcde.ts.net", "Tailscale-User-Login: b@b.c", "X-Forwarded-For: 100.64.8.8",
                     "X-RoonSage-Token: audit4-master-token-0123456789"]
        XCTAssertNil(verdict(headers: other))
        LibraryShareServer.authThrottler.recordSuccess("100.64.9.9")
    }

    // MARK: - Back-off

    func testThrottleBackOffDoublesAndStopsAtTheCap() {
        let t = AuthThrottler(maxFailures: 5, penalty: 3, maxPenalty: 60, forgetAfter: 3600)
        let t0 = Date()
        for _ in 0..<5 { t.recordFailure("ip", now: t0) }
        XCTAssertTrue(t.isThrottled("ip", now: t0.addingTimeInterval(2.9)))
        XCTAssertFalse(t.isThrottled("ip", now: t0.addingTimeInterval(3.1)), "3 s after the fifth")
        t.recordFailure("ip", now: t0.addingTimeInterval(4))                       // 6th: 6 s
        XCTAssertTrue(t.isThrottled("ip", now: t0.addingTimeInterval(9.9)))
        XCTAssertFalse(t.isThrottled("ip", now: t0.addingTimeInterval(10.1)))
        t.recordFailure("ip", now: t0.addingTimeInterval(11))                      // 7th: 12 s
        XCTAssertTrue(t.isThrottled("ip", now: t0.addingTimeInterval(22.9)))
        XCTAssertFalse(t.isThrottled("ip", now: t0.addingTimeInterval(23.1)))
        var now = t0.addingTimeInterval(24)
        for _ in 0..<20 { t.recordFailure("ip", now: now); now = now.addingTimeInterval(61) }
        t.recordFailure("ip", now: now)
        XCTAssertTrue(t.isThrottled("ip", now: now.addingTimeInterval(59)), "the cap, not more")
        XCTAssertFalse(t.isThrottled("ip", now: now.addingTimeInterval(60.1)))
    }

    func testThrottleForgetsAfterAQuietHourAndKeepsTheDefaultCap() {
        let t = AuthThrottler(maxFailures: 2, penalty: 3)
        let t0 = Date()
        for _ in 0..<12 { t.recordFailure("ip", now: t0) }
        XCTAssertTrue(t.isThrottled("ip", now: t0.addingTimeInterval(800)), "3 s doubled ten times is capped at 15 minutes")
        XCTAssertFalse(t.isThrottled("ip", now: t0.addingTimeInterval(901)))
        t.recordFailure("ip", now: t0.addingTimeInterval(7200))
        XCTAssertFalse(t.isThrottled("ip", now: t0.addingTimeInterval(7200)), "an hour of quiet starts the count again")
    }

    // MARK: - Tokens

    func testAWeakTokenFromTheEnvironmentIsNotUsed() {
        XCTAssertNil(KeychainStore.usableShareToken(nil))
        XCTAssertNil(KeychainStore.usableShareToken(""))
        XCTAssertNil(KeychainStore.usableShareToken("change-me"))
        XCTAssertNil(KeychainStore.usableShareToken(String(repeating: "a", count: 15)))
        XCTAssertEqual(KeychainStore.usableShareToken(String(repeating: "a", count: 16)), String(repeating: "a", count: 16))
        XCTAssertEqual(KeychainStore.minimumShareTokenLength, 16)
    }

    // MARK: - CORS

    func testOnlyTheNativeAppsGetCORS() {
        func cors(_ origin: String) -> [String: String] {
            LibraryShareServer.corsHeaders(forRequestHeader: "GET / HTTP/1.1\r\nOrigin: \(origin)\r\n")
        }
        XCTAssertEqual(cors("capacitor://localhost")["Access-Control-Allow-Origin"], "capacitor://localhost")
        XCTAssertEqual(cors("app://roonsage")["Access-Control-Allow-Origin"], "app://roonsage")
        for origin in ["http://localhost", "https://localhost", "http://127.0.0.1:5767", "https://evil.example", "null"] {
            XCTAssertTrue(cors(origin).isEmpty, origin)
        }
    }

    // MARK: - The redactor

    func testRedactorCoversPersonalData() {
        let cases: [(raw: String, hidden: [String])] = [
            ("mail owner@example.com about it", ["owner@example.com", "owner@"]),
            ("cannot open /home/owner/Music/a.flac", ["owner"]),
            ("cannot open /Users/casper/Music/a.flac", ["casper"]),
            ("cannot open C:\\Users\\casper\\Music\\a.flac", ["casper"]),
            ("mount /mnt/nas-casper/flac failed", ["nas-casper", "flac"]),
            ("read /data/config/secrets.json", ["secrets.json"]),
            ("scan /music/Artist Name/Album/01.flac", ["Artist"]),
            ("connect mini.tail0abcde.ts.net:8443 refused", ["mini", "tail0abcde"]),
            ("lookup caspers-mac-mini.local failed", ["caspers-mac-mini"]),
            ("peer fe80::1ff:fe23:4567:890a lost", ["fe80", "4567"]),
            ("peer 2001:db8:85a3::8a2e:370:7334 lost", ["2001", "7334"]),
            ("peer 2001:0db8:85a3:0000:0000:8a2e:0370:7334 lost", ["0db8"]),
            ("peer ::ffff:192.168.1.4 lost", ["192.168"]),
            ("hash 0123456789abcdef0123456789abcdef0123 seen", ["0123456789abcdef0123456789abcdef"]),
            ("key Zm9vYmFyMTIzNDU2Nzg5MGFiY2RlZmdoaWprbG1ub3A= seen", ["Zm9vYmFyMTIzNDU2"]),
            ("key AIzaSyA1234567890abcdefghijklmnopqrstu x", ["AIzaSyA1234567890"]),
            ("key ghp_abcdefghijklmnopqrstuvwxyz0123456789 x", ["ghp_abcdefghij"]),
            ("key xoxb-1234567890-abcdefghij x", ["1234567890-abcdefghij"]),
            ("key sk-ant-api03-abcdefghijklmnop x", ["abcdefghijklmnop"]),
            ("url http://x/y?token=abc123&key=def456", ["abc123", "def456"]),
            ("header Authorization: Bearer abc.def.ghi", ["abc.def.ghi"]),
            ("json {\"apiKey\": \"hunter2hunter2\"}", ["hunter2hunter2"]),
            ("lan 192.168.1.50 and 100.64.0.42 and 10.1.2.3", ["192.168.1.50", "100.64.0.42", "10.1.2.3"]),
        ]
        for (raw, hidden) in cases {
            let clean = ShareRedactor.redact(raw)
            for word in hidden { XCTAssertFalse(clean.contains(word), "\"\(word)\" is still in: \(clean)") }
        }
    }

    func testRedactorLeavesOrdinaryTextAlone() {
        for raw in ["12:30:45 track 5 of 12 failed", "Roon zone Living Room stopped", "HTTP 500 at /api/health",
                    "2026-12-21T10:00:00Z analyzer paused", "version 3.23.0 on macOS arm64", "a1b2-c3d4 uuid 123e4567-e89b-12d3-a456-426614174000"] {
            XCTAssertEqual(ShareRedactor.redact(raw), raw)
        }
    }

    func testRedactorIsTheOneForTheRouterAndTheAnalyzer() {
        let raw = "owner@example.com /home/owner mini.tail0abcde.ts.net fe80::1 ghp_abcdefghijklmnopqrstuvwxyz0123456789"
        XCTAssertEqual(UnifiedAPIRouter.redactForSharing(raw), ShareRedactor.redact(raw))
        XCTAssertEqual(AnalyzerDiagnostics.redactForSharing(raw), ShareRedactor.redact(raw))
        XCTAssertEqual(ShareRedactor.redact(ShareRedactor.redact(raw)), ShareRedactor.redact(raw), "redacting twice changes nothing")
    }

    func testRedactEndpoint() async throws {
        let dir = NSTemporaryDirectory() + "audit4-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let router = UnifiedAPIRouter(database: try DatabaseManager(url: URL(fileURLWithPath: dir).appendingPathComponent("library.db")))
        func post(_ body: Data) async -> (String, Data, String)? {
            await router.handle(method: "POST", path: "/api/diagnostics/redact", target: "/api/diagnostics/redact", body: body)
        }
        let okReply = await post(Data(#"{"text":"mail owner@example.com from /home/owner"}"#.utf8))
        let ok = try XCTUnwrap(okReply)
        XCTAssertEqual(ok.0, "200 OK")
        let text = try XCTUnwrap((JSONSerialization.jsonObject(with: ok.1) as? [String: Any])?["text"] as? String)
        XCTAssertEqual(text, "mail <email> from /home/<user>")
        let wrong = await post(Data(#"{"text":5}"#.utf8))
        XCTAssertEqual(wrong?.0, "400 Bad Request")
        let empty = await post(Data())
        XCTAssertEqual(empty?.0, "400 Bad Request")
        let atLimit = await post(Data(#"{"text":"\#(String(repeating: "a ", count: 30_000))"}"#.utf8))
        XCTAssertEqual(atLimit?.0, "200 OK", "60 KB of text fits")
        let tooBig = await post(Data(#"{"text":"\#(String(repeating: "a", count: 70_000))"}"#.utf8))
        XCTAssertEqual(tooBig?.0, "413 Payload Too Large")
    }

    func testRedactEndpointNeedsNormalAuth() {
        // Not management, so a trusted home device needs no token; a stranger does.
        TrustedNetwork.enabled = true
        XCTAssertNil(verdict("POST", "/api/diagnostics/redact", headers: ["Host: 192.168.1.4:5767"], loopback: false, peer: "192.168.1.9"))
        XCTAssertEqual(verdict("POST", "/api/diagnostics/redact", headers: ["Host: example.com"], loopback: false, peer: "203.0.113.9"),
                       "401 Unauthorized")
    }

    // MARK: - Redirects of the AI calls

    func testAnAIRequestIsNotSentOnToAnotherHost() {
        func allows(_ from: String, _ to: String) -> Bool { LLMRedirectGuard.allows(from: URL(string: from), to: URL(string: to)) }
        XCTAssertTrue(allows("http://192.168.1.5:11434/api/chat", "http://192.168.1.5:11434/v1/chat"))
        XCTAssertTrue(allows("http://mini.local:11434/x", "https://mini.local:11434/x"))
        XCTAssertFalse(allows("https://api.example.com/x", "http://api.example.com/x"), "https back to http")
        XCTAssertFalse(allows("https://api.example.com/x", "https://other.example.com/x"))
        XCTAssertFalse(allows("https://api.example.com/x", "http://169.254.169.254/latest"))
        XCTAssertFalse(allows("http://192.168.1.5/x", "file:///etc/passwd"))
        XCTAssertFalse(LLMRedirectGuard.allows(from: nil, to: URL(string: "https://a.example")))
    }

    // MARK: - First run

    func testFirstRunNoticeOnlyWithoutADeviceAndWithoutAnOwnerToken() {
        XCTAssertTrue(FirstRunPairing.isNeeded(shareTokenFromEnvironment: nil, approvedDeviceCount: 0))
        XCTAssertTrue(FirstRunPairing.isNeeded(shareTokenFromEnvironment: "", approvedDeviceCount: 0))
        XCTAssertTrue(FirstRunPairing.isNeeded(shareTokenFromEnvironment: "change-me", approvedDeviceCount: 0), "a refused token is no token")
        XCTAssertFalse(FirstRunPairing.isNeeded(shareTokenFromEnvironment: String(repeating: "x", count: 24), approvedDeviceCount: 0))
        XCTAssertFalse(FirstRunPairing.isNeeded(shareTokenFromEnvironment: nil, approvedDeviceCount: 1))
    }

    func testFirstRunBlockHasTheLinkAndNeverTheMasterToken() {
        let block = FirstRunPairing.block(ticket: "TICKET123", addresses: ["192.168.1.4", "100.101.102.103"], port: 5767)
        XCTAssertTrue(block.contains("http://192.168.1.4:5767/#pair=TICKET123"))
        XCTAssertTrue(block.contains("http://100.101.102.103:5767/#pair=TICKET123"))
        XCTAssertFalse(block.contains(LibraryShareServer.currentToken()))
        XCTAssertTrue(FirstRunPairing.block(ticket: "T", addresses: [], port: 5767).contains("http://localhost:5767/#pair=T"))
    }

    func testFirstRunTicketCanBeRedeemedOnce() {
        let before = Set(LibraryShareServer.approvedDevices().map(\.tokenHash))
        let ticket = LibraryShareServer.issuePairingTicket(ttl: FirstRunPairing.ticketLifetime)
        let minted = LibraryShareServer.redeemPairingTicket(ticket, deviceName: "audit4")
        XCTAssertNotNil(minted)
        XCTAssertNil(LibraryShareServer.redeemPairingTicket(ticket, deviceName: "audit4"))
        if let minted {
            let hash = SecretsEnvelope.tokenHash(minted)
            if !before.contains(hash) { LibraryShareServer.revokeDevice(tokenHash: hash) }
        }
    }

    // MARK: - Limits shared with the Linux servers

    func testMacAndLinuxShareTheSameLimits() {
        XCTAssertEqual(LibraryShareServer.maxHeaderBytes, ServerLimits.maxHeaderBytes)
        XCTAssertEqual(LibraryShareServer.maxRequestBodyBytes, ServerLimits.maxBodyBytes)
        XCTAssertEqual(LibraryShareServer.requestTimeoutSeconds, ServerLimits.requestTimeoutSeconds)
        XCTAssertEqual(HTTPServer.maxHeaderBytes, ServerLimits.maxHeaderBytes)
        XCTAssertEqual(ServerLimits.maxHeaderBytes, 32 * 1024)
        XCTAssertEqual(ServerLimits.maxBodyBytes, 32 * 1024 * 1024)
        XCTAssertEqual(ServerLimits.requestTimeoutSeconds, 120)
    }
}
