@testable import RoonSageCore
import XCTest

/// The reason on a card says only what the run knows.
final class DiscoveryReasonTests: XCTestCase {

    private let listening = DiscoveryReason.Listening(month: ["dire straits": 25, "queen": 2], total: ["dire straits": 900, "chris rea": 62])

    private func text(_ kind: RecommendationKind, _ artist: String, _ sources: [SourceRef], familiar: Bool = false) -> String {
        DiscoveryReason.text(kind: kind, artist: artist, sources: sources, soundsFamiliar: familiar, listening: listening)
    }

    private func text(_ sources: [SourceRef], familiar: Bool = false) -> String { text(.artist, "J.J. Cale", sources, familiar: familiar) }

    func testNamesTheArtistThatLedHereWithTheRealCount() {
        XCTAssertEqual(text([SourceRef(producer: "deezer-related", seeds: ["Dire Straits"])]),
                       "Verwant aan Dire Straits, die je deze maand 25 keer draaide.")
        XCTAssertEqual(text([SourceRef(producer: "deezer-related", seeds: ["Chris Rea"])]), "Verwant aan Chris Rea, die je al 62 keer draaide.")
        XCTAssertEqual(text([SourceRef(producer: "deezer-related", seeds: ["Queen"])]), "Verwant aan Queen.", "twice is not much")
    }

    func testMostPlayedOfSeveralGetsTheCount() {
        XCTAssertEqual(text([SourceRef(producer: "deezer-related", seeds: ["Queen", "Chris Rea", "Dire Straits", "dire straits"])]),
                       "Verwant aan Chris Rea en Dire Straits, die je deze maand 25 keer draaide.")
    }

    func testSeveralSourcesAndSound() {
        XCTAssertEqual(text([SourceRef(producer: "deezer-related", seeds: ["Queen"]), SourceRef(producer: "ai-picks")], familiar: true),
                       "Verwant aan Queen. Twee bronnen kwamen hierop uit. Klinkt als wat je vaak draait.")
    }

    func testMissingAlbumAndBand() {
        XCTAssertEqual(text(.album, "Dire Straits", [SourceRef(producer: "gap-fill", seeds: ["Dire Straits"])]),
                       "Je draaide deze maand 25 keer Dire Straits, maar dit album heb je nog niet.")
        XCTAssertEqual(text(.album, "Queen", [SourceRef(producer: "gap-fill")]), "Je hebt muziek van Queen, maar dit album nog niet.")
        XCTAssertEqual(text([SourceRef(producer: "artist-relationships", seeds: ["Queen"], relation: DiscoveryReason.Relation.memberOf)]), "Lid van Queen.")
    }

    func testNeverEmptyWithoutFacts() {
        XCTAssertEqual(text([]), "Past bij wat je draait.")
        XCTAssertEqual(text([SourceRef(producer: "ai-picks")]), "Tip van de AI op basis van wat je draait.")
        // A batch from before the seeds were stored.
        XCTAssertFalse(text([SourceRef(producer: "deezer-related")]).isEmpty)
    }

    func testOldSourcesStillDecode() throws {
        let old = Data(#"[{"producer":"gap-fill","similarity":0.6}]"#.utf8)
        XCTAssertNil(try JSONDecoder().decode([SourceRef].self, from: old).first?.seeds)
        XCTAssertNil(try JSONDecoder().decode(ScoreComponents.self, from: JSONEncoder().encode(ScoreComponents())).sonicFit)
    }
}
