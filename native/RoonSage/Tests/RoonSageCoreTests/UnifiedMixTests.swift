import AudioAnalysis
import Foundation
@testable import RoonSageCore
import XCTest

/// Answers like Plex, and remembers what was asked.
final class PlexStub: URLProtocol, @unchecked Sendable {
    struct State {
        var playlists: [String: (title: String, items: [String])] = [:]
        var requests: [String] = []
        var down = false
        /// Accepts additions without storing them, like Plex does for keys it doesn't know.
        var ignoreAdditions = false
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()

    static func reset(_ s: State = State()) { lock.withLock { state = s } }
    static var current: State { lock.withLock { state } }

    static func client() -> PlexClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PlexStub.self]
        return PlexClient(baseURL: URL(string: "http://plex.test:32400")!, token: "test", session: URLSession(configuration: config))
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let (status, json) = Self.lock.withLock { Self.answer(request.httpMethod ?? "GET", url) }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: json)) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func answer(_ method: String, _ url: URL) -> (Int, [String: Any]) {
        state.requests.append("\(method) \(url.path)")
        if state.down { return (503, [:]) }
        let query = Dictionary((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
                               uniquingKeysWith: { a, _ in a })
        let keys = (query["uri"] ?? "").components(separatedBy: "/").last?.components(separatedBy: ",") ?? []
        let path = url.path.split(separator: "/").map(String.init)
        if url.path == "/identity" { return (200, ["MediaContainer": ["machineIdentifier": "m1"]]) }
        if url.path == "/library/sections" {
            return (200, ["MediaContainer": ["Directory": [["key": "10", "type": "artist", "title": "Audiobooks"],
                                                           ["key": "8", "type": "artist", "title": "Music"],
                                                           ["key": "1", "type": "movie", "title": "Films"]]]])
        }
        if url.path.hasSuffix("/all") {
            return (200, ["MediaContainer": ["totalSize": url.path.contains("/8/") ? 76_271 : 1_391, "size": 0]])
        }
        if url.path == "/playlists" {
            if method == "POST" {
                let id = "9\(state.playlists.count)"
                state.playlists[id] = (query["title"] ?? "", keys)
                return (200, ["MediaContainer": ["Metadata": [["ratingKey": id, "title": query["title"] ?? ""]]]])
            }
            return (200, ["MediaContainer": ["Metadata": state.playlists.map {
                ["ratingKey": $0.key, "title": $0.value.title, "leafCount": $0.value.items.count] as [String: Any]
            }]])
        }
        guard path.first == "playlists", path.count >= 2 else { return (200, ["MediaContainer": [String: Any]()]) }
        guard var list = state.playlists[path[1]] else { return (404, [:]) }
        defer { state.playlists[path[1]] = list }
        if path.count == 2 {
            if let title = query["title"] { list.title = title }
            return (200, [:])
        }
        if method == "GET" {
            return (200, ["MediaContainer": ["Metadata": list.items.map { ["ratingKey": $0, "playlistItemID": "i\($0)"] }]])
        }
        if method == "PUT", path.count == 3, !state.ignoreAdditions { list.items += keys }
        if method == "DELETE", path.count == 4 { list.items.removeAll { "i\($0)" == path[3] } }
        return (200, [:])
    }
}

final class UnifiedMixTests: XCTestCase {
    private var tempDir: URL!
    private var db: DatabaseManager!
    private var log: RunLogStore!
    private let mistral = LLMConfig(provider: .custom, baseURL: "https://api.mistral.ai", model: "mistral-medium-latest", apiKey: "k")

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("roonsage-mix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        db = try DatabaseManager(url: tempDir.appendingPathComponent("library.db"))
        log = RunLogStore(directoryURL: tempDir.appendingPathComponent("logs"))
        PlexStub.reset()
    }

    override func tearDownWithError() throws {
        db = nil
        try? FileManager.default.removeItem(at: tempDir)
    }

    /// 60 songs, each by its own artist, once from Plex and once more as the analyser's row.
    private func seed(_ count: Int = 60) async throws {
        try await db.pool.write { db in
            for i in 1...count {
                for (id, source) in [("local::\(i)", "local"), ("plex::\(i)", "plex")] {
                    try db.execute(sql: """
                        INSERT INTO tracks (id, title, artist, album, album_key, year, is_live, match_key, source)
                        VALUES (?, ?, ?, ?, ?, 1985, 0, ?, ?)
                        """, arguments: [id, "Song \(i)", "Band \(i)", "Album \(i)", "plex::\(1000 + i)", "band \(i)|song \(i)", source])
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
    private func ai(picks count: Int = 40, seen: @escaping @Sendable (String) -> Void = { _ in }) -> SmartMixGenerator.AskAI {
        { system, user, _ in
            if system.contains("search terms") { return Self.reply(#"{"sound":["warm guitar"],"moods":[],"artists":[],"genres":[]}"#) }
            if system.contains("liner note") { return Self.reply(#"{"title":"Warme avond","narrative":"Een fijn verhaal."}"#) }
            seen(user)
            let lines = user.components(separatedBy: "Candidates:\n").last?.components(separatedBy: "\n") ?? []
            let picks = lines.prefix(count).compactMap { line -> String? in
                guard let dot = line.firstIndex(of: "."), let dash = line.range(of: " - ") else { return nil }
                let artist = line[line.index(dot, offsetBy: 2)..<dash.lowerBound]
                return #"{"n":\#(line[..<dot]),"artist":"\#(artist)","reason":"past goed"}"#
            }
            return Self.reply(#"{"picks":[\#(picks.joined(separator: ","))]}"#)
        }
    }

    private func generate(
        _ request: SmartMixGenerator.GenerateRequest, ask: SmartMixGenerator.AskAI?, config: LLMConfig? = nil
    ) async throws -> SmartMixGenerator.MixOutput {
        try await SmartMixGenerator.generate(
            request: request, database: db, tasteModel: TasteModelV2(), discoveryEngine: DiscoveryCornerEngine(),
            runLog: log, llmConfig: config ?? mistral, textEmbed: { _ in [1, 0, 0, 0] }, askAI: ask)
    }

    private func request(_ prompt: String = "warme gitaarmuziek", count: Int = 10) -> SmartMixGenerator.GenerateRequest {
        .init(prompt: prompt, trackCount: count, seasonal: "off", useWeather: false)
    }

    // MARK: - Making a mix

    func testCandidateLinesAreReadableText() {
        let t = UnifiedTrackMeta(id: "plex::1", title: "Brothers in Arms", artist: "Dire Straits", year: 1985, bpm: 80.2, energy: 0.31)
        XCTAssertEqual(SmartMixGenerator.candidateLines([t], moods: ["plex::1": ["Calm"]], groups: ["plex::1": "heard"]),
                       "1. Dire Straits - Brothers in Arms (1985) [80bpm, e3, Calm, heard]")
    }

    func testMixUsesOnlyPlexRowsAndTheAIsReasons() async throws {
        try await seed()
        let box = Locked("")
        let out = try await generate(request(), ask: ai { text in box.set(text) })
        XCTAssertEqual(out.tracks.count, 10)
        XCTAssertTrue(out.tracks.allSatisfy { $0.ratingKey.hasPrefix("plex::") })
        XCTAssertEqual(Set(out.tracks.map(\.artist)).count, 10)
        XCTAssertTrue(out.tracks.allSatisfy { $0.reason == "past goed" })
        XCTAssertEqual(out.playlistTitle, "Warme avond")
        XCTAssertGreaterThan(out.estimatedCost, 0)
        XCTAssertFalse(box.get().contains("SQL"), "the prompt must hold songs, not a dump of a query")
        XCTAssertTrue(box.get().contains("Band "))
    }

    func testMixOfTheDayTakesOnlyWhatBelongsToToday() async throws {
        try await seed()
        // Tomorrow is still this week; the first of January never counts as a day.
        var day = DutchSeasons.DayDate(from: Date(), timeZone: .current).addingDays(1)
        if (day.month, day.day) == (1, 1) { day = day.addingDays(1) }
        for i in 1...30 {
            await db.upsertAlbumEnrichment(AlbumEnrichment(
                albumKey: "band \(i)|album \(i)", artistName: "Band \(i)", albumTitle: "Album \(i)",
                firstReleaseDate: String(format: "1985-%02d-%02d", day.month, day.day), mbFetchedAt: "2026-01-01T00:00:00Z"))
        }
        let schedule = try await MixScheduler.createDayMix(database: db)
        let again = try await MixScheduler.createDayMix(database: db)
        XCTAssertEqual(schedule.id, again.id, "asking twice leaves one playlist")
        var req = try JSONDecoder().decode(SmartMixGenerator.GenerateRequest.self, from: Data(schedule.requestJSON.utf8))
        XCTAssertEqual(req.dayMix, true)
        req.trackCount = 10
        req.useWeather = false
        nonisolated(unsafe) var asked = ""
        let out = try await generate(req, ask: ai { asked = $0 })
        XCTAssertEqual(out.tracks.count, 10)
        XCTAssertTrue(out.tracks.allSatisfy { Int($0.title.dropFirst(5)) ?? 99 <= 30 })
        XCTAssertNotNil(out.momentLabel)
        XCTAssertTrue(asked.contains("This is the mix of the day"))
        XCTAssertTrue(asked.contains("album out \(day.day) "))
    }

    func testMixWithNothingForTodayIsStillMade() async throws {
        try await seed()
        var req = request()
        req.dayMix = true
        let out = try await generate(req, ask: ai())
        XCTAssertEqual(out.tracks.count, 10)
        XCTAssertNil(out.momentLabel)
    }

    func testTheAIReadsWhatASongIsAbout() async throws {
        try await seed()
        await db.upsertTrackLyricTheme(TrackLyricTheme(matchKey: "band 7|song 7", themes: ["vrijheid"], mood: nil, summaryNL: nil, summaryEN: nil))
        nonisolated(unsafe) var asked = ""
        _ = try await generate(request(), ask: ai { asked = $0 })
        let line = asked.components(separatedBy: "\n").first { $0.contains("Band 7 - Song 7") }
        XCTAssertTrue(try XCTUnwrap(line).contains("about vrijheid"))
    }

    func testAIFailureGivesALibraryMixThatSaysSoAndIsLogged() async throws {
        try await seed()
        struct Down: LocalizedError { var errorDescription: String? { "Mistral antwoordt niet." } }
        let out = try await generate(request(), ask: { system, _, _ in
            if system.contains("search terms") { return Self.reply("{}") }
            throw Down()
        })
        XCTAssertEqual(out.tracks.count, 10)
        XCTAssertFalse(out.ai, "a mix without the AI must not look like one")
        XCTAssertTrue(try XCTUnwrap(out.note).contains("Mistral antwoordt niet."))
        let line = try XCTUnwrap(log.read(kind: "runs", limit: 1).first)
        XCTAssertEqual(line["outcome"] as? String, "ok")
        XCTAssertEqual(line["ai"] as? Bool, false)
        XCTAssertEqual(line["ai_note"] as? String, out.note)
    }

    func testTooFewPicksGivesALibraryMixThatSaysSo() async throws {
        try await seed()
        let out = try await generate(request(), ask: ai(picks: 2))
        XCTAssertEqual(out.tracks.count, 10)
        XCTAssertFalse(out.ai)
        XCTAssertEqual(out.note, SmartMixGenerator.WithoutAI.unusable.note(dutch: false))
    }

    func testNoAIConfiguredGivesALibraryMixThatSaysSo() async throws {
        try await seed()
        let out = try await generate(request(), ask: nil, config: LLMConfig(provider: .mistral, baseURL: "", model: "", apiKey: ""))
        XCTAssertEqual(out.tracks.count, 10)
        XCTAssertFalse(out.ai)
        XCTAssertEqual(out.note, SmartMixGenerator.WithoutAI.noKey.note(dutch: false))
        let id = try XCTUnwrap(out.resultID)
        let found = await db.getMixResult(id: id)
        let saved = try XCTUnwrap(found)
        XCTAssertTrue(try XCTUnwrap(saved.requestJSON).contains("without_ai"), "the saved mix still says so")
    }

    func testAFewMissingTracksAreFilledAndCounted() async throws {
        try await seed()
        let out = try await generate(request(), ask: ai(picks: 7))
        XCTAssertEqual(out.tracks.count, 10)
        XCTAssertEqual(out.tracks.filter { $0.reason?.hasPrefix("Aanvulling") ?? false }.count
                       + out.tracks.filter { $0.reason?.hasPrefix("Added") ?? false }.count, 3)
    }

    func testBannedAndLeftOutTracksStayOutUnderEitherName() async throws {
        try await seed(14)
        try await db.recordMixVote(trackID: "3", scheduleID: nil, vote: "down")
        var r = request()
        r.leaveOutKeys = ["4", "plex::5"]
        let out = try await generate(r, ask: ai())
        XCTAssertTrue(Set(out.tracks.map(\.ratingKey)).isDisjoint(with: ["plex::3", "plex::4", "plex::5"]))
    }

    func testArtistFilterAllowsSeveralTracksByThatArtist() async throws {
        try await seed(5)
        try await db.pool.write { db in
            for i in 101...112 {
                try db.execute(sql: """
                    INSERT INTO tracks (id, title, artist, album, is_live, match_key, source)
                    VALUES (?, ?, 'Radiohead', 'X', 0, ?, 'plex')
                    """, arguments: ["plex::\(i)", "Tune \(i)", "radiohead|tune \(i)"])
            }
        }
        var r = request(count: 8)
        r.artists = ["Radiohead"]
        r.genreHint = true
        let out = try await generate(r, ask: ai())
        XCTAssertEqual(out.tracks.count, 8)
        XCTAssertEqual(Set(out.tracks.map(\.artist)), ["Radiohead"])
    }

    func testDemosAndTakesStayOutUnlessAskedFor() async throws {
        try await seed(12)
        try await db.pool.write { db in
            try db.execute(sql: "UPDATE tracks SET title = title || ' (Take 6 / Instrumental)' WHERE id = 'plex::2'")
        }
        let plain = try await generate(request(), ask: ai())
        XCTAssertFalse(plain.tracks.contains { $0.ratingKey == "plex::2" })
        let asked = try await generate(request("demo's en studiotakes", count: 12), ask: ai())
        XCTAssertTrue(asked.tracks.contains { $0.ratingKey == "plex::2" })
    }

    func testLiveAndOuttakesAreRecognisedAsWords() {
        for (title, album) in [
            ("Stayin' Alive", "Saturday Night Fever"), ("Olivia", "Take Me Home"), ("Live and Let Die (Main Title)", "All The Best"),
            ("Piano Concerto No. 3 in C Minor: II. Largo", "Beethoven: Piano Concertos"), ("Someday (Acoustic)", "Human (Deluxe)"),
            ("Live to Tell", "True Blue"), ("Live For Your Love", "Small Changes"),
        ] { XCTAssertFalse(TrackIdentity.looksLive(title: title, context: album), title) }
        for (title, album) in [
            ("Hotel California (Live)", "Hell Freezes Over"), ("Sultans of Swing - Live at the BBC", "X"), ("Layla", "Unplugged"),
            ("Time", "Hans Zimmer Live"), ("In My Place", "Live 2012"), ("Alchemy", "Alchemy: Dire Straits Live"),
        ] { XCTAssertTrue(TrackIdentity.looksLive(title: title, context: album), title) }
        for t in ["Penny Lane (Take 6 / Instrumental)", "Tango in the Night (Demo; 2017 Remaster)", "Raincheck (take 4)",
                  "One More Rainy Day (BBC Top Gear Session)", "Vanilla Queen part 1 (Rough Mix)"] {
            XCTAssertTrue(TrackIdentity.looksLikeOuttake(title: t), t)
        }
        for t in ["Demolition Man", "Take Five", "Take On Me (Extended Version)", "Demons", "Blue Rondo (Remastered)", "Take 5"] {
            XCTAssertFalse(TrackIdentity.looksLikeOuttake(title: t), t)
        }
    }

    func testTestRunIsNotRemembered() async throws {
        try await seed()
        var r = request()
        r.test = true
        let out = try await generate(r, ask: ai())
        XCTAssertNil(out.resultID)
        let kept = await db.listMixResults()
        XCTAssertTrue(kept.isEmpty)
        XCTAssertEqual(log.read(kind: "runs", limit: 1).first?["test"] as? Bool, true)
    }

    // MARK: - Reading requests and answers

    func testRequestFromMediaSageIsRead() throws {
        let json = #"{"prompt":"x","decades":["1980s","1990s"],"track_count":25,"moment_auto":true,"refinement_answers":null,"min_rating":"?"}"#
        let r = try JSONDecoder().decode(SmartMixGenerator.GenerateRequest.self, from: Data(json.utf8))
        XCTAssertEqual(r.decades, [1980, 1990])
        XCTAssertEqual(r.trackCount, 25)
        XCTAssertEqual(r.momentAuto, true)
        XCTAssertNil(r.minRating)
    }

    func testPickWithSlippedNumberIsFoundByArtistAndTitle() {
        let list = [UnifiedTrackMeta(id: "plex::1", title: "One", artist: "U2"),
                    UnifiedTrackMeta(id: "plex::2", title: "Africa", artist: "Toto")]
        XCTAssertEqual(MixSelection.resolve(.init(number: 1, artist: "Toto", title: "Africa"), in: list)?.id, "plex::2")
        XCTAssertEqual(MixSelection.resolve(.init(number: 1, artist: "U2"), in: list)?.id, "plex::1")
        XCTAssertNil(MixSelection.resolve(.init(number: 1, artist: "Queen", title: "Innuendo"), in: list))
    }

    func testQuotaLetsOtherGroupsGoFirst() {
        let list = (1...6).map { UnifiedTrackMeta(id: "plex::\($0)", title: "S\($0)", artist: "A\($0)") }
        let groups = Dictionary(uniqueKeysWithValues: list.enumerated().map { ($1.id, $0 < 4 ? "heard" : "new") })
        let out = MixSelection.choose(picks: (1...6).map { .init(number: $0) }, candidates: list, count: 4,
                                      groups: groups, quota: ["heard": 2, "new": 2])
        XCTAssertEqual(Set(out.tracks.map(\.id)), ["plex::1", "plex::2", "plex::5", "plex::6"])
    }

    func testNoArtistFillsTheMix() {
        // The AI's list: five songs by one artist first, then ten artists.
        let same = (1...5).map { UnifiedTrackMeta(id: "plex::\($0)", title: "S\($0)", artist: "Simon") }
        let others = (6...9).map { UnifiedTrackMeta(id: "plex::\($0)", title: "S\($0)", artist: "A\($0)") }
        let extra = (20...30).map { UnifiedTrackMeta(id: "plex::\($0)", title: "S\($0)", artist: "B\($0)") }
        let list = same + others + extra
        var out = MixSelection.choose(picks: (1...9).map { .init(number: $0) }, candidates: list, count: 10)
        XCTAssertEqual(out.tracks.filter { $0.artist == "Simon" }.count, 2)
        XCTAssertEqual(MixSelection.fill(&out, from: list, count: 10, scores: [:], reason: "x"), 4)
        XCTAssertEqual(out.tracks.count, 10)
        // With nobody else left, the rest of the AI's picks is better than a short mix.
        var alone = MixSelection.choose(picks: (1...5).map { .init(number: $0) }, candidates: same, count: 4)
        _ = MixSelection.fill(&alone, from: same, count: 4, scores: [:], reason: "x")
        XCTAssertEqual(alone.tracks.count, 4)
    }

    func testCandidatesAreSpreadOverArtistsAndHoldNewOnes() {
        let many = (1...20).map { UnifiedTrackMeta(id: "a\($0)", title: "S\($0)", artist: "Band") }
        let rest = (1...20).map { UnifiedTrackMeta(id: "b\($0)", title: "S\($0)", artist: "Solo \($0)") }
        XCTAssertEqual(MixSelection.spread(many + rest, perArtist: 5, needed: 10, except: []).count, 25)
        XCTAssertEqual(MixSelection.spread(many + rest, perArtist: 5, needed: 30, except: []).count, 30, "filled up")
        XCTAssertEqual(MixSelection.spread(many + rest, perArtist: 5, needed: 10, except: ["band"]).count, 40)
        let mixed = MixSelection.withNew(many, ranked: many + rest, share: 0.3) { $0.id.hasPrefix("b") }
        XCTAssertEqual(mixed.count, 20)
        XCTAssertEqual(mixed.filter { $0.id.hasPrefix("b") }.map(\.id), ["b1", "b2", "b3", "b4", "b5", "b6"])
        XCTAssertTrue(mixed.contains { $0.id == "a1" })
    }

    func testBriefKeepsOnlyKnownTags() {
        let b = MixBrief.parse(#"{"sound":["soft piano"],"moods":["calm","Nope"],"genres":["JAZZ"],"artists":["Air"]}"#,
                               moods: ["Calm"], genres: ["Jazz"])
        XCTAssertEqual(b, MixBrief(sound: ["soft piano"], moods: ["Calm"], artists: ["Air"], genres: ["Jazz"]))
    }

    func testSoundAffinityRewardsTheClosestOnly() {
        let n = 40
        let flat = (0..<n).flatMap { i -> [Float] in [cos(Float(i) * 0.03), sin(Float(i) * 0.03)] }
        let keys = (0..<n).map { "plex::\($0)" }
        let b = SoundAffinity.bonuses(queries: [[1, 0]], matrix: .init(keys: keys, matchKeys: keys, dim: 2, rawFlat: flat), allowed: Set(keys))
        XCTAssertEqual(b["plex::0"] ?? 0, 3, accuracy: 0.001)
        XCTAssertNil(b["plex::20"])
        XCTAssertLessThan(b.count, 8)
    }

    func testMultiAnchorSoundAffinityRewardsBothFacets() {
        var vectors: [[Float]] = [
            [1, 0],           // pure facet A
            [0, 1],           // pure facet B
            [0.7071, 0.7071], // midpoint
        ]
        for i in 0..<37 {
            let angle = Float(0.2 + Double(i) * 0.03)
            vectors.append([-cos(angle), -sin(angle)])
        }
        let keys = vectors.indices.map { "plex::\($0)" }
        let matrix = EmbeddingMatrix(keys: keys, matchKeys: keys, dim: 2, rawFlat: vectors.flatMap { $0 })
        let b = SoundAffinity.bonuses(queries: [[1, 0], [0, 1]], matrix: matrix, allowed: Set(keys))
        let bonusA = b["plex::0"] ?? 0
        let bonusB = b["plex::1"] ?? 0
        let bonusMid = b["plex::2"] ?? 0
        XCTAssertGreaterThan(bonusA, bonusMid)
        XCTAssertGreaterThan(bonusB, bonusMid)
        XCTAssertGreaterThan(bonusA, 2.0)
        XCTAssertGreaterThan(bonusB, 2.0)
        XCTAssertNil(b["plex::20"])
    }

    func testParseFlatDoubleMapHandlesNegativesAndScientificNotation() {
        let parsed = UnifiedTrackMeta.parseFlatDoubleMap(
            #"{"relaxed":-0.017677683, "sad": 1.5e-2, "party": 0.5, "zero": 0}"#
        )
        XCTAssertEqual(parsed["relaxed"] ?? 99, -0.017677683, accuracy: 1e-9)
        XCTAssertEqual(parsed["sad"] ?? 99, 0.015, accuracy: 1e-9)
        XCTAssertEqual(parsed["party"] ?? 99, 0.5, accuracy: 1e-9)
        XCTAssertEqual(parsed["zero"] ?? 99, 0.0, accuracy: 1e-9)

        let escaped = UnifiedTrackMeta.parseFlatDoubleMap(#"{"a\nb": 1.25, "flag": true}"#)
        XCTAssertEqual(escaped, ["a\nb": 1.25])

        XCTAssertTrue(UnifiedTrackMeta.parseFlatDoubleMap(nil).isEmpty)
        XCTAssertTrue(UnifiedTrackMeta.parseFlatDoubleMap("   ").isEmpty)
        XCTAssertTrue(UnifiedTrackMeta.parseFlatDoubleMap("{}").isEmpty)
        XCTAssertTrue(UnifiedTrackMeta.parseFlatDoubleMap("not-json").isEmpty)
    }

    func testCandidateLinesIncludeValenceTimbreAndCalibratedClapMoodFallback() {
        var dicts: [[String: Float]] = []
        for i in 0..<10 {
            let jitter = Float(i) * 0.01
            dicts.append(["danceable": 0.80 + jitter, "sad": 0.10 + jitter, "relaxed": 0.20 + jitter])
        }
        let cal = MoodCalibration(moodDictionaries: dicts)
        let fallbackTrack = UnifiedTrackMeta(
            id: "plex::1", title: "Winter", artist: "Artist A", year: 1998,
            bpm: 78, energy: 0.24,
            attributesJSON: #"{"valence":0.21,"acousticness":0.80,"instrumentalness":0.70}"#,
            moodsJSON: #"{"danceable":0.82,"sad":0.65,"relaxed":0.10}"#
        )
        let plexMoodTrack = UnifiedTrackMeta(
            id: "plex::2", title: "Pulse", artist: "Artist B", year: 2021,
            bpm: 124, energy: 0.86,
            attributesJSON: #"{"valence":0.82,"acousticness":0.10,"instrumentalness":0.10}"#,
            moodsJSON: #"{"happy":0.95,"sad":0.01}"#
        )
        let lines = SmartMixGenerator.candidateLines(
            [fallbackTrack, plexMoodTrack],
            moods: ["plex::2": ["Warm"]],
            groups: ["plex::1": "new", "plex::2": "heard"],
            moodCalibration: cal
        ).components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0], "1. Artist A - Winter (1998) [78bpm, e2, v2, acoustic, instrumental, sad, new]")
        XCTAssertEqual(lines[1], "2. Artist B - Pulse (2021) [124bpm, e9, v8, electronic, Warm, heard]")
    }

    func testClapMoodTargetsAndPipelineFallbackWithoutPlexMoods() async throws {
        let warm = SmartMixGenerator.clapMoodTargets(for: ["Warm", "Intimate"])
        XCTAssertTrue(warm.moods.contains("relaxed"))
        XCTAssertEqual(warm.valenceSign, 0)

        let dark = SmartMixGenerator.clapMoodTargets(for: ["Melancholy", "Poignant"])
        XCTAssertTrue(dark.moods.contains("sad"))
        XCTAssertEqual(dark.valenceSign, -1)

        let bright = SmartMixGenerator.clapMoodTargets(for: ["Cheerful", "Party"])
        XCTAssertTrue(bright.moods.contains("happy"))
        XCTAssertTrue(bright.moods.contains("party"))
        XCTAssertEqual(bright.valenceSign, 1)

        let mixed = SmartMixGenerator.clapMoodTargets(for: ["Happy", "Sad"])
        XCTAssertEqual(mixed.valenceSign, 0)

        try await seed(20)
        try await db.pool.write { db in
            for i in 1...20 {
                let isSad = i <= 10
                let attrs = isSad
                    ? #"{"valence":0.12,"acousticness":0.82,"instrumentalness":0.1}"#
                    : #"{"valence":0.88,"acousticness":0.10,"instrumentalness":0.1}"#
                let moods = isSad
                    ? #"{"sad":0.80,"relaxed":0.60,"happy":0.05,"danceable":0.70}"#
                    : #"{"sad":0.05,"relaxed":0.10,"happy":0.85,"danceable":0.72}"#
                try db.execute(sql: """
                    UPDATE track_audio_features SET attributes = ?, moods = ? WHERE match_key = ?
                    """, arguments: [attrs, moods, "band \(i)|song \(i)"])
            }
        }
        let briefPrompt = Locked("")
        let candidatePrompt = Locked("")
        let out = try await generate(request("melancholische avond", count: 10), ask: { system, user, _ in
            if system.contains("search terms") {
                briefPrompt.set(system)
                return Self.reply(#"{"sound":["soft piano"],"moods":["sad"],"artists":[],"genres":[]}"#)
            }
            if system.contains("liner note") {
                return Self.reply(#"{"title":"Stille avond","narrative":"Rustige nummers."}"#)
            }
            candidatePrompt.set(user)
            let lines = user.components(separatedBy: "Candidates:\n").last?.components(separatedBy: "\n") ?? []
            let picks = lines.prefix(15).compactMap { line -> String? in
                guard let dot = line.firstIndex(of: "."), let dash = line.range(of: " - ") else { return nil }
                let artist = line[line.index(dot, offsetBy: 2)..<dash.lowerBound]
                return #"{"n":\#(line[..<dot]),"artist":"\#(artist)","reason":"past goed"}"#
            }
            return Self.reply(#"{"picks":[\#(picks.joined(separator: ","))]}"#)
        })
        XCTAssertEqual(out.tracks.count, 10)
        XCTAssertTrue(briefPrompt.get().contains("danceable, aggressive, happy, party, relaxed, sad"))
        XCTAssertTrue(candidatePrompt.get().contains("v1, acoustic"))
        XCTAssertTrue(candidatePrompt.get().contains("sad"))
        XCTAssertTrue(candidatePrompt.get().contains("v9, electronic"))
        let runRecord = try XCTUnwrap(log.read(kind: "runs", limit: 1).first)
        let stages = try XCTUnwrap(runRecord["stages"] as? [[String: Any]])
        let flow = try XCTUnwrap(stages.first { $0["stage"] as? String == "flow" })
        XCTAssertNotNil(flow["sonic_avg_sim"] as? Double)
    }

    func testRemixesFilteredUnlessAskedFor() async throws {
        try await seed(12)
        try await db.pool.write { db in
            try db.execute(sql: "UPDATE tracks SET title = title || ' (Club Mix)' WHERE id = 'plex::2'")
        }
        let plain = try await generate(request("rustige ochtendmuziek", count: 12), ask: ai())
        XCTAssertFalse(plain.tracks.contains { $0.ratingKey == "plex::2" })
        let asked = try await generate(request("vrolijke disco en club remix", count: 12), ask: ai())
        XCTAssertTrue(asked.tracks.contains { $0.ratingKey == "plex::2" })
    }

    func testDuoCollaborationSharesCooldownAndListenerBalance() {
        let classified = ListenerBalance.classify(
            artist: "Mark Knopfler and Emmylou Harris",
            title: "All the Roadrunning",
            heardSongs: [],
            artistCounts: ["mark knopfler": 5]
        )
        XCTAssertEqual(classified, ListenerBalance.artist)

        let duo = UnifiedTrackMeta(id: "plex::10", title: "All the Roadrunning", artist: "Mark Knopfler and Emmylou Harris")
        let recent = [VarietyEngine.RecentTrackRef(trackID: "plex::1", artist: "Mark Knopfler", title: "Local Hero", runID: "r1", scheduleID: "s1", hoursAgo: 2)]
        let pens = VarietyEngine.artistPenalties(pool: [duo], recent: recent)
        XCTAssertEqual(pens["plex::10"] ?? 0, -VarietyEngine.artistPenaltyPerRun, accuracy: 1e-6)
        XCTAssertTrue(VarietyEngine.recentArtists(from: recent, withinHours: 24).contains("mark knopfler"))

        let solo = UnifiedTrackMeta(id: "plex::1", title: "Local Hero", artist: "Mark Knopfler")
        let other = UnifiedTrackMeta(id: "plex::2", title: "Blue", artist: "Other Band")
        let chosen = MixSelection.choose(
            picks: [.init(number: 1), .init(number: 2), .init(number: 3)],
            candidates: [solo, duo, other],
            count: 2
        )
        XCTAssertEqual(Set(chosen.tracks.map(\.id)), ["plex::1", "plex::2"])
    }

    func testCompilationCopyCannotBypassAvoid() async throws {
        try await seed(14)
        try await db.pool.write { db in
            try db.execute(sql: """
                INSERT INTO tracks (id, title, artist, album, album_key, year, is_live, match_key, source)
                VALUES
                  ('plex::901', 'Lovely Day', 'Bill Withers', 'Menagerie', 'plex::9001', 1977, 0, 'bill withers\u{1f}lovely day', 'plex'),
                  ('plex::902', 'Lovely Day', 'Bill Withers', 'Lean on Me: The Best of Bill Withers', 'plex::9002', 1994, 0, 'bill withers\u{1f}lovely day', 'plex')
                """)
        }
        var r = request("warme soul", count: 10)
        r.leaveOutKeys = ["plex::901"]
        let out = try await generate(r, ask: ai())
        XCTAssertFalse(out.tracks.contains { $0.ratingKey == "plex::901" || $0.ratingKey == "plex::902" })
    }

    func testScheduledMixLogsResolvedMomentTitleInRunsLog() async throws {
        try await seed()
        PlexStub.reset(.init(playlists: ["7": ("Dagdeelmix · Maandagnacht", [])]))
        _ = try await schedule(playlist: "7", title: "Dagdeelmix · Maandagnacht", frequency: "dayparts", moment: true)
        let done = try await run()
        let out = try XCTUnwrap(done)
        let label = try XCTUnwrap(out.momentLabel)
        let expectedTitle = MixScheduler.momentTitle("Dagdeelmix · Maandagnacht", label: label)
        let logged = try XCTUnwrap(log.read(kind: "runs", limit: 1).first)
        XCTAssertEqual(logged["schedule"] as? String, expectedTitle)
    }

    func testReasoningModelGetsNoTemperature() {
        var body: [String: Any] = [:]
        LLMClient.applySampling(to: &body, model: "mistral-5-flash", temperature: 0.4, maxTokens: 2000)
        XCTAssertNil(body["temperature"])
        XCTAssertNotNil(body["reasoning_effort"])
        body = [:]
        LLMClient.applySampling(to: &body, model: "mistral-medium-latest", temperature: 0.4, maxTokens: 2000)
        XCTAssertEqual(body["temperature"] as? Double, 0.4)
    }

    func testCostIsKnownForMistralBehindACustomAddress() {
        XCTAssertGreaterThan(ModelCatalog.estimateCost(config: mistral, promptTokens: 100_000, completionTokens: 1000), 0)
    }

    func testPlexTokenComesFromTheMacPreferences() throws {
        let home = tempDir.appendingPathComponent("home")
        let file = home.appendingPathComponent(PlexClient.macPreferencesPlist)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["PlexOnlineToken": "geheim"], format: .binary, options: 0)
        try plist.write(to: file)
        XCTAssertEqual(PlexClient.localToken(home: home), "geheim")
    }

    func testAudiobooksAreNotTheMusicLibrary() async throws {
        let section = try await PlexStub.client().musicSection()
        XCTAssertEqual(section?.key, "8")
    }

    // MARK: - Schedules

    private func schedule(
        playlist: String?, title: String = "Dagdeelmix · Vrijdagmiddag", frequency: String = "dayparts", moment: Bool = true
    ) async throws -> ScheduledMixRecord {
        let s = ScheduledMixRecord(
            id: "s1", playlistID: playlist, playlistTitle: title, frequency: frequency, hour: 5, weekday: 0,
            timezone: "Europe/Amsterdam",
            requestJSON: #"{"prompt":"iets moois","track_count":10,"seasonal":"off","use_weather":false,"moment_auto":\#(moment)}"#,
            enabled: true, nextRunAt: nil, lastRunAt: nil, runningSince: nil, failureCount: 0, lastError: nil, costPerRun: 0,
            createdAt: "2026-12-25T00:00:00Z")
        try await db.upsertScheduledMix(s)
        return s
    }

    private func run(ask: SmartMixGenerator.AskAI? = nil, plex: PlexClient? = PlexStub.client()) async throws -> SmartMixGenerator.MixOutput? {
        try await MixScheduler().runSchedule(
            id: "s1", database: db, tasteModel: TasteModelV2(), discoveryEngine: DiscoveryCornerEngine(), plexClient: plex,
            runLog: log, llmConfig: mistral, askAI: ask ?? ai())
    }

    func testMomentTitleReplacesTheOldMoment() {
        XCTAssertEqual(MixScheduler.momentTitle("Dagdeelmix · Vrijdagmiddag", label: "zaterdagavond"), "Dagdeelmix · Zaterdagavond")
        XCTAssertEqual(MixScheduler.momentTitle("Mijn mix", label: "zondagochtend"), "Mijn mix · Zondagochtend")
        XCTAssertEqual(MixScheduler.baseTitle("Regenachtige middag"), "Regenachtige middag")
    }

    func testRefreshReplacesTheTracksAndRenamesThePlaylist() async throws {
        try await seed()
        PlexStub.reset(.init(playlists: ["7": ("Dagdeelmix · Vrijdagmiddag", ["1", "2", "3"])]))
        _ = try await schedule(playlist: "7")
        let done = try await run()
        let out = try XCTUnwrap(done)
        let list = try XCTUnwrap(PlexStub.current.playlists["7"])
        XCTAssertEqual(Set(list.items), Set(out.tracks.compactMap { TrackKey.plexRatingKey($0.ratingKey) }))
        XCTAssertTrue(Set(list.items).isDisjoint(with: ["1", "2", "3"]), "a refresh brings other tracks")
        let label = try XCTUnwrap(out.momentLabel)
        XCTAssertEqual(list.title, MixScheduler.momentTitle("Dagdeelmix", label: label))
        let after = await db.getScheduledMix(id: "s1")
        XCTAssertEqual(after?.playlistTitle, list.title)
        XCTAssertEqual(after?.failureCount, 0)
        XCTAssertNotNil(after?.nextRunAt)
        XCTAssertNil(after?.runningSince)
    }

    func testUnreachablePlexCostsNoAIAndIsAFailure() async throws {
        try await seed()
        PlexStub.reset(.init(playlists: ["7": ("X", ["1"])], down: true))
        _ = try await schedule(playlist: "7")
        let asked = Locked(0)
        do {
            _ = try await run(ask: { _, _, _ in asked.set(1); return Self.reply("{}") })
            XCTFail("expected an error")
        } catch {}
        XCTAssertEqual(asked.get(), 0)
        let after = await db.getScheduledMix(id: "s1")
        XCTAssertEqual(after?.failureCount, 1)
        XCTAssertTrue(after?.lastError?.contains("Plex") ?? false)
    }

    func testHalfAcceptedPlaylistKeepsTheOldTracks() async throws {
        try await seed()
        PlexStub.reset(.init(playlists: ["7": ("X", ["1", "2"])], ignoreAdditions: true))
        _ = try await schedule(playlist: "7", title: "X", moment: false)
        do { _ = try await run(); XCTFail("expected an error") } catch {}
        XCTAssertEqual(PlexStub.current.playlists["7"]?.items, ["1", "2"])
        let after = await db.getScheduledMix(id: "s1")
        XCTAssertEqual(after?.failureCount, 1)
    }

    func testDeletedPlaylistIsMadeAgain() async throws {
        try await seed()
        _ = try await schedule(playlist: "7", title: "X", moment: false)
        _ = try await run()
        let after = await db.getScheduledMix(id: "s1")
        XCTAssertEqual(after?.playlistID, "90")
        XCTAssertEqual(PlexStub.current.playlists["90"]?.items.count, 10)
    }

    func testSwitchingOffDuringARunIsKept() async throws {
        try await seed()
        PlexStub.reset(.init(playlists: ["7": ("X", [])]))
        _ = try await schedule(playlist: "7", title: "X", moment: false)
        let db = db!, inner = ai()
        _ = try await run(ask: { system, user, max in
            if var s = await db.getScheduledMix(id: "s1") { s.enabled = false; try await db.upsertScheduledMix(s) }
            return try await inner(system, user, max)
        })
        let after = await db.getScheduledMix(id: "s1")
        XCTAssertEqual(after?.enabled, false)
    }

    func testMakingADagdeelmixTwiceLeavesOne() async throws {
        let old = try await schedule(playlist: "7")
        let again = try await MixScheduler.createDagdeelmix(database: db)
        XCTAssertEqual(again.id, old.id)
        XCTAssertEqual(again.playlistID, "7")
        _ = try await MixScheduler.createOntdekkingsmix(database: db)
        _ = try await MixScheduler.createOntdekkingsmix(database: db, weekday: 2)
        let all = await db.listScheduledMixes()
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all.first(where: MixScheduler.isOntdekkingsmix)?.weekday, 2)
    }

    // MARK: - The API as MacStatus and MediaSage's clients use it

    private func router() -> UnifiedAPIRouter {
        UnifiedAPIRouter(database: db, bridge: .init(textEmbed: { _ in [1, 0, 0, 0] }), runLog: log, plexClient: { PlexStub.client() })
    }

    private func call(_ r: UnifiedAPIRouter, _ method: String, _ target: String, _ body: [String: Any] = [:]) async throws -> (status: String, json: [String: Any]) {
        let path = String(target.split(separator: "?")[0])
        let data = method == "GET" ? Data() : try JSONSerialization.data(withJSONObject: body)
        let handled = await r.handle(method: method, path: path, target: target, body: data)
        let res = try XCTUnwrap(handled)
        let obj = try JSONSerialization.jsonObject(with: res.1)
        return (res.0, obj as? [String: Any] ?? ["list": obj])
    }

    func testPatchChangesOnlyWhatIsSent() async throws {
        _ = try await schedule(playlist: nil)
        let r = try await call(router(), "PATCH", "/api/schedules/s1", ["request": ["track_count": 30], "hour": 8])
        let request = try XCTUnwrap(r.json["request"] as? [String: Any])
        XCTAssertEqual(request["track_count"] as? Int, 30)
        XCTAssertEqual(request["prompt"] as? String, "iets moois")
        XCTAssertEqual(r.json["hour"] as? Int, 8)
    }

    func testSchedulesCarryTheFieldsMacStatusShows() async throws {
        try await seed(3)
        _ = try await schedule(playlist: "7")
        try await db.insertScheduleRun(.init(
            id: "r1", scheduleID: "s1", ranAt: "2026-12-25T11:02:30.619724+00:00", momentLabel: "vrijdagmiddag", narrative: "n",
            trackIDsJSON: #"["1","2"]"#, reasonsJSON: #"{"1":"omdat"}"#, featuresJSON: nil, cost: 0.03, durationSeconds: 60, outcome: "ok", error: nil))
        let r = router()
        let list = try await call(r, "GET", "/api/schedules")
        let s = try XCTUnwrap((list.json["schedules"] as? [[String: Any]])?.first)
        XCTAssertEqual(s["last_track_count"] as? Int, 2)
        XCTAssertEqual(s["total_cost"] as? Double ?? 0, 0.03, accuracy: 0.0001)
        let tracks = try await call(r, "GET", "/api/schedules/s1/tracks")
        let first = try XCTUnwrap((tracks.json["tracks"] as? [[String: Any]])?.first)
        XCTAssertEqual(first["rating_key"] as? String, "plex::1")
        XCTAssertEqual(first["reason"] as? String, "omdat")
        XCTAssertEqual(first["banned"] as? Bool, false)
        XCTAssertEqual(tracks.json["arc"] as? String, "steady")
        let hist = try await call(r, "GET", "/api/schedules/s1/history")
        let run = try XCTUnwrap((hist.json["runs"] as? [[String: Any]])?.first)
        XCTAssertEqual(run["tracks"] as? Int, 2)
        XCTAssertEqual(run["label"] as? String, "vrijdagmiddag")
    }

    func testTracksAnswerUnderTheKeyThatWasAsked() async throws {
        try await seed(3)
        let r = router()
        let sound = try await call(r, "GET", "/api/tracks/sound?keys=1,plex::2")
        XCTAssertEqual(Set((sound.json["tracks"] as? [String: Any] ?? [:]).keys), ["1", "plex::2"])
        let taste = try await call(r, "GET", "/api/tracks/taste?keys=1")
        XCTAssertEqual(((taste.json["tracks"] as? [String: [String: Any]])?["1"])?["group"] as? String, "new")
    }

    func testVoteCanBeTakenBack() async throws {
        let r = router()
        _ = try await call(r, "POST", "/api/feedback", ["rating_key": "5", "vote": "down"])
        var banned = await db.bannedTrackIDs()
        XCTAssertEqual(banned, ["plex::5"])
        let clear = try await call(r, "POST", "/api/feedback", ["rating_key": "plex::5", "vote": "clear"])
        XCTAssertEqual(clear.status, "200 OK")
        banned = await db.bannedTrackIDs()
        XCTAssertTrue(banned.isEmpty)
    }

    func testThumbsDownTakesTheTrackOutNow() async throws {
        PlexStub.reset(.init(playlists: ["7": ("X", ["5", "6"])]))
        _ = try await schedule(playlist: "7")
        let r = try await call(router(), "POST", "/api/feedback", ["rating_key": "5", "vote": "down", "schedule_id": "s1"])
        XCTAssertEqual(r.json["removed"] as? Bool, true)
        XCTAssertEqual(PlexStub.current.playlists["7"]?.items, ["6"])
        let elsewhere = await db.bannedTrackIDs(for: nil)
        XCTAssertTrue(elsewhere.isEmpty, "only banned from this playlist")
    }

    func testSavingTellsWhenPlexRefuses() async throws {
        let r = router()
        let ok = try await call(r, "POST", "/api/playlist", ["name": "N", "rating_keys": ["1", "plex::2"], "description": "d"])
        XCTAssertEqual(ok.json["success"] as? Bool, true)
        let id = try XCTUnwrap(ok.json["playlist_id"] as? String)
        XCTAssertEqual(PlexStub.current.playlists[id]?.items, ["1", "2"])
        PlexStub.reset(.init(down: true))
        let bad = try await call(r, "POST", "/api/playlist", ["name": "N", "rating_keys": ["1"]])
        XCTAssertEqual(bad.json["success"] as? Bool, false)
        XCTAssertNotNil(bad.json["error"] as? String)
    }

    func testMixFromMediaSageStillOpens() async throws {
        try await seed(2)
        try await db.saveMixResult(.init(
            id: "old", resultType: "prompt_playlist", title: "T", subtitle: nil, prompt: "p",
            snapshotJSON: #"{"tracks":[{"rating_key":"1","title":"Song 1","artist":"Band 1","album":"A"}],"track_reasons":{"1":"r"}}"#,
            requestJSON: #"{"prompt":"p"}"#, trackCount: 1, artKey: nil, createdAt: "2026-12-23"))
        let r = router()
        let one = try await call(r, "GET", "/api/results/old")
        let tracks = try JSONDecoder().decode([UnifiedServerClient.TrackDTO].self,
                                              from: Data((one.json["snapshot_json"] as? String ?? "").utf8))
        XCTAssertEqual(tracks.first?.ratingKey, "plex::1")
        XCTAssertEqual(tracks.first?.reason, "r")
        let planned = try await call(r, "POST", "/api/schedules", ["result_id": "old", "playlist_id": "8", "frequency": "weekly", "hour": 9, "weekday": 6])
        XCTAssertEqual(planned.json["prompt"] as? String, "p")
        XCTAssertEqual(planned.json["playlist_title"] as? String, "T")
    }

    func testRoonButtonsSayWhenThereIsNoRoon() async throws {
        let r = router()
        for (path, body) in [("control", ["action": "playpause"]), ("volume", ["how": "mute"]), ("play", ["title": "X"])] {
            let res = try await call(r, "POST", "/api/roon/\(path)", body.merging(["zone_id": "z"]) { a, _ in a })
            XCTAssertNotEqual(res.status, "200 OK", path)
            XCTAssertNotNil(res.json["error"] as? String)
        }
    }

    func testSearchFindsWordsAcrossFieldsOnce() async throws {
        try await seed(12)
        let found = await db.searchUnifiedTracks("band 7 song", limit: 10)
        XCTAssertEqual(found.map(\.id), ["plex::7"])
        let none = await db.searchUnifiedTracks("\"; DROP", limit: 10)
        XCTAssertTrue(none.isEmpty)
    }

    func testHealthAndMenusHaveMacStatusFields() async throws {
        try await seed(3)
        let r = router()
        let h = try await call(r, "GET", "/api/health")
        XCTAssertEqual(h.json["plex_connected"] as? Bool, true)
        for key in ["llm_configured", "roon", "sonic", "audio", "listening", "taste"] { XCTAssertNotNil(h.json[key], key) }
        let d = try await call(r, "GET", "/api/dayparts")
        XCTAssertNotNil(d.json["coming"] as? String)
        try await db.replaceGenreGroups(["Rock": ["Pop Rock"]])
        let g = try await call(r, "GET", "/api/genres/groups")
        XCTAssertEqual((g.json["groups"] as? [[String: Any]])?.first?["name"] as? String, "Rock")
        for path in ["/api/listening", "/api/listening/week?days=7", "/api/listening/recent", "/api/listening/ideas", "/api/library/status", "/api/discovery"] {
            let res = try await call(r, "GET", path)
            XCTAssertEqual(res.status, "200 OK", path)
            XCTAssertFalse(res.json.isEmpty, path)
        }
    }

    func testStaleValueIsReturnedAtOnceWhileANewOneIsMade() async throws {
        let cache = ResponseCache()
        let first = await cache.value("n", seconds: 0, stale: 60) { 1 }
        XCTAssertEqual(first, 1)
        let started = Date()
        let old = await cache.value("n", seconds: 0, stale: 60) { try? await Task.sleep(for: .seconds(1)); return 2 }
        XCTAssertEqual(old, 1)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.8)
        try await Task.sleep(for: .seconds(2))
        let new = await cache.value("n", seconds: 60) { 3 }
        XCTAssertEqual(new, 2)
        let tooOld = await cache.value("n", seconds: 0) { 4 }
        XCTAssertEqual(tooOld, 4)
    }

    func testUpdatingAPlaylistWithANewTitleRenamesIt() async throws {
        try await seed(3)
        PlexStub.reset(.init(playlists: ["90": ("Old name", [])]))
        let res = try await call(router(), "POST", "/api/playlist/update",
                                 ["playlist_id": "90", "title": "New name", "track_keys": ["plex::1", "plex::2"]])
        XCTAssertEqual(res.json["success"] as? Bool, true)
        XCTAssertEqual(PlexStub.current.playlists["90"]?.title, "New name")
        XCTAssertEqual(PlexStub.current.playlists["90"]?.items.count, 2)
    }

    func testALongListenHistoryIsReadToTheEndOrNotStored() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ListensStub.self]
        let sync = ListenBrainzListens(session: URLSession(configuration: config))
        let now = Date(timeIntervalSince1970: 1_798_000_000)
        ListensStub.set(newest: 1_798_000_000, count: 6_550, failAfter: 5)
        do { _ = try await sync.sync(username: "me", database: db, now: now); XCTFail("expected an error") } catch {}
        let stored = await db.newestScrobble()
        XCTAssertNil(stored, "an unfinished import must not move the starting point")
        ListensStub.set(newest: 1_798_000_000, count: 6_550, failAfter: nil)
        let read = try await sync.sync(username: "me", database: db, now: now)
        XCTAssertEqual(read, 6_550)
    }

    // MARK: - Roon-only & LibraryMode (3.4.0)

    func testLibraryModeExplicitRoonOnlyVsPlexAndRoon() async throws {
        let defaults = UserDefaults.standard
        let oldMode = defaults.object(forKey: LibraryMode.defaultsKey)
        let oldSync = defaults.object(forKey: "plex_sync_enabled")
        defer {
            if let oldMode { defaults.set(oldMode, forKey: LibraryMode.defaultsKey) }
            else { defaults.removeObject(forKey: LibraryMode.defaultsKey) }
            if let oldSync { defaults.set(oldSync, forKey: "plex_sync_enabled") }
            else { defaults.removeObject(forKey: "plex_sync_enabled") }
        }

        try await seed(4)
        let allRows = await db.unifiedTrackRows()

        LibraryMode.current = .roonOnly
        XCTAssertEqual(LibraryMode.explicit, .roonOnly)
        XCTAssertFalse(LibraryMode.current.usesPlex)
        let roonPlayable = MixSelection.playable(allRows)
        XCTAssertEqual(roonPlayable.count, 4)
        XCTAssertTrue(roonPlayable.allSatisfy { !TrackKey.isPlex($0.id) })

        let r = router()
        let getCfg = try await call(r, "GET", "/api/config")
        XCTAssertEqual(getCfg.json["library_mode"] as? String, "roon")

        let setRes = try await call(r, "POST", "/api/config", ["library_mode": "plex_roon"])
        XCTAssertEqual(setRes.status, "200 OK")
        XCTAssertEqual(LibraryMode.current, .plexAndRoon)
        let plexPlayable = MixSelection.playable(allRows)
        XCTAssertEqual(plexPlayable.count, 4)
        XCTAssertTrue(plexPlayable.allSatisfy { TrackKey.isPlex($0.id) })
    }

    func testSavePlaylistWorksWithoutPlexWhenRoonM3U8Enabled() async throws {
        let defaults = UserDefaults.standard
        let oldDir = defaults.object(forKey: "roon_playlist_dir")
        let playlistDir = tempDir.appendingPathComponent("roon-playlists", isDirectory: true)
        defer {
            if let oldDir { defaults.set(oldDir, forKey: "roon_playlist_dir") }
            else { defaults.removeObject(forKey: "roon_playlist_dir") }
        }
        RoonM3U8Exporter.playlistDirectory = playlistDir.path

        let soWhatPath = tempDir.appendingPathComponent("so-what.flac").path
        try await db.pool.write { db in
            try db.execute(sql: """
                INSERT INTO tracks (id, title, artist, album, file_path, year, is_live, match_key, source)
                VALUES ('local::1', 'So What', 'Miles Davis', 'Kind of Blue', ?, 1959, 0, 'miles davis|so what', 'local')
                """, arguments: [soWhatPath])
        }

        let noPlexRouter = UnifiedAPIRouter(database: db, runLog: log, plexClient: { nil })
        let res = try await call(noPlexRouter, "POST", "/api/playlist",
                                 ["title": "Jazz Night", "track_keys": ["local::1"]])
        XCTAssertEqual(res.json["success"] as? Bool, true)
        let plex = res.json["plex"] as? [String: Any]
        XCTAssertEqual(plex?["skipped"] as? Bool, true)
        let roon = res.json["roon"] as? [String: Any]
        XCTAssertEqual(roon?["written"] as? Bool, true)
        XCTAssertEqual(roon?["tracks"] as? Int, 1)
    }

    func testScheduledMixWorksWithoutPlexWhenRoonM3U8Enabled() async throws {
        let defaults = UserDefaults.standard
        let oldDir = defaults.object(forKey: "roon_playlist_dir")
        let oldMode = defaults.object(forKey: LibraryMode.defaultsKey)
        let playlistDir = tempDir.appendingPathComponent("roon-sched", isDirectory: true)
        defer {
            if let oldDir { defaults.set(oldDir, forKey: "roon_playlist_dir") }
            else { defaults.removeObject(forKey: "roon_playlist_dir") }
            if let oldMode { defaults.set(oldMode, forKey: LibraryMode.defaultsKey) }
            else { defaults.removeObject(forKey: LibraryMode.defaultsKey) }
        }
        RoonM3U8Exporter.playlistDirectory = playlistDir.path
        LibraryMode.current = .roonOnly

        let rootDir = try XCTUnwrap(tempDir)
        try await seed(60)
        try await db.pool.write { db in
            for i in 1...60 {
                try db.execute(sql: "UPDATE tracks SET file_path = ? WHERE id = ?",
                               arguments: [rootDir.appendingPathComponent("t\(i).flac").path, "local::\(i)"])
            }
        }
        _ = try await schedule(playlist: nil, title: "Morning Mix", moment: false)
        let out = try await run(plex: nil)
        XCTAssertNotNil(out)
        XCTAssertTrue(FileManager.default.fileExists(atPath: playlistDir.appendingPathComponent("Morning Mix.m3u8").path))
        let after = await db.getScheduledMix(id: "s1")
        XCTAssertEqual(after?.failureCount, 0)
        XCTAssertNil(after?.lastError)
    }

    func testScheduledMixWithoutPlexOrRoonFolderFailsBeforeCallingAI() async throws {
        let defaults = UserDefaults.standard
        let oldDir = defaults.object(forKey: "roon_playlist_dir")
        defer {
            if let oldDir { defaults.set(oldDir, forKey: "roon_playlist_dir") }
            else { defaults.removeObject(forKey: "roon_playlist_dir") }
        }
        defaults.removeObject(forKey: "roon_playlist_dir")

        try await seed(10)
        _ = try await schedule(playlist: nil, title: "No Dest", moment: false)
        let asked = Locked(0)
        do {
            _ = try await run(ask: { _, _, _ in asked.set(1); return Self.reply("{}") }, plex: nil)
            XCTFail("expected MixError.noPlaylistDestination")
        } catch let err as MixError {
            XCTAssertEqual(err, .noPlaylistDestination)
        }
        XCTAssertEqual(asked.get(), 0)
    }

    func testWeatherDisabledByDefaultWithoutCoordinates() {
        let defaults = UserDefaults.standard
        let oldOn = defaults.object(forKey: "weather_enabled")
        let oldLat = defaults.object(forKey: "weather_lat")
        let oldLon = defaults.object(forKey: "weather_lon")
        defer {
            if let oldOn { defaults.set(oldOn, forKey: "weather_enabled") }
            else { defaults.removeObject(forKey: "weather_enabled") }
            if let oldLat { defaults.set(oldLat, forKey: "weather_lat") }
            else { defaults.removeObject(forKey: "weather_lat") }
            if let oldLon { defaults.set(oldLon, forKey: "weather_lon") }
            else { defaults.removeObject(forKey: "weather_lon") }
        }
        defaults.removeObject(forKey: "weather_enabled")
        defaults.removeObject(forKey: "weather_lat")
        defaults.removeObject(forKey: "weather_lon")

        XCTAssertFalse(WeatherService.isEnabled)
        XCTAssertEqual(WeatherService.latitude, 0)
        XCTAssertEqual(WeatherService.longitude, 0)
    }
}

/// ListenBrainz with one listen every 1,000 seconds.
final class ListensStub: URLProtocol, @unchecked Sendable {
    private static let state = Locked<(newest: Int, count: Int, failAfter: Int?, asked: Int)>((0, 0, nil, 0))
    static func set(newest: Int, count: Int, failAfter: Int?) { state.set((newest, count, failAfter, 0)) }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var s = Self.state.get()
        s.asked += 1
        Self.state.set(s)
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
        let before = Int(query?.first { $0.name == "max_ts" }?.value ?? "") ?? 0
        let listens = (0..<s.count).lazy.map { s.newest - $0 * 1_000 }.filter { $0 < before }.prefix(100).map {
            ["listened_at": $0, "track_metadata": ["artist_name": "A", "track_name": "T\($0)"]] as [String: Any]
        }
        let failed = s.failAfter.map { s.asked > $0 } ?? false
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: failed ? 500 : 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: ["payload": ["listens": Array(listens)]])) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class Locked<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    func get() -> T { lock.withLock { value } }
    func set(_ v: T) { lock.withLock { value = v } }
}
