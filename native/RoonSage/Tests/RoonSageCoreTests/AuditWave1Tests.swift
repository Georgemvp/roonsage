import AudioAnalysis
import Foundation
import XCTest
@testable import AnalyzerCore
@testable import RoonSageCore

/// Regression tests covering the Wave 1 security, performance/DB, onboarding, release-notes, and bug-report upgrades.
final class AuditWave1Tests: XCTestCase {

    // MARK: - Security

    func testHostHeaderRejectsPublicIPLiterals() {
        for pub in ["8.8.8.8", "8.8.8.8:5767", "203.0.113.1", "172.32.0.1", "100.128.0.1",
                    "[2001:4860:4860::8888]", "[::ffff:8.8.8.8]"] {
            XCTAssertFalse(HostHeader.isLocal(pub), "Expected public IP to be rejected: \(pub)")
        }
        for priv in ["127.0.0.1:5767", "10.0.0.5", "172.16.4.2", "192.168.1.4:5767", "100.96.1.2",
                     "[::1]:5767", "[fe80::1]", "[fd7a:115c:a1e0::1]", "[::ffff:192.168.1.4]"] {
            XCTAssertTrue(HostHeader.isLocal(priv), "Expected private IP to be allowed: \(priv)")
        }
    }

    func testLoopbackBlocksManagementAndProxiedRequests() {
        let prevEnforce = LibraryShareServer.enforceToken
        let prevTrust = UserDefaults.standard.object(forKey: TrustedNetwork.key)
        LibraryShareServer.enforceToken = true
        TrustedNetwork.enabled = true
        defer {
            LibraryShareServer.enforceToken = prevEnforce
            UserDefaults.standard.set(prevTrust, forKey: TrustedNetwork.key)
        }

        // Reverse-proxied loopback requests must never inherit loopback trust.
        for proxyHeader in ["X-Forwarded-For: 203.0.113.99\r\n", "Forwarded: for=203.0.113.99\r\n"] {
            XCTAssertNotNil(LibraryShareServer.authorize(
                method: "POST", path: "/api/config",
                header: "POST /api/config HTTP/1.1\r\nHost: 127.0.0.1:5767\r\n\(proxyHeader)",
                loopback: true, peerIP: "127.0.0.1"
            ), "Reverse-proxied loopback management request must require a token (\(proxyHeader.trimmingCharacters(in: .whitespacesAndNewlines)))")

            XCTAssertNotNil(LibraryShareServer.authorize(
                method: "POST", path: "/api/feedback",
                header: "POST /api/feedback HTTP/1.1\r\nHost: 127.0.0.1:5767\r\n\(proxyHeader)",
                loopback: true, peerIP: "127.0.0.1"
            ), "Reverse-proxied loopback request must require a token (\(proxyHeader.trimmingCharacters(in: .whitespacesAndNewlines)))")
        }

        // Non-loopback LAN guests may not hit management routes even when TrustedNetwork is on.
        XCTAssertNotNil(LibraryShareServer.authorize(
            method: "POST", path: "/api/config",
            header: "POST /api/config HTTP/1.1\r\nHost: 192.168.1.10:5767\r\n",
            loopback: false, peerIP: "192.168.1.50"
        ), "LAN guest management route /api/config must require a token")

        XCTAssertNotNil(LibraryShareServer.authorize(
            method: "POST", path: "/api/analyzer/devices/approve",
            header: "POST /api/analyzer/devices/approve HTTP/1.1\r\nHost: 192.168.1.10:5767\r\n",
            loopback: false, peerIP: "192.168.1.50"
        ), "LAN guest management route /api/analyzer/devices/approve must require a token")

        // Direct unproxied loopback keeps working for the local Mac dashboard when TrustedNetwork is on.
        XCTAssertNil(LibraryShareServer.authorize(
            method: "POST", path: "/api/feedback",
            header: "POST /api/feedback HTTP/1.1\r\nHost: 127.0.0.1:5767\r\n",
            loopback: true, peerIP: "127.0.0.1"
        ))
    }

    func testSignedSessionCookieAuthorizesReadOnlyMediaOnly() {
        let prevToken = LibraryShareServer.cachedToken
        let prevEnforce = LibraryShareServer.enforceToken
        let prevTrust = UserDefaults.standard.object(forKey: TrustedNetwork.key)
        LibraryShareServer.cachedToken = "master-wave1-token"
        LibraryShareServer.enforceToken = true
        TrustedNetwork.enabled = false
        defer {
            LibraryShareServer.cachedToken = prevToken
            LibraryShareServer.enforceToken = prevEnforce
            UserDefaults.standard.set(prevTrust, forKey: TrustedNetwork.key)
        }

        guard let cookie = LibraryShareServer.sessionCookieValue(forToken: "master-wave1-token") else {
            return XCTFail("Expected signed session cookie")
        }
        let cookieHeader = "Host: 192.168.1.10:5767\r\nCookie: roonsage_session=\(cookie)\r\n"

        XCTAssertNil(LibraryShareServer.authorize(
            method: "GET", path: "/api/art/album1", header: cookieHeader, loopback: false, peerIP: "192.168.1.50"
        ), "Valid session cookie must allow <img> artwork")

        XCTAssertNil(LibraryShareServer.authorize(
            method: "GET", path: "/api/audio/track1", header: cookieHeader, loopback: false, peerIP: "192.168.1.50"
        ), "Valid session cookie must allow <audio> playback")

        XCTAssertNotNil(LibraryShareServer.authorize(
            method: "POST", path: "/api/config", header: cookieHeader, loopback: false, peerIP: "192.168.1.50"
        ), "Session cookie must never authorize mutations")

        XCTAssertNotNil(LibraryShareServer.authorize(
            method: "GET", path: "/settings", header: cookieHeader, loopback: false, peerIP: "192.168.1.50"
        ), "Session cookie must never expose /settings secrets")

        XCTAssertNotNil(LibraryShareServer.authorize(
            method: "GET", path: "/api/art/album1",
            header: "Host: 192.168.1.10:5767\r\nCookie: roonsage_session=\(cookie)0\r\n",
            loopback: false, peerIP: "192.168.1.50"
        ), "Tampered cookie must be rejected")
    }

    func testContentLengthRejectsSmugglingPatterns() {
        XCTAssertEqual(LibraryShareServer.parseContentLength("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n"), .transferEncodingUnsupported)
        XCTAssertEqual(LibraryShareServer.parseContentLength("POST / HTTP/1.1\r\nContent-Length: 5\r\nContent-Length: 9\r\n"), .invalid)
        XCTAssertEqual(LibraryShareServer.parseContentLength("POST / HTTP/1.1\r\nContent-Length: 999999999\r\n"), .tooLarge)
        XCTAssertEqual(LibraryShareServer.parseContentLength("POST / HTTP/1.1\r\nContent-Length: 12\r\n"), .ok(12))
    }

    func testRequestLimiterCoversUnifiedStreamingEndpoints() {
        XCTAssertEqual(RequestLimiter.bucketClass(forPath: "/api/generate/stream"), "heavy")
        XCTAssertEqual(RequestLimiter.bucketClass(forPath: "/api/journey/stream"), "heavy")
        XCTAssertEqual(RequestLimiter.bucketClass(forPath: "/api/recommend/generate"), "heavy")
    }

    func testCacheControlSupportsVersionedAssetsWithoutBreakingUnversioned() {
        XCTAssertEqual(
            LibraryShareServer.cacheControl(requestHeader: "GET /js/app.js HTTP/1.1\r\n", ctype: "application/javascript", status: "200 OK"),
            "private, no-cache"
        )
        XCTAssertTrue(
            LibraryShareServer.cacheControl(requestHeader: "GET /css/base.css?v=3.22.1 HTTP/1.1\r\n", ctype: "text/css", status: "200 OK")
                .contains("immutable")
        )
        XCTAssertEqual(
            LibraryShareServer.cacheControl(requestHeader: "GET /api/config HTTP/1.1\r\n", ctype: "application/json", status: "200 OK"),
            "no-store"
        )
    }

    // MARK: - Diagnostics Redaction

    func testRedactForSharingMasksPathsSecretsAndPrivateIPs() {
        let raw = "failed reading /Users/alice/Music/a.flac on /Volumes/DriveX/m.flac?token=abc123&X-Plex-Token=plex999 Bearer supersecret sk-1234567890abcdef at 100.96.122.10 and 192.168.1.50"
        let clean = AnalyzerDiagnostics.redactForSharing(raw)
        XCTAssertFalse(clean.contains("alice"))
        XCTAssertFalse(clean.contains("DriveX"))
        XCTAssertFalse(clean.contains("abc123"))
        XCTAssertFalse(clean.contains("plex999"))
        XCTAssertFalse(clean.contains("supersecret"))
        XCTAssertFalse(clean.contains("1234567890abcdef"))
        XCTAssertFalse(clean.contains("100.96.122.10"))
        XCTAssertFalse(clean.contains("192.168.1.50"))
        XCTAssertEqual(UnifiedAPIRouter.redactForSharing(raw), clean)
    }

    // MARK: - Performance & Optimization

    func testLogisticRegressionFitSeparatesLinearData() {
        // 40 separable 2D points: class 1 has x0 + x1 > 0, class 0 has x0 + x1 < 0
        var xFlat: [Double] = []
        var y: [Double] = []
        for i in 0..<40 {
            let pos = i >= 20
            let v = pos ? (1.0 + Double(i - 20) * 0.05) : -(1.0 + Double(i) * 0.05)
            xFlat.append(contentsOf: [v, v * 0.5])
            y.append(pos ? 1.0 : 0.0)
        }
        let w = LogisticRegression.fit(xFlat: xFlat, rows: 40, cols: 2, y: y, lambda: 1.0, iterations: 12)
        XCTAssertEqual(w.count, 3)
        XCTAssertGreaterThan(w[0], 0.5)
        XCTAssertGreaterThan(w[1], 0.1)
    }

    func testEmbeddingsSignatureMatchesMatrix() async throws {
        let dir = NSTemporaryDirectory() + "wave1-db-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }

        let db = try DatabaseManager(url: URL(fileURLWithPath: dir).appendingPathComponent("library.db"))
        let embA = [Float](repeating: 0.25, count: 8)
        let embB = [Float](repeating: -0.25, count: 8)
        try await db.pool.write { wdb in
            try wdb.execute(sql: "INSERT INTO tracks (id, title, artist, match_key) VALUES ('t1','One','A','mk1'), ('t2','Two','B','mk2')")
            let dA = embA.withUnsafeBufferPointer { Data(buffer: $0) }
            let dB = embB.withUnsafeBufferPointer { Data(buffer: $0) }
            try wdb.execute(sql: "INSERT INTO track_audio_features (match_key, embedding) VALUES ('mk1', ?), ('mk2', ?)", arguments: [dA, dB])
        }

        let sig = await db.embeddingsSignature()
        let matrix = await db.embeddingsMatrix()
        XCTAssertNotNil(sig)
        XCTAssertNotNil(matrix)
        XCTAssertEqual(sig?.tasteSignature, "\(matrix!.count)|\(matrix!.dim)|\(matrix!.keys.first ?? "")|\(matrix!.keys.last ?? "")")
    }

    // MARK: - Unified API Routes

    func testWave1EndpointsAndPlaylistTraversalGuard() async throws {
        let dir = NSTemporaryDirectory() + "wave1-api-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }

        let db = try DatabaseManager(url: URL(fileURLWithPath: dir).appendingPathComponent("library.db"))
        let router = UnifiedAPIRouter(database: db)

        let rn = await router.handle(method: "GET", path: "/api/release-notes", target: "/api/release-notes", body: Data())
        XCTAssertEqual(rn?.0, "200 OK")

        let bundle = await router.handle(method: "GET", path: "/api/diagnostics/bundle", target: "/api/diagnostics/bundle", body: Data())
        XCTAssertEqual(bundle?.0, "200 OK")
        let bundleJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: bundle!.1) as? [String: Any])
        XCTAssertEqual(bundleJSON["issues_url"] as? String, "https://github.com/Georgemvp/roonsage/issues/new?template=bug_report.md")

        let roon = await router.handle(method: "GET", path: "/api/roon", target: "/api/roon", body: Data())
        XCTAssertEqual(roon?.0, "200 OK")
        let roonJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: roon!.1) as? [String: Any])
        XCTAssertNotNil(roonJSON["connection_state"])

        let badPlaylist = await router.handle(
            method: "POST", path: "/api/playlist/update", target: "/api/playlist/update",
            body: Data("{\"playlist_id\":\"../settings\"}".utf8)
        )
        XCTAssertEqual(badPlaylist?.0, "400 Bad Request")
    }
}
