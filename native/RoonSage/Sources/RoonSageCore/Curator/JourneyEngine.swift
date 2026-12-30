#if canImport(Accelerate)
import Accelerate
#endif
import AudioAnalysis
import Foundation

/// SLERP great-circle beam-search journey between two tracks in CLAP embedding space.
/// Port of `mediasage-roon/backend/journey.py`.
public enum JourneyEngine {

    public static let previousWeight: Float = 0.35
    public static let transitionWeight: Double = 0.25
    public static let tasteWeight: Float = 0.08
    public static let candidateSlice = 200
    public static let candidateWide = 1000
    public static let beamWidth = 8

    public enum JourneyError: LocalizedError {
        case missingEmbedding
        case trackNotFound
        case noEligibleTracks

        public var errorDescription: String? {
            switch self {
            case .missingEmbedding: return ServerText.say("Start- of eindnummer heeft nog geen klankanalyse.", "The first or last track has no sound analysis yet.")
            case .trackNotFound: return ServerText.say("Start- of eindnummer staat niet in de bibliotheek.", "The first or last track is not in the library.")
            case .noEligibleTracks: return ServerText.say("Geen geanalyseerde nummers om doorheen te reizen.", "No analysed tracks to travel through.")
            }
        }
    }

    /// Spherical linear interpolation along the unit sphere (handles antipodal vectors safely).
    public static func slerp(_ a: [Float], _ b: [Float], t: Double) -> [Float] {
        let dim = min(a.count, b.count)
        guard dim > 0 else { return [] }
        var dotF: Float = 0
        vDSP_dotpr(a, 1, b, 1, &dotF, vDSP_Length(dim))
        let dot = min(1.0, max(-1.0, Double(dotF)))
        let omega = acos(dot)
        var out = [Float](repeating: 0, count: dim)

        if omega < 1e-4 {
            let tf = Float(t)
            for i in 0..<dim { out[i] = a[i] + tf * (b[i] - a[i]) }
        } else if Double.pi - omega < 1e-4 {
            // Pick a deterministic orthogonal axis for antipodal endpoints
            var minIdx = 0
            for i in 1..<dim where abs(a[i]) < abs(a[minIdx]) { minIdx = i }
            var ortho = [Float](repeating: 0, count: dim)
            ortho[minIdx] = 1.0
            var proj: Float = 0
            vDSP_dotpr(ortho, 1, a, 1, &proj, vDSP_Length(dim))
            for i in 0..<dim { ortho[i] -= proj * a[i] }
            let oNorm = max(norm(ortho), 1e-9)
            for i in 0..<dim { ortho[i] /= oNorm }
            let ca = Float(cos(t * .pi))
            let sa = Float(sin(t * .pi))
            for i in 0..<dim { out[i] = ca * a[i] + sa * ortho[i] }
        } else {
            let sinO = sin(omega)
            let wA = Float(sin((1.0 - t) * omega) / sinO)
            let wB = Float(sin(t * omega) / sinO)
            for i in 0..<dim { out[i] = wA * a[i] + wB * b[i] }
        }
        let n = max(norm(out), 1e-9)
        for i in 0..<dim { out[i] /= n }
        return out
    }

    public static func transitionPenalty(_ a: UnifiedTrackMeta?, _ b: UnifiedTrackMeta?) -> Double {
        guard let a, let b else { return 0 }
        var penalty = 0.0
        if let ba = a.bpm, let bb = b.bpm, ba > 0, bb > 0 {
            let diff = abs(ba - bb)
            let octaveDiff = min(diff, min(abs(ba - bb * 2), abs(ba * 2 - bb)))
            if octaveDiff > 25 { penalty += min(1.5, (octaveDiff - 25) / 30.0) }
        }
        if let ca = a.camelot, let cb = b.camelot, !ca.isEmpty, !cb.isEmpty {
            let dist = Camelot.distance(ca, cb)
            if dist > 2 { penalty += min(1.0, Double(dist - 2) * 0.25) }
        }
        if let ea = a.energy, let eb = b.energy {
            let ed = abs(ea - eb)
            if ed > 0.35 { penalty += min(1.0, (ed - 0.35) * 2.0) }
        }
        return penalty
    }

    /// Runs SLERP beam search from `startID` to `endID` (both included), length `count`.
    public static func findPath(
        startID: String,
        endID: String,
        count: Int,
        pool: [UnifiedTrackMeta],
        matrix: EmbeddingMatrix,
        tasteBonus: [String: Double] = [:],
        banned: Set<String> = []
    ) throws -> [UnifiedTrackMeta] {
        let index = matrix.indexByKey()
        guard let startRow = index[startID], let endRow = index[endID] else {
            throw JourneyError.missingEmbedding
        }
        let byID = Dictionary(pool.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard let first = byID[startID], let last = byID[endID] else {
            throw JourneyError.trackNotFound
        }
        var scores = tasteBonus
        let (deduped, _) = VarietyEngine.bestVersions(pool: pool, scores: &scores)
        let eligible = deduped.filter {
            index[$0.id] != nil && $0.id != startID && $0.id != endID && !banned.contains($0.id)
        }
        guard !eligible.isEmpty else { throw JourneyError.noEligibleTracks }

        var normFlat = matrix.rawFlat
        ReducedEmbeddingSpace.l2NormalizeRows(&normFlat, rows: matrix.count, dim: matrix.dim)
        func vec(_ row: Int) -> [Float] {
            Array(normFlat[(row * matrix.dim)..<((row + 1) * matrix.dim)])
        }

        let dim = matrix.dim
        let eligRows = eligible.map { index[$0.id]! }
        var subMat = [Float](repeating: 0, count: eligible.count * dim)
        for (i, r) in eligRows.enumerated() {
            subMat.replaceSubrange((i * dim)..<((i + 1) * dim), with: normFlat[(r * dim)..<((r + 1) * dim)])
        }
        let tBonus = eligible.map { Float(scores[$0.id] ?? 0) }
        let vecA = vec(startRow)
        let vecB = vec(endRow)

        let baseArtists: Set<String> = [TrackIdentity.normalisedPrimaryArtist(first.artist), TrackIdentity.normalisedPrimaryArtist(last.artist)]
        let baseSongs: Set<String> = [
            VarietyEngine.songKey(artist: first.artist, title: first.title),
            VarietyEngine.songKey(artist: last.artist, title: last.title),
        ]

        struct BeamState {
            var score: Double
            var tracks: [UnifiedTrackMeta]
            var prevVec: [Float]
            var usedArtists: Set<String>
            var usedSongs: Set<String>
        }

        var beams = [BeamState(score: 0, tracks: [first], prevVec: vecA, usedArtists: baseArtists, usedSongs: baseSongs)]
        let steps = max(0, count - 2)
        var targetDots = [Float](repeating: 0, count: eligible.count)
        var prevDots = [Float](repeating: 0, count: eligible.count)

        for step in 1...max(1, steps) where steps > 0 {
            let target = slerp(vecA, vecB, t: Double(step) / Double(steps + 1))
            vDSP_mmul(subMat, 1, target, 1, &targetDots, 1, vDSP_Length(eligible.count), 1, vDSP_Length(dim))
            var nextBeams: [BeamState] = []

            for state in beams {
                vDSP_mmul(subMat, 1, state.prevVec, 1, &prevDots, 1, vDSP_Length(eligible.count), 1, vDSP_Length(dim))
                let combined = (0..<eligible.count).map { j in
                    targetDots[j] + previousWeight * prevDots[j] + tasteWeight * tBonus[j]
                }
                let ranked = (0..<eligible.count).sorted { combined[$0] > combined[$1] }
                let prevMeta = state.tracks.last
                var added = 0
                for j in ranked.prefix(candidateWide) {
                    let cand = eligible[j]
                    let aKey = TrackIdentity.normalisedPrimaryArtist(cand.artist)
                    let sKey = VarietyEngine.songKey(artist: cand.artist, title: cand.title)
                    if state.usedArtists.contains(aKey) || state.usedSongs.contains(sKey) { continue }
                    let pen = transitionPenalty(prevMeta, cand)
                    let nextScore = state.score + Double(combined[j]) - transitionWeight * pen
                    var ua = state.usedArtists; ua.insert(aKey)
                    var us = state.usedSongs; us.insert(sKey)
                    nextBeams.append(BeamState(
                        score: nextScore,
                        tracks: state.tracks + [cand],
                        prevVec: vec(eligRows[j]),
                        usedArtists: ua,
                        usedSongs: us
                    ))
                    added += 1
                    if added >= 3 { break }
                }
                if added == 0 { nextBeams.append(state) }
            }

            nextBeams.sort { $0.score > $1.score }
            var seen: Set<String> = []
            var pruned: [BeamState] = []
            for b in nextBeams {
                let sig = b.tracks.map(\.id).joined(separator: ",")
                if seen.insert(sig).inserted {
                    pruned.append(b)
                    if pruned.count >= beamWidth { break }
                }
            }
            beams = pruned
        }

        let best = beams.max { a, b in
            func finalScore(_ s: BeamState) -> Double {
                var arrivalDot: Float = 0
                vDSP_dotpr(s.prevVec, 1, vecB, 1, &arrivalDot, vDSP_Length(dim))
                return s.score + Double(previousWeight * arrivalDot) - transitionWeight * transitionPenalty(s.tracks.last, last)
            }
            return finalScore(a) < finalScore(b)
        }!
        return best.tracks + [last]
    }

    public static func stepReasons(tracks: [UnifiedTrackMeta], dutch: Bool = true) -> [String: String] {
        guard let first = tracks.first, let last = tracks.last else { return [:] }
        let n = tracks.count
        var out: [String: String] = [:]
        for (i, t) in tracks.enumerated() {
            if dutch {
                out[t.id] = "Stap \(i + 1) van \(n) op weg van \(first.title) naar \(last.title)."
            } else {
                out[t.id] = "Step \(i + 1) of \(n) on the way from \(first.title) to \(last.title)."
            }
        }
        out[first.id] = dutch
            ? "Het vertrekpunt: \(first.title) van \(first.artist)."
            : "Starting point: \(first.title) by \(first.artist)."
        out[last.id] = dutch
            ? "De bestemming: \(last.title) van \(last.artist)."
            : "Destination: \(last.title) by \(last.artist)."
        return out
    }

    private static func norm(_ v: [Float]) -> Float {
        var sq: Float = 0
        vDSP_svesq(v, 1, &sq, vDSP_Length(v.count))
        return sq.squareRoot()
    }
}
