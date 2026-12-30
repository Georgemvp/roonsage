@testable import AnalyzerCore
import AudioAnalysis
import AVFoundation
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

    /// The list says what is wrong, and a file that is fine leaves it.
    func testCheckNamesTheProblemAndClearsHealthyFiles() throws {
        let good = dir + "/good.wav", cut = dir + "/cut.flac", zeros = dir + "/zeros.flac", text = dir + "/text.flac"
        try writeTone(to: good, format: kAudioFormatLinearPCM)
        try writeTone(to: cut, format: kAudioFormatFLAC)
        let whole = try Data(contentsOf: URL(fileURLWithPath: cut))
        try whole.prefix(whole.count / 2).write(to: URL(fileURLWithPath: cut))
        try Data(count: 20_000).write(to: URL(fileURLWithPath: zeros))
        try Data("this is no audio".utf8).write(to: URL(fileURLWithPath: text))

        let store = try FeatureStore(path: dir + "/analyzer.db")
        for path in [good, cut, zeros, text] { try store.markUnreadable(path: path, mtime: 100, at: day1) }
        let check = UnreadableCheck()
        check.run([good, cut, zeros, text], store: store)

        let reasons = Dictionary(uniqueKeysWithValues: store.unreadableFiles().map { ($0.path, $0.lastError ?? "") })
        XCTAssertNil(reasons[good])
        XCTAssertEqual(reasons[zeros], "Empty file")
        XCTAssertEqual(reasons[text], "Not a readable audio file")
        let percent = try XCTUnwrap(Int((reasons[cut] ?? "").filter(\.isNumber)), "got: \(reasons[cut] ?? "nil")")
        XCTAssertTrue((30...60).contains(percent), "half of the file was cut off, got \(percent)%")
        XCTAssertEqual(check.progress, .init(running: false, done: 4, total: 0, healthy: 1))
        XCTAssertEqual(store.unreadableFiles().map(\.attempts), [1, 1, 1])
    }

    private func writeTone(to path: String, format: AudioFormatID) throws {
        let rate = 44_100.0, frames = AVAudioFrameCount(rate * 20)
        let file = try AVAudioFile(forWriting: URL(fileURLWithPath: path), settings: [
            AVFormatIDKey: format, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
        ])
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
        buffer.frameLength = frames
        let out = try XCTUnwrap(buffer.floatChannelData?[0])
        // Noise doesn't compress, so half of the bytes is about half of the track.
        var seed: UInt32 = 1
        for i in 0..<Int(frames) { seed = seed &* 1_664_525 &+ 1_013_904_223; out[i] = Float(seed >> 16) / 131_072 - 0.25 }
        try file.write(from: buffer)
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
