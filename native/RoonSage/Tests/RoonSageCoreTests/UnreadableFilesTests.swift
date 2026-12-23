@testable import AnalyzerCore
import AudioAnalysis
import XCTest

/// The walk tries a damaged file twice, remembers it, and looks again only when the file changed.
final class UnreadableFilesTests: XCTestCase {
    private var dir = ""
    private let day1 = "2026-12-22T22:00:00Z", day2 = "2026-12-23T22:00:00Z"

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "unreadable-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: dir) }

    func testSkippedAfterTwoAttemptsUntilTheFileChanges() throws {
        let store = try FeatureStore(path: dir + "/analyzer.db")
        try store.markUnreadable(path: "/m/a.flac", mtime: 100, at: day1)
        XCTAssertFalse(store.isUnreadable(path: "/m/a.flac", mtime: 100), "one failure can be a hiccup of the drive")
        try store.markUnreadable(path: "/m/a.flac", mtime: 100, at: day2)
        XCTAssertTrue(store.isUnreadable(path: "/m/a.flac", mtime: 100))
        XCTAssertFalse(store.isUnreadable(path: "/m/a.flac", mtime: 500), "a new copy deserves a new try")
        try store.markUnreadable(path: "/m/a.flac", mtime: 500, at: day2)
        XCTAssertFalse(store.isUnreadable(path: "/m/a.flac", mtime: 500), "the count starts again")
    }

    func testPruneForgetsFilesThatAreGone() throws {
        let store = try FeatureStore(path: dir + "/analyzer.db")
        for path in ["/m/a.flac", "/m/b.flac"] {
            for day in [day1, day2] { try store.markUnreadable(path: path, mtime: 100, at: day) }
        }
        XCTAssertEqual(try store.pruneUnreadable { $0 == "/m/b.flac" }, 1)
        XCTAssertFalse(store.isUnreadable(path: "/m/a.flac", mtime: 100))
        XCTAssertTrue(store.isUnreadable(path: "/m/b.flac", mtime: 100))
    }

    /// End to end: a real walk over a damaged file and a folder with an audio extension.
    func testWalkRemembersDamagedFilesAndIgnoresFolders() async throws {
        let music = dir + "/music"
        try FileManager.default.createDirectory(atPath: music + "/Flux Pavilion - .Wav", withIntermediateDirectories: true)
        try Data("fLaC this is no audio".utf8).write(to: URL(fileURLWithPath: music + "/broken.flac"))
        let store = try FeatureStore(path: dir + "/analyzer.db")
        let walker = LibraryWalker(store: store, concurrency: 1)
        var failures: [Int] = []
        for _ in 0..<3 { failures.append(await walker.run(musicDir: music) { _ in }.failed) }
        XCTAssertEqual(failures, [1, 1, 0])
        XCTAssertEqual(LibraryWalker.findAudioFiles(URL(fileURLWithPath: music)).map(\.lastPathComponent), ["broken.flac"])
    }

    func testTitlesInAnotherScriptGetTheirOwnKey() {
        let a = TrackIdentity.matchKey(artist: "久石譲", album: nil, title: "もののけ姫")
        let b = TrackIdentity.matchKey(artist: "久石譲", album: nil, title: "風の通り道")
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(TrackIdentity.normalise("Björk: Jóga"), "bjork joga")
        XCTAssertEqual(TrackIdentity.normalise("Мумий Troll"), "troll", "existing keys must not change")
        XCTAssertEqual(TrackIdentity.normalise(" … "), "")
    }
}
