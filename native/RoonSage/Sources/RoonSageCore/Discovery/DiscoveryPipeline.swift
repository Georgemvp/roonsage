import AudioAnalysis
import Foundation

// MARK: - Discovery pipeline (orchestrator)
//
// Runs the digarr-style stages: Discover (producers) → merge by identity →
// Resolve (MusicBrainz validate/dedup + Qobuz album match) → Score (weighted
// composite + album modifier) → Filter (in-library / listened / blocked /
// cooldown / threshold) → return the scored, ordered set for the caller to Store.
// Pure of DB/UI: the caller (RoonClient+Discovery) assembles the inputs and
// persists the output.

/// A candidate as it flows through the pipeline, accumulating resolution + score.
struct WorkItem {
    var kind: RecommendationKind
    var artist: String
    var album: String?
    var year: Int?
    var genres: [String]
    var sources: [SourceRef]
    var artistMbid: String?
    var releaseGroupMbid: String?
    var qobuzAlbumID: String?
    var imageURL: String?
    var releaseDate: String?
    var gapPriority: Double?     // set by gap-fill; feeds the album modifier
    var popularity: Double?      // C2: 0…1 from Last.fm listeners (nil = no signal)

    var distinctSources: Int { Set(sources.map { $0.producer }).count }

    var meanSimilarity: Double {
        let vals = sources.map { $0.similarity ?? 0.5 }
        guard !vals.isEmpty else { return 0.5 }
        return vals.reduce(0, +) / Double(vals.count)
    }

    var meanAIConfidence: Double {
        let vals = sources.compactMap { $0.aiConfidence }
        guard !vals.isEmpty else { return 0.5 }
        return vals.reduce(0, +) / Double(vals.count)
    }
}

/// What a run produced, beyond the items themselves, so the caller can record
/// whether this batch is a full-strength result or a thin fallback.
struct RunOutcome {
    var items: [DatabaseManager.StoredRecommendation] = []
    /// Enabled producers that returned at least one candidate.
    var producersContributing: Int = 0
    var producersEnabled: Int = 0
    /// Items in the FINAL selection carrying at least one taste-seeded source.
    var personalisedItems: Int = 0

    /// A thin result — the batch is worth retrying sooner than the skip-guard's
    /// normal window. Three ways to get here, all meaning "this isn't what a
    /// healthy run looks like":
    ///  • nothing survived at all;
    ///  • the selection is pure chart filler (taste-seeded discovery produced
    ///    nothing, so the feed shows what's popular rather than what's yours);
    ///  • most enabled producers came back empty, which in practice means an
    ///    outage or an expired credential, not an absence of music.
    /// Without this, `shouldSkipRun` treats a degraded batch as a perfectly good
    /// one and freezes it for the full 6h — the failure mode that leaves the feed
    /// visibly stale after a transient outage.
    var degraded: Bool {
        guard !items.isEmpty else { return true }
        if personalisedItems == 0 { return true }
        return producersEnabled > 1 && producersContributing * 2 < producersEnabled
    }
}

struct DiscoveryPipeline {
    var producers: [DiscoveryProducer]
    var weights: ScoringWeights = .default
    /// Cap on candidates carried into MB resolution (bounds the 1.1s/req budget).
    var preResolveCap = 120
    /// After this many seconds of looking up names, go on with what is known, if that is enough to choose from.
    static let maxPerSeed = 2
    static let lookupPatience: TimeInterval = 240
    static let enoughResolved = 60
    /// How a fragment of an artist (or album) sounds against your taste, as a CLAP cosine; nil without a model.
    var sonicFit: (@Sendable (_ artist: String, _ album: String?) async -> Double?)?
    var sonicWeight = DiscoverySonicFit.rankWeight
    /// How many of the best-scoring candidates are listened to: each costs a Deezer lookup, a download and an embedding.
    static let sonicPool = 90
    /// The albums that are missing get this share of the places at most, new artists the rest.
    static let missingShare = 0.4
    /// A section with fewer fresh tips than this is filled up with the ones shown longest ago.
    static let minimumPerSection = 8

    func run(
        seeds: DiscoverySeeds,
        context: ProducerContext,
        qobuzCreds: (email: String, password: String)?,
        libraryGenres: Set<String>,
        genreVocabulary: Set<String> = [],
        feedbackGenreRates: [String: (approve: Double, strongNeg: Double)],
        producerReliability: [String: Double] = [:],
        adventurousness: Double = 0.35,
        filterContext: DiscoveryFilterContext,
        shown: [String: Date] = [:],
        listening: DiscoveryReason.Listening = .init(),
        maxItems: Int,
        now: Date
    ) async -> RunOutcome {
        func lastShown(_ it: WorkItem) -> Date? {
            DiscoveryKey.allKeys(kind: it.kind, artist: it.artist, album: it.album, artistMbid: it.artistMbid,
                                 releaseGroupMbid: it.releaseGroupMbid).compactMap { shown[$0] }.max()
        }
        func identityOK(_ it: WorkItem) -> Bool {
            // A score that can never trip the (score-dependent) threshold rule, so only the identity rules can fire.
            DiscoveryFilter.keep(kind: it.kind, artist: it.artist, album: it.album,
                                 dedupKey: DiscoveryKey.dedupKey(kind: it.kind, artist: it.artist, album: it.album,
                                                                 artistMbid: it.artistMbid, releaseGroupMbid: it.releaseGroupMbid),
                                 score: .greatestFiniteMagnitude, context: filterContext)
        }

        // 1. Discover — run every enabled producer concurrently.
        await context.musicBrainz.resetCache()
        let enabled = producers.filter { $0.isEnabled(context) }
        var raw: [Candidate] = []
        await withTaskGroup(of: [Candidate].self) { group in
            for p in enabled {
                group.addTask { await p.discover(seeds: seeds, context: context) }
            }
            for await c in group { raw.append(contentsOf: c) }
        }
        // Health of this run, carried through every early return below: a producer
        // "contributed" when at least one of its candidates reached the merge.
        var outcome = RunOutcome(producersContributing: Set(raw.map { $0.producer }).count,
                                 producersEnabled: enabled.count)
        guard !raw.isEmpty else { return outcome }

        // 2. Merge by pre-resolution identity so cross-producer agreement becomes
        //    the consensus signal, then keep `preResolveCap` of what isn't ruled out by
        //    name already, with a fair share for every producer.
        let merged = Self.fairShare(Self.merge(raw).filter(identityOK), cap: preResolveCap) { lastShown($0) != nil }

        // 3a. Resolve artists against MusicBrainz — drops names MB can't find
        //     (kills LLM hallucinations) and canonicalises for a second dedup.
        var resolved: [WorkItem] = []
        let lookupStarted = Date()
        var unanswered = merged
        for _ in 0..<2 {      // whoever got no answer because MusicBrainz was too busy gets a second chance
            let todo = unanswered
            unanswered = []
            for var item in todo {
                // On a busy day MusicBrainz takes seconds per name instead of one. The answers are kept, so
                // whoever is left out now costs nothing in the next round.
                if resolved.count >= Self.enoughResolved,
                   Date().timeIntervalSince(lookupStarted) > Self.lookupPatience { break }
                guard let match = await context.musicBrainz.resolveArtist(name: item.artist) else {
                    if !(await context.musicBrainz.hasAnswer(name: item.artist)) { unanswered.append(item) }
                    continue
                }
                item.artist = match.name
                item.artistMbid = match.mbid
                // Attach the artist's genres from MB's search tags (free — no extra
                // request) when the producers left the candidate genre-less, which is
                // almost always: the web/LB/AI producers emit bare artist/album names.
                // Without this, genreOverlap + feedbackBoost scoring get empty inputs
                // (dead no-ops) and the "Ontdek-inzichten" genre trend reads 0. Filter
                // the noisy folksonomy tags ("british", "1980s", "seen live") down to
                // real genres via the MB taxonomy; keep the top handful by vote count.
                // When the taxonomy isn't synced yet the vocabulary is empty — fall back
                // to the raw tags so the feature still populates rather than staying blank.
                if item.genres.isEmpty, !match.tags.isEmpty {
                    item.genres = Self.genresFromTags(match.tags, vocabulary: genreVocabulary)
                }
                resolved.append(item)
            }
        }
        Log.info("""
            Ontdekkingen: \(raw.count) kandidaten, \(merged.count) opgezocht, \(resolved.count) gevonden, \
            \(unanswered.count) zonder antwoord van MusicBrainz
            """, category: .roon)
        resolved = Self.rededupe(resolved)

        // 3a-ter. (PERF-M5) Drop identity-rejected candidates (in-library /
        // already-listened / permanently blocked / within reject cooldown) NOW —
        // right after MB canonicalisation gives us stable artist names — instead of
        // only after the album/cover resolution below. None of these rules depend on
        // the release-group MBID (3a-bis), the Qobuz album id (3b), or cover art
        // (3c), so resolving all of that for a candidate that's guaranteed to
        // be filtered just burns MB/Qobuz round-trips and wall-clock. Seeds are drawn
        // from top/liked/watchlisted artists, so a meaningful fraction of resolved
        // candidates ARE already-owned by construction (gap-fill's whole job is
        // proposing albums by owned artists). Correctness is unchanged: the final
        // Score/Filter step re-applies the full rule set with the fully-resolved
        // dedup key, so a cooldown/block that only becomes keyable once 3a-bis sets
        // the release-group MBID is still caught there — this early pass can only
        // drop a strict subset (identity signals that don't need later resolution).
        resolved = resolved.filter(identityOK)
        guard !resolved.isEmpty else { return outcome }

        // 3a-bis. Validate `.album` candidates that carry no release-group MBID —
        // i.e. ai-picks, where an LLM names album titles freely and can hallucinate
        // a plausible title for a real artist (gap-fill / release-radar always set a
        // MBID from MB's own discography, so they skip this). Match the title against
        // the artist's real MB studio discography; on a hit, attach the MBID —
        // upgrading it to a verified album that also earns a real Cover Art Archive
        // cover in step 7. Titles matching neither here nor on Qobuz (3b) are dropped
        // in 3b-drop as likely hallucinations.
        for idx in resolved.indices {
            guard resolved[idx].kind == .album, resolved[idx].releaseGroupMbid == nil,
                  let mbid = resolved[idx].artistMbid, !mbid.isEmpty,
                  let title = resolved[idx].album else { continue }
            let disco = await context.musicBrainz.studioAlbums(artistMbid: mbid)
            guard let hit = disco.first(where: { AlbumEdition.same($0.title, title) }) else { continue }
            resolved[idx].releaseGroupMbid = hit.mbid
            if resolved[idx].year == nil { resolved[idx].year = hit.year }
        }

        // 3b. Resolve album-kind items to a playable Qobuz album (one login).
        if let creds = qobuzCreds {
            let wants = resolved.enumerated().compactMap { idx, it -> (key: String, artist: String, album: String)? in
                guard it.kind == .album, let alb = it.album, it.qobuzAlbumID == nil else { return nil }
                return (key: String(idx), artist: it.artist, album: alb)
            }
            if !wants.isEmpty {
                let hits = await QobuzClient.shared.resolveAlbums(wants, email: creds.email, password: creds.password)
                for (keyStr, album) in hits {
                    guard let idx = Int(keyStr), resolved.indices.contains(idx) else { continue }
                    resolved[idx].qobuzAlbumID = album.id
                    resolved[idx].imageURL = album.coverURL?.absoluteString ?? resolved[idx].imageURL
                    resolved[idx].releaseDate = album.releaseDate ?? resolved[idx].releaseDate
                    if resolved[idx].year == nil, let d = album.releaseDate, let y = Int(d.prefix(4)) {
                        resolved[idx].year = y
                    }
                }
            }
        }

        // 3b-drop. Remove `.album` candidates that resolved on NEITHER Qobuz (3b)
        // NOR MusicBrainz (3a-bis) — an unverifiable album title, i.e. a likely
        // ai-picks hallucination (real artist + invented album). gap-fill /
        // release-radar albums always carry an MB release-group MBID, so they're
        // never dropped; `.artist`-kind items are untouched. This is what stops a
        // non-existent album from reaching the feed with a "Niet op Qobuz gevonden"
        // flag instead of being suppressed.
        resolved.removeAll { it in
            it.kind == .album
                && (it.qobuzAlbumID?.isEmpty ?? true)
                && (it.releaseGroupMbid?.isEmpty ?? true)
        }

        // 3c. Backfill a representative Qobuz cover for `.artist`-kind items still
        // missing art (they never had a specific album to resolve, so the artist's
        // own cover is an honest stand-in). NOT applied to `.album`-kind items: for
        // an album, a different-release cover of the same artist is misleading, so
        // an album that resolved on neither Qobuz (3b) nor the Cover Art Archive (step 7)
        // falls through to the placeholder icon instead.
        if let creds = qobuzCreds {
            let coverWants = resolved.enumerated().compactMap { idx, it -> (key: String, artist: String)? in
                guard it.kind == .artist, it.imageURL == nil else { return nil }
                return (key: String(idx), artist: it.artist)
            }
            if !coverWants.isEmpty {
                let covers = await QobuzClient.shared.resolveArtistCovers(coverWants, email: creds.email, password: creds.password)
                for (keyStr, url) in covers {
                    guard let idx = Int(keyStr), resolved.indices.contains(idx) else { continue }
                    resolved[idx].imageURL = url.absoluteString
                }
            }
        }

        // 3e. C2: attach a popularity signal from Last.fm listeners, when
        // configured, now scoped to candidates that can actually survive filtering.
        // Bounded + graceful — no Last.fm (or a failed call) leaves `popularity`
        // nil, so scoring behaves exactly as before this feature.
        if let creds = context.lastfm {
            resolved = await attachPopularity(resolved, apiKey: creds.apiKey)
        }

        // 4. Score → 5. Filter.
        var scored: [Scored] = []
        for it in resolved {
            var comps = ScoreComponents()
            comps.consensus = DiscoveryScoring.consensus(distinctSources: it.distinctSources)
            comps.similarity = it.meanSimilarity
            comps.genreOverlap = DiscoveryScoring.genreOverlap(candidateGenres: it.genres, libraryGenres: libraryGenres)
            comps.aiConfidence = it.meanAIConfidence
            comps.feedbackBoost = DiscoveryScoring.feedbackBoost(candidateGenres: it.genres, rates: feedbackGenreRates)
            comps.popularity = it.popularity ?? 0   // stored for transparency (weight is 0 in the composite)
            let base = DiscoveryScoring.weightedScore(weights, comps)

            var finalScore: Double
            if it.kind == .album {
                let recency = DiscoveryScoring.recency(releaseDate: it.releaseDate, now: now)
                finalScore = DiscoveryScoring.applyAlbumModifier(
                    base: base, recency: recency, popularity: nil, gapPriority: it.gapPriority)
                comps.albumModifier = finalScore - base
            } else {
                finalScore = base
            }

            // C2 (dial-aware popularity) + C3 (per-producer reliability): bounded
            // post-adjustments that only re-rank within the base composite's ballpark.
            let popNudge = DiscoveryScoring.popularityNudge(popularity: it.popularity, adventurousness: adventurousness)
            let relNudge = DiscoveryScoring.producerReliabilityNudge(
                producers: it.sources.map { $0.producer }, reliabilities: producerReliability)

            let dedup = DiscoveryKey.dedupKey(kind: it.kind, artist: it.artist, album: it.album,
                                              artistMbid: it.artistMbid, releaseGroupMbid: it.releaseGroupMbid)
            // Daily jitter (≤0.05): the skip-guard lets a scheduled run through
            // after 6h, but with unchanged taste every input to the score is
            // identical too — so the run reproduced the previous ordering almost
            // exactly and the feed read as frozen. Keying a tiny lift on the UTC
            // day rotates near-ties across days while keeping a single day's batch
            // fully reproducible.
            let jitter = DiscoveryScoring.dailyJitter(dedupKey: dedup, dayKey: DiscoveryScoring.dayKey(now))
            finalScore = min(max(finalScore + popNudge + relNudge + jitter, 0), 1)
            guard DiscoveryFilter.keep(kind: it.kind, artist: it.artist, album: it.album,
                                       dedupKey: dedup, score: finalScore, context: filterContext) else { continue }
            let section: RecommendationSection = it.kind == .album && filterContext.knows(artist: it.artist) ? .missing : .new
            scored.append(Scored(item: it, score: finalScore, comps: comps, dedup: dedup, section: section, lastShown: lastShown(it)))
        }

        // 6. Listen: order on how it sounds. After the filter, so only candidates that can be shown are downloaded.
        //    What turns out to sound like nothing you play falls below the bar after all.
        scored = await listen(to: scored).filter { $0.score >= filterContext.scoreThreshold }

        // 7. Choose, then look up what only the chosen ones need: an album to start with, and the cover.
        var selected = await chooseWithAlbums(scored, maxItems: maxItems, context: context)
        // The REAL cover from the Cover Art Archive, by release-group MBID. Never another cover of the same artist: for an
        // album that reads as wrong art. Only fills art, not playability; the qobuzAlbumID stays nil.
        for idx in selected.indices {
            let it = selected[idx].item
            guard it.imageURL == nil, let album = it.album, let rg = it.releaseGroupMbid, !rg.isEmpty else { continue }
            var cover = await context.musicBrainz.coverArt(releaseGroupMbid: rg)
            if cover == nil { cover = await RelatedArtistsClient.shared.albumCover(artist: it.artist, album: album) }
            selected[idx].item.imageURL = cover?.absoluteString
        }

        outcome.personalisedItems = selected.filter { !Self.isGeneric(sources: $0.item.sources) }.count
        outcome.items = selected.map { entry in
            DatabaseManager.StoredRecommendation(
                kind: entry.item.kind, artist: entry.item.artist, artistMbid: entry.item.artistMbid,
                album: entry.item.album, releaseGroupMbid: entry.item.releaseGroupMbid, year: entry.item.year,
                qobuzAlbumID: entry.item.qobuzAlbumID, imageURL: entry.item.imageURL, score: entry.score,
                components: entry.comps, sources: entry.item.sources, genres: entry.item.genres, dedupKey: entry.dedup,
                section: entry.section,
                explanation: DiscoveryReason.text(kind: entry.item.kind, artist: entry.item.artist, sources: entry.item.sources,
                                                  soundsFamiliar: entry.soundsFamiliar, listening: listening))
        }
        return outcome
    }

    /// A candidate with everything the choice depends on.
    struct Scored {
        var item: WorkItem
        var score: Double
        var comps = ScoreComponents()
        var dedup: String
        var section: RecommendationSection
        var lastShown: Date?
        var soundsFamiliar = false
    }

    // MARK: - Listening

    private func listen(to all: [Scored]) async -> [Scored] {
        guard let sonicFit else { return all }
        var out = all.sorted { $0.score > $1.score }
        let heard = min(Self.sonicPool, out.count)
        for i in 0..<heard { out[i].comps.sonicFit = await sonicFit(out[i].item.artist, out[i].item.album) }
        let ranks = DiscoverySonicFit.ranks(out.map(\.comps.sonicFit))
        for i in out.indices {
            guard let rank = ranks[i] else { continue }
            out[i].score = min(max(out[i].score + sonicWeight * (2 * rank - 1), 0), 1)
            out[i].soundsFamiliar = rank >= DiscoverySonicFit.familiarRank
        }
        Log.info("Ontdekkingen: \(out.filter { $0.comps.sonicFit != nil }.count) van \(heard) kandidaten beluisterd", category: .roon)
        return out
    }

    // MARK: - Choosing

    /// Pick the batch: every section its share, one tip per artist, nothing you saw lately while there is something new.
    static func select(_ scored: [Scored], maxItems: Int, minimum: Int = minimumPerSection) -> [Scored] {
        let sorted = scored.sorted { $0.score != $1.score ? $0.score > $1.score : $0.dedup < $1.dedup }
        func fill(_ section: RecommendationSection, _ limit: Int) -> [Scored] {
            var artists = Set<String>()
            // Fresh before seen, whatever the score, so that a fresh tip isn't dropped for a seen one by the same artist.
            let mine = sorted.filter { $0.section == section }
            let unique = (mine.filter { $0.lastShown == nil } + mine.filter { $0.lastShown != nil })
                .filter { artists.insert($0.item.artist.lowercased()).inserted }
            func mmr(_ items: [Scored], _ n: Int) -> [Scored] {
                // Relevance stays dominant (λ high); this only breaks up clusters of one genre.
                DiscoveryRerank.mmr(items, limit: n, relevance: { $0.score }, artist: { $0.item.artist }, genres: { $0.item.genres })
            }
            // Taste-seeded candidates are filled first, and generic (chart) ones only top up
            // whatever slots are left. A weight can't guarantee this — a globally huge chart
            // artist scores well on consensus AND popularity.
            let (fresh, more) = perSeed(unique.filter { $0.lastShown == nil })
            var out = mmr(fresh.filter { !isGeneric(sources: $0.item.sources) }, limit)
            out += mmr(fresh.filter { isGeneric(sources: $0.item.sources) }, limit - out.count)
            let seen = unique.filter { $0.lastShown != nil }.sorted { ($0.lastShown ?? .now) < ($1.lastShown ?? .now) }
            return out + (more + seen).prefix(max(0, min(minimum, limit) - out.count))
        }
        let missing = fill(.missing, Int((Double(maxItems) * missingShare).rounded()))
        let new = fill(.new, maxItems - missing.count)
        // Too few new artists leaves room for more missing albums.
        return new + (new.count + missing.count < maxItems ? fill(.missing, maxItems - new.count) : missing)
    }

    /// At most `maxPerSeed` tips that hang on one and the same artist: five neighbours of Eric Carmen are one idea, not five.
    /// Returns what fits, and the rest. Expects the best first.
    static func perSeed(_ items: [Scored]) -> (within: [Scored], rest: [Scored]) {
        var used: [String: Int] = [:]
        var within: [Scored] = [], rest: [Scored] = []
        for it in items {
            let seeds = Set(it.item.sources.flatMap { $0.seeds ?? [] }.map { $0.lowercased() })
            guard seeds.isEmpty || seeds.contains(where: { used[$0, default: 0] < maxPerSeed }) else { rest.append(it); continue }
            for s in seeds { used[s, default: 0] += 1 }
            within.append(it)
        }
        return (within, rest)
    }

    /// Keep `cap` candidates, taking turns between the producers. Sorted on similarity alone, a producer without one (the
    /// AI) or with a modest fixed one always came last, and with more candidates than places none of its tips were ever
    /// shown. What several producers agree on goes first, what was shown lately goes last.
    static func fairShare(_ items: [WorkItem], cap: Int, seen: (WorkItem) -> Bool) -> [WorkItem] {
        func strength(_ it: WorkItem) -> Double { max(it.meanSimilarity, it.sources.compactMap(\.aiConfidence).max() ?? 0) }
        func key(_ it: WorkItem) -> String { preKey(kind: it.kind, artist: it.artist, album: it.album) }
        func ordered(_ list: [WorkItem]) -> [WorkItem] {
            let sorted = list.sorted { strength($0) != strength($1) ? strength($0) > strength($1) : key($0) < key($1) }
            var out = sorted.filter { $0.distinctSources > 1 }
            var queues = Dictionary(grouping: sorted.filter { $0.distinctSources <= 1 }) { $0.sources.first?.producer ?? "" }
                .sorted { $0.key < $1.key }.map { $0.value[...] }
            while queues.contains(where: { !$0.isEmpty }) {
                for i in queues.indices { if let next = queues[i].popFirst() { out.append(next) } }
            }
            return out
        }
        return Array((ordered(items.filter { !seen($0) }) + ordered(items.filter(seen))).prefix(cap))
    }

    /// Choose, and give every new artist an album to start with: the studio album that most people love. An artist without
    /// one (a studio project, a cover band) makes place for the next.
    private func chooseWithAlbums(_ scored: [Scored], maxItems: Int, context: ProducerContext) async -> [Scored] {
        var pool = scored
        var starters: [String: MusicBrainzDiscoveryClient.MBReleaseGroup] = [:]
        var asked = Set<String>()
        var chosen: [Scored] = []
        for _ in 0..<5 {
            chosen = Self.select(pool, maxItems: maxItems)
            for i in chosen.indices where chosen[i].item.kind == .artist && chosen[i].item.album == nil {
                guard let mbid = chosen[i].item.artistMbid, !mbid.isEmpty else { continue }
                if asked.insert(mbid).inserted {
                    let albums = await context.musicBrainz.studioAlbums(artistMbid: mbid)
                    let order = await GapFillProducer.lovedOrder(albums, artist: chosen[i].item.artist, artistMbid: mbid, context: context)
                    starters[mbid] = GapFillProducer.mostLoved(albums, order: order).first
                }
                guard let album = starters[mbid] else { continue }
                chosen[i].item.album = album.title
                chosen[i].item.releaseGroupMbid = album.mbid
                chosen[i].item.year = album.year
            }
            let bare = Set(chosen.filter { $0.item.kind == .artist && $0.item.album == nil }.map(\.dedup))
            // Half of them without an album is MusicBrainz not answering, not half of them having none.
            guard !bare.isEmpty, bare.count * 2 < chosen.count else { break }
            pool.removeAll { bare.contains($0.dedup) }
        }
        return chosen
    }

    // MARK: - Popularity (C2)

    /// Cap on how many unique artists get a Last.fm listener lookup per run — a
    /// generous ceiling over a normal resolved set, so it's a real bound (logged
    /// when hit) rather than a silent truncation.
    static let popularityFetchCap = 120

    /// Fill each item's `popularity` (0…1) from its artist's Last.fm listener count.
    /// Fetches unique artists with bounded concurrency (polite to Last.fm's rate
    /// limit); any artist that fails to resolve simply keeps `popularity == nil`.
    private func attachPopularity(_ items: [WorkItem], apiKey: String) async -> [WorkItem] {
        var uniqueArtists = [String]()
        var seen = Set<String>()
        for it in items where seen.insert(it.artist.lowercased()).inserted {
            uniqueArtists.append(it.artist)
        }
        if uniqueArtists.count > Self.popularityFetchCap {
            Log.info("Ontdekkingen: popularity-lookup begrensd tot \(Self.popularityFetchCap) van \(uniqueArtists.count) artiesten", category: .roon)
            uniqueArtists = Array(uniqueArtists.prefix(Self.popularityFetchCap))
        }
        guard !uniqueArtists.isEmpty else { return items }

        // Bounded concurrency (≤5 in flight) so a large set doesn't hammer Last.fm.
        var byArtist: [String: Double] = [:]
        let maxConcurrent = 5
        await withTaskGroup(of: (String, Int?).self) { group in
            var iterator = uniqueArtists.makeIterator()
            func addNext() {
                guard let a = iterator.next() else { return }
                group.addTask { (a, await LastfmClient.shared.getArtistListeners(artist: a, apiKey: apiKey)) }
            }
            for _ in 0..<min(maxConcurrent, uniqueArtists.count) { addNext() }
            for await (artist, listeners) in group {
                if let pop = DiscoveryScoring.popularity(listeners: listeners) {
                    byArtist[artist.lowercased()] = pop
                }
                addNext()
            }
        }
        guard !byArtist.isEmpty else { return items }
        return items.map { var it = $0; it.popularity = byArtist[it.artist.lowercased()]; return it }
    }

    // MARK: - Relevance tiers (personalised above generic)

    /// Producers that do NOT seed from your taste — their candidates would be the
    /// same for any user. `charts` is Last.fm's global chart ("No taste seed —
    /// pure zeitgeist", ChartsProducer.swift); `dataset` is listed because it
    /// demonstrably leaked a global-popularity list into the feed, which is why it
    /// was disabled on 2026-08-07 (see `tasteSignature` above) — classifying it
    /// here means re-enabling it can't silently push personalised picks aside.
    static let genericProducers: Set<String> = ["charts", "dataset"]

    /// An item is generic only when EVERY producer that surfaced it is generic.
    /// One personalised source is enough for the top tier: it means at least one
    /// route out of your own library reached this candidate. No sources at all
    /// (not reachable via `merge`, which always attaches one) counts as
    /// personalised so an unexpected shape can never be demoted silently.
    static func isGeneric(sources: [SourceRef]) -> Bool {
        guard !sources.isEmpty else { return false }
        return sources.allSatisfy { genericProducers.contains($0.producer) }
    }

    // MARK: - Merge helpers

    /// Group raw candidates by pre-resolution identity (kind + normalized artist +
    /// normalized album), unioning their sources/genres so a candidate found by
    /// several producers carries one SourceRef per producer.
    static func merge(_ candidates: [Candidate]) -> [WorkItem] {
        var byKey: [String: WorkItem] = [:]
        for c in candidates {
            let key = preKey(kind: c.kind, artist: c.artist, album: c.album)
            let src = SourceRef(producer: c.producer, similarity: c.similarity,
                                aiConfidence: c.aiConfidence, url: c.sourceURL,
                                seeds: c.seeds.isEmpty ? nil : c.seeds, relation: c.relation)
            if var item = byKey[key] {
                if !item.sources.contains(where: { $0.producer == c.producer }) { item.sources.append(src) }
                item.genres = Array(Set(item.genres + c.genres))
                item.artistMbid = item.artistMbid ?? c.artistMbid
                item.releaseGroupMbid = item.releaseGroupMbid ?? c.releaseGroupMbid
                item.year = item.year ?? c.year
                item.gapPriority = item.gapPriority ?? c.gapPriority
                byKey[key] = item
            } else {
                byKey[key] = WorkItem(
                    kind: c.kind, artist: c.artist, album: c.album, year: c.year, genres: c.genres,
                    sources: [src], artistMbid: c.artistMbid, releaseGroupMbid: c.releaseGroupMbid,
                    qobuzAlbumID: nil, imageURL: nil, releaseDate: nil, gapPriority: c.gapPriority)
            }
        }
        return Array(byKey.values)
    }

    /// Second dedup after MB canonicalisation, keyed on the resolved MBID/RG so two
    /// producers' different spellings of the same artist collapse into one item.
    static func rededupe(_ items: [WorkItem]) -> [WorkItem] {
        var byKey: [String: WorkItem] = [:]
        for it in items {
            let key = DiscoveryKey.dedupKey(kind: it.kind, artist: it.artist, album: it.album,
                                            artistMbid: it.artistMbid, releaseGroupMbid: it.releaseGroupMbid)
            if var existing = byKey[key] {
                for s in it.sources where !existing.sources.contains(where: { $0.producer == s.producer }) {
                    existing.sources.append(s)
                }
                existing.genres = Array(Set(existing.genres + it.genres))
                existing.gapPriority = existing.gapPriority ?? it.gapPriority
                byKey[key] = existing
            } else {
                byKey[key] = it
            }
        }
        return Array(byKey.values)
    }

    /// Distil an artist's MB folksonomy tags down to real genres: keep only tags
    /// present in the MB genre `vocabulary` (drops "british"/"1980s"/"seen live"),
    /// preserving the vote-ranked order, and cap at 6. When the vocabulary is empty
    /// (taxonomy not synced yet) fall back to the raw tags so genres still populate
    /// rather than staying blank. Pure — unit-tested in DiscoveryPipelineTests.
    static func genresFromTags(_ tags: [String], vocabulary: Set<String>) -> [String] {
        let genres = vocabulary.isEmpty ? tags : tags.filter { vocabulary.contains($0) }
        return Array(genres.prefix(6))
    }

    static func preKey(kind: RecommendationKind, artist: String, album: String?) -> String {
        let a = TrackIdentity.normalise(artist)
        let al = TrackIdentity.normalise(album ?? "")
        return "\(kind.rawValue)|\(a)|\(al)"
    }

    // MARK: - Skip-if-unchanged guard (scheduler cost control)

    /// A stable signature over exactly the seeds that can change producer output
    /// — top-played, liked, disliked artists and the watchlist. Each list is
    /// reduced to a lowercased Set before hashing, so re-ranking within an
    /// unchanged set (e.g. play-count shuffling the top-artists order) does NOT
    /// flip the signature — only an actual membership change does.
    /// `producers` is the set of producer ids that will actually run. It belongs in
    /// the signature because the skip-guard's real question is "could this run
    /// produce something different?", and taste is only half of that: on
    /// 2026-08-07 `DatasetProducer` was disabled to stop a global-popularity list
    /// leaking into recommendations, and because taste hadn't moved, BOTH the
    /// scheduled and the manual run skipped — leaving the batch full of exactly
    /// the items the change was meant to remove. Any enable/disable now forces a
    /// rebuild.
    static func tasteSignature(topArtists: [String], liked: [String], disliked: [String],
                               watchlist: [String], producers: [String] = []) -> String {
        func norm(_ xs: [String]) -> String {
            Set(xs.map { $0.lowercased().trimmingCharacters(in: .whitespaces) }).sorted().joined(separator: ",")
        }
        let parts = [norm(topArtists), norm(liked), norm(disliked), norm(watchlist), norm(producers)]
        return String(RoonClient.seed64(parts.joined(separator: "|")))
    }

    /// Whether a run can be skipped: the taste signature matches the last stored
    /// batch's AND that batch is still fresh enough for this trigger kind. A
    /// scheduled run tolerates a longer window (external sources like charts/
    /// new-releases drift on their own even with unchanged taste, so scheduled
    /// runs still refresh periodically) than a manual "Ververs" tap, which mainly
    /// guards against re-running the full MB/LLM-costed pipeline for impatient
    /// repeat taps that reflect no actual change. A taste change always forces a
    /// run, regardless of how recent the last one was. Pure — no clock/DB reads,
    /// so it's directly unit-testable.
    ///
    /// `lastBatchDegraded` shortens the window sixfold. The window's whole premise
    /// is "the last batch is still good, so don't pay for another run" — which is
    /// false when that batch was a thin fallback (`RunOutcome.degraded`). A
    /// producer outage or an expired credential would otherwise be frozen into the
    /// feed for the full 6h, long after the cause cleared. Shorter, not zero: a
    /// degraded run must still not become a retry loop.
    static func shouldSkipRun(trigger: String, tasteSig: String, lastBatchSig: String?,
                              lastBatchCreatedAt: Date?, lastBatchDegraded: Bool = false,
                              now: Date) -> Bool {
        guard let lastBatchSig, lastBatchSig == tasteSig, let lastBatchCreatedAt else { return false }
        let age = now.timeIntervalSince(lastBatchCreatedAt)
        let base: TimeInterval = trigger == "manual" ? 30 * 60 : 6 * 60 * 60
        let minInterval = lastBatchDegraded ? base / 6 : base
        return age >= 0 && age < minInterval
    }
}
