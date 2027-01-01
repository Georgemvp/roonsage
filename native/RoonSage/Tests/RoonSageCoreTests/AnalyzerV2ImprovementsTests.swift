@testable import AnalyzerCore
@testable import CLAPEngine
import AVFoundation
import CryptoKit
import Foundation
import GRDB
import XCTest

final class AnalyzerV2ImprovementsTests: XCTestCase {
    private var dir = ""

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "rs-v2-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: dir)
    }

    private func makeRow(key: String, path: String, mtime: Double = 100, model: String? = "clap-test-v3",
                         loudness: Double? = nil, tags: String? = nil) -> TrackFeatureRow {
        TrackFeatureRow(
            matchKey: key, artist: "Artist", title: key, album: "Album", year: 2024,
            filePath: path, fileMtime: mtime,
            bpm: 124, bpmConfidence: 0.9, keyRoot: "A", keyMode: "minor", camelot: "8A",
            energy: 0.7, duration: 180, tags: tags, analyzedAt: "2026-12-01T00:00:00Z",
            loudness: loudness, embedding: [0.5, 0.5, 0.5, 0.5], embeddingModel: model
        )
    }

    // MARK: - FeatureStore WAL, stats, twins, unreadable, incremental exports

    func testFileStoreUsesWALAndMemoryWorks() throws {
        let memStore = try FeatureStore(path: ":memory:")
        XCTAssertEqual(memStore.fastCount(), 0)

        let dbPath = dir + "/analyzer.db"
        let fileStore = try FeatureStore(path: dbPath)
        XCTAssertEqual(fileStore.verifyIntegrity(), "ok")
        let mode = try DatabaseQueue(path: dbPath).read { db in
            try String.fetchOne(db, sql: "PRAGMA journal_mode")
        }
        XCTAssertEqual(mode?.lowercased(), "wal")
    }

    func testSingleQueryStatsAndUnreadableAndTwins() throws {
        let store = try FeatureStore(path: dir + "/analyzer.db")
        try store.upsertBatch([
            makeRow(key: "track-a", path: "/m/a.flac", loudness: -8.5, tags: "[\"rock\"]"),
            makeRow(key: "track-b", path: "/m/b.flac", model: "clap-test-v2")
        ])
        XCTAssertEqual(store.fastCount(), 2)

        try store.markUnreadable(path: "/m/bad.flac", mtime: 10, at: "2026-12-20T00:00:00Z")
        try store.markKnownTwin(path: "/m/a-copy.flac", mtime: 55, matchKey: "track-a")
        XCTAssertTrue(store.isKnownTwin(path: "/m/a-copy.flac", mtime: 55, currentModel: "clap-test-v3"))
        XCTAssertFalse(store.isKnownTwin(path: "/m/a-copy.flac", mtime: 99, currentModel: "clap-test-v3"))

        let s = store.stats()
        XCTAssertEqual(s.total, 2)
        XCTAssertEqual(s.embedded, 2)
        XCTAssertEqual(s.clapV3, 1)
        XCTAssertEqual(s.loudness, 1)
        XCTAssertEqual(s.tagged, 1)
        XCTAssertEqual(s.unreadableCount, 1)
        XCTAssertGreaterThan(s.databaseSizeBytes, 0)

        let unreadable = store.unreadableFiles()
        XCTAssertEqual(unreadable.count, 1)
        XCTAssertEqual(unreadable.first?.path, "/m/bad.flac")
        try store.clearUnreadable(path: "/m/bad.flac")
        XCTAssertTrue(store.unreadableFiles().isEmpty)
    }

    func testBatchedBackfillsAndIncrementalExports() throws {
        let store = try FeatureStore(path: dir + "/analyzer.db")
        try store.upsertBatch([
            makeRow(key: "t1", path: "/m/1.flac"),
            makeRow(key: "t2", path: "/m/2.flac")
        ])
        let oldCursor = Date().ISO8601Format()
        Thread.sleep(forTimeInterval: 1.1)

        try store.setKeyBackfillBatch([
            (matchKey: "t1", camelot: "5A", root: "C", mode: "minor", confidence: 0.88)
        ], checkedAt: Date().ISO8601Format())
        try store.setBackfillBatch([
            (matchKey: "t1", loudness: -9.2, energy: 0.65)
        ], checkedAt: Date().ISO8601Format())
        try store.setIdentityBatch([
            (matchKey: "t1", isrc: "USRC17607839", recordingMBID: nil,
             releaseTrackMBID: nil, albumMBID: nil, artistMBID: nil)
        ], checkedAt: Date().ISO8601Format())
        try store.setLyricsBatch([
            (matchKey: "t1", lyrics: LyricsProvider.Resolved(plain: "hello world", synced: nil, source: "lrc"))
        ], checkedAt: Date().ISO8601Format())

        let delta = try XCTUnwrap(JSONSerialization.jsonObject(with: store.exportJSON(since: oldCursor)) as? [[String: Any]])
        XCTAssertEqual(delta.count, 1)
        XCTAssertEqual(delta.first?["title"] as? String, "t1")
        XCTAssertEqual(delta.first?["camelot"] as? String, "5A")
        XCTAssertEqual(delta.first?["isrc"] as? String, "USRC17607839")

        let deltaEmbeds = store.allEmbeddings(since: oldCursor)
        XCTAssertEqual(deltaEmbeds.count, 1)
        let localExport = store.exportForLocalSync()
        XCTAssertEqual(localExport.features.count, 2)
        XCTAssertNotNil(localExport.maxUpdatedAt)

        let deltaLocal = store.exportForLocalSync(since: oldCursor)
        XCTAssertEqual(deltaLocal.features.count, 1)
        XCTAssertEqual(deltaLocal.features.first?.matchKey, "artist\u{1f}t1")

        let deltaBatch = try store.readEmbeddingBatch(afterRowid: 0, since: oldCursor, limit: 100)
        XCTAssertEqual(deltaBatch.items.count, 1)
    }

    func testStatsUsesCoveringIndex() throws {
        let dbPath = dir + "/analyzer.db"
        let store = try FeatureStore(path: dbPath)
        try store.upsertBatch([makeRow(key: "t1", path: "/m/1.flac", loudness: -9.0, tags: "[\"jazz\"]")])
        let plan = try DatabaseQueue(path: dbPath).read { db in
            try Row.fetchAll(db, sql: """
                EXPLAIN QUERY PLAN
                SELECT
                    COUNT(*) AS total,
                    COUNT(embedding_model) AS embedded,
                    SUM(CASE WHEN embedding_model LIKE '%-v3' THEN 1 ELSE 0 END) AS clap_v3,
                    SUM(CASE WHEN tags IS NOT NULL THEN 1 ELSE 0 END) AS tagged,
                    SUM(CASE WHEN tags_model = ? THEN 1 ELSE 0 END) AS clap_tagged,
                    SUM(CASE WHEN embedding_model IS NOT NULL AND (CASE WHEN attributes IS NOT NULL THEN 1 ELSE 0 END) = 0 THEN 1 ELSE 0 END) AS missing_attrs,
                    SUM(CASE WHEN embedding_model IS NOT NULL AND (CASE WHEN attributes IS NOT NULL THEN 1 ELSE 0 END) = 1 AND (CASE WHEN attributes LIKE '%"arousal"%' THEN 1 ELSE 0 END) = 0 THEN 1 ELSE 0 END) AS missing_arousal,
                    SUM(CASE WHEN mb_genres IS NOT NULL THEN 1 ELSE 0 END) AS mb_genres,
                    SUM(CASE WHEN deezer_genres IS NOT NULL THEN 1 ELSE 0 END) AS deezer_genres,
                    SUM(CASE WHEN popularity IS NOT NULL THEN 1 ELSE 0 END) AS popularity,
                    SUM(CASE WHEN loudness IS NOT NULL THEN 1 ELSE 0 END) AS loudness,
                    SUM(CASE WHEN (CASE WHEN native_camelot IS NOT NULL THEN native_key_model ELSE key_model END) = ? THEN 1 ELSE 0 END) AS current_key,
                    SUM(CASE WHEN (isrc IS NOT NULL AND isrc != '') OR (recording_mbid IS NOT NULL AND recording_mbid != '') OR (release_track_mbid IS NOT NULL AND release_track_mbid != '') THEN 1 ELSE 0 END) AS hard_id,
                    SUM(CASE WHEN isrc IS NOT NULL AND isrc != '' THEN 1 ELSE 0 END) AS isrc_count
                FROM track_features
                """, arguments: [ClapTagVocabulary.version, KeyAnalyzer.model])
                .compactMap { $0["detail"] as String? }
                .joined(separator: " | ")
        }
        XCTAssertTrue(
            plan.contains("COVERING INDEX idx_tf_stats_cover") || plan.contains("USING INDEX idx_tf_stats_cover"),
            "Expected stats query to scan idx_tf_stats_cover, got: \(plan)"
        )
        let lyricsPlan = try DatabaseQueue(path: dbPath).read { db in
            try Row.fetchAll(db, sql: """
                EXPLAIN QUERY PLAN
                SELECT COUNT(*) AS checked, SUM(CASE WHEN found = 1 THEN 1 ELSE 0 END) AS found FROM track_lyrics
                """)
                .compactMap { $0["detail"] as String? }
                .joined(separator: " | ")
        }
        XCTAssertTrue(lyricsPlan.contains("COVERING INDEX idx_tl_found"), "Expected covering index on track_lyrics, got: \(lyricsPlan)")
        let s = store.stats()
        XCTAssertEqual(s.total, 1)
        XCTAssertEqual(s.embedded, 1)
        XCTAssertEqual(s.tagged, 1)
        XCTAssertEqual(s.loudness, 1)
        let kp = store.keyProgressCounts()
        XCTAssertEqual(kp.total, 1)
    }

    // MARK: - Single-pass AudioDecoder

    func testDecodeSinglePassMatchesWindowCountAndDuration() throws {
        let wavURL = URL(fileURLWithPath: dir + "/tone.wav")
        let sr: Double = 44100
        let durationSec: Double = 12
        let frames = AVAudioFrameCount(sr * durationSec)
        let fmt = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1))
        let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames))
        buf.frameLength = frames
        let ch = buf.floatChannelData![0]
        for i in 0..<Int(frames) {
            ch[i] = 0.25 * sinf(Float(2.0 * Double.pi * 440.0 * Double(i) / sr))
        }
        let file = try AVAudioFile(forWriting: wavURL, settings: fmt.settings)
        try file.write(from: buf)

        var referenceWindows = 0
        try AudioDecoder.decodeWindows(url: wavURL, targetSampleRate: 48000,
                                       windowSamples: 480_000, hopSamples: 240_000) { _ in
            referenceWindows += 1
        }
        let refDecoded = try AudioDecoder.decode(url: wavURL, targetSampleRate: 22050)

        var singlePassWindows = 0
        let singleDecoded = try AudioDecoder.decodeSinglePass(
            url: wavURL, analysisSampleRate: 22050, clapSampleRate: 48000,
            clapWindowSamples: 480_000, clapHopSamples: 240_000
        ) { _ in
            singlePassWindows += 1
        }

        XCTAssertEqual(singlePassWindows, referenceWindows)
        XCTAssertEqual(singleDecoded.fullDurationSec, refDecoded.fullDurationSec, accuracy: 0.05)
        XCTAssertEqual(Double(singleDecoded.samples.count), Double(refDecoded.samples.count), accuracy: 1024)
    }

    // MARK: - HTTPServer v2 (ETag/304, ?since=, no CORS wildcard, exact routing, HEAD, chunked /audio)

    func testHTTPServerV2Behavior() async throws {
        let store = try FeatureStore(path: dir + "/analyzer.db")
        let audioPath = dir + "/stream.wav"
        let bigData = Data(repeating: 0x41, count: 650_000)
        try bigData.write(to: URL(fileURLWithPath: audioPath))

        try store.upsertBatch([makeRow(key: "track-a", path: audioPath)])
        let server = HTTPServer(port: 47689, store: store, token: "secret")
        try server.start()
        defer { server.stop() }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        // HEAD /health
        var headReq = URLRequest(url: URL(string: "http://127.0.0.1:47689/health")!)
        headReq.httpMethod = "HEAD"
        let (_, headResp) = try await session.data(for: headReq)
        XCTAssertEqual((headResp as? HTTPURLResponse)?.statusCode, 200)

        // Exact routing rejects /features-invalid
        let (_, badResp) = try await session.data(from: URL(string: "http://127.0.0.1:47689/features-invalid")!)
        XCTAssertEqual((badResp as? HTTPURLResponse)?.statusCode, 404)

        // /features returns ETag and NO wildcard CORS header
        let (_, featResp) = try await session.data(from: URL(string: "http://127.0.0.1:47689/features")!)
        let featHTTP = try XCTUnwrap(featResp as? HTTPURLResponse)
        XCTAssertEqual(featHTTP.statusCode, 200)
        XCTAssertNil(featHTTP.value(forHTTPHeaderField: "Access-Control-Allow-Origin"))
        let etag = try XCTUnwrap(featHTTP.value(forHTTPHeaderField: "ETag"))

        // If-None-Match yields 304 Not Modified
        var condReq = URLRequest(url: URL(string: "http://127.0.0.1:47689/features")!)
        condReq.setValue(etag, forHTTPHeaderField: "If-None-Match")
        let (_, condResp) = try await session.data(for: condReq)
        XCTAssertEqual((condResp as? HTTPURLResponse)?.statusCode, 304)

        // Chunked /audio (> 512 KB) returns full content cleanly
        let (audioBytes, audioResp) = try await session.data(
            from: URL(string: "http://127.0.0.1:47689/audio?match_key=track-a")!
        )
        XCTAssertEqual((audioResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(audioBytes.count, bigData.count)
    }

    // MARK: - Helpers (AtomicFlag, CLAPModelDownloader)

    func testAtomicFlagAndCLAPReleaseParser() {
        let flag = AtomicFlag(false)
        XCTAssertFalse(flag.get())
        flag.set(true)
        XCTAssertTrue(flag.get())

        let json = """
        [
          {
            "tag_name": "clap-coreml-v1.0.0",
            "assets": [
              {"name": "clap-coreml-v1.0.0.tar.gz", "browser_download_url": "https://example.com/clap.tar.gz", "size": 1234},
              {"name": "SHA256SUMS.txt", "browser_download_url": "https://example.com/SHA256SUMS.txt", "size": 80}
            ]
          }
        ]
        """.data(using: .utf8)!
        let asset = CLAPModelDownloader.newestAsset(fromReleasesJSON: json)
        XCTAssertEqual(asset?.version, "1.0.0")
        XCTAssertEqual(asset?.archiveName, "clap-coreml-v1.0.0.tar.gz")
        XCTAssertNotNil(asset?.sha256URL)

        let sums = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa  clap-coreml-v1.0.0.tar.gz\n"
        XCTAssertEqual(CLAPModelDownloader.parseSHA256(sums, forFile: "clap-coreml-v1.0.0.tar.gz"),
                       String(repeating: "a", count: 64))
        XCTAssertEqual(CLAPModelDownloader.nextLinkURL(from: "<https://api.github.com/next?page=2>; rel=\"next\"")?
            .absoluteString, "https://api.github.com/next?page=2")
    }
}
