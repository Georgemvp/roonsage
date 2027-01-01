import AudioAnalysis
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import GRDB

/// Trains CLAP energy & valence calibration heads in-process from Plex mood labels,
/// matching `mediasage-roon/backend/audio.py` (`compute_energy` & `compute_valence`).
/// Writes `SoundCalibration` format 1 JSON atomically so `CalibrationBackfill` applies
/// it identically to every row in `track_features`.
public enum CalibrationTrainer {

    public static let energyHigh: Set<String> = [
        "Energetic", "Aggressive", "Intense", "Fiery", "Rowdy", "Raucous", "Boisterous", "Rollicking",
        "Exuberant", "Exciting", "Explosive", "Pulsing", "Urgent", "Visceral", "Volatile", "Rambunctious",
        "Driving", "Manic", "Thrilling", "Euphoric", "Brash", "Hostile", "Fierce", "Angry", "Belligerent",
        "Kinetic", "Hyper", "Bombastic", "Lively",
    ]

    public static let energyLow: Set<String> = [
        "Calm/Peaceful", "Soothing", "Gentle", "Soft/Quiet", "Relaxed", "Laid-Back/Mellow", "Delicate",
        "Meditative", "Ethereal", "Dreamy", "Restrained", "Reserved", "Sparse", "Lazy", "Languid",
        "Tender", "Intimate", "Weary", "Somber",
    ]

    public static let valenceBright: Set<String> = [
        "Cheerful", "Happy", "Sunny", "Joyous", "Playful", "Upbeat", "Bright", "Fun", "Exuberant",
        "Carefree", "Celebratory", "Summery",
    ]

    public static let valenceDark: Set<String> = [
        "Sad", "Melancholy", "Gloomy", "Dark", "Brooding", "Bleak", "Somber", "Plaintive", "Poignant",
        "Tense/Anxious", "Ominous",
    ]

    public static let defaultEmbeddingModel = "clap-larger_clap_music_and_speech-v3"

    public struct TrainingReport: Sendable, Codable {
        public let version: String?
        public let changed: Bool
        public let embeddingModel: String
        public let embeddingCount: Int
        public let energyLabelled: Int
        public let energyCVAUC: Double?
        public let energyCVAccuracy: Double?
        public let valenceLabelled: Int
        public let valenceCVAUC: Double?
        public let overridesPreserved: Int
        public let updatedRows: Int
        public let error: String?
    }

    struct SerializedHead: Codable {
        let mean: [Float]
        let scale: [Float]
        let weights: [Float]
        let bias: Float
        let quantiles: [Float]
    }

    private struct SerializedCalibration: Codable {
        let format: Int
        let embedding_dim: Int?
        let embedding_model: String?
        let energy: SerializedHead?
        let valence: SerializedHead?
        let tracks: [String: [LooseJSON]]
        let version: String
        let created_at: String
    }

    private enum LooseJSON: Codable {
        case number(Double)
        case string(String)
        case null

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() { self = .null } else if let d = try? c.decode(Double.self) { self = .number(d) } else if let s = try? c.decode(String.self) { self = .string(s) } else { self = .null }
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .number(let d): try c.encode(d)
            case .string(let s): try c.encode(s)
            case .null: try c.encodeNil()
            }
        }
    }

    /// Derives binary labels (1 = high/bright, 0 = low/dark) from track moods, dropping ambiguous tracks.
    public static func binaryLabels(
        moodsByMatchKey: [String: Set<String>],
        positive: Set<String>,
        negative: Set<String>
    ) -> [String: Double] {
        var out: [String: Double] = [:]
        out.reserveCapacity(moodsByMatchKey.count / 2)
        for (mk, moods) in moodsByMatchKey {
            let isPos = !moods.isDisjoint(with: positive)
            let isNeg = !moods.isDisjoint(with: negative)
            if isPos != isNeg {
                out[mk] = isPos ? 1.0 : 0.0
            }
        }
        return out
    }

    /// Trains one standardized logistic head with 5-fold cross-validation.
    static func trainHead(
        standardizedFlat: [Float],
        keys: [String],
        indexByKey: [String: Int],
        dim: Int,
        mean: [Double],
        scale: [Double],
        labels: [String: Double],
        folds: Int = 5,
        minLabelled: Int = 200,
        minAUC: Double = 0.0
    ) -> (head: SerializedHead?, auc: Double?, accuracy: Double?, labelled: Int) {
        let labelledKeys = keys.filter { labels[$0] != nil }
        guard labelledKeys.count >= minLabelled else { return (nil, nil, nil, labelledKeys.count) }
        let yAll = labelledKeys.map { labels[$0]! }
        let posCount = yAll.filter { $0 >= 0.5 }.count
        guard posCount > 0, posCount < labelledKeys.count else { return (nil, nil, nil, labelledKeys.count) }

        var aFlat = [Double](repeating: 0, count: labelledKeys.count * dim)
        for (i, k) in labelledKeys.enumerated() {
            let srcRow = indexByKey[k]!
            let srcBase = srcRow * dim
            let dstBase = i * dim
            for c in 0..<dim { aFlat[dstBase + c] = Double(standardizedFlat[srcBase + c]) }
        }

        // Deterministic 5-fold assignment (matches numpy default_rng(7) spirit)
        var rng = SplitMix64RNG(seed: 7)
        let foldIds = (0..<labelledKeys.count).map { _ in rng.nextInt(upperBound: folds) }
        var aucs: [Double] = []
        var accs: [Double] = []
        let expectedTest = max(1, labelledKeys.count / max(1, folds) + 1)
        let expectedTrain = max(1, labelledKeys.count - expectedTest + 1)
        for f in 0..<folds {
            var trainX: [Double] = []
            var trainY: [Double] = []
            var testX: [Double] = []
            var testY: [Double] = []
            trainX.reserveCapacity(expectedTrain * dim)
            trainY.reserveCapacity(expectedTrain)
            testX.reserveCapacity(expectedTest * dim)
            testY.reserveCapacity(expectedTest)
            for i in 0..<labelledKeys.count {
                let slice = aFlat[(i * dim)..<((i + 1) * dim)]
                if foldIds[i] == f {
                    testX.append(contentsOf: slice)
                    testY.append(yAll[i])
                } else {
                    trainX.append(contentsOf: slice)
                    trainY.append(yAll[i])
                }
            }
            let trainRows = trainY.count
            let testRows = testY.count
            guard trainRows > 0, testRows > 0 else { continue }
            let w = LogisticRegression.fit(xFlat: trainX, rows: trainRows, cols: dim, y: trainY, lambda: 10.0)
            let testFloat = testX.map { Float($0) }
            let preds = LogisticRegression.score(xFlat: testFloat, rows: testRows, cols: dim, weights: w)
            let predD = preds.map { Double($0) }
            let foldAUC = LogisticRegression.auc(scores: predD, labels: testY)
            if foldAUC.isFinite { aucs.append(foldAUC) }
            var correct = 0
            for i in 0..<testRows where (predD[i] > 0.0) == (testY[i] >= 0.5) {
                correct += 1
            }
            accs.append(Double(correct) / Double(testRows))
        }

        let meanAUC = aucs.isEmpty ? nil : aucs.reduce(0, +) / Double(aucs.count)
        let meanAcc = accs.isEmpty ? nil : accs.reduce(0, +) / Double(accs.count)
        if let meanAUC, meanAUC < minAUC {
            return (nil, round3(meanAUC), meanAcc.map(round3), labelledKeys.count)
        }

        let finalW = LogisticRegression.fit(xFlat: aFlat, rows: labelledKeys.count, cols: dim, y: yAll, lambda: 10.0)
        let allScores = LogisticRegression.score(xFlat: standardizedFlat, rows: keys.count, cols: dim, weights: finalW)
        let quantiles = LogisticRegression.quantiles101(values: allScores)

        let head = SerializedHead(
            mean: mean.map { Float($0) },
            scale: scale.map { Float($0) },
            weights: finalW.prefix(dim).map { Float($0) },
            bias: Float(finalW[dim]),
            quantiles: quantiles
        )
        return (head, meanAUC.map(round3), meanAcc.map(round3), labelledKeys.count)
    }

    /// Reads CLAP embeddings from `store`, trains energy & valence heads against `moodsByMatchKey`,
    /// preserves any existing track-level overrides in `outputPath`, writes JSON atomically, and runs
    /// `CalibrationBackfill` in-process.
    public static func trainAndApply(
        store: FeatureStore,
        moodsByMatchKey: [String: Set<String>],
        outputPath: String = SoundCalibration.defaultPath(),
        embeddingModel: String = defaultEmbeddingModel,
        minLabelled: Int = 200
    ) async -> TrainingReport {
        // Scope raw loaded rows so ~328 MB of duplicate arrays release before standardization & training.
        let prepared: (keys: [String], indexByKey: [String: Int], dim: Int, stdFlat: [Float], mean: [Double], scale: [Double])? = {
            let loaded = store.embeddingsForCalibration(model: embeddingModel)
            guard let dim = loaded.first?.vec.count, dim > 0 else { return nil }
            let filtered = loaded.filter { $0.vec.count == dim }
            let keys = filtered.map(\.key)
            var indexByKey: [String: Int] = [:]
            indexByKey.reserveCapacity(keys.count)
            var flat = [Float](repeating: 0, count: keys.count * dim)
            for (i, item) in filtered.enumerated() {
                indexByKey[item.key] = i
                flat.replaceSubrange((i * dim)..<((i + 1) * dim), with: item.vec)
            }
            ReducedEmbeddingSpace.l2NormalizeRows(&flat, rows: keys.count, dim: dim)
            let (stdFlat, mean, scale) = ReducedEmbeddingSpace.standardizeColumns(
                normalizedMatrix: flat, rows: keys.count, dim: dim
            )
            return (keys, indexByKey, dim, stdFlat, mean, scale)
        }()
        guard let prepared else {
            return TrainingReport(version: nil, changed: false, embeddingModel: embeddingModel,
                                  embeddingCount: 0, energyLabelled: 0, energyCVAUC: nil,
                                  energyCVAccuracy: nil, valenceLabelled: 0, valenceCVAUC: nil,
                                  overridesPreserved: 0, updatedRows: 0,
                                  error: "No embeddings found for model \(embeddingModel)")
        }
        let keys = prepared.keys
        let indexByKey = prepared.indexByKey
        let dim = prepared.dim
        let stdFlat = prepared.stdFlat
        let mean = prepared.mean
        let scale = prepared.scale

        let eLabels = binaryLabels(moodsByMatchKey: moodsByMatchKey, positive: energyHigh, negative: energyLow)
        let vLabels = binaryLabels(moodsByMatchKey: moodsByMatchKey, positive: valenceBright, negative: valenceDark)

        let energyRes = trainHead(
            standardizedFlat: stdFlat, keys: keys, indexByKey: indexByKey, dim: dim,
            mean: mean, scale: scale, labels: eLabels, minLabelled: minLabelled, minAUC: 0.0
        )
        let valenceRes = trainHead(
            standardizedFlat: stdFlat, keys: keys, indexByKey: indexByKey, dim: dim,
            mean: mean, scale: scale, labels: vLabels, minLabelled: minLabelled, minAUC: 0.75
        )

        // Preserve any external per-track BPM/key overrides already in calibration.json
        var preservedTracks: [String: [LooseJSON]] = [:]
        if let existing = SoundCalibration.load(path: outputPath) {
            for (mk, ov) in existing.tracks {
                preservedTracks[mk] = [
                    ov.bpm.map(LooseJSON.number) ?? .null,
                    ov.bpmConfidence.map(LooseJSON.number) ?? .null,
                    ov.camelot.map(LooseJSON.string) ?? .null,
                    ov.keyConfidence.map(LooseJSON.number) ?? .null,
                ]
            }
        }

        // Compute deterministic version hash
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let nowISO = ISO8601DateFormatter().string(from: Date())
        let payloadForHash = SerializedCalibration(
            format: 1,
            embedding_dim: dim,
            embedding_model: embeddingModel,
            energy: energyRes.head,
            valence: valenceRes.head,
            tracks: preservedTracks,
            version: "",
            created_at: ""
        )
        guard let hashData = try? encoder.encode(payloadForHash) else {
            return TrainingReport(version: nil, changed: false, embeddingModel: embeddingModel,
                                  embeddingCount: keys.count, energyLabelled: energyRes.labelled,
                                  energyCVAUC: energyRes.auc, energyCVAccuracy: energyRes.accuracy,
                                  valenceLabelled: valenceRes.labelled, valenceCVAUC: valenceRes.auc,
                                  overridesPreserved: preservedTracks.count, updatedRows: 0,
                                  error: "Failed to encode calibration payload")
        }
        let version = Insecure.SHA1.hash(data: hashData)
            .map { String(format: "%02x", $0) }.joined().prefix(12).description

        let existingVersion = SoundCalibration.load(path: outputPath)?.version
        let changed = existingVersion != version
        if changed {
            let finalPayload = SerializedCalibration(
                format: 1,
                embedding_dim: dim,
                embedding_model: embeddingModel,
                energy: energyRes.head,
                valence: valenceRes.head,
                tracks: preservedTracks,
                version: version,
                created_at: nowISO
            )
            do {
                let data = try encoder.encode(finalPayload)
                let url = URL(fileURLWithPath: outputPath)
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true
                )
                try data.write(to: url, options: .atomic)
            } catch {
                return TrainingReport(version: version, changed: false, embeddingModel: embeddingModel,
                                      embeddingCount: keys.count, energyLabelled: energyRes.labelled,
                                      energyCVAUC: energyRes.auc, energyCVAccuracy: energyRes.accuracy,
                                      valenceLabelled: valenceRes.labelled, valenceCVAUC: valenceRes.auc,
                                      overridesPreserved: preservedTracks.count, updatedRows: 0,
                                      error: "Write failed: \(error.localizedDescription)")
            }
        }

        let backfillOutcome = await CalibrationBackfill(store: store, path: outputPath).run()
        return TrainingReport(
            version: version,
            changed: changed,
            embeddingModel: embeddingModel,
            embeddingCount: keys.count,
            energyLabelled: energyRes.labelled,
            energyCVAUC: energyRes.auc,
            energyCVAccuracy: energyRes.accuracy,
            valenceLabelled: valenceRes.labelled,
            valenceCVAUC: valenceRes.auc,
            overridesPreserved: preservedTracks.count,
            updatedRows: backfillOutcome.updated,
            error: backfillOutcome.error
        )
    }

    private static func round3(_ x: Double) -> Double {
        (x * 1000.0).rounded() / 1000.0
    }
}
