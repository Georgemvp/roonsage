import AudioAnalysis
import Foundation

// MARK: - Discovery sonic-fit (CLAP long-tail, fase 1)
//
// Candidates we don't own were never analyzed, so they carry no CLAP embedding —
// the discovery score can only lean on collaborative/metadata signals. This
// closes that gap for the top of a batch: fetch a 30 s Deezer preview, CLAP-embed
// it, and cosine it against the user's (L2-normalized) taste centroid, then fold
// that sonic fit into the score, by rank within the batch. Best-effort: a missing
// preview, a failed decode, or no loaded CLAP model simply leaves the score
// untouched (the batch degrades to its pre-sonic ranking). The `ranks` mapping is
// pure and unit-tested; `cosineToTaste` is network/IO glue like every producer.

public enum DiscoverySonicFit {

    /// The most that the rank below can add to or take from a score: enough to move a tip from the back to the front.
    public static let rankWeight = 0.20
    /// From this rank a tip may say that it sounds like what you play.
    public static let familiarRank = 0.75

    /// Where each cosine stands among the others, 0…1. How high a cosine is depends on the taste: somebody with a wide
    /// one scores low everywhere, and a fixed neutral point (0.3 before) then only pushes everything the same way. The
    /// order always says something. nil stays nil; fewer than five values say too little and give no order at all.
    public static func ranks(_ cosines: [Double?]) -> [Double?] {
        let known = cosines.compactMap { $0 }
        guard known.count >= 5, let low = known.min(), let high = known.max(), low < high else { return cosines.map { _ in nil } }
        return cosines.map { c in
            guard let c else { return nil }
            let below = known.filter { $0 < c }.count, equal = known.filter { $0 == c }.count
            return (Double(below) + Double(equal - 1) / 2) / Double(known.count - 1)
        }
    }
}

/// The CLAP side of sonic fit, behind a protocol so RoonSageCore never links the
/// model.
///
/// RoonSageCore is what every client app (macOS, iOS) depends on. Referring to
/// `CLAPModel` here used to drag the 746 MB CLAPEngine resource bundle into
/// RoonSage.app on both platforms — for a bounded ±0.12 re-rank that only ever
/// runs on the server build. So the two CLAP capabilities the discovery run
/// needs are declared here and implemented by whoever actually owns a model
/// (`ClapSonicFit`, in the analyser app). No registrant → both call sites see
/// nil and the batch keeps its pre-sonic ranking, which is the same degradation
/// path a missing model already took.
public protocol SonicFitScoring: Sendable {

    /// CLAP text embedding for a free-text vibe, or nil when this provider has no
    /// text tokenizer (the old `canEmbedText` guard, folded into the return).
    func textEmbedding(_ text: String) async -> [Float]?

    /// Download `previewURL`, CLAP-embed it, and cosine against the taste
    /// centroid. nil on any download/decode/embed failure — the caller then
    /// leaves the score untouched.
    func cosineToTaste(previewURL: URL, centroid: [Float]) async -> Double?
}

/// Process-wide registry for the sonic-fit provider.
///
/// Replaces the old `SonicFitClap` lazy model handle: the laziness now lives in
/// the registrant (which owns the expensive `CLAPModel.load()`), and this only
/// answers "is there one?". Unregistered on every client build by design.
public actor SonicFit {
    public static let shared = SonicFit()

    private var registered: SonicFitScoring?

    /// Provider, or nil when nothing registered one (every client build).
    public var provider: SonicFitScoring? { registered }

    /// Called once by the server build during start-up.
    public func register(_ provider: SonicFitScoring) { registered = provider }
}
