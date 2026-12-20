import Foundation

/// Corrections learned outside the analyzer (MediaSage, `backend/audio.py` `write_calibration`) and applied to
/// the analyzer's own rows by `CalibrationBackfill`, so everything that reads `track_features` gets them.
///
/// Why: measured on the mini (2026-12-19/20) against Plex's mood tags and Essentia:
/// - `energy` (dBFS level) follows the mastering loudness, not how energetic music is (RMS ↔ LUFS r = 0.98).
///   A logistic head on the CLAP vector, trained on Plex's energetic-vs-calm moods, separates them with
///   cross-validated AUC 0.92.
/// - `attributes.valence` (zero-shot CLAP text axis) separates Plex's bright and dark tracks with AUC 0.74;
///   a trained head reaches 0.845.
/// - The Krumhansl key agreed with Essentia on ~3 of 12 tracks (10B and 8A alone were 35k of 81k rows), and
///   BPM disagreed with Deezer on 15% (54% below confidence 0.3). Per-track values confirmed by Essentia
///   (key, tempo) or by Deezer (tempo) replace them; the analyzer's own measurement stays in `native_*`.
///
/// Heads are applied as: unit-normalise the vector, standardise with `mean`/`scale`, dot `weights` + `bias`,
/// then map the score to a percentile (0…1) through 101 `quantiles`. Only for vectors of `embeddingModel`.
public struct SoundCalibration: Decodable, Sendable {
    public struct Head: Decodable, Sendable {
        public let mean: [Float]
        public let scale: [Float]
        public let weights: [Float]
        public let bias: Float
        public let quantiles: [Float]

        /// Percentile 0…1 of `vector` on this head, or nil when the dimension does not fit.
        public func apply(_ vector: [Float]) -> Double? {
            let n = weights.count
            guard n > 0, vector.count == n, mean.count == n, scale.count == n, quantiles.count >= 2 else { return nil }
            var norm: Float = 0
            for v in vector { norm += v * v }
            norm = max(norm.squareRoot(), 1e-9)
            var score = bias
            for i in 0..<n {
                score += ((vector[i] / norm - mean[i]) / scale[i]) * weights[i]
            }
            return Self.percentile(score, quantiles)
        }

        static func percentile(_ score: Float, _ q: [Float]) -> Double {
            if score <= q[0] { return 0 }
            if score >= q[q.count - 1] { return 1 }
            var lo = 0, hi = q.count - 1
            while hi - lo > 1 {
                let mid = (lo + hi) / 2
                if q[mid] <= score { lo = mid } else { hi = mid }
            }
            let span = q[hi] - q[lo]
            let frac = span > 0 ? Double((score - q[lo]) / span) : 0
            return (Double(lo) + frac) / Double(q.count - 1)
        }
    }

    /// Per track: tempo and/or key confirmed by Essentia/Deezer. Nil fields keep the analyzer's own value.
    public struct Override: Sendable, Equatable {
        public let bpm: Double?
        public let bpmConfidence: Double?
        public let camelot: String?
        public let keyConfidence: Double?

        public init(bpm: Double?, bpmConfidence: Double?, camelot: String?, keyConfidence: Double?) {
            self.bpm = bpm
            self.bpmConfidence = bpmConfidence
            self.camelot = camelot
            self.keyConfidence = keyConfidence
        }
    }

    public let format: Int
    public let version: String
    public let embeddingModel: String?
    public let energy: Head?
    public let valence: Head?
    public let tracks: [String: Override]

    /// `energy_model` value of a calibrated row.
    public static let energyModel = "clap-moods-v1"
    /// `key_model` of a key taken over from the calibration file (Essentia's measurement).
    public static let overrideKeyModel = "essentia-calibration"

    enum CodingKeys: String, CodingKey {
        case format, version, energy, valence, tracks
        case embeddingModel = "embedding_model"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(Int.self, forKey: .format)
        version = try c.decode(String.self, forKey: .version)
        embeddingModel = try c.decodeIfPresent(String.self, forKey: .embeddingModel)
        energy = try c.decodeIfPresent(Head.self, forKey: .energy)
        valence = try c.decodeIfPresent(Head.self, forKey: .valence)
        // [bpm, bpm_conf, camelot, key_conf], JSON nulls allowed
        let raw = try c.decodeIfPresent([String: [LooseValue]].self, forKey: .tracks) ?? [:]
        var t: [String: Override] = [:]
        t.reserveCapacity(raw.count)
        for (key, v) in raw where v.count == 4 {
            let camelot = v[2].string.flatMap { Self.keyRootMode(camelot: $0) != nil ? $0 : nil }
            t[key] = Override(bpm: v[0].double, bpmConfidence: v[1].double, camelot: camelot,
                              keyConfidence: camelot == nil ? nil : v[3].double)
        }
        tracks = t
    }

    /// Default location: next to `analyzer.db`. MediaSage's host-side job (statusdienst) copies it here.
    public static func defaultPath() -> String {
        (FeatureStore.defaultPath() as NSString).deletingLastPathComponent + "/calibration.json"
    }

    /// Nil when the file is missing, unreadable or of an unknown format.
    public static func load(path: String = defaultPath()) -> SoundCalibration? {
        guard let data = FileManager.default.contents(atPath: path),
              let cal = try? JSONDecoder().decode(SoundCalibration.self, from: data), cal.format == 1
        else { return nil }
        return cal
    }

    /// Camelot code → (key_root, key_mode) in the analyzer's own notation (sharps; "8A" → A minor).
    public static func keyRootMode(camelot: String) -> (root: String, mode: String)? {
        let code = camelot.uppercased()
        guard let letter = code.last, letter == "A" || letter == "B", let n = Int(code.dropLast()), (1...12).contains(n)
        else { return nil }
        let minor = ["G#", "D#", "A#", "F", "C", "G", "D", "A", "E", "B", "F#", "C#"]
        let major = ["B", "F#", "C#", "G#", "D#", "A#", "F", "C", "G", "D", "A", "E"]
        return letter == "A" ? (minor[n - 1], "minor") : (major[n - 1], "major")
    }
}

/// A JSON scalar that may be a number, a string or null.
struct LooseValue: Decodable {
    let double: Double?
    let string: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            double = nil
            string = nil
        } else if let d = try? c.decode(Double.self) {
            double = d
            string = nil
        } else {
            string = try? c.decode(String.self)
            double = nil
        }
    }
}
