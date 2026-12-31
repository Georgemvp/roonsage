import AudioAnalysis
import GRDB
import XCTest
@testable import RoonSageCore

/// The Enrichment page: which source found what for an artist, album or song.
final class EnrichmentBrowserTests: XCTestCase {
    private var dir: URL!
    private var db: DatabaseManager!
    private var router: UnifiedAPIRouter!
    private var savedMode: Any?
    private var savedPath: Any?
    private let at = "2026-12-29T10:00:00Z"

    override func setUpWithError() throws {
        // The settings of the Mac the tests run on stay as they are.
        savedMode = UserDefaults.standard.object(forKey: "enrichment_mode")
        savedPath = UserDefaults.standard.object(forKey: "enrichment_storage_path")
        UserDefaults.standard.removeObject(forKey: "enrichment_storage_path")
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("roonsage-enrich-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        db = try DatabaseManager(url: dir.appendingPathComponent("library.db"))
        router = UnifiedAPIRouter(
            database: db, runLog: RunLogStore(directoryURL: dir.appendingPathComponent("logs", isDirectory: true)), plexClient: { nil })
    }

    override func tearDownWithError() throws {
        for (key, value) in [("enrichment_mode", savedMode), ("enrichment_storage_path", savedPath)] {
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        router = nil; db = nil
        try? FileManager.default.removeItem(at: dir)
    }

    private func add(_ n: Int, _ artist: String, _ album: String, _ title: String) async throws {
        try await db.pool.write { db in
            try db.execute(sql: """
                INSERT INTO tracks (id, title, artist, album, album_key, is_live, match_key, source) VALUES (?, ?, ?, ?, ?, 0, ?, 'plex')
                """, arguments: ["plex::\(n)", title, artist, album, "plex::a\(album)", TrackIdentity.matchKey(artist: artist, album: nil, title: title)])
        }
    }

    private func ask(_ method: String, _ path: String, _ query: [String: String] = [:], body: [String: Any]? = nil) async throws -> (String, [String: Any]) {
        var parts = URLComponents()
        parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        let data = try body.map { try JSONSerialization.data(withJSONObject: $0) } ?? Data()
        let answer = await router.handle(method: method, path: path, target: "\(path)?\(parts.percentEncodedQuery ?? "")", body: data)
        let r = try XCTUnwrap(answer)
        return (r.0, try XCTUnwrap(JSONSerialization.jsonObject(with: r.1) as? [String: Any]))
    }

    private func titles(_ query: [String: String]) async throws -> [String] {
        let (status, page) = try await ask("GET", "/api/enrichment/items", query)
        XCTAssertEqual(status, "200 OK")
        return try XCTUnwrap(page["items"] as? [[String: Any]]).compactMap { $0["title"] as? String }
    }

    private func source(_ id: String, _ item: [String: Any]) throws -> [String: Any] {
        try XCTUnwrap((item["sources"] as? [[String: Any]])?.first { $0["id"] as? String == id }, id)
    }

    func testListTellsFoundFromNothingFoundFromNeverAsked() async throws {
        try await add(1, "Zoé Lindqvist", "First Light", "Harbour")
        try await add(2, "The Paper Kites Club", "Fold", "Crease")
        try await add(3, "Nobody Yet", "Silence", "Hush")
        try await add(4, "Various Artists", "Party", "Dance")
        await db.upsertArtistEnrichment(ArtistEnrichment(artistKey: "zoe lindqvist", artistName: "Zoé Lindqvist", mbid: "mb-1", mbFetchedAt: at))
        await db.upsertArtistEnrichment(ArtistEnrichment(
            artistKey: "the paper kites club", artistName: "The Paper Kites Club", mbFetchedAt: "2026-12-30T10:00:00Z"))
        // Wikipedia keeps the accent in its key, and still belongs to the same artist.
        await db.saveEnrichmentEditorial(entityType: "dj_artist", entityKey: "zoé lindqvist", kind: "nl", editorial: Editorial(body: "Een zangeres.", source: "Wikipedia"))

        let (_, page) = try await ask("GET", "/api/enrichment/items", ["kind": "artist"])
        let counts = try XCTUnwrap(page["counts"] as? [String: Int])
        XCTAssertEqual(counts, ["all": 3, "found": 1, "empty": 1, "missing": 1])
        let items = try XCTUnwrap(page["items"] as? [[String: Any]])
        let zoe = try XCTUnwrap(items.first { $0["title"] as? String == "Zoé Lindqvist" })
        XCTAssertEqual(zoe["sources"] as? [String: String], [
            "musicbrainz": "found", "wikipedia": "found", "deezer": "missing", "audiodb": "missing", "lastfm": "missing"])
        XCTAssertEqual(zoe["wiki_key"] as? String, "zoé lindqvist")
        XCTAssertEqual(items.last?["title"] as? String, "Nobody Yet", "never looked up has no date and comes last")

        let missing = try await titles(["kind": "artist", "state": "missing"])
        XCTAssertEqual(missing, ["Nobody Yet"])
        let empty = try await titles(["kind": "artist", "state": "empty", "source": "musicbrainz"])
        XCTAssertEqual(empty, ["The Paper Kites Club"])
        let withoutAccent = try await titles(["kind": "artist", "q": "zoe"])
        XCTAssertEqual(withoutAccent, ["Zoé Lindqvist"])
        let onlySigns = try await titles(["kind": "artist", "q": "!!"])
        XCTAssertEqual(onlySigns, [])
    }

    func testPagesFollowEachOther() async throws {
        for n in 1...5 { try await add(n, "Artist \(n)", "Album \(n)", "Song \(n)") }
        let first = try await titles(["kind": "album", "sort": "name", "limit": "2"])
        let last = try await titles(["kind": "album", "sort": "name", "limit": "2", "offset": "4"])
        XCTAssertEqual(first, ["Album 1", "Album 2"])
        XCTAssertEqual(last, ["Album 5"])
    }

    func testSongShowsEveryStoredValueWithItsTranslation() async throws {
        try await add(1, "Zoé Lindqvist", "First Light", "Harbour")
        let story = "She wrote this song on the ferry home, on the back of a ticket."
        await db.upsertSongEnrichment(SongEnrichment(
            songKey: "zoe lindqvist|harbour", artistName: "Zoé Lindqvist", songTitle: "Harbour", geniusSongID: 7,
            geniusDescription: story, geniusReleaseDate: "2001-02-03", geniusRecordingLocation: nil,
            geniusProducers: ["A. Producer"], geniusWriters: [], geniusRelations: [], geniusFetchedAt: at))
        await db.saveEnrichmentEditorial(entityType: "dj_tr_nl", entityKey: EditorialTranslator.cacheKey(for: story), kind: "nl",
                                         editorial: Editorial(body: "Ze schreef dit lied op de veerboot.", source: "Apple Intelligence"))
        await db.saveEnrichmentEditorial(entityType: "dj_song", entityKey: "zoé lindqvist|harbour", kind: "nl", editorial: nil)
        let matchKey = TrackIdentity.matchKey(artist: "Zoé Lindqvist", album: nil, title: "Harbour")
        await db.upsertTrackLyricTheme(TrackLyricTheme(matchKey: matchKey, themes: ["sea"], mood: "calm", summaryNL: "Over de zee.", summaryEN: "About the sea."))
        try await db.pool.write { try $0.execute(sql: "INSERT INTO track_mb_genres (match_key, genre) VALUES (?, 'folk')", arguments: [matchKey]) }

        let list = try await ask("GET", "/api/enrichment/items", ["kind": "song"]).1
        let row = try XCTUnwrap((list["items"] as? [[String: Any]])?.first)
        XCTAssertEqual(row["sources"] as? [String: String], ["genius": "found", "wikipedia": "empty", "lyrics": "found"])

        let (status, item) = try await ask("GET", "/api/enrichment/item", ["kind": "song", "artist": "Zoé Lindqvist", "title": "Harbour", "lang": "nl"])
        XCTAssertEqual(status, "200 OK")
        let genius = try source("genius", item)
        XCTAssertEqual(genius["fetched_at"] as? String, at)
        let fields = try XCTUnwrap(genius["fields"] as? [[String: Any]])
        XCTAssertEqual(fields.compactMap { $0["id"] as? String }, ["description", "release_date", "producers"], "what is not there is left out")
        XCTAssertEqual(fields.first?["value"] as? String, story)
        XCTAssertEqual(fields.first?["dutch"] as? String, "Ze schreef dit lied op de veerboot.")
        XCTAssertEqual(try source("wikipedia", item)["state"] as? String, "empty")
        let themes = try XCTUnwrap(try source("lyrics", item)["fields"] as? [[String: Any]])
        XCTAssertEqual(themes.last?["value"] as? String, "Over de zee.")
        XCTAssertEqual(try source("genres", item)["state"] as? String, "found")
    }

    func testSlashStaysInsideTheWikipediaTitle() {
        XCTAssertEqual(WikipediaClient.encodedTitle("AC/DC"), "AC%2FDC")
        XCTAssertEqual(WikipediaClient.encodedTitle("Simon & Garfunkel"), "Simon_&_Garfunkel")
    }

    func testBandWithASlashKeepsItsNameAndItsThemes() async throws {
        try await add(1, "AC/DC", "High Voltage", "Jailbreak")
        await db.upsertSongEnrichment(SongEnrichment(
            songKey: "ac dc|jailbreak", artistName: "AC/DC", songTitle: "Jailbreak", geniusSongID: 7, geniusDescription: nil,
            geniusReleaseDate: nil, geniusRecordingLocation: nil, geniusProducers: [], geniusWriters: [], geniusRelations: [], geniusFetchedAt: at))
        await db.upsertTrackLyricTheme(TrackLyricTheme(
            matchKey: TrackIdentity.matchKey(artist: "AC/DC", album: nil, title: "Jailbreak"), themes: ["escape"], mood: "wild", summaryNL: nil, summaryEN: nil))

        let artists = try await titles(["kind": "artist"])
        XCTAssertEqual(artists, ["AC/DC"])
        let list = try await ask("GET", "/api/enrichment/items", ["kind": "song"]).1
        let songs = try XCTUnwrap(list["items"] as? [[String: Any]])
        XCTAssertEqual(songs.count, 1)
        XCTAssertEqual(songs.first?["sources"] as? [String: String], ["genius": "found", "wikipedia": "missing", "lyrics": "found"])
        let (_, item) = try await ask("GET", "/api/enrichment/item", ["kind": "song", "artist": "AC/DC", "title": "Jailbreak"])
        XCTAssertEqual(try source("genius", item)["state"] as? String, "found")
        XCTAssertEqual(try source("lyrics", item)["state"] as? String, "found")
    }

    func testCompilationIsNotOfferedForFetching() async throws {
        let (_, item) = try await ask("GET", "/api/enrichment/item", ["kind": "album", "artist": "Zoé Lindqvist", "title": "Greatest Hits"])
        XCTAssertEqual(item["can_fetch"] as? Bool, false)
        XCTAssertEqual(try source("musicbrainz", item)["blocked"] as? String, "collection")
    }

    func testRefusesWhatItCannotAnswer() async throws {
        let kind = try await ask("GET", "/api/enrichment/items", ["kind": "label"]).0
        XCTAssertEqual(kind, "400 Bad Request")
        let title = try await ask("GET", "/api/enrichment/item", ["kind": "song", "artist": "Zoé Lindqvist"]).0
        XCTAssertEqual(title, "400 Bad Request")
        UserDefaults.standard.set("off", forKey: "enrichment_mode")
        let off = try await ask("POST", "/api/enrichment/item", body: ["kind": "artist", "artist": "Zoé Lindqvist"]).0
        XCTAssertEqual(off, "409 Conflict")
    }

    func testReadsFromASeparateDatabase() async throws {
        UserDefaults.standard.set(dir.appendingPathComponent("elsewhere.db").path, forKey: "enrichment_storage_path")
        await db.upsertAlbumEnrichment(AlbumEnrichment(
            albumKey: "zoe lindqvist|first light", artistName: "Zoé Lindqvist", albumTitle: "First Light", discogsReleaseID: 9, discogsFetchedAt: at))
        let found = try await titles(["kind": "album", "source": "discogs", "state": "found"])
        XCTAssertEqual(found, ["First Light"])
        let inLibraryFile = try await db.pool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM album_enrichment") }
        XCTAssertEqual(inLibraryFile, 0)
        await EnrichmentStore.shared.reset()
    }
}
