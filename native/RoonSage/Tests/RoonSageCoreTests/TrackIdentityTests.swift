import AudioAnalysis
import XCTest

/// Locks the content-match-key behaviour that joins analyzer features ↔ library
/// tracks. The app (Roon-sourced metadata) and the analyzer (file tags) must
/// produce the SAME key for the same recording — these tests pin the divergence
/// cases that previously sank the join (track prefixes, feat credits, multi-artist).
final class TrackIdentityTests: XCTestCase {

    // MARK: primaryArtist

    func testPrimaryArtistPlainPassesThrough() {
        XCTAssertEqual(TrackIdentity.primaryArtist("Radiohead"), "Radiohead")
    }

    func testPrimaryArtistCutsFeat() {
        XCTAssertEqual(TrackIdentity.primaryArtist("Calvin Harris feat. Rihanna"), "Calvin Harris")
        XCTAssertEqual(TrackIdentity.primaryArtist("Eminem ft. Dido"), "Eminem")
        XCTAssertEqual(TrackIdentity.primaryArtist("Drake Featuring Rihanna"), "Drake")
    }

    func testPrimaryArtistTakesFirstOfJoinedList() {
        XCTAssertEqual(TrackIdentity.primaryArtist("Daft Punk, Pharrell Williams"), "Daft Punk")
        XCTAssertEqual(TrackIdentity.primaryArtist("A; B; C"), "A")
        XCTAssertEqual(TrackIdentity.primaryArtist("Jay-Z & Kanye West"), "Jay-Z")
    }

    func testPrimaryArtistEmpty() {
        XCTAssertEqual(TrackIdentity.primaryArtist(nil), "")
        XCTAssertEqual(TrackIdentity.primaryArtist(""), "")
    }

    // MARK: actName

    func testActNameKeepsBandsWhole() {
        for band in ["AC/DC", "Simon & Garfunkel", "Earth, Wind & Fire", "Crosby, Stills & Nash", "Crosby, Stills, Nash & Young",
                     "Yusuf / Cat Stevens", "Yusuf/Cat Stevens", "Tyler, The Creator", "The Mamas & the Papas"] {
            XCTAssertEqual(TrackIdentity.actName(band), band)
        }
        XCTAssertEqual(TrackIdentity.actName("Simon & Garfunkel feat. Dido"), "Simon & Garfunkel")
        XCTAssertEqual(TrackIdentity.actName("Earth, Wind & Fire;Ramsey Lewis"), "Earth, Wind & Fire")
        XCTAssertEqual(TrackIdentity.actName("AC/DC, Dido & Elton John"), "AC/DC")
    }

    func testActNameStillCutsCollaborations() {
        for joined in ["Jay-Z & Kanye West", "Daft Punk, Pharrell Williams", "A; B; C", "Swedish House Mafia & The Weeknd",
                       "Hans Zimmer & John Powell", "Eminem ft. Dido", "Radiohead", "Dido, Simon & Garfunkel", ""] {
            XCTAssertEqual(TrackIdentity.actName(joined), TrackIdentity.primaryArtist(joined))
        }
        XCTAssertEqual(TrackIdentity.actName(nil), "")
    }

    /// Stored in every database: a changed key loses the analysis.
    func testMatchKeyKeepsTheOldCut() {
        XCTAssertEqual(TrackIdentity.matchKey(artist: "AC/DC", album: nil, title: "Thunderstruck"), "ac\u{1f}thunderstruck")
        XCTAssertEqual(TrackIdentity.matchKey(artist: "Simon & Garfunkel", album: nil, title: "America"), "simon\u{1f}america")
    }

    // MARK: matchKey — the property that matters: app side == analyzer side

    /// Roon hides the featured artist on the artist AND in the title; the file
    /// tag keeps both. After the fix they must collapse to the same key.
    func testMatchKeyConvergesAcrossFeatCredits() {
        let roon = TrackIdentity.matchKey(artist: "Calvin Harris", album: "Motion", title: "This Is What You Came For")
        let file = TrackIdentity.matchKey(artist: "Calvin Harris feat. Rihanna", album: "Motion",
                                          title: "This Is What You Came For (feat. Rihanna)")
        XCTAssertEqual(roon, file)
    }

    /// Roon's album browse prepends a disc-track number the file tag lacks.
    func testMatchKeyIgnoresTrackPrefix() {
        let roon = TrackIdentity.matchKey(artist: "Boston", album: "Boston", title: "1-2 Peace of Mind")
        let file = TrackIdentity.matchKey(artist: "Boston", album: "Boston", title: "Peace of Mind")
        XCTAssertEqual(roon, file)
    }

    /// Version-meaningful parens are DIFFERENT recordings — must NOT merge.
    func testMatchKeyKeepsLiveAndRemixDistinct() {
        let studio = TrackIdentity.matchKey(artist: "Nirvana", album: "Nevermind", title: "Lithium")
        let live = TrackIdentity.matchKey(artist: "Nirvana", album: "Unplugged", title: "Lithium (Live)")
        XCTAssertNotEqual(studio, live)
    }

    /// Album is intentionally excluded (editions/box-sets diverge).
    func testMatchKeyIgnoresAlbum() {
        let original = TrackIdentity.matchKey(artist: "10cc", album: "10cc", title: "Rubber Bullets")
        let boxset = TrackIdentity.matchKey(artist: "10cc", album: "Classic Album Selection", title: "Rubber Bullets")
        XCTAssertEqual(original, boxset)
    }

    // MARK: creditedArtists & looksLikeRemix

    func testCreditedArtistsSplitsCollaborationsAndKeepsBackingBands() {
        XCTAssertEqual(TrackIdentity.creditedArtists("Mark Knopfler and Emmylou Harris"), ["mark knopfler", "emmylou harris"])
        XCTAssertEqual(TrackIdentity.creditedArtists("J.J. Cale & Eric Clapton"), ["j j cale", "eric clapton"])
        XCTAssertEqual(TrackIdentity.creditedArtists("Chet Atkins _ Mark Knopfler"), ["chet atkins", "mark knopfler"])
        XCTAssertEqual(
            TrackIdentity.creditedArtists("Purple Disco Machine feat. Nile Rodgers & Shenseea"),
            ["purple disco machine", "nile rodgers", "shenseea"]
        )
        let brood = TrackIdentity.creditedArtists("Herman Brood & His Wild Romance")
        XCTAssertFalse(brood.contains("his wild romance"))
        XCTAssertTrue(brood.contains("herman brood his wild romance"))
        XCTAssertEqual(TrackIdentity.creditedArtists("Tom Petty and the Heartbreakers"), ["tom petty and the heartbreakers"])
        XCTAssertEqual(TrackIdentity.creditedArtists("Florence + The Machine"), ["florence the machine"])
    }

    func testLooksLikeRemixFlagsClubAndRemixEditsOnly() {
        for title in [
            "Our Favorite Shop (Club Mix)",
            "Coffee in the Morning (Prins Thomas Diskomiks)",
            "Often (Kygo Remix)",
            "Blue Monday (Extended Mix)",
            "Song - Dub Mix",
        ] {
            XCTAssertTrue(TrackIdentity.looksLikeRemix(title: title), title)
        }
        for title in [
            "Sleepless Nights (2018 Remaster)",
            "Someday (Acoustic Version)",
            "Hotel California (Live)",
            "Remix",
        ] {
            XCTAssertFalse(TrackIdentity.looksLikeRemix(title: title), title)
        }
    }
}
