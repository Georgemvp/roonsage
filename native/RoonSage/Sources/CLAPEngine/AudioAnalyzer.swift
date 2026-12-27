#if canImport(Accelerate)
import Accelerate
#endif
import AudioAnalysis
import Foundation

public struct AudioFeatures: Sendable, Codable {
    public var bpm: Double
    public var bpmConfidence: Double
    public var keyRoot: String       // "C", "C#", …
    public var keyMode: String       // "major" | "minor"
    public var camelot: String       // "8A", "5B", …
    /// Chance the key agrees with Essentia's KeyExtractor (KeyAnalyzer.Estimate); nil for older payloads.
    public var keyConfidence: Double?
    public var energy: Double        // perceptual 0…1 (EnergyAnalyzer, AudioMuse-style dBFS)
    public var durationSec: Double
    public var loudness: Double?     // K-weighted LUFS (BS.1770); nil when uncomputed

    // v13-era sonic embedding (Track E5). Empty when CLAP is unavailable.
    public var embedding: [Float] = []                 // 512-dim, L2-normalized
    public var moods: [String: Float] = [:]            // mood label → cosine
    public var attributes: [String: Float] = [:]       // valence/danceability/… (zero-shot probes)
    public var embeddingModelVersion: String = ""      // e.g. "clap-…-v1"

    public init(bpm: Double, bpmConfidence: Double, keyRoot: String, keyMode: String,
                camelot: String, keyConfidence: Double? = nil, energy: Double, durationSec: Double,
                loudness: Double? = nil,
                embedding: [Float] = [], moods: [String: Float] = [:],
                attributes: [String: Float] = [:],
                embeddingModelVersion: String = "") {
        self.bpm = bpm; self.bpmConfidence = bpmConfidence
        self.keyRoot = keyRoot; self.keyMode = keyMode; self.camelot = camelot
        self.keyConfidence = keyConfidence
        self.energy = energy; self.durationSec = durationSec; self.loudness = loudness
        self.embedding = embedding; self.moods = moods; self.attributes = attributes
        self.embeddingModelVersion = embeddingModelVersion
    }

    // Custom decode so older payloads without the embedding fields still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bpm = try c.decode(Double.self, forKey: .bpm)
        bpmConfidence = try c.decode(Double.self, forKey: .bpmConfidence)
        keyRoot = try c.decode(String.self, forKey: .keyRoot)
        keyMode = try c.decode(String.self, forKey: .keyMode)
        camelot = try c.decode(String.self, forKey: .camelot)
        keyConfidence = try c.decodeIfPresent(Double.self, forKey: .keyConfidence)
        energy = try c.decode(Double.self, forKey: .energy)
        durationSec = try c.decode(Double.self, forKey: .durationSec)
        embedding = try c.decodeIfPresent([Float].self, forKey: .embedding) ?? []
        moods = try c.decodeIfPresent([String: Float].self, forKey: .moods) ?? [:]
        attributes = try c.decodeIfPresent([String: Float].self, forKey: .attributes) ?? [:]
        embeddingModelVersion = try c.decodeIfPresent(String.self, forKey: .embeddingModelVersion) ?? ""
        loudness = try c.decodeIfPresent(Double.self, forKey: .loudness)
    }
}

/// Top-level analyzer: decode → BPM + key/Camelot + energy.
public struct AudioAnalyzer {

    /// Default analyzes the WHOLE track (AudioMuse-parity). Pass
    /// `excerptSeconds > 0` to analyze only a bounded window from the start —
    /// much less I/O on slow drives, at the cost of coverage.
    /// Pass a loaded `clap` model to additionally compute the 512-dim sonic
    /// embedding + mood scores. CLAP decodes its own 48 kHz full-track windows,
    /// so the BPM/key path is unchanged; a CLAP failure degrades to scalar-only.
    public static func analyze(
        url: URL,
        sampleRate: Double = 22050,
        excerptSeconds: Double = 0,
        excerptStart: Double = 0,  // read from the start — FLAC seek via AVFoundation is very slow
        minBpm: Double = 60,
        maxBpm: Double = 200,
        priorBpm: Double = 120,
        clap: CLAPModel? = nil
    ) throws -> AudioFeatures {
        let audio: DecodedAudio
        var embedding: [Float] = []
        var moods: [String: Float] = [:]
        var attributes: [String: Float] = [:]
        var modelVersion = ""

        if let clap, excerptStart == 0 {
            // Single-pass decode: open and decode the file once at 48 kHz, feeding
            // CLAP windows directly while downsampling to `sampleRate` in-memory.
            var sum = [Float](repeating: 0, count: CLAPModel.embeddingDim)
            var count = 0
            if let decoded = try? AudioDecoder.decodeSinglePass(
                url: url,
                analysisSampleRate: sampleRate,
                analysisMaxSeconds: excerptSeconds,
                clapSampleRate: Double(CLAPMel.sampleRate),
                clapWindowSamples: CLAPModel.windowSamples,
                clapHopSamples: CLAPModel.windowHopSamples,
                clapMaxSeconds: CLAPModel.maxEmbedSeconds,
                onClapWindow: { window in
                    if clap.accumulateWindow(window, into: &sum) { count += 1 }
                }
            ) {
                audio = decoded
                if count > 0 {
                    embedding = CLAPModel.finalizeAccumulated(sum)
                } else if let fallbackEmb = try? clap.embed(url: url) {
                    embedding = fallbackEmb
                }
            } else {
                audio = try AudioDecoder.decode(
                    url: url, targetSampleRate: sampleRate,
                    maxSeconds: excerptSeconds, startFraction: excerptStart
                )
                if let fallbackEmb = try? clap.embed(url: url) {
                    embedding = fallbackEmb
                }
            }
            if !embedding.isEmpty {
                moods = clap.moods(forEmbedding: embedding)
                attributes = clap.attributes(forEmbedding: embedding)
                modelVersion = clap.modelVersion
            }
        } else {
            audio = try AudioDecoder.decode(
                url: url, targetSampleRate: sampleRate,
                maxSeconds: excerptSeconds, startFraction: excerptStart
            )
            if let clap, let emb = try? clap.embed(url: url) {
                embedding = emb
                moods = clap.moods(forEmbedding: emb)
                attributes = clap.attributes(forEmbedding: emb)
                modelVersion = clap.modelVersion
            }
        }

        let (bpm, conf) = TempoAnalyzer.bpm(audio.samples, sampleRate: audio.sampleRate,
                                            minBpm: minBpm, maxBpm: maxBpm, priorCenter: priorBpm)
        let key = KeyAnalyzer.estimate(audio.samples, sampleRate: audio.sampleRate)

        return AudioFeatures(
            bpm: bpm,
            bpmConfidence: conf,
            keyRoot: Camelot.note(rootIndex: key.rootIndex),
            keyMode: key.mode,
            camelot: Camelot.code(rootIndex: key.rootIndex, mode: key.mode),
            keyConfidence: key.confidence,
            energy: EnergyAnalyzer.perceptual(audio.samples),
            durationSec: audio.fullDurationSec > 0 ? audio.fullDurationSec : audio.duration,
            loudness: LoudnessAnalyzer.integratedLUFS(audio.samples, sampleRate: audio.sampleRate),
            embedding: embedding,
            moods: moods,
            attributes: attributes,
            embeddingModelVersion: modelVersion
        )
    }

    static func rms(_ s: [Float]) -> Double {
        guard !s.isEmpty else { return 0 }
        var sumSq: Float = 0
        vDSP_svesq(s, 1, &sumSq, vDSP_Length(s.count))
        return Double((sumSq / Float(s.count)).squareRoot())
    }
}
