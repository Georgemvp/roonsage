import AudioAnalysis
@testable import RoonSageCore
import XCTest

/// What the enrichment adds to a mix, and the choice the mix of the day makes.
final class MixKnowledgeTests: XCTestCase {
    private typealias Day = DutchSeasons.DayDate

    private func pool(_ count: Int = 40, themes: Bool = false) -> [UnifiedTrackMeta] {
        (1...count).map { UnifiedTrackMeta(id: "plex::\($0)", title: "Song \($0)", artist: "Band \($0)", album: "Album \($0)", matchKey: "band \($0)\u{1f}song \($0)") }
    }

    private func hook(_ day: Day, _ pool: [UnifiedTrackMeta], _ know: MixKnowledge, rainy: Bool = false) -> DayMix.Hook? {
        DayMix.hook(day: day, pool: pool, know: know, albums: know.albums(of: pool), rainy: rainy, count: 10, dutch: true)
    }

    func testAlbumsFromThisWeekAcrossNewYear() throws {
        var know = MixKnowledge()
        for i in 1...40 { know.albums["band \(i)|album \(i)"] = .init(released: i <= 30 ? "1976-01-02" : "1976-06-02") }
        let hit = try XCTUnwrap(hook(Day(year: 2026, month: 12, day: 30), pool(), know))
        XCTAssertEqual(hit.label, "Uitgekomen in deze week")
        XCTAssertEqual(hit.tracks.count, 30)
        XCTAssertEqual(hit.notes["plex::1"], "album out 2 January 1976, 50 years ago")
        XCTAssertNil(hook(Day(year: 2026, month: 3, day: 1), pool(), know), "nothing came out then")
    }

    func testFirstOfJanuaryAndLooseYearsAreNotADay() {
        var know = MixKnowledge()
        for i in 1...40 { know.albums["band \(i)|album \(i)"] = .init(released: i <= 20 ? "1976-01-01" : "1976") }
        XCTAssertNil(hook(Day(year: 2027, month: 1, day: 1), pool(), know))
    }

    func testNationalDayPicksItsOwnArtists() throws {
        var know = MixKnowledge()
        for i in 1...40 { know.countries["band \(i)"] = i <= 25 ? "NL" : "GB" }
        let kings = try XCTUnwrap(hook(Day(year: 2026, month: 4, day: 27), pool(), know))
        XCTAssertEqual(kings.label, "Uit Nederland")
        XCTAssertEqual(kings.tracks.count, 25)
        XCTAssertNil(hook(Day(year: 2026, month: 4, day: 26), pool(), know), "the day before is an ordinary day")
    }

    func testThemeFollowsTheDay() throws {
        var know = MixKnowledge()
        for i in 1...40 { know.themes["band \(i)\u{1f}song \(i)"] = i <= 25 ? ["vrijheid"] : ["liefde"] }
        XCTAssertEqual(try XCTUnwrap(hook(Day(year: 2026, month: 5, day: 5), pool(), know)).label, "Over vrijheid en vrede")
        XCTAssertNil(hook(Day(year: 2026, month: 2, day: 14), pool(), know), "fifteen songs are too few for a choice of ten")
        XCTAssertTrue(DayMix.themeSets(day: Day(year: 2026, month: 11, day: 4), rainy: true).contains(["troost", "thuis", "warmte"]))
    }

    func testThemeOfTheLastDaysWaits() throws {
        var know = MixKnowledge()
        for i in 1...40 { know.themes["band \(i)\u{1f}song \(i)"] = i <= 20 ? ["vriendschap"] : ["droom"] }
        let day = Day(year: 2026, month: 11, day: 4)
        func label(_ recent: Set<String>) -> String? {
            DayMix.hook(day: day, pool: pool(), know: know, albums: [:], rainy: false, count: 10, dutch: true, recent: recent)?.label
        }
        let first = try XCTUnwrap(label([])), second = try XCTUnwrap(label([first]))
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(label([first, second]), first, "with nothing else left it may come back")
    }

    func testThemesNearlyEverySongHasSayNothing() {
        let raw = Dictionary(uniqueKeysWithValues: (1...60).map { ("a\($0)\u{1f}s", $0 <= 10 ? ["verlangen", "thuis"] : ["verlangen"] as Set) })
        let kept = MixKnowledge.telling(raw)
        XCTAssertEqual(kept.count, 10)
        XCTAssertEqual(kept["a1\u{1f}s"], ["thuis"])
    }

    func testYearsNobodyGaveAreLeftOut() {
        let text = "'Harbour' opent zacht. Het verscheen in 1984. Daarna volgt 'Crease' uit 1976."
        XCTAssertEqual(MixKnowledge.withoutInventedYears(text, given: "Crease (1976)"), "'Harbour' opent zacht. Daarna volgt 'Crease' uit 1976.")
        XCTAssertEqual(MixKnowledge.withoutInventedYears("Geen jaar.", given: ""), "Geen jaar.")
    }

    func testFactNamesOnlyWhatIsStored() {
        var know = MixKnowledge()
        know.songs["band 1|song 1"] = .init(recordedAt: "Studio One", relations: ["Covered by: Somebody", "Samples: Old Song by Them"])
        let track = pool(1)[0]
        XCTAssertEqual(know.fact(track, album: .init(released: "1975-01-20", studioNumber: 1)),
                       "album 'Album 1' came out on 20 January 1975, their first studio album; recorded at Studio One; Samples: Old Song by Them")
        XCTAssertNil(MixKnowledge().fact(track, album: .init(released: "1975")))
    }

    func testBriefKeepsOnlyThemesTheLibraryHas() {
        let brief = MixBrief.parse(#"{"themes":["Vrijheid","ruimtevaart"]}"#, moods: [], genres: [], themes: ["vrijheid"])
        XCTAssertEqual(brief.themes, ["vrijheid"])
        XCTAssertTrue(MixBrief.systemPrompt(moods: [], genres: [], themes: ["vrijheid"]).contains("exactly as written in: vrijheid"))
        XCTAssertFalse(MixBrief.systemPrompt(moods: [], genres: []).contains("lyrics should be about"))
    }
}
