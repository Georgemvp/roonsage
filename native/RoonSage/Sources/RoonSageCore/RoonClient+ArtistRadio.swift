import AudioAnalysis
#if canImport(Accelerate)
import Accelerate
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(os)
import os
#endif
// MARK: - AI Artist Radios → Qobuz
//
// Builds ~6 artist-seeded stations (the same seeds as `dailyRadios()`), caps
// each to a 20–30 track playlist, gives every station an AI-generated Dutch
// title + description, and mirrors them to Qobuz as STABLE playlists that a
// refresh updates in place (find-or-create + replace) instead of duplicating.
//
// ## Stable identity (the one chosen key)
// The Qobuz **exact playlist name** — `"RoonSage · <AI-title>"` — is the find
// key. To keep that name stable across refreshes (the AI title is generated
// from the *current* selection, which changes every 3h) we generate the title
// ONCE per radio and cache it in UserDefaults keyed by the radio id
// (`artist:<lower>`). Every later refresh reuses the cached title, so the name —
// and therefore the playlist Qobuz resolves it to — stays put. The radio id is
// the anchor; the cached title is its stable human face. We also persist the
// resolved Qobuz playlist id for display/diagnostics.

extension RoonClient {

    // MARK: Tuning
    nonisolated static let artistRadioCount       = 6
    nonisolated static let artistRadioMinTracks   = 20
    nonisolated static let artistRadioMaxTracks   = 30
    /// Variety cap for non-seed artists (keeps the playlist from leaning on one
    /// neighbour).
    nonisolated static let artistRadioMaxPerArtist = 3
    /// Cap on the seed artist's own tracks — anchors the playlist without turning
    /// it into a single-artist mix; the rest are nearest sonic neighbours. Kept to
    /// ~20-25% of a 20–30 track playlist so the station is a *radio* (the seed plus
    /// discoveries) rather than a seed-artist greatest-hits.
    nonisolated static let artistRadioSeedCap = 6
    /// How many of the 6 seeds are fixed top-played artists (familiar anchor).
    /// The remainder are chosen by max-spread over artist centroids.
    nonisolated static let artistRadioTopCount    = 2
    /// k-NN candidate pool per playlist — larger → more daily variety.
    nonisolated static let artistRadioPoolLimit   = 500
    /// Re-sync cadence on the always-on server build.
    nonisolated static let artistRadioRefreshInterval: UInt64 = 3 * 60 * 60 * 1_000_000_000
    /// Radio rotation granularity in hours — kept equal to
    /// `artistRadioRefreshInterval` so every successful auto-sync actually lands a
    /// fresh `rotationStamp()` bucket instead of re-shuffling nothing. See
    /// `RoonClient.rotationStamp()`.
    nonisolated static let radioRotationHours = 3

    // MARK: Model

    /// One AI artist radio prepared for (or already mirrored to) Qobuz.
    public struct SonicRadioPlaylist: Codable, Sendable, Identifiable {
        public let id: String          // == SonicRadio.id ("artist:<lower>") — the stable anchor
        public let artist: String      // seed artist (display name)
        public let title: String       // AI playlist title (cached, stable)
        public let description: String // AI playlist description (1–2 sentences, NL)
        public let imageKey: String?   // artwork from a representative track
        public let tracks: [TrackRecord]
        public var qobuzPlaylistID: String?   // set once mirrored / known

        /// The stable Qobuz playlist name derived from the AI title.
        public var qobuzName: String { RoonClient.qobuzPlaylistName(for: title) }
    }

    /// Shared namespace prefix for our Qobuz playlists — also the marker orphan
    /// reconciliation uses to recognise (and prune) stale radio playlists.
    nonisolated static let qobuzNamePrefix = "RoonSage · "
    public nonisolated static func qobuzPlaylistName(for title: String) -> String { "\(qobuzNamePrefix)\(title)" }

    // MARK: Stable seed set
    //
    // The 6 seed artists are chosen ONCE and persisted, so every refresh updates
    // the SAME 6 Qobuz playlists. Earlier the seed set was recomputed each build
    // (max-spread over a pool that shifts as the library is analyzed, plus a daily
    // tie-break shuffle), so a refresh could pick different artists → new radio
    // ids → new playlist names → a fresh Qobuz playlist each time, orphaning the
    // old one. That piled up duplicates. Persisting the seeds anchors identity;
    // a seed is only replaced when it stops qualifying (too few analyzed tracks).
    private static let seedKeysKey = "artistradio.seeds.v1"
    static func loadSeedKeys() -> [String] { UserDefaults.standard.stringArray(forKey: seedKeysKey) ?? [] }
    static func saveSeedKeys(_ keys: [String]) { UserDefaults.standard.set(keys, forKey: seedKeysKey) }

    // MARK: Build

    /// Build the ~6 AI artist radios and mirror them to Qobuz.
    ///
    /// Seed strategy: `artistRadioTopCount` (= 2) fixed seeds from the most-played
    /// artists (familiar anchors), then `artistRadioCount - 2` seeds chosen by
    /// max-spread over artist centroids in embedding space — so the 6 playlists
    /// cover maximally different sonic regions instead of all clustering around the
    /// same favourite artists.
    ///
    /// Pool per playlist: `artistRadioPoolLimit` (= 500) k-NN neighbours, daily-
    /// shuffled so the 30 selected tracks rotate every day within that wide pool.
    /// Back-compat wrapper: the artist category (the original behaviour).
    public func buildArtistRadioPlaylists() async -> [SonicRadioPlaylist] {
        await buildRadioPlaylists(category: .artist)
    }

    /// Build the ~6 AI radios for `category` and prepare them for Qobuz. Artist
    /// radios use the stable-seed + max-spread selection; the other categories take
    /// their seeds from `radioBuckets(_:)`. The per-radio playlist build (candidate
    /// pool → cap → AI title) is shared across all categories.
    ///
    /// `restrictKeys` (non-artist only) limits + orders the buckets to those bucket
    /// keys — used by the daypart-aware auto-sync to mirror only a small, time-of-
    /// day-appropriate slice to Qobuz (e.g. a calm set of activities in the morning).
    /// The in-app daily radios and the manual sync pass nil → all buckets.
    public func buildRadioPlaylists(category: RadioCategory, restrictKeys: [String]? = nil) async -> [SonicRadioPlaylist] {
        // Client apps (iOS / macOS thin client) fetch the server's already-synced
        // set so they always show the same playlists as Qobuz.
        if isRemote, let base = remoteBaseURL {
            return await fetchRadiosFromServer(base: base, categoryParam: category.rawValue)
        }
        guard let db = database else {
            Log.warning("Radio's (\(category.rawValue)): geen database beschikbaar — overgeslagen", category: .roon)
            return []
        }
        let lib = await radioLibrary()
        guard !lib.isEmpty else {
            Log.warning("Radio's (\(category.rawValue)): 0 geanalyseerde tracks. Sync eerst de features.", category: .roon)
            return []
        }
        let disliked = radioDislikedMatchKeys
        let liked = likedMatchKeys
        let known = await knownArtistKeys(lib: lib)
        let adv = radioAdventurousness
        let hardBan = radioHardBanDisliked
        let index = await activeIndex(db)
        let taste = await personalTasteVector(lib: lib, index: index)
        let genres = (try? await db.genresByTrackID()) ?? [:]
        // Decade gates key on file-tag years; only fetched when needed.
        let years = category == .decade ? ((try? await db.yearByMatchKey()) ?? [:]) : [:]
        let byId = Dictionary(lib.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let stamp = Self.rotationStamp()
        // Library-wide attribute distribution: calibrates the profile descriptors
        // (and thus the AI titles) to THIS library instead of absolute scores.
        let calibration = await Task.detached { TitleGrounding.Calibration.compute(library: lib) }.value

        // Seed radios: artist keeps its stable-seed logic; the others come from the
        // category buckets (whose ids we persist for orphan-safe reconciliation).
        let radios: [SonicRadio]
        if category == .artist {
            radios = await artistSeedRadios(db: db, lib: lib, index: index, disliked: disliked, stamp: stamp)
        } else {
            var buckets = await radioBuckets(category)
            // Daypart filter: keep only the requested bucket keys, in that order.
            // Fall back to the default set if none of them currently qualify.
            if let restrictKeys, !restrictKeys.isEmpty {
                let picked = restrictKeys.compactMap { k in
                    buckets.first { $0.id == "\(category.idPrefix)\(k)" }
                }
                if !picked.isEmpty { buckets = picked }
            }
            let chosen = Array(buckets.prefix(Self.artistRadioCount))
            Self.saveRadioIDs(chosen.map(\.id), category: category)
            radios = chosen.map {
                SonicRadio(id: $0.id, artist: $0.label, imageKey: $0.imageKey,
                           trackCount: $0.trackCount, seedIds: $0.seedIds)
            }
        }
        guard !radios.isEmpty else {
            Log.warning("Radio's (\(category.rawValue)): geen seeds gevonden.", category: .roon)
            return []
        }

        // If any radio may need a generated title — missing, a cached fallback, or
        // titled before the profile-signature mechanism (no stored signature) —
        // warm the (Ollama) model once up front so the first title call below
        // doesn't eat a cold-start timeout and freeze on the fallback. No-op for
        // cloud providers / when all cached and signed.
        // A fixed-title category never calls the model, so it must not pay the warm-up.
        let needsTitle = Self.fixedMeta(category: category) == nil && radios.contains { r in
            let t = UserDefaults.standard.string(forKey: Self.titleKey(r.id))
            return (t?.isEmpty ?? true)
                || t == Self.fallbackMeta(category: category, label: r.artist).title
                || UserDefaults.standard.string(forKey: Self.titleSigKey(r.id)) == nil
        }
        if needsTitle { await LLMClient.shared.warmUp(config: LLMConfigStore.load()) }

        // Phase 1 — build each station's final tracklist + sonic profile, and read
        // its title-cache freshness. (No LLM yet: titles are generated as a batch
        // below so the model can make them mutually distinct.)
        struct Prepared {
            let radio: SonicRadio
            let tracks: [TrackRecord]
            let sonics: [DatabaseManager.SonicTrack]
            let profile: String
            let plan: TitlePlan
        }
        var prepared: [Prepared] = []
        for radio in radios {
            let seedIds = radio.seedIds
            let key = radio.id
            // Feature fusion: bucket radios gate their candidates on the measured
            // constraint that defines the bucket (nil for artist/sonic). Activity
            // gates read the library energy calibration (percentile-based).
            let gate = Self.bucketGate(radioID: key, genres: genres, years: years, calibration: calibration)
            // Collaborative signal: the seed artist's global fan graph (cached).
            let related = category == .artist ? await relatedArtistWeights(for: radio.artist) : [:]
            let pool = await Task.detached {
                Self.buildPlaylistCandidates(
                    seedIds: seedIds, lib: lib, index: index,
                    genres: genres, disliked: disliked,
                    daySeed: "\(stamp)|\(key)", limit: Self.artistRadioPoolLimit,
                    likedKeys: liked, knownArtists: known, adventurousness: adv, hardBan: hardBan,
                    tasteVector: taste, relatedArtists: related, gate: gate)
            }.value
            guard !pool.isEmpty else { continue }

            // For non-artist categories there's no single "seed artist" to anchor —
            // cap every artist equally so the station spreads across the bucket.
            let capped = Self.capForPlaylist(
                pool, seedArtist: category == .artist ? radio.artist : "",
                minTracks: Self.artistRadioMinTracks,
                maxTracks: Self.artistRadioMaxTracks,
                maxPerArtist: Self.artistRadioMaxPerArtist,
                seedCap: category == .artist ? Self.artistRadioSeedCap : Self.artistRadioMaxPerArtist)
            guard capped.count >= 2 else { continue }

            // Flow-sequence the final 20–30 into an arc so the Qobuz playlist plays
            // like a designed set, not a relevance dump. `.peak` rises to a mid-set
            // high then eases. For an ARTIST station we open on the seed artist's
            // most energetic track so the playlist's identity is clear from track one.
            let tracks: [TrackRecord]
            if index != nil {
                let sts = capped.compactMap { byId[$0.id] }
                if sts.count == capped.count {
                    let preferredStart: Set<String> = category == .artist
                        ? Set(sts.filter { ($0.artist ?? "").lowercased() == radio.artist.lowercased() }.map(\.id))
                        : []
                    tracks = RadioSequencer.order(sts, preferredStartIds: preferredStart, arc: .peak).map {
                        TrackRecord(id: $0.id, title: $0.title, artist: $0.artist, album: $0.album,
                                       imageKey: $0.imageKey)
                    }
                } else { tracks = capped }
            } else { tracks = capped }

            let sonics = tracks.compactMap { byId[$0.id] }
            let profile = Self.sonicProfileSummary(sonics, includeAttributes: radioAttributesEnabled,
                                                   calibration: calibration)
            let plan = titlePlan(for: radio, category: category, sample: tracks, sonics: sonics)
            prepared.append(Prepared(radio: radio, tracks: tracks, sonics: sonics, profile: profile, plan: plan))
        }

        // Phase 2 — one batch LLM call for the stations whose title/description
        // isn't still-fresh, so the model makes them mutually distinct.
        let stale = prepared.filter { !$0.plan.fullyFresh }
        let requests = stale.map { p in
            TitleRequest(id: p.radio.id, category: category, label: p.radio.artist,
                         profile: p.profile, sample: p.tracks,
                         stats: p.sonics.isEmpty ? nil : TitleGrounding.SelectionStats.compute(p.sonics))
        }
        let generated = await Self.generateAIMetaBatch(requests, calibration: calibration)

        // Phase 3 — assemble, caching each newly generated (title, description) with
        // its own signatures (title kept when it was still fresh; only the desc changed).
        var out: [SonicRadioPlaylist] = []
        for p in prepared {
            let meta = resolveTitle(plan: p.plan, generated: generated[p.radio.id])
            out.append(SonicRadioPlaylist(
                id: p.radio.id, artist: p.radio.artist, title: meta.title, description: meta.description,
                imageKey: p.radio.imageKey, tracks: p.tracks,
                qobuzPlaylistID: UserDefaults.standard.string(forKey: Self.qobuzIDKey(p.radio.id))))
        }
        Log.info("Radio's (\(category.rawValue)) gebouwd: \(out.count) playlists (van \(radios.count) seeds, \(lib.count) geanalyseerde tracks; \(requests.count) titels ge(her)genereerd)", category: .roon)
        return out
    }

    /// The stable artist seed radios (top-played anchors + max-spread discovery),
    /// persisting the chosen seed keys so every refresh updates the same playlists.
    /// (Internal, not file-private, so the radio-sync settings can enumerate them.)
    func artistSeedRadios(
        db: DatabaseManager, lib: [DatabaseManager.SonicTrack],
        index: VectorIndex?, disliked: Set<String>, stamp: String
    ) async -> [SonicRadio] {
        // Top artists by listening history (server reads local DB; client fetches /history).
        let topArtistKeys: [String]
        if isRemote {
            let snap = await tasteProfile(topLimit: 100, recentLimit: 1)
            topArtistKeys = (snap?.topArtists ?? []).map { $0.artist.lowercased() }
        } else {
            topArtistKeys = ((try? await db.topArtistsListened(limit: 100)) ?? []).map { $0.artist.lowercased() }
        }

        // Group analyzed tracks by lowercased artist.
        let byArtist = lib.reduce(into: [String: [DatabaseManager.SonicTrack]]()) { dict, t in
            guard let a = t.artist, !a.isEmpty else { return }
            dict[a.lowercased(), default: []].append(t)
        }

        // Reuse the PERSISTED seeds so identity is stable across refreshes; only
        // refill slots whose seed no longer qualifies. First run (no persisted
        // seeds) uses the original 2 top-played + 4 max-spread discovery pick.
        func qualifies(_ key: String) -> Bool { (byArtist[key]?.count ?? 0) >= Self.radioMinTracks }
        let kept = Self.loadSeedKeys().filter(qualifies)
        let seedKeys: [String]
        if kept.count >= Self.artistRadioCount {
            seedKeys = Array(kept.prefix(Self.artistRadioCount))
        } else {
            let pinned      = kept.isEmpty ? topArtistKeys : kept
            let pinnedCount = kept.isEmpty ? Self.artistRadioTopCount : kept.count
            seedKeys = await Task.detached {
                Self.maxSpreadArtistKeys(
                    byArtist: byArtist, index: index,
                    topArtistKeys: pinned, daySeed: stamp,
                    count: Self.artistRadioCount, topCount: pinnedCount)
            }.value
        }
        guard !seedKeys.isEmpty else { return [] }
        Self.saveSeedKeys(seedKeys)

        // Explicitly-selected artist radios that AREN'T among the 6 auto-seeds must
        // still be built — otherwise ticking "artist:kathleenbattle" in the sync
        // settings silently never mirrors it (the "18/21" gap). Union them in
        // (qualifying only); they don't displace or get persisted as auto-seeds.
        var allKeys = seedKeys
        if let selection = radioSyncSelection {
            let selectedArtistKeys = selection
                .filter { $0.hasPrefix("artist:") }
                .map { String($0.dropFirst("artist:".count)) }
                .filter { qualifies($0) && !allKeys.contains($0) }
            allKeys.append(contentsOf: selectedArtistKeys)
        }

        return allKeys.compactMap { key in
            guard let tracks = byArtist[key], !tracks.isEmpty else { return nil }
            let display = tracks.first(where: { !($0.artist?.isEmpty ?? true) })?.artist ?? key
            let img = tracks.first(where: { $0.imageKey?.isEmpty == false })?.imageKey
            let seeds = tracks.filter { !disliked.contains($0.matchKey) }.prefix(Self.radioMaxSeeds)
            guard seeds.count >= Self.radioMinTracks else { return nil }
            return SonicRadio(id: "artist:\(key)", artist: display, imageKey: img,
                              trackCount: seeds.count, seedIds: seeds.map(\.id))
        }
    }

    // MARK: Max-spread seed selection

    /// Chooses `count` seed artist keys for the Qobuz playlists.
    ///
    /// The first `topCount` keys are the most-played qualifying artists (familiar
    /// anchors). The remaining `count − topCount` are picked by farthest-first
    /// max-spread over artist centroids in the CLAP embedding space, ensuring
    /// the 6 playlists cover maximally different sonic regions.
    ///
    /// `daySeed` breaks centroid-distance ties differently each day so the
    /// discovery selection shifts gradually, without the spread collapsing.
    nonisolated static func maxSpreadArtistKeys(
        byArtist: [String: [DatabaseManager.SonicTrack]],
        index: VectorIndex?,
        topArtistKeys: [String],
        daySeed: String,
        count: Int,
        topCount: Int
    ) -> [String] {
        let qualifying = byArtist.filter { $0.value.count >= radioMinTracks }
        guard !qualifying.isEmpty else { return [] }

        let fixedKeys = topArtistKeys.filter { qualifying[$0] != nil }.prefix(topCount).map { $0 }
        let fixedSet  = Set(fixedKeys)

        guard let idx = index else {
            // No embedding index — fall back to top-played order.
            return Array(topArtistKeys.filter { qualifying[$0] != nil }.prefix(count))
        }

        // Compute L2-normalized centroid per qualifying artist.
        struct ArtistCentroid {
            let key: String
            let centroid: [Float]
        }
        var allCentroids: [ArtistCentroid] = []
        allCentroids.reserveCapacity(qualifying.count)
        for (key, tracks) in qualifying {
            if let c = idx.centroid(ofIds: tracks.map(\.id)) {
                allCentroids.append(ArtistCentroid(key: key, centroid: c))
            }
        }

        // Fixed seeds are the already-selected centroids.
        var selected = allCentroids.filter { fixedSet.contains($0.key) }
        // Remaining candidates: daily-shuffled so ties break differently each day.
        var candidates = dailyShuffled(
            allCentroids.filter { !fixedSet.contains($0.key) },
            seed: daySeed)

        // Farthest-first: add the candidate whose centroid is maximally far from
        // every already-selected centroid (cosine distance = 1 − dot product).
        var picks: [String] = fixedKeys
        let dim = allCentroids.first?.centroid.count ?? 0

        for _ in 0..<(count - fixedKeys.count) {
            guard !candidates.isEmpty else { break }

            if selected.isEmpty || dim == 0 {
                picks.append(candidates.removeFirst().key)
                continue
            }
            var bestIdx = 0
            var bestMinDist: Float = -Float.infinity
            for (i, cand) in candidates.enumerated() {
                var minDist = Float.infinity
                for sel in selected {
                    var d: Float = 0
                    vDSP_dotpr(cand.centroid, 1, sel.centroid, 1, &d,
                               vDSP_Length(min(cand.centroid.count, sel.centroid.count)))
                    let dist = 1 - d   // cosine distance (higher = more different)
                    if dist < minDist { minDist = dist }
                }
                if minDist > bestMinDist { bestMinDist = minDist; bestIdx = i }
            }
            let next = candidates.remove(at: bestIdx)
            picks.append(next.key)
            selected.append(next)
        }
        return picks
    }

    /// Cap the (similarity-ordered) candidate pool to a playlist of
    /// `minTracks…maxTracks`, limiting non-seed artists to `maxPerArtist` and the
    /// seed artist to `seedCap` (so it's a radio, not a single-artist mix). If the
    /// cap leaves us short of `minTracks`, top up from what was skipped.
    nonisolated static func capForPlaylist(
        _ pool: [TrackRecord], seedArtist: String,
        minTracks: Int, maxTracks: Int, maxPerArtist: Int, seedCap: Int = .max
    ) -> [TrackRecord] {
        let seedKey = seedArtist.lowercased()
        func cap(for artist: String) -> Int { artist == seedKey ? seedCap : maxPerArtist }

        // Group the (relevance-ordered) pool by artist, preserving within-artist
        // order and each artist's first-appearance position. The pool arrives
        // MMR-diversified; iterating it straight through and capping per-artist
        // would re-cluster it (two A tracks, then a B), undoing that work. So we
        // round-robin across artists instead — one track from each before any
        // artist's second — which both honours the cap and keeps the selection
        // spread. The set is flow-sequenced afterwards, so only WHICH tracks are
        // chosen matters here, not their order.
        var groups: [String: [TrackRecord]] = [:]
        var artistOrder: [String] = []
        for t in pool {
            let a = (t.artist ?? "").lowercased()
            if groups[a] == nil { groups[a] = []; artistOrder.append(a) }
            groups[a]?.append(t)
        }

        var cursor: [String: Int] = [:]
        var perArtist: [String: Int] = [:]
        var seenTitles = Set<String>()   // collapse "song", "song (Remix)", "song (feat…)"
        var pickedIds = Set<String>()
        var picked: [TrackRecord] = []

        roundRobin: while picked.count < maxTracks {
            var progressed = false
            for a in artistOrder {
                if picked.count >= maxTracks { break roundRobin }
                guard perArtist[a, default: 0] < cap(for: a) else { continue }
                guard let tracks = groups[a] else { continue }
                // Take this artist's next track that isn't a near-duplicate version.
                var i = cursor[a, default: 0]
                while i < tracks.count {
                    let t = tracks[i]; i += 1
                    let titleKey = "\(a)|\(titleDedupKey(t.title))"
                    if seenTitles.contains(titleKey) { continue }   // dup version → skip
                    perArtist[a, default: 0] += 1
                    seenTitles.insert(titleKey)
                    pickedIds.insert(t.id)
                    picked.append(t)
                    progressed = true
                    break
                }
                cursor[a] = i
            }
            if !progressed { break }   // a full sweep added nothing → exhausted
        }

        // Top up to minTracks from what the per-artist caps left behind, in
        // relevance (pool) order, still collapsing duplicate versions.
        if picked.count < minTracks {
            for t in pool {
                if picked.count >= min(minTracks, maxTracks) { break }
                if pickedIds.contains(t.id) { continue }
                let titleKey = "\((t.artist ?? "").lowercased())|\(titleDedupKey(t.title))"
                if seenTitles.insert(titleKey).inserted {
                    pickedIds.insert(t.id)
                    picked.append(t)
                }
            }
        }
        return picked
    }

    /// Normalised title for dedup: lowercased, with bracketed/parenthesised
    /// qualifiers ("(feat…)", "(… Remix)", "[Album Version]") stripped, so the
    /// same song in several editions collapses to one entry.
    nonisolated static func titleDedupKey(_ title: String) -> String {
        var s = title.lowercased()
        s = s.replacingOccurrences(of: #"[\(\[\{].*?[\)\]\}]"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// Candidate list for a coherent artist PLAYLIST. The seed artist's own
    /// tracks lead; then the k-NN sonic neighbours follow (genre-layered: in-genre
    /// first, off-genre after). A `daySeed` shuffles the neighbours portion so the
    /// 20–30 tracks picked by `capForPlaylist` rotate daily while staying within
    /// the same ~200-track sonically-close pool. Pass `""` for a stable (test)
    /// order.
    nonisolated static func buildPlaylistCandidates(
        seedIds: [String], lib: [DatabaseManager.SonicTrack], index: VectorIndex?,
        genres: [String: Set<String>] = [:], disliked: Set<String> = [],
        daySeed: String = "", limit: Int = 500,
        likedKeys: Set<String> = [], knownArtists: Set<String> = [],
        adventurousness: Double = defaultAdventurousness, hardBan: Bool = false,
        tasteVector: [Float]? = nil,
        relatedArtists: [String: Double] = [:],
        gate: (@Sendable (DatabaseManager.SonicTrack) -> Bool)? = nil
    ) -> [TrackRecord] {
        let seedSet = Set(seedIds)
        // Don't seed on a disliked track.
        let own = lib.filter { seedSet.contains($0.id) && !disliked.contains($0.matchKey) }
        guard !own.isEmpty else { return [] }
        let salt = daySeed.isEmpty ? "playlist" : daySeed

        // Smart path (embeddings present): RadioEngine relevance + dial + MMR. The
        // daily salt rotates the selection, so no extra shuffle. The genre layering
        // below and `capForPlaylist` then shape it into a 20–30 track playlist;
        // `buildRadioPlaylists` flow-sequences the final set. Rule-based fallback
        // keeps the original nearest + daily-shuffle behaviour.
        let useEmb = index != nil && own.contains { index!.embedding(forId: $0.id) != nil }
        var neighbours: [DatabaseManager.SonicTrack]
        if useEmb, let index {
            let opts = RadioEngine.Options(
                adventurousness: adventurousness, poolLimit: limit,
                hardBanDisliked: hardBan, sequence: false)
            let ranked = RadioEngine.rank(
                seeds: own, library: lib, index: index, options: opts,
                context: .init(disliked: disliked, likedKeys: likedKeys, knownArtists: knownArtists,
                               tasteVector: tasteVector, relatedArtists: relatedArtists, salt: salt))
            neighbours = applyFeedbackWeighting(
                ranked.map(\.track), disliked: disliked, salt: salt, matchKey: { $0.matchKey })
        } else {
            // Disliked tracks aren't banned — down-sample them (much less often).
            neighbours = applyFeedbackWeighting(
                SonicEngine.nearest(toSeeds: own, in: lib, limit: limit, index: index).map(\.track),
                disliked: disliked, salt: salt, matchKey: { $0.matchKey })
            // Daily variety: shuffle the neighbour pool so different (but equally
            // sonically close) tracks surface each day. The seed artist's own tracks
            // are kept at the front and are unaffected.
            if !daySeed.isEmpty { neighbours = dailyShuffled(neighbours, seed: daySeed) }
        }

        // Feature fusion: keep the pool true to the bucket's defining measured
        // constraint (activity energy/tempo, mood, genre, decade). Relaxes ONLY
        // when the matching pool can't fill a *minimum* playlist — the earlier
        // `maxTracks * 2` target admitted dozens of non-matching tracks even
        // when enough matching ones existed, and the round-robin artist spread
        // in `capForPlaylist` then pulled them into the playlist (a "relaxed"
        // mood station is a diluted one).
        if let gate {
            neighbours = gatedWithRelaxation(neighbours, gate: gate,
                                             minKeep: artistRadioMinTracks)
        }

        var seedGenres = Set<String>()
        for id in seedIds { if let g = genres[id] { seedGenres.formUnion(g) } }
        // Drop "umbrella" genres that sit on a large share of the library (e.g.
        // Roon's "Pop/Rock"): they match almost everything, so anchoring on them
        // is no better than no filter. Only discriminating genres remain.
        if !genres.isEmpty {
            let total = max(1, genres.count)
            var freq: [String: Int] = [:]
            for gs in genres.values { for g in gs { freq[g, default: 0] += 1 } }
            seedGenres = seedGenres.filter { Double(freq[$0] ?? 0) / Double(total) <= 0.35 }
        }

        let ordered: [DatabaseManager.SonicTrack]
        if seedGenres.isEmpty {
            ordered = own + neighbours          // no genre data → pure nearest
        } else {
            func sharesGenre(_ t: DatabaseManager.SonicTrack) -> Bool {
                genres[t.id].map { !$0.isDisjoint(with: seedGenres) } ?? false
            }
            // In-genre neighbours lead; off-genre fill remaining slots. Both
            // halves are already day-shuffled so they rotate within their tier.
            ordered = own + neighbours.filter(sharesGenre) + neighbours.filter { !sharesGenre($0) }
        }

        // Dedup by CONTENT, not Roon id — the same song can have several library
        // rows (different albums) with one match_key.
        var seen = Set<String>()
        var deduped: [DatabaseManager.SonicTrack] = []
        for t in ordered {
            let key = t.matchKey.isEmpty ? t.id : t.matchKey
            if seen.insert(key).inserted { deduped.append(t) }
        }
        return deduped.map { TrackRecord(id: $0.id, title: $0.title, artist: $0.artist, album: $0.album,
                                       imageKey: $0.imageKey) }
    }

    // MARK: AI title + description

    // `v3`: titles cached under `v2` were generated from a profile whose tags
    // (LLM-guessed "driving/peak-time" on 40-60% of the library) and raw-cosine
    // moods ("danceable" on opera) were near-identical for every station — the
    // measured cause of "Classieke Party"-grade names. The profile now leads
    // with real genres, calibrated moods, confidence-gated tempo, key mode and
    // period; bumping the keys regenerates every cached title/desc under it.
    // (`v2` bump history: prompt steered toward the sonic profile.)
    private static func titleKey(_ id: String) -> String  { "artistradio.title.v3.\(id)" }
    private static func descKey(_ id: String) -> String   { "artistradio.desc.v3.\(id)" }
    private static func descSigKey(_ id: String) -> String { "artistradio.descsig.v3.\(id)" }
    /// The sonic-profile signature the cached TITLE was generated for. When the
    /// station's measured character drifts past this band-fingerprint, the title
    /// is regenerated (and the Qobuz playlist renamed IN PLACE via its stored id)
    /// — the fix for names frozen on a long-gone first-build selection.
    ///
    /// `v3`: bumped together with the title/desc keys above (profile-input
    /// overhaul). Earlier bump (`v2`): claims only had to clear 0.45 and
    /// `clampTitle` didn't peel Dutch connectors yet.
    private static func titleSigKey(_ id: String) -> String { "artistradio.titlesig.v3.\(id)" }
    static func qobuzIDKey(_ id: String) -> String        { "artistradio.qobuzid.\(id)" }

    /// The cached AI title for a radio id, or nil when none has been generated yet
    /// (so the management list falls back to the display label).
    static func cachedRadioTitle(_ id: String) -> String? {
        let t = UserDefaults.standard.string(forKey: titleKey(id))
        return (t?.isEmpty == false) ? t : nil
    }

    /// A stable signature of a track selection (content, order-independent) used to
    /// detect when a radio's tracklist actually changed, so the description can be
    /// regenerated to match while the title (the Qobuz identity) stays cached.
    nonisolated static func trackSetSignature(_ tracks: [TrackRecord]) -> String {
        let joined = tracks.map { "\(($0.artist ?? "").lowercased())|\($0.title.lowercased())" }
            .sorted().joined(separator: "\u{1f}")
        return String(seed64(joined))
    }

    /// The title-cache state of one station: what's cached, whether it's still
    /// fresh, and the signatures to write if it's regenerated. Lets the builder
    /// decide freshness for the whole set BEFORE the (batched) LLM call.
    struct TitlePlan: Sendable {
        let radioID: String
        let cachedTitle: String?
        let cachedDesc: String?
        let titleFresh: Bool      // cached title still matches the sonic character
        let descFresh: Bool       // cached desc still matches the tracklist
        let sig: String           // track-set signature
        let profileSig: String    // sonic-profile signature
        let fallback: (title: String, description: String)
        /// Nothing to (re)generate — cached title AND desc are both current.
        var fullyFresh: Bool { titleFresh && descFresh && (cachedDesc?.isEmpty == false) }
    }

    /// Categories whose playlist name must stay literal and predictable instead of
    /// being an LLM-invented title (user, 2026-08-07: "de titels moeten heel
    /// duidelijk zijn"). These are the stations you look for BY NAME, so a creative
    /// title that changes every rotation ("Vrolijke Poprock uit de jaren 80") makes
    /// them unfindable in Roon/Qobuz.
    nonisolated static func fixedMeta(category: RadioCategory) -> (title: String, description: String)? {
        switch category {
        case .recent:
            return ("Recent geluisterd",
                    "Aanbevelingen uit je bibliotheek op basis van wat je de laatste tijd hebt geluisterd.")
        case .artist, .genre, .mood, .activity, .decade, .sonic:
            return nil
        }
    }

    /// Compute the title-cache state for a station (no I/O beyond UserDefaults).
    func titlePlan(for radio: SonicRadio, category: RadioCategory,
                   sample: [TrackRecord], sonics: [DatabaseManager.SonicTrack]) -> TitlePlan {
        // Fixed-title category: hand back an already-fresh plan so the station is
        // never queued for LLM titling and `resolveTitle` returns these verbatim.
        if let fixed = Self.fixedMeta(category: category) {
            return TitlePlan(radioID: radio.id, cachedTitle: fixed.title, cachedDesc: fixed.description,
                             titleFresh: true, descFresh: true,
                             sig: Self.trackSetSignature(sample),
                             profileSig: TitleGrounding.profileSignature(sonics),
                             fallback: fixed)
        }
        return titlePlan(for: radio, fallback: Self.fallbackMeta(category: category, label: radio.artist),
                         sample: sample, sonics: sonics)
    }

    /// Title-cache state for a station whose fallback isn't category-derived (custom
    /// radios): same freshness/signature logic, caller supplies the fallback.
    func titlePlan(for radio: SonicRadio, fallback: (title: String, description: String),
                   sample: [TrackRecord], sonics: [DatabaseManager.SonicTrack]) -> TitlePlan {
        let d = UserDefaults.standard
        let cachedTitle = d.string(forKey: Self.titleKey(radio.id))
        let cachedDesc = d.string(forKey: Self.descKey(radio.id))
        let hasRealTitle = (cachedTitle?.isEmpty == false) && cachedTitle != fallback.title
        let sig = Self.trackSetSignature(sample)
        let profileSig = TitleGrounding.profileSignature(sonics)
        let titleFresh = hasRealTitle && d.string(forKey: Self.titleSigKey(radio.id)) == profileSig
        let descFresh = d.string(forKey: Self.descSigKey(radio.id)) == sig
        return TitlePlan(radioID: radio.id, cachedTitle: cachedTitle, cachedDesc: cachedDesc,
                         titleFresh: titleFresh, descFresh: descFresh, sig: sig, profileSig: profileSig,
                         fallback: fallback)
    }

    /// Resolve the final (title, description) for a station from its plan and the
    /// (optional) freshly-generated meta, persisting the cache + signatures. A
    /// still-fresh title is kept even when the desc was regenerated; a failed
    /// generation is NOT cached (so a later build retries) and reuses cache/fallback.
    @discardableResult
    func resolveTitle(plan: TitlePlan, generated: (title: String, description: String)?)
        -> (title: String, description: String) {
        let d = UserDefaults.standard
        if plan.fullyFresh, let t = plan.cachedTitle, let desc = plan.cachedDesc {
            // Persist whenever the store disagrees with what we're about to serve.
            // A fixed-title station (see `fixedMeta`) arrives here fully fresh on
            // every build, so an "only if absent" write would never run — and worse,
            // a station that was LLM-titled BEFORE it became fixed keeps that stale
            // name on disk. `reconcileQobuzRadios(keepIDs:)` derives its keep-list
            // from exactly these stored titles, so a stale/absent one reads as an
            // orphan and deletes the playlist we just created under the new name.
            if d.string(forKey: Self.titleKey(plan.radioID)) != t {
                d.set(t, forKey: Self.titleKey(plan.radioID))
                d.set(desc, forKey: Self.descKey(plan.radioID))
                d.set(plan.sig, forKey: Self.descSigKey(plan.radioID))
                d.set(plan.profileSig, forKey: Self.titleSigKey(plan.radioID))
            }
            return (t, desc)
        }
        if let meta = generated {
            let title = plan.titleFresh ? (plan.cachedTitle ?? meta.title) : meta.title
            d.set(title, forKey: Self.titleKey(plan.radioID))
            d.set(meta.description, forKey: Self.descKey(plan.radioID))
            d.set(plan.sig, forKey: Self.descSigKey(plan.radioID))
            d.set(plan.profileSig, forKey: Self.titleSigKey(plan.radioID))
            return (title, meta.description)
        }
        // Generation failed/omitted — reuse whatever we have, else the fallback.
        // Don't cache the fallback; leave signatures so the next build retries.
        //
        // The cached title is repaired on the way out: it may predate the connector
        // peel and read "Film & Theater: Akoestisch en". Without this, a station
        // whose generation keeps failing would serve that broken name to Qobuz
        // forever — the titlesig bump alone can't reach it, because this path is
        // exactly the one taken when regeneration doesn't happen.
        // Trim first, THEN judge usability: a cached title that peels away to
        // nothing is not a title, and must not be served as an empty name.
        let cached = plan.cachedTitle.map(Self.trimDangling).flatMap { $0.isEmpty ? nil : $0 }
        let usable = cached.map { $0 != plan.fallback.title } ?? false
        return (usable ? cached! : plan.fallback.title,
                (plan.cachedDesc?.isEmpty == false) ? plan.cachedDesc! : plan.fallback.description)
    }


    /// A compact Dutch summary of the selection's sonic character — dominant
    /// tags/genres, top moods, energy band and tempo — fed to the title prompt so
    /// titles describe *what kind of music* it is, not just a clever phrase.
    ///
    /// `calibration` (the library's attribute distribution) makes the attribute
    /// descriptors library-relative: "akoestisch" only when the selection is both
    /// absolutely acoustic-leaning AND in this library's upper acoustic reaches —
    /// so a mis-scaled zero-shot axis can't put a false claim in the prompt.
    nonisolated static func sonicProfileSummary(_ tracks: [DatabaseManager.SonicTrack],
                                                includeAttributes: Bool = false,
                                                calibration: TitleGrounding.Calibration? = nil) -> String {
        guard !tracks.isEmpty else { return "" }
        var parts: [String] = []

        // CLAP attribute axes: average the per-track scores and name the ones
        // that clearly lean one way (calibrated against the library when
        // possible), so the AI title can reflect e.g. a danceable, acoustic, or
        // instrumental character.
        if includeAttributes {
            var sum: [String: Float] = [:]; var cnt: [String: Int] = [:]
            for t in tracks { for (k, v) in t.attributes { sum[k, default: 0] += v; cnt[k, default: 0] += 1 } }
            var attrParts: [String] = []
            for axis in ["valence", "danceability", "acousticness", "instrumentalness"] {
                guard let c = cnt[axis], c > 0 else { continue }
                if let word = TitleGrounding.band(axis: axis, selectionAvg: sum[axis]! / Float(c),
                                                  calibration: calibration) {
                    attrParts.append(word)
                }
            }
            if !attrParts.isEmpty { parts.append("kenmerken: \(attrParts.joined(separator: ", "))") }
        }

        // Genres: prefer REAL genres (MusicBrainz/Deezer) over the LLM-guessed
        // `tags` — the tag vocabulary collapsed onto a handful of DJ-set words
        // ("driving" sat on 62% of the library), which made every station's
        // profile read the same and every title equally vague. Tags remain only
        // as a fallback for libraries without genre enrichment.
        var genreCounts: [String: Int] = [:]
        for t in tracks { for g in t.genres { genreCounts[g, default: 0] += 1 } }
        let genreFloor = max(2, Int((Double(tracks.count) * 0.15).rounded()))
        let topGenres = genreCounts
            .filter { $0.value >= genreFloor }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(3).map(\.key)
        if !topGenres.isEmpty {
            parts.append("genres: \(topGenres.joined(separator: ", "))")
        } else {
            var tagCounts: [String: Int] = [:]
            for t in tracks { for tag in t.tags { tagCounts[tag.lowercased(), default: 0] += 1 } }
            let topTags = tagCounts
                .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(4).map(\.key)
            if !topTags.isEmpty { parts.append("genres/tags: \(topTags.joined(separator: ", "))") }
        }

        // Moods, judged against the LIBRARY BASELINE when calibrated: tally each
        // track's dominant z-scored mood and report the shares that carry the
        // selection. Raw cosine averages made "danceable" the top mood of nearly
        // every station (CLAP text prior) — opera radios read "danceable, relaxed".
        if let moodCal = calibration?.moods {
            var tally: [String: Int] = [:]
            for t in tracks {
                if let m = moodCal.dominantMood(t.moods) { tally[m, default: 0] += 1 }
            }
            let floor = max(2, Int((Double(tracks.count) * 0.2).rounded()))
            let top = tally
                .filter { $0.value >= floor }
                .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(2).map { moodLabel($0.key).lowercased() }
            if !top.isEmpty { parts.append("sfeer: \(top.joined(separator: ", "))") }
        } else {
            // Uncalibrated fallback (small/remote library): old averaged cosines.
            var moodSum: [String: Float] = [:]
            for t in tracks { for (m, v) in t.moods { moodSum[m, default: 0] += v } }
            let topMoods = moodSum.sorted { $0.value > $1.value }.prefix(2)
                .map { moodLabel($0.key).lowercased() }
            if !topMoods.isEmpty { parts.append("sfeer: \(topMoods.joined(separator: ", "))") }
        }

        // Energy band on the perceptual energy signal (arousal-or-RMS), judged
        // LIBRARY-RELATIVE when calibrated — so a compressed RMS axis still yields
        // an honest "rustig/gemiddeld/energiek" (bottom/middle/top third of this
        // library) instead of everything reading "rustig".
        let energies = tracks.compactMap(TitleGrounding.energySignal)
        if !energies.isEmpty {
            let avg = energies.reduce(0, +) / Double(energies.count)
            let band: String
            if let pct = calibration?.percentile(of: Float(avg), axis: TitleGrounding.energyAxis) {
                band = pct < 0.34 ? "rustig" : (pct < 0.67 ? "gemiddeld" : "energiek")
            } else {
                band = avg < 0.4 ? "rustig" : (avg < 0.7 ? "gemiddeld" : "energiek")
            }
            parts.append("energie: \(band)")
        }

        // Tempo — only when the detector is actually confident. Native BPM is
        // right within 3 BPM for only ~63% of tracks (vs the Deezer reference),
        // so an unconditional "±120 BPM" was noise dressed as measurement.
        // Median (robust) instead of mean; a wide spread is reported as such.
        let bpmPairs = tracks.compactMap { t -> (bpm: Double, conf: Double)? in
            guard let b = t.bpm, b > 0 else { return nil }
            return (b, t.bpmConfidence ?? 0.5)
        }
        if !bpmPairs.isEmpty {
            let confs = bpmPairs.map(\.conf).sorted()
            let medianConf = confs[confs.count / 2]
            if medianConf >= 0.45 {
                let sortedBpm = bpmPairs.map(\.bpm).sorted()
                let median = Int(sortedBpm[sortedBpm.count / 2].rounded())
                let p25 = sortedBpm[sortedBpm.count / 4]
                let p75 = sortedBpm[(sortedBpm.count * 3) / 4]
                if p75 - p25 <= 16 {
                    parts.append("±\(median) BPM")
                } else {
                    parts.append("tempo wisselt (±\(Int(p25.rounded()))–\(Int(p75.rounded())) BPM)")
                }
            }
        }

        // Key mode: Camelot letter (A = minor, B = major). Only claimed when the
        // selection clearly leans one way.
        let modes = tracks.compactMap { t -> Bool? in
            switch t.camelot.last {
            case "A", "a": return true   // minor
            case "B", "b": return false  // major
            default: return nil
            }
        }
        if modes.count >= 4 {
            let minorShare = Double(modes.filter { $0 }.count) / Double(modes.count)
            if minorShare >= 0.65 { parts.append("overwegend mineur") }
            else if minorShare <= 0.35 { parts.append("overwegend majeur") }
        }

        // Period: p10–p90 of the (sanity-clamped) release years, when enough
        // tracks carry one. Phrased as READY-TO-USE Dutch rather than a raw
        // range: "1976–2019" came back from the model as "jaren '76" and
        // "2015–2024" as "jaren 15-24". Hand it the phrase it should copy.
        let years = tracks.compactMap(\.year).sorted()
        if years.count >= max(3, tracks.count / 3) {
            let lo = years[years.count / 10]
            let hi = years[(years.count * 9) / 10]
            parts.append("periode: \(Self.periodPhrase(from: lo, to: hi))")
        }
        return parts.joined(separator: "; ")
    }

    /// A Dutch period phrase the model can lift verbatim into a title.
    ///
    /// A bare range invites mangling: the model turned "1976–2019" into
    /// "jaren '76" and "2015–2024" into "jaren 15-24". So collapse to a decade
    /// when the span sits inside one ("jaren 80"), and otherwise spell the
    /// range out in words ("van 1976 tot 2019") — no digits it can re-cut.
    nonisolated static func periodPhrase(from lo: Int, to hi: Int) -> String {
        guard hi > lo else { return "\(lo)" }
        let loDecade = (lo / 10) * 10
        if (hi / 10) * 10 == loDecade {
            // 2000s/2010s read badly as "jaren 0"/"jaren 10" — spell those out.
            switch loDecade {
            case 2000: return "begin jaren 2000"
            case 2010: return "de jaren 2010"
            case 2020: return "de jaren 2020"
            default:   return "de jaren \(loDecade % 100)"
            }
        }
        return "van \(lo) tot \(hi)"
    }

    /// The tidy default title/description used when the LLM can't produce one,
    /// phrased per category. For `.artist` the title is exactly "Radio rond X" so
    /// the cached-fallback detection in `aiTitleAndDescription` keeps working.
    nonisolated static func fallbackMeta(category: RadioCategory, label: String) -> (title: String, description: String) {
        switch category {
        case .artist:
            return ("Radio rond \(label)",
                    "Een eindeloze radio rond \(label) en muzikaal verwante artiesten uit je bibliotheek.")
        case .genre:
            return ("\(label)-radio",
                    "Een eindeloze radio vol \(label) uit je bibliotheek.")
        case .mood:
            return ("Sfeer: \(label)",
                    "Een eindeloze radio rond de sfeer ‘\(label.lowercased())’ uit je bibliotheek.")
        case .activity:
            return (label,
                    "Een eindeloze radio voor \(label.lowercased()) uit je bibliotheek.")
        case .decade:
            return (label,
                    "Een eindeloze radio met muziek uit de \(label.lowercased()) uit je bibliotheek.")
        case .sonic:
            return (label,
                    "Een eindeloze radio rond de sonische buurt ‘\(label)’ — tracks die op klank bij elkaar horen.")
        case .recent:
            return (label,
                    "Aanbevelingen uit je bibliotheek op basis van wat je de laatste tijd hebt geluisterd.")
        }
    }

    /// Ask the configured LLM for a Dutch title that names the sonic profile +
    /// a short description, as strict JSON. Returns nil when the LLM call fails
    /// (e.g. an Ollama cold-start timeout) or returns nothing usable — the caller
    /// then uses a temporary fallback WITHOUT caching it, so a later build retries
    /// instead of freezing the default name forever.
    ///
    /// `stats` (when available) grounds the result: a title claiming a style the
    /// measurements contradict ("akoestisch" on an electronic selection) gets ONE
    /// corrective retry naming the offending words; a second violation fails the
    /// call. This is what makes "RoonSage · Acoustic" on non-acoustic music
    /// impossible rather than merely unlikely.
    nonisolated static func generateAIMeta(category: RadioCategory, label: String, sample: [TrackRecord],
                                           profile: String, stats: TitleGrounding.SelectionStats? = nil,
                                           calibration: TitleGrounding.Calibration? = nil) async -> (title: String, description: String)? {
        let fallback = fallbackMeta(category: category, label: label)
        let fallbackTitle = fallback.title
        let fallbackDesc  = fallback.description

        // What the station is built around, phrased per category for the prompt.
        let subject: String
        switch category {
        case .artist:   subject = "rond de artiest \"\(label)\""
        case .genre:    subject = "rond het genre \"\(label)\""
        case .mood:     subject = "met de sfeer \"\(label)\""
        case .activity: subject = "voor de activiteit \"\(label)\""
        case .decade:   subject = "met muziek uit de \(label.lowercased())"
        case .sonic:    subject = "rond de sonische buurt \"\(label)\""
        case .recent:   subject = "met aanbevelingen die aansluiten op wat de luisteraar de laatste tijd draaide"
        }

        let examples = sample.prefix(8)
            .map { "• \($0.title) — \($0.artist ?? "onbekend")" }
            .joined(separator: "\n")
        let others = Array(Set(sample.compactMap { $0.artist }
            .filter { $0.lowercased() != label.lowercased() }))
            .prefix(6).joined(separator: ", ")

        let system = """
        Je bent een muziekredacteur die pakkende, INFORMATIEVE Nederlandse playlist-titels schrijft. \
        Antwoord UITSLUITEND met strikt geldige JSON, exact in de vorm \
        {"title": "...", "description": "..."}. Geen uitleg, geen markdown, geen codeblok.
        """
        let user = """
        Maak een titel en korte beschrijving voor een radio-playlist \(subject).

        Sonisch profiel van de selectie (GEMETEN uit de audio): \(profile.isEmpty ? "onbekend" : profile)
        Voorbeeldtracks:
        \(examples)
        Kenmerkende artiesten: \(others.isEmpty ? "diverse" : others)

        Eisen voor "title":
        - Maak METEEN duidelijk wat voor muziek/sfeer het is: noem het genre/stijl en/of de sfeer of energie (bv. "Melodieuze indie-rock", "Dromerige akoestische avond", "Energieke house").
        - Noem het meest ONDERSCHEIDENDE kenmerk van deze selectie: een specifiek genre, de periode, of een kenmerkende artiest — liever "Post-punk uit de jaren 80" dan "Energieke rock".
        - Baseer stijl- en sfeerwoorden UITSLUITEND op het gemeten sonische profiel hierboven. Beweer GEEN kenmerken (akoestisch, dansbaar, rustig, …) die er niet in staan.
        - Sluit aan op het thema \(subject). Vermijd vage woordgrappen die het genre niet verraden.
        - Vermijd DJ-jargon (warm-up, peak-time, driving) en holle vulwoorden (mix, hits, vibes, party, beats).
        - Gebruik UITSLUITEND bestaande, correct gespelde Nederlandse woorden (Engelse genrenamen mogen). Verzin GEEN woorden.
        - Kort en krachtig: MAX 45 tekens, het liefst korter.

        Eisen voor "description":
        - 1 à 2 korte zinnen, vlot en correct Nederlands. Beschrijf de stijl/sfeer en noem een paar kenmerkende artiesten of het genre. Verzin geen woorden.
        """

        let config = LLMConfigStore.load()

        /// One LLM round → parsed meta, or nil on failure/parse-fallback.
        func attempt(_ userPrompt: String) async -> (title: String, description: String)? {
            let raw: String
            do {
                // jsonMode + a low-but-not-flat temperature: faithful to the
                // measured profile, still varied enough to not template.
                raw = try await LLMClient.shared.complete(system: system, user: userPrompt, config: config,
                                                          jsonMode: true, temperature: 0.35)
            } catch {
                Log.warning("AI radio-titel mislukt voor '\(label)': \(error.localizedDescription) — tijdelijke standaardtitel, wordt later opnieuw geprobeerd", category: .network)
                return nil
            }
            let meta = parseTitleJSON(raw, fallbackTitle: fallbackTitle, fallbackDesc: fallbackDesc)
            // The LLM answered but produced no usable title (parse fell all the way
            // back). Treat as failure so it isn't cached and freezes the default.
            guard meta.title != fallbackTitle else {
                Log.warning("AI radio-titel onbruikbaar voor '\(label)' (parse-fallback) — niet gecachet", category: .network)
                return nil
            }
            return meta
        }

        guard let meta = await attempt(user) else { return nil }
        guard let stats else { return meta }

        // Grounding gate: reject copy whose style claims the measurements
        // contradict; give the model one corrective retry naming the offenders.
        // Title AND description — the description ships to Qobuz too.
        let bad = TitleGrounding.violations(title: meta.title, description: meta.description,
                                            stats: stats, calibration: calibration)
        guard !bad.isEmpty else { return meta }
        Log.info("AI radio-tekst '\(meta.title)' voor '\(label)' spreekt de metingen tegen (\(bad.joined(separator: "; "))) — corrigerende poging", category: .network)
        let banned = TitleGrounding.violationWords(title: meta.title, description: meta.description,
                                                   stats: stats, calibration: calibration)
        let corrective = user + """


        LET OP — je vorige titel/beschrijving beweerde iets dat de metingen tegenspreken: \(bad.joined(separator: "; ")).
        VERBODEN WOORDEN (ook geen verbuigingen of synoniemen ervan): \(banned.joined(separator: ", ")).
        Schrijf een compleet NIEUWE titel EN beschrijving waarin geen van die woorden voorkomt. \
        Beschrijf in plaats daarvan het genre, de periode of de artiesten uit het gemeten profiel.
        """
        guard let retry = await attempt(corrective),
              TitleGrounding.violations(title: retry.title, description: retry.description,
                                        stats: stats, calibration: calibration).isEmpty else {
            Log.warning("AI radio-titel voor '\(label)' blijft de metingen tegenspreken — tijdelijke standaardtitel, wordt later opnieuw geprobeerd", category: .network)
            return nil
        }
        return retry
    }

    // MARK: Batch title generation (one call, DISTINCT titles)

    /// One station to title, with everything the prompt/validation needs.
    struct TitleRequest: Sendable {
        let id: String
        let category: RadioCategory
        let label: String
        let profile: String
        let sample: [TrackRecord]
        let stats: TitleGrounding.SelectionStats?
    }

    /// Generate titles+descriptions for MANY stations in ONE LLM call, so the model
    /// sees the whole set and makes them DISTINCT — the fix for "Elektronische X"
    /// repeated across half the playlists when each was titled in isolation.
    /// Returns id → (title, description) for every station it could title (grounded
    /// + validated); omits ones that stayed contradictory (caller uses the fallback,
    /// uncached, so a later build retries). Falls back to per-station generation on
    /// a batch parse failure.
    nonisolated static func generateAIMetaBatch(
        _ requests: [TitleRequest], calibration: TitleGrounding.Calibration?
    ) async -> [String: (title: String, description: String)] {
        guard !requests.isEmpty else { return [:] }
        guard requests.count > 1 else {
            let r = requests[0]
            if let m = await generateAIMeta(category: r.category, label: r.label, sample: r.sample,
                                            profile: r.profile, stats: r.stats, calibration: calibration) {
                return [r.id: m]
            }
            return [:]
        }

        let config = LLMConfigStore.load()
        let system = """
        Je bent een muziekredacteur die pakkende, INFORMATIEVE Nederlandse playlist-titels schrijft \
        voor MEERDERE stations tegelijk. Antwoord UITSLUITEND met strikt geldige JSON: een array \
        [{"i": <nummer>, "title": "...", "description": "..."}], één object per station. \
        Geen uitleg, geen markdown, geen codeblok.
        """

        func subject(_ r: TitleRequest) -> String {
            switch r.category {
            case .artist:   return "rond de artiest \"\(r.label)\""
            case .genre:    return "rond het genre \"\(r.label)\""
            case .mood:     return "met de sfeer \"\(r.label)\""
            case .activity: return "voor de activiteit \"\(r.label)\""
            case .decade:   return "met muziek uit de \(r.label.lowercased())"
            case .sonic:    return "rond de sonische buurt \"\(r.label)\""
            case .recent:   return "met aanbevelingen die aansluiten op wat de luisteraar de laatste tijd draaide"
            }
        }
        func block(_ i: Int, _ r: TitleRequest) -> String {
            let examples = r.sample.prefix(8).map { "  • \($0.title) — \($0.artist ?? "onbekend")" }.joined(separator: "\n")
            return """
            Station \(i) — \(subject(r)):
              gemeten profiel: \(r.profile.isEmpty ? "onbekend" : r.profile)
            \(examples)
            """
        }

        func buildUser(_ reqs: [TitleRequest], note: String = "") -> String {
            let blocks = reqs.enumerated().map { block($0.offset, $0.element) }.joined(separator: "\n\n")
            return """
            Maak voor ELK van de \(reqs.count) stations hieronder een titel + korte beschrijving.

            \(blocks)

            Eisen voor elke "title":
            - Maak METEEN duidelijk wat voor muziek/sfeer het is (genre/stijl + sfeer/energie).
            - Noem per station het meest ONDERSCHEIDENDE kenmerk: een specifiek genre, de periode, of een kenmerkende artiest — liever "Post-punk uit de jaren 80" dan "Energieke rock".
            - Baseer stijl- en sfeerwoorden UITSLUITEND op het gemeten profiel van DAT station. Verzin geen kenmerken.
            - De titels moeten ONDERLING DUIDELIJK VERSCHILLEN: begin niet meerdere titels met hetzelfde woord (bv. niet steeds "Elektronische …").
            - Vermijd DJ-jargon (warm-up, peak-time, driving) en holle vulwoorden (mix, hits, vibes, party, beats).
            - Uitsluitend bestaande, correct gespelde Nederlandse woorden (Engelse genrenamen mogen). MAX 45 tekens.
            Eisen voor elke "description": 1 à 2 vlotte, correcte Nederlandse zinnen; noem stijl/sfeer + kenmerkende artiesten of genre.
            "i" is het stationnummer. Geef precies \(reqs.count) objecten.\(note)
            """
        }

        func attempt(_ reqs: [TitleRequest], note: String = "") async -> [Int: (title: String, description: String)] {
            let raw: String
            do {
                raw = try await LLMClient.shared.complete(system: system, user: buildUser(reqs, note: note), config: config,
                                                          jsonMode: true, temperature: 0.4, maxTokens: 2048)
            } catch {
                Log.warning("Batch-titels mislukt: \(error.localizedDescription)", category: .network)
                return [:]
            }
            return parseTitleArray(raw, count: reqs.count)
        }

        // First pass over the full set.
        let byIndex = await attempt(requests)
        guard !byIndex.isEmpty else {
            // Batch unusable — degrade to per-station generation (still distinct-ish
            // via each station's own profile, just not co-optimised).
            var out: [String: (title: String, description: String)] = [:]
            for r in requests {
                if let m = await generateAIMeta(category: r.category, label: r.label, sample: r.sample,
                                                profile: r.profile, stats: r.stats, calibration: calibration) {
                    out[r.id] = m
                }
            }
            return out
        }

        // Validate each result against its station's measurements.
        func validate(_ i: Int, _ r: TitleRequest, _ meta: (title: String, description: String)) -> Bool {
            guard let stats = r.stats else { return true }
            return TitleGrounding.violations(title: meta.title, description: meta.description,
                                             stats: stats, calibration: calibration).isEmpty
        }
        var result: [String: (title: String, description: String)] = [:]
        var violators: [(index: Int, req: TitleRequest, banned: [String])] = []
        for (i, r) in requests.enumerated() {
            guard let meta = byIndex[i] else { violators.append((i, r, [])); continue }
            if validate(i, r, meta) {
                result[r.id] = meta
            } else {
                let banned = r.stats.map {
                    TitleGrounding.violationWords(title: meta.title, description: meta.description,
                                                  stats: $0, calibration: calibration)
                } ?? []
                violators.append((i, r, banned))
            }
        }

        // One corrective batch retry for the violators only. It MUST carry the
        // per-station ban list: re-sending the identical prompt (what this did
        // before) just re-rolled the same claim, so the batch path could never
        // recover and every violator fell through to the uncached fallback.
        if !violators.isEmpty {
            let retryReqs = violators.map(\.req)
            let bans = violators.enumerated()
                .filter { !$0.element.banned.isEmpty }
                .map { "Station \($0.offset): vermijd \($0.element.banned.joined(separator: ", "))" }
            let note = bans.isEmpty ? "" : """


                LET OP — je vorige poging beweerde voor deze stations iets dat de metingen tegenspreken.
                \(bans.joined(separator: "\n"))
                Gebruik die woorden NIET (ook geen verbuigingen of synoniemen). Beschrijf in plaats \
                daarvan het genre, de periode of de artiesten uit het gemeten profiel van dat station.
                """
            let retry = await attempt(retryReqs, note: note)
            for (j, v) in violators.enumerated() {
                if let meta = retry[j], validate(v.index, v.req, meta) {
                    result[v.req.id] = meta
                }
                // else: omit — caller falls back (uncached), so a later build retries.
            }
        }
        return result
    }

    /// Parse a `[{"i", "title", "description"}]` array (possibly fenced/chatty).
    /// Keyed by the station index. Titles clamped; empty entries dropped.
    nonisolated static func parseTitleArray(_ raw: String, count: Int) -> [Int: (title: String, description: String)] {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = s.firstIndex(of: "["), let end = s.lastIndex(of: "]"), start < end,
              let data = String(s[start...end]).data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [:] }
        var out: [Int: (title: String, description: String)] = [:]
        for (pos, obj) in arr.enumerated() {
            let i = (obj["i"] as? Int) ?? (obj["i"] as? String).flatMap(Int.init) ?? pos
            guard i >= 0, i < count else { continue }
            let title = clampTitle((obj["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines), max: 45)
            let desc = (obj["description"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            out[i] = (title, desc)
        }
        return out
    }

    /// Defensively extract `{title, description}` from a (possibly fenced /
    /// chatty) LLM reply, falling back per-field on anything missing.
    nonisolated static func parseTitleJSON(_ raw: String, fallbackTitle: String, fallbackDesc: String) -> (title: String, description: String) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = s.firstIndex(of: "{"), let end = s.lastIndex(of: "}"), start < end,
              let data = String(s[start...end]).data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return (fallbackTitle, fallbackDesc) }

        var title = (obj["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var desc  = (obj["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if title.isEmpty { title = fallbackTitle }
        title = clampTitle(title, max: 45)
        if desc.isEmpty { desc = fallbackDesc }
        return (title, desc)
    }

    /// Dutch connector words a title must never end on. Punctuation trimming
    /// alone left names like "Film & Theater: Akoestisch en" on Qobuz — the word
    /// is a valid word, it's the dangling *position* that reads broken.
    nonisolated private static let danglingWords: Set<String> = [
        "en", "of", "met", "van", "voor", "in", "op", "bij", "uit", "naar",
        "tot", "als", "om", "te", "der", "den", "de", "het", "een"
    ]

    /// Strip trailing punctuation and dangling Dutch connectors from a title.
    ///
    /// Deliberately independent of any length cap: the titles this exists for are
    /// ALREADY short — "Film & Theater: Akoestisch en" is 29 characters — because
    /// they were cut by an earlier `clampTitle` and cached that way. Running the
    /// length-capping path over them is a no-op, so the peel has to stand alone to
    /// be able to repair a cached name.
    nonisolated static func trimDangling(_ title: String) -> String {
        let punctuation = CharacterSet(charactersIn: " &:-–—,·")
        var out = title.trimmingCharacters(in: punctuation)
        // Peel trailing connectors repeatedly — "beats en of" is two of them, and
        // each peel can expose fresh punctuation underneath ("hits, en").
        while let space = out.lastIndex(of: " "),
              danglingWords.contains(out[out.index(after: space)...].lowercased()) {
            out = String(out[..<space]).trimmingCharacters(in: punctuation)
        }
        return out
    }

    /// Hard length cap on a title, cut at a word boundary so an over-long LLM
    /// reply never dangles a half word, a trailing connector ("&", ":", "-") or
    /// a trailing conjunction ("… beats en").
    nonisolated static func clampTitle(_ title: String, max: Int) -> String {
        guard title.count > max else { return title }
        let head = String(title.prefix(max))
        // Prefer the last space so we don't slice mid-word.
        let cut = head.lastIndex(of: " ").map { String(head[..<$0]) } ?? head
        return trimDangling(cut)
    }

    // MARK: Qobuz sync

    /// Back-compat wrapper: sync the artist category to Qobuz.
    @discardableResult
    public func syncArtistRadiosToQobuz() async -> Int {
        await syncRadiosToQobuz(category: .artist)
    }

    /// Build the AI radios for `category` and mirror each to its stable Qobuz
    /// playlist (find-or-create by name, replace contents, push AI description).
    /// Returns the number of playlists successfully synced. Surfaces a toast (and
    /// returns 0) when Qobuz isn't configured or there's nothing to build.
    ///
    /// `restrictKeys` narrows the buckets (daypart auto-sync). `reconcile` runs the
    /// orphan cleanup keeping ALL categories — used by the manual button so syncing
    /// one category never deletes another's playlists. The daypart auto-sync passes
    /// `reconcile: false` and runs a single scoped reconciliation itself.
    ///
    /// `restrictIDs` (optional) narrows the built playlists to exactly those radio
    /// ids before syncing — used by the per-radio selection so artist radios (which
    /// ignore `restrictKeys`) can also be filtered down to the chosen ones.
    @discardableResult
    public func syncRadiosToQobuz(category: RadioCategory, restrictKeys: [String]? = nil, restrictIDs: Set<String>? = nil, reconcile: Bool = true, forceReplace: Bool = false) async -> Int {
        guard let email = KeychainStore.load(key: "qobuz_email"), !email.isEmpty,
              let pw = KeychainStore.load(key: "qobuz_password"), !pw.isEmpty else {
            reportError("Qobuz is niet ingesteld — vul je inloggegevens in bij Instellingen.")
            return 0
        }
        var playlists = await buildRadioPlaylists(category: category, restrictKeys: restrictKeys)
        if let restrictIDs { playlists = playlists.filter { restrictIDs.contains($0.id) } }
        guard !playlists.isEmpty else {
            reportError("Geen \(category.label.lowercased())-radio's om te synchroniseren — analyseer eerst meer muziek.")
            return 0
        }

        var synced = 0
        for pl in playlists {
            let name = pl.qobuzName
            let pairs = pl.tracks.map { (title: $0.title, artist: $0.artist, album: $0.album) }
            // Pass the previously-stored Qobuz id so a changed title renames the
            // existing playlist in place instead of orphaning it (a freshly
            // generated AI title replaces an earlier fallback).
            let knownID = UserDefaults.standard.string(forKey: Self.qobuzIDKey(pl.id))
            if let result = await QobuzClient.shared.syncPlaylist(
                name: name, description: pl.description, tracks: pairs, email: email, password: pw,
                knownPlaylistID: knownID, forceReplace: forceReplace) {
                UserDefaults.standard.set(result.playlistID, forKey: Self.qobuzIDKey(pl.id))
                synced += 1
                Log.info("AI radio (\(category.rawValue)) gesynct naar Qobuz: '\(name)' (\(result.matched)/\(result.total) tracks)",
                         category: .network)
            } else {
                // nil ≠ login failure: it's also a deliberate skip — 0 tracks
                // resolved, or the catastrophic-shrink guard kept the existing
                // playlist intact. Don't assert a hard failure.
                Log.warning("AI radio (\(category.rawValue)) sync overgeslagen of mislukt voor '\(name)' (geen match, beschermd, of Qobuz-fout)",
                            category: .network)
            }
        }
        // Cache the per-category set so /artist-radios serves it to clients AND so
        // reconciliation keeps the right playlists. Crucially this runs even when
        // `synced == 0`: a radio the shrink-guard left intact returns nil (not
        // counted as synced), but its playlist is STILL live on Qobuz — keep only
        // entries with a persisted Qobuz id so their name reaches the reconcile
        // keep-set (else the orphan sweep would delete the very playlist we
        // protected) while never caching a playlist that was never created.
        let refreshed: [SonicRadioPlaylist] = playlists.compactMap { pl in
            guard let qid = UserDefaults.standard.string(forKey: Self.qobuzIDKey(pl.id)) else { return nil }
            var p = pl
            p.qobuzPlaylistID = qid
            return p
        }
        if !refreshed.isEmpty {
            cachedArtistRadios[category.rawValue] = refreshed
        }

        // Manual sync: keep every category's playlists (scoped reconcile = nil).
        if reconcile {
            await reconcileQobuzRadios(keepCategories: nil, email: email, password: pw)
        }
        return synced
    }

    /// Reconcile the "RoonSage · …" playlists on Qobuz back to a keep-set.
    ///
    /// `keepCategories == nil` keeps every category (manual sync — never deletes a
    /// category you didn't touch). A non-nil set keeps ONLY those categories and
    /// removes the rest — this is how the daypart auto-sync rotates: only artist +
    /// the current daypart's category stay mirrored; the others are deleted (and
    /// their stale Qobuz ids cleared) until their daypart comes round again. Cached
    /// AI titles are kept, so a returning category reuses its stable name.
    func reconcileQobuzRadios(keepCategories: Set<RadioCategory>?, email: String, password: String) async {
        let keepCats = keepCategories ?? Set(RadioCategory.allCases)
        var keepNames = Set<String>()
        var keepIds = Set<String>()
        for cat in keepCats {
            let ids = Self.liveRadioIDs(cat)
            keepIds.formUnion(ids)
            // Names we last synced for this category (covers fallback-titled radios
            // whose title isn't cached) plus the cached AI title of each live id.
            keepNames.formUnion((cachedArtistRadios[cat.rawValue] ?? []).map(\.qobuzName))
            for id in ids {
                if let t = UserDefaults.standard.string(forKey: Self.titleKey(id)), !t.isEmpty {
                    keepNames.insert(Self.qobuzPlaylistName(for: t))
                }
            }
        }
        // The known Qobuz ids of the kept radios: a rename-in-place that failed
        // mid-sync leaves the old name live — protect it by id, not just name.
        var keepQobuzIDs = Set(keepIds.compactMap { UserDefaults.standard.string(forKey: Self.qobuzIDKey($0)) })
        // Custom radios share this namespace — keep the enabled ones too so the AI
        // orphan sweep never deletes a user-composed radio.
        let custom = await customRadioQobuzKeep()
        keepNames.formUnion(custom.names)
        keepQobuzIDs.formUnion(custom.ids)
        // The "Aanbevelingen" playlist lives in this namespace too but is not a
        // radio, so it is in no keep set of its own — without this the sweep
        // deletes it moments after each sync recreates it.
        let recs = discoveryPlaylistsQobuzKeep()
        keepNames.formUnion(recs.names)
        keepQobuzIDs.formUnion(recs.ids)
        let removed = await QobuzClient.shared.deleteRadioOrphans(
            keep: keepNames, keepIDs: keepQobuzIDs, namePrefix: Self.qobuzNamePrefix, email: email, password: password)
        if removed > 0 {
            Log.info("AI radio's: \(removed) verouderde/uit-dagdeel playlist(s) van Qobuz opgeruimd", category: .network)
        }
        // Forget the Qobuz ids of every radio NOT kept (their playlists are gone),
        // and drop the now-stale cached set so client apps don't show vanished
        // playlists. Titles are intentionally preserved for stable names on return.
        Self.clearQobuzIDs(notIn: keepIds)
        for cat in RadioCategory.allCases where !keepCats.contains(cat) {
            cachedArtistRadios[cat.rawValue] = []
        }
    }

    /// Reconcile the "RoonSage · …" playlists on Qobuz to EXACTLY `keepIDs` — used by
    /// the per-radio selection sync. Every RoonSage playlist whose radio id isn't in
    /// the set is removed; cached AI titles are preserved so a re-selected radio
    /// reuses its stable name.
    func reconcileQobuzRadios(keepIDs: Set<String>, email: String, password: String) async {
        var keepNames = Set<String>()
        for id in keepIDs {
            if let t = UserDefaults.standard.string(forKey: Self.titleKey(id)), !t.isEmpty {
                keepNames.insert(Self.qobuzPlaylistName(for: t))
            }
        }
        // Names from the freshly-cached sync set (covers fallback-titled radios).
        for (_, pls) in cachedArtistRadios {
            for pl in pls where keepIDs.contains(pl.id) { keepNames.insert(pl.qobuzName) }
        }
        // Protect kept radios by their known Qobuz id too (rename-in-place safety).
        var keepQobuzIDs = Set(keepIDs.compactMap { UserDefaults.standard.string(forKey: Self.qobuzIDKey($0)) })
        // Custom radios share this namespace — keep the enabled ones too.
        let custom = await customRadioQobuzKeep()
        keepNames.formUnion(custom.names)
        keepQobuzIDs.formUnion(custom.ids)
        // The "Aanbevelingen" playlist lives in this namespace too but is not a
        // radio, so it is in no keep set of its own — without this the sweep
        // deletes it moments after each sync recreates it.
        let recs = discoveryPlaylistsQobuzKeep()
        keepNames.formUnion(recs.names)
        keepQobuzIDs.formUnion(recs.ids)
        let removed = await QobuzClient.shared.deleteRadioOrphans(
            keep: keepNames, keepIDs: keepQobuzIDs, namePrefix: Self.qobuzNamePrefix, email: email, password: password)
        if removed > 0 {
            Log.info("AI radio's: \(removed) niet-geselecteerde playlist(s) van Qobuz opgeruimd", category: .network)
        }
        Self.clearQobuzIDs(notIn: keepIDs)
        for cat in RadioCategory.allCases {
            cachedArtistRadios[cat.rawValue] = (cachedArtistRadios[cat.rawValue] ?? []).filter { keepIDs.contains($0.id) }
        }
    }

    /// The persisted radio ids currently considered live for one category.
    static func liveRadioIDs(_ category: RadioCategory) -> Set<String> {
        category == .artist ? Set(loadSeedKeys().map { "artist:\($0)" }) : Set(loadRadioIDs(category))
    }

    /// Forget the cached Qobuz playlist id of every radio whose id is NOT in
    /// `keepIds`, so a returning radio creates a fresh playlist instead of trying to
    /// update a deleted one. The AI title/description caches are left intact.
    static func clearQobuzIDs(notIn keepIds: Set<String>) {
        let d = UserDefaults.standard
        let prefix = "artistradio.qobuzid."
        for key in d.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            let id = String(key.dropFirst(prefix.count))
            if !keepIds.contains(id) { d.removeObject(forKey: qobuzIDKey(id)) }
        }
    }

    /// JSON-encode the cached radio set for `category` for the share server's
    /// /artist-radios endpoint.
    ///
    /// `cachedArtistRadios` is an in-memory side-effect of the last sync, so it's
    /// empty after a server restart (until the first auto-sync) and for any
    /// category the daypart rotation has reconciled away — leaving client apps
    /// with "nog geen radio's" even though the playlists are live on Qobuz. When
    /// the cache is empty we rebuild from persisted state: cached AI titles and
    /// the stored Qobuz ids make `buildRadioPlaylists` reconstruct the same set,
    /// so the endpoint always reflects what the server mirrored.
    public func artistRadiosData(category: RadioCategory = .artist) async -> Data {
        var radios = cachedArtistRadios[category.rawValue] ?? []
        if radios.isEmpty {
            radios = await buildRadioPlaylists(category: category)
            if !radios.isEmpty { cachedArtistRadios[category.rawValue] = radios }
        }
        return (try? JSONEncoder().encode(radios)) ?? Data("[]".utf8)
    }

    /// Every radio currently mirrored to Qobuz, across ALL categories — backs the
    /// client's unified "AI-radio's op Qobuz" view so it no longer depends on the
    /// (far-away) category picker. Client apps fetch the server's set; the server
    /// and analyzer GUI build locally, rebuilding only the categories that actually
    /// have a radio on Qobuz (a stored Qobuz id) and keeping the mirrored ones.
    public func mirroredRadios() async -> [SonicRadioPlaylist] {
        if isRemote, let base = remoteBaseURL {
            return await fetchRadiosFromServer(base: base, categoryParam: "all")
        }
        var out: [SonicRadioPlaylist] = []
        for cat in RadioCategory.allCases {
            let ids = Self.liveRadioIDs(cat)
            guard ids.contains(where: { UserDefaults.standard.string(forKey: Self.qobuzIDKey($0)) != nil })
            else { continue }
            var radios = cachedArtistRadios[cat.rawValue] ?? []
            if radios.isEmpty {
                radios = await buildRadioPlaylists(category: cat)
                if !radios.isEmpty { cachedArtistRadios[cat.rawValue] = radios }
            }
            out.append(contentsOf: radios.filter { $0.qobuzPlaylistID != nil })
        }
        return out
    }

    /// JSON for the share server's `/artist-radios?category=all` endpoint.
    public func mirroredRadiosData() async -> Data {
        (try? JSONEncoder().encode(await mirroredRadios())) ?? Data("[]".utf8)
    }

    // MARK: Remote fetch (client apps)

    /// Fetch the server's current AI radio set for a category (or "all") over HTTP
    /// so client apps always show the same playlists as Qobuz (instead of building
    /// locally).
    private func fetchRadiosFromServer(base: String, categoryParam: String) async -> [SonicRadioPlaylist] {
        guard let url = URL(string: "\(base)/artist-radios?category=\(categoryParam)") else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        authorizeShareRequest(&req)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let radios = try? JSONDecoder().decode([SonicRadioPlaylist].self, from: data) else {
            Log.warning("Radio's (\(categoryParam)) ophalen van server mislukt", category: .network)
            return []
        }
        return radios
    }

    // MARK: Daypart rotation
    //
    // To keep the Qobuz mirror small, the server only syncs ARTIST (always) plus
    // ONE category that fits the current part of the day — the others are removed
    // and return when their daypart comes round. The in-app daily radios still
    // build every category locally, so nothing is lost there; only the Qobuz copy
    // rotates. (Morning is deliberately calm — see `daypartRestrictKeys`.)

    enum Daypart: String, Sendable { case ochtend, middag, avond, nacht }

    /// 4 dayparts by local hour: ochtend 06–12, middag 12–18, avond 18–24, nacht 00–06.
    nonisolated static func currentDaypart(hour: Int) -> Daypart {
        switch hour {
        case 6..<12:  return .ochtend
        case 12..<18: return .middag
        case 18..<24: return .avond
        default:      return .nacht
        }
    }

    /// The rotating category mirrored alongside artist for a daypart.
    nonisolated static func daypartCategory(_ d: Daypart) -> RadioCategory {
        switch d {
        case .ochtend: return .activity
        case .middag:  return .genre
        case .avond:   return .mood
        case .nacht:   return .decade
        }
    }

    /// Optional bucket-key whitelist for the rotating category. Only the morning is
    /// shaped: a calm set of activities (no workout/energiek). Other dayparts use
    /// the category's default (largest / chronological) buckets.
    nonisolated static func daypartRestrictKeys(_ d: Daypart) -> [String]? {
        switch d {
        case .ochtend: return ["focus", "lounge", "chillen"]
        default:       return nil
        }
    }

    // MARK: Auto-refresh (server build)

    /// Start the periodic Qobuz sync. No-op unless this is the always-on server
    /// build (`.direct`); the client apps sync on demand via the UI button.
    public static let artistRadioRefreshTaskName = "artist-radio-sync"

    public func startArtistRadioRefresh() {
        guard controlMode == .direct else { return }
        Task {
            await TaskScheduler.shared.register(
                name: Self.artistRadioRefreshTaskName,
                title: "AI-radio's naar Qobuz",
                interval: Double(Self.artistRadioRefreshInterval) / 1_000_000_000,
                // Brief grace so the server can connect to Roon + load its library
                // on launch before the first attempt.
                initialDelay: 20
            ) { [weak self] in
                guard let self else { return .skipped }
                return await self.runArtistRadioSyncPass()
            }
        }
        Log.info("AI radio auto-sync gestart (eerste poging na 20s, daarna elke 3 uur; artiest + dagdeel-categorie)", category: .roon)
    }

    public func stopArtistRadioRefresh() {
        Task { await TaskScheduler.shared.unregister(Self.artistRadioRefreshTaskName) }
    }

    private static let qobuzMissingLogged = OSAllocatedUnfairLock(initialState: false)

    /// One pass of the Qobuz radio mirror. Lifted out of the old `while true` body
    /// unchanged — same branches, same log lines — so the scheduler can drive it
    /// and report on it.
    private func runArtistRadioSyncPass() async -> TaskScheduler.Outcome {
                var didSync = false
                if !self.radioSyncEnabled {
                    Log.info("AI radio auto-sync staat uit (Instellingen → Radio's).", category: .network)
                } else if !self.qobuzConfigured {
                    // Een instelling, geen storing: één keer per start melden (1.534 van deze regels tot 2026-12-22).
                    if Self.qobuzMissingLogged.withLock({ logged in defer { logged = true }; return !logged }) {
                        Log.warning("AI radio auto-sync overgeslagen — Qobuz is niet ingesteld op de server (Instellingen → Server).", category: .network)
                    }
                } else if let selection = self.radioSyncSelection {
                    // Explicit per-radio selection: mirror exactly those radios; no
                    // daypart rotation. An empty selection clears our Qobuz mirror.
                    if selection.isEmpty {
                        if let email = KeychainStore.load(key: "qobuz_email"), !email.isEmpty,
                           let pw = KeychainStore.load(key: "qobuz_password"), !pw.isEmpty {
                            await self.reconcileQobuzRadios(keepIDs: [], email: email, password: pw)
                        }
                        Log.info("AI radio auto-sync: geen radio's geselecteerd — Qobuz-mirror leeggemaakt.", category: .network)
                        didSync = true
                    } else {
                        let total = await self.syncSelectedRadiosToQobuz(selection)
                        didSync = total > 0
                        Log.info("AI radio auto-sync (selectie): \(total)/\(selection.count) geselecteerde radio('s) naar Qobuz", category: .network)
                    }
                } else {
                    // Legacy default (no selection saved yet): daypart rotation —
                    // ARTIST + the current daypart's category. Sync both without a
                    // per-call reconcile, then ONE scoped reconcile prunes the rest.
                    let hour = Calendar.current.component(.hour, from: Date())
                    let daypart = Self.currentDaypart(hour: hour)
                    let rotating = Self.daypartCategory(daypart)
                    let restrict = Self.daypartRestrictKeys(daypart)

                    var total = await self.syncRadiosToQobuz(category: .artist, reconcile: false)
                    total += await self.syncRadiosToQobuz(category: rotating, restrictKeys: restrict, reconcile: false)

                    if let email = KeychainStore.load(key: "qobuz_email"), !email.isEmpty,
                       let pw = KeychainStore.load(key: "qobuz_password"), !pw.isEmpty {
                        await self.reconcileQobuzRadios(keepCategories: [.artist, rotating], email: email, password: pw)
                    }
                    didSync = total > 0
                    Log.info("AI radio auto-sync (\(daypart.rawValue)): \(total) playlist(s) — artiest + \(rotating.rawValue) — naar Qobuz", category: .network)
                }
                // User-composed custom radios sync independently of the AI-radio
                // selection/daypart logic (own Qobuz name prefix + reconcile).
                if self.radioSyncEnabled, self.qobuzConfigured {
                    let n = await self.syncCustomRadiosToQobuz()
                    if n > 0 {
                        didSync = true
                        Log.info("Custom radio auto-sync: \(n) playlist(s) naar Qobuz", category: .network)
                    }
                    // Mirror the Ontdek batch into the discovery playlists. AFTER
                    // the reconcile above, which protects it by name/id but would
                    // otherwise race a just-created playlist.
                    _ = await self.syncDiscoveryPlaylistsToQobuz()
                }
                // Re-sync on the full cadence once it's working; retry sooner while
                // still warming up (library/features not ready yet, or no Qobuz).
                return didSync ? .completed : .retry(after: 15 * 60)
    }
}
