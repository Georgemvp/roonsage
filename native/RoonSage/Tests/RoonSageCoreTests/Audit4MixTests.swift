import AudioAnalysis
import Foundation
@testable import RoonSageCore
import XCTest

/// Mixes without the AI, search counts, the shared sound matrix, the daypart bonus, the DJ prefetch, the filter preview
/// and the monthly AI budget.
final class Audit4MixTests: XCTestCase {
    private var tempDir: URL!
    private var db: DatabaseManager!
    private var log: RunLogStore!
    private let mistral = LLMConfig(provider: .custom, baseURL: "https://api.mistral.ai", model: "mistral-medium-latest", apiKey: "k")
    private let noKey = LLMConfig(provider: .mistral, baseURL: "", model: "", apiKey: "")

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("roonsage-audit4mix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        db = try DatabaseManager(url: tempDir.appendingPathComponent("library.db"))
        log = RunLogStore(directoryURL: tempDir.appendingPathComponent("logs"))
        PlexStub.reset()
        LLMBudget.forgetSpent()
    }

    override func tearDownWithError() throws {
        db = nil
        LLMBudget.forgetSpent()
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Helpers

    /// XCTUnwrap takes an autoclosure, which cannot hold an await.
    private func need<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) throws -> T {
        try XCTUnwrap(value, file: file, line: line)
    }

    /// `count` songs, each by its own artist, as a Plex row and as an analyser row; the first few vary for the filters.
    private func seed(_ count: Int = 60, live: Set<Int> = [], demo: Set<Int> = [],
                      remix: Set<Int> = [], old: Set<Int> = [], localCount: Int? = nil) async throws {
        try await db.pool.write { db in
            for i in 1...count {
                let title = demo.contains(i) ? "Song \(i) (Demo)" : remix.contains(i) ? "Song \(i) (Remix)" : "Song \(i)"
                for (id, source) in [("local::\(i)", "local"), ("plex::\(i)", "plex")] {
                    if source == "local", i > (localCount ?? count) { continue }
                    try db.execute(sql: """
                        INSERT INTO tracks (id, title, artist, album, album_key, year, is_live, match_key, source)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """, arguments: [id, title, "Band \(i)", "Album \(i)", "plex::\(1000 + i)", old.contains(i) ? 1975 : 1985,
                                         live.contains(i) ? 1 : 0, "band \(i)|song \(i)", source])
                }
                let vector: [Float] = [Float(i), 1, 0, 0]
                try db.execute(sql: """
                    INSERT INTO track_audio_features (match_key, bpm, bpm_confidence, camelot, energy, embedding)
                    VALUES (?, 120, 0.9, '8A', 0.5, ?)
                    """, arguments: ["band \(i)|song \(i)", vector.withUnsafeBytes { Data($0) }])
            }
        }
    }

    private static func reply(_ text: String) -> LLMClient.CompletionWithUsage {
        .init(text: text, promptTokens: 1000, completionTokens: 100, finishReason: "stop", retriedAfterTruncation: false)
    }

    /// Reads the candidate list like a model would and picks its first `count` lines.
    private func ai(picks count: Int = 40, calls: Locked<Int>? = nil) -> SmartMixGenerator.AskAI {
        { system, user, _ in
            calls?.set((calls?.get() ?? 0) + 1)
            if system.contains("search terms") { return Self.reply(#"{"sound":["warm guitar"],"moods":[],"artists":[],"genres":[]}"#) }
            if system.contains("liner note") { return Self.reply(#"{"title":"Warme avond","narrative":"Een fijn verhaal."}"#) }
            let lines = user.components(separatedBy: "Candidates:\n").last?.components(separatedBy: "\n") ?? []
            let picks = lines.prefix(count).compactMap { line -> String? in
                guard let dot = line.firstIndex(of: "."), let dash = line.range(of: " - ") else { return nil }
                let artist = line[line.index(dot, offsetBy: 2)..<dash.lowerBound]
                return #"{"n":\#(line[..<dot]),"artist":"\#(artist)","reason":"past goed"}"#
            }
            return Self.reply(#"{"picks":[\#(picks.joined(separator: ","))]}"#)
        }
    }

    private func request(_ prompt: String? = "warme gitaarmuziek", count: Int = 10) -> SmartMixGenerator.GenerateRequest {
        .init(prompt: prompt, trackCount: count, seasonal: "off", useWeather: false)
    }

    private func generate(
        _ request: SmartMixGenerator.GenerateRequest, ask: SmartMixGenerator.AskAI?, config: LLMConfig? = nil,
        monthlyLimit: Double = 0, emit: @escaping @Sendable (String, [String: Any]) -> Void = { _, _ in }
    ) async throws -> SmartMixGenerator.MixOutput {
        try await SmartMixGenerator.generate(
            request: request, database: db, tasteModel: TasteModelV2(), discoveryEngine: DiscoveryCornerEngine(),
            runLog: log, llmConfig: config ?? mistral, textEmbed: { _ in [1, 0, 0, 0] }, askAI: ask,
            monthlyLimit: monthlyLimit, emit: emit)
    }

    private func assertLibraryMix(_ out: SmartMixGenerator.MixOutput, count: Int = 10, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(out.tracks.count, count, file: file, line: line)
        XCTAssertFalse(out.ai, file: file, line: line)
        XCTAssertFalse(out.note?.isEmpty ?? true, file: file, line: line)
        XCTAssertTrue(out.tracks.allSatisfy { $0.ratingKey.hasPrefix("plex::") }, file: file, line: line)
        XCTAssertEqual(Set(out.tracks.map(\.artist)).count, count, "one track per artist", file: file, line: line)
        XCTAssertTrue(out.tracks.allSatisfy { !($0.reason ?? "").isEmpty }, "every track says why it is there", file: file, line: line)
    }

    // MARK: - A mix without the AI

    func testMixWithoutAnAIKeyIsMadeFromTheLibrary() async throws {
        try await seed()
        let completed = Locked<[Bool]>([])
        let out = try await generate(request(), ask: nil, config: noKey) { event, data in
            if event == "complete" { completed.set(completed.get() + [data["ai"] as? Bool ?? true]) }
        }
        assertLibraryMix(out)
        XCTAssertEqual(completed.get(), [false], "the page is told that no AI was used")
        let line = try XCTUnwrap(log.read(kind: "runs", limit: 1).first)
        XCTAssertEqual(line["outcome"] as? String, "ok")
        XCTAssertEqual(line["ai"] as? Bool, false)
    }

    func testMixWhenTheAIFailsIsMadeFromTheLibrary() async throws {
        try await seed()
        struct Down: LocalizedError { var errorDescription: String? { "Mistral antwoordt niet." } }
        let out = try await generate(request(), ask: { system, _, _ in
            if system.contains("search terms") { return Self.reply("{}") }
            throw Down()
        })
        assertLibraryMix(out)
        XCTAssertTrue(out.note?.contains("Mistral antwoordt niet.") ?? false, "the note says what went wrong")
    }

    func testMixWhenTheAnswerIsUnusableIsMadeFromTheLibrary() async throws {
        try await seed()
        let out = try await generate(request(), ask: ai(picks: 2))
        assertLibraryMix(out)
        let rubbish = try await generate(request(), ask: { system, _, _ in
            Self.reply(system.contains("search terms") ? "{}" : "sorry, geen JSON")
        })
        assertLibraryMix(rubbish)
    }

    func testMixWithAWorkingAIIsMarkedAsAI() async throws {
        try await seed()
        let out = try await generate(request(), ask: ai())
        XCTAssertTrue(out.ai)
        XCTAssertNil(out.note)
        XCTAssertEqual(out.tracks.count, 10)
    }

    func testMixWithAnEmptyLibraryStillFails() async throws {
        do {
            _ = try await generate(request(), ask: nil, config: noKey)
            XCTFail("there is nothing to make a mix of")
        } catch let error as MixError { XCTAssertEqual(error, .emptyLibrary) }
    }

    func testLibraryMixKeepsPinnedTracks() async throws {
        try await seed(30)
        var req = request(count: 5)
        req.keepKeys = ["plex::7"]
        let out = try await generate(req, ask: nil, config: noKey)
        XCTAssertTrue(out.tracks.contains { $0.ratingKey == "plex::7" })
        XCTAssertEqual(out.tracks.count, 5)
    }

    // MARK: - Schedules

    private func schedule() async throws {
        try await db.upsertScheduledMix(ScheduledMixRecord(
            id: "s1", playlistID: "7", playlistTitle: "Dagdeelmix", frequency: "daily", hour: 5, weekday: 0,
            timezone: "Europe/Amsterdam", requestJSON: #"{"prompt":"iets moois","track_count":10,"seasonal":"off","use_weather":false}"#,
            enabled: true, nextRunAt: nil, lastRunAt: nil, runningSince: nil, failureCount: 0, lastError: nil, costPerRun: 0,
            createdAt: "2026-12-25T00:00:00Z"))
    }

    private func runSchedule(ask: SmartMixGenerator.AskAI?, config: LLMConfig) async throws -> SmartMixGenerator.MixOutput? {
        try await MixScheduler().runSchedule(
            id: "s1", database: db, tasteModel: TasteModelV2(), discoveryEngine: DiscoveryCornerEngine(),
            plexClient: PlexStub.client(), runLog: log, llmConfig: config, askAI: ask)
    }

    func testScheduleWithoutAIKeyStillRefreshesThePlaylist() async throws {
        try await seed()
        PlexStub.reset(.init(playlists: ["7": ("Dagdeelmix", ["1", "2"])]))
        try await schedule()
        let out = try await runSchedule(ask: nil, config: noKey)
        XCTAssertEqual(out?.ai, false)
        XCTAssertEqual(PlexStub.current.playlists["7"]?.items.count, 10)
        let after = await db.getScheduledMix(id: "s1")
        XCTAssertEqual(after?.enabled, true)
        XCTAssertEqual(after?.failureCount, 0)
    }

    func testAnOutageDoesNotSwitchAScheduleOff() async throws {
        try await seed()
        PlexStub.reset(.init(playlists: ["7": ("Dagdeelmix", ["1"])], down: true))
        try await schedule()
        for _ in 1...(MixScheduler.maxFailures + 1) {
            do { _ = try await runSchedule(ask: ai(), config: mistral); XCTFail("Plex is down") } catch {}
        }
        let after = await db.getScheduledMix(id: "s1")
        XCTAssertEqual(after?.enabled, true, "an outage is no reason to stop the schedule")
        XCTAssertGreaterThanOrEqual(after?.failureCount ?? 0, MixScheduler.maxFailures, "it is still counted and shown")
        XCTAssertNotNil(after?.lastError)
    }

    func testOtherFailuresStillSwitchAScheduleOff() async throws {
        try await seed()
        PlexStub.reset(.init(playlists: ["7": ("Dagdeelmix", ["1"])]))
        try await schedule()
        // Nothing in the library fits (every track is live, and live tracks are left out): a schedule that can never
        // work stops after three tries, as before. A library with no tracks at all is different: see the next test.
        try await db.pool.write { db in try db.execute(sql: "UPDATE tracks SET is_live = 1") }
        for _ in 1...MixScheduler.maxFailures {
            do { _ = try await runSchedule(ask: ai(), config: mistral); XCTFail("nothing fits") } catch {}
        }
        let after = await db.getScheduledMix(id: "s1")
        XCTAssertEqual(after?.enabled, false)
    }

    func testAnEmptyLibraryDoesNotSwitchAScheduleOff() async throws {
        try await seed()
        PlexStub.reset(.init(playlists: ["7": ("Dagdeelmix", ["1"])]))
        try await schedule()
        // The first sync may still be running: that is not the schedule's fault.
        try await db.pool.write { db in try db.execute(sql: "DELETE FROM tracks") }
        for _ in 1...MixScheduler.maxFailures {
            do { _ = try await runSchedule(ask: ai(), config: mistral); XCTFail("the library is empty") } catch {}
        }
        let after = await db.getScheduledMix(id: "s1")
        XCTAssertEqual(after?.enabled, true)
    }

    // MARK: - Album and artist search

    private func insertTrack(_ id: Int, _ title: String, _ artist: String, _ album: String, albumKey: String) async throws {
        try await db.pool.write { db in
            try db.execute(sql: """
                INSERT INTO tracks (id, title, artist, album, album_key, year, is_live, match_key, source)
                VALUES (?, ?, ?, ?, ?, 1990, 0, ?, 'plex')
                """, arguments: ["plex::\(id)", title, artist, album, albumKey, "\(artist)|\(title)".lowercased()])
        }
    }

    private func seedSearch() async throws {
        try await insertTrack(1, "Bohemian Rhapsody", "Queen", "A Night at the Opera", albumKey: "queen-opera")
        try await insertTrack(2, "Love of My Life", "Queen", "A Night at the Opera", albumKey: "queen-opera")
        try await insertTrack(3, "Death on Two Legs", "Queen", "A Night at the Opera", albumKey: "queen-opera")
        try await insertTrack(4, "Bohemian Like You", "The Dandy Warhols", "Thirteen Tales", albumKey: "dandy-13")
        try await insertTrack(5, "Hello", "Bohemian Betyars", "Tales One", albumKey: "betyars-1")
        try await insertTrack(6, "Goodbye", "Bohemian Betyars", "Tales Two", albumKey: "betyars-2")
        try await insertTrack(7, "First", "Someone", "Bohemian Tales", albumKey: "someone-bt")
        try await insertTrack(8, "Second", "Someone", "Bohemian Tales", albumKey: "someone-bt")
        try await insertTrack(9, "Third", "Someone", "Bohemian Tales", albumKey: "someone-bt")
    }

    func testArtistSearchOnlyReturnsArtistsThatMatch() async throws {
        try await seedSearch()
        let found = try await db.searchArtists(query: "bohemian")
        XCTAssertEqual(found.map(\.name), ["Bohemian Betyars"], "a song title holding the word must not bring its artist in")
        XCTAssertEqual(found.first?.trackCount, 2)
        XCTAssertEqual(found.first?.albumCount, 2)
    }

    func testArtistCountsCoverAllTracksOfTheArtist() async throws {
        try await seedSearch()
        let found = try await db.searchArtists(query: "quee")
        XCTAssertEqual(found.map(\.name), ["Queen"])
        XCTAssertEqual(found.first?.trackCount, 3)
    }

    func testAlbumSearchOnlyReturnsAlbumsThatMatchWithRightCounts() async throws {
        try await seedSearch()
        let found = try await db.searchAlbums(query: "bohemian")
        XCTAssertEqual(Set(found.map(\.albumKey)), ["someone-bt", "betyars-1", "betyars-2"],
                       "albums of artists with the word, and albums with the word in the title; not Opera or Thirteen Tales")
        XCTAssertEqual(found.first { $0.albumKey == "someone-bt" }?.trackCount, 3)
    }

    func testSearchStillFindsWordsInTheMiddleOfAName() async throws {
        try await seedSearch()
        let artists = try await db.searchArtists(query: "ueen")
        XCTAssertEqual(artists.map(\.name), ["Queen"])
        XCTAssertEqual(artists.first?.trackCount, 3)
        let albums = try await db.searchAlbums(query: "ueen")
        XCTAssertEqual(albums.map(\.albumKey), ["queen-opera"])
        XCTAssertEqual(albums.first?.trackCount, 3)
        let inTitle = try await db.searchAlbums(query: "ohemian tal")
        XCTAssertEqual(inTitle.map(\.albumKey), ["someone-bt"])
    }

    func testSearchTreatsPercentAndUnderscoreAsText() async throws {
        try await seedSearch()
        let none = try await db.searchArtists(query: "%")
        XCTAssertTrue(none.isEmpty, "a % typed in the box is not a wildcard")
        let under = try await db.searchArtists(query: "Q_een")
        XCTAssertTrue(under.isEmpty)
    }

    // MARK: - The shared sound matrix

    private func seedVectors(_ vectors: [[Float]]) async throws {
        try await db.pool.write { db in
            for (i, v) in vectors.enumerated() {
                try db.execute(sql: "INSERT INTO tracks (id, title, artist, match_key) VALUES (?, ?, ?, ?)",
                               arguments: ["plex::\(i + 1)", "T\(i + 1)", "A\(i + 1)", "mk\(i + 1)"])
                try db.execute(sql: "INSERT INTO track_audio_features (match_key, embedding) VALUES (?, ?)",
                               arguments: ["mk\(i + 1)", v.withUnsafeBytes { Data($0) }])
            }
        }
    }

    private func address(_ matrix: EmbeddingMatrix) -> UnsafePointer<Float>? {
        matrix.rawFlat.withUnsafeBufferPointer { $0.baseAddress }
    }

    func testTheMatrixIsReadOnceAndShared() async throws {
        try await seedVectors([[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0]])
        XCTAssertFalse(db.holdsEmbeddingMatrix)
        let first = try need(await db.embeddingsMatrix())
        XCTAssertTrue(db.holdsEmbeddingMatrix)
        let second = try need(await db.embeddingsMatrix())
        XCTAssertEqual(address(first), address(second), "the second caller gets the copy that is already there")
        XCTAssertEqual(first.keys, ["plex::1", "plex::2", "plex::3"])
        XCTAssertEqual(first.rawFlat, [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0])
    }

    func testCallersAtTheSameTimeShareOneRead() async throws {
        try await seedVectors((1...40).map { [Float($0), 1, 0, 0] })
        async let a = db.embeddingsMatrix()
        async let b = db.embeddingsMatrix()
        async let c = db.embeddingsMatrix()
        let all = await [a, b, c].compactMap { $0 }
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(Set(all.map { address($0) }).count, 1, "one copy in memory, not three")
    }

    func testReplacedVectorsAreNoticed() async throws {
        try await seedVectors([[1, 0, 0, 0], [0, 1, 0, 0]])
        let before = try need(await db.embeddingsSignature())
        let old = try need(await db.embeddingsMatrix())
        // A new model gives other vectors for the same songs: same count, same size, same first and last key.
        let replaced = try await db.applyEmbeddingsBatch([
            (matchKey: "mk1", embedding: [Float]([0, 0, 0, 1]).withUnsafeBytes { Data($0) }),
            (matchKey: "mk2", embedding: [Float]([0, 0, 1, 0]).withUnsafeBytes { Data($0) }),
        ])
        XCTAssertEqual(replaced, 2)
        let after = try need(await db.embeddingsSignature())
        XCTAssertEqual(before.tasteSignature, after.tasteSignature, "the short signature cannot see it")
        XCTAssertNotEqual(before.fullSignature, after.fullSignature)
        let fresh = try need(await db.embeddingsMatrix())
        XCTAssertEqual(fresh.rawFlat, [0, 0, 0, 1, 0, 0, 1, 0])
        XCTAssertNotEqual(old.rawFlat, fresh.rawFlat)
        XCTAssertEqual(fresh.signature, after.fullSignature)
    }

    func testTheMatrixCopyCanBeLetGo() async throws {
        try await seedVectors([[1, 0, 0, 0], [0, 1, 0, 0]])
        _ = await db.embeddingsMatrix()
        db.dropEmbeddingMatrixCache()
        XCTAssertFalse(db.holdsEmbeddingMatrix)
        let again = await db.embeddingsMatrix()
        XCTAssertEqual(again?.count, 2)
    }

    // MARK: - History loaded once per mix

    func testProfileUsesTheListensRowsAndGenresItIsGiven() async {
        let now = Date().timeIntervalSince1970
        let listens = (0..<40).map { i in
            CombinedListen(timestamp: now - Double(i) * 3600, trackID: "plex::1", artist: "Band A", title: "Song \(i % 4)")
        }
        // The database is empty: anything that shows up came from what was passed in.
        let profile = await ListenerBalance.buildProfile(
            database: db, now: now, listens: listens,
            rows: [UnifiedTrackMeta(id: "plex::1", title: "Song 0", artist: "Band A", album: "Album", albumKey: "k", year: 1985)]
                + (2...10).map { UnifiedTrackMeta(id: "plex::\($0)", title: "Other \($0)", artist: "Other \($0)", year: 1970) },
            genres: ["plex::1": ["Rock"]])
        XCTAssertEqual(profile.lately, ["Band A"])
        XCTAssertEqual(profile.genres, ["Rock"])
        XCTAssertEqual(profile.years, ["1980s 100%"])
    }

    // MARK: - The daypart bonus

    private func morning(_ daysAgo: Int, hour: Int) -> Double {
        let cal = Calendar.current
        let day = cal.date(byAdding: .day, value: -daysAgo, to: Date())!
        return cal.date(bySettingHour: hour, minute: 30, second: 0, of: day)!.timeIntervalSince1970
    }

    private func listen(_ id: String, daysAgo: Int, hour: Int) -> CombinedListen {
        CombinedListen(timestamp: morning(daysAgo, hour: hour), trackID: id, artist: "Band", title: id)
    }

    func testDaypartBonusRewardsWhatIsTypicalForThatPartOfTheDay() {
        var listens: [CombinedListen] = []
        // A is only played in the morning; B is played a lot, at every hour; C fills the morning up.
        for d in 1...6 { listens.append(listen("plex::A", daysAgo: d, hour: 8)) }
        for d in 1...6 { listens.append(listen("plex::B", daysAgo: d, hour: 9)) }
        for d in 1...30 { listens.append(listen("plex::B", daysAgo: d, hour: 15)) }
        for d in 1...10 { listens.append(listen("plex::C", daysAgo: d, hour: 7)) }
        let bonus = TasteModelV2.daypartLift(listens: listens, hour: 8, now: Date().timeIntervalSince1970)
        XCTAssertGreaterThan(bonus["plex::A"] ?? 0, 0.5)
        XCTAssertGreaterThan(bonus["plex::A"] ?? 0, bonus["plex::B"] ?? 0, "popular everywhere is not typical for the morning")
        XCTAssertLessThan(bonus["plex::B"] ?? 0, 0.15)
    }

    func testDaypartBonusFollowsAListenToThePlayableRow() {
        var listens: [CombinedListen] = []
        for d in 1...12 { listens.append(listen("local::D", daysAgo: d, hour: 8)) }
        for d in 1...10 { listens.append(listen("plex::Z", daysAgo: d, hour: 8)) }
        for d in 1...30 { listens.append(listen("plex::X", daysAgo: d, hour: 14)) }
        let now = Date().timeIntervalSince1970
        let plain = TasteModelV2.daypartLift(listens: listens, hour: 8, now: now)
        XCTAssertNil(plain["plex::D"])
        let mapped = TasteModelV2.daypartLift(listens: listens, hour: 8, now: now) { $0 == "local::D" ? "plex::D" : $0 }
        XCTAssertGreaterThan(mapped["plex::D"] ?? 0, 0.5, "a listen on another row of the same recording counts for the playable one")
        XCTAssertNil(mapped["local::D"])
    }

    func testDaypartUsesTheSameHoursAsTheNamedDayparts() {
        // "avond" runs 18-24: an evening listen at 23:30 belongs with one at 19:30.
        var listens: [CombinedListen] = []
        for d in 1...12 { listens.append(listen("plex::E", daysAgo: d, hour: 23)) }
        for d in 1...12 { listens.append(listen("plex::F", daysAgo: d, hour: 19)) }
        for d in 1...24 { listens.append(listen("plex::G", daysAgo: d, hour: 15)) }
        let atSix = TasteModelV2.daypartLift(listens: listens, hour: Dayparts.definitions["avond"]!.startHour, now: Date().timeIntervalSince1970)
        XCTAssertGreaterThan(atSix["plex::E"] ?? 0, 0)
        XCTAssertGreaterThan(atSix["plex::F"] ?? 0, 0)
    }

    func testDaypartBonusNeedsEnoughListensInThePartOfTheDay() {
        let listens = (1...10).map { listen("plex::A", daysAgo: $0, hour: 8) }
        XCTAssertTrue(TasteModelV2.daypartLift(listens: listens, hour: 8, now: Date().timeIntervalSince1970).isEmpty)
    }

    // MARK: - The DJ prefetch

    private func makeHost(asked: Locked<Int>, prompts: Locked<[String]> = Locked([]), overBudget: @escaping @Sendable () -> Bool = { false }) -> DJHost {
        DJHost(ask: { system, user in
            asked.set(asked.get() + 1)
            prompts.set(prompts.get() + [system + "\n" + user])
            return "Een korte regel over dit nummer."
        }, fetchContext: DJHost.noContext, overBudget: overBudget)
    }

    private let t1 = UnifiedTrackMeta(id: "plex::1", title: "One", artist: "Band A", album: "First")
    private let t2 = UnifiedTrackMeta(id: "plex::2", title: "Two", artist: "Band B", album: "Second")
    private let t2b = UnifiedTrackMeta(id: "plex::22", title: "Two again", artist: "Band B", album: "Second")
    private let t3 = UnifiedTrackMeta(id: "plex::3", title: "Three", artist: "Band C", album: "Third")
    private static let avoidText = "Avoid repeating general artist bio"

    func testPrefetchedLineIsReusedByTheRealRequest() async {
        let asked = Locked(0)
        let host = makeHost(asked: asked)
        await host.prefetch(for: t2, after: t1, before: t3, style: .warm, dutch: false, database: db)
        XCTAssertEqual(asked.get(), 1)
        let line = await host.line(for: t2, after: t1, before: t3, style: .warm, dutch: false, database: db)
        XCTAssertEqual(asked.get(), 1, "the real request finds the line that was made ahead")
        XCTAssertEqual(line?.ai, true)
    }

    func testNothingIsPrefetchedWithoutTheTrackThatFollows() async {
        let asked = Locked(0)
        let host = makeHost(asked: asked)
        await host.prefetch(for: t2, after: t1, before: nil, style: .warm, dutch: false, database: db)
        XCTAssertEqual(asked.get(), 0, "a line made for other neighbours would never be asked for")
        await host.prefetch(for: t2, after: t1, before: t3, style: .facts, dutch: false, database: db)
        XCTAssertEqual(asked.get(), 0, "the facts style has no AI to prepare")
    }

    func testPrefetchingTwiceAsksOnce() async {
        let asked = Locked(0)
        let host = makeHost(asked: asked)
        await host.prefetch(for: t2, after: t1, before: t3, style: .warm, dutch: false, database: db)
        await host.prefetch(for: t2, after: t1, before: t3, style: .warm, dutch: false, database: db)
        XCTAssertEqual(asked.get(), 1)
    }

    func testPrefetchDoesNotCountATrackThatHasNotPlayed() async {
        let asked = Locked(0), prompts = Locked<[String]>([])
        let host = makeHost(asked: asked, prompts: prompts)
        await host.prefetch(for: t2, after: t1, before: t3, style: .warm, dutch: false, database: db)
        // Another song by the same artist plays first: the bio of Band B has not been told yet.
        _ = await host.line(for: t2b, after: t1, before: t3, style: .warm, dutch: false, database: db)
        XCTAssertFalse(prompts.get().last?.contains(Self.avoidText) ?? true)
    }

    func testAPrefetchedLineCountsWhenItsTrackPlays() async {
        let asked = Locked(0), prompts = Locked<[String]>([])
        let host = makeHost(asked: asked, prompts: prompts)
        await host.prefetch(for: t2, after: t1, before: t3, style: .warm, dutch: false, database: db)
        _ = await host.line(for: t2, after: t1, before: t3, style: .warm, dutch: false, database: db)
        _ = await host.line(for: t2b, after: t2, before: t3, style: .warm, dutch: false, database: db)
        XCTAssertTrue(prompts.get().last?.contains(Self.avoidText) ?? false, "Band B was told about while the track played")
    }

    func testDJKeepsToFactsWhenTheBudgetIsUsedUp() async {
        let asked = Locked(0)
        let host = makeHost(asked: asked, overBudget: { true })
        let line = await host.line(for: t2, after: t1, before: t3, style: .warm, dutch: false, database: db)
        XCTAssertEqual(asked.get(), 0)
        XCTAssertEqual(line?.ai, false)
        XCTAssertFalse(line?.text.isEmpty ?? true)
    }

    // MARK: - The filter preview

    private func poolSize(ofLastMix: Bool = true) throws -> Int {
        let run = try XCTUnwrap(log.read(kind: "runs", limit: 1).first)
        let stages = try XCTUnwrap(run["stages"] as? [[String: Any]])
        let pool = try XCTUnwrap(stages.first { $0["stage"] as? String == "pool" })
        return try XCTUnwrap(pool["pool"] as? Int)
    }

    func testPreviewCountsWhatTheMixWillUse() async throws {
        try await seed(60, live: Set(1...5), demo: Set(6...8), remix: Set(9...11), old: Set(12...14))
        var req = request(nil, count: 10)
        req.decades = [1980]
        let preview = await MixPool.preview(request: req, database: db)
        _ = try await generate(req, ask: nil, config: noKey)
        XCTAssertEqual(preview.count, 46, "60 songs without 5 live, 3 demos, 3 remixes and 3 from the seventies")
        XCTAssertEqual(preview.total, 60)
        XCTAssertEqual(preview.count, try poolSize(), "the counter shows the number the mix works with")
    }

    func testPreviewFollowsTheRoonOnlyLibrary() async throws {
        try await seed(60, localCount: 40)
        let saved = UserDefaults.standard.string(forKey: LibraryMode.defaultsKey)
        defer { UserDefaults.standard.set(saved, forKey: LibraryMode.defaultsKey) }
        LibraryMode.current = .roonOnly
        let roon = await MixPool.preview(request: request(nil), database: db)
        XCTAssertEqual(roon.total, 40, "only the rows that are not Plex's")
        XCTAssertEqual(roon.count, 40)
        _ = try await generate(request(nil), ask: nil, config: noKey)
        XCTAssertEqual(roon.count, try poolSize())
        LibraryMode.current = .plexAndRoon
        let plex = await MixPool.preview(request: request(nil), database: db)
        XCTAssertEqual(plex.total, 60)
    }

    func testPreviewSaysWhenTooFewTracksCarryTheGenre() async throws {
        try await seed(60)
        try await db.pool.write { db in
            for i in 1...3 { try db.execute(sql: "INSERT INTO track_genres (track_id, genre) VALUES (?, 'Jazz')", arguments: ["plex::\(i)"]) }
        }
        var req = request(nil, count: 10)
        req.genres = ["jazz"]
        let sparse = await MixPool.preview(request: req, database: db)
        XCTAssertEqual(sparse.genresApplied, false)
        XCTAssertEqual(sparse.count, 60, "the mix does not narrow by a genre that only a few tracks carry")
        try await db.pool.write { db in
            for i in 4...20 { try db.execute(sql: "INSERT INTO track_genres (track_id, genre) VALUES (?, 'Jazz')", arguments: ["plex::\(i)"]) }
        }
        let enough = await MixPool.preview(request: req, database: db)
        XCTAssertEqual(enough.genresApplied, true)
        XCTAssertEqual(enough.count, 20)
        _ = try await generate(req, ask: nil, config: noKey)
        XCTAssertEqual(enough.count, try poolSize())
    }

    func testPreviewRouteAnswersWithTheSameCount() async throws {
        try await seed(60, live: Set(1...5))
        let router = UnifiedAPIRouter(database: db, runLog: log)
        let body = Data(#"{"exclude_live":true,"genres":["Jazz"]}"#.utf8)
        let res = try need(await router.handle(method: "POST", path: "/api/filter/preview", target: "/api/filter/preview", body: body))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: res.1) as? [String: Any])
        XCTAssertEqual(json["count"] as? Int, 55)
        XCTAssertEqual(json["total"] as? Int, 60)
        XCTAssertEqual(json["genre_applied"] as? Bool, false)
    }

    // MARK: - The monthly AI budget

    func testBudgetAddsUpTheCostOfThisMonthOnly() {
        let now = Date()
        let iso = ISO8601DateFormatter()
        let old = now.addingTimeInterval(-40 * 86_400)
        let records: [[String: Any]] = [
            ["at": iso.string(from: now), "cost": 1.5],
            ["at": iso.string(from: now), "cost": 0.25],
            ["at": iso.string(from: now)],
            ["at": iso.string(from: old), "cost": 9.0],
        ]
        XCTAssertEqual(LLMBudget.spent(records: records, monthOf: now), 1.75, accuracy: 1e-9)
    }

    func testBudgetIsOffByDefault() {
        XCTAssertFalse(LLMBudget.isExhausted(limit: 0, runLog: log))
        log.write(kind: LLMUsage.logKind, record: ["cost": 999.0])
        LLMBudget.forgetSpent()
        XCTAssertFalse(LLMBudget.isExhausted(limit: 0, runLog: log), "no limit, no matter what was spent")
        XCTAssertTrue(LLMBudget.isExhausted(limit: 5, runLog: log))
        XCTAssertFalse(LLMBudget.isExhausted(limit: 1_000, runLog: log))
    }

    func testMixUsesTheLibraryWhenTheBudgetIsUsedUp() async throws {
        try await seed()
        log.write(kind: LLMUsage.logKind, record: ["cost": 5.0, "vendor": "mistral", "model": "m"])
        let calls = Locked(0)
        let out = try await generate(request(), ask: ai(calls: calls), monthlyLimit: 1)
        XCTAssertEqual(calls.get(), 0, "no call may be made when the month's limit is reached")
        assertLibraryMix(out)
        XCTAssertTrue(out.note?.contains("budget") ?? false)
    }

    func testMixUsesTheAIWhileTheBudgetHoldsOrIsOff() async throws {
        try await seed()
        log.write(kind: LLMUsage.logKind, record: ["cost": 0.5, "vendor": "mistral", "model": "m"])
        let withRoom = try await generate(request(), ask: ai(), monthlyLimit: 1)
        XCTAssertTrue(withRoom.ai)
        let off = try await generate(request(), ask: ai(), monthlyLimit: 0)
        XCTAssertTrue(off.ai)
    }

    func testBudgetRouteSavesTheLimit() async throws {
        let saved = LLMBudget.monthlyLimit
        defer { LLMBudget.monthlyLimit = saved; LLMBudget.forgetSpent() }
        let router = UnifiedAPIRouter(database: db, runLog: log)
        let set = try need(await router.handle(
            method: "POST", path: "/api/ai/budget", target: "/api/ai/budget", body: Data(#"{"monthly_limit": 7.5}"#.utf8)))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: set.1) as? [String: Any])
        XCTAssertEqual(json["monthly_limit"] as? Double, 7.5)
        XCTAssertEqual(json["exhausted"] as? Bool, false)
        XCTAssertEqual(LLMBudget.monthlyLimit, 7.5)
        let bad = try need(await router.handle(
            method: "POST", path: "/api/ai/budget", target: "/api/ai/budget", body: Data(#"{"monthly_limit": -3}"#.utf8)))
        XCTAssertTrue(bad.0.hasPrefix("400"))
        XCTAssertEqual(LLMBudget.monthlyLimit, 7.5)
    }
}
