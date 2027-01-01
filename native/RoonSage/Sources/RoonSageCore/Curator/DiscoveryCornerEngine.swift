#if canImport(Accelerate)
import Accelerate
#endif
import AudioAnalysis
import Foundation

/// Weekly Discovery Mix ("Ontdekkingsmix") — spherical k-means++ sound-corner discovery.
/// Port of `mediasage-roon/backend/discovery.py`.
public actor DiscoveryCornerEngine {

    public static let clusterCount = 48
    public static let minTracks = 150
    public static let rotationWeeks = 6
    public static let sameCornerOverlap = 0.5
    public static let playedDays: Double = 365
    public static let minVisitRatio = 0.05
    public static let maxVisitRatio = 0.50
    public static let rememberCount = 400
    public static let defaultTitle = "Ontdekkingsmix"

    public struct CornerChoice: Sendable {
        public let cluster: Int
        public let label: String
        public let visitRatio: Double
        public let unplayedTracks: [UnifiedTrackMeta]
        public let rememberedIDs: [String]
    }

    public init() {}

    /// Ensures clusters exist (cached in SQLite `discovery_clusters_v2`) and picks the
    /// under-visited sound corner closest to the user's taste, skipping recent rotations.
    public func pickCorner(
        database: DatabaseManager,
        pool: [UnifiedTrackMeta],
        clusterCount requestedK: Int = DiscoveryCornerEngine.clusterCount,
        minTracksOverride: Int? = nil,
        now: Double = Date().timeIntervalSince1970,
        listens knownListens: [CombinedListen]? = nil
    ) async -> CornerChoice? {
        guard let embSig = await database.embeddingsSignature() else { return nil }
        let k = min(requestedK, max(2, embSig.count / 4))
        // Replaced vectors of the same size must make new clusters, so the whole signature is in the key.
        let sig = "\(embSig.fullSignature)|\(k)"

        let assignments: [String: Int]
        let centroids: [Int: [Float]]
        let dim = embSig.dim
        // A mix that already holds the history passes it in; otherwise the last year is read here.
        let since = now - Self.playedDays * 86_400
        let listens: [CombinedListen]
        if let knownListens {
            listens = knownListens.filter { $0.timestamp >= since && $0.timestamp <= now }
        } else {
            listens = await database.combinedListenHistory(since: since, until: now)
        }
        var playCounts: [String: Int] = [:]
        var tasteSum = [Float](repeating: 0, count: dim)

        if let cached = await database.loadDiscoveryClustersV2(), cached.syncedAt == sig, cached.k == k {
            assignments = cached.assignments
            centroids = cached.centroids
            // 0-MB fast path: fetch ONLY embeddings for played tracks instead of the full 330 MB matrix.
            let playedIDs = Set(listens.compactMap(\.trackID))
            for l in listens {
                if let tid = l.trackID { playCounts[tid, default: 0] += 1 }
            }
            if !playedIDs.isEmpty, let subset = await database.embeddingsForTracks(ids: Array(playedIDs)), subset.dim == dim {
                for l in listens {
                    if let tid = l.trackID, let v = subset.vectors[tid] {
                        for d in 0..<dim { tasteSum[d] += v[d] }
                    }
                }
            }
        } else {
            guard let matrix = await database.embeddingsMatrix() else { return nil }
            let reduced = ReducedEmbeddingSpace.reduce(
                rawFlat: matrix.rawFlat, rows: matrix.count, dim: matrix.dim, targetDim: 128
            )
            let km = SphericalKMeans.fit(
                xFlat: reduced.vectors, rows: reduced.rows, dim: reduced.dim, k: k, iterations: 15, seed: 3
            )
            var assignMap: [String: Int] = [:]
            var pairs: [(trackID: String, cluster: Int)] = []
            for (i, tid) in matrix.keys.enumerated() {
                assignMap[tid] = km.labels[i]
                pairs.append((tid, km.labels[i]))
            }
            var centMap: [Int: [Float]] = [:]
            var sums = [[Float]](repeating: [Float](repeating: 0, count: matrix.dim), count: k)
            for (i, label) in km.labels.enumerated() {
                let base = i * matrix.dim
                for d in 0..<matrix.dim { sums[label][d] += matrix.rawFlat[base + d] }
            }
            var normCentroids: [[Float]] = []
            for c in 0..<k {
                var v = sums[c]
                var sq: Float = 0
                vDSP_svesq(v, 1, &sq, vDSP_Length(v.count))
                let inv = 1.0 / max(sq.squareRoot(), 1e-9)
                var s = inv
                vDSP_vsmul(v, 1, &s, &v, 1, vDSP_Length(v.count))
                centMap[c] = v
                normCentroids.append(v)
            }
            try? await database.saveDiscoveryClustersV2(
                syncedAt: sig, k: k, assignments: pairs, centroids: normCentroids
            )
            assignments = assignMap
            centroids = centMap
            let rowByID = matrix.indexByKey()
            for l in listens {
                guard let tid = l.trackID else { continue }
                playCounts[tid, default: 0] += 1
                if let r = rowByID[tid], matrix.dim == dim {
                    let base = r * matrix.dim
                    for d in 0..<matrix.dim { tasteSum[d] += matrix.rawFlat[base + d] }
                }
            }
        }
        let recent = await database.recentDiscoveryHistoryV2(weeks: Self.rotationWeeks).map(\.trackIDs)
        let genresByID = await database.trackGenresMap()
        let required = minTracksOverride ?? Self.minTracks

        return Self.chooseCorner(
            pool: pool,
            assignments: assignments,
            centroids: centroids,
            playCounts: playCounts,
            tasteVector: tasteSum,
            recentTrackSets: recent,
            genresByID: genresByID,
            minTracks: required
        )
    }

    static func chooseCorner(
        pool: [UnifiedTrackMeta],
        assignments: [String: Int],
        centroids: [Int: [Float]],
        playCounts: [String: Int],
        tasteVector: [Float],
        recentTrackSets: [Set<String>],
        genresByID: [String: Set<String>],
        minTracks: Int
    ) -> CornerChoice? {
        var byCluster: [Int: [UnifiedTrackMeta]] = [:]
        var playsByCluster: [Int: Int] = [:]
        var totalInPool = 0
        var totalPlays = 0
        for t in pool {
            guard let c = assignments[t.id] else { continue }
            byCluster[c, default: []].append(t)
            let p = playCounts[t.id] ?? 0
            playsByCluster[c, default: 0] += p
            totalPlays += p
            totalInPool += 1
        }
        guard totalInPool > 0 else { return nil }

        let normTaste = max(vectorNorm(tasteVector), 1e-9)
        var candidates: [(cluster: Int, sim: Double, ratio: Double, unplayed: [UnifiedTrackMeta], allIDs: [String])] = []

        for (c, tracks) in byCluster {
            let unplayed = tracks.filter { (playCounts[$0.id] ?? 0) == 0 }
            guard unplayed.count >= minTracks else { continue }
            let idSet = Set(tracks.map(\.id))
            let overlapsRecent = recentTrackSets.contains { prev in
                guard !prev.isEmpty else { return false }
                let overlap = prev.intersection(idSet).count
                return Double(overlap) / Double(min(prev.count, idSet.count)) >= sameCornerOverlap
            }
            if overlapsRecent { continue }

            let sizeShare = Double(tracks.count) / Double(totalInPool)
            let playShare = totalPlays > 0 ? Double(playsByCluster[c] ?? 0) / Double(totalPlays) : 0
            let ratio = sizeShare > 0 ? playShare / sizeShare : 0
            if totalPlays > 0 && (ratio < minVisitRatio || ratio > maxVisitRatio) {
                continue
            }

            let sim: Double
            if let cent = centroids[c], cent.count == tasteVector.count {
                var dot: Float = 0
                vDSP_dotpr(cent, 1, tasteVector, 1, &dot, vDSP_Length(cent.count))
                sim = Double(dot / (max(vectorNorm(cent), 1e-9) * normTaste))
            } else {
                sim = 0
            }
            candidates.append((c, sim, ratio, unplayed, Array(tracks.prefix(rememberCount).map(\.id))))
        }

        // Fallback if strict visit ratio eliminated every corner
        if candidates.isEmpty {
            for (c, tracks) in byCluster {
                let unplayed = tracks.filter { (playCounts[$0.id] ?? 0) == 0 }
                guard unplayed.count >= minTracks else { continue }
                let cent = centroids[c]
                let sim: Double
                if let cent, cent.count == tasteVector.count {
                    var dot: Float = 0
                    vDSP_dotpr(cent, 1, tasteVector, 1, &dot, vDSP_Length(cent.count))
                    sim = Double(dot / (max(vectorNorm(cent), 1e-9) * normTaste))
                } else {
                    sim = 0
                }
                let sizeShare = Double(tracks.count) / Double(totalInPool)
                let playShare = totalPlays > 0 ? Double(playsByCluster[c] ?? 0) / Double(totalPlays) : 0
                candidates.append((c, sim, sizeShare > 0 ? playShare / sizeShare : 0, unplayed, Array(tracks.prefix(rememberCount).map(\.id))))
            }
        }

        guard let best = candidates.max(by: { $0.sim < $1.sim }) else { return nil }
        var genreCounts: [String: Int] = [:]
        for t in best.unplayed {
            for g in genresByID[t.id] ?? [] { genreCounts[g, default: 0] += 1 }
        }
        let topGenres = genreCounts.sorted { $0.value > $1.value }.prefix(3).map(\.key)
        let label = topGenres.isEmpty ? "Klankhoek #\(best.cluster + 1)" : topGenres.joined(separator: ", ")
        return CornerChoice(
            cluster: best.cluster,
            label: label,
            visitRatio: (best.ratio * 100.0).rounded() / 100.0,
            unplayedTracks: best.unplayed,
            rememberedIDs: best.allIDs
        )
    }

    private static func vectorNorm(_ v: [Float]) -> Float {
        var sq: Float = 0
        vDSP_svesq(v, 1, &sq, vDSP_Length(v.count))
        return sq.squareRoot()
    }
}
