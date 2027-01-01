@testable import AnalyzerCore
import CLAPEngine
import XCTest

/// The walk's per-file decision (`LibraryWalker.decide`). This is where the
/// 2026-07-17 re-analysis stagnation lived: the skip-check resolved on
/// (file_path, file_mtime) while the upsert conflicts on `match_key`, so two
/// files sharing one key each missed the other's row, re-analysed, and
/// overwrote it in turn — 130+ analyses per 5 minutes at zero net progress.
final class LibraryWalkerDecisionTests: XCTestCase {

    private typealias Row = (model: String?, filePath: String?, fileMtime: Double)
    private let model = "clap-v3"

    /// The walk finds files as it goes. The time that is left used to come from the files found so far, which said
    /// "a few seconds" during a round of several days.
    func testRemainingCountsTheSongsTheWalkHasNotReachedYet() {
        XCTAssertEqual(LibraryWalker.remaining(files: 50_000, scanned: 103, known: 0, processed: 100, discovered: 103), 49_900)
        XCTAssertEqual(LibraryWalker.remaining(files: 50_000, scanned: 40_010, known: 40_000, processed: 7, discovered: 10), 9_993)
        XCTAssertEqual(LibraryWalker.remaining(files: 50_000, scanned: 50_000, known: 0, processed: 100, discovered: 103), 3,
                       "at the end only the songs in progress are left")
        XCTAssertEqual(LibraryWalker.remaining(files: 10, scanned: 5, known: 400, processed: 1, discovered: 3), 2,
                       "rows of files that are gone must not make it negative")
        XCTAssertEqual(LibraryWalker.etaSeconds(left: 49_900, processed: 100, rate: 0.5), 99_800)
        XCTAssertEqual(LibraryWalker.etaSeconds(left: 49_900, processed: 3, rate: 0.5), 0, "too early to say")
        XCTAssertEqual(LibraryWalker.etaSeconds(left: nil, processed: 100, rate: 0.5), 0, "not counted yet")
    }

    func testCountsTheFilesAWalkHasToDo() throws {
        let dir = NSTemporaryDirectory() + "count-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try FileManager.default.createDirectory(atPath: dir + "/album/folder.flac", withIntermediateDirectories: true)
        for name in ["a.flac", "b.mp3", "cover.jpg", ".hidden.flac"] {
            try Data("x".utf8).write(to: URL(fileURLWithPath: dir + "/album/" + name))
        }
        XCTAssertEqual(LibraryWalker.countAudioFiles(in: dir) { false }, 2)
        XCTAssertNil(LibraryWalker.countAudioFiles(in: dir) { true })

        let store = try FeatureStore(path: dir + "/analyzer.db")
        XCTAssertEqual(store.settledFileCount(currentModel: model), 0)
        for _ in 0..<2 { try store.markUnreadable(path: "/m/broken.flac", mtime: 1, at: "2027-01-01T00:00:00Z") }
        try store.markKnownTwin(path: "/m/twin.flac", mtime: 1, matchKey: "k")
        XCTAssertEqual(store.settledFileCount(currentModel: model), 2)
        XCTAssertEqual(store.settledFileCount(currentModel: nil), 2)
    }

    func testUnknownTrackIsAnalysedInFull() {
        XCTAssertEqual(LibraryWalker.decide(row: nil, path: "/m/new.flac", mtime: 100, currentModel: model),
                       .analyze(.full))
    }

    func testUnchangedFileWithCurrentModelIsSkipped() {
        let row: Row = (model, "/m/a.flac", 100)
        XCTAssertEqual(LibraryWalker.decide(row: row, path: "/m/a.flac", mtime: 100, currentModel: model),
                       .skip)
    }

    /// The regression that mattered: a DIFFERENT file resolving to the same
    /// match_key must NOT trigger a re-analysis, or the two overwrite each other
    /// on every pass and the walk never advances.
    func testTwinFileSharingTheKeyIsSkippedNotReanalysed() {
        let row: Row = (model, "/m/24bit.flac", 100)   // the 24bit version owns the row
        XCTAssertEqual(LibraryWalker.decide(row: row, path: "/m/16bit.flac", mtime: 999, currentModel: model),
                       .skip, "a twin's differing path+mtime is not a change — re-analysing it ping-pongs forever")
    }

    /// …while a real edit to the file that OWNS the row still forces a full pass.
    func testOwningFileWithChangedMtimeIsReanalysed() {
        let row: Row = (model, "/m/a.flac", 100)
        XCTAssertEqual(LibraryWalker.decide(row: row, path: "/m/a.flac", mtime: 5000, currentModel: model),
                       .analyze(.full))
    }

    /// Sub-second mtimes don't round-trip bit-stable through
    /// Date.timeIntervalSince1970; a few ULPs of drift is not an edit.
    func testSubSecondMtimeDriftIsNotAnEdit() {
        let stored = 1_780_616_819.057
        let row: Row = (model, "/m/a.flac", stored)
        XCTAssertEqual(LibraryWalker.decide(row: row, path: "/m/a.flac",
                                            mtime: stored.nextUp.nextUp.nextUp, currentModel: model),
                       .skip)
    }

    /// "Heranalyseer alles" parks a negative mtime — the explicit full-redo
    /// signal, which must win over every skip branch (the user's requirement is
    /// full-track re-analysis, not an embedding-only touch-up).
    func testReanalysisSentinelForcesFullEvenWithCurrentModel() {
        let row: Row = (model, "/m/a.flac", -1)
        XCTAssertEqual(LibraryWalker.decide(row: row, path: "/m/a.flac", mtime: 100, currentModel: model),
                       .analyze(.full))
    }

    func testStaleModelGetsEmbeddingOnlyPass() {
        let row: Row = ("clap-v2", "/m/a.flac", 100)
        XCTAssertEqual(LibraryWalker.decide(row: row, path: "/m/a.flac", mtime: 100, currentModel: model),
                       .analyze(.embeddingOnly), "scalars stand; only the embedding is stale")
    }

    func testMissingModelGetsEmbeddingOnlyPass() {
        let row: Row = (nil, "/m/a.flac", 100)
        XCTAssertEqual(LibraryWalker.decide(row: row, path: "/m/a.flac", mtime: 100, currentModel: model),
                       .analyze(.embeddingOnly))
    }

    /// Without CLAP loaded there is nothing left to add to an existing row —
    /// re-running scalars would be the old "full pass on every walk" behaviour.
    func testWithoutClapAnExistingRowIsSkipped() {
        let row: Row = (nil, "/m/a.flac", 100)
        XCTAssertEqual(LibraryWalker.decide(row: row, path: "/m/a.flac", mtime: 100, currentModel: nil),
                       .skip)
        XCTAssertEqual(LibraryWalker.decide(row: nil, path: "/m/a.flac", mtime: 100, currentModel: nil),
                       .analyze(.full), "but an unknown file is still analysed")
    }

    // MARK: - Moved files

    func testKnownTrackWhoseOwnFileIsGoneCountsAsMoved() {
        let row: Row = (model, "/m/old.flac", 100)
        XCTAssertTrue(LibraryWalker.isMoved(row: row, path: "/m/new.flac", fileExists: { _ in false }))
    }

    /// The 2026-07-17 ping-pong must not return: a twin never takes over a row whose file still exists.
    func testTwinDoesNotTakeOverARowWhoseFileStillExists() {
        let row: Row = (model, "/m/24bit.flac", 100)
        XCTAssertFalse(LibraryWalker.isMoved(row: row, path: "/m/16bit.flac", fileExists: { $0 == "/m/24bit.flac" }))
    }

    func testOwnPathUnknownTrackSentinelAndPreviewAreNotMoved() {
        XCTAssertFalse(LibraryWalker.isMoved(row: nil, path: "/m/a.flac", fileExists: { _ in false }))
        XCTAssertFalse(LibraryWalker.isMoved(row: (model, "/m/a.flac", 100), path: "/m/a.flac", fileExists: { _ in false }))
        XCTAssertFalse(LibraryWalker.isMoved(row: (model, "/m/b.flac", -1), path: "/m/a.flac", fileExists: { _ in false }))
        XCTAssertFalse(LibraryWalker.isMoved(row: (model, FeatureStore.previewPathPrefix + "deezer/1", 0), path: "/m/a.flac",
                                             fileExists: { _ in false }))
    }

    func testRelinkKeepsMeasurementsAndReopensOnlyTheFailedKeyCheck() throws {
        let dir = NSTemporaryDirectory() + "relink-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let store = try FeatureStore(path: dir + "/analyzer.db")
        func row(_ key: String, keyModel: String?) -> TrackFeatureRow {
            TrackFeatureRow(matchKey: key, artist: "a", title: key, album: "b", year: nil, filePath: "/old/\(key).flac",
                            fileMtime: 100, bpm: 120, bpmConfidence: 1, keyRoot: "D", keyMode: "major", camelot: "10B",
                            energy: 0.5, duration: 200, tags: nil, analyzedAt: "2026-01-01T00:00:00Z", embedding: nil,
                            embeddingModel: model, moods: nil, attributes: nil, keyModel: keyModel)
        }
        try store.upsertBatch([row("failed", keyModel: nil), row("current", keyModel: KeyAnalyzer.model)])
        try store.setKeyBackfill(matchKey: "failed", camelot: nil, root: nil, mode: nil, confidence: nil,
                                 checkedAt: "2026-12-21T00:00:00Z")
        XCTAssertTrue(store.tracksNeedingKey(limit: 10).isEmpty)

        try store.relink(matchKey: "failed", path: "/new/failed.flac", mtime: 222)
        try store.relink(matchKey: "current", path: "/new/current.flac", mtime: 333)

        XCTAssertEqual(store.tracksNeedingKey(limit: 10).map(\.filePath), ["/new/failed.flac"])
        XCTAssertTrue(store.isAnalyzed(path: "/new/current.flac", mtime: 333), "the next walk skips it on the fast path")
        XCTAssertEqual(store.rowState(matchKey: "failed")?.model, model, "the analysis itself is kept")
    }
}
