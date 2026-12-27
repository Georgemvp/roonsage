import AudioAnalysis
import Foundation

/// How well one song runs into the next, from 1 (a jump) to 5 (locked). The weighing, 0.6 for tempo and 0.4 for key,
/// and the five steps follow SUB/WAVE's mix fit (github.com/perminder-klair/subwave, MIT).
public struct MixFit: Sendable, Equatable {
    /// nil when tempo or key of one of the two is not known.
    public let steps: Int?
    /// The weighing behind the steps, 0 to 1; nil when `steps` is.
    let score: Double?
    /// Beats per minute up or down, counting a song at half or double tempo as the tempo it is felt at.
    public let tempoChange: Double?
    /// "same", "near" (one step on the wheel) or "far".
    public let key: String?
    /// How the first song ends.
    public let ending: String?

    public init(from a: UnifiedTrackMeta, to b: UnifiedTrackMeta) {
        self.init(bpm: a.bpm, key: a.camelot, ending: a.ending, nextBPM: b.bpm, nextKey: b.camelot)
    }

    public init(bpm: Double?, key: String?, ending: String? = nil, nextBPM: Double?, nextKey: String?) {
        self.ending = ending
        var tempo: Double?, ratio = 0.0
        if let bpm, let nextBPM, bpm > 0, nextBPM > 0 {
            let felt = [nextBPM, nextBPM * 2, nextBPM / 2].min { abs($0 - bpm) < abs($1 - bpm) }!
            tempo = felt - bpm
            ratio = abs(felt - bpm) / bpm
        }
        tempoChange = tempo.map { ($0 * 10).rounded() / 10 }
        var relation: String?
        if let key, let nextKey, !Camelot.compatible(key).isEmpty, !Camelot.compatible(nextKey).isEmpty {
            relation = key.uppercased() == nextKey.uppercased() ? "same" : Camelot.compatible(key.uppercased()).contains(nextKey.uppercased()) ? "near" : "far"
        }
        self.key = relation
        guard tempo != nil, let relation else { steps = nil; score = nil; return }
        let tempoScore = ratio < 0.03 ? 1.0 : ratio < 0.06 ? 0.6 : ratio < 0.12 ? 0.3 : 0
        let keyScore = relation == "same" ? 1.0 : relation == "near" ? 0.8 : 0
        let score = 0.6 * tempoScore + 0.4 * keyScore
        self.score = score
        steps = score > 0.96 ? 5 : score > 0.8 ? 4 : score > 0.64 ? 3 : score > 0.45 ? 2 : 1
    }

    var dict: [String: Any] {
        ["fit": steps as Any? ?? NSNull(), "tempo_change": tempoChange as Any? ?? NSNull(), "key_relation": key as Any? ?? NSNull()]
    }
}
