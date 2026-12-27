import AudioAnalysis
#if canImport(Accelerate)
import Accelerate
#endif
import Foundation

/// Perceptual energy, the way AudioMuse-AI computes it since v3.4.0 (2026-08-21,
/// "Energy, Tempo, Scale improvement").
///
/// The old value was the raw RMS of the whole excerpt. That is not how loudness is
/// heard, and on real libraries it bunches into 0…0.4: on the mini (2026-12-10)
/// 61k of 68k tracks sat below 0.3 and almost nothing reached 0.5. Anything that
/// takes energy at face value — Smart Playlist `energy_range`, LLM-made filters,
/// the DJ sequencer — then works on a fifth of the scale.
///
/// Now: RMS per frame (2048 / hop 512, as librosa), each frame mapped to a
/// dBFS-linear level (−60 dBFS → 0, full scale → 1), averaged, then stretched over
/// the band real music occupies (AudioMuse measured ~0.32…0.93; ENERGY_MIN/MAX
/// 0.30/0.95) so the stored value spreads over 0…1.
public enum EnergyAnalyzer {
    /// Stored in `track_features.energy_model` so a row on the old RMS scale can be
    /// told apart (and refreshed by the backfill).
    public static let model = "dbfs-v1"
    /// Old whole-track RMS converted by `fromLegacyRMS` — same scale, less precise.
    public static let estimatedModel = "rms-geschat-v1"

    static let floorDB: Double = -60
    static let bandLow: Double = 0.30
    static let bandHigh: Double = 0.95

    public static func perceptual(_ samples: [Float], frameSize: Int = 2048, hop: Int = 512) -> Double {
        guard !samples.isEmpty else { return 0 }
        guard samples.count >= frameSize else { return stretch(level(rms(samples[...]))) }
        var sum = 0.0
        var frames = 0
        var i = 0
        while i + frameSize <= samples.count {
            sum += level(rms(samples[i..<(i + frameSize)]))
            frames += 1
            i += hop
        }
        return stretch(sum / Double(max(frames, 1)))
    }

    /// Best estimate on the new scale from the OLD stored value (whole-excerpt RMS),
    /// so every row is on one scale the moment the migration runs; the backfill
    /// later replaces it with a real per-frame value where the file can be decoded.
    public static func fromLegacyRMS(_ rms: Double) -> Double {
        guard rms > 0 else { return 0 }
        return stretch(level(Float(rms)))
    }

    static func rms(_ s: ArraySlice<Float>) -> Float {
        guard !s.isEmpty else { return 0 }
        var sumSq: Float = 0
        s.withUnsafeBufferPointer { p in
            vDSP_svesq(p.baseAddress!, 1, &sumSq, vDSP_Length(p.count))
        }
        return (sumSq / Float(s.count)).squareRoot()
    }

    /// One frame's RMS as a 0…1 level: −60 dBFS (or quieter) → 0, 0 dBFS → 1.
    static func level(_ rms: Float) -> Double {
        let db = 20 * log10(Double(max(rms, 1e-10)))
        return min(1, max(0, (db - floorDB) / -floorDB))
    }

    /// Stretch the music-like band (0.30…0.95) over 0…1.
    static func stretch(_ x: Double) -> Double {
        min(1, max(0, (x - bandLow) / (bandHigh - bandLow)))
    }
}
