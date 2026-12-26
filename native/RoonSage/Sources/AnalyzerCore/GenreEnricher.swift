import Foundation

public struct EnrichProgress: Sendable {
    public var enriched: Int    // tracks that got ≥1 MusicBrainz genre
    public var checked: Int     // tracks looked up (incl. fruitless)
    public var albums: Int      // albums processed this run
    public var total: Int
}

/// Enriches analyzed tracks with MusicBrainz genres and builds the genre
/// hierarchy, all analyzer-side. Album-level matching (one release lookup per
/// album), recording-level fallback for album-less tracks, then a taxonomy pass
/// that resolves parent genres for the vocabulary the library actually uses.
///
/// Resumable: only un-enriched rows (`mb_checked_at IS NULL`) are queried, so an
/// interrupted run continues where it left off. Rate limiting lives in
/// `ProviderGate` (~1 req/s), so this worker can fire requests back-to-back.
/// A row is stamped only after a real answer (`LookupRun`).
public final class GenreEnricher {
    private let store: FeatureStore
    private let client: MusicBrainzClient
    private let albumBatch: Int
    private let cancelled = AtomicFlag(false)
    /// Replaces the waiting between attempts in tests.
    var pause: (@Sendable (TimeInterval) async -> Void)?

    public init(store: FeatureStore, client: MusicBrainzClient = .shared, albumBatch: Int = 50) {
        self.store = store
        self.client = client
        self.albumBatch = max(1, albumBatch)
    }

    public func cancel() { cancelled.set(true) }

    /// False when MusicBrainz stopped answering: the untouched rows still need a later run.
    @discardableResult
    public func run(onProgress: @escaping @Sendable (EnrichProgress) -> Void) async -> Bool {
        cancelled.set(false)
        let total = store.count()
        guard total > 0 else { return true }
        let lookups = LookupRun(service: MusicBrainzClient.service, gate: client.gate, cancelled: cancelled, pause: pause)
        let client = client
        // Groups that got no answer, or whose write failed, stay selectable. Without this list they would come back
        // in the next batch for ever.
        var skipped = Set<String>()
        var albumsDone = 0
        var enrichedCount = store.mbEnrichedCount()
        var checkedCount = store.mbCheckedCount()
        var lastReport = Date.distantPast

        func report(force: Bool = false) {
            let now = Date()
            guard force || now.timeIntervalSince(lastReport) >= 0.25 else { return }
            lastReport = now
            onProgress(EnrichProgress(enriched: min(enrichedCount, total), checked: min(checkedCount, total),
                                      albums: albumsDone, total: total))
        }
        report(force: true)

        // Phase A — album-level enrichment (the bulk; one MB lookup per album).
        while !cancelled.get(), !lookups.isDown {
            let albums = store.albumsNeedingMBGenres(limit: albumBatch + skipped.count)
                .filter { !skipped.contains("\($0.artist)\u{1f}\($0.album)") }.prefix(albumBatch)
            if albums.isEmpty { break }
            for group in albums {
                if cancelled.get() || lookups.isDown { break }
                let answer = await lookups.ask {
                    try await client.genresForAlbum(artist: group.artist, album: group.album)
                }
                guard let genres = answer, AnalyzerIssues.shared.write("MB genres \(group.artist) - \(group.album)", {
                    try store.setMBGenres(matchKeys: group.matchKeys, genres: genres, checkedAt: Self.now())
                }) else { skipped.insert("\(group.artist)\u{1f}\(group.album)"); continue }
                if !genres.isEmpty { enrichedCount += group.matchKeys.count }
                checkedCount += group.matchKeys.count
                albumsDone += 1
                report()
            }
        }

        // Phase B — recording-level fallback for tracks with no album (singles,
        // compilations the album lookup couldn't resolve).
        skipped.removeAll()
        while !cancelled.get(), !lookups.isDown {
            let tracks = store.tracksNeedingMBGenres(limit: albumBatch + skipped.count)
                .filter { !skipped.contains($0.matchKey) }.prefix(albumBatch)
            if tracks.isEmpty { break }
            for t in tracks {
                if cancelled.get() || lookups.isDown { break }
                let artist = t.artist ?? "", title = t.title ?? ""
                let answer = await lookups.ask { try await client.genresForTrack(artist: artist, title: title) }
                guard let genres = answer, AnalyzerIssues.shared.write("MB track genre \(t.matchKey)", {
                    try store.setMBGenres(matchKeys: [t.matchKey], genres: genres, checkedAt: Self.now())
                }) else { skipped.insert(t.matchKey); continue }
                if !genres.isEmpty { enrichedCount += 1 }
                checkedCount += 1
                report()
            }
        }

        // Phase B2 — artist-level fallback for tracks the album + recording passes
        // left genre-less.
        skipped.removeAll()
        while !cancelled.get(), !lookups.isDown {
            let artists = store.artistsNeedingMBGenres(limit: albumBatch + skipped.count)
                .filter { !skipped.contains($0.artist) }.prefix(albumBatch)
            if artists.isEmpty { break }
            for group in artists {
                if cancelled.get() || lookups.isDown { break }
                let answer = await lookups.ask { try await client.genresForArtist(artist: group.artist) }
                guard let genres = answer, AnalyzerIssues.shared.write("MB artist genre \(group.artist)", {
                    try store.setArtistMBGenres(matchKeys: group.matchKeys, genres: genres, checkedAt: Self.now())
                }) else { skipped.insert(group.artist); continue }
                if !genres.isEmpty { enrichedCount += group.matchKeys.count }
                albumsDone += 1
                report()
            }
        }

        // Phase C — genre hierarchy for the vocabulary in use.
        if !lookups.isDown {
            await buildTaxonomy {
                albumsDone += 1
                report()
            }
        }
        onProgress(EnrichProgress(enriched: store.mbEnrichedCount(), checked: store.mbCheckedCount(),
                                  albums: albumsDone, total: total))
        return !lookups.isDown
    }

    /// Resolve parent ("subgenre of") relations for the genres this library uses.
    /// The full ~2000-genre vocabulary is fetched once (name→MBID, cached in the
    /// taxonomy table); per-genre relation lookups run only for in-use genres, and
    /// only those not yet resolved. Roots are stamped with "" so they aren't
    /// re-queried. If MB exposes no relations, parents simply stay flat.
    func buildTaxonomy(onStep: (() -> Void)? = nil) async {
        let inUse = store.genresInUse()
        guard !inUse.isEmpty else { return }

        // Fetch the controlled vocabulary once — but only trust a cached copy when a
        // prior run fetched it COMPLETELY. A partial fetch (transient MB/network
        // failure mid-pagination) must be retried: otherwise genres on the
        // not-yet-fetched pages look like free-text tags and get stamped as false
        // roots forever, silently corrupting parent filters and the genre tree.
        if !store.taxonomyComplete() {
            let vocab = await client.allGenres()
            if !vocab.nodes.isEmpty {
                AnalyzerIssues.shared.write("MB-taxonomie") { try store.upsertGenres(vocab.nodes) }
            }
            guard vocab.complete else { return }   // incomplete — retry on the next run
            AnalyzerIssues.shared.write("MB-roots reset") { try store.resetProvisionalRoots() }
            AnalyzerIssues.shared.write("MB-taxonomie compleet") { try store.markTaxonomyComplete() }
        }

        var consecutiveNil = 0
        for g in store.unresolvedParentGenres(inUse) {
            if cancelled.get() { break }
            guard let mbid = store.genreMBID(g) else {
                AnalyzerIssues.shared.write("MB-parent \(g)") { try store.setGenreParent(genre: g, parent: "") }
                onStep?()
                continue
            }
            if let parents = await client.parentGenres(mbid: mbid) {
                consecutiveNil = 0
                AnalyzerIssues.shared.write("MB-parent \(g)") { try store.setGenreParent(genre: g, parent: parents.first ?? "") }
                onStep?()
            } else {
                consecutiveNil += 1
                onStep?()
                if consecutiveNil >= 3 { break }
            }
        }
    }

    private static func now() -> String { ISO8601DateFormatter().string(from: Date()) }
}
