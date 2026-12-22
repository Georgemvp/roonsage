@testable import AnalyzerCore
@testable import CLAPEngine
import AVFoundation
import XCTest

/// What the analyzer hands to its clients: one row per track, compressed, and also for files with a wrong extension.
final class AnalyzerExportTests: XCTestCase {
    private var dir = ""

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "export-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: dir) }

    private func row(_ key: String, camelot: String, at: String, loudness: Double?, vector: Float) -> TrackFeatureRow {
        TrackFeatureRow(matchKey: key, artist: "Keane", title: "Perfect Symmetry", album: "x", year: nil,
                        filePath: "/m/\(at).flac", fileMtime: 1, bpm: 120, bpmConfidence: 1, keyRoot: "D", keyMode: "major",
                        camelot: camelot, energy: 0.5, duration: 100, tags: nil, analyzedAt: at, loudness: loudness,
                        embedding: [vector, 0], embeddingModel: "m")
    }

    /// The old-scheme row is even the newer one here: the row under the current key still wins.
    func testExportHasOneRowPerTrackAndKeepsWhatOnlyTheOldRowKnew() throws {
        let store = try FeatureStore(path: dir + "/analyzer.db")
        try store.upsertBatch([row("keane\u{1f}perfect symmetry", camelot: "8A", at: "2026-08-01T00:00:00Z", loudness: nil, vector: 1),
                               row("keane\u{1f}x\u{1f}perfect symmetry", camelot: "1B", at: "2026-12-01T00:00:00Z", loudness: -9, vector: 2)])
        let list = try XCTUnwrap(JSONSerialization.jsonObject(with: store.exportJSON()) as? [[String: Any]])
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list.first?["camelot"] as? String, "8A")
        XCTAssertEqual(list.first?["loudness"] as? Double, -9)
        XCTAssertEqual(store.allEmbeddings().map(\.embedding), [[1, 0]])
    }

    func testGzipIsReadableByTheSystemTool() throws {
        XCTAssertEqual(Gzip.crc32(Data("123456789".utf8)), 0xCBF4_3926)
        let body = Data(String(repeating: "{\"match_key\":\"é\"},", count: 20_000).utf8)
        let packed = try XCTUnwrap(Gzip.compress(body))
        XCTAssertLessThan(packed.count, body.count / 10)
        try packed.write(to: URL(fileURLWithPath: dir + "/a.gz"))
        let gunzip = Process()
        gunzip.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
        gunzip.arguments = [dir + "/a.gz"]
        try gunzip.run(); gunzip.waitUntilExit()
        XCTAssertEqual(gunzip.terminationStatus, 0)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: dir + "/a")), body)
    }

    func testGzipOnlyWhenTheClientAcceptsIt() {
        XCTAssertTrue(Gzip.isAccepted("gzip, deflate, br"))
        XCTAssertTrue(Gzip.isAccepted("br;q=1.0, GZIP;q=0.8"))
        XCTAssertFalse(Gzip.isAccepted("gzip;q=0"))
        XCTAssertFalse(Gzip.isAccepted("identity"))
        XCTAssertFalse(Gzip.isAccepted(nil))
    }

    func testAnMP4NamedFLACIsDecodedAndLeavesNoLinkBehind() throws {
        let m4a = URL(fileURLWithPath: dir + "/a.m4a"), flac = URL(fileURLWithPath: dir + "/a.flac")
        try autoreleasepool {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
            let file = try AVAudioFile(forWriting: m4a, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
                                                                   AVNumberOfChannelsKey: 1])
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88_200))
            buffer.frameLength = 88_200
            for i in 0..<88_200 { buffer.floatChannelData?[0][i] = sin(Float(i) * 0.06) * 0.5 }
            try file.write(from: buffer)
        }
        try FileManager.default.moveItem(at: m4a, to: flac)
        XCTAssertTrue(MislabelledAudio.isMP4NamedFLAC(flac))
        XCTAssertEqual(try AudioDecoder.decode(url: flac).duration, 2, accuracy: 0.2)

        var link: URL?
        MislabelledAudio.withReadableURL(flac) { link = $0 }
        XCTAssertEqual(link?.pathExtension, "m4a")
        XCTAssertFalse(FileManager.default.fileExists(atPath: link?.path ?? ""))
        XCTAssertTrue(FileManager.default.fileExists(atPath: flac.path))
    }
}
