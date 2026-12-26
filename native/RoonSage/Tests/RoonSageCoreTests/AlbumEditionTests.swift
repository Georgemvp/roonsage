@testable import RoonSageCore
import XCTest

/// An album you own in another edition is not missing from your collection. The names are from a real library, where
/// they came back as tips.
final class AlbumEditionTests: XCTestCase {

    private func owned(_ artist: String, _ album: String) -> Set<String> { AlbumEdition.keys(artist: artist, album: album) }

    func testOwnedEditionsAreRecognised() {
        for (artist, mine, tip) in [
            ("The Alan Parsons Project", "Gaudi (Expanded Edition)", "Gaudi"),
            ("The Alan Parsons Project", "Tales Of Mystery And Imagination - Edgar Allan Poe (1987 Remix)",
             "Tales of Mystery and Imagination: Edgar Allan Poe"),
            ("The Alan Parsons Project", "Tales Of Mystery And Imagination (Original 1976 Version)", "Tales of Mystery and Imagination"),
            ("Coldplay", "Everyday Life (Explicit)", "Everyday Life"),
            ("Michael Kiwanuka", "Home Again (Deluxe) (Deluxe Version)", "Home Again"),
            ("Pink Floyd", "Pink Floyd - 1975 Wish You Were Here [UK Harvest Vinyl DSD128]", "Wish You Were Here"),
            ("Bicep", "Bicep - Bicep - Isles", "Isles"),
            ("Rhye", "Woman - FLAC (16bit-44.1kHz)", "Woman"),
            ("Dire Straits", "Love Over Gold (Remastered 2022)", "Love over Gold"),
            ("Air", "Moon Safari (25th Anniversary Edition)", "Moon Safari"),
            ("Hootie & the Blowfish", "Cracked Rear View: Deluxe Edition", "cracked rear view"),
        ] {
            XCTAssertTrue(AlbumEdition.owns(owned(artist, mine), artist: artist, album: tip), "\(mine) ↔ \(tip)")
        }
    }

    func testOtherSpellingsOfTheArtist() {
        XCTAssertTrue(AlbumEdition.owns(owned("Beatles", "Let It Be"), artist: "The Beatles", album: "Let It Be"))
        XCTAssertTrue(AlbumEdition.owns(owned("Hootie and the Blowfish", "Cracked Rear View"),
                                        artist: "Hootie & the Blowfish", album: "Cracked Rear View"))
        XCTAssertEqual(AlbumEdition.artistKey("The Rolling Stones"), AlbumEdition.artistKey("Rolling Stones"))
        XCTAssertNotEqual(AlbumEdition.artistKey("Mike & the Mechanics"), AlbumEdition.artistKey("Mike"))
    }

    func testAnotherRecordingIsAnotherAlbum() {
        for (mine, tip) in [("Unplugged (Live)", "Unplugged"), ("Red (Taylor's Version)", "Red"), ("Isles (Remixes)", "Isles"),
                            ("Blue (Demos)", "Blue"), ("Greatest Hits (Vol. 2)", "Greatest Hits"),
                            ("Alchemy: Dire Straits Live", "Alchemy"), ("Ghost Stories (Live 2014 Deluxe Edition)", "Ghost Stories")] {
            XCTAssertFalse(AlbumEdition.owns(owned("X", mine), artist: "X", album: tip), "\(mine) ↔ \(tip)")
        }
    }

    func testATitleThatIsOnlyAnEditionWordKeepsItsName() {
        XCTAssertEqual(AlbumEdition.baseTitle("(Deluxe)"), "(Deluxe)")
        XCTAssertFalse(AlbumEdition.keys(artist: "X", album: "1989").isEmpty)
        XCTAssertTrue(AlbumEdition.keys(artist: "X", album: "  ").isEmpty)
    }

    func testFilterUsesIt() {
        let c = DiscoveryFilterContext(libraryArtists: ["the beatles", "beatles"], libraryAlbumKeys: owned("Coldplay", "Everyday Life (Explicit)"))
        func reason(_ kind: RecommendationKind, _ artist: String, _ album: String?) -> DiscoveryReject? {
            DiscoveryFilter.rejectReason(kind: kind, artist: artist, album: album, dedupKey: "k", score: 1, context: c)
        }
        XCTAssertEqual(reason(.album, "Coldplay", "Everyday Life"), .inLibrary)
        XCTAssertNil(reason(.album, "Coldplay", "Moon Music"))
        XCTAssertEqual(reason(.artist, "Beatles", nil), .inLibrary)
        XCTAssertTrue(c.knows(artist: "The Beatles"))
    }
}
