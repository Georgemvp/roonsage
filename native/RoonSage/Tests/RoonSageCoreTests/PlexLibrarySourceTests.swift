import AudioAnalysis
import GRDB
import XCTest
@testable import RoonSageCore

/// Plex as a library source (DatabaseManager+PlexLibrary + PlexClient): Plex's
/// stable `ratingKey` becomes the row id, the absolute file path travels with the
/// row so it joins to the analyser exactly, and Roon rows step aside.
final class PlexLibrarySourceTests: XCTestCase {
    private var dbURL: URL!
    private var db: DatabaseManager!

    override func setUpWithError() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("roonsage-plex-lib-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dbURL = dir.appendingPathComponent("library.db")
        db = try DatabaseManager(url: dbURL)
    }

    override func tearDownWithError() throws {
        db = nil
        if let dir = dbURL?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private func plex(_ ratingKey: String, artist: String, title: String, album: String,
                      albumRatingKey: String? = nil, year: Int? = nil, file: String? = nil,
                      thumb: String? = nil) -> DatabaseManager.PlexTrackRow {
        DatabaseManager.PlexTrackRow(
            ratingKey: ratingKey, title: title, artist: artist, album: album,
            albumRatingKey: albumRatingKey, year: year, filePath: file, thumb: thumb)
    }

    private func roonRecord(_ id: String, artist: String, title: String, album: String) -> TrackRecord {
        TrackRecord(id: id, title: title, artist: artist, album: album, albumKey: "ak-\(id)",
                    matchKey: TrackIdentity.matchKey(artist: artist, album: album, title: title))
    }

    // MARK: - Ingest

    func testIngestKeysOnRatingKeyAndStoresTheFilePath() async throws {
        let result = try await db.ingestPlexTracks([
            plex("108053", artist: "&on&on", title: "Don't Say a Word", album: "DJ-Kicks",
                 albumRatingKey: "90244", year: 2012,
                 file: "/Volumes/4tbdrive/Muziek/&on&on/06 - Don't Say a Word.flac"),
            plex("112009", artist: "2 Brothers", title: "Come Take My Hand", album: "Come Take My Hand",
                 file: "/Volumes/4tbdrive/Muziek/2 Brothers/01 - Come Take My Hand.flac"),
        ])

        XCTAssertEqual(result.offered, 2)
        XCTAssertEqual(result.inserted, 2)
        XCTAssertEqual(result.total, 2)

        let rows = try await db.pool.read { db in
            try Row.fetchAll(db, sql: "SELECT id, album_key, file_path, source FROM tracks ORDER BY id")
        }
        XCTAssertEqual(rows.map { $0["id"] as String? }, ["plex::108053", "plex::112009"])
        XCTAssertEqual(rows[0]["album_key"] as String?, "plex::90244",
                       "met een parentRatingKey moet de albumsleutel die van Plex zijn")
        XCTAssertEqual(rows[0]["file_path"] as String?,
                       "/Volumes/4tbdrive/Muziek/&on&on/06 - Don't Say a Word.flac")
        XCTAssertEqual(rows.map { $0["source"] as String? }, ["plex", "plex"])
    }

    /// De artwork-sleutel draagt BEIDE ids: een standalone toestel heeft geen
    /// analyzer om naar /artwork te vragen, een toestel zonder Plex-koppeling
    /// heeft geen Plex-token. Eén van de twee zou dus lege hoezen krijgen.
    func testArtworkKeyCarriesBothIDs() async throws {
        try await db.ingestPlexTracks([plex("1", artist: "A", title: "T", album: "Al")])
        let imageKey = try await db.pool.read { db in
            try String.fetchOne(db, sql: "SELECT image_key FROM tracks WHERE id = 'plex::1'")
        }
        let mk = TrackIdentity.matchKey(artist: "A", album: "Al", title: "T")
        XCTAssertEqual(imageKey, "plex::1|" + mk)

        let parsed = try XCTUnwrap(DatabaseManager.parsePlexImageKey(try XCTUnwrap(imageKey)))
        XCTAssertEqual(parsed.ratingKey, "1")
        XCTAssertEqual(parsed.matchKey, mk)
    }

    func testArtworkKeyPointsAtTheAlbumNotTheTrack() async throws {
        try await db.ingestPlexTracks([
            plex("108053", artist: "&on&on", title: "Don't Say a Word", album: "DJ-Kicks",
                 albumRatingKey: "90244", thumb: "/library/metadata/108052/thumb/1780791239"),
        ])
        let imageKey = try await db.pool.read { db in
            try String.fetchOne(db, sql: "SELECT image_key FROM tracks WHERE id = 'plex::108053'")
        }
        let parsed = try XCTUnwrap(DatabaseManager.parsePlexImageKey(try XCTUnwrap(imageKey)))
        XCTAssertEqual(parsed.ratingKey, "108052",
                       "artwork must point at the album from thumb, not the track")
    }

    func testArtworkKeyFallsBackToTheAlbumRatingKeyWithoutThumb() {
        XCTAssertEqual(
            DatabaseManager.plexArtworkRatingKey(thumb: nil, albumRatingKey: "90244",
                                                 trackRatingKey: "108053"),
            "90244")
        XCTAssertEqual(
            DatabaseManager.plexArtworkRatingKey(thumb: "   ", albumRatingKey: "  ",
                                                 trackRatingKey: "108053"),
            "108053")
    }

    func testArtworkKeyPrefersTheTracksOwnThumbOverTheAlbum() {
        XCTAssertEqual(
            DatabaseManager.plexArtworkRatingKey(thumb: "/library/metadata/108053/thumb/17",
                                                 albumRatingKey: "90244",
                                                 trackRatingKey: "108053"),
            "108053")
    }

    func testUnknownThumbShapeFallsThroughInsteadOfMintingAKey() {
        for odd in ["/library/metadata/108052/art/17", "/photo/:/transcode?url=x",
                    "/library/metadata//thumb/17", "", "thumb"] {
            XCTAssertNil(DatabaseManager.plexRatingKey(inThumbPath: odd), "unexpectedly accepted: \(odd)")
        }
        XCTAssertEqual(DatabaseManager.plexRatingKey(inThumbPath: "/library/metadata/90244/thumb/1"), "90244")
        XCTAssertNil(DatabaseManager.plexRatingKey(inThumbPath: "/library/metadata/90244/thumb"))
    }

    func testParsePlexImageKeyRejectsOtherSchemes() {
        XCTAssertNil(DatabaseManager.parsePlexImageKey("local::abc"))
        XCTAssertNil(DatabaseManager.parsePlexImageKey("plex::geen-pipe"))
        XCTAssertNil(DatabaseManager.parsePlexImageKey("plex::|alleen-matchkey"))
    }

    // MARK: - Sync wiring

    /// The import displaces Roon rows, so it must never start by itself. Nothing
    /// in start-up may write this key.
    func testPlexSyncIsOffUntilExplicitlyEnabled() {
        XCTAssertNil(UserDefaults.standard.object(forKey: "plex_sync_enabled"),
                     "plex_sync_enabled mag niet gezet zijn zonder dat de user hem aanzet")
    }

    func testLibraryRowMapsEveryFieldTheIngestNeeds() {
        let track = PlexClient.Track(
            ratingKey: "174626", guid: "plex://track/abc", title: "Mandy",
            artist: "10cc", album: "Classic", albumRatingKey: "90244", year: 2012,
            filePath: "/Volumes/4tbdrive/Muziek/10cc/04 - Mandy.flac",
            duration: 321120, thumb: "/library/metadata/90244/thumb/1")
        let row = RoonClient.libraryRow(track)
        XCTAssertEqual(row.ratingKey, "174626")
        XCTAssertEqual(row.title, "Mandy")
        XCTAssertEqual(row.artist, "10cc")
        XCTAssertEqual(row.album, "Classic")
        XCTAssertEqual(row.albumRatingKey, "90244")
        XCTAssertEqual(row.year, 2012)
        XCTAssertEqual(row.filePath, "/Volumes/4tbdrive/Muziek/10cc/04 - Mandy.flac")
    }

    func testAlbumKeyFallsBackWhenPlexHasNoAlbumID() async throws {
        try await db.ingestPlexTracks([
            plex("1", artist: "Solti", title: "Elektra", album: "Strauss"),
            plex("2", artist: "Solti", title: "Salome", album: "Strauss"),
        ])
        let keys = try await db.pool.read { db in
            try String.fetchAll(db, sql: "SELECT DISTINCT album_key FROM tracks")
        }
        XCTAssertEqual(keys, ["plex::strauss|solti"],
                       "zonder parentRatingKey moeten beide tracks tóch op één album vallen")
    }

    func testIngestDisplacesTheRoonRowForTheSameRecording() async throws {
        let run = try await db.beginSyncRun()
        try await db.replaceAlbumTracks(
            [roonRecord("r1", artist: "Solti", title: "Elektra", album: "Strauss")],
            albumTitle: "Strauss", fingerprint: "fpA", generation: run.generation)

        let result = try await db.ingestPlexTracks([
            plex("1", artist: "Solti", title: "Elektra", album: "Strauss"),
        ])

        XCTAssertEqual(result.reclaimed, 1, "de Roon-rij voor hetzelfde nummer moet verdrongen zijn")
        let sources = try await db.pool.read { db in
            try String.fetchAll(db, sql: "SELECT source FROM tracks")
        }
        XCTAssertEqual(sources, ["plex"])
    }

    /// De regressie die dit vond: beide bronnen liepen, geen van beide verdrong
    /// de ander, en de echte bibliotheek stond op 147.692 rijen voor 79.704
    /// unieke nummers. Waar Plex het nummer heeft, hoort er één rij te zijn.
    func testPlexDisplacesTheAnalyserRowForTheSameRecording() async throws {
        try await db.ingestLocalTracks([
            DatabaseManager.LocalTrackRow(
                matchKey: TrackIdentity.matchKey(artist: "A", album: "Al", title: "T"),
                artist: "A", title: "T", album: "Al", year: nil),
            DatabaseManager.LocalTrackRow(
                matchKey: TrackIdentity.matchKey(artist: "A", album: "Al", title: "AlleenLokaal"),
                artist: "A", title: "AlleenLokaal", album: "Al", year: nil),
        ])
        let result = try await db.ingestPlexTracks([plex("1", artist: "A", title: "T", album: "Al")])

        XCTAssertEqual(result.reclaimed, 1, "de local-rij voor hetzelfde nummer moet weg")
        let rows = try await db.pool.read { db in
            try Row.fetchAll(db, sql: "SELECT source, title FROM tracks ORDER BY title")
        }
        XCTAssertEqual(rows.map { $0["title"] as String? }, ["AlleenLokaal", "T"])
        XCTAssertEqual(rows.map { $0["source"] as String? }, ["local", "plex"],
                       "een bestand dat Plex NIET heeft moet als local blijven bestaan")
    }

    /// De andere helft van dezelfde regressie, en de reden dat hij bleef: de
    /// analyzer draait `ingestLocalTracks` bij elke feature-sync, ná de Plex-sync,
    /// en zette alle verdrongen rijen gewoon terug. Gemeten 2026-12-11: 174.742
    /// rijen voor 104.126 unieke nummers, 49.453 daarvan als local én plex.
    func testLocalIngestAfterPlexDoesNotBringTheDuplicateBack() async throws {
        try await db.ingestPlexTracks([plex("1", artist: "A", title: "T", album: "Al")])
        try await db.ingestLocalTracks([
            DatabaseManager.LocalTrackRow(
                matchKey: TrackIdentity.matchKey(artist: "A", album: "Al", title: "T"),
                artist: "A", title: "T", album: "Al", year: nil),
            DatabaseManager.LocalTrackRow(
                matchKey: TrackIdentity.matchKey(artist: "A", album: "Al", title: "AlleenLokaal"),
                artist: "A", title: "AlleenLokaal", album: "Al", year: nil),
        ])
        let rows = try await db.pool.read { db in
            try Row.fetchAll(db, sql: "SELECT source, title FROM tracks ORDER BY title")
        }
        XCTAssertEqual(rows.map { $0["title"] as String? }, ["AlleenLokaal", "T"])
        XCTAssertEqual(rows.map { $0["source"] as String? }, ["local", "plex"],
                       "waar Plex het nummer heeft, schrijft de analyzer er geen tweede rij bij")
    }

    /// En een bibliotheek die al dubbel stáát, ruimt de local-ingest zelf op —
    /// zonder op de volgende Plex-sync te wachten, en zonder genres te verliezen.
    func testLocalIngestCleansUpExistingDuplicatesAndKeepsTheirGenres() async throws {
        let key = TrackIdentity.matchKey(artist: "A", album: "Al", title: "T")
        try await db.ingestPlexTracks([plex("1", artist: "A", title: "T", album: "Al")])
        // De toestand van de live database: een local-rij naast de Plex-rij.
        try await db.pool.write { db in
            try db.execute(sql: """
                INSERT INTO tracks (id, title, artist, album, album_key, match_key, source)
                VALUES ('local::dup', 'T', 'A', 'Al', 'local::al', ?, 'local')
                """, arguments: [key])
            try db.execute(sql: "INSERT INTO track_genres (track_id, genre) VALUES ('local::dup', 'Jazz')")
        }
        try await db.ingestLocalTracks([
            DatabaseManager.LocalTrackRow(matchKey: key, artist: "A", title: "T", album: "Al", year: nil),
        ])
        let (sources, genres) = try await db.pool.read { db in
            (try String.fetchAll(db, sql: "SELECT source FROM tracks ORDER BY source"),
             try String.fetchAll(db, sql: "SELECT genre FROM track_genres WHERE track_id = 'plex::1'"))
        }
        XCTAssertEqual(sources, ["plex"])
        XCTAssertEqual(genres, ["Jazz"], "het genre van de opgeruimde rij moet naar de Plex-rij")
    }

    func testReingestRefreshesInsteadOfDuplicating() async throws {
        try await db.ingestPlexTracks([plex("1", artist: "A", title: "T", album: "Al")])
        let second = try await db.ingestPlexTracks([
            plex("1", artist: "A", title: "T (Remastered)", album: "Al", year: 1999),
        ])
        XCTAssertEqual(second.inserted, 0)
        XCTAssertEqual(second.refreshed, 1)
        XCTAssertEqual(second.total, 1)
        let row = try await db.pool.read { db in
            try Row.fetchOne(db, sql: "SELECT title, year FROM tracks WHERE id = 'plex::1'")
        }
        XCTAssertEqual(row?["title"] as String?, "T (Remastered)")
        XCTAssertEqual(row?["year"] as Int?, 1999)
    }

    func testPruneIsSkippedWhenThePayloadCollapsed() async throws {
        try await db.ingestPlexTracks((1...10).map { plex("\($0)", artist: "A", title: "T\($0)", album: "Al") })
        // Eén track terug uit tien = een afgekapte lezing, geen bibliotheek die kromp.
        let result = try await db.ingestPlexTracks([plex("1", artist: "A", title: "T1", album: "Al")])
        XCTAssertEqual(result.pruned, 0, "de rem moet een ingestorte payload tegenhouden")
        XCTAssertEqual(result.total, 10)
    }

    func testPrunesWhatPlexNoLongerOffers() async throws {
        try await db.ingestPlexTracks((1...10).map { plex("\($0)", artist: "A", title: "T\($0)", album: "Al") })
        let result = try await db.ingestPlexTracks((1...9).map { plex("\($0)", artist: "A", title: "T\($0)", album: "Al") })
        XCTAssertEqual(result.pruned, 1)
        XCTAssertEqual(result.total, 9)
    }

    func testDuplicateRatingKeysInOnePayloadDoNotCollide() async throws {
        let result = try await db.ingestPlexTracks([
            plex("1", artist: "A", title: "T", album: "Al"),
            plex("1", artist: "A", title: "T", album: "Al"),
        ])
        XCTAssertEqual(result.total, 1)
    }

    // MARK: - The exact join to the analyser

    func testFilePathJoinsAnalysedFilesExactly() async throws {
        let hit = "/Volumes/4tbdrive/Muziek/A/01 - Hit.flac"
        let miss = "/Volumes/4tbdrive/Muziek/A/02 - Miss.flac"
        try await db.ingestPlexTracks([
            plex("1", artist: "A", title: "Hit", album: "Al", file: hit),
            plex("2", artist: "A", title: "Miss", album: "Al", file: miss),
        ])
        let coverage = try await db.plexFeatureJoinCoverage(analysedPaths: [hit])
        XCTAssertEqual(coverage.joined, 1)
        XCTAssertEqual(coverage.total, 2)
    }

    /// The 2.608-track bug: APFS reports filenames decomposed (NFD), Plex stores
    /// them composed (NFC). A row must be stored normalised so the join works.
    func testDecomposedPathsAreNormalisedOnIngest() async throws {
        // Bouw beide vormen uit expliciete scalars. Een "é"-literal hier zou de
        // test laten afhangen van hoe dít bronbestand op schijf genormaliseerd
        // staat — en dan is de decompositie een no-op en test hij niets.
        let composed = "/Volumes/4tbdrive/Muziek/Beyonc\u{00E9}/01 - Halo.flac"      // é
        let decomposed = "/Volumes/4tbdrive/Muziek/Beyonc\u{0065}\u{0301}/01 - Halo.flac"  // e + combining acute
        XCTAssertNotEqual(composed.unicodeScalars.count, decomposed.unicodeScalars.count,
                          "de testinvoer moet echt in twee vormen staan")

        try await db.ingestPlexTracks([
            plex("1", artist: "Beyoncé", title: "Halo", album: "I Am", file: decomposed),
        ])
        let stored = try await db.pool.read { db in
            try String.fetchOne(db, sql: "SELECT file_path FROM tracks WHERE id = 'plex::1'")
        }
        XCTAssertEqual(stored, composed)

        let coverage = try await db.plexFeatureJoinCoverage(analysedPaths: [composed])
        XCTAssertEqual(coverage.joined, 1, "een NFD-pad moet tóch op een NFC-analyse joinen")
    }

    // MARK: - PlexClient parsing

    func testParseTrackReadsTheNestedFilePath() throws {
        let raw: [String: Any] = [
            "ratingKey": "174626",
            "guid": "plex://track/5d07cdf7403c640290fb2426",
            "title": "I'm Mandy Fly Me",
            "grandparentTitle": "10cc",
            "parentTitle": "Classic Album Selection",
            "parentRatingKey": "90244",
            "parentYear": 2012,
            "duration": 321120,
            "thumb": "/library/metadata/90244/thumb/1786174413",
            "Media": [["Part": [["file": "/Volumes/4tbdrive/Muziek/10cc/04 - Mandy.flac"]]]],
        ]
        let track = try XCTUnwrap(PlexClient.parseTrack(raw))
        XCTAssertEqual(track.ratingKey, "174626")
        XCTAssertEqual(track.artist, "10cc")
        XCTAssertEqual(track.album, "Classic Album Selection")
        XCTAssertEqual(track.albumRatingKey, "90244")
        XCTAssertEqual(track.year, 2012, "tracks dragen zelf geen year — parentYear moet invallen")
        XCTAssertEqual(track.filePath, "/Volumes/4tbdrive/Muziek/10cc/04 - Mandy.flac")
        XCTAssertEqual(track.duration, 321120)
    }

    func testParseTrackToleratesNumericRatingKeyAndMissingMedia() throws {
        let track = try XCTUnwrap(PlexClient.parseTrack([
            "ratingKey": 42,            // sommige versies geven een getal
            "title": "Naked",
        ]))
        XCTAssertEqual(track.ratingKey, "42")
        XCTAssertNil(track.filePath)
        XCTAssertNil(track.albumRatingKey)
    }

    func testParseTrackRejectsRowsWithoutKeyOrTitle() {
        XCTAssertNil(PlexClient.parseTrack(["title": "geen ratingKey"]))
        XCTAssertNil(PlexClient.parseTrack(["ratingKey": "1"]), "geen titel én geen bestand")
        XCTAssertNil(PlexClient.parseTrack(["ratingKey": "1", "title": "   "]))
    }

    /// 184 van de 65.719 tracks hebben in Plex een lege titel (vinyl-siderips,
    /// 5.1-AC3-stems). Die mogen niet onzichtbaar worden — het bestand heeft wél
    /// een bruikbare naam.
    func testBlankTitleFallsBackToTheFilename() throws {
        let track = try XCTUnwrap(PlexClient.parseTrack([
            "ratingKey": "94073",
            "title": "",
            "grandparentTitle": "Depeche Mode",
            "Media": [["Part": [["file": "/M/Depeche Mode - Spirit - Side A.flac"]]]],
        ]))
        XCTAssertEqual(track.title, "Depeche Mode - Spirit - Side A")
    }

    func testTitleFromFilenameStripsTrackNumbersButNeverEverything() {
        XCTAssertEqual(PlexClient.titleFromFilename("/m/06 - Back In Black.flac"), "Back In Black")
        XCTAssertEqual(PlexClient.titleFromFilename("/m/02-03-Allegiance to Denethor.ac3"),
                       "03-Allegiance to Denethor")
        XCTAssertEqual(PlexClient.titleFromFilename("/m/11 Another Brick.flac"), "Another Brick")
        // Alleen een nummer: strippen zou niets overlaten, dus blijft het staan.
        XCTAssertEqual(PlexClient.titleFromFilename("/m/07.flac"), "07")
    }

    // MARK: - Live server (opt-in)

    /// End-to-end against the real Plex on this machine. Unit tests prove the
    /// parsing of a hand-written payload, not that the live server's payload has
    /// the shape we assume — so this one talks to it for real.
    ///
    /// Off by default (needs a running Plex + a token), so CI stays hermetic.
    /// Run with: `ROONSAGE_PLEX_LIVE=1 swift test --filter testLiveServer`
    func testLiveServerYieldsTracksWithFilePaths() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ROONSAGE_PLEX_LIVE"] == "1",
                          "opt-in: zet ROONSAGE_PLEX_LIVE=1")
        let token = try XCTUnwrap(PlexClient.localToken(), "geen PlexOnlineToken in Preferences.xml")
        let client = PlexClient(baseURL: URL(string: "http://127.0.0.1:32400")!, token: token)

        // XCTUnwrap neemt een autoclosure, die geen `await` toestaat — dus eerst
        // ophalen, dan uitpakken.
        let found = try await client.musicSection()
        let section = try XCTUnwrap(found, "geen muzieksectie op deze server")
        var page: [PlexClient.Track] = []
        try await client.allTracks(inSection: section.key, pageSize: 200) { tracks in
            if page.isEmpty { page = tracks }
        }
        XCTAssertFalse(page.isEmpty, "de eerste pagina moet tracks bevatten")

        let withPath = page.filter { $0.filePath != nil }
        XCTAssertGreaterThan(withPath.count, page.count / 2,
                             "de meeste tracks moeten een bestandspad hebben — dat is de hele reden voor deze bron")
        for t in withPath {
            XCTAssertEqual(t.filePath, t.filePath?.precomposedStringWithCanonicalMapping,
                           "paden moeten NFC-genormaliseerd binnenkomen")
        }
        print("[plex live] sectie '\(section.title)' — \(page.count) tracks in pagina 1, "
              + "\(withPath.count) met pad, \(page.filter { $0.albumRatingKey != nil }.count) met album-id")
    }

    /// The whole fase-1 path at real scale: live Plex → paging → ingest.
    ///
    /// Runs against a COPY of the real `library.db`, never the live one — the
    /// ingest displaces Roon rows, and that is the user's call to make, not a
    /// test run's. Off by default.
    ///
    /// `ROONSAGE_PLEX_LIVE=1 swift test --filter testLiveFullImport`
    func testLiveFullImportAgainstACopyOfTheRealLibrary() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ROONSAGE_PLEX_LIVE"] == "1",
                          "opt-in: zet ROONSAGE_PLEX_LIVE=1")
        let live = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/RoonSage/library.db")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: live.path),
                          "geen echte library.db op deze machine")

        let copy = dbURL.deletingLastPathComponent().appendingPathComponent("live-copy.db")
        try FileManager.default.copyItem(at: live, to: copy)
        let real = try DatabaseManager(url: copy)
        let roonBefore = try await real.pool.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tracks WHERE source = 'roon'") ?? 0
        }

        let token = try XCTUnwrap(PlexClient.localToken())
        let client = PlexClient(baseURL: URL(string: "http://127.0.0.1:32400")!, token: token)
        let found = try await client.musicSection()
        let section = try XCTUnwrap(found)

        var rows: [DatabaseManager.PlexTrackRow] = []
        try await client.allTracks(inSection: section.key) { page in
            rows.append(contentsOf: page.map(RoonClient.libraryRow))
        }
        XCTAssertGreaterThan(rows.count, 1000, "een echte muzieksectie levert veel meer dan een pagina")

        let result = try await real.ingestPlexTracks(rows)
        let withPath = rows.filter { $0.filePath != nil }.count
        print("[plex live] \(rows.count) tracks opgehaald (\(withPath) met pad) → "
              + "\(result.inserted) nieuw, \(result.reclaimed) Roon-rijen verdrongen "
              + "(van \(roonBefore)), \(result.total) Plex-rijen totaal")

        XCTAssertEqual(result.inserted, rows.count, "een lege bibliotheek moet ze allemaal opnemen")
        XCTAssertGreaterThan(result.reclaimed, 0, "Plex hoort Roon-rijen te verdringen")
        XCTAssertGreaterThan(withPath, rows.count / 2, "de meeste rijen moeten een bestandspad hebben")
    }

    // MARK: - Fase 3: de Roon-walk maakt geen dubbelen meer aan

    /// Zonder dit maakte elke walk een Roon-rij aan voor een nummer dat Plex al
    /// bezit, die de volgende import weer verdrong — twee systemen die elkaar
    /// overschrijven.
    func testRoonWalkSkipsRecordingsPlexAlreadyOwns() async throws {
        try await db.ingestPlexTracks([plex("1", artist: "Solti", title: "Elektra", album: "Strauss")])

        let run = try await db.beginSyncRun()
        try await db.replaceAlbumTracks([
            roonRecord("r1", artist: "Solti", title: "Elektra", album: "Strauss"),   // Plex bezit hem
            roonRecord("r2", artist: "Solti", title: "Salome", album: "Strauss"),    // Plex niet
        ], albumTitle: "Strauss", fingerprint: "fpA", generation: run.generation)

        let rows = try await db.pool.read { db in
            try Row.fetchAll(db, sql: "SELECT id, source FROM tracks ORDER BY id")
        }
        XCTAssertEqual(rows.map { $0["id"] as String? }, ["plex::1", "r2"],
                       "de Roon-rij voor het nummer dat Plex bezit hoort niet geschreven te worden")
        XCTAssertEqual(rows.map { $0["source"] as String? }, ["plex", "roon"])
    }

    /// Het filter zit op TRACK-niveau, niet op album-niveau: een album dat Plex
    /// maar half dekt, krijgt de rest gewoon van Roon.
    func testPartiallyCoveredAlbumStillGetsItsRemainingTracksFromRoon() async throws {
        try await db.ingestPlexTracks([
            plex("1", artist: "A", title: "T1", album: "Al"),
            plex("2", artist: "A", title: "T2", album: "Al"),
        ])
        let run = try await db.beginSyncRun()
        try await db.replaceAlbumTracks((1...4).map {
            roonRecord("r\($0)", artist: "A", title: "T\($0)", album: "Al")
        }, albumTitle: "Al", fingerprint: "fpAl", generation: run.generation)

        let roon = try await db.pool.read { db in
            try String.fetchAll(db, sql: "SELECT id FROM tracks WHERE source='roon' ORDER BY id")
        }
        XCTAssertEqual(roon, ["r3", "r4"], "alleen de tracks die Plex NIET heeft")
    }

    // MARK: - Fase 4: direct afspelen

    func testParsePartKeysReadsTheNestedKeyPerRatingKey() {
        let keys = PlexClient.parsePartKeys([
            ["ratingKey": "174626",
             "Media": [["Part": [["key": "/library/parts/166227/1786173460/file.flac"]]]]],
            ["ratingKey": 112009,
             "Media": [["Part": [["key": "/library/parts/98008/1735043714/file.flac"]]]]],
            ["ratingKey": "999", "Media": [["Part": [[:] as [String: Any]]]]],   // geen key → weg
            ["Media": [["Part": [["key": "/x"]]]]],                              // geen rk → weg
        ])
        XCTAssertEqual(keys, [
            "174626": "/library/parts/166227/1786173460/file.flac",
            "112009": "/library/parts/98008/1735043714/file.flac",
        ])
    }

    /// De part-key moet zijn extensie houden: AVURLAsset leest het mediatype van
    /// het pad en snuffelt niet aan de inhoud — een kale id faalt met -12847.
    func testStreamURLKeepsThePathExtensionAndCarriesTheToken() throws {
        let client = PlexClient(baseURL: URL(string: "http://127.0.0.1:32400")!, token: "tok")
        let url = try XCTUnwrap(client.streamURL(partKey: "/library/parts/1/2/file.flac"))
        XCTAssertEqual(url.pathExtension, "flac")
        XCTAssertTrue(url.query?.contains("X-Plex-Token=tok") ?? false)
    }

    /// Een Qobuz-item is niet te pinnen, een gewoon bibliotheeknummer wel — en dat
    /// is nu een expliciet veld in plaats van afgeleid uit `streamURLOverride`.
    func testPinnabilityIsStatedNotInferredFromTheOverride() {
        let plexish = LocalPlaybackController.Track(
            id: "k", title: "T", artist: "A", album: "Al", imageKey: nil, durationSec: nil,
            streamURLOverride: URL(string: "http://plex/part.flac"))
        XCTAssertTrue(plexish.isPinnable, "een Plex-rij heeft een override én een bestand")

        let qobuz = LocalPlaybackController.Track(
            id: "k2", title: "T", artist: "A", album: "Al", imageKey: nil, durationSec: nil,
            streamURLOverride: URL(string: "https://cdn.qobuz/signed"), isPinnable: false)
        XCTAssertFalse(qobuz.isPinnable)
    }

    /// Bewijst dat een Plex-part echt audio levert, met range-support (dus seeken).
    func testLiveStreamURLReturnsSeekableAudio() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ROONSAGE_PLEX_LIVE"] == "1",
                          "opt-in: zet ROONSAGE_PLEX_LIVE=1")
        let token = try XCTUnwrap(PlexClient.localToken())
        let client = PlexClient(baseURL: URL(string: "http://127.0.0.1:32400")!, token: token)

        let found = try await client.musicSection()
        let section = try XCTUnwrap(found)
        var first: PlexClient.Track?
        try await client.allTracks(inSection: section.key, pageSize: 20) { page in
            if first == nil { first = page.first }
        }
        let seed = try XCTUnwrap(first)

        let parts = try await client.partKeys(ratingKeys: [seed.ratingKey])
        let partKey = try XCTUnwrap(parts[seed.ratingKey], "elke track hoort een part te hebben")
        let url = try XCTUnwrap(client.streamURL(partKey: partKey))

        var req = URLRequest(url: url)
        req.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let http = try XCTUnwrap(resp as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 206, "206 = range-support, dus seeken werkt")
        XCTAssertFalse(data.isEmpty)
        let type = http.value(forHTTPHeaderField: "Content-Type") ?? ""
        XCTAssertTrue(type.hasPrefix("audio/"), "verwacht audio/*, kreeg \(type)")
        print("[plex live] part \(partKey) → HTTP \(http.statusCode) \(type), \(data.count) bytes")
    }

    // MARK: - Formaat tonen

    func testPartInfoSummaryReadsLikePlexamp() {
        func info(_ codec: String?, _ depth: Int?, _ rate: Int?, _ br: Int?, _ ch: Int?) -> String {
            PlexClient.PartInfo(key: "/k", container: nil, codec: codec, bitDepth: depth,
                                samplingRate: rate, bitrate: br, channels: ch).summary
        }
        XCTAssertEqual(info("flac", 16, 44100, 893, 2), "FLAC 16/44,1 · 893 kbps")
        XCTAssertEqual(info("flac", 24, 96000, 2304, 2), "FLAC 24/96 · 2304 kbps",
                       "hele samplerates zonder decimaal")
        XCTAssertEqual(info("aac", nil, 44100, 256, 2), "AAC 44 kHz · 256 kbps")
        XCTAssertEqual(info("flac", 24, 96000, nil, 6), "FLAC 24/96 · 6ch")
        XCTAssertEqual(info(nil, nil, nil, nil, nil), "", "niets bekend = geen badge")
    }

    func testParsePartsReadsFormatFromMediaAndStream() {
        let parts = PlexClient.parseParts([[
            "ratingKey": "174626",
            "Media": [[
                "container": "flac", "audioCodec": "flac", "bitrate": 893, "audioChannels": 2,
                "Part": [[
                    "key": "/library/parts/166227/1786173460/file.flac",
                    "Stream": [["codec": "flac", "bitDepth": 16, "samplingRate": 44100, "channels": 2]],
                ]],
            ]],
        ]])
        let info = parts["174626"]
        XCTAssertEqual(info?.key, "/library/parts/166227/1786173460/file.flac")
        XCTAssertEqual(info?.bitDepth, 16, "bitdiepte zit op de STREAM, niet op Media")
        XCTAssertEqual(info?.samplingRate, 44100)
        XCTAssertEqual(info?.bitrate, 893)
        XCTAssertEqual(info?.summary, "FLAC 16/44,1 · 893 kbps")
    }

    // MARK: - Sonic Analysis (/nearest)

    func testParseNearestReadsHitsAndToleratesAMissingDistance() throws {
        let hits = try XCTUnwrap(PlexClient.parseNearest(["MediaContainer": ["Metadata": [
            ["ratingKey": "174626", "distance": 0.0],
            ["ratingKey": 90228, "distance": 0.167],      // getal i.p.v. string
            ["ratingKey": "99999"],                       // geen distance
            ["distance": 0.5],                            // geen ratingKey → weg
        ]]]))
        XCTAssertEqual(hits.map(\.ratingKey), ["174626", "90228", "99999"])
        XCTAssertEqual(hits[1].distance, 0.167, accuracy: 0.0001)
        XCTAssertEqual(hits[2].distance, 1, "zonder distance = maximaal ver, niet weggegooid")
    }

    func testParseNearestReturnsNilWhenTheEndpointChanged() {
        XCTAssertNil(PlexClient.parseNearest(["something": "else"]),
                     "nil betekent 'Plex antwoordde niet zoals verwacht' → caller valt terug")
        XCTAssertEqual(PlexClient.parseNearest(["MediaContainer": [:] as [String: Any]])?.count, 0,
                       "leeg is een echt antwoord, geen fout")
    }

    /// The endpoint is undocumented. This test is the canary: if a Plex update
    /// changes it, this fails and fase 2 falls back to RadioEngine as designed.
    func testLiveNearestEndpointStillAnswers() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ROONSAGE_PLEX_LIVE"] == "1",
                          "opt-in: zet ROONSAGE_PLEX_LIVE=1")
        let token = try XCTUnwrap(PlexClient.localToken())
        let client = PlexClient(baseURL: URL(string: "http://127.0.0.1:32400")!, token: token)

        let found = try await client.musicSection()
        let section = try XCTUnwrap(found)
        var seed: PlexClient.Track?
        try await client.allTracks(inSection: section.key, pageSize: 50) { page in
            if seed == nil { seed = page.first }
        }
        let s = try XCTUnwrap(seed)

        let hits = try await client.nearest(ratingKey: s.ratingKey, limit: 10)
        XCTAssertFalse(hits.isEmpty, "/nearest moet hits geven op een geanalyseerde track")
        // Gemeten 10/10 op de echte server: Plex laat de seed weg. Een distance
        // van 0 is dús een ANDER, identiek klinkend exemplaar — niet de seed.
        XCTAssertFalse(hits.contains { $0.ratingKey == s.ratingKey },
                       "Plex hoort de seed zelf niet terug te geven")
        let distances = hits.map(\.distance)
        XCTAssertEqual(distances, distances.sorted(), "afstanden horen oplopend te zijn")
        print("[plex live] /nearest op \(s.ratingKey): \(hits.count) hits, "
              + "afstand \(distances.first ?? -1)…\(distances.last ?? -1)")
    }

    func testTokenIsReadFromPreferencesXML() {
        let xml = #"<?xml version="1.0"?><Preferences MachineIdentifier="abc" PlexOnlineToken="s3cr3t-t0k3n" FriendlyName="mini" />"#
        XCTAssertEqual(PlexClient.attribute("PlexOnlineToken", in: xml), "s3cr3t-t0k3n")
        XCTAssertNil(PlexClient.attribute("NoSuchKey", in: xml))
    }

    // MARK: - Same file, another artist

    func testTrackFindsItsAnalysisByFileAndKeepsItAfterAnImport() async throws {
        let apache = plex("1", artist: "Frankie Valli", title: "Apache", album: "Sixties Hits", file: "/m/47 - Apache.flac")
        let own = plex("2", artist: "Wings", title: "Soily", album: "Wings", file: "/m/31 - Soily.flac")
        _ = try await db.ingestPlexTracks([apache, own])
        let shadows = TrackIdentity.matchKey(artist: "The Shadows", album: nil, title: "Apache")
        let wings = TrackIdentity.matchKey(artist: "Wings", album: nil, title: "Soily")
        try await db.pool.write { db in
            for key in [shadows, wings] { try db.execute(sql: "INSERT INTO track_audio_features (match_key, bpm) VALUES (?, 120)", arguments: [key]) }
            try db.execute(sql: "INSERT OR REPLACE INTO sync_state (key, value) VALUES ('features_synced_revision', 'r1')")
        }
        func keys() async throws -> [String] { try await db.pool.read { try String.fetchAll($0, sql: "SELECT match_key FROM tracks ORDER BY id") } }

        // Only the track without an analysis is asked about.
        let linked = try await db.linkTracksByFile { paths in
            XCTAssertEqual(paths, ["/m/47 - Apache.flac"])
            return ["/m/47 - Apache.flac": shadows]
        }
        XCTAssertEqual(linked, 1)
        var now = try await keys()
        XCTAssertEqual(now, [shadows, wings])

        _ = try await db.ingestPlexTracks([apache, own])
        now = try await keys()
        XCTAssertEqual(now, [shadows, wings], "an import must not undo the link")
        XCTAssertEqual(try db.syncStateValue(forKey: "features_synced_revision"), "r1")

        // Another file behind the same track: the link no longer counts. A new track asks for a new look.
        let other = plex("1", artist: "Frankie Valli", title: "Apache", album: "Sixties Hits", file: "/m/other.flac")
        _ = try await db.ingestPlexTracks([other, own, plex("3", artist: "X", title: "Y", album: "Z")])
        now = try await keys()
        XCTAssertEqual(now[0], TrackIdentity.matchKey(artist: "Frankie Valli", album: nil, title: "Apache"))
        XCTAssertNil(try db.syncStateValue(forKey: "features_synced_revision"))
    }

    func testLinkToAnAnalysisThatIsNotThereChangesNothing() async throws {
        _ = try await db.ingestPlexTracks([plex("1", artist: "A", title: "B", album: "C", file: "/m/1.flac")])
        let linked = try await db.linkTracksByFile { _ in ["/m/1.flac": "nobody"] }
        XCTAssertEqual(linked, 0)
    }
}
