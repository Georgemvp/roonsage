import AudioAnalysis
#if canImport(Accelerate)
import Accelerate
#endif
import Foundation

/// The "smart radio" ranker — the heart of the Plexamp-class stations.
///
/// Where `SonicEngine.nearest(toSeeds:)` simply averages the seed embeddings into
/// one centroid and returns the cosine-nearest tracks, `RadioEngine` adds the four
/// things that make a station feel *curated* rather than "nearest 250":
///
///  1. **Multi-anchor relevance.** A seed set that spans ballads *and* bangers
///     has a centroid stuck in the muddy middle. We keep every seed as an anchor
///     and score a candidate on a blend of (a) closeness to the centroid and
///     (b) closeness to its *nearest* anchor — so both poles stay represented.
///  2. **The adventurousness dial.** One knob (0 = familiar, 1 = adventurous)
///     that simultaneously biases toward novelty (unheard artists / farther-out
///     sonics) and loosens the MMR diversity λ, so the station can be a cosy
///     deep-cut hour or a voyage.
///  3. **Taste steering in vector space.** Liked tracks pull the query toward
///     them; disliked tracks push it away (reusing the Song-Alchemy ADD/SUBTRACT
///     idea) — and disliked tracks can be hard-banned instead of down-sampled.
///  4. **MMR diversification + a reason per pick**, so the result isn't five
///     tracks off one album and every track can explain why it's there.
///
/// Pure + deterministic given its inputs (a `salt` seeds the daily variety), runs
/// off-main. Requires a `VectorIndex`; callers keep the rule-based path for when
/// embeddings are absent or the A/B flag is off.
public enum RadioEngine {

    // MARK: Options

    public struct Options: Sendable {
        /// 0 = play it safe (close + familiar), 1 = surprise me (far + new).
        public var adventurousness: Double
        /// How many ranked, diversified tracks to return.
        public var poolLimit: Int
        /// Size of the raw cosine pool considered before MMR (≫ poolLimit).
        public var candidateK: Int
        /// Remove disliked tracks entirely (vs. the caller's soft down-sampling).
        public var hardBanDisliked: Bool
        /// Flow-order the result into a smooth journey (off for "ranked list" UIs).
        public var sequence: Bool
        /// Energy shape when sequencing.
        public var arc: RadioSequencer.Arc
        /// Library-calibrated quality floor: candidates whose nearest-anchor
        /// similarity falls below this are dropped outright (LMS's adaptive
        /// max-distance constraint). nil = no floor (old behaviour).
        public var similarityFloor: Double?
        /// How hard the MEASURED scalars (tempo, harmonic key, perceptual
        /// energy, CLAP tags) may tilt the embedding ranking. The engine used
        /// to ignore them entirely — scalars only re-entered at sequencing
        /// time, so two tracks the cosine judged equal were ordered without
        /// ever consulting their tempo or key. Deliberately small: the
        /// embedding stays the primary signal and this is a tie-breaker.
        /// 0 = old behaviour.
        public var scalarCoherence: Double

        public init(adventurousness: Double = 0.35, poolLimit: Int = 250, candidateK: Int = 900,
                    hardBanDisliked: Bool = false, sequence: Bool = true,
                    arc: RadioSequencer.Arc = .smooth, similarityFloor: Double? = nil,
                    scalarCoherence: Double = 0.12) {
            self.adventurousness = min(1, max(0, adventurousness))
            self.poolLimit = poolLimit
            self.candidateK = candidateK
            self.hardBanDisliked = hardBanDisliked
            self.sequence = sequence
            self.arc = arc
            self.similarityFloor = similarityFloor
            self.scalarCoherence = max(0, scalarCoherence)
        }

        /// The dial expressed in σ's (LMS-audit §2.2): a cosy station keeps
        /// candidates within ~1σ of the library's typical nearest-neighbour
        /// similarity; an adventurous one stretches to ~3σ.
        public static func floor(stats: VectorIndex.NNStats, adventurousness: Double) -> Double {
            stats.floor(sigmas: 1 + 2 * min(1, max(0, adventurousness)))
        }
    }

    // MARK: Reason (explainability — "why is this here?")

    public struct Reason: Sendable, Equatable, Codable {
        public enum Kind: String, Sendable, Codable {
            case similar     // sonically close to a seed
            case favorite    // near something you thumbed up
            case genre       // shares the station's genre
            case discovery   // a deliberate stretch / unheard artist
        }
        public var kind: Kind
        public var detail: String   // e.g. an artist name or genre, may be empty

        /// A short Dutch sentence for the UI ("Waarom deze track").
        public var text: String {
            switch kind {
            case .similar:   return detail.isEmpty ? "Klinkt als je seeds" : "Klinkt als \(detail)"
            case .favorite:  return detail.isEmpty ? "Past bij je likes" : "Omdat je \(detail) mooi vond"
            case .genre:     return detail.isEmpty ? "Past bij het genre" : "Uit je \(detail)-hoek"
            case .discovery: return detail.isEmpty ? "Ontdekking" : "Ontdekking — \(detail)"
            }
        }
    }

    public struct Result: Sendable {
        public var track: DatabaseManager.SonicTrack
        public var score: Double
        public var reason: Reason
    }

    // MARK: Ranking

    /// Rank + diversify the library around `seeds`. `index` is required (the
    /// embedding path); callers fall back to `SonicEngine` when it's nil.
    /// Everything the ranking knows about the listener and the request, other
    /// than the seeds themselves.
    ///
    /// These used to be fifteen loose parameters on `rank`. That shape made the
    /// engine expensive to extend: every new signal (skips, related artists, the
    /// text anchor, seed weights…) meant a new parameter, and the six call sites
    /// — Radio, ArtistRadio, Features ×2, Generate, DiscoverWeekly — all had to
    /// be revisited even when they had nothing to pass. Defaulted fields on a
    /// struct mean adding a signal now touches this type and the engine, and
    /// nothing else.
    ///
    /// All fields default to "no opinion", so `Context()` ranks on the seeds alone.
    public struct Context: Sendable {
        /// Content keys the listener disliked. Soft-downweighted, or removed
        /// entirely when `Options.hardBanDisliked`.
        public var disliked: Set<String> = []
        /// Content keys the listener skipped — a weaker negative than a dislike.
        public var skippedKeys: Set<String> = []
        /// Content keys the listener liked; pulls the query vector toward them.
        public var likedKeys: Set<String> = []
        /// Artists already in the library, for the familiarity/novelty balance.
        public var knownArtists: Set<String> = []
        /// Long-run personal taste vector, blended into the query.
        public var tasteVector: [Float]?
        /// Optional multi-prototype taste islands for eclectic listeners (prevents muddy centroid pull).
        public var tastePrototypes: [[Float]] = []
        /// Genres of the seeds, for the genre-coherence nudge.
        public var seedGenres: Set<String> = []
        /// Genres per track id, so candidates can be compared to `seedGenres`.
        public var genresById: [String: Set<String>] = [:]
        /// Per-seed weights (Sonic DNA passes play-recency). Must be the same
        /// count as `seeds` or it is ignored.
        public var seedWeights: [Double]?
        /// Artist name → relatedness score, from the fan graph.
        public var relatedArtists: [String: Double] = [:]
        /// Stable tie-break salt, so a re-run of the same station reshuffles
        /// deterministically instead of returning an identical list.
        public var salt: String = ""
        /// CLAP text embedding for a free-text request; joins the seeds as an
        /// extra anchor, and carries the query alone when there are no seeds.
        public var queryAnchor: [Float]?

        /// Every field defaults, so a caller names only the signals it has — and
        /// a field added here breaks no existing call site. That is the whole
        /// point of the type; keep the defaults when extending it.
        public init(disliked: Set<String> = [],
                    skippedKeys: Set<String> = [],
                    likedKeys: Set<String> = [],
                    knownArtists: Set<String> = [],
                    tasteVector: [Float]? = nil,
                    tastePrototypes: [[Float]] = [],
                    seedGenres: Set<String> = [],
                    genresById: [String: Set<String>] = [:],
                    seedWeights: [Double]? = nil,
                    relatedArtists: [String: Double] = [:],
                    salt: String = "",
                    queryAnchor: [Float]? = nil) {
            self.disliked = disliked
            self.skippedKeys = skippedKeys
            self.likedKeys = likedKeys
            self.knownArtists = knownArtists
            self.tasteVector = tasteVector
            self.tastePrototypes = tastePrototypes
            self.seedGenres = seedGenres
            self.genresById = genresById
            self.seedWeights = seedWeights
            self.relatedArtists = relatedArtists
            self.salt = salt
            self.queryAnchor = queryAnchor
        }
    }

    public static func rank(
        seeds: [DatabaseManager.SonicTrack],
        library: [DatabaseManager.SonicTrack],
        index: VectorIndex,
        options: Options,
        context: Context = Context()
    ) -> [Result] {
        // Destructured so the ranking body below is unchanged from the
        // fifteen-parameter version — this refactor moves the call shape, not
        // the behaviour.
        let disliked = context.disliked
        let skippedKeys = context.skippedKeys
        let likedKeys = context.likedKeys
        let knownArtists = context.knownArtists
        let tasteVector = context.tasteVector
        let tastePrototypes = context.tastePrototypes.map(VectorIndex.normalized)
        let seedGenres = context.seedGenres
        let genresById = context.genresById
        let seedWeights = context.seedWeights
        let relatedArtists = context.relatedArtists
        let salt = context.salt
        let queryAnchor = context.queryAnchor

        // Anchors: the seed vectors that exist in the index. Cap for cost.
        // (Callers pass seeds heaviest-first, so the cap keeps what matters.)
        let seedIds = seeds.map(\.id)
        var anchors: [[Float]] = []
        anchors.reserveCapacity(min(seedIds.count, maxAnchors))
        for id in seedIds where anchors.count < maxAnchors {
            if let e = index.embedding(forId: id) { anchors.append(e) }
        }
        // A free-text request (CLAP text embedding) can join as an extra anchor —
        // and carries the query alone when there are no track seeds (Generate).
        let queryAnchorNorm = queryAnchor.map(VectorIndex.normalized)
        if let qa = queryAnchorNorm { anchors.append(qa) }
        // Weighted centroid when the caller knows how much each seed matters
        // (Sonic DNA: play-recency weights). Pair vector+weight BEFORE filtering
        // out un-embedded seeds so the weights can't misalign.
        let seedCentroid: [Float]?
        if let seedWeights, seedWeights.count == seeds.count {
            seedCentroid = VectorIndex.weightedCentroid(zip(seeds, seedWeights).compactMap {
                guard let e = index.embedding(forId: $0.0.id) else { return nil }
                return (e, Float(max(0, $0.1)))
            })
        } else {
            seedCentroid = index.centroid(ofIds: seedIds)
        }
        // Query base: seed centroid, request anchor, or their midpoint — the
        // final query is re-normalized after the taste/dislike nudges below.
        let centroidOpt: [Float]?
        switch (seedCentroid, queryAnchorNorm) {
        case let (c?, q?): centroidOpt = zip(c, q).map { ($0 + $1) / 2 }
        case let (c?, nil): centroidOpt = c
        case let (nil, q?): centroidOpt = q
        default: centroidOpt = nil
        }
        guard let centroid = centroidOpt else { return [] }

        // Map content keys → track ids so like/dislike (keyed by matchKey) resolve
        // to the embedding index (keyed by Roon id).
        var idByKey = [String: String](minimumCapacity: index.tracks.count)
        for t in index.tracks where !t.matchKey.isEmpty { idByKey[t.matchKey] = t.id }

        // Query vector = centroid, nudged toward likes + the personal taste
        // vector, and away from dislikes.
        var query = centroid
        if let tv = tasteVector, tv.count == query.count {
            addScaled(&query, tv, tasteVectorBias)
        }
        if !likedKeys.isEmpty {
            let likedIds = likedKeys.compactMap { idByKey[$0] }
            if let likeC = index.centroid(ofIds: likedIds) {
                addScaled(&query, likeC, tasteBias)
            }
        }
        if !disliked.isEmpty {
            let dislikedIds = disliked.compactMap { idByKey[$0] }
            if let disC = index.centroid(ofIds: dislikedIds) {
                addScaled(&query, disC, -dislikePush)
            }
        }
        // Live skip re-steer: tracks skipped THIS session push the query away too,
        // but softer than an explicit thumbs-down — a skip is a weaker "less like
        // this" (you might've just been in the mood to move on). Session-scoped, so
        // it fades when the station restarts.
        if !skippedKeys.isEmpty {
            let skippedIds = skippedKeys.compactMap { idByKey[$0] }
            if let skipC = index.centroid(ofIds: skippedIds) {
                addScaled(&query, skipC, -skipPush)
            }
        }
        query = VectorIndex.normalized(query)

        let excluded = Set(seedIds)
        let hits = index.nearest(to: query, k: options.candidateK, excludingIds: excluded)
        guard !hits.isEmpty else { return [] }

        let adv = options.adventurousness

        // Scalar coherence reference: one feature point standing for the whole
        // seed set (median tempo, prevailing key, mean perceptual energy, tags
        // shared by at least half the seeds). An adventurous dial slackens it —
        // stretching the station is exactly when a tempo/key jump is wanted.
        let seedFeature = scalarCentroid(of: seeds)
        let seedPrep = SonicSimilarity.Prepared(seedFeature)
        let scalarWeight = options.scalarCoherence * (1 - 0.5 * adv)

        // Popularity normalisation over the candidate pool. Deezer `rank` is
        // heavy-tailed (a handful of megahits dwarf everything), so normalise on a
        // LOG scale, bounded to the pool's own range — a station's "popular" is
        // relative to its candidates, not the global chart. Tracks without a
        // popularity value (not yet enriched, or Deezer-unknown) score neutral.
        let popLogs = hits.compactMap { $0.track.popularity }.filter { $0 > 0 }
            .map { log10(Double($0) + 1) }
        let popLo = popLogs.min() ?? 0
        let popSpan = max(1e-6, (popLogs.max() ?? 0) - popLo)
        func popNorm(_ t: DatabaseManager.SonicTrack) -> Double {
            guard let p = t.popularity, p > 0 else { return 0.5 }   // unknown = neutral
            return min(1, max(0, (log10(Double(p) + 1) - popLo) / popSpan))
        }

        // Score each candidate: centroid+anchor relevance, plus familiarity /
        // discovery bonuses gated by the dial, plus a tiny daily jitter.
        struct Scored { let track: DatabaseManager.SonicTrack; let emb: [Float]; let score: Double; let nearestAnchor: Int; let anchorSim: Double }
        var scored: [Scored] = []
        scored.reserveCapacity(hits.count)
        for h in hits {
            let mk = h.track.matchKey
            if options.hardBanDisliked, !mk.isEmpty, disliked.contains(mk) { continue }
            guard let emb = index.embedding(forId: h.track.id) else { continue }

            // Nearest anchor (preserve multimodal seed sets).
            var bestAnchorSim = -1.0
            var bestAnchor = -1
            for (ai, a) in anchors.enumerated() {
                let s = dot(emb, a)
                if s > bestAnchorSim { bestAnchorSim = s; bestAnchor = ai }
            }
            let relCentroid = Double(max(0, h.score))
            let relAnchor = anchors.isEmpty ? relCentroid : max(0, bestAnchorSim)

            // Adaptive quality floor: too far from every seed for THIS library.
            if let floor = options.similarityFloor, relAnchor < floor { continue }
            let relevance = (1 - anchorBlend) * relCentroid + anchorBlend * relAnchor

            let artist = (h.track.artist ?? "").lowercased()
            let isKnown = !artist.isEmpty && knownArtists.contains(artist)
            let distanceNovelty = 1 - relAnchor                 // farther = more novel
            let familiarBonus = (1 - adv) * 0.15 * (isKnown ? 1 : 0)
            let discoveryBonus = adv * (0.18 * (isKnown ? 0 : 1) + 0.12 * distanceNovelty)
            // Collaborative affinity: listeners of the seed artist also play this
            // artist (Deezer fan graph). Scaled by the artist's WEIGHT in the graph
            // (rank + transitive distance), so a close co-listen neighbour pulls
            // harder than a tail one — global evidence complementing sonic closeness.
            let relatedBonus = artist.isEmpty ? 0 : relatedAffinityBonus * (relatedArtists[artist] ?? 0)
            // Global-popularity steer: a low dial leans toward hits, a high dial
            // toward deep cuts. Centred at 0.5 so an average-popularity (or
            // unknown) track adds nothing — the term only tilts the extremes.
            let pn = popNorm(h.track)
            let popularityBonus = popularityBias * ((1 - adv) * pn + adv * (1 - pn) - 0.5)
            let jitter = salt.isEmpty ? 0
                : Double(RoonClient.seed64("\(salt)\u{1f}\(h.track.id)") % 1000) / 1000.0 * 0.04

            // Measured-scalar agreement with the seed set. Centred on 0.5
            // because that is exactly what SonicSimilarity returns when a
            // component has no data on either side — an unanalysed candidate
            // is therefore neither rewarded nor punished, it just abstains.
            let scalarBonus = scalarWeight == 0 ? 0
                : scalarWeight * (SonicSimilarity.similarity(
                    seedPrep, SonicSimilarity.Prepared(SonicSimilarity.Feature(h.track))) - 0.5)
            // Multi-prototype taste-island boost: reward closeness to ANY of the listener's taste pockets.
            var protoBonus = 0.0
            if !tastePrototypes.isEmpty {
                var bestProto = -1.0
                for proto in tastePrototypes where proto.count == emb.count {
                    let s = dot(emb, proto)
                    if s > bestProto { bestProto = s }
                }
                if bestProto > 0 { protoBonus = 0.12 * bestProto }
            }

            let score = relevance + familiarBonus + discoveryBonus + relatedBonus
                + popularityBonus + scalarBonus + protoBonus + jitter
            scored.append(Scored(track: h.track, emb: emb, score: score,
                                  nearestAnchor: bestAnchor, anchorSim: relAnchor))
        }
        guard !scored.isEmpty else { return [] }
        scored.sort { $0.score > $1.score }

        // MMR diversification: λ from the dial — adventurous stations tolerate
        // (indeed want) more spread, cosy ones stay tightly on-theme. At the
        // default dial (0.35) this gives λ≈0.82: relevance-led but with enough
        // spread that a playlist isn't five near-identical tracks in a row.
        let lambda = 1 - 0.5 * adv
        let picked = mmr(scored.map { ($0.track, $0.emb, $0.score) },
                         limit: min(options.poolLimit, scored.count), lambda: lambda)

        // Reason per pick.
        let scoredByID = Dictionary(scored.map { ($0.track.id, $0) }, uniquingKeysWith: { a, _ in a })
        let likedSet = likedKeys
        var results: [Result] = []
        results.reserveCapacity(picked.count)
        for t in picked {
            let s = scoredByID[t.id]
            let reason = reasonFor(track: t, likedKeys: likedSet, idByKey: idByKey,
                                   seeds: seeds, seedGenres: seedGenres, genresById: genresById, adv: adv)
            results.append(Result(track: t, score: s?.score ?? 0, reason: reason))
        }

        if options.sequence {
            let ordered = RadioSequencer.order(results.map(\.track),
                                               preferredStartIds: Set(seedIds), arc: options.arc)
            let reasonByID = Dictionary(results.map { ($0.track.id, $0) }, uniquingKeysWith: { a, _ in a })
            return ordered.compactMap { reasonByID[$0.id] }
        }
        return results
    }

    /// One `SonicSimilarity.Feature` standing for a whole seed set.
    ///
    /// Median (not mean) tempo, because a two-seed station spanning 70 and 170
    /// BPM has a mean of 120 — a tempo neither seed is anywhere near. The key
    /// is the most common non-empty Camelot code, and a tag must appear on a
    /// STRICT majority of the seeds so one seed's quirk can't speak for the
    /// station. (`count / 2` would not do that: integer division makes the
    /// threshold 1 for both two and three seeds, i.e. any tag at all.)
    /// Deterministic: ties break on the sorted key/tag so equal input always
    /// yields the same centroid.
    static func scalarCentroid(of seeds: [DatabaseManager.SonicTrack]) -> SonicSimilarity.Feature {
        guard !seeds.isEmpty else {
            return SonicSimilarity.Feature(bpm: nil, camelot: "", energy: nil, tags: [])
        }
        let bpms = seeds.compactMap { $0.bpm }.filter { $0 > 0 }.sorted()
        let bpm = bpms.isEmpty ? nil : bpms[bpms.count / 2]

        var keyCount: [String: Int] = [:]
        for s in seeds where !s.camelot.isEmpty { keyCount[s.camelot, default: 0] += 1 }
        let camelot = keyCount.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.first?.key ?? ""

        let energies = seeds.compactMap { $0.energySignal }
        let energy = energies.isEmpty ? nil : energies.reduce(0, +) / Double(energies.count)

        var tagCount: [String: Int] = [:]
        for s in seeds { for t in s.scorableTags { tagCount[t, default: 0] += 1 } }
        let tags = tagCount.filter { $0.value > seeds.count / 2 }.keys.sorted()

        return SonicSimilarity.Feature(bpm: bpm, camelot: camelot, energy: energy, tags: tags)
    }

    // MARK: - Reason inference

    private static func reasonFor(
        track t: DatabaseManager.SonicTrack, likedKeys: Set<String>, idByKey: [String: String],
        seeds: [DatabaseManager.SonicTrack], seedGenres: Set<String>,
        genresById: [String: Set<String>], adv: Double
    ) -> Reason {
        // The track is itself one the user thumbed up.
        if !t.matchKey.isEmpty, likedKeys.contains(t.matchKey) {
            return Reason(kind: .favorite, detail: t.artist ?? "")
        }
        // Shares the station genre?
        if !seedGenres.isEmpty, let g = genresById[t.id]?.first(where: { seedGenres.contains($0) }) {
            return Reason(kind: .genre, detail: g)
        }
        // Deliberate stretch on an adventurous dial?
        if adv >= 0.6 { return Reason(kind: .discovery, detail: t.artist ?? "") }
        // Default: sounds like the closest seed.
        let nearest = seeds.first?.artist ?? ""
        return Reason(kind: .similar, detail: nearest)
    }

    // MARK: - MMR

    /// Maximal Marginal Relevance: greedily pick the candidate maximising
    /// `λ·relevance − (1−λ)·maxCosineToAlreadyPicked`, killing near-duplicate
    /// clusters. Operates on (track, normalized-embedding, relevance).
    ///
    /// LMS-style constraint layer on top of plain MMR:
    ///  - **Hard**: a candidate whose max cosine to the picked set exceeds
    ///    `SonicSelection.nearDuplicateSim` is the *same recording* (album +
    ///    compilation + remaster copies) and is dropped outright — with a high
    ///    λ the soft penalty alone lets a high-relevance duplicate through.
    ///  - **Soft**: picks sharing the album (0.15) or artist (0.08, escalating
    ///    up to 3×) with the picked set are penalized, so one strong album
    ///    can't monopolize a station even when its tracks are sonically spread.
    static func mmr(_ items: [(DatabaseManager.SonicTrack, [Float], Double)],
                    limit: Int, lambda: Double) -> [DatabaseManager.SonicTrack] {
        guard !items.isEmpty else { return [] }
        guard items.count > limit else { return items.map { $0.0 } }

        // Normalise relevance to 0…1 so it's comparable to the cosine penalty.
        let rels = items.map { $0.2 }
        let lo = rels.min() ?? 0, hi = rels.max() ?? 1
        let span = max(1e-6, hi - lo)
        let normRel = rels.map { ($0 - lo) / span }

        let artistKeys = items.map { ($0.0.artist ?? "").lowercased() }
        let albumKeys = items.map { t -> String in
            let album = (t.0.album ?? "").lowercased()
            guard !album.isEmpty else { return "" }
            return "\(album)|\((t.0.artist ?? "").lowercased())"
        }
        var pickedArtistCount: [String: Int] = [:]
        var pickedAlbumCount: [String: Int] = [:]

        var remaining = Array(items.indices)
        var pickedIdx: [Int] = []
        func markPicked(_ i: Int) {
            pickedIdx.append(i)
            remaining.removeAll { $0 == i }
            if !artistKeys[i].isEmpty { pickedArtistCount[artistKeys[i], default: 0] += 1 }
            if !albumKeys[i].isEmpty { pickedAlbumCount[albumKeys[i], default: 0] += 1 }
        }
        // Seed with the most relevant.
        if let first = remaining.max(by: { normRel[$0] < normRel[$1] }) {
            markPicked(first)
        }
        // Track the running max similarity of each remaining item to the picked
        // set; anything past the near-duplicate bar is rejected permanently.
        let nearDup = Double(SonicSelection.nearDuplicateSim)
        var maxSimToPicked = [Double](repeating: -1, count: items.count)
        func refreshAgainst(_ p: Int) {
            for i in remaining {
                let s = Double(dot(items[i].1, items[p].1))
                if s > maxSimToPicked[i] { maxSimToPicked[i] = s }
            }
            remaining.removeAll { maxSimToPicked[$0] > nearDup }
        }
        if let p = pickedIdx.first { refreshAgainst(p) }

        while pickedIdx.count < limit, !remaining.isEmpty {
            var bestIdx = remaining[0]
            var bestMMR = -Double.infinity
            for i in remaining {
                let sameArtist = artistKeys[i].isEmpty ? 0 : min(3, pickedArtistCount[artistKeys[i]] ?? 0)
                let sameAlbum = albumKeys[i].isEmpty ? 0 : min(2, pickedAlbumCount[albumKeys[i]] ?? 0)
                let mmr = lambda * normRel[i]
                    - (1 - lambda) * max(0, maxSimToPicked[i])
                    - sameArtistPenalty * Double(sameArtist)
                    - sameAlbumPenalty * Double(sameAlbum)
                if mmr > bestMMR { bestMMR = mmr; bestIdx = i }
            }
            markPicked(bestIdx)
            refreshAgainst(bestIdx)
        }
        return pickedIdx.map { items[$0].0 }
    }

    // MARK: - Tunables + vector helpers

    private static let maxAnchors = 24
    private static let anchorBlend = 0.5     // centroid ↔ nearest-anchor mix
    private static let tasteBias: Float = 0.30        // pull toward liked centroid
    private static let tasteVectorBias: Float = 0.35  // pull toward the recency-weighted taste vector
    private static let dislikePush: Float = 0.40      // push away from disliked centroid
    private static let skipPush: Float = 0.20         // softer push away from session-skipped tracks
    private static let popularityBias = 0.12          // max ± tilt from the hits↔deep-cuts steer
    static let relatedAffinityBonus = 0.06            // flat nudge for Deezer fan-graph artists
    static let sameArtistPenalty = 0.08   // soft penalty per already-picked track by this artist (cap 3)
    static let sameAlbumPenalty = 0.15    // soft penalty per already-picked track from this album (cap 2)

    private static func dot(_ a: [Float], _ b: [Float]) -> Double {
        var d: Float = 0
        vDSP_dotpr(a, 1, b, 1, &d, vDSP_Length(min(a.count, b.count)))
        return Double(d)
    }

    /// query += scale · v (v need not be normalized; query renormalized by caller).
    private static func addScaled(_ query: inout [Float], _ v: [Float], _ scale: Float) {
        let n = min(query.count, v.count)
        var i = 0
        while i < n { query[i] += scale * v[i]; i += 1 }
    }
}
