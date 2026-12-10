import XCTest
@testable import RoonSageCore

/// "Ook uit Qobuz": the model names real recordings, only a hit on title AND
/// artist joins the candidates, and they are mixed in so the curator sees them.
final class GenerateStreamingTests: XCTestCase {

    func testSuggestionsAreParsedDeduplicatedAndCapped() {
        let text = """
        Here you go: {"tracks": [
          {"artist": "Phil Collins", "title": "You'll Be In My Heart"},
          {"artist": "phil collins", "title": "you'll be in my heart"},
          {"artist": "", "title": "No artist"},
          {"artist": "Randy Newman", "title": "You've Got a Friend in Me"},
          {"artist": "Idina Menzel", "title": "Let It Go"}
        ]}
        """
        let s = RoonClient.parseStreamingSuggestions(text, max: 2)
        XCTAssertEqual(s, [
            .init(artist: "Phil Collins", title: "You'll Be In My Heart"),
            .init(artist: "Randy Newman", title: "You've Got a Friend in Me"),
        ])
        XCTAssertTrue(RoonClient.parseStreamingSuggestions("geen json", max: 10).isEmpty)
    }

    func testSuggestionCountScalesWithTargetWithinBounds() {
        XCTAssertEqual(RoonClient.streamingSuggestionCount(target: 5), 20)
        XCTAssertEqual(RoonClient.streamingSuggestionCount(target: 15), 30)
        XCTAssertEqual(RoonClient.streamingSuggestionCount(target: 50), 40)
    }

    func testHitMustMatchTitleAndArtist() {
        let s = RoonClient.StreamingSuggestion(artist: "Idina Menzel", title: "Let It Go")
        let right = TrackRecord(id: "qobuz_search::1", title: "Let It Go (From \"Frozen\")", artist: "Idina Menzel", album: "Frozen")
        let wrongArtist = TrackRecord(id: "qobuz_search::2", title: "Let It Go", artist: "James Bay", album: "Chaos and the Calm")
        let wrongTitle = TrackRecord(id: "qobuz_search::3", title: "Defying Gravity", artist: "Idina Menzel", album: "Wicked")
        XCTAssertTrue(RoonClient.streamingHitMatches(right, s))
        XCTAssertFalse(RoonClient.streamingHitMatches(wrongArtist, s))
        XCTAssertFalse(RoonClient.streamingHitMatches(wrongTitle, s))
    }

    func testInterleaveMixesStreamingIntoTheCuratorWindow() {
        let lib = (1...5).map { TrackRecord(id: "l\($0)", title: "L\($0)", artist: "A", album: nil) }
        let str = (1...3).map { TrackRecord(id: "qobuz_search::\($0)", title: "S\($0)", artist: "B", album: nil) }
        let out = RoonClient.interleave(library: lib, streaming: str, every: 2).map(\.id)
        XCTAssertEqual(out, ["l1", "l2", "qobuz_search::1", "l3", "l4", "qobuz_search::2", "l5", "qobuz_search::3"])
        XCTAssertEqual(RoonClient.interleave(library: lib, streaming: []).map(\.id), lib.map(\.id))
        XCTAssertTrue(RoonClient.isStreamingCandidate(str[0]))
        XCTAssertFalse(RoonClient.isStreamingCandidate(lib[0]))
    }

    func testOlderClientRequestWithoutTheFlagStillDecodes() throws {
        let old = #"{"request":"x","target":10,"adventurousness":0.3,"seedArtists":[],"seedTrackKeys":[]}"#
        let dto = try JSONDecoder().decode(RoonClient.GenerateRequestDTO.self, from: Data(old.utf8))
        XCTAssertNil(dto.includeStreaming)
        let new = RoonClient.GenerateRequestDTO(request: "x", target: 10, adventurousness: 0.3, arc: nil,
                                                targetMinutes: nil, seedArtists: [], seedTrackKeys: [],
                                                includeStreaming: true)
        let back = try JSONDecoder().decode(RoonClient.GenerateRequestDTO.self, from: JSONEncoder().encode(new))
        XCTAssertEqual(back.includeStreaming, true)
    }
}
