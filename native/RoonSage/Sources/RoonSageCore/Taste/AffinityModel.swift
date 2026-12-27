#if canImport(Accelerate)
import Accelerate
#endif
import AudioAnalysis
import Foundation

/// Learned beyond-sound taste model (port of `mediasage-roon/backend/affinity.py`).
///
/// Walked back over 22 fortnights on the reference library, combining CLAP sound with artist,
/// album, own-play, genre, era and popularity features raised top-2,000 recall from 11% to 30%
/// (and 9% → 15% on songs never heard before).
/// Weights are learned strictly walk-forward over `windows` 14-day windows and checked on the
/// newest `testWindows` windows against sound-only; the learned model replaces sound-only ONLY
/// when it wins on both AUC and recall.
public enum AffinityModel {

    public static let stepDays: Double = 14
    public static let windowsCount = 6
    public static let testWindowsCount = 3
    public static let minWindowPlays = 10
    public static let minWindows = 3
    public static let soundDays: Double = 730
    public static let soundNowDays: Double = 60.0
    public static let minSoundPlays = 50
    public static let negativesPerWindow = 6000
    public static let ridgeLambda = 3.0
    public static let topRecallK = 2000
    public static let skipArtistPenalty: Float = 0.3
    public static let skipTrackPenalty: Float = 0.6

    public static let featureNames: [String] = [
        "sound", "sound_now",
        "artist_21", "artist_180", "artist_900",
        "album_180", "album_900",
        "own_180", "own_900",
        "genre", "era", "popularity",
    ]

    public struct CheckMetrics: Sendable, Codable, Equatable {
        public let auc: Double?
        public let recall: Double?
        public let recallNew: Double?

        enum CodingKeys: String, CodingKey {
            case auc, recall
            case recallNew = "recall_new"
        }
    }

    public struct TrainResult: Sendable {
        /// `nil` if the learned model did not beat sound-only (caller falls back to sound-only).
        public let scores: [Float]?
        public let weights: [String: Double]?
        public let check: CheckMetrics
        public let checkSoundOnly: CheckMetrics
        public let windowsUsed: Int
        public let skipsCount: Int
    }

    struct LibraryIndex: Sendable {
        let n: Int
        let artist: [Int]
        let nArtists: Int
        let album: [Int]
        let nAlbums: Int
        let song: [Int]
        let nSongs: Int
        let genreRows: [(row: Int, code: Int)]
        let nGenres: Int
        let genreSize: [Double]
        let genreCount: [Int]
        let era: [Int]
        let popularity: [Double]

        static func build(keys: [String], metaByID: [String: UnifiedTrackMeta], genresByID: [String: Set<String>]) -> LibraryIndex? {
            let matched = keys.filter { metaByID[$0] != nil }.count
            guard matched * 2 >= max(1, keys.count) else { return nil }

            var artistMap: [String: Int] = [:]
            var albumMap: [String: Int] = [:]
            var songMap: [String: Int] = [:]
            var genreMap: [String: Int] = [:]

            var artistCodes = [Int]()
            var albumCodes = [Int]()
            var songCodes = [Int]()
            var eraCodes = [Int]()
            var popVals = [Double]()
            var genrePairs: [(row: Int, code: Int)] = []
            var genreCounts = [Int](repeating: 0, count: keys.count)

            artistCodes.reserveCapacity(keys.count)
            albumCodes.reserveCapacity(keys.count)
            songCodes.reserveCapacity(keys.count)
            eraCodes.reserveCapacity(keys.count)
            popVals.reserveCapacity(keys.count)

            var maxPop: Double = 1.0
            for (i, k) in keys.enumerated() {
                let m = metaByID[k]
                let aKey = m.map { TrackIdentity.normalisedPrimaryArtist($0.artist) }.flatMap { $0.isEmpty ? nil : $0 } ?? "?\(i)"
                let albKey = m?.albumKey ?? (m?.album.isEmpty == false ? m!.album : "?\(k)")
                let tNorm = m.map { TrackIdentity.normalise($0.title) } ?? ""
                let sKey = tNorm.isEmpty ? k : "\(aKey)|\(tNorm)"

                let aCode = artistMap[aKey] ?? { let v = artistMap.count; artistMap[aKey] = v; return v }()
                let albCode = albumMap[albKey] ?? { let v = albumMap.count; albumMap[albKey] = v; return v }()
                let sCode = songMap[sKey] ?? { let v = songMap.count; songMap[sKey] = v; return v }()
                artistCodes.append(aCode)
                albumCodes.append(albCode)
                songCodes.append(sCode)

                let year = m?.year ?? 1940
                eraCodes.append(min(18, max(0, (year - 1940) / 5)))
                let p = Double(m?.popularity ?? 0)
                if p > maxPop { maxPop = p }
                popVals.append(p)

                if let gs = genresByID[k], !gs.isEmpty {
                    for g in gs {
                        let gc = genreMap[g] ?? { let v = genreMap.count; genreMap[g] = v; return v }()
                        genrePairs.append((i, gc))
                    }
                    genreCounts[i] = gs.count
                } else {
                    genreCounts[i] = 1
                }
            }

            for i in 0..<popVals.count { popVals[i] /= maxPop }
            var genreSize = [Double](repeating: 0, count: genreMap.count)
            for pair in genrePairs { genreSize[pair.code] += 1 }

            return LibraryIndex(
                n: keys.count,
                artist: artistCodes, nArtists: artistMap.count,
                album: albumCodes, nAlbums: albumMap.count,
                song: songCodes, nSongs: songMap.count,
                genreRows: genrePairs, nGenres: genreMap.count,
                genreSize: genreSize, genreCount: genreCounts,
                era: eraCodes, popularity: popVals
            )
        }
    }

    static func zScore(_ x: [Float]) -> [Float] {
        guard !x.isEmpty else { return [] }
        var mean: Float = 0
        vDSP_meanv(x, 1, &mean, vDSP_Length(x.count))
        var negMean = -mean
        var centered = [Float](repeating: 0, count: x.count)
        vDSP_vsadd(x, 1, &negMean, &centered, 1, vDSP_Length(x.count))
        var sq: Float = 0
        vDSP_svesq(centered, 1, &sq, vDSP_Length(x.count))
        let std = (sq / Float(x.count)).squareRoot() + 1e-6
        var inv = 1.0 / std
        vDSP_vsmul(centered, 1, &inv, &centered, 1, vDSP_Length(x.count))
        return centered
    }

    private static func soundScore(
        reducedFlat: [Float], n: Int, dim: Int,
        rows: [Int], weights: [Double], skipped: Set<Int>
    ) -> [Float] {
        var counts = [Double](repeating: 0, count: n)
        for (i, r) in rows.enumerated() where r >= 0 && r < n && !skipped.contains(r) {
            counts[r] += weights[i]
        }
        let pos = (0..<n).filter { counts[$0] > 0 }
        guard pos.count >= minSoundPlays else { return [Float](repeating: 0, count: n) }

        let taken = Set(pos).union(skipped)
        var rng = SplitMix64RNG(seed: 7)
        let wantNeg = min(30_000, 6 * pos.count, max(0, n - taken.count))
        var neg: [Int] = []
        neg.reserveCapacity(wantNeg)
        var seenNeg: Set<Int> = []
        var attempts = 0
        while neg.count < wantNeg && attempts < wantNeg * 4 + 100 {
            attempts += 1
            let idx = rng.nextInt(upperBound: n)
            if !taken.contains(idx) && seenNeg.insert(idx).inserted {
                neg.append(idx)
            }
        }
        let skipArr = Array(skipped).filter { $0 >= 0 && $0 < n }
        let posW = pos.map { min(3.0, max(0.05, log1p(counts[$0]) / log(2.0))) }
        let baseW = posW.reduce(0, +) / Double(max(1, posW.count))

        let totalRows = pos.count + neg.count + skipArr.count
        var xFlat = [Double](repeating: 0, count: totalRows * dim)
        var y = [Double](repeating: 0, count: totalRows)
        var sw = [Double](repeating: baseW, count: totalRows)

        var cursor = 0
        for (i, r) in pos.enumerated() {
            let srcBase = r * dim
            let dstBase = cursor * dim
            for d in 0..<dim { xFlat[dstBase + d] = Double(reducedFlat[srcBase + d]) }
            y[cursor] = 1.0
            sw[cursor] = posW[i]
            cursor += 1
        }
        for r in neg {
            let srcBase = r * dim
            let dstBase = cursor * dim
            for d in 0..<dim { xFlat[dstBase + d] = Double(reducedFlat[srcBase + d]) }
            y[cursor] = 0.0
            sw[cursor] = baseW
            cursor += 1
        }
        for r in skipArr {
            let srcBase = r * dim
            let dstBase = cursor * dim
            for d in 0..<dim { xFlat[dstBase + d] = Double(reducedFlat[srcBase + d]) }
            y[cursor] = 0.0
            sw[cursor] = 3.0 * baseW
            cursor += 1
        }

        let w = LogisticRegression.fit(
            xFlat: xFlat, rows: totalRows, cols: dim, y: y, sampleWeights: sw, lambda: 10.0, iterations: 12
        )
        return LogisticRegression.score(xFlat: reducedFlat, rows: n, cols: dim, weights: w)
    }

    static func computeFeatures(
        cut: Double,
        lib: LibraryIndex,
        reducedFlat: [Float],
        dim: Int,
        times: [Double],
        rows: [Int],
        skipTimes: [Double],
        skipRows: [Int]
    ) -> [[Float]] {
        let n = lib.n
        var knownRows: [Int] = []
        var ages: [Double] = []
        knownRows.reserveCapacity(times.count)
        ages.reserveCapacity(times.count)
        for i in 0..<times.count where times[i] <= cut {
            knownRows.append(rows[i])
            ages.append((cut - times[i]) / 86_400.0)
        }
        var skippedSet: Set<Int> = []
        for i in 0..<skipTimes.count where skipTimes[i] <= cut {
            skippedSet.insert(skipRows[i])
        }

        var recentRows: [Int] = []
        var recentOnes: [Double] = []
        var recentDecay: [Double] = []
        for i in 0..<knownRows.count where ages[i] <= soundDays {
            recentRows.append(knownRows[i])
            recentOnes.append(1.0)
            recentDecay.append(exp(-ages[i] / soundNowDays))
        }

        let fSound = soundScore(reducedFlat: reducedFlat, n: n, dim: dim, rows: recentRows, weights: recentOnes, skipped: skippedSet)
        let fSoundNow = soundScore(reducedFlat: reducedFlat, n: n, dim: dim, rows: recentRows, weights: recentDecay, skipped: skippedSet)

        func decayBuckets(tau: Double) -> (own: [Double], songSum: [Double], artistSum: [Double], albumSum: [Double]) {
            var own = [Double](repeating: 0, count: n)
            for i in 0..<knownRows.count {
                own[knownRows[i]] += exp(-ages[i] / tau)
            }
            var songSum = [Double](repeating: 0, count: lib.nSongs)
            var artistSum = [Double](repeating: 0, count: lib.nArtists)
            var albumSum = [Double](repeating: 0, count: lib.nAlbums)
            for r in 0..<n {
                let v = own[r]
                if v > 0 {
                    songSum[lib.song[r]] += v
                    artistSum[lib.artist[r]] += v
                    albumSum[lib.album[r]] += v
                }
            }
            return (own, songSum, artistSum, albumSum)
        }

        let b21 = decayBuckets(tau: 21)
        let b180 = decayBuckets(tau: 180)
        let b900 = decayBuckets(tau: 900)

        let fArtist21 = (0..<n).map { Float(log1p(max(0, b21.artistSum[lib.artist[$0]] - b21.songSum[lib.song[$0]]))) }
        let fArtist180 = (0..<n).map { Float(log1p(max(0, b180.artistSum[lib.artist[$0]] - b180.songSum[lib.song[$0]]))) }
        let fArtist900 = (0..<n).map { Float(log1p(max(0, b900.artistSum[lib.artist[$0]] - b900.songSum[lib.song[$0]]))) }
        let fAlbum180 = (0..<n).map { Float(log1p(max(0, b180.albumSum[lib.album[$0]] - b180.own[$0]))) }
        let fAlbum900 = (0..<n).map { Float(log1p(max(0, b900.albumSum[lib.album[$0]] - b900.own[$0]))) }
        let fOwn180 = (0..<n).map { Float(log1p(b180.songSum[lib.song[$0]])) }
        let fOwn900 = (0..<n).map { Float(log1p(b900.songSum[lib.song[$0]])) }

        // Genre & era log-lift over 365d decay
        var own365 = [Double](repeating: 0, count: n)
        for i in 0..<knownRows.count {
            let r = knownRows[i]
            own365[r] = min(3.0, own365[r] + exp(-ages[i] / 365.0))
        }
        let total365 = max(own365.reduce(0, +), 1.0)

        var fGenre = [Float](repeating: 0, count: n)
        if lib.nGenres > 0 {
            var gotG = [Double](repeating: 0, count: lib.nGenres)
            for pair in lib.genreRows { gotG[pair.code] += own365[pair.row] }
            var liftG = [Double](repeating: 0, count: lib.nGenres)
            for g in 0..<lib.nGenres {
                let share = lib.genreSize[g] / Double(n)
                liftG[g] = min(3.0, max(-3.0, log((gotG[g] + 5.0 * share + 1e-6) / ((total365 + 5.0) * share + 1e-6))))
            }
            for pair in lib.genreRows {
                fGenre[pair.row] += Float(liftG[pair.code])
            }
            for r in 0..<n { fGenre[r] /= Float(max(1, lib.genreCount[r])) }
        }

        var gotEra = [Double](repeating: 0, count: 19)
        var sizeEra = [Double](repeating: 0, count: 19)
        for r in 0..<n {
            gotEra[lib.era[r]] += own365[r]
            sizeEra[lib.era[r]] += 1
        }
        let liftEra = (0..<19).map { e in
            Float(min(3.0, max(-3.0, log((gotEra[e] + 5.0) / (total365 * sizeEra[e] / Double(n) + 5.0)))))
        }
        let fEra = (0..<n).map { liftEra[lib.era[$0]] }
        let fPop = lib.popularity.map { Float($0) }

        return [
            zScore(fSound), zScore(fSoundNow),
            zScore(fArtist21), zScore(fArtist180), zScore(fArtist900),
            zScore(fAlbum180), zScore(fAlbum900),
            zScore(fOwn180), zScore(fOwn900),
            zScore(fGenre), zScore(fEra), zScore(fPop),
        ]
    }

    private static func playedIn(start: Double, end: Double, times: [Double], rows: [Int]) -> [Int] {
        var set: Set<Int> = []
        for i in 0..<times.count where times[i] > start && times[i] <= end {
            set.insert(rows[i])
        }
        return Array(set)
    }

    private static func applyWeights(_ w: [Double], feats: [[Float]], n: Int) -> [Float] {
        var out = [Float](repeating: 0, count: n)
        for fIdx in 0..<featureNames.count {
            let wf = Float(w[fIdx])
            let col = feats[fIdx]
            for r in 0..<n { out[r] += col[r] * wf }
        }
        return out
    }

    private static func evaluate(
        score: [Float], cut: Double, lib: LibraryIndex, times: [Double], rows: [Int]
    ) -> CheckMetrics? {
        let n = lib.n
        let end = cut + stepDays * 86_400
        var beforeSongs: Set<Int> = []
        var recentSongs: Set<Int> = []
        for i in 0..<times.count where times[i] <= cut {
            let s = lib.song[rows[i]]
            beforeSongs.insert(s)
            if times[i] > cut - stepDays * 86_400 {
                recentSongs.insert(s)
            }
        }
        let hit = playedIn(start: cut, end: end, times: times, rows: rows).filter { !recentSongs.contains(lib.song[$0]) }
        guard hit.count >= minWindowPlays else { return nil }
        let hitSet = Set(hit)
        let top = min(topRecallK, max(1, n / 10))

        func recall(targets: [Int], allowed: (Int) -> Bool) -> Double? {
            guard !targets.isEmpty else { return nil }
            let eligible = (0..<n).filter(allowed).sorted { score[$0] > score[$1] }
            let topSet = Set(eligible.prefix(top))
            let found = targets.filter { topSet.contains($0) }.count
            return Double(found) / Double(targets.count)
        }

        let rest = (0..<n).filter { !recentSongs.contains(lib.song[$0]) && !hitSet.contains($0) }
        var rng = SplitMix64RNG(seed: 3)
        var miss: [Int] = []
        let wantMiss = min(8000, rest.count)
        for i in 0..<wantMiss {
            miss.append(rest.count == wantMiss ? rest[i] : rest[rng.nextInt(upperBound: rest.count)])
        }
        let aucScores = hit.map { Double(score[$0]) } + miss.map { Double(score[$0]) }
        let aucLabels = [Double](repeating: 1.0, count: hit.count) + [Double](repeating: 0.0, count: miss.count)
        let aucVal = LogisticRegression.auc(scores: aucScores, labels: aucLabels)
        let recAll = recall(targets: hit) { !recentSongs.contains(lib.song[$0]) }
        let newHits = hit.filter { !beforeSongs.contains(lib.song[$0]) }
        let recNew = newHits.count >= 5 ? recall(targets: newHits) {
            !recentSongs.contains(lib.song[$0]) && !beforeSongs.contains(lib.song[$0])
        } : nil

        return CheckMetrics(auc: aucVal.isFinite ? aucVal : nil, recall: recAll, recallNew: recNew)
    }

    private static func skipPenalty(
        now: Double, lib: LibraryIndex,
        times: [Double], rows: [Int],
        skipTimes: [Double], skipRows: [Int]
    ) -> [Float] {
        guard !skipRows.isEmpty else { return [Float](repeating: 0, count: lib.n) }
        var skips = [Double](repeating: 0, count: lib.n)
        var plays = [Double](repeating: 0, count: lib.n)
        for i in 0..<skipRows.count {
            skips[skipRows[i]] += exp(-max(0, now - skipTimes[i]) / 86_400.0 / 120.0)
        }
        for i in 0..<rows.count {
            plays[rows[i]] += exp(-max(0, now - times[i]) / 86_400.0 / 120.0)
        }
        var sSong = [Double](repeating: 0, count: lib.nSongs)
        var pSong = [Double](repeating: 0, count: lib.nSongs)
        var sArt = [Double](repeating: 0, count: lib.nArtists)
        var pArt = [Double](repeating: 0, count: lib.nArtists)
        for r in 0..<lib.n {
            sSong[lib.song[r]] += skips[r]; pSong[lib.song[r]] += plays[r]
            sArt[lib.artist[r]] += skips[r]; pArt[lib.artist[r]] += plays[r]
        }
        return (0..<lib.n).map { r in
            let ss = Float(log1p(max(0, sSong[lib.song[r]] - pSong[lib.song[r]])))
            let sa = Float(log1p(max(0, sArt[lib.artist[r]] - pArt[lib.artist[r]])))
            return -(skipTrackPenalty * ss + skipArtistPenalty * sa)
        }
    }

    private static func average(_ list: [CheckMetrics]) -> CheckMetrics {
        func avg(_ vals: [Double]) -> Double? {
            guard !vals.isEmpty else { return nil }
            return ((vals.reduce(0, +) / Double(vals.count)) * 1000.0).rounded() / 1000.0
        }
        return CheckMetrics(
            auc: avg(list.compactMap(\.auc)),
            recall: avg(list.compactMap(\.recall)),
            recallNew: avg(list.compactMap(\.recallNew))
        )
    }

    /// Runs walk-forward training and self-validation against sound-only.
    public static func train(
        now: Double = Date().timeIntervalSince1970,
        keys: [String],
        reducedFlat: [Float],
        dim: Int,
        metaByID: [String: UnifiedTrackMeta],
        genresByID: [String: Set<String>],
        listens: [CombinedListen],
        skips: [(timestamp: Double, trackID: String)]
    ) -> TrainResult? {
        guard !keys.isEmpty, let lib = LibraryIndex.build(keys: keys, metaByID: metaByID, genresByID: genresByID) else {
            return nil
        }
        var index: [String: Int] = [:]
        index.reserveCapacity(keys.count)
        for (i, k) in keys.enumerated() { index[k] = i }

        var times: [Double] = []
        var rows: [Int] = []
        for l in listens where l.timestamp <= now {
            if let tid = l.trackID, let r = index[tid] {
                times.append(l.timestamp)
                rows.append(r)
            }
        }
        guard times.count >= 200 else { return nil }

        var skipTimes: [Double] = []
        var skipRows: [Int] = []
        for s in skips where s.timestamp <= now && s.timestamp >= now - 365 * 86_400 {
            if let r = index[s.trackID] {
                skipTimes.append(s.timestamp)
                skipRows.append(r)
            }
        }

        let step = stepDays * 86_400
        let windows = (0..<(windowsCount + testWindowsCount)).map { j -> (cut: Double, feats: [[Float]]) in
            let cut = now - step * Double(j + 1)
            let feats = computeFeatures(cut: cut, lib: lib, reducedFlat: reducedFlat, dim: dim,
                                        times: times, rows: rows, skipTimes: skipTimes, skipRows: skipRows)
            return (cut, feats)
        }

        func learn(slice: ArraySlice<(cut: Double, feats: [[Float]])>) -> [Double]? {
            var xFlat: [Double] = []
            var y: [Double] = []
            var valid = 0
            let fCount = featureNames.count
            for (offset, item) in slice.enumerated() {
                let hit = playedIn(start: item.cut, end: item.cut + step, times: times, rows: rows)
                guard hit.count >= minWindowPlays else { continue }
                let hitSet = Set(hit)
                var rng = SplitMix64RNG(seed: UInt64(offset + 1))
                let want = min(negativesPerWindow, max(0, lib.n - hitSet.count))
                var miss: [Int] = []
                var seen: Set<Int> = []
                var attempts = 0
                while miss.count < want && attempts < want * 4 + 100 {
                    attempts += 1
                    let cand = rng.nextInt(upperBound: lib.n)
                    if !hitSet.contains(cand) && seen.insert(cand).inserted { miss.append(cand) }
                }
                for r in hit {
                    for f in 0..<fCount { xFlat.append(Double(item.feats[f][r])) }
                    y.append(1.0)
                }
                for r in miss {
                    for f in 0..<fCount { xFlat.append(Double(item.feats[f][r])) }
                    y.append(0.0)
                }
                valid += 1
            }
            guard valid >= minWindows else { return nil }
            let totalRows = y.count
            return LogisticRegression.fit(xFlat: xFlat, rows: totalRows, cols: fCount, y: y, lambda: ridgeLambda)
        }

        var oursMetrics: [CheckMetrics] = []
        var soundMetrics: [CheckMetrics] = []
        for j in 0..<testWindowsCount {
            let slice = windows[(j + 1)..<min(windows.count, j + 1 + windowsCount)]
            guard let w = learn(slice: slice) else { continue }
            let (cut, feats) = windows[j]
            let sOurs = applyWeights(w, feats: feats, n: lib.n)
            if let a = evaluate(score: sOurs, cut: cut, lib: lib, times: times, rows: rows),
               let b = evaluate(score: feats[0], cut: cut, lib: lib, times: times, rows: rows) {
                oursMetrics.append(a)
                soundMetrics.append(b)
            }
        }
        guard !oursMetrics.isEmpty else { return nil }
        let checkOurs = average(oursMetrics)
        let checkSound = average(soundMetrics)

        guard let a1 = checkOurs.auc, let a0 = checkSound.auc,
              let r1 = checkOurs.recall, let r0 = checkSound.recall,
              a1 >= a0, r1 > r0 else {
            return TrainResult(scores: nil, weights: nil, check: checkOurs,
                               checkSoundOnly: checkSound, windowsUsed: oursMetrics.count, skipsCount: skipRows.count)
        }

        guard let finalW = learn(slice: windows.prefix(windowsCount)) else { return nil }
        let nowFeats = computeFeatures(cut: now, lib: lib, reducedFlat: reducedFlat, dim: dim,
                                       times: times, rows: rows, skipTimes: skipTimes, skipRows: skipRows)
        var finalScore = zScore(applyWeights(finalW, feats: nowFeats, n: lib.n))
        let pen = skipPenalty(now: now, lib: lib, times: times, rows: rows, skipTimes: skipTimes, skipRows: skipRows)
        for i in 0..<finalScore.count { finalScore[i] += pen[i] }

        var wDict: [String: Double] = [:]
        for (i, name) in featureNames.enumerated() {
            wDict[name] = (finalW[i] * 100.0).rounded() / 100.0
        }
        return TrainResult(scores: finalScore, weights: wDict, check: checkOurs,
                           checkSoundOnly: checkSound, windowsUsed: oursMetrics.count, skipsCount: skipRows.count)
    }
}
