import AudioAnalysis
import GRDB
import XCTest
@testable import RoonSageCore

/// The map, original years, endings, the fit between songs, the host's line and starting a mix by itself.
final class ListeningRoomTests: XCTestCase {
    private var dir: URL!
    private var db: DatabaseManager!
    private var router: UnifiedAPIRouter!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("roonsage-room-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        db = try DatabaseManager(url: dir.appendingPathComponent("library.db"))
        router = UnifiedAPIRouter(database: db, runLog: RunLogStore(directoryURL: dir.appendingPathComponent("logs", isDirectory: true)), plexClient: { nil })
    }

    override func tearDownWithError() throws {
        router = nil; db = nil
        try? FileManager.default.removeItem(at: dir)
    }

    private func add(_ n: Int, artist: String = "Pink Floyd", album: String, year: Int, release: String? = nil,
                     bpm: Double = 120, key: String = "8A", live: Bool = false, vector: [Float]? = nil) async throws {
        try await db.pool.write { db in
            try db.execute(sql: """
                INSERT INTO tracks (id, title, artist, album, album_key, year, is_live, match_key, source)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'plex')
                """, arguments: ["plex::\(n)", "Song \(n)", artist, album, "plex::a\(album)", year, live, "mk-\(n)"])
            try db.execute(sql: """
                INSERT INTO track_audio_features (match_key, bpm, camelot, energy, release_date, embedding) VALUES (?, ?, ?, 0.5, ?, ?)
                """, arguments: ["mk-\(n)", bpm, key, release, vector.map { v in v.withUnsafeBytes { Data($0) } }])
        }
    }

    private func call(_ method: String, _ target: String, _ body: [String: Any] = [:]) async throws -> [String: Any] {
        let data = body.isEmpty ? Data() : try JSONSerialization.data(withJSONObject: body)
        let answer = await router.handle(method: method, path: String(target.split(separator: "?")[0]), target: target, body: data)
        let r = try XCTUnwrap(answer)
        XCTAssertEqual(r.0, "200 OK", target)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: r.1) as? [String: Any])
    }

    private func year(_ n: Int) async -> Int? { await db.unifiedTracks(ids: ["plex::\(n)"])["plex::\(n)"]?.year }

    // MARK: - Years

    func testReleaseDateOfTheRecordingReplacesAReissueYear() async throws {
        try await add(1, album: "A", year: 2011, release: "1975-09-12")
        try await add(2, album: "B", year: 2011, release: "2010-12-30")     // a December release, not a reissue
        try await add(3, album: "C", year: 1999, release: "2015-01-01")     // later than the tag: a reissue at Deezer
        try await add(4, album: "D", year: 1999, release: "1900-01-01")     // "unknown"
        await db.takeOriginalYearsFromReleaseDates()
        let years = [await year(1), await year(2), await year(3), await year(4)]
        XCTAssertEqual(years, [1975, 2011, 1999, 1999])

        // Somebody corrects the tag: the stored year has nothing left to add.
        try await db.pool.write { try $0.execute(sql: "UPDATE tracks SET year = 1975 WHERE id = 'plex::1'") }
        await db.takeOriginalYearsFromReleaseDates()
        let left = try await db.pool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM track_original_year") }
        XCTAssertEqual(left, 0)
    }

    func testOwnLibraryEarlierEditionBackfillsOriginalYearForCompilation() async throws {
        try await db.pool.write { db in
            try db.execute(sql: """
                INSERT INTO tracks (id, title, artist, album, year, is_live, match_key, source)
                VALUES
                  ('plex::101', 'Rain Must Fall', 'Queen', 'The Miracle', 1989, 0, 'queen\u{1f}rain must fall', 'plex'),
                  ('plex::102', 'Rain Must Fall', 'Queen', 'Funk', 2025, 0, 'queen\u{1f}rain must fall', 'plex')
                """)
        }
        await db.takeOriginalYearsFromReleaseDates()
        let orig = await db.unifiedTracks(ids: ["plex::101", "plex::102"])
        XCTAssertEqual(orig["plex::101"]?.year, 1989)
        XCTAssertEqual(orig["plex::102"]?.year, 1989)
        // Running a second time must keep the stored original year while the 2025 edition still exists.
        await db.takeOriginalYearsFromReleaseDates()
        let again = await db.unifiedTracks(ids: ["plex::101", "plex::102"])
        XCTAssertEqual(again["plex::102"]?.year, 1989)
    }

    func testAlbumLookupCoversEditionsAndSkipsWhatHasNoYearOfItsOwn() async throws {
        try await add(1, album: "Animals", year: 2018)
        try await add(2, album: "Animals (Deluxe Edition)", year: 2018)
        try await add(3, album: "Greatest Hits", year: 1981)
        try await add(4, album: "Pulse", year: 1995, live: true)
        try await add(5, artist: "Various Artists", album: "Movie", year: 1990)
        let asked = Asked()
        let left = await OriginalYears.update(db) { _, album in await asked.add(album); return .found(1977) }
        XCTAssertEqual(left, 0)
        let albums = await asked.albums
        XCTAssertEqual(albums.count, 1, "one question for all editions, none for a collection, a live album or a compilation")
        XCTAssertTrue(albums[0].hasPrefix("Animals"))
        let years = [await year(1), await year(2), await year(3)]
        XCTAssertEqual(years, [1977, 1977, 1981])
        _ = await OriginalYears.update(db) { _, album in await asked.add(album); return .found(1977) }
        let again = await asked.albums.count
        XCTAssertEqual(again, 1, "an album is asked about once")
    }

    func testNoAnswerIsAskedAgainLater() async throws {
        try await add(1, album: "Animals", year: 2018)
        let left = await OriginalYears.update(db, pause: 0) { _, _ in .noAnswer }
        XCTAssertEqual(left, 1)
        let open = await db.albumsWithoutYearLookup().count
        XCTAssertEqual(open, 1)
    }

    func testChoosingTheReleaseGroup() {
        func group(_ title: String, _ artist: String, _ date: String, type: String = "Album", second: [String] = []) -> [String: Any] {
            ["title": title, "first-release-date": date, "primary-type": type, "secondary-types": second, "artist-credit": [["name": artist]]]
        }
        let floyd = [group("Animals", "Pink Floyd", "1977-01-21"), group("Animals", "Somebody Else", "1960"),
                     group("Animals", "Pink Floyd", "1990", second: ["Live"]), group("Animals", "Pink Floyd", "1976", type: "Single")]
        XCTAssertEqual(OriginalYears.year(in: floyd, artist: "Pink Floyd", album: "Animals (2018 Remix)"), 1977)
        let gabriel = [group("Peter Gabriel", "Peter Gabriel", "1977"), group("Peter Gabriel", "Peter Gabriel", "1978")]
        XCTAssertNil(OriginalYears.year(in: gabriel, artist: "Peter Gabriel", album: "Peter Gabriel"))
    }

    // MARK: - Endings

    private func tone(_ level: (Double) -> Double, seconds: Double = 30, rate: Double = 8000) -> [Float] {
        (0..<Int(seconds * rate)).map { i in
            let t = Double(i) / rate
            return Float(level(t) * 0.6 * sin(2 * .pi * 220 * t))
        }
    }

    func testFadeAndColdEndings() throws {
        let fade = try XCTUnwrap(EndingAnalyzer.classify(tone { $0 < 20 ? 1 : max(0, 1 - ($0 - 20) / 10) }, sampleRate: 8000))
        XCTAssertEqual(fade.kind, .fade)
        let cold = try XCTUnwrap(EndingAnalyzer.classify(tone { $0 < 26 ? 1 : 0 }, sampleRate: 8000))
        XCTAssertEqual(cold.kind, .cold, "silence after the last note is not a fade")
        XCTAssertNil(EndingAnalyzer.classify(tone { _ in 0 }, sampleRate: 8000))
    }

    func testListeningToEndingsStopsWhenTheMusicIsAway() async throws {
        for n in 1...4 { try await add(n, album: "A", year: 2000) }
        let more = await ListeningRoomJobs.listenToEndings(db, pause: 0) { key in
            switch key {
            case "mk-1": .measured(TrackEnding(kind: .fade, windDown: 6))
            case "mk-2": .unreadable
            default: .unavailable
            }
        }
        XCTAssertFalse(more)
        let open = await db.tracksWithoutEnding(limit: 10)
        XCTAssertEqual(open, ["mk-3", "mk-4"], "a damaged file is not tried again, an absent drive is")
        let ending = await db.unifiedTracks(ids: ["plex::1"])["plex::1"]?.ending
        XCTAssertEqual(ending, "fade")
    }

    // MARK: - Fit

    func testMixFit() {
        XCTAssertEqual(MixFit(bpm: 120, key: "8A", nextBPM: 121, nextKey: "8A").steps, 5)
        XCTAssertEqual(MixFit(bpm: 120, key: "8A", nextBPM: 121, nextKey: "9A").steps, 4)
        XCTAssertEqual(MixFit(bpm: 120, key: "8A", nextBPM: 170, nextKey: "3B").steps, 1)
        XCTAssertEqual(MixFit(bpm: 70, key: "8A", nextBPM: 140, nextKey: "8A").tempoChange, 0, "double tempo is felt as the same")
        XCTAssertNil(MixFit(bpm: nil, key: "8A", nextBPM: 140, nextKey: "8A").steps)
    }

    func testOrderPutsSongsThatFitNextToEachOther() {
        func song(_ n: Int, _ bpm: Double, _ key: String, _ energy: Double, artist: String? = nil) -> UnifiedTrackMeta {
            UnifiedTrackMeta(id: "\(n)", title: "S\(n)", artist: artist ?? "Artist \(n)", album: "A", bpm: bpm, camelot: key, energy: energy)
        }
        func fit(_ l: [UnifiedTrackMeta]) -> Double { zip(l, l.dropFirst()).map { MixFit(from: $0, to: $1).score ?? 0 }.reduce(0, +) / Double(l.count - 1) }
        func strays(_ l: [UnifiedTrackMeta], _ arc: String) -> Double {
            l.enumerated().map { abs($1.energy! - SmartMixGenerator.targetEnergy(position: Double($0) / Double(l.count - 1), arc: arc)) }.reduce(0, +) / Double(l.count)
        }
        // Two kinds of song, taking turns.
        let mixed = (0..<8).map { $0.isMultiple(of: 2) ? song($0, 120, "8A", 0.55) : song($0, 88, "2B", 0.55) }
        let sorted = SmartMixGenerator.smoothed(mixed) { _ in 0.55 }
        XCTAssertEqual(zip(sorted, sorted.dropFirst()).filter { $0.bpm != $1.bpm }.count, 1, "one jump is all it takes")
        XCTAssertEqual(Set(sorted.map(\.id)), Set(mixed.map(\.id)))

        // A rising mix still rises, and one artist is never heard twice in a row.
        let tempos = [84.0, 97, 110, 121, 133, 146], keys = ["8A", "3B", "9A", "12A", "8B"]
        let pool = (0..<24).map { song($0, tempos[$0 * 5 % 6], keys[$0 * 3 % 5], 0.2 + Double($0 * 7 % 24) / 32, artist: $0 < 4 ? "Same" : nil) }
        let byEnergy = pool.sorted { $0.energy! < $1.energy! }
        let rising = SmartMixGenerator.orderByFlow(tracks: pool, arc: "build")
        XCTAssertGreaterThan(fit(rising), fit(byEnergy) + 0.15)
        XCTAssertLessThan(strays(rising, "build"), 0.12)
        XCTAssertFalse(zip(rising, rising.dropFirst()).contains { $0.artist == $1.artist })
    }

    func testOrderByFlowGroupsSonicallySimilarTracks() {
        let mixed = (0..<8).map { i in
            UnifiedTrackMeta(id: "\(i)", title: "S\(i)", artist: "Artist \(i)", album: "A", bpm: 110, camelot: "8A", energy: 0.55)
        }
        let embeds = Dictionary(uniqueKeysWithValues: mixed.enumerated().map { idx, t in
            (t.id, idx.isMultiple(of: 2) ? [Float(1), 0, 0, 0] : [Float(0), 1, 0, 0])
        })
        let ordered = SmartMixGenerator.orderByFlow(tracks: mixed, arc: "steady", embeddings: embeds)
        XCTAssertEqual(Set(ordered.map(\.id)), Set(mixed.map(\.id)))
        let clusterJumps = zip(ordered, ordered.dropFirst()).filter { embeds[$0.id] != embeds[$1.id] }.count
        XCTAssertEqual(clusterJumps, 1)
    }

    func testBuildArcDoesNotSagAtFinaleWithWaveAndSonicEmbeddings() {
        let energies = [0.25, 0.30, 0.35, 0.42, 0.48, 0.55, 0.62, 0.68, 0.75, 0.80, 0.85, 0.90]
        let tracks = energies.enumerated().map { idx, e in
            UnifiedTrackMeta(id: "\(idx)", title: "T\(idx)", artist: "Artist \(idx)", album: "A", bpm: 112, camelot: "8A", energy: e)
        }
        // Adversarial embeddings: quietest tracks share vector with loudest tracks
        var embeds: [String: [Float]] = [:]
        for idx in 0..<tracks.count {
            embeds["\(idx)"] = (idx <= 1 || idx >= 9) ? [1, 0, 0, 0] : [0, 1, 0, 0]
        }
        let ordered = SmartMixGenerator.orderByFlow(tracks: tracks, arc: "build", waveAmplitude: 0.12, embeddings: embeds)
        let avg: (ArraySlice<UnifiedTrackMeta>) -> Double = { slice in
            slice.compactMap(\.energy).reduce(0, +) / Double(slice.count)
        }
        let first3 = avg(ordered.prefix(3))
        let mid3 = avg(ordered[4..<7])
        let last3 = avg(ordered.suffix(3))
        XCTAssertLessThan(first3, mid3)
        XCTAssertLessThan(mid3, last3)
        XCTAssertGreaterThan(last3, 0.75)
    }

    func testFitAndTracksRoutes() async throws {
        try await add(1, album: "A", year: 2000)
        try await add(2, album: "A", year: 2000, bpm: 121)
        let answer = try await call("POST", "/api/dj/fit", ["track_keys": ["1", "plex::2", "9"]])
        let fits = try XCTUnwrap(answer["fits"] as? [Any])
        XCTAssertEqual(fits.count, 2)
        XCTAssertEqual((fits[0] as? [String: Any])?["fit"] as? Int, 5)
        XCTAssertTrue(fits[1] is NSNull)
        let tracks = try await call("POST", "/api/sonic/tracks", ["track_keys": ["plex::2", "plex::1"]])["tracks"] as? [[String: Any]]
        XCTAssertEqual(tracks?.compactMap { $0["rating_key"] as? String }, ["plex::2", "plex::1"])
    }

    // MARK: - Map

    func testGalaxyIsMadeInTheBackgroundAndThenServed() async throws {
        for n in 0..<40 {
            var v = [Float](repeating: 0.01 * Float(n % 7), count: 8)
            v[n < 20 ? 0 : 5] = 1
            try await add(n + 1, album: "A", year: 2000, vector: v)
        }
        let first = try await call("GET", "/api/sonic/galaxy")
        XCTAssertEqual(first["building"] as? Bool, true)
        _ = await router.soundMap.refreshIfStale(db)
        await router.cache.forget("galaxy")
        let map = try await call("GET", "/api/sonic/galaxy")
        XCTAssertEqual(map["count"] as? Int, 40)
        XCTAssertEqual(map["building"] as? Bool, false)
        for column in ["ids", "x", "y", "energy", "year", "genre", "key", "bpm", "plays", "days_ago"] {
            XCTAssertEqual((map[column] as? [Any])?.count, 40, column)
        }
        XCTAssertTrue(try XCTUnwrap(map["key"] as? [Int]).allSatisfy { $0 == 7 }) // "8A" -> index 7
        XCTAssertTrue(try XCTUnwrap(map["bpm"] as? [Int]).allSatisfy { $0 == 120 })
        XCTAssertNotNil(map["trail"] as? [String])
        XCTAssertTrue(try XCTUnwrap(map["x"] as? [Int]).allSatisfy { (0...4095).contains($0) })
        let state = await SoundMapService.state(db)
        XCTAssertFalse(state.isStale)
    }

    func testMapShowsLiveRecordingsAndSaysHowMuchIsAnalysed() async throws {
        for n in 1...30 {
            var v = [Float](repeating: 0.01 * Float(n % 7), count: 8)
            v[n % 5] = 1
            try await add(n, album: "A", year: 2000, live: n <= 4, vector: v)
        }
        try await db.pool.write { db in
            // Song 1 also as a regular recording, song 10 on a second album, and one song nobody analysed.
            for (id, key, live) in [("plex::901", "mk-1", 0), ("plex::910", "mk-10", 0), ("plex::999", "mk-999", 0)] {
                try db.execute(sql: "INSERT INTO tracks (id, title, artist, is_live, match_key, source) VALUES (?, 'T', 'A', ?, ?, 'plex')",
                               arguments: [id, live, key])
            }
        }
        _ = await router.soundMap.refreshIfStale(db)
        let map = try await call("GET", "/api/sonic/galaxy")
        XCTAssertEqual(map["count"] as? Int, 30)
        XCTAssertEqual(map["analysed"] as? Int, 32)
        XCTAssertEqual(map["total"] as? Int, 33)
        let ids = try XCTUnwrap(map["ids"] as? [String]), live = try XCTUnwrap(map["live"] as? [Int])
        XCTAssertEqual(Set(zip(ids, live).filter { $0.1 == 1 }.map(\.0)), ["plex::2", "plex::3", "plex::4"])
        XCTAssertTrue(ids.contains("plex::901"), "the regular recording goes first")

        // An area with nothing but live recordings can be made into a mix.
        let set = try await call("POST", "/api/dj/set", ["track_keys": ["plex::2", "plex::3", "plex::4"], "track_count": 5])
        XCTAssertFalse(try XCTUnwrap(set["tracks"] as? [Any]).isEmpty)
    }

    // MARK: - Host

    private let song = UnifiedTrackMeta(id: "plex::1", title: "Dogs", artist: "Pink Floyd", album: "Animals", year: 1977)
    private let now = ISO8601DateFormatter().date(from: "2027-06-01T12:00:00Z")!

    func testFactsComeFromTheLibrary() {
        let facts = DJHost.facts(song, after: nil, plays: 3, last: now.addingTimeInterval(-400 * 86_400), ownedByArtist: 45, dutch: true, now: now)
        XCTAssertEqual(facts.sentences, [
            "Deze muziek uit 1977 bestaat dit jaar 50 jaar.", "Je hoorde dit al 3 keer, voor het laatst 13 maanden geleden.",
            "In je bibliotheek staan 45 nummers van Pink Floyd.",
        ])
    }

    func testNoYearFromACollection() {
        let hits = UnifiedTrackMeta(id: "plex::2", title: "Dogs", artist: "Pink Floyd", album: "The Best of Pink Floyd", year: 2001)
        let facts = DJHost.facts(hits, after: nil, plays: 1, last: now, ownedByArtist: 1, dutch: true, now: now)
        XCTAssertFalse(facts.sentences.joined().contains("2001"))
    }

    func testASetFromAnAreaOnTheMapUsesOnlyThoseSongs() async throws {
        for n in 1...8 { try await add(n, artist: "Artist \(n)", album: "A\(n)", year: 2000) }
        let set = try await call("POST", "/api/dj/set", ["track_keys": ["plex::2", "plex::3", "plex::4"], "track_count": 25])
        let ids = try XCTUnwrap(set["tracks"] as? [[String: Any]]).compactMap { $0["rating_key"] as? String }
        XCTAssertEqual(Set(ids), ["plex::2", "plex::3", "plex::4"])
    }

    func testInventedLinesAreRefused() {
        let facts = DJHost.facts(song, after: nil, plays: 0, last: nil, ownedByArtist: 45, dutch: false, now: now)
        XCTAssertTrue(DJHost.isTrue("Dogs turns 50 this year, and tonight is your first time with it.", to: facts))
        XCTAssertFalse(DJHost.isTrue("Dogs turns 50 this year and reached number 2 in the charts.", to: facts))
        XCTAssertFalse(DJHost.isTrue("Here is a song that Roger Waters wrote in anger, 50 years ago.", to: facts))
    }

    func testAnUntrueLineFallsBackToTheFactsAndIsAskedOnce() async throws {
        let asked = Asked()
        let host = DJHost { _, _ in await asked.add("x"); return "Recorded in London in 1976, this one still bites." }
        let first = await host.line(for: song, after: nil, style: .warm, dutch: false, database: db, now: now)
        let second = await host.line(for: song, after: nil, style: .warm, dutch: false, database: db, now: now)
        XCTAssertEqual(first, second)
        XCTAssertEqual(first?.ai, false)
        XCTAssertEqual(first?.text.hasPrefix("This music from 1977 turns 50 this year."), true)
        let count = await asked.albums.count
        XCTAssertEqual(count, 1)
    }

    func testHostUsesEditorialNotesAndStillRejectsInventedNumbers() async throws {
        let context = DJHost.TrackContext(
            label: "Harvest Records",
            genres: ["Progressive Rock"],
            songNote: "Dogs is a 1977 song by the British rock band Pink Floyd from the album Animals.",
            albumNote: "Animals was recorded at Britannia Row Studios in London and turns heads for its biting satire."
        )
        // Dutch translation introduces capitalized words ("Britse", "Londen") not verbatim in English notes: allowed with notes.
        let goodHost = DJHost(
            ask: { _, user in
                XCTAssertTrue(user.contains("Background notes:"))
                XCTAssertTrue(user.contains("Harvest Records"))
                return "Dogs van de Britse band Pink Floyd werd opgenomen in Londen en verscheen in 1977 op Harvest Records. Dit jaar bestaat deze muziek 50 jaar."
            },
            fetchContext: { _, _, _, _ in context }
        )
        let good = await goodHost.line(for: song, after: nil, style: .warm, dutch: true, database: db, now: now)
        XCTAssertEqual(good?.ai, true)
        XCTAssertTrue(good?.text.contains("Londen") == true)

        // Fabricated chart number must still be rejected even when editorial notes are present.
        let badHost = DJHost(
            ask: { _, _ in "Dogs stond in 1977 op nummer 4 in de Britse hitlijst en verscheen op Harvest Records." },
            fetchContext: { _, _, _, _ in context }
        )
        let bad = await badHost.line(for: song, after: nil, style: .expert, dutch: true, database: db, now: now)
        XCTAssertEqual(bad?.ai, false)
        XCTAssertEqual(bad?.text.hasPrefix("Deze muziek uit 1977 bestaat dit jaar 50 jaar."), true)
    }

    func testWikipediaGuardsFilterWrongArticlesAndTrimCleanly() {
        XCTAssertTrue(DJHost.summaryLooksMusical("So Far Away is a song by the British rock band Dire Straits."))
        XCTAssertTrue(DJHost.summaryLooksMusical("Dire Straits is een Britse rockband uit Londen."))
        XCTAssertFalse(DJHost.summaryLooksMusical("So Far Away is a 2020 American drama film directed by Jane Doe."))

        XCTAssertTrue(DJHost.summaryMentionsArtist("Brothers in Arms is the fifth studio album by British rock band Dire Straits.", artist: "Dire Straits"))
        XCTAssertFalse(DJHost.summaryMentionsArtist("Brothers in Arms is a tactical first-person shooter video game.", artist: "Dire Straits"))

        let longText = "First sentence introduces the song and its origin cleanly. "
            + "Second sentence explains the recording session in detail with extra background context that keeps the story rich and engaging. "
            + "Third sentence goes far past the limit and should be trimmed neatly at a sentence boundary rather than chopped mid-word."
        let trimmed = DJHost.trimExtract(longText, maxChars: 200)
        XCTAssertLessThanOrEqual(trimmed.count, 200)
        XCTAssertTrue(trimmed.hasSuffix("."))
        XCTAssertFalse(trimmed.contains("Third sentence"))
    }

    private func withSavedEnrichmentDefaults(_ body: () async throws -> Void) async rethrows {
        let keys = [
            "enrichment_mode", "enrichment_scope", "enrichment_ttl_days",
            "enrichment_wikipedia", "enrichment_musicbrainz", "enrichment_discogs", "enrichment_lastfm",
            "enrichment_deezer", "enrichment_audiodb", "enrichment_genius",
            "enrichment_storage_path",
        ]
        let d = UserDefaults.standard
        let saved = Dictionary(uniqueKeysWithValues: keys.map { ($0, d.object(forKey: $0)) })
        defer {
            for (k, v) in saved {
                if let v { d.set(v, forKey: k) } else { d.removeObject(forKey: k) }
            }
            Task { await EnrichmentStore.shared.reset() }
        }
        try await body()
    }

    func testEnrichmentConfigSavesAndLoadsUserChoices() async {
        await withSavedEnrichmentDefaults {
            let custom = EnrichmentConfig(
                mode: .background,
                scope: .favorites,
                ttlDays: 0,
                wikipediaEnabled: false,
                musicBrainzEnabled: true,
                discogsEnabled: true,
                lastfmEnabled: false
            )
            EnrichmentConfig.save(custom)
            let loaded = EnrichmentConfig.load()
            XCTAssertEqual(loaded, custom)
            XCTAssertNotEqual(loaded.cacheTag, EnrichmentConfig(mode: .onDemand, scope: .all, ttlDays: 90).cacheTag)
        }
    }

    func testEnrichmentCacheAndFactsWorkWithoutAI() async throws {
        try await add(1, artist: "Dire Straits", album: "Brothers in Arms", year: 1985)
        try await add(2, artist: "Mark Knopfler", album: "Sailing to Philadelphia", year: 2000)

        // First write populates MusicBrainz fields only.
        await db.upsertArtistEnrichment(ArtistEnrichment(
            artistKey: "dire straits",
            artistName: "Dire Straits",
            mbid: "mbid-ds",
            country: "GB",
            area: "London",
            artistType: "Group",
            beginYear: 1977,
            endYear: 1995,
            members: ["Mark Knopfler", "John Illsley"],
            studioAlbumCount: 6,
            mbFetchedAt: "2026-12-29T10:00:00Z"
        ))
        // Second write populates Last.fm fields only; MusicBrainz fields must remain intact.
        await db.upsertArtistEnrichment(ArtistEnrichment(
            artistKey: "dire straits",
            artistName: "Dire Straits",
            lastfmListeners: 2_100_000,
            lastfmBio: "British rock band formed in London.",
            similar: ["Mark Knopfler", "Unknown Act"],
            lastfmFetchedAt: "2026-12-29T10:05:00Z"
        ))
        await db.upsertAlbumEnrichment(AlbumEnrichment(
            albumKey: "dire straits|brothers in arms",
            artistName: "Dire Straits",
            albumTitle: "Brothers in Arms",
            firstReleaseDate: "1985-05-17",
            studioAlbumNumber: 5,
            studioAlbumTotal: 6,
            mbFetchedAt: "2026-12-29T10:00:00Z"
        ))
        await db.upsertAlbumEnrichment(AlbumEnrichment(
            albumKey: "dire straits|brothers in arms",
            artistName: "Dire Straits",
            albumTitle: "Brothers in Arms",
            discogsReleaseID: 123,
            discogsLabel: "Vertigo Records",
            discogsCountry: "UK",
            discogsStyles: ["Pop Rock", "Classic Rock"],
            discogsCredits: ["Producer: Neil Dorfsman"],
            discogsFetchedAt: "2026-12-29T10:06:00Z"
        ))

        let artistRow = await db.artistEnrichment(artistKey: "dire straits")
        let artist = try XCTUnwrap(artistRow)
        XCTAssertEqual(artist.area, "London")
        XCTAssertEqual(artist.lastfmListeners, 2_100_000)
        XCTAssertEqual(artist.members, ["Mark Knopfler", "John Illsley"])

        let albumRow = await db.albumEnrichment(albumKey: "dire straits|brothers in arms")
        let album = try XCTUnwrap(albumRow)
        XCTAssertEqual(album.studioAlbumNumber, 5)
        XCTAssertEqual(album.discogsLabel, "Vertigo Records")

        let similar = await db.matchingArtistsInLibrary(artist.similar)
        XCTAssertEqual(similar, ["Mark Knopfler"])

        let counts = await db.enrichmentCounts()
        XCTAssertEqual(counts.artists, 1)
        XCTAssertEqual(counts.albums, 1)

        let bundle = EnrichedFactBundle(artist: artist, album: album, similarInLibrary: similar)
        let nlFacts = bundle.factSentences(dutch: true)
        let enFacts = bundle.factSentences(dutch: false)
        XCTAssertTrue(nlFacts.joined(separator: " ").contains("Londen"))
        XCTAssertTrue(enFacts.joined(separator: " ").contains("London"))
        XCTAssertTrue(nlFacts.joined(separator: " ").contains("17 mei 1985"))
        XCTAssertTrue(nlFacts.joined(separator: " ").contains("Vertigo Records"))
        XCTAssertTrue(nlFacts.joined(separator: " ").contains("2,1 mln"))
        XCTAssertTrue(nlFacts.joined(separator: " ").contains("Mark Knopfler"))
        XCTAssertTrue(enFacts.joined(separator: " ").contains("5th of 6 studio albums"))

        // Facts mode must return enriched facts with ai == false and zero LLM calls.
        let asked = Asked()
        let host = DJHost(
            ask: { _, _ in await asked.add("called"); return "Should not be called" },
            fetchContext: { _, _, dutch, _ in DJHost.TrackContext(factSentences: bundle.factSentences(dutch: dutch)) }
        )
        let dsTrack = UnifiedTrackMeta(id: "plex::1", title: "So Far Away", artist: "Dire Straits", album: "Brothers in Arms", year: 1985)
        let line = await host.line(for: dsTrack, after: nil, style: .facts, dutch: true, database: db, now: now)
        XCTAssertEqual(line?.ai, false)
        XCTAssertTrue(line?.text.contains("Londen") == true)
        let calls = await asked.albums.count
        XCTAssertEqual(calls, 0)
    }

    func testConfigRouteUpdatesEnrichmentSettings() async throws {
        try await withSavedEnrichmentDefaults {
            let res = try await call("POST", "/api/config", [
                "enrichment_mode": "background",
                "enrichment_wikipedia": false,
                "enrichment_musicbrainz": true,
                "enrichment_discogs": true,
                "enrichment_lastfm": false,
            ])
            XCTAssertEqual(res["ok"] as? Bool, true)

            let cfg = try await call("GET", "/api/config")
            XCTAssertEqual(cfg["enrichment_mode"] as? String, "background")
            XCTAssertEqual(cfg["enrichment_wikipedia"] as? Bool, false)
            XCTAssertEqual(cfg["enrichment_musicbrainz"] as? Bool, true)
            XCTAssertEqual(cfg["enrichment_discogs"] as? Bool, true)
            XCTAssertEqual(cfg["enrichment_lastfm"] as? Bool, false)
            XCTAssertNil(cfg["discogs_token"])
            XCTAssertNil(cfg["lastfm_api_key"])
            XCTAssertNotNil(cfg["has_discogs_token"])
            XCTAssertNotNil(cfg["has_lastfm_api_key"])
            XCTAssertNotNil(cfg["enrichment_artists_count"])
            XCTAssertNotNil(cfg["enrichment_albums_count"])
        }
    }

    func testUnlimitedTTLAndFullLibraryTargetsHaveNo120Cap() async throws {
        // Insert 135 distinct artist/album pairs and mark the first 125 as already enriched.
        try await db.pool.write { db in
            for i in 1...135 {
                let artist = "Artist \(String(format: "%03d", i))"
                let album = "Album \(String(format: "%03d", i))"
                try db.execute(sql: """
                    INSERT INTO tracks (id, title, artist, album, album_key, year, is_live, match_key, source)
                    VALUES (?, ?, ?, ?, ?, 2000, 0, ?, 'plex')
                    """, arguments: ["plex::\(i)", "Track \(i)", artist, album, "plex::a\(i)", "mk-\(i)"])
                if i <= 125 {
                    let aKey = "artist \(String(format: "%03d", i))"
                    let bKey = "\(aKey)|album \(String(format: "%03d", i))"
                    try db.execute(sql: """
                        INSERT INTO artist_enrichment (artist_key, artist_name, mb_fetched_at)
                        VALUES (?, ?, '2020-01-01T00:00:00Z')
                        """, arguments: [aKey, artist])
                    try db.execute(sql: """
                        INSERT INTO album_enrichment (album_key, artist_name, album_title, mb_fetched_at)
                        VALUES (?, ?, ?, '2020-01-01T00:00:00Z')
                        """, arguments: [bKey, artist, album])
                }
            }
            try db.execute(sql: """
                INSERT INTO editorial_cache (entity_type, entity_key, kind, body, source, fetched_at)
                VALUES ('dj_artist', 'old artist', 'nl', 'Still valid forever.', 'Wikipedia', '2020-01-01T00:00:00Z')
                """)
        }

        // Unlimited TTL (maxAgeDays: 0) must keep even a 6-year-old entry fresh.
        let cached = await db.cachedEditorial(entityType: "dj_artist", entityKey: "old artist", kind: "nl", maxAgeDays: 0)
        if case let .fresh(editorial) = cached {
            XCTAssertEqual(editorial?.body, "Still valid forever.")
        } else {
            XCTFail("Expected unlimited TTL entry to stay .fresh")
        }

        // Scope .all with ttlDays == 0 must skip all 125 enriched rows and return the remaining 10.
        let cfg = EnrichmentConfig(mode: .background, scope: .all, ttlDays: 0,
                                   wikipediaEnabled: false, musicBrainzEnabled: true,
                                   discogsEnabled: false, lastfmEnabled: false,
                                   deezerEnabled: false, audioDBEnabled: false, geniusEnabled: false)
        let targets = await db.topUnenrichedTargets(config: cfg, limit: 25)
        XCTAssertEqual(targets.count, 10)
        XCTAssertTrue(targets.contains { $0.artist == "Artist 135" })
    }

    func testEnrichmentStatusRouteReportsLiveOverviewAndCounts() async throws {
        try await add(1, artist: "Pink Floyd", album: "Animals", year: 1977)
        await db.upsertArtistEnrichment(ArtistEnrichment(
            artistKey: "pink floyd", artistName: "Pink Floyd", mbid: "mbid-pf", mbFetchedAt: "2026-12-29T10:00:00Z"
        ))
        await db.upsertAlbumEnrichment(AlbumEnrichment(
            albumKey: "pink floyd|animals", artistName: "Pink Floyd", albumTitle: "Animals",
            discogsReleaseID: 42, discogsLabel: "Harvest", discogsFetchedAt: "2026-12-29T10:00:00Z"
        ))
        let status = try await call("GET", "/api/enrichment/status")
        XCTAssertEqual(status["artists_total"] as? Int, 1)
        XCTAssertEqual(status["albums_total"] as? Int, 1)
        XCTAssertEqual(status["mb_artists"] as? Int, 1)
        XCTAssertEqual(status["discogs_albums"] as? Int, 1)
        XCTAssertEqual(status["songs_total"] as? Int, 1)
        XCTAssertGreaterThan((status["data_bytes"] as? Int64) ?? Int64(status["data_bytes"] as? Int ?? 0), 0)
        XCTAssertNotNil(status["recent_log"] as? [[String: Any]])
    }

    func testEnrichmentDataBytesAndBackgroundGeniusTargets() async throws {
        let prevGenius = KeychainStore.load(key: "genius_token")
        defer {
            if let prevGenius { KeychainStore.save(key: "genius_token", value: prevGenius) }
            else { KeychainStore.delete(key: "genius_token") }
        }
        KeychainStore.save(key: "genius_token", value: "test-token")

        try await db.pool.write { db in
            try db.execute(sql: """
                INSERT INTO tracks (id, title, artist, album, album_key, year, is_live, match_key, source)
                VALUES
                  ('plex::1', 'First Song', 'Artist A', 'Album A', 'plex::a1', 2000, 0, 'mk-1', 'plex'),
                  ('plex::2', 'Most Played', 'Artist B', 'Album B', 'plex::a2', 2001, 0, 'mk-2', 'plex'),
                  ('plex::3', 'Already Enriched', 'Artist C', 'Album C', 'plex::a3', 2002, 0, 'mk-3', 'plex')
                """)
            try db.execute(sql: """
                INSERT INTO listening_history (title, artist, album, played_at, source)
                VALUES
                  ('Most Played', 'Artist B', 'Album B', '2026-12-28T10:00:00Z', 'roon'),
                  ('Most Played', 'Artist B', 'Album B', '2026-12-29T10:00:00Z', 'roon'),
                  ('Already Enriched', 'Artist C', 'Album C', '2026-12-29T11:00:00Z', 'roon'),
                  ('Already Enriched', 'Artist C', 'Album C', '2026-12-29T11:10:00Z', 'roon'),
                  ('Already Enriched', 'Artist C', 'Album C', '2026-12-29T11:20:00Z', 'roon')
                """)
        }
        await db.upsertSongEnrichment(SongEnrichment(
            songKey: "artist c|already enriched", artistName: "Artist C", songTitle: "Already Enriched",
            geniusSongID: 777, geniusDescription: "Recorded in London.", geniusFetchedAt: "2026-12-29T10:00:00Z"
        ))

        let cfg = EnrichmentConfig(mode: .background, scope: .all, ttlDays: 0,
                                   wikipediaEnabled: false, musicBrainzEnabled: false,
                                   discogsEnabled: false, lastfmEnabled: false,
                                   deezerEnabled: false, audioDBEnabled: false, geniusEnabled: true)
        let targets = await db.topUnenrichedSongs(config: cfg, limit: 10)
        XCTAssertEqual(targets.map(\.title), ["Most Played", "First Song"])

        let apiCfg = try await call("GET", "/api/config")
        XCTAssertEqual(apiCfg["enrichment_songs_count"] as? Int, 1)
        XCTAssertGreaterThan((apiCfg["enrichment_data_bytes"] as? Int64) ?? Int64(apiCfg["enrichment_data_bytes"] as? Int ?? 0), 0)
        let status = try await call("GET", "/api/enrichment/status")
        XCTAssertEqual(status["songs_enriched"] as? Int, 1)
        XCTAssertEqual(status["songs_total"] as? Int, 3)
        XCTAssertGreaterThan((status["data_bytes"] as? Int64) ?? Int64(status["data_bytes"] as? Int ?? 0), 0)
    }

    func testCustomEnrichmentStorageMigratesAndStoresWikiAndMetadata() async throws {
        try await withSavedEnrichmentDefaults {
            await EnrichmentStore.shared.reset()
            UserDefaults.standard.set("", forKey: "enrichment_storage_path")

            await db.upsertArtistEnrichment(ArtistEnrichment(
                artistKey: "pink floyd", artistName: "Pink Floyd", mbid: "mbid-pf", mbFetchedAt: "2026-12-29T10:00:00Z"
            ))
            await db.upsertAlbumEnrichment(AlbumEnrichment(
                albumKey: "pink floyd|animals", artistName: "Pink Floyd", albumTitle: "Animals",
                discogsReleaseID: 42, discogsLabel: "Harvest", discogsFetchedAt: "2026-12-29T10:00:00Z"
            ))
            await db.saveEnrichmentEditorial(
                entityType: "dj_artist", entityKey: "pink floyd", kind: "nl",
                editorial: Editorial(body: "Pink Floyd was een Britse band.", source: "Wikipedia")
            )

            let extDir = dir.appendingPathComponent("external", isDirectory: true)
            let expectedFile = extDir.appendingPathComponent("enrichment.db")
            _ = try await call("POST", "/api/config", ["enrichment_storage_path": extDir.path])

            XCTAssertTrue(FileManager.default.fileExists(atPath: expectedFile.path))
            let status = try await call("GET", "/api/enrichment/status")
            XCTAssertEqual(status["storage_path"] as? String, expectedFile.path)
            XCTAssertGreaterThan((status["db_bytes"] as? Int64) ?? Int64(status["db_bytes"] as? Int ?? 0), 0)

            let migratedArtist = await db.artistEnrichment(artistKey: "pink floyd")
            XCTAssertEqual(migratedArtist?.mbid, "mbid-pf")
            let migratedAlbum = await db.albumEnrichment(albumKey: "pink floyd|animals")
            XCTAssertEqual(migratedAlbum?.discogsLabel, "Harvest")
            if case let .fresh(wiki) = await db.cachedEnrichmentEditorial(entityType: "dj_artist", entityKey: "pink floyd", kind: "nl", maxAgeDays: 0) {
                XCTAssertEqual(wiki?.body, "Pink Floyd was een Britse band.")
            } else {
                XCTFail("Expected migrated Wikipedia entry in external enrichment.db")
            }

            // Write new data directly to external enrichment.db.
            await db.upsertAlbumEnrichment(AlbumEnrichment(
                albumKey: "pink floyd|wish you were here", artistName: "Pink Floyd", albumTitle: "Wish You Were Here",
                discogsReleaseID: 77, discogsLabel: "Harvest", discogsFetchedAt: "2026-12-29T10:10:00Z"
            ))
            await db.saveEnrichmentEditorial(
                entityType: "dj_song", entityKey: "pink floyd|dogs", kind: "nl",
                editorial: Editorial(body: "Dogs staat op Animals.", source: "Wikipedia")
            )

            // Switch back to default library.db and verify new rows migrated back.
            _ = try await call("POST", "/api/config", ["enrichment_storage_path": ""])
            let backAlbum = await db.albumEnrichment(albumKey: "pink floyd|wish you were here")
            XCTAssertEqual(backAlbum?.discogsReleaseID, 77)
            if case let .fresh(backSong) = await db.cachedEnrichmentEditorial(entityType: "dj_song", entityKey: "pink floyd|dogs", kind: "nl", maxAgeDays: 0) {
                XCTAssertEqual(backSong?.body, "Dogs staat op Animals.")
            } else {
                XCTFail("Expected dj_song entry migrated back to library.db")
            }
        }
    }

    private func withSavedLLMFeatureDefaults(_ body: () async throws -> Void) async rethrows {
        let d = UserDefaults.standard
        let saved = d.object(forKey: "llm_feature_settings")
        defer {
            if let saved { d.set(saved, forKey: "llm_feature_settings") } else { d.removeObject(forKey: "llm_feature_settings") }
        }
        try await body()
    }

    func testLLMFeatureRoutingOverridesProviderModelAndDisablesCalls() async throws {
        try await withSavedLLMFeatureDefaults {
            let main = LLMConfig(provider: .mistral, baseURL: "https://api.mistral.ai", model: "mistral-5-flash", apiKey: "test-key")
            var settings = LLMConfigStore.loadFeatureSettings()
            settings[.host] = LLMFeatureSetting(enabled: true, provider: "Mistral", model: "mistral-5-nano", baseURL: "")
            settings[.prompt] = LLMFeatureSetting(enabled: true, provider: "Ollama", model: "qwen3:8b", baseURL: "http://localhost:11434")
            settings[.discovery] = LLMFeatureSetting(enabled: false)
            LLMConfigStore.saveFeatureSettings(settings)

            XCTAssertEqual(LLMConfigStore.resolve(for: .mix, base: main)?.effectiveModel, "mistral-5-flash")
            XCTAssertEqual(LLMConfigStore.resolve(for: .host, base: main)?.effectiveModel, "mistral-5-nano")
            let promptCfg = LLMConfigStore.resolve(for: .prompt, base: main)
            XCTAssertEqual(promptCfg?.provider, .ollama)
            XCTAssertEqual(promptCfg?.effectiveModel, "qwen3:8b")
            XCTAssertNil(LLMConfigStore.resolve(for: .discovery, base: main))

            // Hard cost guard must block disabled features without any network call.
            do {
                _ = try await LLMClient.shared.complete(system: "s", user: "u", config: main, purpose: .discovery)
                XCTFail("Expected featureDisabled error")
            } catch let error as LLMError {
                guard case .featureDisabled = error else { return XCTFail("Wrong LLMError: \(error)") }
            }

            // Round-trip via /api/config without exposing raw API keys.
            _ = try await call("POST", "/api/config", [
                "llm_features": [
                    "host": ["enabled": false, "provider": "Mistral", "model": "mistral-5-nano", "base_url": ""],
                ],
            ])
            let cfg = try await call("GET", "/api/config")
            let features = try XCTUnwrap(cfg["llm_features"] as? [String: [String: Any]])
            XCTAssertEqual(features["host"]?["enabled"] as? Bool, false)
            XCTAssertEqual(features["host"]?["model"] as? String, "mistral-5-nano")
            XCTAssertNotNil(cfg["llm_provider_keys"] as? [String: Bool])
            XCTAssertNil(cfg["llm_api_key"])
        }
    }

    func testExtraEnrichmentSourcesPersistMigrateAndFormatFacts() async throws {
        try await withSavedEnrichmentDefaults {
            await EnrichmentStore.shared.reset()
            UserDefaults.standard.set("", forKey: "enrichment_storage_path")
            try await add(1, artist: "Dire Straits", album: "Brothers in Arms", year: 1985)
            try await add(2, artist: "Supertramp", album: "Breakfast in America", year: 1979)

            await db.upsertArtistEnrichment(ArtistEnrichment(
                artistKey: "dire straits", artistName: "Dire Straits",
                deezerFans: 2_340_000, deezerSimilar: ["Supertramp", "Unknown Band"], deezerFetchedAt: "2026-12-29T12:00:00Z",
                audiodbStyle: "Rock/Pop", audiodbMood: "Good Natured", audiodbLabel: "Vertigo",
                audiodbBioNL: "Britse rockband opgericht in 1977.", audiodbFetchedAt: "2026-12-29T12:00:00Z"
            ))
            await db.upsertAlbumEnrichment(AlbumEnrichment(
                albumKey: "dire straits|brothers in arms", artistName: "Dire Straits", albumTitle: "Brothers in Arms",
                audiodbStyle: "Rock/Pop", audiodbMood: "Good Natured", audiodbLabel: "Warner Records",
                audiodbDescription: "Fifth studio album by Dire Straits.", audiodbFetchedAt: "2026-12-29T12:00:00Z"
            ))
            await db.upsertSongEnrichment(SongEnrichment(
                songKey: "dire straits|so far away", artistName: "Dire Straits", songTitle: "So Far Away",
                geniusSongID: 999, geniusDescription: "Opening track of Brothers in Arms about life on the road.",
                geniusRecordingLocation: "AIR Studios, Montserrat",
                geniusProducers: ["Mark Knopfler", "Neil Dorfsman"],
                geniusWriters: ["Mark Knopfler"],
                geniusRelations: ["Covered by: Rod Stewart"],
                geniusFetchedAt: "2026-12-29T12:00:00Z"
            ))

            let artist = await db.artistEnrichment(artistKey: "dire straits")
            let album = await db.albumEnrichment(albumKey: "dire straits|brothers in arms")
            let songRow = await db.songEnrichment(songKey: "dire straits|so far away")
            XCTAssertEqual(artist?.deezerFans, 2_340_000)
            XCTAssertEqual(artist?.audiodbMood, "Good Natured")
            XCTAssertEqual(album?.audiodbLabel, "Warner Records")
            XCTAssertEqual(songRow?.geniusRecordingLocation, "AIR Studios, Montserrat")

            let similar = await db.matchingArtistsInLibrary(artist?.deezerSimilar ?? [])
            XCTAssertEqual(similar, ["Supertramp"])

            let bundle = EnrichedFactBundle(artist: artist, album: album, song: songRow, similarInLibrary: similar)
            let nlFacts = bundle.factSentences(dutch: true).joined(separator: " ")
            XCTAssertTrue(nlFacts.contains("2,3 mln fans op Deezer"))
            XCTAssertTrue(nlFacts.contains("Supertramp"))
            XCTAssertTrue(nlFacts.contains("AIR Studios, Montserrat"))
            XCTAssertTrue(nlFacts.contains("Gemoedelijk"))
            XCTAssertTrue(nlFacts.contains("Gecoverd door: Rod Stewart"))
            let enFacts = bundle.factSentences(dutch: false).joined(separator: " ")
            XCTAssertTrue(enFacts.contains("Good Natured"))
            XCTAssertTrue(enFacts.contains("Covered by: Rod Stewart"))

            let status = try await call("GET", "/api/enrichment/status")
            XCTAssertEqual(status["deezer_artists"] as? Int, 1)
            XCTAssertEqual(status["audiodb_artists"] as? Int, 1)
            XCTAssertEqual(status["audiodb_albums"] as? Int, 1)
            XCTAssertEqual(status["genius_songs"] as? Int, 1)

            // Verify migration carries song_enrichment and new artist/album columns into external enrichment.db.
            let extDir = dir.appendingPathComponent("ext-v62", isDirectory: true)
            _ = try await call("POST", "/api/config", ["enrichment_storage_path": extDir.path])
            let migratedSong = await db.songEnrichment(songKey: "dire straits|so far away")
            XCTAssertEqual(migratedSong?.geniusSongID, 999)
            let migratedArtist = await db.artistEnrichment(artistKey: "dire straits")
            XCTAssertEqual(migratedArtist?.deezerFans, 2_340_000)
        }
    }

    func testDJHostWorksForNonLibraryAutoplayTrackViaTitleAndArtist() async throws {
        try await withSavedEnrichmentDefaults {
            let prevGenius = KeychainStore.load(key: "genius_token")
            defer {
                if let prevGenius { KeychainStore.save(key: "genius_token", value: prevGenius) }
                else { KeychainStore.delete(key: "genius_token") }
            }
            KeychainStore.save(key: "genius_token", value: "test-token")
            EnrichmentConfig.save(EnrichmentConfig(
                mode: .onDemand, scope: .all, ttlDays: 0,
                wikipediaEnabled: false, musicBrainzEnabled: true,
                discogsEnabled: false, lastfmEnabled: false,
                deezerEnabled: false, audioDBEnabled: false, geniusEnabled: true
            ))
            await db.upsertArtistEnrichment(ArtistEnrichment(
                artistKey: "kris kristofferson", artistName: "Kris Kristofferson",
                country: "US", area: "Brownsville", beginYear: 1966,
                mbFetchedAt: "2026-12-29T10:00:00Z"
            ))
            await db.upsertSongEnrichment(SongEnrichment(
                songKey: "kris kristofferson|why me", artistName: "Kris Kristofferson", songTitle: "Why Me",
                geniusSongID: 12345, geniusRecordingLocation: "Columbia Studio B, Nashville",
                geniusFetchedAt: "2026-12-29T10:00:00Z"
            ))

            let res = try await call(
                "GET",
                "/api/dj/host?style=facts&lang=nl&title=Why%20Me%20(Album%20Version)&artist=Kris%20Kristofferson&album=The%20Essential%20Kris%20Kristofferson"
            )
            let text = (res["text"] as? String) ?? ""
            XCTAssertFalse(text.isEmpty)
            XCTAssertTrue(text.contains("Brownsville") || text.contains("Columbia Studio B"), "Unexpected host text: \(text)")

            // Strict allowlist check: path traversal in roon-img:: must return 404.
            let badArt = await router.handle(
                method: "GET",
                path: "/api/art/roon-img::../etc/passwd",
                target: "/api/art/roon-img::../etc/passwd",
                body: Data()
            )
            XCTAssertEqual(badArt?.0, "404 Not Found")
        }
    }

    func testDJHostReturnsMultipleCategorizedCardsForRotation() async throws {
        try await withSavedEnrichmentDefaults {
            let prevGenius = KeychainStore.load(key: "genius_token")
            defer {
                if let prevGenius { KeychainStore.save(key: "genius_token", value: prevGenius) }
                else { KeychainStore.delete(key: "genius_token") }
            }
            KeychainStore.save(key: "genius_token", value: "test-token")
            EnrichmentConfig.save(EnrichmentConfig(
                mode: .onDemand, scope: .all, ttlDays: 0,
                wikipediaEnabled: false, musicBrainzEnabled: true,
                discogsEnabled: false, lastfmEnabled: false,
                deezerEnabled: true, audioDBEnabled: false, geniusEnabled: true
            ))
            try await add(99, artist: "Supertramp", album: "Breakfast in America", year: 1979)
            await db.upsertArtistEnrichment(ArtistEnrichment(
                artistKey: "dire straits", artistName: "Dire Straits",
                country: "GB", area: "Deptford", beginYear: 1977, endYear: 1995,
                mbFetchedAt: "2026-12-29T10:00:00Z",
                deezerFans: 2_338_000, deezerSimilar: ["Supertramp"], deezerFetchedAt: "2026-12-29T10:00:00Z"
            ))
            await db.upsertSongEnrichment(SongEnrichment(
                songKey: "dire straits|so far away", artistName: "Dire Straits", songTitle: "So Far Away",
                geniusSongID: 127931, geniusRecordingLocation: "AIR Montserrat",
                geniusProducers: ["Mark Knopfler"], geniusWriters: ["Mark Knopfler"],
                geniusFetchedAt: "2026-12-29T10:00:00Z"
            ))

            let res = try await call(
                "GET",
                "/api/dj/host?style=facts&lang=nl&title=So%20Far%20Away&artist=Dire%20Straits&album=Brothers%20In%20Arms"
            )
            XCTAssertFalse(((res["text"] as? String) ?? "").isEmpty)
            XCTAssertEqual(res["ai"] as? Bool, false)
            let cards = try XCTUnwrap(res["cards"] as? [[String: Any]])
            XCTAssertGreaterThanOrEqual(cards.count, 4)
            let tags = Set(cards.compactMap { $0["tag"] as? String })
            XCTAssertTrue(tags.contains("Jouw bibliotheek"))
            XCTAssertTrue(tags.contains("Artiest"))
            XCTAssertTrue(tags.contains("Opname"))
            XCTAssertTrue(tags.contains("Populariteit"))
            XCTAssertTrue(tags.contains("Verwant in bibliotheek"))
        }
    }

    func testDJHostIsTrueAcceptsLocalizedCountsAndDerivedDecadesWhileRejectingInventedNumbers() {
        let notes = [
            "Een minder bekende parel met 50k luisteraars op Last.fm.",
            "Popular band with 2.3M fans on Deezer.",
            "Recorded in 1984 during a winter session.",
        ]
        let facts = DJHost.Facts(sentences: ["Deze muziek komt uit 1984."], notes: notes, names: ["Dogs", "Pink Floyd", "Last.fm", "Deezer"])
        XCTAssertTrue(DJHost.isTrue("Een echte parel met 50.000 luisteraars en het beste geluid uit de jaren 80.", to: facts))
        XCTAssertTrue(DJHost.isTrue("Met 2,3 miljoen fans op Deezer is dit een opvallend stuk uit 1984.", to: facts))
        XCTAssertFalse(DJHost.isTrue("Deze plaat verscheen al in 1972 met 50.000 luisteraars.", to: facts))
        XCTAssertFalse(DJHost.isTrue("Dit nummer haalde nummer 3 in de hitlijsten in 1984.", to: facts))
    }

    func testDJHostTimesHeardIncludesImportedListensAndPrimaryArtistCount() async throws {
        let songTrack = UnifiedTrackMeta(id: "plex::100", title: "Get Lucky", artist: "Daft Punk feat. Pharrell Williams", album: "Random Access Memories", year: 2013)
        try await db.pool.write { db in
            try db.execute(sql: """
                INSERT INTO tracks (id, title, artist, album, album_key, year, is_live, match_key, source)
                VALUES ('plex::100', 'Get Lucky', 'Daft Punk feat. Pharrell Williams', 'Random Access Memories', 'plex::aram', 2013, 0, 'mk-100', 'plex'),
                       ('plex::101', 'Instant Crush', 'Daft Punk & Julian Casablancas', 'Random Access Memories', 'plex::aram', 2013, 0, 'mk-101', 'plex'),
                       ('plex::102', 'One More Time', 'Daft Punk', 'Discovery', 'plex::adisc', 2001, 0, 'mk-102', 'plex')
                """)
            try db.execute(sql: """
                INSERT INTO imported_listens (source, title, artist, album, played_at, include_in_stats)
                VALUES ('spotify', 'Get Lucky', 'Daft Punk feat. Pharrell Williams', 'Random Access Memories', '2025-05-10T10:00:00Z', 1),
                       ('spotify', 'Get Lucky', 'Daft Punk feat. Pharrell Williams', 'Random Access Memories', '2026-01-12T18:30:00Z', 1)
                """)
        }
        let heard = await db.timesHeard(songTrack, before: now)
        XCTAssertEqual(heard.count, 2)
        XCTAssertNotNil(heard.first)
        XCTAssertNotNil(heard.last)
        let owned = await db.trackCount(artist: "Daft Punk feat. Pharrell Williams")
        XCTAssertEqual(owned, 3)

        let facts = DJHost.facts(songTrack, after: nil, plays: heard.count, last: heard.last, first: heard.first, ownedByArtist: owned, dutch: true, now: now)
        XCTAssertFalse(facts.sentences.joined().contains("hoor je dit voor het eerst"))
        XCTAssertTrue(facts.sentences.joined().contains("voor het eerst in"))
        XCTAssertTrue(facts.sentences.joined().contains("2 keer"))
    }

    func testDJHostSessionMemoryAvoidsRepetitionAndRefreshGeneratesFreshLine() async throws {
        actor PromptBox {
            var systems: [String] = []
            func append(_ s: String) { systems.append(s) }
        }
        let box = PromptBox()
        let t1 = UnifiedTrackMeta(id: "plex::201", title: "Time", artist: "Pink Floyd", album: "The Dark Side of the Moon", year: 1973)
        let t2 = UnifiedTrackMeta(id: "plex::202", title: "Money", artist: "Pink Floyd", album: "The Dark Side of the Moon", year: 1973)
        let host = DJHost(
            ask: { sys, _ in
                await box.append(sys)
                return "Deze muziek uit 1973 blijft nog altijd even sterk klinken in jouw sessie."
            },
            fetchContext: { _, _, _, _ in
                DJHost.TrackContext(
                    albumNote: "The Dark Side of the Moon is a 1973 studio album by Pink Floyd.",
                    artistNote: "Pink Floyd were an English rock band formed in London."
                )
            }
        )
        let first = await host.line(for: t1, after: nil, style: .warm, dutch: true, database: db, zoneID: "living", now: now)
        XCTAssertEqual(first?.ai, true)
        let second = await host.line(for: t2, after: t1, style: .warm, dutch: true, database: db, zoneID: "living", now: now)
        XCTAssertEqual(second?.ai, true)
        let refreshed = await host.line(for: t2, after: t1, style: .warm, dutch: true, database: db, zoneID: "living", refresh: true, now: now)
        XCTAssertEqual(refreshed?.ai, true)

        let prompts = await box.systems
        XCTAssertEqual(prompts.count, 3)
        XCTAssertTrue(prompts[1].contains("Avoid repeating general artist bio or album overview"))
        XCTAssertTrue(prompts[2].contains("different angle"))

        // Second track from same album/artist demotes repeated album/biography cards below library card.
        let kinds = (second?.cards ?? []).map(\.kind)
        if let libIdx = kinds.firstIndex(of: "library"), let bioIdx = kinds.firstIndex(of: "biography") {
            XCTAssertLessThan(libIdx, bioIdx)
        }
    }

    func testDJHostAdaptiveStyleCustomPersonaUpNextAndEnrichedLinks() async throws {
        let prevPersona = DJHost.customPersona
        defer { DJHost.customPersona = prevPersona }
        DJHost.customPersona = "Focus on studio craft and analog gear."

        let nightDate = Calendar.current.date(bySettingHour: 23, minute: 15, second: 0, of: now)!
        let dayDate = Calendar.current.date(bySettingHour: 11, minute: 15, second: 0, of: now)!
        XCTAssertEqual(DJHost.Style.resolve(style: .auto, plays: 10, listeners: 200_000, now: nightDate), .night)
        XCTAssertEqual(DJHost.Style.resolve(style: .auto, plays: 0, listeners: 200_000, now: dayDate), .expert)
        XCTAssertEqual(DJHost.Style.resolve(style: .auto, plays: 10, listeners: 15_000, now: dayDate), .expert)
        XCTAssertEqual(DJHost.Style.resolve(style: .auto, plays: 10, listeners: 200_000, now: dayDate), .warm)

        let bundle = EnrichedFactBundle(
            artist: ArtistEnrichment(artistKey: "pink floyd", artistName: "Pink Floyd", mbid: "83d91898-7763-47d7-b03b-b92132375c47", area: "London", beginYear: 1965, lastfmListeners: 4_000_000),
            album: AlbumEnrichment(albumKey: "pink floyd|animals", artistName: "Pink Floyd", albumTitle: "Animals", mbReleaseGroupMBID: "rg-123", discogsReleaseID: 999, discogsLabel: "Harvest", discogsNotes: String(repeating: "Original UK pressing recorded at Britannia Row Studios. ", count: 8)),
            song: SongEnrichment(songKey: "pink floyd|dogs", artistName: "Pink Floyd", songTitle: "Dogs", geniusSongID: 4242, geniusRecordingLocation: "Britannia Row"),
            similarInLibrary: ["King Crimson", "Camel"]
        )
        let fCards = bundle.factCards(dutch: true)
        let simCard = try XCTUnwrap(fCards.first(where: { $0.kind == "similar" }))
        XCTAssertEqual(simCard.artists, ["King Crimson", "Camel"])
        XCTAssertEqual(fCards.first(where: { $0.kind == "artist" })?.url, "https://musicbrainz.org/artist/83d91898-7763-47d7-b03b-b92132375c47")
        XCTAssertEqual(fCards.first(where: { $0.kind == "release" })?.url, "https://www.discogs.com/release/999")
        XCTAssertEqual(fCards.first(where: { $0.kind == "recording" })?.url, "https://genius.com/songs/4242")
        let notesCard = try XCTUnwrap(bundle.triviaCards(dutch: true).first(where: { $0.kind == "notes" }))
        XCTAssertGreaterThan((notesCard.fullText ?? "").count, notesCard.text.count)

        actor Capture { var sys = ""; func set(_ s: String) { sys = s } }
        let cap = Capture()
        let prev = UnifiedTrackMeta(id: "plex::301", title: "Pigs", artist: "Pink Floyd", album: "Animals", year: 1977, bpm: 100, camelot: "8A")
        let cur = UnifiedTrackMeta(id: "plex::302", title: "Dogs", artist: "Pink Floyd", album: "Animals", year: 1977, bpm: 102, camelot: "8A")
        let next = UnifiedTrackMeta(id: "plex::303", title: "Sheep", artist: "Pink Floyd", album: "Animals", year: 1977, bpm: 120, camelot: "9A")
        let host = DJHost(ask: { sys, _ in await cap.set(sys); return "Deze muziek uit 1977 neemt je mee naar het volgende nummer Sheep." })
        let line = await host.line(for: cur, after: prev, before: next, style: .auto, dutch: true, database: db, now: dayDate)
        let capturedSys = await cap.sys
        XCTAssertTrue(capturedSys.contains("Focus on studio craft and analog gear."))
        XCTAssertEqual(line?.transitionSummary, "100 → 102 BPM · 8A")
        XCTAssertTrue((line?.cards ?? []).contains { $0.kind == "up_next" && $0.text.contains("Sheep") })
    }

    func testDJHostRouteAcceptsPreviousNextAndRefreshParams() async throws {
        try await withSavedEnrichmentDefaults {
            EnrichmentConfig.save(EnrichmentConfig(
                mode: .off, scope: .all, ttlDays: 0,
                wikipediaEnabled: false, musicBrainzEnabled: false,
                discogsEnabled: false, lastfmEnabled: false,
                deezerEnabled: false, audioDBEnabled: false, geniusEnabled: false
            ))
            let rows: [(Int, String, String, Int, Double, String)] = [
                (401, "Artist A", "Alb A", 1990, 118, "8A"),
                (402, "Artist B", "Alb B", 2020, 120, "8A"),
                (403, "Artist C", "Alb C", 2022, 126, "9A"),
            ]
            try await db.pool.write { db in
                for (n, artist, album, year, bpm, key) in rows {
                    let mk = TrackIdentity.matchKey(artist: artist, album: nil, title: "Song \(n)")
                    try db.execute(sql: """
                        INSERT INTO tracks (id, title, artist, album, album_key, year, is_live, match_key, source)
                        VALUES (?, ?, ?, ?, ?, ?, 0, ?, 'plex')
                        """, arguments: ["plex::\(n)", "Song \(n)", artist, album, "plex::a\(album)", year, mk])
                    try db.execute(sql: """
                        INSERT INTO track_audio_features (match_key, bpm, camelot, energy) VALUES (?, ?, ?, 0.5)
                        """, arguments: [mk, bpm, key])
                }
            }

            let res = try await call(
                "GET",
                "/api/dj/host?style=facts&lang=nl&title=Song%20402&artist=Artist%20B&previous_title=Song%20401&previous_artist=Artist%20A&next_title=Song%20403&next_artist=Artist%20C&zone=kitchen&refresh=1"
            )
            XCTAssertEqual(res["resolved_style"] as? String, "facts")
            XCTAssertEqual(res["transition"] as? String, "118 → 120 BPM · 8A")
            let cards = try XCTUnwrap(res["cards"] as? [[String: Any]])
            XCTAssertTrue(cards.contains { ($0["kind"] as? String) == "up_next" })
            XCTAssertTrue(cards.allSatisfy { $0["kind"] is String && $0["full_text"] != nil && $0["artists"] is [String] })
        }
    }

    func testDJHostPrioritizesStoryCardsWithin8CardLimit() {
        let track = UnifiedTrackMeta(id: "plex::501", title: "Ventura Highway", artist: "America", album: "Homecoming", year: 1972)
        let next = UnifiedTrackMeta(id: "plex::502", title: "Yellow", artist: "Coldplay", album: "Parachutes", year: 2000)
        let facts = DJHost.Facts(sentences: ["Je hoorde dit al 4 keer."])
        let manyMeta: [EnrichedFactCard] = (1...10).map { i in
            EnrichedFactCard(tag: "Meta \(i)", source: "MusicBrainz", text: "Meta feit nummer \(i).", kind: "fact")
        }
        let trivia: [EnrichedFactCard] = [
            EnrichedFactCard(tag: "Verhaal", source: "Genius", text: "Verhaal over wolkenformaties langs de snelweg.", kind: "story"),
            EnrichedFactCard(tag: "Uitgavenotities", source: "Discogs", text: "Opgenomen in The Record Plant in Los Angeles.", kind: "notes"),
            EnrichedFactCard(tag: "Over het album", source: "TheAudioDB", text: "Tweede studioalbum van America uit 1972.", kind: "album"),
            EnrichedFactCard(tag: "Biografie", source: "TheAudioDB", text: "America werd opgericht in Londen in 1970.", kind: "biography"),
        ]
        let ctx = DJHost.TrackContext(
            songNote: "Wikipedia verhaal over Ventura Highway.",
            albumNote: "Wikipedia artikel over Homecoming.",
            artistNote: "Wikipedia biografie van America.",
            factCards: manyMeta,
            triviaCards: trivia
        )
        let cards = DJHost.buildCards(
            aiLine: "Korte AI introductie.", style: .warm, track: track, next: next,
            facts: facts, ctx: ctx, dutch: true
        )
        XCTAssertLessThanOrEqual(cards.count, 8)
        XCTAssertTrue(cards.contains { $0.kind == "story" })
        XCTAssertEqual(cards.filter { $0.kind == "album" }.count, 1)
        XCTAssertEqual(cards.filter { $0.kind == "biography" }.count, 1)
        let libIdx = cards.firstIndex { $0.kind == "library" } ?? Int.max
        let storyIdx = cards.firstIndex { $0.kind == "story" } ?? Int.max
        XCTAssertLessThan(libIdx, storyIdx)
        XCTAssertLessThan(storyIdx, cards.firstIndex { $0.kind == "fact" } ?? Int.max)
    }

    func testNoiseFiltersCleanDiscogsPackagingAndGeniusURLs() {
        let mixed = "6-panel digisleeve with 32-page lyrics booklet. Recorded at Clubhouse, Rhinebeck, NY in September 2012."
        let cleaned = DiscogsClient.cleanNotes(mixed)
        XCTAssertNotNil(cleaned)
        XCTAssertFalse(cleaned?.lowercased().contains("digisleeve") ?? true)
        XCTAssertTrue(cleaned?.contains("Recorded at Clubhouse") ?? false)

        let packagingOnly = "Barcode: 123456. Printed in the U.S.A. Manufactured by Example Records. Jewel case."
        XCTAssertNil(DiscogsClient.cleanNotes(packagingOnly))

        let stickerCorp = "Sony Music Entertainment International Services GmbH. Sticker reads: Features the #1 singles Under Control and Blame."
        XCTAssertNil(DiscogsClient.cleanNotes(stickerCorp))

        let abbrevSafe = "Features Under Control feat. Hurts and Summer with St. Germain. Licensed from EMI Records Ltd. as the copyright holder. Recorded live at Abbey Road 88875008972."
        let cleanedAbbrev = DiscogsClient.cleanNotes(abbrevSafe)
        XCTAssertNotNil(cleanedAbbrev)
        XCTAssertTrue(cleanedAbbrev?.contains("feat. Hurts") ?? false)
        XCTAssertTrue(cleanedAbbrev?.contains("St. Germain") ?? false)
        XCTAssertFalse(cleanedAbbrev?.lowercased().contains("copyright holder") ?? true)
        XCTAssertFalse(cleanedAbbrev?.contains("88875008972") ?? true)
        XCTAssertTrue(cleanedAbbrev?.contains("Recorded live at Abbey Road") ?? false)

        let coldplayNote = "Thanks to everyone who has helped and supported us. This album is for Sara Champion. Durations do not appear on the release. Track B6 is hidden (not mentioned anywhere in the release). Issued with picture inner bag. Matte cover."
        let cleanedColdplay = DiscogsClient.cleanNotes(coldplayNote)
        XCTAssertNotNil(cleanedColdplay)
        XCTAssertTrue(cleanedColdplay?.contains("Sara Champion") ?? false)
        XCTAssertTrue(cleanedColdplay?.contains("Track B6 is hidden") ?? false)
        XCTAssertFalse(cleanedColdplay?.contains("Matte cover") ?? true)
        XCTAssertFalse(cleanedColdplay?.contains("Durations do not appear") ?? true)

        let realPressing = "Original UK pressing recorded at Britannia Row Studios in London during spring 1976."
        XCTAssertEqual(DiscogsClient.cleanNotes(realPressing), realPressing)

        let longStory = String(repeating: "Recorded live to analog tape at Rockfield Studios in Wales. ", count: 25)
        let cappedDiscogs = DiscogsClient.cleanNotes(longStory)
        XCTAssertNotNil(cappedDiscogs)
        XCTAssertGreaterThan(cappedDiscogs?.count ?? 0, 500)
        XCTAssertLessThanOrEqual(cappedDiscogs?.count ?? 0, 1200)

        XCTAssertNil(GeniusClient.sanitizeDescription("https://www.youtube.com/watch?v=rcimW6m98v4"))
        XCTAssertNil(GeniusClient.sanitizeDescription("?"))
        let inlineURL = "See https://example.com/interview for more. Written after a road trip through California clouds."
        let cleanedGenius = GeniusClient.sanitizeDescription(inlineURL)
        XCTAssertNotNil(cleanedGenius)
        XCTAssertFalse(cleanedGenius?.contains("https://") ?? true)
        XCTAssertTrue(cleanedGenius?.contains("California clouds") ?? false)

        let longGenius = String(repeating: "This song was written during the 2000 sessions at Rockfield Studios in Wales. ", count: 22)
        let cappedGenius = GeniusClient.sanitizeDescription(longGenius)
        XCTAssertNotNil(cappedGenius)
        XCTAssertGreaterThan(cappedGenius?.count ?? 0, 500)
        XCTAssertLessThanOrEqual(cappedGenius?.count ?? 0, 1400)
    }

    func testEnrichmentOverviewCountsOnlyMatchedMusicBrainzRows() async throws {
        await db.upsertArtistEnrichment(ArtistEnrichment(
            artistKey: "artist hit", artistName: "Artist Hit", mbid: "mbid-123", mbFetchedAt: "2026-12-30T10:00:00Z"
        ))
        await db.upsertArtistEnrichment(ArtistEnrichment(
            artistKey: "artist miss", artistName: "Artist Miss", mbid: nil, mbFetchedAt: "2026-12-30T10:00:00Z"
        ))
        await db.upsertAlbumEnrichment(AlbumEnrichment(
            albumKey: "artist hit|album hit", artistName: "Artist Hit", albumTitle: "Album Hit",
            mbReleaseGroupMBID: "rg-1", mbFetchedAt: "2026-12-30T10:00:00Z"
        ))
        await db.upsertAlbumEnrichment(AlbumEnrichment(
            albumKey: "artist miss|album miss", artistName: "Artist Miss", albumTitle: "Album Miss",
            mbReleaseGroupMBID: nil, mbFetchedAt: "2026-12-30T10:00:00Z"
        ))

        let overview = await db.enrichmentOverview()
        XCTAssertEqual(overview.artistsEnriched, 2)
        XCTAssertEqual(overview.mbArtists, 1)
        XCTAssertEqual(overview.albumsEnriched, 2)
        XCTAssertEqual(overview.mbAlbums, 1)
    }

    func testMusicBrainzNormalizedAlbumKeyStripsEditionAndRegionBrackets() {
        XCTAssertEqual(
            MusicBrainzDiscoveryClient.normalizedAlbumKey("Jaws 2 [Original Motion Picture Soundtrack]", artist: "John Williams"),
            "jaws 2"
        )
        XCTAssertEqual(
            MusicBrainzDiscoveryClient.normalizedAlbumKey("Out of Our Heads [US]", artist: "The Rolling Stones"),
            "out of our heads"
        )
        XCTAssertEqual(
            MusicBrainzDiscoveryClient.normalizedAlbumKey("David Live (2005 Mix, Remastered Version)", artist: "David Bowie"),
            "david live"
        )
    }

    func testWikipediaSummaryLooksMusicalRejectsNonMusicalSubstringTraps() {
        XCTAssertFalse(DJHost.summaryLooksMusical("The United States of America (USA) is a country with a large population in North America."))
        XCTAssertFalse(DJHost.summaryLooksMusical("A bank is a financial institution that accepts deposits from the public and makes loans."))
        XCTAssertFalse(DJHost.summaryLooksMusical("Nirvana, in the Indian religions, is the concept of an individual's passions being extinguished."))
        XCTAssertFalse(DJHost.summaryLooksMusical("September is de negende maand van het jaar in de gregoriaanse kalender en heeft 30 dagen."))
        XCTAssertFalse(DJHost.summaryLooksMusical("The biceps or biceps brachii is a large muscle that lies on the front of the upper arm."))
        XCTAssertFalse(DJHost.summaryLooksMusical("An archive is an accumulation of historical records or materials in any medium."))
        XCTAssertFalse(DJHost.summaryLooksMusical("Archduke Franz Ferdinand of Austria was the heir presumptive to the throne."))
        XCTAssertFalse(DJHost.summaryLooksMusical("Sweetness is a basic taste most commonly perceived when eating foods rich in sugar."))

        XCTAssertTrue(DJHost.summaryLooksMusical("Aerosmith is een Amerikaanse rockband uit Boston."))
        XCTAssertTrue(DJHost.summaryLooksMusical("Bear McCreary is een Amerikaans filmcomponist."))
        XCTAssertTrue(DJHost.summaryLooksMusical("America is an American folk rock band formed in London."))
        XCTAssertTrue(DJHost.summaryLooksMusical("Adele is een Britse popzangeres."))
        XCTAssertTrue(DJHost.summaryLooksMusical("BLØF is een Nederlandse poprockband, afkomstig uit Zeeland."))
    }

    func testDJHostDeduplicatesOverlappingWikiAndAudioDBStories() {
        let track = UnifiedTrackMeta(id: "plex::601", title: "Yellow", artist: "Coldplay", album: "Parachutes", year: 2000)
        let facts = DJHost.Facts(sentences: ["Je hoorde dit al 17 keer."])
        let trivia: [EnrichedFactCard] = [
            EnrichedFactCard(tag: "Verhaal", source: "Genius", text: "Yellow is the second single from Parachutes.", kind: "story"),
            EnrichedFactCard(tag: "Over het album", source: "TheAudioDB",
                             text: "Parachutes is the debut studio album by the British rock band Coldplay released on 10 July 2000 by Parlophone.",
                             kind: "album"),
            EnrichedFactCard(tag: "Uitgavenotities", source: "Discogs",
                             text: "Recorded at Rockfield Studios in Wales and Parr Street in Liverpool.", kind: "notes"),
        ]
        let ctx = DJHost.TrackContext(
            albumNote: "Parachutes is the debut studio album by British alternative rock band Coldplay, released by Parlophone on 10 July 2000.",
            triviaCards: trivia
        )
        let cards = DJHost.buildCards(aiLine: nil, style: .facts, track: track, facts: facts, ctx: ctx, dutch: true)
        let albumStories = cards.filter { $0.kind == "album" }
        XCTAssertEqual(albumStories.count, 1)
        XCTAssertTrue(cards.prefix(4).contains { $0.kind == "notes" })
    }

    func testEnrichedFactCardsFormatDutchDatesRelationsAndStripDiscogsNumbers() {
        let bundle = EnrichedFactBundle(
            artist: ArtistEnrichment(artistKey: "coldplay", artistName: "Coldplay", area: "London", beginYear: 1996, audiodbMood: "Dreamy"),
            album: AlbumEnrichment(
                albumKey: "coldplay|parachutes", artistName: "Coldplay", albumTitle: "Parachutes",
                firstReleaseDate: "2000-07-10", studioAlbumNumber: 1, studioAlbumTotal: 10,
                discogsReleaseID: 123, discogsLabel: "Rhino Records (2)", discogsCountry: "Europe",
                discogsStyles: ["Alternative Rock"], discogsCredits: ["Producer: Kansas (2)", "Engineer: Andrea Wright (2)"]
            ),
            song: SongEnrichment(
                songKey: "coldplay|yellow", artistName: "Coldplay", songTitle: "Yellow",
                geniusSongID: 99, geniusReleaseDate: "November 4, 1972",
                geniusRecordingLocation: "Rockfield Studios",
                geniusRelations: ["Sampled in: Someone to Call My Lover by Janet Jackson"]
            )
        )
        // Check album without firstReleaseDate exercises geniusReleaseDate Dutch formatting.
        let noAlbDateBundle = EnrichedFactBundle(
            artist: bundle.artist,
            album: AlbumEnrichment(albumKey: "a|b", artistName: "America", albumTitle: "Homecoming", discogsStyles: ["Folk Rock"]),
            song: bundle.song
        )
        let nlCards = bundle.factCards(dutch: true)
        XCTAssertTrue(nlCards.contains { $0.kind == "album" && $0.text.lowercased().contains("debuutalbum") })
        XCTAssertTrue(nlCards.contains { $0.kind == "connections" && $0.text.contains("Gesampled in: Someone to Call My Lover door Janet Jackson") })
        XCTAssertTrue(nlCards.contains { $0.kind == "release" && $0.text.contains("Rhino Records") && !$0.text.contains("(2)") })
        XCTAssertTrue(nlCards.contains { $0.kind == "album_credits" && $0.text.contains("Kansas") && $0.text.contains("Andrea Wright") && !$0.text.contains("(2)") })
        XCTAssertTrue(nlCards.contains { $0.kind == "mood" && $0.text.contains("Dromerig") })

        let noAlbCards = noAlbDateBundle.factCards(dutch: true)
        XCTAssertTrue(noAlbCards.contains { $0.kind == "recording" && $0.text.contains("op 4 november 1972") })
    }

    func testDJHostEliminatesDuplicateAlbumArtistAndCreditOverlap() {
        let track = UnifiedTrackMeta(id: "plex::701", title: "Yellow", artist: "Coldplay", album: "Parachutes", year: 2000)
        let facts = DJHost.Facts(sentences: ["Je hoorde dit al 17 keer."])
        let meta: [EnrichedFactCard] = [
            EnrichedFactCard(tag: "Artiest", source: "MusicBrainz", text: "Coldplay komt uit Londen (sinds 1996).", kind: "artist"),
            EnrichedFactCard(tag: "Bezetting", source: "MusicBrainz", text: "Bandleden: Chris Martin, Jonny Buckland, Guy Berryman, Will Champion.", kind: "lineup"),
            EnrichedFactCard(tag: "Album", source: "MusicBrainz", text: "Trouble Will Find Me was het 6e van 10 studioalbums (verschenen op 17 mei 2013).", kind: "album"),
            EnrichedFactCard(tag: "Sfeer", source: "TheAudioDB", text: "Sfeer: Dromerig.", kind: "mood"),
        ]
        let trivia: [EnrichedFactCard] = [
            EnrichedFactCard(tag: "Over het album", source: "TheAudioDB",
                             text: "Trouble Will Find Me is a rich sixth studio album released in 2013 with distinct arrangements and warm analog textures.", kind: "album"),
            EnrichedFactCard(tag: "Biografie", source: "TheAudioDB",
                             text: "Coldplay is a British rock band formed in London in 1996 by Chris Martin, Jonny Buckland, Guy Berryman, and Will Champion.", kind: "biography"),
        ]
        let ctx = DJHost.TrackContext(
            albumNote: "Trouble Will Find Me is a 2013 album with guest singers and intricate arrangements recorded in New York.",
            artistNote: "Coldplay werd in 1996 opgericht in Londen door Chris Martin en Jonny Buckland.",
            factCards: meta,
            triviaCards: trivia
        )
        let cards = DJHost.buildCards(aiLine: nil, style: .facts, track: track, facts: facts, ctx: ctx, dutch: true)
        XCTAssertLessThanOrEqual(cards.count, 8)
        XCTAssertEqual(cards.filter { $0.kind == "album" }.count, 1)
        XCTAssertEqual(cards.filter { $0.kind == "biography" }.count, 1)
        XCTAssertFalse(cards.contains { $0.kind == "artist" })
        XCTAssertFalse(cards.contains { $0.kind == "lineup" })
        XCTAssertTrue(cards.contains { $0.kind == "mood" })
    }

    func testEnrichedFactCardsTranslateMoodsCreditRolesAndPlacesToDutch() {
        let bundle = EnrichedFactBundle(
            artist: ArtistEnrichment(artistKey: "the national", artistName: "The National", area: "London", beginYear: 1999, audiodbMood: "Sad"),
            album: AlbumEnrichment(
                albumKey: "the national|trouble", artistName: "The National", albumTitle: "Trouble",
                discogsReleaseID: 44, discogsLabel: "4AD", discogsCountry: "Europe",
                discogsStyles: ["Indie Rock"],
                discogsCredits: ["Producer: Bryce Dessner", "Mixed By: Craig Silvey", "Engineer [Assistant]: Andrea Wright (2)"]
            ),
            song: SongEnrichment(
                songKey: "the national|salt", artistName: "The National", songTitle: "Salt",
                geniusSongID: 55, geniusProducers: ["Bryce Dessner"]
            )
        )
        let cards = bundle.factCards(dutch: true)
        XCTAssertTrue(cards.contains { $0.kind == "artist" && $0.text.contains("Londen") })
        XCTAssertTrue(cards.contains { $0.kind == "release" && $0.text.contains("Europa") })
        XCTAssertTrue(cards.contains { $0.kind == "mood" && $0.text.contains("Weemoedig") })
        let creditText = cards.first { $0.kind == "album_credits" }?.text ?? ""
        XCTAssertFalse(creditText.contains("Bryce Dessner"))
        XCTAssertTrue(creditText.contains("Mix: Craig Silvey"))
        XCTAssertTrue(creditText.contains("Assistent-technicus: Andrea Wright"))
        XCTAssertFalse(creditText.contains("(2)"))
    }

    func testEditorialTranslatorCachesAndTranslatesNonDutchDJHostCards() async {
        XCTAssertTrue(EditorialTranslator.isDutch("Dit album werd in 1996 uitgebracht in Londen en geschreven door de zanger."))
        XCTAssertFalse(EditorialTranslator.isDutch("This song was written in 1972 and recorded at The Record Plant in Los Angeles."))
        XCTAssertEqual(EditorialTranslator.cacheKey(for: "Hello   world"), EditorialTranslator.cacheKey(for: "Hello world"))

        let host = DJHost(
            ask: { _, _ in nil },
            fetchContext: { _, _, _, _ in
                DJHost.TrackContext(
                    triviaCards: [
                        EnrichedFactCard(
                            tag: "Verhaal",
                            source: "Genius",
                            text: "This song was written during a road trip through California in 1972.",
                            kind: "story",
                            fullText: "This song was written during a road trip through California in 1972."
                        ),
                    ]
                )
            }
        )
        await host.setTranslate { _, _ in "Dit nummer werd geschreven tijdens een autorit door Californië in 1972." }
        let track = UnifiedTrackMeta(id: "plex::801", title: "Ventura Highway", artist: "America", album: "Homecoming", year: 1972)
        let line = await host.line(for: track, after: nil, style: .facts, dutch: true, database: db)
        let storyCard = line?.cards.first { $0.kind == "story" }
        XCTAssertEqual(storyCard?.text, "Dit nummer werd geschreven tijdens een autorit door Californië in 1972.")
        XCTAssertEqual(storyCard?.fullText, "Dit nummer werd geschreven tijdens een autorit door Californië in 1972.")
    }

    func testEditorialTranslatorSanitizePreservesSongTitleQuotes() {
        let titled = "“Ventura Highway” was de eerste single van America’s tweede album Homecoming."
        XCTAssertEqual(EditorialTranslator.sanitizeTranslation(titled, source: titled), titled)

        let wrapped = "\"Dit hele verhaal is keurig vertaald naar natuurlijk Nederlands zonder extra quotes.\""
        XCTAssertEqual(
            EditorialTranslator.sanitizeTranslation(wrapped, source: "This whole story is cleanly translated into natural Dutch."),
            "Dit hele verhaal is keurig vertaald naar natuurlijk Nederlands zonder extra quotes."
        )
    }

    func testAppleIntelligenceProviderConfigurationAndCatalog() {
        XCTAssertFalse(LLMConfig.Provider.appleIntelligence.needsAPIKey)
        XCTAssertFalse(LLMConfig.Provider.appleIntelligence.usesBaseURL)
        let cfg = LLMConfig(provider: .appleIntelligence, model: "")
        XCTAssertTrue(cfg.isConfigured)
        XCTAssertEqual(cfg.effectiveModel, "on-device")
        XCTAssertEqual(ModelCatalog.estimateCost(config: cfg, promptTokens: 1000, completionTokens: 500), 0.0)
    }

    func testLibraryCrossConnectionsFindSharedStudioProducerAndMixer() async throws {
        try await add(901, artist: "Coldplay", album: "Parachutes", year: 2000)
        try await add(902, artist: "Queen", album: "A Night at the Opera", year: 1975)
        try await add(903, artist: "Oasis", album: "Morning Glory", year: 1995)
        try await add(904, artist: "The National", album: "Trouble Will Find Me", year: 2013)
        try await add(905, artist: "Arcade Fire", album: "WE", year: 2022)

        await db.upsertSongEnrichment(SongEnrichment(
            songKey: "queen|bohemian rhapsody", artistName: "Queen", songTitle: "Bohemian Rhapsody",
            geniusSongID: 1, geniusRecordingLocation: "Rockfield Studios, Wales", geniusFetchedAt: "2026-12-30T10:00:00Z"
        ))
        await db.upsertSongEnrichment(SongEnrichment(
            songKey: "oasis|wonderwall", artistName: "Oasis", songTitle: "Wonderwall",
            geniusSongID: 2, geniusRecordingLocation: "Rockfield Studios (Monmouth)", geniusFetchedAt: "2026-12-30T10:00:00Z"
        ))
        await db.upsertAlbumEnrichment(AlbumEnrichment(
            albumKey: "arcade fire|we", artistName: "Arcade Fire", albumTitle: "WE",
            discogsReleaseID: 3, discogsCredits: ["Mixed By: Craig Silvey"], discogsFetchedAt: "2026-12-30T10:00:00Z"
        ))

        let studioConns = await db.libraryCrossConnections(
            artist: "Coldplay",
            recordingLocation: "Rockfield Studios (Rockfield, Wales)",
            producers: ["Coldplay"],
            credits: []
        )
        XCTAssertEqual(studioConns.first?.kind, "studio")
        XCTAssertEqual(studioConns.first?.name, "Rockfield Studios")
        XCTAssertTrue(Set(studioConns.first?.artists ?? []).isSuperset(of: ["Queen", "Oasis"]))

        let mixConns = await db.libraryCrossConnections(
            artist: "The National",
            recordingLocation: nil,
            producers: [],
            credits: ["Mixed By: Craig Silvey"]
        )
        XCTAssertEqual(mixConns.first?.kind, "mixer")
        XCTAssertEqual(mixConns.first?.artists, ["Arcade Fire"])

        let bundle = EnrichedFactBundle(crossConnections: studioConns)
        let card = try XCTUnwrap(bundle.factCards(dutch: true).first { $0.kind == "cross_link" })
        XCTAssertTrue(card.text.contains("Rockfield Studios"))
        XCTAssertTrue(card.artists.contains("Queen"))
    }

    func testLyricThemeParsingPersistenceSearchAndDJCard() async throws {
        let fenced = """
            ```json
            {"themes":["nostalgie","onderweg","jeugd"],"mood":"mijmerend","summary_nl":"Een terugblik op jeugdherinneringen langs de weg.","summary_en":"A reflection on childhood memories along the road."}
            ```
            """
        let parsed = try XCTUnwrap(LyricThemeAnalyzer.parseThemeJSON(fenced))
        XCTAssertEqual(parsed.themes, ["nostalgie", "onderweg", "jeugd"])
        XCTAssertEqual(parsed.mood, "mijmerend")

        try await add(910, artist: "America", album: "Homecoming", year: 1972)
        await db.upsertTrackLyricTheme(TrackLyricTheme(
            matchKey: "mk-910",
            themes: parsed.themes,
            mood: parsed.mood,
            summaryNL: parsed.summaryNL,
            summaryEN: parsed.summaryEN
        ))
        let loadedOpt = await db.trackLyricTheme(matchKey: "mk-910")
        let loaded = try XCTUnwrap(loadedOpt)
        XCTAssertEqual(loaded.themes, ["nostalgie", "onderweg", "jeugd"])

        let hits = await db.searchTrackIDsByLyricTheme("nostalgie", limit: 10)
        XCTAssertEqual(hits, ["plex::910"])

        let ctx = DJHost.TrackContext(themes: loaded.themes, themeSummary: loaded.summaryNL)
        let cards = DJHost.buildCards(aiLine: nil, style: .facts, facts: DJHost.Facts(sentences: ["Test."]), ctx: ctx, dutch: true)
        let themeCard = try XCTUnwrap(cards.first { $0.kind == "theme" })
        XCTAssertEqual(themeCard.source, "Apple Intelligence")
        XCTAssertTrue(themeCard.text.contains("nostalgie"))

        try await add(911, artist: "America", album: "Ventura", year: 1972)
        try await add(912, artist: "Coldplay", album: "Parachutes", year: 2000)
        await db.upsertTrackLyricTheme(TrackLyricTheme(matchKey: "mk-911", themes: ["nostalgie", "vrijheid"], mood: "mijmerend"))
        await db.upsertTrackLyricTheme(TrackLyricTheme(matchKey: "mk-912", themes: ["toewijding", "vrijheid"], mood: "warm"))

        let topThemes = await db.topLyricThemes(limit: 10)
        XCTAssertEqual(topThemes.first?.theme, "nostalgie")
        XCTAssertEqual(topThemes.first?.count, 2)
        let artistThemes = await db.artistLyricThemes(artist: "America", limit: 6)
        XCTAssertEqual(artistThemes.themes.first?.theme, "nostalgie")
        XCTAssertEqual(artistThemes.themes.first?.count, 2)
        XCTAssertEqual(artistThemes.dominantMood, "mijmerend")
    }

    func testArtistCrossConnectionsAggregateStudiosAndProducers() async throws {
        try await add(921, artist: "Coldplay", album: "Parachutes", year: 2000)
        try await add(922, artist: "Queen", album: "A Night at the Opera", year: 1975)
        try await add(923, artist: "Muse", album: "Absolution", year: 2003)

        await db.upsertSongEnrichment(SongEnrichment(
            songKey: "coldplay|yellow", artistName: "Coldplay", songTitle: "Yellow",
            geniusSongID: 10, geniusRecordingLocation: "Rockfield Studios, Wales",
            geniusProducers: ["Ken Nelson"], geniusFetchedAt: "2026-12-30T10:00:00Z"
        ))
        await db.upsertSongEnrichment(SongEnrichment(
            songKey: "queen|bohemian rhapsody", artistName: "Queen", songTitle: "Bohemian Rhapsody",
            geniusSongID: 11, geniusRecordingLocation: "Rockfield Studios, Wales", geniusFetchedAt: "2026-12-30T10:00:00Z"
        ))
        await db.upsertSongEnrichment(SongEnrichment(
            songKey: "muse|time is running out", artistName: "Muse", songTitle: "Time Is Running Out",
            geniusSongID: 12, geniusProducers: ["Ken Nelson"], geniusFetchedAt: "2026-12-30T10:00:00Z"
        ))

        let conns = await db.artistCrossConnections(artist: "Coldplay", limit: 3)
        XCTAssertTrue(conns.contains { $0.kind == "studio" && $0.name == "Rockfield Studios" && $0.artists.contains("Queen") })
        XCTAssertTrue(conns.contains { $0.kind == "producer" && $0.name == "Ken Nelson" && $0.artists.contains("Muse") })
    }

    // MARK: - Starting by itself

    func testOnlyAScheduleWithAZoneStartsTheMusic() {
        func schedule(_ request: String) -> ScheduledMixRecord {
            ScheduledMixRecord(id: "s", playlistTitle: "Morning", frequency: "daily", hour: 7, weekday: 0, timezone: "Europe/Amsterdam",
                               requestJSON: request, enabled: true, failureCount: 0, costPerRun: 0, createdAt: "")
        }
        XCTAssertNil(MixScheduler.playZone(of: schedule("{}")))
        XCTAssertNil(MixScheduler.playZone(of: schedule(#"{"play_zone":""}"#)))
        XCTAssertEqual(MixScheduler.playZone(of: schedule(#"{"play_zone":"Kitchen"}"#)), "Kitchen")
    }

    /// Run by hand on a copy of a real library: ROONSAGE_LIBRARY_COPY=/path/library.db swift test --filter testRealLibrary
    func testRealLibraryCopy() async throws {
        guard let path = ProcessInfo.processInfo.environment["ROONSAGE_LIBRARY_COPY"] else { throw XCTSkip("no copy given") }
        let real = try DatabaseManager(url: URL(fileURLWithPath: path))
        let started = Date()
        let placed = await SoundMapService().refreshIfStale(real)
        print("map: \(placed) in \(Date().timeIntervalSince(started)) s")
        let t1 = Date()
        let json = try JSONSerialization.data(withJSONObject: await real.soundMapColumns())
        print("columns: \(json.count) bytes in \(Date().timeIntervalSince(t1)) s")
        await real.takeOriginalYearsFromReleaseDates()
        let rows = try await real.pool.read { try Row.fetchAll($0, sql: """
            SELECT t.artist, t.title, t.album, t.year AS tag, oy.year FROM track_original_year oy JOIN tracks t ON t.match_key = oy.match_key
            WHERE t.id LIKE 'plex::%' ORDER BY random() LIMIT 25
            """).map(\.description) }
        let count = try await real.pool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM track_original_year") }
        print("years: \(count ?? 0)\n" + rows.joined(separator: "\n"))
        let open = await real.albumsWithoutYearLookup()
        print("albums to ask: \(open.count): \(open.prefix(15).map { "\($0.artist) – \($0.album)" })")
        _ = await OriginalYears.update(real, limit: 12)
        let asked = try await real.pool.read { try Row.fetchAll($0, sql: "SELECT album_key, year FROM album_year_lookup").map(\.description) }
        print("asked:\n" + asked.joined(separator: "\n"))
        XCTAssertGreaterThan(json.count, 1000)
    }
}

private actor Asked {
    var albums: [String] = []
    func add(_ album: String) { albums.append(album) }
}
