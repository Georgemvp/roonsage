@testable import RoonSageCore
import XCTest

/// Who gets into a batch: every producer a chance, two sections, and no tip you just saw.
final class DiscoverySelectionTests: XCTestCase {

    private func item(_ artist: String, _ producer: String, similarity: Double? = nil, confidence: Double? = nil,
                      album: String? = nil, genres: [String] = []) -> WorkItem {
        WorkItem(kind: album == nil ? .artist : .album, artist: artist, album: album, year: nil, genres: genres,
                 sources: [SourceRef(producer: producer, similarity: similarity, aiConfidence: confidence)],
                 artistMbid: nil, releaseGroupMbid: nil, qobuzAlbumID: nil, imageURL: nil, releaseDate: nil, gapPriority: nil)
    }

    private func scored(_ artist: String, _ score: Double, _ section: RecommendationSection = .new, album: String? = nil,
                        producer: String = "deezer-related", shown: Date? = nil) -> DiscoveryPipeline.Scored {
        .init(item: item(artist, producer, album: album), score: score, dedup: "\(artist)|\(album ?? "")", section: section, lastShown: shown)
    }

    // MARK: Fair share

    func testAITipsSurviveMoreCandidatesThanPlaces() {
        // As it went on 2026-12-26: three producers with 40 candidates each and 90 places, the AI without a similarity.
        let items = (0..<40).map { item("gap \($0)", "gap-fill", similarity: 0.6, album: "a") }
            + (0..<40).map { item("rel \($0)", "artist-relationships", similarity: 0.55) }
            + (0..<40).map { item("deezer \($0)", "deezer-related", similarity: 0.9) }
            + (0..<15).map { item("ai \($0)", "ai-picks", confidence: 0.8) }
        let kept = DiscoveryPipeline.fairShare(items, cap: 90) { _ in false }
        XCTAssertEqual(kept.count, 90)
        XCTAssertEqual(kept.filter { $0.sources[0].producer == "ai-picks" }.count, 15)
        XCTAssertEqual(kept.filter { $0.sources[0].producer == "gap-fill" }.count, 25)
    }

    func testAgreementFirstAndSeenLast() {
        var both = item("Both", "a", similarity: 0.1); both.sources.append(SourceRef(producer: "b", similarity: 0.1))
        let kept = DiscoveryPipeline.fairShare([item("Seen", "a", similarity: 1), item("New", "a", similarity: 0.2), both], cap: 3) { $0.artist == "Seen" }
        XCTAssertEqual(kept.map(\.artist), ["Both", "New", "Seen"])
    }

    // MARK: Selection

    func testBothSectionsGetTheirShare() {
        let all = (0..<60).map { scored("mine \($0)", 0.9, .missing, album: "a") } + (0..<60).map { scored("new \($0)", 0.4) }
        let out = DiscoveryPipeline.select(all, maxItems: 40)
        XCTAssertEqual(out.filter { $0.section == .missing }.count, 16)
        XCTAssertEqual(out.filter { $0.section == .new }.count, 24)
    }

    func testAnEmptySectionLeavesItsPlacesToTheOther() {
        XCTAssertEqual(DiscoveryPipeline.select((0..<60).map { scored("m \($0)", 0.9, .missing, album: "a") }, maxItems: 40).count, 40)
        XCTAssertEqual(DiscoveryPipeline.select((0..<60).map { scored("n \($0)", 0.9) }, maxItems: 40).count, 40)
    }

    func testNoMoreThanTwoTipsFromOneSeed() {
        // As it went on 2026-12-26: five of the 24 new artists were neighbours of Eric Carmen.
        func from(_ seed: String, _ n: Int) -> [DiscoveryPipeline.Scored] {
            (0..<n).map { var s = scored("\(seed) \($0)", 0.9 - Double($0) / 100); s.item.sources[0].seeds = [seed]; return s }
        }
        let out = DiscoveryPipeline.select(from("Eric Carmen", 6) + (0..<10).flatMap { from("seed \($0)", 1) }, maxItems: 40)
        XCTAssertEqual(out.filter { $0.item.artist.hasPrefix("Eric Carmen") }.map(\.item.artist), ["Eric Carmen 0", "Eric Carmen 1"])
        XCTAssertEqual(out.count, 12)
        // A thin section takes them anyway.
        XCTAssertEqual(DiscoveryPipeline.select(from("Eric Carmen", 6), maxItems: 40).count, 6)
    }

    func testTheAlbumWithMostFansWhateverTheEdition() {
        let albums = [("new", "Angels in the Snow (Reimagined)"), ("fav", "Have You Never Been Mellow"), ("old", "Physical")]
            .map { MusicBrainzDiscoveryClient.MBReleaseGroup(mbid: $0.0, title: $0.1, primaryType: "Album", firstReleaseDate: nil) }
        let order = GapFillProducer.order(albums, byTitles: ["Greatest Hits", "Physical (Deluxe Edition) (Remastered 2021)", "Have You Never Been Mellow"])
        XCTAssertEqual(GapFillProducer.mostLoved(albums, order: order).map(\.mbid), ["old", "fav", "new"])
    }

    func testOneTipPerArtist() {
        let out = DiscoveryPipeline.select([scored("Queen", 0.9, .missing, album: "Jazz"), scored("Queen", 0.8, .missing, album: "Hot Space")], maxItems: 40)
        XCTAssertEqual(out.map(\.item.album), ["Jazz"])
    }

    func testSeenTipsOnlyFillAThinSectionOldestFirst() {
        let day = Date(timeIntervalSince1970: 1_798_000_000)
        let seen = (0..<20).map { scored("seen \($0)", 0.99, shown: day.addingTimeInterval(Double(-$0) * 86400)) }
        let plenty = DiscoveryPipeline.select(seen + (0..<30).map { scored("fresh \($0)", 0.4) }, maxItems: 40)
        XCTAssertTrue(plenty.allSatisfy { $0.lastShown == nil })
        let thin = DiscoveryPipeline.select(seen + [scored("fresh", 0.4)], maxItems: 40)
        XCTAssertEqual(thin.count, 8)
        XCTAssertEqual(thin.prefix(2).map(\.item.artist), ["fresh", "seen 19"])
    }

    func testFreshAlbumIsNotLostToASeenOneOfTheSameArtist() {
        let out = DiscoveryPipeline.select([scored("Queen", 0.9, .missing, album: "Jazz", shown: Date()), scored("Queen", 0.5, .missing, album: "Hot Space")], maxItems: 40)
        XCTAssertEqual(out.map(\.item.album), ["Hot Space"])
    }

    // MARK: Where to search from

    func testHalfOfTheSeedsMoveOnEveryDay() {
        let top = (0..<20).map { "top \($0)" }, liked = ["Abba", "Air"]
        func seeds(_ day: Int) -> [String] { DiscoverySeeds(topArtists: top, likedArtists: liked, dislikedArtists: ["Top 1"], rotation: day).expansionSeeds(8) }
        XCTAssertEqual(Array(seeds(0).prefix(4)), ["top 0", "top 2", "top 3", "top 4"], "what you play now, without the disliked one")
        XCTAssertEqual(seeds(0).suffix(4), ["Abba", "Air", "top 5", "top 6"])
        XCTAssertEqual(seeds(0).prefix(4), seeds(1).prefix(4))
        XCTAssertTrue(Set(seeds(0).suffix(4)).isDisjoint(with: seeds(1).suffix(4)))
        XCTAssertEqual(Set((0..<10).flatMap(seeds)).count, 21, "everything gets its turn")
        XCTAssertEqual(DiscoverySeeds(topArtists: ["A", "B"]).expansionSeeds(8), ["A", "B"])
        XCTAssertEqual(DiscoverySeeds().expansionSeeds(8), [])
    }

    func testShownIsFoundByNameAndByID() {
        let seeds = DiscoverySeeds(shown: ["artist|mbid-1", "album|queen|jazz"])
        XCTAssertTrue(seeds.wasShown(kind: .artist, artist: "Whoever", artistMbid: "mbid-1"))
        XCTAssertTrue(seeds.wasShown(kind: .album, artist: "Queen", album: "Jazz", releaseGroupMbid: "rg"))
        XCTAssertFalse(seeds.wasShown(kind: .album, artist: "Queen", album: "The Game"))
    }

    func testMostLovedAlbumFirst() {
        let albums = ["new", "middle", "old"].map { MusicBrainzDiscoveryClient.MBReleaseGroup(mbid: $0, title: $0) }
        XCTAssertEqual(GapFillProducer.mostLoved(albums, order: ["live", "old", "middle"]).map(\.mbid), ["old", "middle", "new"])
        XCTAssertEqual(GapFillProducer.mostLoved(albums, order: []).map(\.mbid), ["new", "middle", "old"])
    }

    // MARK: Learning

    private func vote(_ liked: Bool, _ producer: String, _ genre: String) -> DatabaseManager.DiscoveryVote {
        .init(artist: "x", section: .new, genres: [genre], producers: [producer], liked: liked)
    }

    func testOneThumbNudgesAndManyDecide() {
        XCTAssertEqual(RoonClient.producerRates([vote(false, "ai-picks", "rock")])["ai-picks"] ?? 0, 1.0 / 3, accuracy: 1e-9)
        let many = (0..<18).map { _ in vote(true, "ai-picks", "rock") }
        XCTAssertEqual(RoonClient.producerRates(many)["ai-picks"] ?? 0, 0.95, accuracy: 1e-9)
        let genres = RoonClient.genreRates(["rock": (approve: 0.05, strongNeg: 0.95)], votes: many)
        XCTAssertEqual(genres["rock"]?.approve ?? 0, 0.5, accuracy: 1e-9)
        XCTAssertTrue(RoonClient.producerRates([]).isEmpty)
    }

    func testTurningDownAnArtistTakesTheAlbumsAlong() {
        let c = DiscoveryFilterContext(rejections: ["artist|nickelback": RejectionInfo(rejectedAt: Date(), permanent: true)])
        XCTAssertEqual(DiscoveryFilter.rejectReason(kind: .album, artist: "Nickelback", album: "Curb", dedupKey: "album|rg", score: 1, context: c), .blocked)
    }

    // MARK: Fragment

    private func row(_ artist: String, _ album: String, _ rank: Int, preview: String = "https://cdnt-preview.dzcdn.net/a.mp3") -> [String: Any] {
        ["title": "\(album) \(rank)", "rank": rank, "preview": preview, "artist": ["name": artist], "album": ["title": album]]
    }

    func testFragmentIsOfThisArtistAndAlbum() {
        let rows = [row("Mike", "Living Years", 99), row("Mike & The Mechanics", "Hits", 50),
                    row("Mike & The Mechanics", "Living Years (Deluxe Edition)", 10), row("Mike & The Mechanics", "Living Years", 90, preview: "")]
        XCTAssertEqual(RelatedArtistsClient.bestFragment(rows, artist: "Mike & the Mechanics", album: "Living Years")?.title, "Living Years (Deluxe Edition) 10")
        XCTAssertEqual(RelatedArtistsClient.bestFragment(rows, artist: "Mike & the Mechanics", album: nil)?.title, "Hits 50")
        XCTAssertNil(RelatedArtistsClient.bestFragment(rows, artist: "Genesis", album: nil))
        // The subtitle is written differently everywhere; two short titles that merely start the same are not one album.
        XCTAssertTrue(RelatedArtistsClient.startsAlike("Tales Of Mystery And Imagination (Edgar Allan Poe) (1987 Remix)",
                                                       "Tales of Mystery and Imagination: Edgar Allan Poe"))
        XCTAssertFalse(RelatedArtistsClient.startsAlike("Love", "Love Over Gold"))
    }

    // MARK: Memory in the database

    func testBatchIsRememberedAfterItIsPruned() async throws {
        let db = try DatabaseManager(url: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).db"))
        func batch(_ album: String) -> [DatabaseManager.StoredRecommendation] {
            [.init(kind: .album, artist: "Queen", album: album, releaseGroupMbid: "rg-\(album)", score: 0.5, components: ScoreComponents(),
                   sources: [SourceRef(producer: "gap-fill", seeds: ["Queen"])], genres: ["rock"], dedupKey: "album|rg-\(album)",
                   section: .missing, explanation: "Omdat.")]
        }
        try await db.storeRecommendationBatch(batch("Jazz"), trigger: "t", tasteSig: nil)
        try await db.storeRecommendationBatch(batch("The Game"), trigger: "t", tasteSig: nil)
        try await db.pruneOldBatches(keeping: 1)
        let tips = try await db.shownTips(since: Date().addingTimeInterval(-60))
        XCTAssertEqual(Set(tips.map(\.nameKey)), ["album|queen|jazz", "album|queen|the game"])
        let none = try await db.shownTips(since: Date().addingTimeInterval(60))
        XCTAssertTrue(none.isEmpty)

        let latest = try await db.latestRecommendationItems()
        let first = try XCTUnwrap(latest.first)
        XCTAssertEqual(first.dto.section, .missing)
        XCTAssertEqual(first.explanation, "Omdat.")
        XCTAssertEqual(first.sources.first?.seeds, ["Queen"])
        try await db.recordDiscoveryVote(first, liked: true)
        try await db.recordDiscoveryVote(first, liked: false)     // changed your mind
        let votes = try await db.discoveryVotes()
        XCTAssertEqual(votes.map(\.liked), [false])
        XCTAssertEqual(votes.first?.producers, ["gap-fill"])
    }
}
