@testable import AnalyzerCore
import AudioAnalysis
import Foundation
import GRDB
@testable import RoonSageCore
import XCTest

final class TasteV2Tests: XCTestCase {

    // MARK: - Cholesky & Logistic Regression

    func testCholeskySolverExact() {
        // SPD matrix [[4, 12, -16], [12, 37, -43], [-16, -43, 98]] * [1, 2, 3] = [-20, -43, 192]
        var a: [Double] = [
            4, 12, -16,
            12, 37, -43,
            -16, -43, 98,
        ]
        let b: [Double] = [-20, -43, 192]
        let x = CholeskySolver.solve(matrix: &a, rhs: b, n: 3)
        XCTAssertNotNil(x)
        XCTAssertEqual(x![0], 1.0, accuracy: 1e-9)
        XCTAssertEqual(x![1], 2.0, accuracy: 1e-9)
        XCTAssertEqual(x![2], 3.0, accuracy: 1e-9)
    }

    func testLogisticRegressionSeparableAUC() {
        var rng = SplitMix64RNG(seed: 123)
        let rows = 120
        let cols = 4
        var xFlat: [Double] = []
        var y: [Double] = []
        for i in 0..<rows {
            let label = i < rows / 2 ? 0.0 : 1.0
            let shift = label == 1.0 ? 2.0 : -2.0
            for _ in 0..<cols { xFlat.append(shift + rng.nextGaussian() * 0.6) }
            y.append(label)
        }
        let w = LogisticRegression.fit(xFlat: xFlat, rows: rows, cols: cols, y: y, lambda: 1.0, iterations: 12)
        XCTAssertEqual(w.count, cols + 1)
        let scores = LogisticRegression.score(xFlat: xFlat.map { Float($0) }, rows: rows, cols: cols, weights: w)
        let auc = LogisticRegression.auc(scores: scores.map { Double($0) }, labels: y)
        XCTAssertGreaterThan(auc, 0.99)
    }

    func testRidgeRegressionRecoversWeights() {
        var rng = SplitMix64RNG(seed: 9)
        let rows = 100
        let cols = 3
        var xFlat: [Double] = []
        var y: [Double] = []
        for _ in 0..<rows {
            let x0 = rng.nextGaussian()
            let x1 = rng.nextGaussian()
            let x2 = rng.nextGaussian()
            xFlat.append(contentsOf: [x0, x1, x2])
            y.append(2.0 * x0 - 3.0 * x1 + 0.5 * x2)
        }
        let w = RidgeRegression.fit(xFlat: xFlat, rows: rows, cols: cols, y: y, lambda: 1e-3)
        XCTAssertEqual(w[0], 2.0, accuracy: 1e-2)
        XCTAssertEqual(w[1], -3.0, accuracy: 1e-2)
        XCTAssertEqual(w[2], 0.5, accuracy: 1e-2)
    }

    func testPCAReductionAndSphericalKMeansDeterministic() {
        var rng = SplitMix64RNG(seed: 42)
        let rows = 60
        let dim = 16
        var raw: [Float] = []
        for i in 0..<rows {
            let center: Float = (i < 20) ? 1 : (i < 40 ? -1 : 0)
            for d in 0..<dim {
                let extra: Float = (i >= 40 && d % 2 == 0) ? 1.5 : 0
                raw.append(center + extra + Float(rng.nextGaussian()) * 0.1)
            }
        }
        let r1 = ReducedEmbeddingSpace.reduce(rawFlat: raw, rows: rows, dim: dim, targetDim: 6, seed: 42)
        let r2 = ReducedEmbeddingSpace.reduce(rawFlat: raw, rows: rows, dim: dim, targetDim: 6, seed: 42)
        XCTAssertEqual(r1.dim, 6)
        XCTAssertEqual(r1.vectors, r2.vectors)
        // Row norms should be ~1.0
        var normSq: Float = 0
        for d in 0..<6 { normSq += r1.vectors[d] * r1.vectors[d] }
        XCTAssertEqual(normSq.squareRoot(), 1.0, accuracy: 1e-4)

        let k1 = SphericalKMeans.fit(xFlat: r1.vectors, rows: rows, dim: 6, k: 3, seed: 3)
        let k2 = SphericalKMeans.fit(xFlat: r1.vectors, rows: rows, dim: 6, k: 3, seed: 3)
        XCTAssertEqual(k1.labels, k2.labels)
        XCTAssertEqual(k1.centroids.count, 3)
    }

    // MARK: - RoonPlayTracker

    func testRoonPlayTrackerClassify() {
        XCTAssertEqual(RoonPlayTracker.classify(playedSeconds: 180, lengthSeconds: 200, wasPlaying: true), .completed)
        XCTAssertEqual(RoonPlayTracker.classify(playedSeconds: 110, lengthSeconds: 200, wasPlaying: true), .heard)
        XCTAssertEqual(RoonPlayTracker.classify(playedSeconds: 245, lengthSeconds: 600, wasPlaying: true), .heard)
        XCTAssertEqual(RoonPlayTracker.classify(playedSeconds: 30, lengthSeconds: 200, wasPlaying: true), .skipped)
        XCTAssertEqual(RoonPlayTracker.classify(playedSeconds: 30, lengthSeconds: 200, wasPlaying: false), .stopped)
    }

    func testRoonPlayTrackerScrubGuard() {
        // 2s accumulated play time with seek jumping to 190s must be capped
        let eff = RoonPlayTracker.effectivePlayedSeconds(maxSeek: 190, accumPlayed: 2, joinedSeek: 0)
        XCTAssertLessThan(eff, 10)
    }

    // MARK: - ListenerBalance

    func testListenerBalanceGroupingAndQuotas() {
        let heard: Set<String> = ["radiohead|creep"]
        let artists: [String: Int] = ["radiohead": 5, "blur": 2]
        XCTAssertEqual(ListenerBalance.classify(artist: "Radiohead", title: "Creep", heardSongs: heard, artistCounts: artists),
                       ListenerBalance.heard)
        XCTAssertEqual(ListenerBalance.classify(artist: "Radiohead", title: "Karma Police", heardSongs: heard, artistCounts: artists),
                       ListenerBalance.artist)
        XCTAssertEqual(ListenerBalance.classify(artist: "Blur", title: "Song 2", heardSongs: heard, artistCounts: artists),
                       ListenerBalance.new)

        let shares = ListenerBalance.sampleShares(ownMix: [ListenerBalance.heard: 0.8, ListenerBalance.artist: 0.15, ListenerBalance.new: 0.05],
                                                  outcomes: [:], seed: 7)
        XCTAssertEqual(shares.values.reduce(0, +), 1.0, accuracy: 1e-6)
        XCTAssertLessThanOrEqual(shares[ListenerBalance.heard] ?? 1, ListenerBalance.heardMax + 0.01)
        for g in ListenerBalance.groups {
            XCTAssertGreaterThanOrEqual(shares[g] ?? 0, ListenerBalance.floorShare - 1e-6)
        }
        let q = ListenerBalance.quotas(count: 25, shares: shares)
        XCTAssertEqual(q.values.reduce(0, +), 25)
    }

    // MARK: - AffinityModel fallback on insufficient history

    func testAffinityModelReturnsNilWithTooFewListens() {
        let res = AffinityModel.train(
            keys: ["t1", "t2"],
            reducedFlat: [1, 0, 0, 1],
            dim: 2,
            metaByID: ["t1": UnifiedTrackMeta(id: "t1", title: "A", artist: "X"),
                       "t2": UnifiedTrackMeta(id: "t2", title: "B", artist: "Y")],
            genresByID: [:],
            listens: [CombinedListen(timestamp: 1000, trackID: "t1", artist: "X", title: "A")],
            skips: []
        )
        XCTAssertNil(res)
    }

    // MARK: - CalibrationTrainer head scoring parity

    func testCalibrationTrainerHeadMatchesSoundCalibrationApply() throws {
        var rng = SplitMix64RNG(seed: 55)
        let dim = 8
        let n = 40
        var keys: [String] = []
        var idx: [String: Int] = [:]
        var flat: [Float] = []
        var labels: [String: Double] = [:]
        for i in 0..<n {
            let k = "k\(i)"
            keys.append(k)
            idx[k] = i
            let pos = i >= n / 2
            labels[k] = pos ? 1.0 : 0.0
            for _ in 0..<dim {
                flat.append((pos ? 1.2 : -1.2) + Float(rng.nextGaussian()) * 0.25)
            }
        }
        ReducedEmbeddingSpace.l2NormalizeRows(&flat, rows: n, dim: dim)
        let (stdFlat, mean, scale) = ReducedEmbeddingSpace.standardizeColumns(
            normalizedMatrix: flat, rows: n, dim: dim
        )
        let res = CalibrationTrainer.trainHead(
            standardizedFlat: stdFlat, keys: keys, indexByKey: idx, dim: dim,
            mean: mean, scale: scale, labels: labels, folds: 4, minLabelled: 10, minAUC: 0.5
        )
        XCTAssertNotNil(res.head)
        XCTAssertGreaterThan(res.auc ?? 0, 0.9)

        // Verify parity with SoundCalibration.Head.apply
        let jsonDict: [String: Any] = [
            "format": 1,
            "version": "testv1",
            "energy": [
                "mean": res.head!.mean,
                "scale": res.head!.scale,
                "weights": res.head!.weights,
                "bias": res.head!.bias,
                "quantiles": res.head!.quantiles,
            ],
            "tracks": [:],
        ]
        let data = try JSONSerialization.data(withJSONObject: jsonDict)
        let cal = try JSONDecoder().decode(SoundCalibration.self, from: data)
        let hiScore = cal.energy?.apply(Array(flat[((n - 1) * dim)..<(n * dim)])) ?? 0
        let loScore = cal.energy?.apply(Array(flat[0..<dim])) ?? 1
        XCTAssertGreaterThan(hiScore, loScore)
    }

    // MARK: - GRDB migrations v52-v55

    func testUnifiedSchemaMigrationsAndDAOs() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("unified-db-\(UUID().uuidString).sqlite")
        defer {
            try? FileManager.default.removeItem(at: tmp)
            try? FileManager.default.removeItem(atPath: tmp.path + "-wal")
            try? FileManager.default.removeItem(atPath: tmp.path + "-shm")
        }
        let db = try DatabaseManager(url: tmp)

        try await db.replacePlexMoods([("t1", "Relaxed"), ("t1", "Dreamy")])
        let moods = await db.plexMoodsByTrackID()
        XCTAssertEqual(moods["t1"], ["Relaxed", "Dreamy"])

        let evt = RoonPlayTracker.PlayEvent(
            startedAt: 1_700_000_000, zone: "Living Room", artist: "Miles Davis",
            title: "So What", album: "Kind of Blue", lengthSeconds: 562, playedSeconds: 520,
            outcome: .completed, trackID: "t1"
        )
        try await db.insertRoonPlayEvent(evt)
        let loaded = await db.roonPlayEvents(since: 0)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].outcome, .completed)

        try await db.recordMixVote(trackID: "t1", scheduleID: "s1", vote: "down")
        let banned = await db.bannedTrackIDs()
        XCTAssertTrue(banned.contains("t1"))

        let preset = try await db.saveMixPreset(name: "Test", requestJSON: "{}")
        let presets = await db.listMixPresets()
        XCTAssertEqual(presets.count, 1)
        try await db.deleteMixPreset(id: preset.id)
        let presetsAfter = await db.listMixPresets()
        XCTAssertTrue(presetsAfter.isEmpty)

        try await db.replaceGenreGroups(["Jazz": ["Bebop", "Cool Jazz"]])
        let gg = await db.loadGenreGroups()
        XCTAssertEqual(gg["Jazz"], ["Bebop", "Cool Jazz"])

        try await db.saveCalibrationState(version: "abc123", energyCVAUC: 0.92, valenceCVAUC: 0.85, labelledCount: 1200)
        let cs = await db.loadCalibrationState()
        XCTAssertEqual(cs["version"] as? String, "abc123")
    }
}
