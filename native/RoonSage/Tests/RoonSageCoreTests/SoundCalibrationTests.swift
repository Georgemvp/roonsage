import AnalyzerCore
import CLAPEngine
import Foundation
import SQLite3
import XCTest

/// MediaSage's calibration (trained energy/valence heads, Essentia-confirmed tempo/key) applied to the
/// analyzer's own rows, and kept in line when other code paths rewrite them.
final class SoundCalibrationTests: XCTestCase {

    // MARK: - Heads

    private func head(dim: Int = 4, weights: [Float] = [1, 0, 0, 0], quantiles: [Float] = [-1, 0, 1]) -> String {
        """
        {"mean":\(Array(repeating: 0, count: dim)),"scale":\(Array(repeating: 1, count: dim)),
         "weights":\(weights),"bias":0,"quantiles":\(quantiles)}
        """
    }

    private func calibration(version: String = "v1", tracks: String = "{}", model: String = "clap-v3") throws -> SoundCalibration {
        let json = """
            {"format":1,"version":"\(version)","embedding_model":"\(model)","energy":\(head()),
             "valence":\(head(weights: [0, 1, 0, 0])),"tracks":\(tracks)}
            """
        return try JSONDecoder().decode(SoundCalibration.self, from: Data(json.utf8))
    }

    func testHeadMapsScoreToPercentile() throws {
        let cal = try calibration()
        let e = try XCTUnwrap(cal.energy)
        // unit-normalised [1,0,0,0] scores 1 → top quantile; [-1,0,0,0] → bottom; [0,1,..] scores 0 → median
        XCTAssertEqual(e.apply([2, 0, 0, 0]), 1)
        XCTAssertEqual(e.apply([-3, 0, 0, 0]), 0)
        XCTAssertEqual(try XCTUnwrap(e.apply([0, 5, 0, 0])), 0.5, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(e.apply([1, 1, 0, 0])), 0.5 + 0.5 * 0.7071, accuracy: 1e-3)
        XCTAssertNil(e.apply([1, 0, 0]), "a vector of another size is not scored")
    }

    func testCamelotToAnalyzerKeyNotation() {
        XCTAssertTrue(SoundCalibration.keyRootMode(camelot: "8A")! == ("A", "minor"))
        XCTAssertTrue(SoundCalibration.keyRootMode(camelot: "8B")! == ("C", "major"))
        XCTAssertTrue(SoundCalibration.keyRootMode(camelot: "12A")! == ("C#", "minor"))
        XCTAssertTrue(SoundCalibration.keyRootMode(camelot: "1B")! == ("B", "major"))
        XCTAssertNil(SoundCalibration.keyRootMode(camelot: "13A"))
        XCTAssertNil(SoundCalibration.keyRootMode(camelot: "x"))
    }

    func testTrackOverridesDecodeWithNulls() throws {
        let cal = try calibration(tracks: #"{"a":[121.5,0.85,null,null],"b":[null,null,"5A",0.8],"c":[null,null,"99Z",0.8]}"#)
        XCTAssertEqual(cal.tracks["a"], .init(bpm: 121.5, bpmConfidence: 0.85, camelot: nil, keyConfidence: nil))
        XCTAssertEqual(cal.tracks["b"], .init(bpm: nil, bpmConfidence: nil, camelot: "5A", keyConfidence: 0.8))
        XCTAssertEqual(cal.tracks["c"], .init(bpm: nil, bpmConfidence: nil, camelot: nil, keyConfidence: nil),
                       "an invalid key is ignored, not written")
    }

    // MARK: - Applied to the store

    private var dir = ""

    override func setUp() {
        dir = NSTemporaryDirectory() + "calib_\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: dir) }

    private func writeCalibration(version: String, tracks: String) throws -> String {
        let path = dir + "/calibration.json"
        let json = """
            {"format":1,"version":"\(version)","embedding_model":"clap-v3","energy":\(head()),
             "valence":\(head(weights: [0, 1, 0, 0])),"tracks":\(tracks)}
            """
        try json.write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }

    private func row(_ key: String, bpm: Double = 90, camelot: String = "10B", embedding: [Float]? = [1, 0, 0, 0],
                     model: String = "clap-v3", keyConfidence: Double? = nil,
                     keyModel: String? = nil) -> TrackFeatureRow {
        let rm = SoundCalibration.keyRootMode(camelot: camelot)!
        return TrackFeatureRow(
            matchKey: key, artist: "A", title: key, album: nil, year: nil, filePath: "/m/\(key).flac", fileMtime: 1,
            bpm: bpm, bpmConfidence: 0.2, keyRoot: rm.root, keyMode: rm.mode, camelot: camelot, energy: 0.9,
            duration: 100, tags: nil, analyzedAt: "2026-12-20T00:00:00Z", embedding: embedding,
            embeddingModel: model, attributes: #"{"valence":0.9,"arousal":0.4}"#,
            keyConfidence: keyConfidence, keyModel: keyModel)
    }

    private func values(_ dbPath: String, _ key: String) -> [String: String] {
        var db: OpaquePointer?
        sqlite3_open(dbPath, &db)
        defer { sqlite3_close(db) }
        var st: OpaquePointer?
        let cols = ["energy", "energy_model", "json_extract(attributes,'$.valence')", "json_extract(attributes,'$.arousal')",
                    "bpm", "bpm_confidence", "camelot", "key_root", "key_mode", "key_confidence",
                    "key_model", "native_bpm", "native_camelot", "native_key_root", "calibration_version"]
        sqlite3_prepare_v2(db, "SELECT \(cols.joined(separator: ",")) FROM track_features WHERE match_key = ?", -1, &st, nil)
        defer { sqlite3_finalize(st) }
        sqlite3_bind_text(st, 1, key, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        var out: [String: String] = [:]
        if sqlite3_step(st) == SQLITE_ROW {
            for (i, c) in cols.enumerated() {
                out[c] = sqlite3_column_text(st, Int32(i)).map { String(cString: $0) } ?? "nil"
            }
        }
        return out
    }

    func testCalibrationIsAppliedKeptInLineAndReversible() async throws {
        let dbPath = dir + "/analyzer.db"
        let store = try FeatureStore(path: dbPath)
        try store.upsertBatch([row("a"), row("b", embedding: [0, 1, 0, 0], model: "clap-v2"), row("c", embedding: nil)])
        let calPath = try writeCalibration(version: "v1",
                                           tracks: #"{"a":[120,0.9,"8A",0.8],"c":[null,null,"5A",0.7]}"#)

        var outcome = await CalibrationBackfill(store: store, path: calPath).run()
        XCTAssertEqual(outcome.updated, 3)
        var a = values(dbPath, "a")
        XCTAssertEqual(a["energy"], "1.0")
        XCTAssertEqual(a["energy_model"], SoundCalibration.energyModel)
        XCTAssertEqual(a["json_extract(attributes,'$.valence')"], "0.5")
        XCTAssertEqual(a["json_extract(attributes,'$.arousal')"], "0.4", "other attributes stay")
        XCTAssertEqual(a["bpm"], "120.0"); XCTAssertEqual(a["native_bpm"], "90.0")
        XCTAssertEqual(a["camelot"], "8A"); XCTAssertEqual(a["key_root"], "A"); XCTAssertEqual(a["key_mode"], "minor")
        XCTAssertEqual(a["native_camelot"], "10B"); XCTAssertEqual(a["native_key_root"], "D")
        XCTAssertEqual(a["calibration_version"], "v1")
        // vector of another CLAP model: heads not applied, row still stamped
        let b = values(dbPath, "b")
        XCTAssertEqual(b["energy"], "0.9"); XCTAssertEqual(b["calibration_version"], "v1")
        // no vector: only the key override
        let c = values(dbPath, "c")
        XCTAssertEqual(c["camelot"], "5A"); XCTAssertEqual(c["energy"], "0.9")

        // Second pass: nothing to do
        outcome = await CalibrationBackfill(store: store, path: calPath).run()
        XCTAssertEqual(outcome.updated, 0)

        // A re-analysis of "a" (new native tempo, level-based energy again) un-stamps it; the next pass redoes it
        // and keeps the NEW native tempo.
        try store.upsertBatch([row("a", bpm: 100)])
        a = values(dbPath, "a")
        XCTAssertEqual(a["calibration_version"], "nil"); XCTAssertEqual(a["native_bpm"], "nil")
        outcome = await CalibrationBackfill(store: store, path: calPath).run()
        XCTAssertEqual(outcome.updated, 1)
        a = values(dbPath, "a")
        XCTAssertEqual(a["bpm"], "120.0"); XCTAssertEqual(a["native_bpm"], "100.0")
        XCTAssertEqual(a["energy_model"], SoundCalibration.energyModel)

        // A new calibration without the override gives the analyzer's own tempo and key back.
        let cal2 = try writeCalibration(version: "v2", tracks: "{}")
        outcome = await CalibrationBackfill(store: store, path: cal2).run()
        XCTAssertEqual(outcome.updated, 3)
        a = values(dbPath, "a")
        XCTAssertEqual(a["bpm"], "100.0"); XCTAssertEqual(a["bpm_confidence"], "0.2"); XCTAssertEqual(a["native_bpm"], "nil")
        XCTAssertEqual(a["camelot"], "10B"); XCTAssertEqual(a["key_root"], "D"); XCTAssertEqual(a["key_confidence"], "nil")
        XCTAssertEqual(values(dbPath, "c")["camelot"], "10B")
    }

    func testOverriddenKeyGivesBackTheAnalyzersConfidenceAndModel() async throws {
        let dbPath = dir + "/analyzer.db"
        let store = try FeatureStore(path: dbPath)
        try store.upsertBatch([row("a", keyConfidence: 0.42, keyModel: "hpcp-learned-v1")])
        XCTAssertEqual(store.featureRow(path: "/m/a.flac", mtime: 1)?.keyConfidence, 0.42)
        XCTAssertEqual(store.featureRow(path: "/m/a.flac", mtime: 1)?.keyModel, "hpcp-learned-v1")

        let cal = try writeCalibration(version: "v1", tracks: #"{"a":[null,null,"8A",0.8]}"#)
        _ = await CalibrationBackfill(store: store, path: cal).run()
        var a = values(dbPath, "a")
        XCTAssertEqual(a["camelot"], "8A"); XCTAssertEqual(a["key_confidence"], "0.8")
        XCTAssertEqual(a["key_model"], SoundCalibration.overrideKeyModel)

        let cal2 = try writeCalibration(version: "v2", tracks: "{}")
        _ = await CalibrationBackfill(store: store, path: cal2).run()
        a = values(dbPath, "a")
        XCTAssertEqual(a["camelot"], "10B"); XCTAssertEqual(a["key_confidence"], "0.42")
        XCTAssertEqual(a["key_model"], "hpcp-learned-v1")
    }

    func testKeyBackfillMovesRowsToTheLearnedEstimatorWithoutUndoingCalibration() async throws {
        let dbPath = dir + "/analyzer.db"
        let store = try FeatureStore(path: dbPath)
        try store.upsertBatch([row("a"), row("b"), row("c"), row("d", keyConfidence: 0.6, keyModel: KeyAnalyzer.model)])
        let cal = try writeCalibration(version: "v1", tracks: #"{"b":[null,null,"8A",0.8]}"#)
        _ = await CalibrationBackfill(store: store, path: cal).run()
        XCTAssertEqual(Set(store.tracksNeedingKey(limit: 10).map(\.matchKey)), ["a", "b", "c"], "d is already current")

        let at = "2026-12-20T12:00:00Z"
        try store.setKeyBackfill(matchKey: "a", camelot: "5A", root: "C", mode: "minor", confidence: 0.7, checkedAt: at)
        try store.setKeyBackfill(matchKey: "b", camelot: "5A", root: "C", mode: "minor", confidence: 0.7, checkedAt: at)
        try store.setKeyBackfill(matchKey: "c", camelot: nil, root: nil, mode: nil, confidence: nil, checkedAt: at)

        let a = values(dbPath, "a")
        XCTAssertEqual(a["camelot"], "5A"); XCTAssertEqual(a["key_root"], "C"); XCTAssertEqual(a["key_mode"], "minor")
        XCTAssertEqual(a["key_confidence"], "0.7"); XCTAssertEqual(a["key_model"], KeyAnalyzer.model)
        XCTAssertEqual(a["calibration_version"], "v1", "a new key alone does not make the calibration stale")
        // Essentia's key stays on top; the new estimate waits underneath.
        var b = values(dbPath, "b")
        XCTAssertEqual(b["camelot"], "8A"); XCTAssertEqual(b["native_camelot"], "5A"); XCTAssertEqual(b["native_key_root"], "C")
        // A file that could not be decoded keeps its key and is not retried.
        XCTAssertEqual(values(dbPath, "c")["camelot"], "10B")
        XCTAssertTrue(store.tracksNeedingKey(limit: 10).isEmpty)
        XCTAssertEqual(store.currentKeyCount(), 3)

        // Without the override, b shows the learned key with its confidence.
        let cal2 = try writeCalibration(version: "v2", tracks: "{}")
        _ = await CalibrationBackfill(store: store, path: cal2).run()
        b = values(dbPath, "b")
        XCTAssertEqual(b["camelot"], "5A"); XCTAssertEqual(b["key_confidence"], "0.7"); XCTAssertEqual(b["key_model"], KeyAnalyzer.model)
    }

    func testLoudnessBackfillLeavesCalibratedEnergyAlone() async throws {
        let dbPath = dir + "/analyzer.db"
        let store = try FeatureStore(path: dbPath)
        try store.upsertBatch([row("a"), row("b")])
        try store.setLoudness(matchKey: "b", loudness: -9, checkedAt: "2026-12-20T00:00:00Z")
        let cal = try writeCalibration(version: "v1", tracks: "{}")
        _ = await CalibrationBackfill(store: store, path: cal).run()
        XCTAssertEqual(values(dbPath, "a")["energy_model"], SoundCalibration.energyModel)

        // b has loudness and calibrated energy: nothing to decode. a still lacks loudness.
        XCTAssertEqual(store.tracksNeedingLoudness(limit: 10).map(\.matchKey), ["a"])
        try store.setBackfill(matchKey: "a", loudness: -8, energy: 0.2, checkedAt: "2026-12-20T01:00:00Z")
        let a = values(dbPath, "a")
        XCTAssertEqual(a["energy"], "1.0", "the calibrated energy stays")
        XCTAssertEqual(a["energy_model"], SoundCalibration.energyModel)
        XCTAssertEqual(a["calibration_version"], "v1", "so the row does not need calibrating again")
        XCTAssertTrue(store.tracksNeedingLoudness(limit: 10).isEmpty)
    }

    func testKeyBackfillWorksThroughEveryRowWithTwoWorkers() async throws {
        let store = try FeatureStore(path: dir + "/analyzer.db")
        try store.upsertBatch((0..<5).map { row("m\($0)") })     // files that do not exist
        let attempted = await KeyBackfill(store: store, batch: 3, throttleMs: 0, workers: 2).run { _ in }
        XCTAssertEqual(attempted, 5)
        XCTAssertTrue(store.tracksNeedingKey(limit: 10).isEmpty, "each attempted row is stamped, also a failed one")
    }

    func testANewKeyChangesTheContentSignatureSoClientsPullIt() throws {
        let store = try FeatureStore(path: dir + "/analyzer.db")
        try store.upsertBatch([row("a"), row("b")])
        func check(_ key: String, _ at: String) throws {
            try store.setKeyBackfill(matchKey: key, camelot: "5A", root: "C", mode: "minor", confidence: 0.7, checkedAt: at)
        }
        let before = store.contentSignature()
        try check("a", "2026-12-20T12:00:00Z")
        let after = store.contentSignature()
        XCTAssertNotEqual(before, after)
        XCTAssertEqual(after, store.contentSignature(), "stable while nothing changes")
        try check("b", "2026-12-20T12:00:05Z")
        XCTAssertNotEqual(after, store.contentSignature(), "a finished pass counts to the second")

        // A pass that is still running: at most one new signature per hour.
        try check("a", "2999-01-01T10:00:00Z")
        let running = store.contentSignature()
        try check("b", "2999-01-01T10:20:00Z")
        XCTAssertEqual(running, store.contentSignature())
        try check("b", "2999-01-01T11:00:00Z")
        XCTAssertNotEqual(running, store.contentSignature())
    }

    func testNoCalibrationFileDoesNothing() async throws {
        let store = try FeatureStore(path: dir + "/analyzer.db")
        try store.upsertBatch([row("a")])
        let outcome = await CalibrationBackfill(store: store, path: dir + "/missing.json").run()
        XCTAssertNil(outcome.version)
        XCTAssertEqual(outcome.updated, 0)
    }
}
