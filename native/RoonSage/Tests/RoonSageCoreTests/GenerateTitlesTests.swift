import XCTest
@testable import RoonSageCore

/// "Leuke muziek uit kinderfilms": the category lives in world knowledge, not in
/// metadata. The analysis lists concrete works; they are matched OR-wise against
/// title/artist/album, so one hit per work is enough.
final class GenerateTitlesTests: XCTestCase {
    private var dbURL: URL!
    private var db: DatabaseManager!

    override func setUpWithError() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("roonsage-titles-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dbURL = dir.appendingPathComponent("library.db")
        db = try DatabaseManager(url: dbURL)
    }

    override func tearDownWithError() throws {
        db = nil
        if let dir = dbURL?.deletingLastPathComponent() { try? FileManager.default.removeItem(at: dir) }
    }

    private func track(_ id: String, _ title: String, _ artist: String, album: String) -> TrackRecord {
        TrackRecord(id: id, title: title, artist: artist, album: album, albumKey: "ak-\(album)", year: 2000,
                    matchKey: "\(artist)|\(title)".lowercased())
    }

    func testWorkTitlesAreCleanedAndWildcardsEscaped() {
        XCTAssertEqual(DatabaseManager.workTitles([" Toy Story ", "toy story", "X", ""]), ["toy story"])
        XCTAssertEqual(DatabaseManager.likeEscaped("100% _x"), "100\\% \\_x")
    }

    func testShortTitleDoesNotMatchWordsInsideOtherAlbums() async throws {
        try await db.upsertTracks([
            track("1", "Married Life", "Michael Giacchino", album: "Up (Original Motion Picture Soundtrack)"),
            track("2", "Uprising", "Muse", album: "The Resistance"),
            track("3", "Waking Up", "OneRepublic", album: "Waking Up"),
            track("4", "Hurry Up", "M83", album: "Hurry Up, We're Dreaming."),
            track("5", "Hold On", "Wilson Phillips", album: "Upside Down"),
            track("7", "Airportman", "R.E.M.", album: "Up"),
            track("8", "Up All Night", "Take That", album: "Up All Night"),
            track("6", "Le Festin (From \"Up\"/Soundtrack Version)", "Camille", album: "Pixar Hits"),
        ])
        var opts = DatabaseManager.FilterOptions()
        opts.titlesAny = ["Up"]
        opts.excludeLive = false
        let hits = try await db.filterTracks(options: opts)
        XCTAssertEqual(Set(hits.map(\.id)), ["1", "6"], "the Up album and a track quoting \"Up\" — not Uprising, Waking Up, Hurry Up, Upside Down, R.E.M.'s Up or Up All Night")
    }

    func testTitlesFindSoundtracksByAlbumWhateverTheirGenre() async throws {
        try await db.upsertTracks([
            track("1", "Le Festin", "Camille", album: "Ratatouille (Original Motion Picture Soundtrack)"),
            track("2", "You'll Be In My Heart", "Phil Collins", album: "Tarzan (Soundtrack)"),
            track("3", "My Heart Will Go On", "Céline Dion", album: "Titanic"),
            track("4", "Flying", "John Williams", album: "E.T. The Extra-Terrestrial"),
            track("5", "The Ecstasy of Gold", "Ennio Morricone", album: "The Good, the Bad and the Ugly"),
        ])
        var opts = DatabaseManager.FilterOptions()
        opts.titlesAny = ["Ratatouille", "Tarzan", "E.T. The Extra-Terrestrial", "Toy Story"]
        opts.excludeLive = false
        let hits = try await db.filterTracks(options: opts)
        XCTAssertEqual(Set(hits.map(\.id)), ["1", "2", "4"], "Titanic and Morricone are film music, not children's films")
    }

    func testEmptyTitlesDoNotConstrain() async throws {
        try await db.upsertTracks([track("1", "A", "B", album: "C")])
        var opts = DatabaseManager.FilterOptions()
        opts.excludeLive = false
        let hits = try await db.filterTracks(options: opts)
        XCTAssertEqual(hits.count, 1)
    }

    func testRequestFiltersCarryTitles() {
        var f = RoonClient.RequestFilters(genres: ["Stage & Screen"])
        XCTAssertFalse(f.isEmpty)
        f = RoonClient.RequestFilters()
        f.titles = ["Frozen"]
        XCTAssertFalse(f.isEmpty, "a request that only names works is not an empty request")
    }
}

final class RequestFiltersCodingTests: XCTestCase {
    func testOlderPayloadWithoutTitlesStillDecodes() throws {
        let old = #"{"genres":["Jazz"],"decades":[1960],"keywords":"","tags":[],"moods":[],"activities":[]}"#
        let f = try JSONDecoder().decode(RoonClient.RequestFilters.self, from: Data(old.utf8))
        XCTAssertEqual(f.genres, ["Jazz"])
        XCTAssertEqual(f.titles, [])
    }

    func testTitlesRoundTrip() throws {
        var f = RoonClient.RequestFilters(genres: ["Stage & Screen"])
        f.titles = ["Toy Story", "Frozen"]
        let back = try JSONDecoder().decode(RoonClient.RequestFilters.self, from: JSONEncoder().encode(f))
        XCTAssertEqual(back.titles, ["Toy Story", "Frozen"])
    }
}
