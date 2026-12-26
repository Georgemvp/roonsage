import AudioAnalysis
import Foundation
@testable import RoonSageCore
import XCTest

final class UnifiedCuratorTests: XCTestCase {

    // MARK: - Dayparts

    func testDaypartsNightBelongsToPreviousWeekday() {
        let tz = TimeZone(identifier: "Europe/Amsterdam")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        // Saturday 2026-12-26 at 02:00 → Friday night
        let satNight = cal.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 2, minute: 0))!
        let dp = Dayparts.at(satNight, timeZone: tz)
        XCTAssertEqual(dp.weekday, 4) // Friday
        XCTAssertEqual(dp.daypart, "nacht")
        XCTAssertEqual(Dayparts.labelNL(weekday: dp.weekday, daypart: dp.daypart), "vrijdagnacht")
        XCTAssertTrue(Dayparts.context(weekday: dp.weekday, daypart: dp.daypart).contains("Friday night"))
    }

    // MARK: - DutchSeasons

    func testDutchSeasonsEasterAndKingsDay() {
        // Easter Sunday 2026 is April 5
        let e2026 = DutchSeasons.easter(year: 2026)
        XCTAssertEqual(e2026, DutchSeasons.DayDate(year: 2026, month: 4, day: 5))

        // Christmas window active on Dec 25, 2026
        let xmas = DutchSeasons.DayDate(year: 2026, month: 12, day: 25)
        let active = DutchSeasons.currentMoments(for: xmas)
        XCTAssertTrue(active.contains { $0.name == "Christmas" })
        XCTAssertEqual(DutchSeasons.season(for: xmas).nl, "winter")

        // King's Day 2025: April 27 was Sunday → celebrated April 26
        let kings2025 = DutchSeasons.moments(year: 2025).first { $0.name.hasPrefix("King's Day") && $0.day?.year == 2025 }
        XCTAssertEqual(kings2025?.day, DutchSeasons.DayDate(year: 2025, month: 4, day: 26))
    }

    // MARK: - VarietyEngine

    func testVarietyEnginePrefersOriginalAndDedups() {
        let orig = UnifiedTrackMeta(id: "1", title: "Time", artist: "Pink Floyd", album: "The Dark Side of the Moon", year: 1973)
        let live = UnifiedTrackMeta(id: "2", title: "Time (Acoustic Version)", artist: "Pink Floyd", album: "Live Set", year: 1995)
        let comp = UnifiedTrackMeta(id: "3", title: "Time (2011 Remaster)", artist: "Pink Floyd", album: "Greatest Hits", year: 2011)
        var scores = ["1": 0.5, "2": 0.9, "3": 0.7]
        let (kept, dropped) = VarietyEngine.bestVersions(pool: [live, comp, orig], scores: &scores)
        XCTAssertEqual(dropped, 2)
        XCTAssertEqual(kept.first?.id, "1")
        XCTAssertEqual(scores["1"], 0.9) // inherited max score
    }

    // MARK: - DiscoveryCornerEngine

    func testDiscoveryCornerSelectsUnderVisitedCorner() {
        let pool = [
            UnifiedTrackMeta(id: "a1", title: "A1", artist: "X"),
            UnifiedTrackMeta(id: "a2", title: "A2", artist: "X"),
            UnifiedTrackMeta(id: "b1", title: "B1", artist: "Y"),
            UnifiedTrackMeta(id: "b2", title: "B2", artist: "Y"),
        ]
        let assign = ["a1": 0, "a2": 0, "b1": 1, "b2": 1]
        let cents: [Int: [Float]] = [0: [1, 0], 1: [0.9, 0.435]]
        let choice = DiscoveryCornerEngine.chooseCorner(
            pool: pool, assignments: assign, centroids: cents,
            playCounts: ["a1": 10, "a2": 10], tasteVector: [1, 0],
            recentTrackSets: [], genresByID: ["b1": ["Ambient"], "b2": ["Ambient"]], minTracks: 2
        )
        XCTAssertEqual(choice?.cluster, 1)
        XCTAssertEqual(choice?.label, "Ambient")
    }

    // MARK: - JourneyEngine SLERP

    func testJourneySlerpEndpointsAndMidpoint() {
        let a: [Float] = [1, 0, 0, 0]
        let b: [Float] = [0, 1, 0, 0]
        let start = JourneyEngine.slerp(a, b, t: 0)
        let mid = JourneyEngine.slerp(a, b, t: 0.5)
        let end = JourneyEngine.slerp(a, b, t: 1)
        XCTAssertEqual(start[0], 1.0, accuracy: 1e-4)
        XCTAssertEqual(mid[0], mid[1], accuracy: 1e-4)
        XCTAssertEqual(end[1], 1.0, accuracy: 1e-4)
    }

    // MARK: - RoonM3U8Exporter

    func testRoonM3U8ExporterRelativePathsAndWrite() throws {
        let rel = RoonM3U8Exporter.relativePath(
            from: "/Volumes/4tbdrive/Muziek/_Playlists",
            to: "/Volumes/4tbdrive/Muziek/Miles Davis/Kind of Blue/01 So What.flac"
        )
        XCTAssertEqual(rel, "../Miles Davis/Kind of Blue/01 So What.flac")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("m3u-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let res = RoonM3U8Exporter.writePlaylist(
            name: "Dagdeel: Test",
            tracks: [.init(filePath: dir.appendingPathComponent("song.flac").path, artist: "A", title: "B", durationSeconds: 200)],
            folder: dir.path
        )
        XCTAssertTrue(res.written)
        XCTAssertEqual(res.tracks, 1)
    }

    // MARK: - PlaylistCoverRenderer

    func testPlaylistCoverRendererProducesValidPNG() {
        let png = PlaylistCoverRenderer.render(images: [], title: "Zaterdagavond", subtitle: "Dagdeelmix")
        XCTAssertNotNil(png)
        // PNG magic header: 89 50 4E 47
        XCTAssertEqual(Array(png!.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
    }

    /// The scheduler hands over image keys, the cover route bare album keys: both have to find the album.
    func testCoverAlbumsComeFromImageKeysAndAlbumKeys() {
        XCTAssertEqual(
            MixScheduler.coverAlbums(["plex::174035|black\u{1f}blue", "plex::158438", "174035", "local::blue|black", "", "plex::9|a|b"]),
            ["174035", "158438", "9"])
    }

    // MARK: - MixScheduler

    func testMixSchedulerNextRunAtDayparts() {
        let tz = TimeZone(identifier: "Europe/Amsterdam")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let morning = cal.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 9, minute: 30))!
        let next = MixScheduler.nextRunAt(frequency: "dayparts", hour: 5, weekday: 0, after: morning)
        XCTAssertEqual(cal.component(.hour, from: next), 11)
        XCTAssertEqual(cal.component(.day, from: next), 25)
    }

    // MARK: - RunInsightsEngine

    func testRunInsightsZTestAndDutchFinding() {
        let skips: [String: [String: RunInsightsEngine.RateBucket]] = [
            "energy": [
                "high": .init(n: 40, skipped: 24, rate: 0.6, enough: true),
                "low": .init(n: 40, skipped: 4, rate: 0.1, enough: true),
            ],
        ]
        let found = RunInsightsEngine.computeFindings(skips: skips)
        XCTAssertEqual(found.count, 2)
        XCTAssertTrue(found[0].text.contains("sla je"))
        XCTAssertTrue(abs(found[0].z) >= 2.0)
    }
}
