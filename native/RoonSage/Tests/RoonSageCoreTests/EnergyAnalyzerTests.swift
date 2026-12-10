import AnalyzerCore
import CLAPEngine
import Foundation
import SQLite3
import XCTest

/// Energy on the AudioMuse-AI v3.4.0 scale: per-frame dBFS level, stretched over
/// the band music occupies, so values spread over 0…1 instead of bunching in 0…0.4.
final class EnergyAnalyzerTests: XCTestCase {

    private func sine(amplitude: Float, seconds: Double = 2, sampleRate: Double = 22050) -> [Float] {
        let n = Int(seconds * sampleRate)
        return (0..<n).map { amplitude * sin(2 * .pi * 440 * Float($0) / Float(sampleRate)) }
    }

    func testSilenceIsZero() {
        XCTAssertEqual(EnergyAnalyzer.perceptual([Float](repeating: 0, count: 44100)), 0)
        XCTAssertEqual(EnergyAnalyzer.perceptual([]), 0)
    }

    func testFullScaleIsTop() {
        // A full-scale sine has RMS 0.707 = −3 dBFS → level 0.95 → top of the band.
        XCTAssertEqual(EnergyAnalyzer.perceptual(sine(amplitude: 1)), 1, accuracy: 0.01)
    }

    func testQuietMaterialIsLowButNotZero() {
        // −30 dBFS RMS → level 0.5 → (0.5 − 0.30) / 0.65 ≈ 0.31.
        let amp = Float(pow(10, -30.0 / 20) * 2.0.squareRoot())
        XCTAssertEqual(EnergyAnalyzer.perceptual(sine(amplitude: amp)), 0.31, accuracy: 0.02)
    }

    func testLouderIsMoreEnergetic() {
        let levels: [Float] = [0.02, 0.05, 0.1, 0.3, 0.8]
        let e = levels.map { EnergyAnalyzer.perceptual(sine(amplitude: $0)) }
        XCTAssertEqual(e, e.sorted(), "energy must rise with level")
    }

    func testOldRMSValuesSpreadOverTheScale() {
        // The library's old raw-RMS values bunched in 0.05…0.4; on the new scale
        // they must use most of 0…1 and keep their order.
        let old = [0.02, 0.05, 0.1, 0.168, 0.25, 0.4]
        let new = old.map(EnergyAnalyzer.fromLegacyRMS)
        XCTAssertEqual(new, new.sorted())
        XCTAssertLessThan(new.first!, 0.25)
        XCTAssertGreaterThan(new.last!, 0.85)
        XCTAssertEqual(EnergyAnalyzer.fromLegacyRMS(0), 0)
    }

    func testFreshRowCarriesTheCurrentModel() throws {
        let path = NSTemporaryDirectory() + "fs_energy_\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = try FeatureStore(path: path)
        try store.upsert(TrackFeatureRow(
            matchKey: "a\u{1f}t", artist: "A", title: "T", album: nil, year: nil,
            filePath: "/m/a.flac", fileMtime: 1, bpm: 120, bpmConfidence: 1,
            keyRoot: "C", keyMode: "major", camelot: "8B", energy: 0.7, duration: 100,
            tags: nil, analyzedAt: "2026-12-10T00:00:00Z"))
        let r = try XCTUnwrap(store.featureRow(path: "/m/a.flac", mtime: 1))
        XCTAssertEqual(r.energyModel, EnergyAnalyzer.model)
        XCTAssertEqual(store.energyCurrentCount(), 1)
    }

    func testMigrationConvertsOldEnergyToTheNewScale() throws {
        let path = NSTemporaryDirectory() + "fs_energy_old_\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        // A database from before energy_model existed, with an old RMS value.
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        let sql = """
            CREATE TABLE track_features (
              match_key TEXT PRIMARY KEY, artist TEXT, title TEXT, album TEXT, year INTEGER,
              file_path TEXT NOT NULL, file_mtime REAL NOT NULL, bpm REAL, bpm_confidence REAL,
              key_root TEXT, key_mode TEXT, camelot TEXT, energy REAL, duration REAL,
              tags TEXT, analyzed_at TEXT NOT NULL);
            INSERT INTO track_features VALUES ('a\u{1f}t','A','T',NULL,NULL,'/m/a.flac',1,120,1,'C','major','8B',0.168,100,NULL,'2026-07-01');
            """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        let store = try FeatureStore(path: path)
        let r = try XCTUnwrap(store.featureRow(path: "/m/a.flac", mtime: 1))
        XCTAssertEqual(r.energy, EnergyAnalyzer.fromLegacyRMS(0.168), accuracy: 1e-9)
        XCTAssertEqual(r.energyModel, EnergyAnalyzer.estimatedModel)
        XCTAssertEqual(store.energyCurrentCount(), 0, "an estimate is not yet the real per-frame value")

        // Opening again must not convert a second time.
        let again = try FeatureStore(path: path)
        let r2 = try XCTUnwrap(again.featureRow(path: "/m/a.flac", mtime: 1))
        XCTAssertEqual(r2.energy, r.energy, accuracy: 1e-12)
    }

    func testBackfillRefinesEnergyAndKeepsExistingLoudness() throws {
        let path = NSTemporaryDirectory() + "fs_energy_bf_\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = try FeatureStore(path: path)
        try store.upsert(TrackFeatureRow(
            matchKey: "a\u{1f}t", artist: "A", title: "T", album: nil, year: nil,
            filePath: "/m/a.flac", fileMtime: 1, bpm: 120, bpmConfidence: 1,
            keyRoot: "C", keyMode: "major", camelot: "8B", energy: 0.4, duration: 100,
            tags: nil, analyzedAt: "2026-07-01", loudness: -9.5,
            energyModel: EnergyAnalyzer.estimatedModel))
        XCTAssertEqual(store.tracksNeedingLoudness(limit: 10).count, 1, "an estimated energy is picked up")
        try store.setBackfill(matchKey: "a\u{1f}t", loudness: -20, energy: 0.66, checkedAt: "2026-12-10")
        let r = try XCTUnwrap(store.featureRow(path: "/m/a.flac", mtime: 1))
        XCTAssertEqual(r.energy, 0.66, accuracy: 1e-9)
        XCTAssertEqual(r.energyModel, EnergyAnalyzer.model)
        XCTAssertEqual(r.loudness ?? 0, -9.5, accuracy: 1e-9, "an existing loudness must not be overwritten")
        XCTAssertTrue(store.tracksNeedingLoudness(limit: 10).isEmpty, "done rows are not picked up again")
    }

    func testUnreadableFileIsNotRetried() throws {
        let path = NSTemporaryDirectory() + "fs_energy_nr_\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = try FeatureStore(path: path)
        try store.upsert(TrackFeatureRow(
            matchKey: "a\u{1f}t", artist: "A", title: "T", album: nil, year: nil,
            filePath: "/m/weg.flac", fileMtime: 1, bpm: 120, bpmConfidence: 1,
            keyRoot: "C", keyMode: "major", camelot: "8B", energy: 0.4, duration: 100,
            tags: nil, analyzedAt: "2026-07-01", loudness: -9.5,
            energyModel: EnergyAnalyzer.estimatedModel))
        try store.setBackfill(matchKey: "a\u{1f}t", loudness: nil, energy: nil, checkedAt: "2026-12-10")
        let r = try XCTUnwrap(store.featureRow(path: "/m/weg.flac", mtime: 1))
        XCTAssertEqual(r.energy, 0.4, accuracy: 1e-9, "the estimate stays when the file can't be decoded")
        XCTAssertTrue(store.tracksNeedingLoudness(limit: 10).isEmpty)
    }
}
