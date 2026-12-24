@testable import AnalyzerCore
import Foundation
import XCTest

final class AnalyzerDiagnosticsTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("roonsage-diag-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testSlowOperationsAndPercentiles() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let diag = AnalyzerDiagnostics(directory: dir)
        let base = Date(timeIntervalSince1970: 1_800_000_000)

        for ms in [100.0, 200.0, 300.0, 400.0, 1_200.0] {
            diag.recordDuration(category: "db", operation: "stats", durationMs: ms, slowThresholdMs: 250, now: base)
        }
        diag.flush()

        let snap = diag.snapshot(now: base)
        let op = try XCTUnwrap(snap.slowestOperations.first { $0.key == "db:stats" })
        XCTAssertEqual(op.count, 5)
        XCTAssertEqual(op.slowCount, 3)
        XCTAssertEqual(op.p50Ms, 300, accuracy: 0.1)
        XCTAssertEqual(op.p95Ms, 1_200, accuracy: 0.1)
        XCTAssertEqual(op.maxMs, 1_200, accuracy: 0.1)
        XCTAssertTrue(snap.recentEvents.contains { $0.kind == "slow_db" })
        XCTAssertEqual(snap.overallStatus, "healthy")

        for ms in [500.0, 600.0] {
            diag.recordDuration(category: "db", operation: "stats", durationMs: ms, slowThresholdMs: 250, now: base)
        }
        diag.flush()
        let degraded = diag.snapshot(now: base)
        XCTAssertEqual(degraded.overallStatus, "degraded")
        XCTAssertTrue(degraded.activeAlerts.contains { $0.code == "repeated_slow_op" })
    }

    func testErrorFingerprintingAndBurstAlert() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let diag = AnalyzerDiagnostics(directory: dir)
        let base = Date(timeIntervalSince1970: 1_800_000_000)

        for i in 0..<5 {
            diag.recordError(
                category: "analysis",
                kind: "decode_failed",
                message: "Failed decoding /Volumes/Music/Album/track_\(i).flac at 2026-12-24T21:00:0\(i)Z",
                now: base.addingTimeInterval(Double(i * 10))
            )
        }

        let snap = diag.snapshot(now: base.addingTimeInterval(60))
        XCTAssertEqual(snap.errorClusters.count, 1)
        XCTAssertEqual(snap.errorClusters.first?.count, 5)
        XCTAssertEqual(snap.errorClusters.first?.recent5mCount, 5)
        XCTAssertTrue(snap.activeAlerts.contains { $0.code == "error_burst" })
    }

    func testMemoryWALAndIdleGrowthAlerts() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let diag = AnalyzerDiagnostics(directory: dir)
        let base = Date(timeIntervalSince1970: 1_800_000_000)

        for i in 0..<10 {
            diag.recordResourceSample(
                memoryMB: 400 + i * 40, // +360 MB while idle
                walBytes: i == 9 ? 80 * 1024 * 1024 : 1024,
                dbBytes: 500 * 1024 * 1024,
                cacheEntries: 1,
                cacheBytes: 1024,
                cacheHits: 8,
                cacheMisses: 2,
                cacheCoalesced: 1,
                activeWorkers: 0,
                now: base.addingTimeInterval(Double(i * 30))
            )
        }

        let snap = diag.snapshot(now: base.addingTimeInterval(300))
        XCTAssertEqual(snap.metrics.httpCacheHitRate, 80, accuracy: 0.1)
        XCTAssertTrue(snap.activeAlerts.contains { $0.code == "memory_growth" })
        XCTAssertTrue(snap.activeAlerts.contains { $0.code == "wal_large" })
    }

    func testStalledPipelineDetection() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let diag = AnalyzerDiagnostics(directory: dir)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        diag.updateStageProgress(stage: "loudness", done: 10, active: true, now: t0)
        XCTAssertTrue(diag.checkStalledStages(stallThresholdSeconds: 180, now: t0.addingTimeInterval(60)).isEmpty)
        let stalled = diag.checkStalledStages(stallThresholdSeconds: 180, now: t0.addingTimeInterval(200))
        XCTAssertEqual(stalled, ["loudness"])
        XCTAssertTrue(diag.snapshot(now: t0.addingTimeInterval(200)).activeAlerts.contains { $0.code == "stage_stalled" })
    }

    func testJSONLPersistenceAndRotation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let diag = AnalyzerDiagnostics(directory: dir, maxFileBytes: 4096)

        for i in 0..<40 {
            diag.recordEvent(
                severity: .warning,
                category: "test",
                kind: "rotation",
                message: "Event \(i) " + String(repeating: "x", count: 160)
            )
        }
        diag.flush()

        let rotated = dir.appendingPathComponent("events.jsonl.1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: rotated.path))
        let events = AnalyzerDiagnostics.readPersistedEvents(from: dir, limit: 100)
        XCTAssertGreaterThan(events.count, 10)
        XCTAssertTrue(events.last?.message.hasPrefix("Event 39 ") == true)
    }

    func testFeatureStoreUnreadableReasonAndWALCheckpoint() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbPath = dir.appendingPathComponent("test.db").path
        let store = try FeatureStore(path: dbPath)

        try store.markUnreadable(path: "/tmp/bad.flac", mtime: 123.0, at: "2026-12-24T21:00:00Z", reason: "Corrupt FLAC frame")
        let items = store.unreadableFiles()
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.lastError, "Corrupt FLAC frame")
        XCTAssertGreaterThanOrEqual(store.walSizeBytes(), 0)
        XCTAssertTrue(store.checkpointWAL())
    }

    func testHTTPServerDiagnosticsAuthAndSyncStart() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try FeatureStore(path: dir.appendingPathComponent("http.db").path)
        let port: UInt16 = 57693
        let server = HTTPServer(port: port, store: store, token: "diag-secret")
        try server.start()
        defer { server.stop() }

        // Binding the same port immediately must throw synchronously.
        let duplicate = HTTPServer(port: port, store: store, token: "diag-secret")
        XCTAssertThrowsError(try duplicate.start())

        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        let session = URLSession(configuration: cfg)

        let (_, healthResp) = try await session.data(from: URL(string: "http://127.0.0.1:\(port)/health")!)
        XCTAssertEqual((healthResp as? HTTPURLResponse)?.statusCode, 200)

        let (healthData, _) = try await session.data(from: URL(string: "http://127.0.0.1:\(port)/health")!)
        let healthObj = try XCTUnwrap(JSONSerialization.jsonObject(with: healthData) as? [String: Any])
        XCTAssertNotNil(healthObj["alerts"])

        let (diagData, diagResp) = try await session.data(from: URL(string: "http://127.0.0.1:\(port)/diagnostics")!)
        let httpDiag = try XCTUnwrap(diagResp as? HTTPURLResponse)
        XCTAssertEqual(httpDiag.statusCode, 200)
        XCTAssertNil(httpDiag.value(forHTTPHeaderField: "Access-Control-Allow-Origin"))
        let snap = try JSONDecoder().decode(DiagnosticsSnapshot.self, from: diagData)
        XCTAssertGreaterThanOrEqual(snap.metrics.totalHttpRequests, 2)
    }
}
