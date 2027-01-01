import XCTest
@testable import RoonSageCore

@MainActor
final class MixStudioTests: XCTestCase {
    /// A server that does what the test tells it, including dropping the connection.
    private final class FakeServer: MixServing, @unchecked Sendable {
        var frames = ""
        var dropsConnection = false
        var statuses: [UnifiedServerClient.MixStatusDTO] = []
        var statusFailures = 0
        var requests: [SmartMixGenerator.GenerateRequest] = []
        var statusKeys: [String] = []
        var result = ""

        func streamGenerate(_ request: SmartMixGenerator.GenerateRequest, runKey: String,
                            onEvent: @escaping @Sendable (UnifiedServerClient.SSEEvent) async -> Void) async throws {
            requests.append(request)
            var parser = SSEParser()
            for byte in Data(frames.utf8) { if let event = parser.feed(byte) { await onEvent(event) } }
            if dropsConnection { throw URLError(.networkConnectionLost) }
        }

        func fetchMixStatus(runKey: String) async throws -> UnifiedServerClient.MixStatusDTO {
            statusKeys.append(runKey)
            if statusFailures > 0 { statusFailures -= 1; throw URLError(.notConnectedToInternet) }
            return statuses.isEmpty ? .init(state: "unknown") : statuses.removeFirst()
        }

        func fetchResultDetail(id: String) async throws -> UnifiedServerClient.ResultSummaryDTO {
            try JSONDecoder().decode(UnifiedServerClient.ResultSummaryDTO.self, from: Data(result.utf8))
        }
    }

    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() async throws {
        suite = "mixstudio-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func studio(_ server: FakeServer) -> MixStudio {
        MixStudio(server: server, defaults: defaults, pause: .milliseconds(1))
    }

    private func frame(_ event: String, _ data: [String: Any]) -> String {
        String(decoding: UnifiedAPIRouter.formatSSE(event: event, data: data), as: UTF8.self)
    }

    private func track(_ n: Int) -> [String: Any] { ["rating_key": "plex::\(n)", "title": "T\(n)", "artist": "A\(n)"] }

    private func wholeMix() -> String {
        frame("estimate", ["low_s": 40.0, "high_s": 95.0])
            + frame("progress", ["step": "fetching"]) + frame("progress", ["step": "ai_working"])
            + frame("narrative", ["playlist_title": "Zondag", "narrative": "Een rustig begin.", "ai": true, "note": NSNull()])
            + frame("tracks", ["batch": [track(1), track(2)], "index": 0]) + frame("tracks", ["batch": [track(3)], "index": 5])
            + frame("complete", ["result_id": "r1", "track_count": 3])
    }

    private let saved = """
    {"id":"r9","result_type":"mix","title":"Later","subtitle":"Het verhaal","prompt":"jazz","track_count":1,\
    "snapshot_json":"[{\\"rating_key\\":\\"plex::9\\",\\"title\\":\\"T\\",\\"artist\\":\\"A\\"}]",\
    "request_json":"{\\"track_count\\":40,\\"keep_keys\\":[\\"plex::1\\"]}","art_key":null,"created_at":"2027-01-01T00:00:00Z"}
    """

    func testEveryEventArrivesSeparately() {
        var parser = SSEParser()
        let text = ": ping\n\nevent: progress\r\ndata: {\"a\":1}\r\n\r\nevent: complete\ndata: {\"b\":\ndata: 2}\n\ndata: {}"
        var events = Data(text.utf8).compactMap { parser.feed($0) }
        if let last = parser.finish() { events.append(last) }
        XCTAssertEqual(events.map(\.event), ["progress", "complete"])
        XCTAssertEqual(events.map { String(decoding: $0.json, as: UTF8.self) }, ["{\"a\":1}", "{\"b\":\n2}"])
    }

    func testMixArrivesComplete() async {
        let server = FakeServer()
        server.frames = wholeMix()
        let studio = studio(server)
        studio.make(.init(prompt: "zondag"))
        XCTAssertTrue(studio.isMaking)
        await studio.settled()
        XCTAssertFalse(studio.isMaking)
        XCTAssertNil(studio.problem)
        XCTAssertEqual(studio.mix?.title, "Zondag")
        XCTAssertEqual(studio.mix?.story, "Een rustig begin.")
        XCTAssertEqual(studio.mix?.tracks.map(\.ratingKey), ["plex::1", "plex::2", "plex::3"])
        XCTAssertEqual(studio.mix?.resultID, "r1")
        XCTAssertEqual(studio.usual, 40...95)
        XCTAssertEqual(studio.step, .choosing)
        XCTAssertTrue(server.statusKeys.isEmpty)
    }

    func testALockedPhoneStillGetsItsMix() async {
        let server = FakeServer()
        server.frames = frame("progress", ["step": "searching"])
        server.dropsConnection = true
        server.statusFailures = 2
        server.statuses = [.init(state: "running", step: "matching"), .init(state: "done", resultID: "r9")]
        server.result = saved
        let studio = studio(server)
        studio.make(.init(prompt: "jazz"))
        await studio.settled()
        XCTAssertNil(studio.problem)
        XCTAssertEqual(studio.mix?.title, "Later")
        XCTAssertEqual(studio.mix?.story, "Het verhaal")
        XCTAssertEqual(studio.mix?.request?.trackCount, 40)
        XCTAssertNil(studio.mix?.request?.keepKeys)
        XCTAssertEqual(studio.step, .matching)
        XCTAssertEqual(Set(server.statusKeys).count, 1)
        XCTAssertNotNil(MixProgress.validKey(server.statusKeys[0]), "the server must accept the key")
    }

    func testAMixIsFoundBackAfterTheAppWasClosed() async {
        defaults.set("aaaaaaaaaaaaaaaaaaaaaaaa", forKey: "mix.run.key")
        defaults.set(Date().timeIntervalSince1970 - 60, forKey: "mix.run.started")
        let server = FakeServer()
        server.statuses = [.init(state: "done", resultID: "r9")]
        server.result = saved
        let studio = studio(server)
        studio.resume()
        await studio.settled()
        XCTAssertEqual(studio.mix?.resultID, "r9")
        studio.resume()
        XCTAssertFalse(studio.isMaking, "a finished mix is not fetched again")
    }

    func testAnOldRunIsForgotten() {
        defaults.set("aaaaaaaaaaaaaaaaaaaaaaaa", forKey: "mix.run.key")
        defaults.set(Date().timeIntervalSince1970 - 7200, forKey: "mix.run.started")
        let studio = studio(FakeServer())
        studio.resume()
        XCTAssertFalse(studio.isMaking)
        XCTAssertNil(defaults.string(forKey: "mix.run.key"))
    }

    func testProblemsAreTold() async {
        let server = FakeServer()
        server.frames = frame("error", ["message": "De AI antwoordt niet."])
        let studio = studio(server)
        studio.make(.init(prompt: "x"))
        await studio.settled()
        XCTAssertEqual(studio.problem, .server("De AI antwoordt niet."))
        XCTAssertTrue(studio.canRetry)

        server.frames = ""
        studio.retry()
        await studio.settled()
        XCTAssertEqual(studio.problem, .lost, "the server does not know the run any more")
        XCTAssertEqual(server.requests.count, 2)
    }

    func testAServerThatIsNotThereIsSaidSoon() async {
        let server = FakeServer()
        server.dropsConnection = true
        server.statusFailures = 50
        let studio = studio(server)
        studio.make(.init(prompt: "x"))
        await studio.settled()
        guard case .server = studio.problem else { return XCTFail("\(String(describing: studio.problem))") }
        XCTAssertEqual(server.statusKeys.count, 2)
    }

    func testAdjustingKeepsAndLeavesOut() async {
        let server = FakeServer()
        server.frames = wholeMix()
        let studio = studio(server)
        studio.make(.init(prompt: "zondag"))
        await studio.settled()
        studio.toggleKept("plex::1")
        studio.remove("plex::2")
        XCTAssertEqual(studio.mix?.tracks.count, 2)
        studio.adjust("iets rustiger")
        await studio.settled()
        XCTAssertEqual(server.requests.last?.prompt, "zondag. iets rustiger")
        XCTAssertEqual(server.requests.last?.keepKeys, ["plex::1"])
        XCTAssertEqual(server.requests.last?.leaveOutKeys, ["plex::2"])
        XCTAssertEqual(studio.kept, ["plex::1"])
    }

    func testServerWordsAreShownAndNotRawJSON() {
        func text(_ code: Int, _ body: String) -> String { UnifiedServerError.badStatus(code, body).localizedDescription }
        XCTAssertEqual(text(404, "{\"error\":\"Deze sfeer bestaat niet.\"}"), "Deze sfeer bestaat niet.")
        XCTAssertFalse(text(500, "<html>").contains("<"))
        XCTAssertFalse(text(401, "{\"error\":\"unauthorized\"}").contains("unauthorized"))
    }

    func testThePictureTokenOnlyGoesToTheOwnServer() throws {
        // Its own Keychain service: the real one holds this Mac's own key and asks for permission.
        KeychainStore.serviceOverride = "roonsage.tests.mixstudio.\(UUID().uuidString)"
        defer { KeychainStore.delete(key: "share_token"); KeychainStore.serviceOverride = nil }
        let old = UserDefaults.standard.string(forKey: "library_import_url")
        defer { UserDefaults.standard.set(old, forKey: "library_import_url") }
        UserDefaults.standard.set("http://10.0.0.2:5767", forKey: "library_import_url")
        let client = UnifiedServerClient()
        let url = try XCTUnwrap(client.artURL("plex::12/3", size: 300))
        XCTAssertEqual(url.absoluteString, "http://10.0.0.2:5767/api/art/plex%3A%3A12%2F3?size=300&width=300")
        let field = LibraryShareServer.tokenHeader
        XCTAssertNotNil(client.imageRequest(for: url).value(forHTTPHeaderField: field))
        for other in ["http://10.0.0.3:5767/api/art/1", "https://10.0.0.2:5767/api/art/1", "http://10.0.0.2:9330/api/art/1", "http://10.0.0.2:5767/api/image/1"] {
            XCTAssertNil(client.imageRequest(for: try XCTUnwrap(URL(string: other))).value(forHTTPHeaderField: field), other)
        }
    }
}
