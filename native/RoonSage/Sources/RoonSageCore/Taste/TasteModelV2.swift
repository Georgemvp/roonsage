import AudioAnalysis
import Foundation

/// Unified Taste v2 engine (port of `mediasage-roon/backend/taste.py`).
///
/// Combines deduplicated Roon + local listen history, explicit skips (`roon_play_events`),
/// and thumbs-down votes (`mix_votes`) over 128-dim L2-normalized PCA CLAP vectors.
/// First validates on a strict 14-day holdout, optionally blends 8 spherical taste-island
/// prototypes if holdout AUC improves by `>= 0.003`, then evaluates `AffinityModel`.
public actor TasteModelV2 {

    public static let modelVersion = "learned-1"
    public static let historyDays: Double = 730
    public static let minPositives = 150
    public static let backgroundMultiplier = 6
    public static let skipWeight = 3.0
    public static let holdoutDays: Double = 14
    public static let minAUC = 0.6
    public static let retrainInterval: TimeInterval = 6 * 3600
    public static let topBonusCount = 5000
    public static let bottomPenaltyCount = 3500
    public static let maxBonus = 0.5
    public static let maxPenalty = -0.4
    public static let prototypeCount = 8

    public struct ModelInfo: Sendable, Codable {
        public var tasteModel: String
        public var positives: Int
        public var auc: Double?
        public var aucNew: Double?
        public var protoWeight: Double
        public var weights: [String: Double]?
        public var check: AffinityModel.CheckMetrics?
        public var checkSoundOnly: AffinityModel.CheckMetrics?
        public var trainedAt: Double

        enum CodingKeys: String, CodingKey {
            case tasteModel = "taste_model"
            case positives = "taste_positives"
            case auc = "taste_auc"
            case aucNew = "taste_auc_new"
            case protoWeight = "taste_proto_weight"
            case weights = "taste_weights"
            case check = "taste_check"
            case checkSoundOnly = "taste_check_sound_only"
            case trainedAt = "trained_at"
        }
    }

    private struct CachedState {
        var vectorSig: String
        var listensCount: Int
        var info: ModelInfo
        var keys: [String]
        var scores: [Float]
        var ranks: [String: Double]?
    }

    private var cached: CachedState?
    /// What the hearts looked like at the last check, and when they last made the model retrain.
    private var heartsSeen: String?
    /// A new heart or dislike retrains the model after this long (a model is not retrained on every tap).
    static let heartRetrainDelay: TimeInterval = 15 * 60

    public init() {}

    /// Ensures the model is loaded/trained and returns normalized taste ranks (`0...1`, 1 = closest).
    public func ranks(database: DatabaseManager, forceRetrain: Bool = false) async -> (ranks: [String: Double], info: ModelInfo?) {
        guard let state = await ensureModel(database: database, forceRetrain: forceRetrain),
              !state.scores.isEmpty, state.scores.count == state.keys.count else {
            return ([:], cached?.info)
        }
        if let existing = state.ranks {
            return (existing, state.info)
        }
        let n = state.scores.count
        let order = (0..<n).sorted { state.scores[$0] < state.scores[$1] }
        var rDict: [String: Double] = [:]
        rDict.reserveCapacity(n)
        let denom = Double(max(1, n - 1))
        for (rankIdx, rowIdx) in order.enumerated() {
            rDict[state.keys[rowIdx]] = Double(rankIdx) / denom
        }
        cached?.ranks = rDict
        return (rDict, state.info)
    }

    /// Returns bonus/penalty map per track ID (top tracks get up to `+0.5`, bottom tail down to `-0.4`).
    public func bonuses(database: DatabaseManager, includePenalties: Bool = false) async -> (scores: [String: Double], info: ModelInfo?) {
        guard let state = await ensureModel(database: database),
              !state.scores.isEmpty, state.scores.count == state.keys.count else {
            return ([:], cached?.info)
        }
        let n = state.keys.count
        let orderDesc = (0..<n).sorted { state.scores[$0] > state.scores[$1] }
        let top = min(Self.topBonusCount, n)
        let topIdx = orderDesc.prefix(top)
        let hi = Double(state.scores[topIdx.first!])
        let lo = Double(state.scores[topIdx.last!])
        let span = max(hi - lo, 1e-6)
        var out: [String: Double] = [:]
        out.reserveCapacity(top + (includePenalties ? Self.bottomPenaltyCount : 0))
        for i in topIdx {
            out[state.keys[i]] = Self.maxBonus * (0.25 + 0.75 * (Double(state.scores[i]) - lo) / span)
        }
        if includePenalties && n > top + 200 {
            let bot = min(Self.bottomPenaltyCount, n - top)
            let botIdx = orderDesc.suffix(bot)
            let wLo = Double(state.scores[botIdx.last!])
            let wHi = Double(state.scores[botIdx.first!])
            let wSpan = max(wHi - wLo, 1e-6)
            for i in botIdx where out[state.keys[i]] == nil {
                out[state.keys[i]] = Self.maxPenalty * (0.25 + 0.75 * (wHi - Double(state.scores[i])) / wSpan)
            }
        }
        return (out, state.info)
    }

    /// Context-aware daypart affinity bonuses (`0...1`) for morning/afternoon/evening/night listening.
    /// Returns `[:]` when fewer than 20 listens exist in the active daypart.
    /// A mix that already holds the listen history passes it in (`listens`) instead of reading it again.
    public func daypartBonuses(
        database: DatabaseManager, hour: Int? = nil, listens: [CombinedListen]? = nil,
        canonical: (String) -> String = { $0 }
    ) async -> [String: Double] {
        let activeHour = hour ?? Calendar.current.component(.hour, from: Date())
        let now = Date().timeIntervalSince1970
        let history: [CombinedListen]
        if let listens { history = listens } else {
            history = await database.combinedListenHistory(since: now - 365 * 86_400, until: now)
        }
        return Self.daypartLift(listens: history, hour: activeHour, now: now, canonical: canonical)
    }

    /// How much more a track is played in this part of the day than its plays over the whole day would give.
    /// A track that is played at every hour scores 0, however often; one that belongs to this part of the day scores
    /// towards 1. `canonical` maps the id of a listen to the row that can be played (another row can hold the same recording).
    static func daypartLift(
        listens: [CombinedListen], hour: Int, now: Double, canonical: (String) -> String = { $0 },
        calendar: Calendar = .current, weekend: Bool? = nil
    ) -> [String: Double] {
        let plain = lift(listens: listens, hour: hour, now: now, canonical: canonical, calendar: calendar, weekend: nil)
        guard let weekend else { return plain }
        // Friday evening is not Tuesday evening: where the listener has enough plays on this kind of day, the lift
        // of that kind of day counts as much as the lift over the whole week. Otherwise the plain lift stands.
        let split = lift(listens: listens, hour: hour, now: now, canonical: canonical, calendar: calendar, weekend: weekend)
        guard !split.isEmpty else { return plain }
        var out: [String: Double] = [:]
        for id in Set(plain.keys).union(split.keys) {
            let v = 0.5 * (plain[id] ?? 0) + 0.5 * (split[id] ?? 0)
            if v > 0 { out[id] = v }
        }
        return out
    }

    private static func lift(
        listens: [CombinedListen], hour: Int, now: Double, canonical: (String) -> String,
        calendar: Calendar, weekend: Bool?
    ) -> [String: Double] {
        let bucket = daypartBucket(for: hour)
        let since = now - 365 * 86_400
        var inBucket: [String: Int] = [:]
        var overall: [String: Int] = [:]
        var bucketTotal = 0
        var allTotal = 0
        for l in listens where l.timestamp >= since && l.timestamp <= now {
            guard let raw = l.trackID, !raw.isEmpty else { continue }
            let date = Date(timeIntervalSince1970: l.timestamp)
            if let weekend, calendar.isDateInWeekend(date) != weekend { continue }
            let id = canonical(raw)
            allTotal += 1
            overall[id, default: 0] += 1
            let h = calendar.component(.hour, from: date)
            guard daypartBucket(for: h) == bucket else { continue }
            bucketTotal += 1
            inBucket[id, default: 0] += 1
        }
        guard bucketTotal >= 20, allTotal > 0 else { return [:] }
        let share = Double(bucketTotal) / Double(allTotal)
        var out: [String: Double] = [:]
        out.reserveCapacity(inBucket.count)
        for (id, count) in inBucket where count >= 2 {
            // The plays this track would have here if it were played evenly over the day. One extra play on each
            // side keeps a track with few plays from jumping to the top.
            let expected = Double(overall[id] ?? count) * share
            let lift = log((Double(count) + 1) / (expected + 1)) / log(3)
            if lift > 0 { out[id] = min(1, lift) }
        }
        return out
    }

    /// The same four parts of the day as `Dayparts.definitions` (ochtend 6-12, middag 12-18, avond 18-24, nacht 0-6).
    private static func daypartBucket(for hour: Int) -> Int {
        switch hour {
        case 6..<12: return 0 // morning
        case 12..<18: return 1 // afternoon
        case 18..<24: return 2 // evening
        default: return 3      // night
        }
    }

    public func status(database: DatabaseManager) async -> [String: Any] {
        let hist = await database.tasteHistoryV2(limit: 60)
        guard let first = hist.first else {
            return ["trained": false]
        }
        let latestAt = first["at"] as? Double ?? 0
        let weekAgo = hist.first { ($0["at"] as? Double ?? 0) <= latestAt - 6 * 86_400 }
        var out: [String: Any] = [
            "trained": true,
            "trained_at": latestAt,
            "positives": first["positives"] as? Int ?? 0,
            "auc": first["auc"] ?? NSNull(),
            "auc_new": first["auc_new"] ?? NSNull(),
            "auc_week_ago": weekAgo?["auc"] ?? NSNull(),
            "history": Array(hist.prefix(30).reversed()),
        ]
        if let info = cached?.info {
            out["model"] = info.tasteModel
            out["weights"] = info.weights ?? NSNull()
            out["check"] = info.check.map { ["auc": $0.auc as Any, "recall": $0.recall as Any, "recall_new": $0.recallNew as Any] } ?? NSNull()
            out["check_sound_only"] = info.checkSoundOnly.map { ["auc": $0.auc as Any, "recall": $0.recall as Any, "recall_new": $0.recallNew as Any] } ?? NSNull()
        }
        return out
    }

    private func ensureModel(database: DatabaseManager, forceRetrain: Bool = false) async -> CachedState? {
        let now = Date().timeIntervalSince1970
        let listensCount = await database.listenSignalCount()
        // Check a 0-MB SQL signature before loading the ~330 MB embedding matrix.
        guard let embSig = await database.embeddingsSignature() else { return nil }
        let sig = embSig.fullSignature
        // A heart or dislike says more than a listen: it does not wait for the six-hour interval. The first look only
        // notes what is there (a restart must not retrain), a later change retrains once the model is a little old.
        let hearts = await database.feedbackStamp()
        let heartsChanged = heartsSeen != nil && heartsSeen != hearts

        if !forceRetrain {
            if let c = cached, c.vectorSig == sig,
               !(heartsChanged && now - c.info.trainedAt > Self.heartRetrainDelay),
               now - c.info.trainedAt < Self.retrainInterval || c.listensCount == listensCount {
                if heartsSeen == nil { heartsSeen = hearts }
                return c
            }
            if cached == nil,
               let disk = await database.loadTasteModelV2(version: Self.modelVersion, vectorSig: sig),
               let info = try? JSONDecoder().decode(ModelInfo.self, from: Data(disk.infoJSON.utf8)) {
                let state = CachedState(vectorSig: sig, listensCount: disk.listensCount, info: info,
                                        keys: disk.keys, scores: disk.scores, ranks: nil)
                cached = state
                if now - info.trainedAt < Self.retrainInterval || disk.listensCount == listensCount {
                    if heartsSeen == nil { heartsSeen = hearts }
                    return state
                }
            }
        }

        guard let matrix = await database.embeddingsMatrix() else { return nil }
        // The matrix says which vectors it holds; that can be newer than the signature asked for a moment ago.
        let matrixSig = matrix.signature.isEmpty ? sig : matrix.signature
        let trained = await train(database: database, matrix: matrix, sig: matrixSig, listensCount: listensCount, now: now)
        cached = trained
        heartsSeen = hearts
        if let trained, let infoData = try? JSONEncoder().encode(trained.info),
           let infoJSON = String(data: infoData, encoding: .utf8) {
            try? await database.saveTasteModelV2(
                version: Self.modelVersion, vectorSig: matrixSig, infoJSON: infoJSON,
                listensCount: listensCount, keys: trained.keys, scores: trained.scores
            )
        }
        return trained
    }

    private func train(
        database: DatabaseManager,
        matrix: EmbeddingMatrix,
        sig: String,
        listensCount: Int,
        now: Double
    ) async -> CachedState? {
        let reduced = ReducedEmbeddingSpace.reduce(
            rawFlat: matrix.rawFlat, rows: matrix.count, dim: matrix.dim, targetDim: 128
        )
        let index = matrix.indexByKey()
        let listens = await database.combinedListenHistory(since: now - Self.historyDays * 86_400, until: now)
        let skipsRaw = await database.roonPlayEvents(since: Int(now - Self.historyDays * 86_400), until: Int(now))
            .filter { $0.outcome == .skipped }
            .compactMap { e -> (Double, String)? in
                guard let tid = e.trackID else { return nil }
                return (Double(e.startedAt), tid)
            }
        let bans = await database.bannedTrackIDs(for: nil)
        let feedbackEntries = (try? await database.allFeedback()) ?? []
        var rowsByMatchKey: [String: [Int]] = [:]
        rowsByMatchKey.reserveCapacity(matrix.matchKeys.count)
        for (i, mk) in matrix.matchKeys.enumerated() where !mk.isEmpty {
            rowsByMatchKey[mk, default: []].append(i)
        }
        var likedRows: Set<Int> = []
        var dislikedRows: Set<Int> = []
        for fb in feedbackEntries {
            guard let matched = rowsByMatchKey[fb.matchKey] else { continue }
            if fb.kind == "like" || fb.kind == "up" {
                likedRows.formUnion(matched)
            } else if fb.kind == "dislike" || fb.kind == "down" {
                dislikedRows.formUnion(matched)
            }
        }

        func buildExamples(until: Double) -> (played: [Int: Double], skipped: Set<Int>) {
            var pCounts: [Int: Double] = [:]
            for l in listens where l.timestamp <= until {
                if let tid = l.trackID, let r = index[tid] {
                    pCounts[r, default: 0] += 1
                }
            }
            // Fold explicit library likes/dislikes into taste training so hearts count at the next retrain (within minutes, see heartRetrainDelay).
            if until >= now {
                for r in likedRows {
                    pCounts[r, default: 0] = max(pCounts[r, default: 0], 2.0)
                }
            }
            var sCounts: [Int: Double] = [:]
            for (ts, tid) in skipsRaw where ts <= until {
                if let r = index[tid] { sCounts[r, default: 0] += 1 }
            }
            var neg: Set<Int> = []
            for tid in bans {
                if let r = index[tid] { neg.insert(r) }
            }
            neg.formUnion(dislikedRows)
            for (r, sc) in sCounts where (pCounts[r] ?? 0) <= 2.0 * sc && !likedRows.contains(r) {
                neg.insert(r)
            }
            return (pCounts, neg)
        }

        // 1. Validate sound model on holdout window
        let cut = now - Self.holdoutDays * 86_400
        let (beforeP, beforeSkip) = buildExamples(until: cut)
        let afterRows = Set(listens.filter { $0.timestamp > cut }.compactMap { $0.trackID.flatMap { index[$0] } })
        var holdoutAUC: Double?
        var holdoutAUCNew: Double?
        var protoWeight: Double = 0.0

        if beforeP.count >= Self.minPositives && afterRows.count >= 10 {
            let sBefore = Self.fitSoundScores(reduced: reduced, played: beforeP, skipped: beforeSkip)
            holdoutAUC = Self.holdoutAUC(scores: sBefore, testRows: Array(afterRows),
                                         exclude: Set(beforeP.keys).union(afterRows), n: matrix.count)
            let posNoSkip = Array(beforeP.keys).filter { !beforeSkip.contains($0) }
            if let proto = Self.prototypeScores(reduced: reduced, posRows: posNoSkip), let baseAUC = holdoutAUC {
                let blended = Self.blendZ(sBefore, proto, weightB: 0.25)
                let blendAUC = Self.holdoutAUC(scores: blended, testRows: Array(afterRows),
                                                exclude: Set(beforeP.keys).union(afterRows), n: matrix.count)
                if let blendAUC, blendAUC >= baseAUC + 0.003 {
                    protoWeight = 0.25
                    holdoutAUC = blendAUC
                }
            }
            let newRows = afterRows.filter { beforeP[$0] == nil }
            if newRows.count >= 10 {
                holdoutAUCNew = Self.holdoutAUC(scores: sBefore, testRows: Array(newRows),
                                                exclude: Set(beforeP.keys).union(afterRows), n: matrix.count)
            }
        }

        // 2. Final training
        let (allP, allSkip) = buildExamples(until: now)
        var info = ModelInfo(
            tasteModel: "too few listens",
            positives: allP.count,
            auc: holdoutAUC.map { ($0 * 1000.0).rounded() / 1000.0 },
            aucNew: holdoutAUCNew.map { ($0 * 1000.0).rounded() / 1000.0 },
            protoWeight: protoWeight,
            weights: nil,
            check: nil,
            checkSoundOnly: nil,
            trainedAt: now
        )
        guard allP.count >= Self.minPositives else {
            return CachedState(vectorSig: sig, listensCount: listensCount, info: info, keys: matrix.keys, scores: [], ranks: nil)
        }

        // 3. Try beyond-sound AffinityModel (used only if it wins on holdout)
        let metaList = await database.unifiedTrackRows()
        let metaByID = Dictionary(metaList.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let genresByID = await database.trackGenresMap()
        let fullSkips: [(timestamp: Double, trackID: String)] = skipsRaw + bans.map { (now, $0) }
        if let affinity = AffinityModel.train(
            now: now, keys: matrix.keys, reducedFlat: reduced.vectors, dim: reduced.dim,
            metaByID: metaByID, genresByID: genresByID, listens: listens, skips: fullSkips
        ) {
            info.check = affinity.check
            info.checkSoundOnly = affinity.checkSoundOnly
            if let affScores = affinity.scores {
                info.tasteModel = "learned"
                info.weights = affinity.weights
                let wJSON = affinity.weights.flatMap { try? JSONEncoder().encode($0) }.flatMap { String(data: $0, encoding: .utf8) }
                try? await database.appendTasteHistoryV2(
                    trainedAt: now, positives: allP.count, auc: info.auc, aucNew: info.aucNew,
                    recallAll: affinity.check.recall, recallNew: affinity.check.recallNew, weightsJSON: wJSON
                )
                return CachedState(vectorSig: sig, listensCount: listensCount, info: info,
                                   keys: matrix.keys, scores: affScores, ranks: nil)
            }
        }

        if let holdoutAUC, holdoutAUC < Self.minAUC {
            info.tasteModel = "too weak"
            return CachedState(vectorSig: sig, listensCount: listensCount, info: info, keys: matrix.keys, scores: [], ranks: nil)
        }

        var finalScores = Self.fitSoundScores(reduced: reduced, played: allP, skipped: allSkip)
        if protoWeight > 0,
           let proto = Self.prototypeScores(reduced: reduced, posRows: Array(allP.keys).filter { !allSkip.contains($0) }) {
            finalScores = Self.blendZ(finalScores, proto, weightB: Float(protoWeight))
        }
        info.tasteModel = protoWeight > 0 ? "clap-logistic+proto" : "clap-logistic"
        try? await database.appendTasteHistoryV2(
            trainedAt: now, positives: allP.count, auc: info.auc, aucNew: info.aucNew,
            recallAll: nil, recallNew: nil, weightsJSON: nil
        )
        return CachedState(vectorSig: sig, listensCount: listensCount, info: info,
                           keys: matrix.keys, scores: finalScores, ranks: nil)
    }

    private static func fitSoundScores(
        reduced: ReducedEmbeddingSpace.Result,
        played: [Int: Double],
        skipped: Set<Int>
    ) -> [Float] {
        let n = reduced.rows
        let dim = reduced.dim
        let posItems = played.filter { !skipped.contains($0.key) }.sorted { $0.key < $1.key }
        let taken = Set(posItems.map(\.key)).union(skipped)
        var rng = SplitMix64RNG(seed: 7)
        let bgCount = min(30_000, max(100, backgroundMultiplier * max(1, posItems.count)), max(0, n - taken.count))
        var bg: [Int] = []
        var seen: Set<Int> = []
        var attempts = 0
        while bg.count < bgCount && attempts < bgCount * 4 + 100 {
            attempts += 1
            let idx = rng.nextInt(upperBound: n)
            if !taken.contains(idx) && seen.insert(idx).inserted { bg.append(idx) }
        }
        let skipArr = skipped.sorted()
        let totalRows = posItems.count + bg.count + skipArr.count
        var xFlat = [Double](repeating: 0, count: totalRows * dim)
        var y = [Double](repeating: 0, count: totalRows)
        var sw = [Double](repeating: 1.0, count: totalRows)

        var c = 0
        for (r, cnt) in posItems {
            let src = r * dim; let dst = c * dim
            for d in 0..<dim { xFlat[dst + d] = Double(reduced.vectors[src + d]) }
            y[c] = 1.0
            sw[c] = max(0.5, min(3.0, log1p(cnt)))
            c += 1
        }
        for r in bg {
            let src = r * dim; let dst = c * dim
            for d in 0..<dim { xFlat[dst + d] = Double(reduced.vectors[src + d]) }
            y[c] = 0.0; sw[c] = 1.0; c += 1
        }
        for r in skipArr {
            let src = r * dim; let dst = c * dim
            for d in 0..<dim { xFlat[dst + d] = Double(reduced.vectors[src + d]) }
            y[c] = 0.0; sw[c] = skipWeight; c += 1
        }
        let w = LogisticRegression.fit(xFlat: xFlat, rows: totalRows, cols: dim, y: y, sampleWeights: sw, lambda: 10.0)
        return LogisticRegression.score(xFlat: reduced.vectors, rows: n, cols: dim, weights: w)
    }

    private static func prototypeScores(reduced: ReducedEmbeddingSpace.Result, posRows: [Int]) -> [Float]? {
        guard posRows.count >= max(30, prototypeCount * 4) else { return nil }
        let dim = reduced.dim
        var sample = [Float](repeating: 0, count: posRows.count * dim)
        for (i, r) in posRows.enumerated() {
            sample.replaceSubrange((i * dim)..<((i + 1) * dim), with: reduced.vectors[(r * dim)..<((r + 1) * dim)])
        }
        let k = min(prototypeCount, max(2, posRows.count / 25))
        let km = SphericalKMeans.fit(xFlat: sample, rows: posRows.count, dim: dim, k: k, iterations: 10, seed: 5)
        guard !km.centroids.isEmpty else { return nil }
        var out = [Float](repeating: -1, count: reduced.rows)
        for r in 0..<reduced.rows {
            let base = r * dim
            var best: Float = -1
            for cent in km.centroids {
                var dot: Float = 0
                for d in 0..<dim { dot += reduced.vectors[base + d] * cent[d] }
                if dot > best { best = dot }
            }
            out[r] = best
        }
        return out
    }

    private static func blendZ(_ a: [Float], _ b: [Float], weightB: Float) -> [Float] {
        let za = AffinityModel.zScore(a)
        let zb = AffinityModel.zScore(b)
        let wa = 1.0 - weightB
        return (0..<min(za.count, zb.count)).map { wa * za[$0] + weightB * zb[$0] }
    }

    private static func holdoutAUC(scores: [Float], testRows: [Int], exclude: Set<Int>, n: Int) -> Double? {
        guard !testRows.isEmpty else { return nil }
        var rng = SplitMix64RNG(seed: 5)
        let want = min(6000, max(0, n - exclude.count))
        var neg: [Int] = []
        var seen: Set<Int> = []
        var attempts = 0
        while neg.count < want && attempts < want * 4 + 100 {
            attempts += 1
            let idx = rng.nextInt(upperBound: n)
            if !exclude.contains(idx) && seen.insert(idx).inserted { neg.append(idx) }
        }
        let s = testRows.map { Double(scores[$0]) } + neg.map { Double(scores[$0]) }
        let y = [Double](repeating: 1.0, count: testRows.count) + [Double](repeating: 0.0, count: neg.count)
        let val = LogisticRegression.auc(scores: s, labels: y)
        return val.isFinite ? val : nil
    }
}
