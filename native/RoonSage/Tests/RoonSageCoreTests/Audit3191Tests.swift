import AudioAnalysis
import Foundation
@testable import RoonSageCore
import XCTest

/// The faults found in the audit of 3.19.0, one test per promise.
final class Audit3191Tests: XCTestCase {

    // MARK: - Queues

    private func track(_ title: String) -> TrackRecord {
        TrackRecord(id: "id-\(title)", title: title, artist: "Artist")
    }

    private actor Played {
        private(set) var calls: [String] = []
        func add(_ title: String, _ action: String) { calls.append("\(action):\(title)") }
    }
    private struct Refused: Error {}

    @MainActor
    func testANewAlbumStopsTheQueueOfTheOldOne() async {
        let client = RoonClient(demoMode: true)
        let played = Played()
        let old = client.beginQueueLoad(zoneID: "z")
        let failed = await client.addInOrder(["a1", "a2", "a3"].map(track), action: "queue", load: old) { track, action in
            await played.add(track.title, action)
            if track.title == "a1" { _ = await client.beginQueueLoad(zoneID: "z") }
        }
        XCTAssertNil(failed, "replaced, which is not a failure")
        let calls = await played.calls
        XCTAssertEqual(calls, ["queue:a1"])
    }

    @MainActor
    func testAnotherZoneKeepsItsQueue() async {
        let client = RoonClient(demoMode: true)
        let load = client.beginQueueLoad(zoneID: "kitchen")
        _ = client.beginQueueLoad(zoneID: "bedroom")
        XCTAssertTrue(client.isCurrent(load))
    }

    @MainActor
    func testPlayingStartsWithTheFirstTrackRoonKnows() async {
        let client = RoonClient(demoMode: true)
        let played = Played()
        let start = await client.startFirst(["gone", "b", "c"].map(track), load: client.beginQueueLoad(zoneID: "z")) { track, action in
            if track.title == "gone" { throw Refused() }
            await played.add(track.title, action)
        }
        guard case .started(let rest, let failed) = start else { return XCTFail("not started: \(start)") }
        XCTAssertEqual(rest.map(\.title), ["c"])
        XCTAssertEqual(failed, 1)
        let calls = await played.calls
        XCTAssertEqual(calls, ["play_now:b"])
    }

    // MARK: - Remote commands

    @MainActor
    func testACommandThatFailsIsNotReportedAsDone() async throws {
        let client = RoonClient(demoMode: true)
        var command = RemoteCommand("next")
        command.zoneID = "z"
        guard case .failed(let why) = await client.applyRemoteCommand(command) else { return XCTFail("no Roon, so it cannot be done") }
        XCTAssertFalse(why.isEmpty)
        command.action = "curate"
        command.tracks = [track("a")]
        guard case .failed = await client.applyRemoteCommand(command) else { return XCTFail("nothing can start without Roon") }
    }

    @MainActor
    func testUnknownOrIncompleteCommandsAreRefused() async {
        let client = RoonClient(demoMode: true)
        let unknown = await client.applyRemoteCommand(RemoteCommand("explode"))
        XCTAssertEqual(unknown, .malformed)
        let noZone = await client.applyRemoteCommand(RemoteCommand("playPause"))
        XCTAssertEqual(noZone, .malformed)
        let noJSON = await client.runRemoteCommandData(Data("nope".utf8))
        XCTAssertEqual(noJSON, .malformed)
    }

    // MARK: - Facts

    private func artistCard(type: String?, begin: Int?, end: Int? = nil) -> String {
        EnrichedFactBundle(artist: ArtistEnrichment(artistKey: "x", artistName: "X", area: "Portland", artistType: type,
                                                    beginYear: begin, endYear: end))
            .factCards(dutch: true).first { $0.kind == "artist" }?.text ?? ""
    }

    func testABirthYearIsNotTheStartOfACareer() {
        XCTAssertTrue(artistCard(type: "Person", begin: 1996).contains("(geboren in 1996)"))
        XCTAssertTrue(artistCard(type: "Person", begin: 1915, end: 1998).contains("(1915–1998)"))
        XCTAssertTrue(artistCard(type: "Group", begin: 1996).contains("(sinds 1996)"))
        XCTAssertFalse(artistCard(type: nil, begin: 1996).contains("1996"), "unknown type: we cannot tell which it is")
    }

    func testNotOnLabelIsNoLabel() {
        XCTAssertNil(DiscogsClient.realLabel("Not On Label (TYuS Self-released)"))
        XCTAssertNil(DiscogsClient.realLabel("[no label]"))
        XCTAssertEqual(DiscogsClient.realLabel("Harvest (2)"), "Harvest")
        let cards = EnrichedFactBundle(album: AlbumEnrichment(albumKey: "k", artistName: "TYuS", albumTitle: "Never Forget",
                                                              discogsLabel: "Not On Label")).factCards(dutch: true)
        XCTAssertFalse(cards.contains { $0.text.contains("Not On Label") })
        XCTAssertFalse(cards.contains { $0.kind == "release" }, "nothing left to say about the release")
    }

    // MARK: - Year story

    private let stats = YearStoryInput(
        year: 2026, totalPlays: 8465, hours: 508, distinctArtists: 1180, distinctTracks: 4707, longestStreak: 40, peakHour: 11,
        biggestDay: (date: "2026-06-12", count: 255),
        topArtists: [.init(name: "Dire Straits", plays: 510), .init(name: "Mark Knopfler", plays: 458)],
        topTracks: [.init(title: "99 Luftballons", artist: "Nena", plays: 30)],
        topGenres: [.init(name: "Pop/Rock", plays: 3737)])

    private func checked(_ headline: String, _ paragraphs: [String] = ["Je luisterde 508 uur."], highlight: String = "Wat een jaar.") -> YearStory {
        YearStoryGuard.apply(YearStory(persona: "Rockliefhebber", headline: headline, paragraphs: paragraphs,
                                       highlight: highlight, source: "Apple Intelligence"), input: stats, dutch: true)
    }

    func testAGenreDoesNotGetTheTracksOfTheWholeYear() {
        let story = checked("Pop/Rock domineerde met 3737 plays en 4707 tracks")
        XCTAssertEqual(story.headline, "2026 draaide om Dire Straits")
        XCTAssertEqual(checked("Pop/Rock domineerde met 3.737 plays").headline, "Pop/Rock domineerde met 3.737 plays")
    }

    func testTrueSentencesStayAndFalseOnesGo() {
        let story = checked("Een jaar vol gitaren", [
            "Dire Straits stond bovenaan met 510 keer, gevolgd door Mark Knopfler met 458. Dire Straits hoorde je 8465 keer.",
            "Je draaide 99 Luftballons 30 keer. Op 12 juni waren het er 255.",
        ])
        XCTAssertEqual(story.paragraphs, [
            "Dire Straits stond bovenaan met 510 keer, gevolgd door Mark Knopfler met 458.",
            "Je draaide 99 Luftballons 30 keer. Op 12 juni waren het er 255.",
        ])
        XCTAssertEqual(story.source, "Apple Intelligence")
    }

    func testAStoryWithNothingTrueIsReplacedByTheStats() {
        let story = checked("Kop", ["Je hoorde 123456 nummers."], highlight: "Dat waren 77 dagen.")
        XCTAssertEqual(story.source, "RoonSage")
        XCTAssertTrue(story.paragraphs[0].contains("8465"))
        XCTAssertTrue(story.highlight.contains("40"))
    }

    // MARK: - Local time

    /// SQLite reads the zone from the C library, so the test sets it there.
    private func inAmsterdam(_ body: () async throws -> Void) async throws {
        let before = getenv("TZ").map { String(cString: $0) }
        setenv("TZ", "Europe/Amsterdam", 1); tzset()
        defer {
            if let before { setenv("TZ", before, 1) } else { unsetenv("TZ") }
            tzset()
        }
        try await body()
    }

    private func database() throws -> DatabaseManager {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rs-audit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return try DatabaseManager(url: dir.appendingPathComponent("test.db"))
    }

    func testPlaysCountForTheListenersOwnDayHourAndYear() async throws {
        try await inAmsterdam {
            let db = try database()
            try await db.appendImportedListens([
                .init(title: "Summer", artist: "A", album: nil, playedAt: "2026-07-01T22:30:00Z"),      // 2 July, 00:30
                .init(title: "New Year", artist: "A", album: nil, playedAt: "2025-12-31T23:30:00Z"),    // 1 January 2026, 00:30
            ], source: "test", zoneName: "Test")

            let web = await db.yearInReviewWeb(year: 2026)
            XCTAssertEqual(web["total_plays"] as? Int, 2)
            XCTAssertEqual((web["daily"] as? [[String: Any]])?.compactMap { $0["date"] as? String }, ["2026-01-01", "2026-07-02"])
            XCTAssertEqual(web["peak_hour"] as? Int, 0)

            let native = try await db.yearInReview(year: 2026)
            XCTAssertEqual(native.totalPlays, 2)
            XCTAssertEqual(native.playsByHour[0], 2)
            let taste = try await db.tasteAnalysis()
            XCTAssertEqual(taste.peakHour, 0)

            let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-07-01T22:10:00Z"))   // 2 July here
            let sameDay = try await db.onThisDay(now: now)
            XCTAssertEqual(sameDay.map(\.title), ["Summer"])
        }
    }

    // MARK: - Who may change what

    func testGuestsPlayMusicButDoNotManage() {
        for (method, path) in [("GET", "/system/notifications"), ("POST", "/system/notifications/test"), ("DELETE", "/api/schedules/1"),
                               ("PATCH", "/api/schedules/1"), ("POST", "/api/schedules"), ("DELETE", "/api/results/1"),
                               ("POST", "/api/history/import"), ("POST", "/api/config")] {
            XCTAssertTrue(LibraryShareServer.isManagement(method: method, path: path), "\(method) \(path)")
        }
        for (method, path) in [("POST", "/api/roon/control"), ("POST", "/api/feedback"), ("POST", "/api/schedules/1/run"),
                               ("GET", "/api/schedules"), ("GET", "/api/config"), ("POST", "/command")] {
            XCTAssertFalse(LibraryShareServer.isManagement(method: method, path: path), "\(method) \(path)")
        }
    }

    func testNotificationAddressesMustBeWebAddresses() {
        XCTAssertTrue(NotificationDestination(kind: .ntfy, url: "https://ntfy.sh/topic").hasValidURL)
        for bad in ["", "ntfy", "file:///etc/passwd", "https://"] {
            XCTAssertFalse(NotificationDestination(kind: .webhook, url: bad).hasValidURL, bad)
        }
    }

    func testTheSoulSyncKeyStaysWithItsAddress() {
        func check(_ d: [String: Any], known: String? = "http://nas:8009") -> (allowed: Bool, origin: String?) {
            SoulSyncKeyBinding.check(d, currentURL: "http://nas:8009/mcp", known: known, hasKey: true)
        }
        XCTAssertFalse(check(["soulsync_url": "http://evil.example"]).allowed)
        XCTAssertFalse(check(["soulsync_url": "http://evil.example"], known: nil).allowed)
        XCTAssertTrue(check(["soulsync_url": "http://nas:8009"]).allowed)
        XCTAssertTrue(check([:]).allowed)
        XCTAssertTrue(check(["soulsync_url": ""]).allowed)
        let moved = check(["soulsync_url": "http://new:1", "soulsync_api_key": "k"])
        XCTAssertTrue(moved.allowed)
        XCTAssertEqual(moved.origin, "http://new:1")
    }

    func testScheduleTimesAreChecked() {
        XCTAssertTrue(UnifiedAPIRouter.validTime(frequency: "weekly", hour: 23, weekday: 6))
        XCTAssertFalse(UnifiedAPIRouter.validTime(frequency: "weekly", hour: 24, weekday: 6))
        XCTAssertFalse(UnifiedAPIRouter.validTime(frequency: "hourly", hour: 1, weekday: 1))
    }

    // MARK: - The web page

    func testOnlyTheEmptyPageIsOpenToAnUnknownDevice() {
        func denied(_ method: String, _ path: String) -> Bool {
            LibraryShareServer.authorize(method: method, path: path, header: "\(method) \(path) HTTP/1.1\r\nHost: example.com\r\n",
                                         loopback: false, peerIP: "203.0.113.77") != nil
        }
        for path in ["/", "/themes.css", "/js/app.js", "/css/base.css", "/icons/icon-192.png", "/fonts/a.woff2"] {
            XCTAssertFalse(denied("GET", path), path)
            XCTAssertTrue(denied("POST", path), path)
        }
        for path in ["/api/config", "/api/events", "/settings", "/events", "/library", "/jsx", "/api/js/app.js"] {
            XCTAssertTrue(denied("GET", path), path)
        }
    }

    func testOnlyFontsAreKeptForGood() {
        func cache(_ path: String, _ type: String, _ status: String = "200 OK") -> String {
            LibraryShareServer.cacheControl(requestHeader: "GET \(path) HTTP/1.1\r\n", ctype: type, status: status)
        }
        XCTAssertTrue(cache("/fonts/a.woff2", "font/woff2").contains("immutable"))
        XCTAssertEqual(cache("/js/app.js", "application/javascript"), "private, no-cache")
        XCTAssertEqual(cache("/fonts/gone.woff2", "font/woff2", "404 Not Found"), "private, no-cache")
        XCTAssertEqual(cache("/settings", "application/json"), "no-store")
    }

    func testAnswersAreInTheLanguageOfThePage() {
        XCTAssertEqual(ServerText.language(of: "GET / HTTP/1.1\r\nX-RoonSage-Lang: en\r\n"), false)
        XCTAssertNil(ServerText.language(of: "GET / HTTP/1.1\r\n"))
        ServerText.$requestDutch.withValue(false) {
            XCTAssertEqual(RoonControlError.notConnected.localizedDescription, "Not connected to Roon.")
        }
        ServerText.$requestDutch.withValue(true) {
            XCTAssertEqual(RoonControlError.notConnected.localizedDescription, "Geen verbinding met Roon.")
        }
    }

    /// The page only wants to hear that something changed; the full snapshot goes out every 1.5 seconds.
    func testAPageGetsChangesWithoutTheSnapshots() async throws {
        actor Frames {
            private(set) var events: [String] = []
            func add(_ data: Data) { events.append(String(bytes: data.prefix(20), encoding: .utf8) ?? "") }
        }
        let hub = PlaybackEventHub(), frames = Frames()
        let id = await hub.subscribe(zone: nil, nowOnly: true) { data in Task { await frames.add(data) } }
        try await Task.sleep(for: .seconds(2))
        await hub.unsubscribe(id)
        let events = await frames.events
        XCTAssertTrue(events.contains { $0.hasPrefix("event: roon_now") }, "\(events)")
        XCTAssertFalse(events.contains { $0.hasPrefix("event: playback") }, "\(events)")
    }

    // MARK: - Sound scenes

    func testFilmMusicIsNotAGroovyClassicalScene() {
        XCTAssertEqual(UnifiedAPIRouter.sceneGenre(["Classical", "Stage & Screen"]), "Stage & Screen")
        XCTAssertEqual(UnifiedAPIRouter.sceneGenre(["Classical"]), "Classical")
        XCTAssertNil(UnifiedAPIRouter.sceneGenre([]))
        XCTAssertEqual(UnifiedAPIRouter.sceneMood(energy: 0.5, genre: "Classical"), "Flowing")
        XCTAssertEqual(UnifiedAPIRouter.sceneMood(energy: 0.5, genre: "Electronic"), "Groove")
    }

    func testNewsIsSortedByDate() {
        let rss = UnifiedAPIRouter.feedDate("Tue, 29 Dec 2026 10:00:00 +0000")
        XCTAssertGreaterThan(rss, UnifiedAPIRouter.feedDate("2026-12-28T10:00:00Z"))
        XCTAssertEqual(UnifiedAPIRouter.feedDate("gisteren"), .distantPast)
    }
}
