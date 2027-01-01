import AudioAnalysis
import Foundation
import GRDB
@testable import RoonSageCore
import XCTest

/// Speed and smartness of the mix (audit 4): the per-track facts, the listen log, the weather, the sync writes, the
/// covering indexes, the health numbers, one song identity, skips and hearts, the playable flag on discover items.
final class Audit4SpeedTests: XCTestCase {
    private var tempDir: URL!
    private var db: DatabaseManager!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("roonsage-audit4speed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        db = try DatabaseManager(url: tempDir.appendingPathComponent("library.db"))
        TrackFacts.shared.reset()
    }

    override func tearDownWithError() throws {
        db = nil
        TrackFacts.shared.reset()
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func track(_ id: String, _ title: String, _ artist: String, album: String = "Album") -> UnifiedTrackMeta {
        UnifiedTrackMeta(id: id, title: title, artist: artist, album: album)
    }

    // MARK: - P3 per-track facts

    private let titles: [(String, String, String)] = [
        ("Bad (2012 Remaster)", "Michael Jackson", "Bad"), ("Bad - Live at Wembley", "Michael Jackson", "Live"),
        ("Jingle Bells", "Frank Sinatra", "Christmas Album"), ("Song (Demo)", "Band feat. Other", "Demos"),
        ("Song (Club Remix)", "A & B", "Remixes"), ("Kerstmis", "Artiest", "Kerst"), ("Plain title", "Solo", "Plain album"),
        ("Café – Édition", "Zoë & Les Amis", "Soirée"), ("", "Nobody", ""), ("Track [Radio Edit]", "X / Y", "Hits"),
    ]

    func testFactsAreTheSameAsTheDirectFunctions() {
        for (i, (title, artist, album)) in titles.enumerated() {
            let t = track("plex::\(i)", title, artist, album: album)
            // Twice: the first call fills the copy, the second reads it.
            for _ in 0..<2 {
                let f = TrackFacts.shared.facts(for: t)
                XCTAssertEqual(f.songKey, VarietyEngine.songKey(artist: artist, title: title), title)
                XCTAssertEqual(f.credited, TrackIdentity.creditedArtists(artist), title)
                XCTAssertEqual(f.outtake, TrackIdentity.looksLikeOuttake(title: title), title)
                XCTAssertEqual(f.remix, TrackIdentity.looksLikeRemix(title: title), title)
                for genres in [nil, ["Christmas"], ["Rock"]] as [Set<String>?] {
                    XCTAssertEqual(TrackFacts.shared.looksLikeHoliday(t, genres: genres),
                                   HolidayFilter.looksLikeHoliday(title: title, album: album, genres: Array(genres ?? [])), title)
                }
            }
        }
    }

    func testAChangedTrackNeverGetsTheOldAnswer() {
        XCTAssertFalse(TrackFacts.shared.facts(for: track("plex::1", "Plain", "Solo")).remix)
        XCTAssertTrue(TrackFacts.shared.facts(for: track("plex::1", "Plain (Club Remix)", "Solo")).remix)
        XCTAssertFalse(TrackFacts.shared.looksLikeHoliday(track("plex::2", "Plain", "Solo"), genres: nil))
        XCTAssertTrue(TrackFacts.shared.looksLikeHoliday(track("plex::2", "White Christmas", "Solo"), genres: nil))
    }

    func testPoolFiltersGiveTheSameResultWithTheCopyAsWithout() {
        let rows = titles.enumerated().map { track("plex::\($0.offset)", $0.element.0, $0.element.1, album: $0.element.2) }
        var scoresA: [String: Double] = [:], scoresB: [String: Double] = [:]
        let first = VarietyEngine.bestVersions(pool: rows, scores: &scoresA).kept.map(\.id)
        let second = VarietyEngine.bestVersions(pool: rows, scores: &scoresB).kept.map(\.id)
        XCTAssertEqual(first, second)
        let direct = Dictionary(grouping: rows, by: { VarietyEngine.songKey(artist: $0.artist, title: $0.title) }).count
        XCTAssertEqual(first.count, direct)
    }

    // MARK: - P5 weather

    private func weatherPayload() -> Data {
        let day = DutchSeasons.DayDate(from: Date(), timeZone: .current).isoString
        let times = (0..<24).map { String(format: "\(day)T%02d:00", $0) }
        let body: [String: Any] = ["hourly": [
            "time": times, "temperature_2m": Array(repeating: 12.0, count: 24), "precipitation": Array(repeating: 0.0, count: 24),
            "weather_code": Array(repeating: 0, count: 24), "cloud_cover": Array(repeating: 10.0, count: 24),
            "wind_speed_10m": Array(repeating: 5.0, count: 24),
        ]]
        return try! JSONSerialization.data(withJSONObject: body)
    }

    func testAFailedWeatherAnswerIsRememberedForAWhile() async {
        let calls = Counter()
        let service = WeatherService(location: (52.0, 5.0)) { _ in calls.bump(); throw URLError(.notConnectedToInternet) }
        let day = DutchSeasons.DayDate(from: Date(), timeZone: .current)
        for _ in 0..<3 {
            let w = await service.forMoment(day: day, startHour: 6, endHour: 12, label: "x")
            XCTAssertEqual(w.promptLine, "")
        }
        XCTAssertEqual(calls.value, 1, "the second and third mix must not wait for the network again")
    }

    func testAWorkingWeatherAnswerIsUsedAndKept() async {
        let calls = Counter()
        let data = weatherPayload()
        let service = WeatherService(location: (52.0, 5.0)) { req in
            calls.bump()
            return (data, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let day = DutchSeasons.DayDate(from: Date(), timeZone: .current)
        let a = await service.forMoment(day: day, startHour: 0, endHour: 24, label: "x")
        let b = await service.forMoment(day: day, startHour: 0, endHour: 24, label: "x")
        XCTAssertFalse(a.promptLine.isEmpty)
        XCTAssertEqual(a.promptLine, b.promptLine)
        XCTAssertEqual(calls.value, 1)
    }

    // MARK: - P8 sync writes

    private func plexRows(_ n: Int) -> [DatabaseManager.PlexTrackRow] {
        (1...n).map { DatabaseManager.PlexTrackRow(ratingKey: "\($0)", title: "Song \($0)", artist: "Band \($0)", album: "Album \($0)",
                                                    albumRatingKey: "a\($0)", year: 2000, filePath: "/m/\($0).flac", thumb: nil) }
    }

    private func countUpdates() async throws -> Int {
        try await db.pool.read { try Int.fetchOne($0, sql: "SELECT n FROM audit_updates") ?? 0 }
    }

    func testAnUnchangedSyncWritesNoRowsAndAChangedRowWritesOne() async throws {
        try await db.pool.write { d in
            try d.execute(sql: "CREATE TABLE audit_updates (n INTEGER)")
            try d.execute(sql: "INSERT INTO audit_updates VALUES (0)")
            try d.execute(sql: "CREATE TRIGGER audit_count AFTER UPDATE ON tracks BEGIN UPDATE audit_updates SET n = n + 1; END")
        }
        try await db.ingestPlexTracks(plexRows(50))
        let base = try await countUpdates()
        try await db.ingestPlexTracks(plexRows(50))
        let unchanged = try await countUpdates()
        XCTAssertEqual(unchanged, base, "nothing changed, so nothing may be written")

        var changed = plexRows(50)
        changed[9].title = "A new title"
        try await db.ingestPlexTracks(changed)
        let after = try await countUpdates()
        XCTAssertEqual(after, unchanged + 1)
        let stored = try await db.pool.read { try String.fetchOne($0, sql: "SELECT title FROM tracks WHERE id = 'plex::10'") }
        XCTAssertEqual(stored, "A new title")
        // The search index followed the new title.
        let hits = try await db.pool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM tracks_fts WHERE tracks_fts MATCH 'new'") }
        XCTAssertEqual(hits, 1)
    }

    func testAChangedYearStillReachesTheTable() async throws {
        try await db.ingestPlexTracks(plexRows(3))
        var rows = plexRows(3)
        rows[0].year = 1971
        try await db.ingestPlexTracks(rows)
        let year = try await db.pool.read { try Int.fetchOne($0, sql: "SELECT year FROM tracks WHERE id = 'plex::1'") }
        XCTAssertEqual(year, 1971)
    }

    // MARK: - P1 covering indexes

    private func plan(_ sql: String) async throws -> String {
        try await db.pool.read { d in
            try Row.fetchAll(d, sql: "EXPLAIN QUERY PLAN " + sql).map { ($0["detail"] as String?) ?? "" }.joined(separator: "\n")
        }
    }

    func testLibraryWideReadsUseTheIndexesInsteadOfTheBlobPages() async throws {
        let unanalysed = try await plan("""
            SELECT COUNT(*) FROM tracks WHERE NOT EXISTS (SELECT 1 FROM track_audio_features f INDEXED BY idx_taf_embedded
            WHERE f.match_key = tracks.match_key AND f.embedding IS NOT NULL)
            """)
        XCTAssertTrue(unanalysed.contains("idx_taf_embedded"), unanalysed)
        let meta = try await plan("SELECT af.bpm, af.tags FROM tracks t LEFT JOIN track_audio_features af INDEXED BY idx_taf_meta ON af.match_key = t.match_key")
        XCTAssertTrue(meta.contains("COVERING INDEX idx_taf_meta"), meta)
    }

    func testSignatureAndNumbersGiveTheSameAnswerWithTheIndexes() async throws {
        try await db.pool.write { d in
            for i in 1...20 {
                try d.execute(sql: "INSERT INTO tracks (id, title, artist, album, match_key, source) VALUES (?, ?, 'A', 'B', ?, 'plex')",
                              arguments: ["plex::\(i)", "T\(i)", "a|t\(i)"])
                if i <= 12 {
                    let v: [Float] = [Float(i), 1, 0, 0]
                    try d.execute(sql: "INSERT INTO track_audio_features (match_key, embedding) VALUES (?, ?)",
                                  arguments: ["a|t\(i)", v.withUnsafeBytes { Data($0) }])
                }
            }
        }
        let sig = await db.embeddingsSignature()
        XCTAssertEqual(sig?.count, 12)
        XCTAssertEqual(sig?.dim, 4)
        XCTAssertEqual(sig?.lastKey, "plex::9")
        let n = await db.libraryNumbers()
        XCTAssertEqual(n.plexTracks, 20)
    }

    // MARK: - P6 health

    func testAHealthyPlexLibraryIsCalledHealthy() async throws {
        try await db.pool.write { d in
            for i in 1...30 {
                try d.execute(sql: "INSERT INTO tracks (id, title, artist, album, album_key, year, match_key, source) VALUES (?, ?, 'A', 'B', ?, 2000, ?, 'plex')",
                              arguments: ["plex::\(i)", "T\(i)", "plex::alb", "a|t\(i)"])
                let v: [Float] = [Float(i), 1, 0, 0]
                try d.execute(sql: "INSERT INTO track_audio_features (match_key, embedding) VALUES (?, ?)", arguments: ["a|t\(i)", v.withUnsafeBytes { Data($0) }])
            }
            // Rows of another source that no mix can use, without sound data, with no year, and a compilation repeat.
            for i in 1...40 {
                try d.execute(sql: "INSERT INTO tracks (id, title, artist, album, album_key, match_key, source) VALUES (?, ?, 'A', 'B', 'roon::x', ?, 'roon')",
                              arguments: ["roon::\(i)", "R\(i)", "a|r\(i)"])
            }
            // A song on two albums is not a duplicate.
            try d.execute(sql: "INSERT INTO tracks (id, title, artist, album, album_key, year, match_key, source) VALUES ('plex::99', 'T1', 'A', 'Best of', 'plex::best', 2001, 'a|t1', 'plex')")
            let v: [Float] = [1, 1, 0, 0]
            _ = v
        }
        let h = await db.libraryHealthInbox()
        XCTAssertEqual(h["total_tracks"] as? Int, 31)
        XCTAssertEqual((h["findings"] as? [Any])?.count, 0, "\(h)")
        XCTAssertEqual(h["score"] as? Int, 100, "\(h)")
    }

    // MARK: - P4 listen log

    func testFastDatesGiveTheSameSecondsAsTheFormatter() {
        let formatter = ISO8601DateFormatter()
        let texts = ["2027-01-01T04:52:38Z", "1970-01-01T00:00:00Z", "2024-02-29T23:59:59Z", "2023-02-29T10:00:00Z",
                     "2100-02-29T10:00:00Z", "2000-02-29T00:00:00Z", "2027-13-01T00:00:00Z", "2027-12-31T24:00:00Z",
                     "2027-06-15T12:30:00+02:00", "2027-06-15T12:30:00.123Z", "garbage", "", "2027-06-15 12:30:00Z",
                     "1969-12-31T23:59:59Z", "2038-01-19T03:14:08Z", "2027-04-31T10:00:00Z"]
        for t in texts {
            XCTAssertEqual(ListenDates.seconds(t), formatter.date(from: t)?.timeIntervalSince1970, t)
        }
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<2000 {
            let d = Date(timeIntervalSince1970: Double.random(in: 0..<4_000_000_000, using: &rng).rounded(.down))
            let t = formatter.string(from: d)
            XCTAssertEqual(ListenDates.fast(t), d.timeIntervalSince1970, t)
        }
    }

    func testTheListenLogIsRememberedAndFollowsNewListens() async throws {
        try await db.logListen(title: "One", artist: "Band", album: nil, zoneID: "z", zoneName: "Z")
        let first = await db.combinedListenHistory()
        XCTAssertEqual(first.count, 1)
        try await db.pool.write { d in
            try d.execute(sql: "INSERT INTO listening_history (title, artist, album, zone_id, zone_name, played_at) VALUES ('Two', 'Band', NULL, 'z', 'Z', '2020-01-01T10:00:00Z')")
        }
        let second = await db.combinedListenHistory()
        XCTAssertEqual(second.map(\.title), ["Two", "One"], "a new listen shows at once")
        // A period is cut from the same log.
        let recent = await db.combinedListenHistory(since: Date().timeIntervalSince1970 - 3_600)
        XCTAssertEqual(recent.map(\.title), ["One"])
        let old = await db.combinedListenHistory(until: Date().timeIntervalSince1970 - 3_600)
        XCTAssertEqual(old.map(\.title), ["Two"])
    }

    func testExclusionsStillApplyToTheRememberedLog() async throws {
        try await db.logListen(title: "One", artist: "Band", album: nil, zoneID: "z", zoneName: "Z")
        let before = await db.combinedListenHistory()
        XCTAssertEqual(before.count, 1)
        try await db.pool.write { d in
            try d.execute(sql: "INSERT INTO taste_exclusions (id, kind, value, label, created_at) VALUES ('e', 'artist', 'band', 'Band', '2027-01-01T00:00:00Z')")
        }
        let hidden = await db.combinedListenHistory()
        XCTAssertTrue(hidden.isEmpty)
        let raw = await db.combinedListenHistory(respectExclusions: false)
        XCTAssertEqual(raw.count, 1)
    }

    // MARK: - P7 one song identity

    func testAReissueOfAHeardSongIsHeard() {
        let listens = [CombinedListen(timestamp: Date().timeIntervalSince1970 - 100, trackID: nil, artist: "Genesis", title: "Mama")]
        let summary = ListenerBalance.historySummary(listens: listens)
        for title in ["Mama", "Mama (2007 Remaster)", "Mama - Remastered 2007"] {
            XCTAssertEqual(ListenerBalance.classify(artist: "Genesis", title: title, heardSongs: summary.songs, artistCounts: summary.artists),
                           ListenerBalance.heard, title)
        }
        XCTAssertEqual(ListenerBalance.classify(artist: "Genesis", title: "Invisible Touch", heardSongs: summary.songs, artistCounts: [:]),
                       ListenerBalance.new)
        XCTAssertEqual(ListenerBalance.songKey(artist: "Genesis", title: "Mama (Live)"), VarietyEngine.songKey(artist: "Genesis", title: "Mama (Live)"))
    }

    // MARK: - P10 skips, hearts, weekday

    func testRecentSkipsAreFoundByIDAndByRecording() async throws {
        let now = Date()
        try await db.pool.write { d in
            try d.execute(sql: """
                INSERT INTO roon_play_events (started_at, zone, artist, title, album, length_s, played_s, outcome, track_id)
                VALUES (?, 'z1', 'A', 'Old', NULL, 200, 5, 'skipped', 'plex::old'), (?, 'z2', 'A', 'New', NULL, 200, 5, 'skipped', 'plex::new'),
                       (?, 'z3', 'A', 'Fine', NULL, 200, 200, 'completed', 'plex::fine')
                """, arguments: [Int(now.timeIntervalSince1970) - 10 * 86_400, Int(now.timeIntervalSince1970) - 3_600, Int(now.timeIntervalSince1970) - 3_600])
        }
        try await db.logSkip(matchKey: "a|skipped")
        let s = await db.recentlySkipped(days: 3, now: now)
        XCTAssertEqual(s.ids, ["plex::new"])
        XCTAssertEqual(s.matchKeys, ["a|skipped"])
    }

    func testAHeartChangesTheFeedbackStamp() async throws {
        let a = await db.feedbackStamp()
        try await db.setFeedback(matchKey: "a|t", title: "t", artist: "a", kind: "like")
        let b = await db.feedbackStamp()
        XCTAssertNotEqual(a, b)
        try await db.setFeedback(matchKey: "a|t", title: "t", artist: "a", kind: "dislike")
        let c = await db.feedbackStamp()
        XCTAssertNotEqual(b, c)
    }

    func testWeekendListeningShapesTheLiftOnAWeekendOnly() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        // 2027-01-05 is a Tuesday, 2027-01-09 a Saturday.
        let now = cal.date(from: DateComponents(year: 2027, month: 1, day: 20, hour: 12))!.timeIntervalSince1970
        func at(_ day: Int, _ hour: Int) -> Double { cal.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour))!.timeIntervalSince1970 }
        var listens: [CombinedListen] = []
        // Evening plays: "weekend" only on Saturdays/Sundays, "week" only on weekdays; filler at other hours for both.
        for d in [2, 3, 9, 10, 16, 17] { for _ in 0..<5 { listens.append(CombinedListen(timestamp: at(d, 20), trackID: "plex::weekend", artist: "a", title: "w")) } }
        for d in [4, 5, 6, 7, 8, 11, 12, 13] { for _ in 0..<4 { listens.append(CombinedListen(timestamp: at(d, 20), trackID: "plex::week", artist: "a", title: "k")) } }
        for d in 1...15 { for h in [8, 9, 10] { listens.append(CombinedListen(timestamp: at(d, h), trackID: "plex::filler\(d)", artist: "a", title: "f")) } }
        let plain = TasteModelV2.daypartLift(listens: listens, hour: 20, now: now, calendar: cal)
        let weekend = TasteModelV2.daypartLift(listens: listens, hour: 20, now: now, calendar: cal, weekend: true)
        let weekday = TasteModelV2.daypartLift(listens: listens, hour: 20, now: now, calendar: cal, weekend: false)
        // On a weekend the weekend track gains on the weekday one, on a weekday it is the other way round.
        func edge(_ m: [String: Double]) -> Double { (m["plex::weekend"] ?? 0) - (m["plex::week"] ?? 0) }
        XCTAssertGreaterThan(edge(weekend), edge(plain))
        XCTAssertLessThan(edge(weekday), edge(plain))
        // Modest: never above the plain maximum of 1.
        XCTAssertTrue(weekend.values.allSatisfy { $0 <= 1 })
    }

    func testWithoutEnoughListensOfThatKindOfDayThePlainLiftStands() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = cal.date(from: DateComponents(year: 2027, month: 1, day: 20, hour: 12))!.timeIntervalSince1970
        var listens: [CombinedListen] = []
        for d in [4, 5, 6, 7, 8, 11, 12, 13, 14] { for _ in 0..<3 { listens.append(CombinedListen(timestamp: cal.date(from: DateComponents(year: 2027, month: 1, day: d, hour: 20))!.timeIntervalSince1970, trackID: "plex::a", artist: "a", title: "a")) } }
        for d in 1...15 { listens.append(CombinedListen(timestamp: cal.date(from: DateComponents(year: 2027, month: 1, day: d, hour: 9))!.timeIntervalSince1970, trackID: "plex::f\(d)", artist: "a", title: "f")) }
        XCTAssertEqual(TasteModelV2.daypartLift(listens: listens, hour: 20, now: now, calendar: cal, weekend: true),
                       TasteModelV2.daypartLift(listens: listens, hour: 20, now: now, calendar: cal))
    }

    // MARK: - P9 playable discover items

    func testAnAlbumWithoutQobuzIsMarkedNotAvailable() throws {
        let on = RecommendationItemDTO(id: 1, kind: .album, artist: "A", album: "B", qobuzAlbumID: "123", createdAt: "x")
        let off = RecommendationItemDTO(id: 2, kind: .album, artist: "A", album: "B", createdAt: "x")
        let artist = RecommendationItemDTO(id: 3, kind: .artist, artist: "A", createdAt: "x")
        XCTAssertEqual(on.available, true); XCTAssertEqual(on.availability, "qobuz")
        XCTAssertEqual(off.available, false); XCTAssertEqual(off.availability, "wishlist_only")
        XCTAssertNil(artist.available)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(off)) as? [String: Any]
        XCTAssertEqual(json?["available"] as? Bool, false)
        // An answer of an older server has neither field and still reads.
        var old = try XCTUnwrap(json); old["available"] = nil; old["availability"] = nil
        let back = try JSONDecoder().decode(RecommendationItemDTO.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(back.available)
    }

    // MARK: - F10 empty library

    func testAnEmptyLibrarySaysSoInPlainWords() {
        let text = MixError.emptyLibrary.localizedDescription
        XCTAssertFalse(text.contains("filters"))
        XCTAssertTrue(text.lowercased().contains("roon") )
        XCTAssertTrue(MixScheduler.isOutage(MixError.emptyLibrary), "an empty library is not the schedule's fault")
    }

    // MARK: - F7 library count in the setup page

    func testTheLibraryCountFollowsASyncAtOnce() async throws {
        let router = UnifiedAPIRouter(database: db, plexClient: { nil })
        let empty = await router.numbers()
        XCTAssertEqual(empty.plexTracks, 0)
        try await db.ingestPlexTracks(plexRows(7))
        let filled = await router.numbers()
        XCTAssertEqual(filled.plexTracks, 7, "the setup page must not keep saying 'no music yet' for ten minutes")
    }

    // MARK: - P11 compressed body

    func testTheSameLargeBodyIsCompressedOnce() throws {
        HTTPPayload.forgetRemembered()
        let body = Data((0..<400_000).map { UInt8(truncatingIfNeeded: $0 % 251) })
        let a = try XCTUnwrap(HTTPPayload.gzip(body))
        let b = try XCTUnwrap(HTTPPayload.gzip(body))
        XCTAssertEqual(a, b)
        var other = body; other[0] ^= 0xff
        XCTAssertNotEqual(try XCTUnwrap(HTTPPayload.gzip(other)), a, "other bytes must never get the remembered answer")
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func bump() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}

/// A test run must stay away from the real library, and a backup must leave room on the disk.
final class Audit4DataSafetyTests: XCTestCase {
    func testTestsNeverUseTheRealDataFolders() {
        let temp = FileManager.default.temporaryDirectory.path
        XCTAssertTrue(PlatformPaths.dataRoot.path.hasPrefix(temp), PlatformPaths.dataRoot.path)
        XCTAssertTrue(RunLogStore().directoryURL.path.hasPrefix(temp))
    }

    @MainActor func testLibraryOfATestIsTemporary() {
        XCTAssertTrue(RoonClient.databaseURL.path.hasPrefix(FileManager.default.temporaryDirectory.path))
    }

    func testBackupNeedsRoomForTheCopyAndSomeMore() {
        let gb: Int64 = 1 << 30
        XCTAssertTrue(DatabaseManager.hasRoomForBackup(databaseBytes: gb, freeBytes: 2 * gb))
        XCTAssertFalse(DatabaseManager.hasRoomForBackup(databaseBytes: gb, freeBytes: gb + gb / 4))
    }
}
