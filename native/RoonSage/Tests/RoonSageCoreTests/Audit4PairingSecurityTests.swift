import XCTest
@testable import AnalyzerCore
@testable import AudioAnalysis
@testable import RoonSageCore

/// Audit 4: pairing that does not lock the owner out, bounded pending names, cross-site GETs, the central AI budget
/// and the management list. Nothing here touches real settings: the token, the budget and the approved list are
/// replaced or cleaned up.
final class Audit4PairingSecurityTests: XCTestCase {
    private var savedEnforce = true
    private var savedBudget: @Sendable () -> Bool = { false }

    override func setUp() {
        super.setUp()
        savedEnforce = LibraryShareServer.enforceToken
        savedBudget = LLMClient.budgetExhausted
        LibraryShareServer.enforceToken = true
        LibraryShareServer.cachedToken = "audit4b-master-token-0123456789"
    }

    override func tearDown() {
        LibraryShareServer.enforceToken = savedEnforce
        LibraryShareServer.cachedToken = nil
        LLMClient.budgetExhausted = savedBudget
        for d in LibraryShareServer.pendingDevices() { LibraryShareServer.rejectDevice(token: d.token) }
        super.tearDown()
    }

    private func head(_ token: String?, name: String = "Test phone") -> String {
        var h = "GET /api/auth/verify HTTP/1.1\r\nHost: mini.example.com\r\nX-Forwarded-For: 203.0.113.9\r\n"
        if let token { h += "X-RoonSage-Token: \(token)\r\n" }
        h += "X-RoonSage-Device: \(name)\r\n\r\n"
        return h
    }

    // MARK: S1 / S9

    func testPollingWithTheSameWaitingKeyIsNotAFailedLogin() {
        let key = "poll-key-\(UUID().uuidString)"
        let who = LibraryShareServer.caller(header: head(key), peerIP: "127.0.0.11")
        for _ in 0..<40 {
            let r = LibraryShareServer.verifyCredential(header: head(key), peerIP: "127.0.0.11")
            XCTAssertEqual(r.status, "401 Unauthorized", "never 429 for a poll")
        }
        XCTAssertFalse(LibraryShareServer.authThrottler.isThrottled(who.key))
        XCTAssertEqual(LibraryShareServer.authThrottler.retryAfter(who.key), 0)
    }

    func testVerifyAnswersPendingWithTheCode() throws {
        let key = "abcdef-\(UUID().uuidString)"
        let r = LibraryShareServer.verifyCredential(header: head(key), peerIP: "127.0.0.13")
        XCTAssertEqual(r.status, "401 Unauthorized")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: r.body) as? [String: Any])
        XCTAssertEqual(json["pending"] as? Bool, true)
        XCTAssertEqual(json["code"] as? String, String(key.suffix(6)).uppercased())
        XCTAssertEqual(json["error"] as? String, "unauthorized; awaiting approval")
    }

    func testAnApprovedKeyPassesWhileItsAddressIsThrottledButATypedCodeDoesNot() {
        let key = "approved-key-\(UUID().uuidString)"
        LibraryShareServer.recordPending(token: key, name: "Phone", ip: "203.0.113.9", via: "proxy")
        XCTAssertTrue(LibraryShareServer.approveDevice(token: key))
        defer { LibraryShareServer.revokeDevice(tokenHash: SecretsEnvelope.tokenHash(key)) }
        let who = LibraryShareServer.caller(header: head(key), peerIP: "127.0.0.12")
        for i in 0..<40 { LibraryShareServer.authThrottler.recordFailure(who.key); _ = i }
        XCTAssertTrue(LibraryShareServer.authThrottler.isThrottled(who.key))
        XCTAssertTrue(LibraryShareServer.verifyCredential(header: head(key), peerIP: "127.0.0.12").ok)
        XCTAssertEqual(LibraryShareServer.verifyCredential(header: head("123456"), peerIP: "127.0.0.12").status,
                       "429 Too Many Requests")
    }

    func testAProxyWithoutClientAddressHasItsOwnKeyAndAHigherThreshold() {
        let proxied = LibraryShareServer.caller(header: "GET / HTTP/1.1\r\nHost: x.example\r\n\r\n", peerIP: "127.0.0.1")
        let direct = LibraryShareServer.caller(header: "GET / HTTP/1.1\r\nHost: 127.0.0.1:5767\r\n\r\n", peerIP: "127.0.0.1")
        XCTAssertNotEqual(proxied.key, direct.key)
        XCTAssertEqual(proxied.via, "proxy")
        XCTAssertEqual(direct.via, "direct")
        let t = AuthThrottler()
        for _ in 0..<6 { t.recordFailure(proxied.key) }
        XCTAssertFalse(t.isThrottled(proxied.key), "five wrong tokens do not lock everybody behind the proxy")
        for _ in 0..<40 { t.recordFailure(proxied.key) }
        XCTAssertTrue(t.isThrottled(proxied.key))
        t.recordSuccess(proxied.key)
        XCTAssertTrue(t.isThrottled(proxied.key), "another client's success does not clear the shared key")
        for _ in 0..<5 { t.recordFailure(direct.key) }
        XCTAssertTrue(t.isThrottled(direct.key))
    }

    // MARK: S2

    func testDeviceNamesAreCleanedAndCapped() {
        XCTAssertEqual(LibraryShareServer.sanitizedDeviceName("Anna\u{202E}\u{0007}'s phone\n"), "Anna's phone")
        XCTAssertEqual(LibraryShareServer.sanitizedDeviceName(String(repeating: "x", count: 500)).count, 60)
        XCTAssertEqual(LibraryShareServer.sanitizedDeviceName(" \u{200B} "), "")
    }

    func testOneAddressCanKeepFivePendingAndPendingExpires() {
        let ip = "198.51.100.\(Int.random(in: 1...200))"
        var tokens: [String] = []
        for i in 0..<5 {
            let t = "cap-\(i)-\(UUID().uuidString)"
            tokens.append(t)
            XCTAssertEqual(LibraryShareServer.recordPending(token: t, name: "d\(i)", ip: ip), .added)
        }
        XCTAssertEqual(LibraryShareServer.recordPending(token: "cap-6-\(UUID().uuidString)", name: "d", ip: ip), .refused)
        XCTAssertEqual(LibraryShareServer.recordPending(token: tokens[0], name: "d0", ip: ip), .existing)
        // An hour without a sign of life: forgotten, so the address can knock again.
        let later = Date().addingTimeInterval(LibraryShareServer.pendingLifetime + 1)
        XCTAssertEqual(LibraryShareServer.recordPending(token: "cap-new-\(UUID().uuidString)", name: "d", ip: ip, now: later), .added)
        XCTAssertFalse(LibraryShareServer.pendingDevices().contains { $0.token == tokens[0] }, "the old rows are gone")
    }

    func testPendingDeviceHasTheLastSixCharactersAsCode() {
        let d = LibraryShareServer.PendingDevice(token: "xxxxxxab12cd", name: "n", ip: "1.2.3.4", firstSeen: Date(), lastSeen: Date())
        XCTAssertEqual(d.code, "AB12CD")
        XCTAssertEqual(d.via, "direct")
    }

    // MARK: S4

    private func auth(_ method: String, _ path: String, _ headers: [String]) -> String? {
        let h = "\(method) \(path) HTTP/1.1\r\nHost: 127.0.0.1:5767\r\n" + headers.map { $0 + "\r\n" }.joined() + "\r\n"
        return LibraryShareServer.authorize(method: method, path: path, header: h, loopback: true, peerIP: "127.0.0.1")?.0
    }

    func testACrossSiteGetIsRefusedExceptANavigationToThePage() {
        XCTAssertEqual(auth("GET", "/api/library/status", ["Sec-Fetch-Site: cross-site", "Sec-Fetch-Mode: no-cors"]), "403 Forbidden")
        XCTAssertEqual(auth("GET", "/api/artist/story", ["Sec-Fetch-Site: cross-site", "Sec-Fetch-Mode: navigate",
                                                          "Sec-Fetch-Dest: document"]), "403 Forbidden")
        XCTAssertNil(auth("GET", "/", ["Sec-Fetch-Site: cross-site", "Sec-Fetch-Mode: navigate", "Sec-Fetch-Dest: document"]))
    }

    func testTheOwnPageAndNativeClientsAreNotAffected() {
        XCTAssertNil(auth("GET", "/api/library/status", ["Sec-Fetch-Site: same-origin", "Sec-Fetch-Mode: cors"]))
        XCTAssertNil(auth("GET", "/", ["Sec-Fetch-Site: none", "Sec-Fetch-Mode: navigate", "Sec-Fetch-Dest: document"]))
        XCTAssertNil(auth("GET", "/api/library/status", []))
    }

    // MARK: S5

    func testBudgetStopsPaidProvidersForEveryPurposeExceptTheTest() {
        LLMClient.budgetExhausted = { true }
        for p in LLMUsage.Purpose.allCases where p != .test {
            XCTAssertThrowsError(try LLMClient.checkBudget(provider: .openai, purpose: p), "\(p)")
        }
        XCTAssertNoThrow(try LLMClient.checkBudget(provider: .openai, purpose: .test))
        XCTAssertNoThrow(try LLMClient.checkBudget(provider: .ollama, purpose: .mix), "a local model costs nothing")
        LLMClient.budgetExhausted = { false }
        XCTAssertNoThrow(try LLMClient.checkBudget(provider: .openai, purpose: .mix))
    }

    func testCompleteStopsBeforeTheNetworkWhenOverBudget() async {
        LLMClient.budgetExhausted = { true }
        let cfg = LLMConfig(provider: .openai, baseURL: "http://127.0.0.1:9", model: "m", apiKey: "k")
        do {
            _ = try await LLMClient().complete(system: "s", user: "u", config: cfg, purpose: .other)
            XCTFail("must throw")
        } catch LLMError.overBudget {
        } catch { XCTFail("wrong error \(error)") }
    }

    // MARK: S8

    func testConfigLikeWritesAreManagement() {
        XCTAssertTrue(LibraryShareServer.isManagement(method: "DELETE", path: "/playlists"))
        XCTAssertTrue(LibraryShareServer.isManagement(method: "DELETE", path: "/radio-configs"))
        XCTAssertTrue(LibraryShareServer.isManagement(method: "POST", path: "/api/ai/budget"))
        XCTAssertTrue(LibraryShareServer.isManagement(method: "POST", path: "/api/ai/test"))
        XCTAssertTrue(LibraryShareServer.isManagement(method: "POST", path: "/api/providers/resume"))
        XCTAssertFalse(LibraryShareServer.isManagement(method: "GET", path: "/api/library/status"))
    }

    // MARK: S3

    func testTheBodyIsRefusedAtTheHeadForAStrangerAndCappedWithoutACredential() {
        let host = "Host: mini.example.com\r\nX-Forwarded-For: 203.0.113.9\r\n"
        let anon = "POST /api/config HTTP/1.1\r\n\(host)\r\n"
        if case .deny(let status, _, _) = LibraryShareServer.bodyGate(method: "POST", path: "/api/config", header: anon,
                                                                       loopback: true, peerIP: "127.0.0.1", declaredLength: 30_000_000) {
            XCTAssertEqual(status, "401 Unauthorized")
        } else { XCTFail("an unknown caller must be refused before the body") }
        // Login and ticket routes check their own credential; they may bring only a little.
        let login = "POST /api/auth/redeem HTTP/1.1\r\n\(host)\r\n"
        XCTAssertEqual(LibraryShareServer.bodyGate(method: "POST", path: "/api/auth/redeem", header: login, loopback: true,
                                                   peerIP: "127.0.0.1", declaredLength: 100),
                       .allow(maxBytes: 64 * 1024))
        // With the master token the big limit applies (history import).
        let withToken = "POST /api/history/import HTTP/1.1\r\n\(host)X-RoonSage-Token: \(LibraryShareServer.cachedToken ?? "")\r\n\r\n"
        XCTAssertEqual(LibraryShareServer.bodyGate(method: "POST", path: "/api/history/import", header: withToken, loopback: true,
                                                   peerIP: "127.0.0.1", declaredLength: 5_000_000),
                       .allow(maxBytes: ServerLimits.maxBodyBytes))
        // A made-up token on a route that is open to everybody does not open the door for a big body.
        for head in ["X-RoonSage-Token: x\r\n", "Cookie: roonsage_session=x\r\n"] {
            XCTAssertEqual(LibraryShareServer.bodyGate(method: "POST", path: "/api/auth/verify",
                                                       header: "POST /api/auth/verify HTTP/1.1\r\n\(host)\(head)\r\n", loopback: true,
                                                       peerIP: "127.0.0.1", declaredLength: 30_000_000),
                           .allow(maxBytes: 64 * 1024))
        }
        // The owner's browser on this Mac has no token when the home network is trusted, and imports a listening
        // history of a few hundred KB per step: who may make the request may send its body.
        let local = "POST /api/history/import HTTP/1.1\r\nHost: 127.0.0.1:5767\r\n\r\n"
        TrustedNetwork.enabled = true
        defer { TrustedNetwork.enabled = false }
        XCTAssertEqual(LibraryShareServer.bodyGate(method: "POST", path: "/api/history/import", header: local, loopback: true,
                                                   peerIP: "127.0.0.1", declaredLength: 220_000),
                       .allow(maxBytes: ServerLimits.maxBodyBytes))
    }

    func testTheAnalyzerRefusesAtTheHeadToo() throws {
        let dir = NSTemporaryDirectory() + "audit4-gate-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let server = HTTPServer(port: 47871, store: try FeatureStore(path: dir + "/analyzer.db"), token: "gate-secret")
        let stranger = "POST /audio-embed HTTP/1.1\r\nHost: mini.example.com\r\n\r\n"
        let a = server.bodyGate(method: "POST", target: "/audio-embed", head: stranger, peerIP: "203.0.113.7", loopback: false)
        XCTAssertEqual(a.denial?.status, "401 Unauthorized")
        let known = "POST /audio-embed HTTP/1.1\r\nHost: mini.example.com\r\nX-RoonSage-Token: gate-secret\r\n\r\n"
        let b = server.bodyGate(method: "POST", target: "/audio-embed", head: known, peerIP: "203.0.113.8", loopback: false)
        XCTAssertNil(b.denial)
        XCTAssertEqual(b.maxBodyBytes, HTTPServer.maxAudioEmbedBytes)
        let c = server.bodyGate(method: "POST", target: "/calibration", head: known, peerIP: "203.0.113.8", loopback: false)
        XCTAssertEqual(c.maxBodyBytes, 64 * 1024)
    }

    func testRoutesThatCallTheAIHaveTheirOwnLimit() async {
        for path in ["/api/artist/story", "/api/taste/story", "/api/year-in-review/story", "/api/dj/host"] {
            XCTAssertEqual(RequestLimiter.bucketClass(forPath: path), "ai", path)
        }
        XCTAssertEqual(RequestLimiter.bucketClass(forPath: "/api/library/status"), "default")
        let limiter = RequestLimiter()
        var allowed = 0
        for _ in 0..<40 { if await limiter.consume(client: "x", path: "/api/artist/story?name=r") == nil { allowed += 1 } }
        XCTAssertEqual(allowed, 10, "a loop of random names stops after the burst")
    }
}

final class Audit4ListenerTests: XCTestCase {
    func testRetryDelayGrowsAndStopsAtAMinute() {
        XCTAssertEqual([1, 2, 3, 4, 5, 9].map { LibraryShareServer.retryDelay(afterFailures: $0) }, [5, 10, 20, 40, 60, 60])
    }

    /// A second server on a port that is taken must say so instead of looking as if it runs.
    func testAPortThatIsTakenIsReportedAndRetriedWhenItIsFree() async throws {
        let dir = NSTemporaryDirectory() + "audit4-listen-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let db = try DatabaseManager(url: URL(fileURLWithPath: dir + "/library.db"))
        // Without a cached token the server would read (and create) the real one in the keychain.
        LibraryShareServer.cachedToken = "audit4-listener-token-0123456789"
        defer { LibraryShareServer.cachedToken = nil }
        let port: UInt16 = 47912
        let first = LibraryShareServer(port: port, database: db, advertise: false)
        try first.start()
        defer { first.stop() }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(LibraryShareServer.listenProblem)
        let second = LibraryShareServer(port: port, database: db, advertise: false)
        try second.start()
        defer { second.stop() }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertNotNil(LibraryShareServer.listenProblem, "the failure is visible")
        LibraryShareServer.listenProblem = nil
    }
}

final class Audit4ConfigRedactionTests: XCTestCase {
    override func setUp() {
        LibraryShareServer.cachedToken = "audit4c-master-token-0123456789"
        LibraryShareServer.trustedProxies = []
    }
    override func tearDown() { LibraryShareServer.cachedToken = nil }

    func testRedactionBlanksWhereTheOwnerLivesAndTheirFolders() {
        let out = CallerStanding.redactingConfig(["weather_lat": 52.37, "weather_lon": 4.9, "roon_playlist_dir": "/Users/x/Music",
                                                  "soulsync_url": "http://h:1", "llm_provider": "openai", "weather_enabled": true])
        XCTAssertTrue(out["weather_lat"] is NSNull)
        XCTAssertEqual(out["roon_playlist_dir"] as? String, "")
        XCTAssertEqual(out["soulsync_url"] as? String, "")
        XCTAssertEqual(out["llm_provider"] as? String, "openai", "what the page needs to work stays")
        XCTAssertEqual(out["redacted"] as? Bool, true)
    }

    func testOnlyTokenCookieOrThisMacSeePrivateSettings() {
        func head(_ lines: [String]) -> String { "GET /api/config HTTP/1.1\r\n" + lines.map { $0 + "\r\n" }.joined() + "\r\n" }
        // Own browser on this Mac.
        XCTAssertTrue(LibraryShareServer.mayReadPrivateSettings(header: head(["Host: 127.0.0.1:5767"]), loopback: true, peerIP: "127.0.0.1"))
        // A guest on the home network without a token.
        XCTAssertFalse(LibraryShareServer.mayReadPrivateSettings(header: head(["Host: 192.168.1.5:5767"]), loopback: false, peerIP: "192.168.1.77"))
        // Through a proxy on this Mac (Serve, Funnel) without a token.
        XCTAssertFalse(LibraryShareServer.mayReadPrivateSettings(header: head(["Host: mini.example.com", "X-Forwarded-For: 203.0.113.9"]),
                                                                 loopback: true, peerIP: "127.0.0.1"))
        // With the master token.
        XCTAssertTrue(LibraryShareServer.mayReadPrivateSettings(
            header: head(["Host: 192.168.1.5:5767", "X-RoonSage-Token: audit4c-master-token-0123456789"]), loopback: false, peerIP: "192.168.1.77"))
        XCTAssertFalse(LibraryShareServer.mayReadPrivateSettings(
            header: head(["Host: 192.168.1.5:5767", "X-RoonSage-Token: wrong"]), loopback: false, peerIP: "192.168.1.77"))
    }
}

final class Audit4HealthHostsTests: XCTestCase {
    func testHostsOnlyForTheHomeNetworkThisMacOrATokenHolder() {
        LibraryShareServer.cachedToken = "audit4h-master-token-0123456789"
        LibraryShareServer.trustedProxies = []
        defer { LibraryShareServer.cachedToken = nil }
        func head(_ lines: [String]) -> String { "GET /health HTTP/1.1\r\n" + lines.map { $0 + "\r\n" }.joined() + "\r\n" }
        XCTAssertTrue(LibraryShareServer.mayListHosts(header: head(["Host: 192.168.1.5:5767"]), loopback: false, peerIP: "192.168.1.77"))
        XCTAssertTrue(LibraryShareServer.mayListHosts(header: head(["Host: 127.0.0.1:5767"]), loopback: true, peerIP: "127.0.0.1"))
        XCTAssertFalse(LibraryShareServer.mayListHosts(header: head(["Host: x.example", "X-Forwarded-For: 203.0.113.9"]),
                                                       loopback: true, peerIP: "127.0.0.1"), "through a tunnel")
        XCTAssertFalse(LibraryShareServer.mayListHosts(header: head(["Host: 203.0.113.5:5767"]), loopback: false, peerIP: "198.51.100.3"),
                       "a forwarded port from the internet")
    }
}

/// Findings of the review of audit 4.
final class Audit4ReviewTests: XCTestCase {
    /// A retry that was planned before a restart must not open a second listener or report a problem that is gone.
    func testStopClearsTheListenProblem() throws {
        let db = try DatabaseManager(url: FileManager.default.temporaryDirectory.appendingPathComponent("audit4-\(UUID().uuidString).db"))
        let previous = LibraryShareServer.cachedToken
        LibraryShareServer.cachedToken = "audit4-review-token-000000"
        defer { LibraryShareServer.cachedToken = previous; LibraryShareServer.listenProblem = nil }
        let server = LibraryShareServer(port: 45991, database: db, advertise: false)
        LibraryShareServer.listenProblem = "busy"
        server.stop()
        XCTAssertNil(LibraryShareServer.listenProblem)
    }

    /// Five strangers behind a tunnel that names no client must not keep the owner's phone out.
    func testAProxyWithoutClientAddressHasRoomForMoreThanFive() {
        for i in 0..<LibraryShareServer.maxPendingPerAddress {
            XCTAssertEqual(LibraryShareServer.recordPending(token: "stranger-\(i)", name: "x", ip: "127.0.0.1", via: "proxy"), .added)
        }
        XCTAssertEqual(LibraryShareServer.recordPending(token: "owner-phone", name: "iPhone", ip: "127.0.0.1", via: "proxy"), .added)
        for token in (0..<LibraryShareServer.maxPendingPerAddress).map({ "stranger-\($0)" }) + ["owner-phone"] {
            LibraryShareServer.rejectDevice(token: token)
        }
    }
}
