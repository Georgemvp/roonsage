@testable import AnalyzerCore
@testable import CLAPEngine
import XCTest

/// The audit of 2026-12-22: passes that gave up in silence, and a database nobody copied.
final class AnalyzerUpkeepTests: XCTestCase {
    private var dir = ""

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "upkeep-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: dir) }

    private func row(_ key: String, path: String) -> TrackFeatureRow {
        TrackFeatureRow(matchKey: key, artist: "a", title: key, album: nil, year: nil, filePath: path, fileMtime: 1,
                        bpm: 120, bpmConfidence: 1, keyRoot: "D", keyMode: "major", camelot: "10B", energy: 0.5,
                        duration: 100, tags: nil, analyzedAt: "2026-01-01T00:00:00Z", energyModel: "old")
    }

    func testOnlyAnUnmountedExternalVolumeCountsAsMissing() {
        XCTAssertTrue(MusicVolume.isMissing(for: "/Volumes/bestaat-niet-\(UUID().uuidString)/a.flac"))
        XCTAssertFalse(MusicVolume.isMissing(for: dir + "/a.flac"))
        XCTAssertFalse(MusicVolume.isMissing(for: "/"))
    }

    func testAMissingVolumeStopsThePassesWithoutStampingRows() async throws {
        let store = try FeatureStore(path: dir + "/analyzer.db")
        try store.upsertBatch((0..<3).map { row("t\($0)", path: "/Volumes/weg-\(UUID().uuidString)/\($0).flac") })
        _ = await KeyBackfill(store: store, throttleMs: 0).run { _ in }
        await LoudnessBackfill(store: store, throttleMs: 0).run { _ in }
        _ = await LyricsBackfill(store: store).run { _ in }
        XCTAssertEqual(store.tracksNeedingKey(limit: 10).count, 3)
        XCTAssertEqual(store.tracksNeedingLoudness(limit: 10).count, 3)
        XCTAssertEqual(store.tracksNeedingLyrics(limit: 10).count, 3)
    }

    func testFailedWritesAreCountedReportedAndShownInHealthWithoutPaths() throws {
        struct Fout: Error {}
        let issues = AnalyzerIssues()
        let seen = NSMutableArray()
        issues.onIssue = { seen.add($0) }
        issues.write("x") { throw Fout() }
        issues.write("y") {}
        issues.record("key", "niet te lezen: /m/geheim.flac")
        XCTAssertEqual(issues.snapshot(), ["write": 1, "key": 1])
        XCTAssertEqual(seen.count, 2)
        let body = HTTPServer.healthBody(tracks: 7, issues: issues.snapshot())
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["tracks"] as? Int, 7)
        XCTAssertEqual(json["issues"] as? [String: Int], ["write": 1, "key": 1])
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("geheim"))
    }

    func testWeeklySnapshotIsMadeOnceVerifiedAndRotated() throws {
        let store = try FeatureStore(path: dir + "/analyzer.db")
        try store.upsertBatch([row("a", path: "/m/a.flac")])
        let b = dir + "/backups", t0 = Date(timeIntervalSince1970: 1_800_000_000), week = 7 * 86_400.0
        let first = try XCTUnwrap(AnalyzerBackup.runIfDue(store: store, directory: b, now: t0))
        XCTAssertEqual(try FeatureStore(path: first).count(), 1)
        XCTAssertNil(try AnalyzerBackup.runIfDue(store: store, directory: b, now: t0.addingTimeInterval(week - 60)))
        try AnalyzerBackup.runIfDue(store: store, directory: b, now: t0.addingTimeInterval(week))
        try AnalyzerBackup.runIfDue(store: store, directory: b, now: t0.addingTimeInterval(2 * week))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: b).filter { $0.hasSuffix(".db") }.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first), "the oldest one is rotated out")
    }

    func testPrefetchReadsTheWholeFileAndIgnoresAMissingOne() async throws {
        let path = dir + "/groot.bin", size = (4 << 20) + 123          // just over one read
        try Data(count: size).write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(FilePrefetch.read(path), size)
        XCTAssertEqual(FilePrefetch.read(dir + "/weg.flac"), 0)
        await withTaskGroup(of: Void.self) { g in                       // the gate lets everyone through in the end
            for i in 0..<20 { g.addTask { await FilePrefetch.load("/Volumes/bestaat-niet/\(i)") } }
        }
    }

    func testADamagedSnapshotIsRejected() throws {
        let path = dir + "/kapot.db"
        try Data(repeating: 7, count: 8192).write(to: URL(fileURLWithPath: path))
        XCTAssertThrowsError(try FeatureStore.verify(path: path))
    }
}
