#if canImport(Darwin)
import Darwin
#endif
import Foundation
import RoonSageWebApp
import XCTest
@testable import RoonSageCore

final class UnifiedAPITests: XCTestCase {
    private var tempDir: URL!
    private var db: DatabaseManager!
    private var logStore: RunLogStore!
    private var router: UnifiedAPIRouter!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("roonsage-api-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        db = try DatabaseManager(url: tempDir.appendingPathComponent("library.db"))
        let dir = tempDir!
        logStore = RunLogStore(directoryURL: dir.appendingPathComponent("logs", isDirectory: true))
        let mockBridge = AnalyzerBridge(
            textEmbed: { query in query.isEmpty ? nil : [1.0, 0.0, 0.0, 0.0] },
            audioFilePath: { mk in mk == "mk-audio" ? dir.appendingPathComponent("sample.flac").path : nil },
            analyzerHealth: { ["status": "ok", "total": 2, "clap_ready": true] }
        )
        router = UnifiedAPIRouter(database: db, bridge: mockBridge, runLog: logStore)
    }

    override func tearDownWithError() throws {
        router = nil
        db = nil
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
    }

    private func seedSampleLibrary() async throws {
        try await db.pool.write { db in
            try db.execute(sql: """
                INSERT INTO tracks (id, title, artist, album, album_key, year, is_live, match_key, source)
                VALUES
                    ('plex::1', 'Alpha', 'Artist A', 'Album A', 'plex::100', 2020, 0, 'mk-audio', 'plex'),
                    ('plex::2', 'Beta', 'Artist B', 'Album B', 'plex::200', 2021, 0, 'mk-beta', 'plex')
            """)
            let vecA: [Float] = [1, 0, 0, 0]
            let vecB: [Float] = [0, 1, 0, 0]
            let blobA = vecA.withUnsafeBytes { Data($0) }
            let blobB = vecB.withUnsafeBytes { Data($0) }
            try db.execute(sql: """
                INSERT INTO track_audio_features (match_key, bpm, bpm_confidence, camelot, energy, embedding)
                VALUES
                    ('mk-audio', 120.0, 0.9, '8A', 0.72, ?),
                    ('mk-beta', 122.0, 0.9, '9A', 0.65, ?)
            """, arguments: [blobA, blobB])
        }
    }

    private func mixStatus(_ query: [String: String]) async throws -> (String, [String: Any]) {
        let answer = await router.handleMixRoutes(method: "GET", path: "/api/mix/status", query: query, body: Data())
        let (status, data, _) = try XCTUnwrap(answer)
        return (status, try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]))
    }

    /// A page that lost its connection can still ask how its mix ended.
    func testMixStatusFollowsTheEventsOfARun() async throws {
        let key = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        var (status, run) = try await mixStatus(["run": key])
        XCTAssertEqual(run["state"] as? String, "unknown")
        MixProgress.shared.start(key)
        MixProgress.shared.record(key, event: "progress", payload: ["step": "ai_working", "message": "x"])
        (_, run) = try await mixStatus(["run": key])
        XCTAssertEqual(run["state"] as? String, "running")
        XCTAssertEqual(run["step"] as? String, "ai_working")
        MixProgress.shared.record(key, event: "complete", payload: ["result_id": "r1"])
        (_, run) = try await mixStatus(["run": key])
        XCTAssertEqual(run["state"] as? String, "done")
        XCTAssertEqual(run["result_id"] as? String, "r1")
        (status, _) = try await mixStatus(["run": "../short"])
        XCTAssertEqual(status, "400 Bad Request")
        XCTAssertEqual(RequestLimiter.bucketClass(forPath: "/api/mix/status"), "default")
    }

    /// A discovery mix without a library fails before any AI is asked; the page must be able to read why.
    func testAFailedStreamIsRememberedForItsRunKey() async throws {
        let key = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let body = try JSONSerialization.data(withJSONObject: ["discovery": true, "use_weather": false, "run_key": key])
        let handled = await router.streamPOST(path: "/api/generate/stream", body: body) { _ in }
        XCTAssertTrue(handled)
        let (_, run) = try await mixStatus(["run": key])
        XCTAssertEqual(run["state"] as? String, "failed")
        XCTAssertFalse((run["message"] as? String ?? "").isEmpty)
    }

    func testUsualMixTimeComesFromRunsOfTheSameKind() throws {
        func run(_ seconds: Double, ai: Bool? = nil, outcome: String = "ok") -> [String: Any] {
            var r: [String: Any] = ["outcome": outcome, "duration_s": seconds]
            if let ai { r["ai"] = ai }
            return r
        }
        XCTAssertNil(MixProgress.usualSeconds([run(90), run(100)]), "two runs say too little")
        let usual = try XCTUnwrap(MixProgress.usualSeconds(
            [run(120, ai: true), run(5, ai: false), run(300, outcome: "error"), run(80), run(100), run(240)]))
        XCTAssertEqual(usual.low, 100)
        XCTAssertEqual(usual.high, 240)
    }

    /// "This device": only tracks with a file go to the browser, in the order that was asked for.
    func testPlayerQueueAndListen() async throws {
        try await seedSampleLibrary()
        try Data("x".utf8).write(to: tempDir.appendingPathComponent("sample.flac"))
        func post(_ path: String, _ body: [String: Any]) async throws -> (String, [String: Any]) {
            let data = try JSONSerialization.data(withJSONObject: body)
            let answer = await router.handle(method: "POST", path: path, target: path, body: data)
            let res = try XCTUnwrap(answer)
            return (res.0, try XCTUnwrap(JSONSerialization.jsonObject(with: res.1) as? [String: Any]))
        }
        func titles(_ d: [String: Any]) -> [String] { (d["tracks"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String } }

        let mix = try await post("/api/player/queue", ["track_keys": ["plex::2", "plex::1"]])
        XCTAssertEqual(mix.0, "200 OK")
        XCTAssertEqual(titles(mix.1), ["Alpha"], "Beta has no file")
        XCTAssertEqual(mix.1["missing"] as? Int, 1)

        let album = try await post("/api/player/queue", ["artist": "Artist A", "album": "Album A"])
        XCTAssertEqual(titles(album.1), ["Alpha"])

        try await db.insertScheduleRun(ScheduleRunRecord(
            id: "r1", scheduleID: "s1", ranAt: "2026-12-29T08:00:00Z", momentLabel: nil, narrative: nil,
            trackIDsJSON: #"["plex::1"]"#, reasonsJSON: nil, featuresJSON: nil, cost: 0, durationSeconds: 0, outcome: "ok", error: nil))
        let schedule = try await post("/api/player/queue", ["schedule_id": "s1", "title": "Ochtend"])
        XCTAssertEqual(titles(schedule.1), ["Alpha"])
        let nothing = try await post("/api/player/queue", ["schedule_id": "unknown"])
        XCTAssertEqual(nothing.0, "404 Not Found")

        let before = try await db.totalListens()
        let listen = try await post("/api/player/listen", ["rating_key": "plex::1"])
        XCTAssertEqual(listen.0, "200 OK")
        let after = try await db.totalListens()
        XCTAssertEqual(after, before + 1)
        let unknown = try await post("/api/player/listen", ["rating_key": "plex::999"])
        XCTAssertEqual(unknown.0, "404 Not Found")
    }

    /// A track without a file must not cost the player the rest of its connection: the next answers on it were 401.
    func testConnectionStaysTrustedAfterAMissingFile() async throws {
        // Otherwise the server asks this Mac for the real token.
        let token = LibraryShareServer.cachedToken
        LibraryShareServer.cachedToken = "test-token"
        defer { LibraryShareServer.cachedToken = token }
        let server = LibraryShareServer(port: 47682, webPort: 0, database: db, advertise: false)
        try server.start()
        defer { server.stop() }
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 1
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var codes: [Int] = []
        for path in ["/api/audio/none", "/api/library/search", "/api/audio/none"] {
            let url = try XCTUnwrap(URL(string: "http://127.0.0.1:47682\(path)"))
            let (_, response) = try await session.data(from: url)
            codes.append((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        XCTAssertEqual(codes, [404, 200, 404])
    }

    func testHealthAndLivezAndSeasonsAndDayparts() async throws {
        try await seedSampleLibrary()

        let livez = await router.handle(method: "GET", path: "/api/livez", target: "/api/livez", body: Data())
        XCTAssertEqual(livez?.0, "200 OK")

        let health = await router.handle(method: "GET", path: "/api/health", target: "/api/health", body: Data())
        XCTAssertEqual(health?.0, "200 OK")
        let hObj = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(health?.1)) as? [String: Any])
        XCTAssertEqual(hObj["backend"] as? String, "roonsage-unified-swift")
        XCTAssertEqual(hObj["library_tracks"] as? Int, 2)

        let seasons = await router.handle(method: "GET", path: "/api/seasons/now", target: "/api/seasons/now", body: Data())
        XCTAssertEqual(seasons?.0, "200 OK")

        let dayparts = await router.handle(method: "GET", path: "/api/dayparts", target: "/api/dayparts", body: Data())
        XCTAssertEqual(dayparts?.0, "200 OK")

        let insights = await router.handle(method: "GET", path: "/api/insights", target: "/api/insights?days=30", body: Data())
        XCTAssertEqual(insights?.0, "200 OK")
    }

    func testTasteSoundAndLibraryRoutes() async throws {
        try await seedSampleLibrary()

        let profile = await router.handle(method: "GET", path: "/api/taste/profile", target: "/api/taste/profile", body: Data())
        XCTAssertEqual(profile?.0, "200 OK")

        let tResp = await router.handle(method: "GET", path: "/api/tracks/taste", target: "/api/tracks/taste?keys=plex::1,plex::2", body: Data())
        XCTAssertEqual(tResp?.0, "200 OK")

        let sResp = await router.handle(method: "GET", path: "/api/tracks/sound", target: "/api/tracks/sound?keys=plex::1", body: Data())
        XCTAssertEqual(sResp?.0, "200 OK")
        let sObj = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(sResp?.1)) as? [String: Any])
        let tracks = try XCTUnwrap(sObj["tracks"] as? [String: [String: Any]])
        XCTAssertEqual(tracks["plex::1"]?["bpm"] as? Int, 120)
        XCTAssertEqual(tracks["plex::1"]?["camelot"] as? String, "8A")

        let artists = await router.handle(method: "GET", path: "/api/library/artists", target: "/api/library/artists", body: Data())
        XCTAssertEqual(artists?.0, "200 OK")
        let albums = await router.handle(method: "GET", path: "/api/library/albums", target: "/api/library/albums", body: Data())
        XCTAssertEqual(albums?.0, "200 OK")
    }

    func testSchedulesAndPresetsCRUD() async throws {
        let createSchedBody = Data(#"{"playlist_title":"Ochtendtest","frequency":"daily","hour":7,"weekday":0,"request":{"prompt":"rustig"}}"#.utf8)
        let created = await router.handle(method: "POST", path: "/api/schedules", target: "/api/schedules", body: createSchedBody)
        XCTAssertEqual(created?.0, "200 OK")
        let cObj = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(created?.1)) as? [String: Any])
        let schedID = try XCTUnwrap(cObj["id"] as? String)

        let list = await router.handle(method: "GET", path: "/api/schedules", target: "/api/schedules", body: Data())
        let lObj = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(list?.1)) as? [String: Any])
        XCTAssertEqual((lObj["schedules"] as? [[String: Any]])?.count, 1)

        let del = await router.handle(method: "DELETE", path: "/api/schedules/\(schedID)", target: "/api/schedules/\(schedID)", body: Data())
        XCTAssertEqual(del?.0, "200 OK")

        let presetBody = Data(#"{"name":"Weekend","request":{"prompt":"jazz"}}"#.utf8)
        let pCreated = await router.handle(method: "POST", path: "/api/presets", target: "/api/presets", body: presetBody)
        XCTAssertEqual(pCreated?.0, "200 OK")
        let pObj = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(pCreated?.1)) as? [String: Any])
        XCTAssertEqual(pObj["request_json"] as? String, #"{"prompt":"jazz"}"#)
        let pid = try XCTUnwrap(pObj["id"] as? String)

        let pDel = await router.handle(method: "DELETE", path: "/api/presets/\(pid)", target: "/api/presets/\(pid)", body: Data())
        XCTAssertEqual(pDel?.0, "200 OK")
    }

    func testSonicSearchDJLiveAndAudioPreview() async throws {
        try await seedSampleLibrary()
        let fakeFLAC = Data("fLaC0123456789".utf8)
        try fakeFLAC.write(to: tempDir.appendingPathComponent("sample.flac"))

        let sonic = await router.handle(
            method: "POST", path: "/api/sonic/search", target: "/api/sonic/search",
            body: Data(#"{"query":"warm analog","limit":5}"#.utf8)
        )
        XCTAssertEqual(sonic?.0, "200 OK")
        let sonicObj = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(sonic?.1)) as? [String: Any])
        let hits = try XCTUnwrap(sonicObj["tracks"] as? [[String: Any]])
        XCTAssertEqual(hits.first?["rating_key"] as? String, "plex::1")

        let dj = await router.handle(method: "GET", path: "/api/dj/live", target: "/api/dj/live?key=plex::1", body: Data())
        XCTAssertEqual(dj?.0, "200 OK")
        let djObj = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(dj?.1)) as? [String: Any])
        let sugg = try XCTUnwrap(djObj["suggestions"] as? [[String: Any]])
        XCTAssertEqual(sugg.first?["rating_key"] as? String, "plex::2")

        let audio = await router.handle(method: "GET", path: "/api/audio/plex::1", target: "/api/audio/plex::1", body: Data())
        XCTAssertEqual(audio?.0, "200 OK")
        XCTAssertEqual(audio?.2, "audio/flac")
        XCTAssertEqual(audio?.1, fakeFLAC)

        let badAudio = await router.handle(method: "GET", path: "/api/audio/../secret", target: "/api/audio/../secret", body: Data())
        XCTAssertEqual(badAudio?.0, "400 Bad Request")
    }

    func testSSEFramingAndStaticWebAppSecurity() throws {
        let frame = UnifiedAPIRouter.formatSSE(event: "progress", data: ["step": "curating"])
        let text = String(decoding: frame, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("event: progress\ndata: "))
        XCTAssertTrue(text.hasSuffix("\n\n"))

        let root = try XCTUnwrap(WebAppBundle.rootURL)
        let index = try XCTUnwrap(StaticFileServer.serve(requestPath: "/", rootURL: root))
        XCTAssertEqual(index.status, "200 OK")
        XCTAssertTrue(index.contentType.hasPrefix("text/html"))
        XCTAssertTrue(String(decoding: index.data, as: UTF8.self).contains("RoonSage"))

        XCTAssertNil(StaticFileServer.serve(requestPath: "/../Package.swift", rootURL: root))
        XCTAssertNil(StaticFileServer.serve(requestPath: "/js/%2e%2e/../../etc/passwd", rootURL: root))
        XCTAssertNil(StaticFileServer.serve(requestPath: "/js/../index.html", rootURL: root))

        // Everything the page asks for is there, and the scripts import only what exists.
        let html = String(decoding: index.data, as: UTF8.self)
        var wanted = html.matches(of: #/(?:src|href)="(/[^"]+)"/#).map { String($0.1) }
        let scripts = try FileManager.default.subpathsOfDirectory(atPath: root.appendingPathComponent("js").path)
            .filter { $0.hasSuffix(".js") }
        XCTAssertTrue(scripts.contains("lang/en.js") && scripts.contains("lang/nl.js"))
        for name in scripts {
            let code = try String(contentsOf: root.appendingPathComponent("js/\(name)"), encoding: .utf8)
            let folder = "/js/" + name.split(separator: "/").dropLast().map { $0 + "/" }.joined()
            wanted += code.matches(of: #/(?:from |import\()'\./([^']+)'/#).map { folder + String($0.1) }
        }
        XCTAssertGreaterThan(wanted.count, 15)
        for path in Set(wanted) { XCTAssertNotNil(StaticFileServer.serve(requestPath: path, rootURL: root), path) }

        // Byte range helper sanity
        XCTAssertEqual(LibraryShareServer.parseByteRange("bytes=0-3", totalSize: 10), 0..<4)
        XCTAssertEqual(LibraryShareServer.parseByteRange("bytes=6-", totalSize: 10), 6..<10)
        XCTAssertEqual(LibraryShareServer.parseByteRange("bytes=-4", totalSize: 10), 6..<10)
        XCTAssertNil(LibraryShareServer.parseByteRange("bytes=20-30", totalSize: 10))
    }

    func testShareServerAuthExemptsLivezOnly() {
        let prev = LibraryShareServer.enforceToken
        LibraryShareServer.enforceToken = true
        defer { LibraryShareServer.enforceToken = prev }

        XCTAssertNil(LibraryShareServer.authorize(method: "GET", path: "/api/livez", header: "Host: example.com\r\n", loopback: false, peerIP: "203.0.113.10"))
        let deniedHealth = LibraryShareServer.authorize(method: "GET", path: "/api/health", header: "Host: example.com\r\n", loopback: false, peerIP: "203.0.113.10")
        XCTAssertEqual(deniedHealth?.0, "401 Unauthorized")
    }

    /// MacStatus can judge discoveries and start jobs; nothing that plays, commands or reads settings comes along.
    func testDashboardRoutesOpenOnlyTheseActions() {
        XCTAssertEqual(LibraryShareServer.dashboardRoute(method: "POST", path: "/api/discovery/accept"), "/discovery/accept")
        XCTAssertEqual(LibraryShareServer.dashboardRoute(method: "POST", path: "/api/discovery/reject"), "/discovery/reject")
        XCTAssertEqual(LibraryShareServer.dashboardRoute(method: "POST", path: "/api/discovery/run"), "/discovery/run")
        XCTAssertEqual(LibraryShareServer.dashboardRoute(method: "POST", path: "/api/system/tasks/discover-weekly/run"),
                       "/system/tasks/discover-weekly/run")
        for path in ["/api/discovery/play", "/api/discovery/playlist", "/api/discovery/run-status", "/api/discovery/accept/x",
                     "/api/command", "/api/settings", "/api/system/tasks", "/api/system/tasks//run",
                     "/api/system/tasks/a/b/run", "/api/system/tasks/a/stop", "/discovery/accept"] {
            XCTAssertNil(LibraryShareServer.dashboardRoute(method: "POST", path: path), path)
        }
        XCTAssertNil(LibraryShareServer.dashboardRoute(method: "GET", path: "/api/discovery/run"))
    }

    func testTrustedLoopbackAPIMutationsRespectHostOriginAndFlag() {
        let prevEnforce = LibraryShareServer.enforceToken
        let prevTrust = UserDefaults.standard.object(forKey: TrustedNetwork.key)
        LibraryShareServer.enforceToken = true
        defer {
            LibraryShareServer.enforceToken = prevEnforce
            UserDefaults.standard.set(prevTrust, forKey: TrustedNetwork.key)
        }

        TrustedNetwork.enabled = true
        XCTAssertNil(LibraryShareServer.authorize(
            method: "POST", path: "/api/feedback",
            header: "POST /api/feedback HTTP/1.1\r\nHost: 127.0.0.1:5765\r\n",
            loopback: true, peerIP: "127.0.0.1"
        ))
        // A *.ts.net Host from loopback without the Tailscale Serve headers may be Funnel or any proxy: it needs a token
        // (it used to be let in; Audit4SecurityTests covers the Serve case with its headers).
        XCTAssertEqual(LibraryShareServer.authorize(
            method: "POST", path: "/api/feedback",
            header: "POST /api/feedback HTTP/1.1\r\nHost: mac-mini.example.ts.net:5765\r\n",
            loopback: true, peerIP: "127.0.0.1"
        )?.0, "401 Unauthorized")
        XCTAssertEqual(LibraryShareServer.authorize(
            method: "POST", path: "/api/feedback",
            header: "POST /api/feedback HTTP/1.1\r\nHost: 127.0.0.1:5765\r\nOrigin: https://evil.example\r\n",
            loopback: true, peerIP: "127.0.0.1"
        )?.0, "401 Unauthorized")
        XCTAssertEqual(LibraryShareServer.authorize(
            method: "POST", path: "/api/feedback",
            header: "POST /api/feedback HTTP/1.1\r\nHost: evil.example\r\n",
            loopback: true, peerIP: "127.0.0.1"
        )?.0, "401 Unauthorized")
        XCTAssertEqual(LibraryShareServer.authorize(
            method: "POST", path: "/command",
            header: "POST /command HTTP/1.1\r\nHost: 127.0.0.1:5767\r\n",
            loopback: true, peerIP: "127.0.0.1"
        )?.0, "401 Unauthorized")
        XCTAssertEqual(LibraryShareServer.authorize(
            method: "GET", path: "/settings",
            header: "GET /settings HTTP/1.1\r\nHost: 127.0.0.1:5767\r\n",
            loopback: true, peerIP: "127.0.0.1"
        )?.0, "401 Unauthorized")

        TrustedNetwork.enabled = false
        XCTAssertEqual(LibraryShareServer.authorize(
            method: "POST", path: "/api/feedback",
            header: "POST /api/feedback HTTP/1.1\r\nHost: 127.0.0.1:5765\r\n",
            loopback: true, peerIP: "127.0.0.1"
        )?.0, "401 Unauthorized")
    }

    func testWebAliasPortListensOnLoopbackAndSupportsHEAD() async throws {
        let prevToken = LibraryShareServer.cachedToken
        LibraryShareServer.cachedToken = "test-token"
        defer { LibraryShareServer.cachedToken = prevToken }

        let server = LibraryShareServer(
            port: 47691,
            webPort: 47692,
            database: db,
            advertise: false,
            bridge: AnalyzerBridge(webAppRootURL: WebAppBundle.rootURL)
        )
        try server.start()
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(300))

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 3
        cfg.timeoutIntervalForResource = 5
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        let livezURL = URL(string: "http://127.0.0.1:47692/api/livez")!
        let (livezData, livezResp) = try await session.data(from: livezURL)
        XCTAssertEqual((livezResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(decoding: livezData, as: UTF8.self).contains("\"ok\""))

        var headReq = URLRequest(url: URL(string: "http://127.0.0.1:47692/")!)
        headReq.httpMethod = "HEAD"
        let (headData, headResp) = try await session.data(for: headReq)
        let http = try XCTUnwrap(headResp as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertTrue((http.value(forHTTPHeaderField: "Content-Type") ?? "").hasPrefix("text/html"))
        XCTAssertTrue(headData.isEmpty)

        // Ensure themes, bundled OFL fonts, boot script, and new ES6 modules are actually routed (not just present in bundle).
        let expectedAssets: [(String, String)] = [
            ("/themes.css", "text/css"),
            ("/icons/icon.svg", "image/svg+xml"),
            ("/fonts/InstrumentSans-11aa49.woff2", "font/woff2"),
            ("/fonts/Jost-80724b.woff2", "font/woff2"),
            ("/fonts/SplineSansMono-850940.woff2", "font/woff2"),
            ("/js/boot.js", "application/javascript"),
            ("/js/discover.js", "application/javascript"),
            ("/js/analyzer.js", "application/javascript"),
            ("/js/nowplaying.js", "application/javascript"),
            ("/js/galaxy.js", "application/javascript"),
        ]
        // Security headers on HTML responses
        XCTAssertEqual(http.value(forHTTPHeaderField: "X-Content-Type-Options"), "nosniff")
        XCTAssertEqual(http.value(forHTTPHeaderField: "X-Frame-Options"), "DENY")
        XCTAssertEqual(http.value(forHTTPHeaderField: "Referrer-Policy"), "no-referrer")
        XCTAssertEqual(http.value(forHTTPHeaderField: "Cross-Origin-Opener-Policy"), "same-origin")
        XCTAssertEqual(http.value(forHTTPHeaderField: "Cross-Origin-Resource-Policy"), "same-origin")
        XCTAssertNotNil(http.value(forHTTPHeaderField: "Content-Security-Policy"))
        XCTAssertTrue((http.value(forHTTPHeaderField: "Content-Security-Policy") ?? "").contains("script-src 'self'"))

        // Cross-site mutating request must be rejected with 403
        var crossSiteReq = URLRequest(url: URL(string: "http://127.0.0.1:47692/api/analyzer/action")!)
        crossSiteReq.httpMethod = "POST"
        crossSiteReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        crossSiteReq.setValue("cross-site", forHTTPHeaderField: "Sec-Fetch-Site")
        crossSiteReq.httpBody = Data(#"{"action":"pause_all"}"#.utf8)
        let (_, crossResp) = try await session.data(for: crossSiteReq)
        XCTAssertEqual((crossResp as? HTTPURLResponse)?.statusCode, 403)

        // Human-readable ListenBrainz HTTP error formatting
        XCTAssertEqual(ListenBrainzRecsError.httpStatus(503, path: "/").localizedDescription,
                       "ListenBrainz is temporarily unavailable (HTTP 503). Keeping previous picks.")
        XCTAssertEqual(ListenBrainzRecsError.httpStatus(429, path: "/").localizedDescription,
                       "ListenBrainz rate limit reached (HTTP 429). Will retry automatically.")
        for (assetPath, mimePrefix) in expectedAssets {
            var req = URLRequest(url: URL(string: "http://127.0.0.1:47692\(assetPath)")!)
            req.httpMethod = "HEAD"
            let (data, resp) = try await session.data(for: req)
            let assetHTTP = try XCTUnwrap(resp as? HTTPURLResponse)
            XCTAssertEqual(assetHTTP.statusCode, 200, "Expected 200 for \(assetPath)")
            XCTAssertTrue((assetHTTP.value(forHTTPHeaderField: "Content-Type") ?? "").hasPrefix(mimePrefix),
                          "Expected \(mimePrefix) for \(assetPath), got \(assetHTTP.value(forHTTPHeaderField: "Content-Type") ?? "nil")")
            XCTAssertTrue(data.isEmpty)
        }
    }

    func testAnalyzerOverviewActionAndDevicesRoutes() async throws {
        // Empty bridge returns available: false and 503 on action
        let emptyRouter = UnifiedAPIRouter(database: db, bridge: .empty, runLog: logStore)
        let ovEmpty = await emptyRouter.handle(method: "GET", path: "/api/analyzer/overview", target: "/api/analyzer/overview", body: Data())
        XCTAssertEqual(ovEmpty?.0, "200 OK")
        let emptyObj = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(ovEmpty?.1)) as? [String: Any])
        XCTAssertEqual(emptyObj["available"] as? Bool, false)

        let actUnavailable = await emptyRouter.handle(
            method: "POST", path: "/api/analyzer/action", target: "/api/analyzer/action",
            body: Data(#"{"action":"start_pipeline"}"#.utf8)
        )
        XCTAssertEqual(actUnavailable?.0, "503 Service Unavailable")

        // Injected bridge handles overview + action validation
        final class Capture: @unchecked Sendable {
            var lastAction: String?
        }
        let cap = Capture()
        let richBridge = AnalyzerBridge(
            analyzerOverview: {
                ["available": true, "feature_port": 5766, "share_port": 5767, "is_serving": true, "local_addresses": ["192.168.1.10"]]
            },
            analyzerAction: { action, _ in
                cap.lastAction = action
                return ["ok": true, "action": action]
            }
        )
        let richRouter = UnifiedAPIRouter(database: db, bridge: richBridge, runLog: logStore)

        let ov = await richRouter.handle(method: "GET", path: "/api/analyzer/overview", target: "/api/analyzer/overview", body: Data())
        XCTAssertEqual(ov?.0, "200 OK")
        let ovObj = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(ov?.1)) as? [String: Any])
        XCTAssertEqual(ovObj["available"] as? Bool, true)
        XCTAssertEqual(ovObj["feature_port"] as? Int, 5766)

        let badAct = await richRouter.handle(method: "POST", path: "/api/analyzer/action", target: "/api/analyzer/action", body: Data("{}".utf8))
        XCTAssertEqual(badAct?.0, "400 Bad Request")

        let goodAct = await richRouter.handle(
            method: "POST", path: "/api/analyzer/action", target: "/api/analyzer/action",
            body: Data(#"{"action":"pause_all"}"#.utf8)
        )
        XCTAssertEqual(goodAct?.0, "200 OK")
        XCTAssertEqual(cap.lastAction, "pause_all")

        let prevTrust = TrustedNetwork.enabled
        let prevEnforce = LibraryShareServer.enforceToken
        defer {
            TrustedNetwork.enabled = prevTrust
            LibraryShareServer.enforceToken = prevEnforce
        }
        let secResp = await richRouter.handle(
            method: "POST", path: "/api/analyzer/devices/security", target: "/api/analyzer/devices/security",
            body: Data(#"{"trust_home_network":false,"enforce_token":true}"#.utf8)
        )
        XCTAssertEqual(secResp?.0, "200 OK")
        XCTAssertFalse(TrustedNetwork.enabled)
        XCTAssertTrue(LibraryShareServer.enforceToken)

        let devResp = await richRouter.handle(method: "GET", path: "/api/analyzer/devices", target: "/api/analyzer/devices", body: Data())
        XCTAssertEqual(devResp?.0, "200 OK")
        let devObj = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(devResp?.1)) as? [String: Any])
        XCTAssertEqual(devObj["feature_port"] as? Int, 5766)
        XCTAssertNil(devObj["master_token"])
        XCTAssertNil(devObj["token"])
    }

    func testRoonSeekValidationAndDisconnectedHandling() async throws {
        func post(_ body: [String: Any]) async throws -> String {
            let data = try JSONSerialization.data(withJSONObject: body)
            let answer = await router.handle(method: "POST", path: "/api/roon/seek", target: "/api/roon/seek", body: data)
            return try XCTUnwrap(answer).0
        }
        let missingZone = try await post(["seconds": 30])
        XCTAssertEqual(missingZone, "400 Bad Request")
        let missingSeconds = try await post(["zone_id": "zone-1"])
        XCTAssertEqual(missingSeconds, "400 Bad Request")
        let stringSeconds = try await post(["zone_id": "zone-1", "seconds": "thirty"])
        XCTAssertEqual(stringSeconds, "400 Bad Request")
        let validDisconnected = try await post(["zone_id": "zone-1", "how": "absolute", "seconds": 42.5])
        XCTAssertEqual(validDisconnected, "503 Service Unavailable")
    }

    #if canImport(Darwin)
    /// Regression test for thread-pool starvation: holding 80 keep-alive connections open on `webPort`
    /// must not block additional requests on either `webPort` or the primary port.
    func testWebAliasHandles80ConcurrentKeepAliveConnectionsWithoutStarvation() async throws {
        let prevToken = LibraryShareServer.cachedToken
        LibraryShareServer.cachedToken = "test-token"
        defer { LibraryShareServer.cachedToken = prevToken }

        let primaryPort: UInt16 = 47693
        let aliasPort: UInt16 = 47694
        let server = LibraryShareServer(
            port: primaryPort,
            webPort: aliasPort,
            database: db,
            advertise: false,
            bridge: AnalyzerBridge(webAppRootURL: WebAppBundle.rootURL)
        )
        try server.start()
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(300))

        func openKeepAlive(port: UInt16) -> Int32 {
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { return -1 }
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            addr.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
            let ok = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard ok == 0 else { Darwin.close(fd); return -1 }
            let req = Data("GET /api/livez HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nConnection: keep-alive\r\n\r\n".utf8)
            _ = req.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            return fd
        }

        var fds: [Int32] = []
        defer { for fd in fds where fd >= 0 { Darwin.close(fd) } }
        for _ in 0..<80 {
            let fd = openKeepAlive(port: aliasPort)
            XCTAssertGreaterThanOrEqual(fd, 0, "Expected keep-alive socket connect to succeed on :\(aliasPort)")
            fds.append(fd)
        }
        try await Task.sleep(for: .milliseconds(250))

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 2
        cfg.timeoutIntervalForResource = 2
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        let (_, aliasResp) = try await session.data(from: URL(string: "http://127.0.0.1:\(aliasPort)/api/livez")!)
        XCTAssertEqual((aliasResp as? HTTPURLResponse)?.statusCode, 200)
        let (_, mainResp) = try await session.data(from: URL(string: "http://127.0.0.1:\(primaryPort)/health")!)
        XCTAssertEqual((mainResp as? HTTPURLResponse)?.statusCode, 200)
    }
    #endif
}
