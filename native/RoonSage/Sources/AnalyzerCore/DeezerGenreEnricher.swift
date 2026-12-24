import Foundation

public struct DeezerGenreProgress: Sendable {
    public var enriched: Int    // tracks that got ≥1 Deezer genre
    public var checked: Int     // tracks looked up (incl. fruitless)
    public var albums: Int      // albums processed this run
    public var total: Int
}

/// Backfills owned tracks' genres from Deezer's album-detail endpoint — a
/// second signal alongside MusicBrainz (`GenreEnricher`), whose per-release
/// genre coverage is sparse. One track search per album (to resolve a Deezer
/// album id, since Deezer's search only takes artist+track) followed by one
/// album-detail lookup; every track on the album is stamped in one write.
/// Memoized per album id within a run (the group-by-album query already
/// prevents repeats, but a defensive cache costs nothing). Resumable via
/// `deezer_genre_checked_at`, like the other enrichers, and stamped only after a
/// real answer (`LookupRun`).
public final class DeezerGenreEnricher {
    private let store: FeatureStore
    private let client: DeezerClient
    private let albumBatch: Int
    private let cancelled = AtomicFlag(false)
    /// Replaces the waiting between attempts in tests.
    var pause: (@Sendable (TimeInterval) async -> Void)?
    private var genreCache: [Int: [String]] = [:]

    public init(store: FeatureStore, client: DeezerClient = .shared, albumBatch: Int = 50) {
        self.store = store
        self.client = client
        self.albumBatch = max(1, albumBatch)
    }

    public func cancel() { cancelled.set(true) }

    /// False when Deezer stopped answering: the untouched rows still need a later run.
    @discardableResult
    public func run(onProgress: @escaping @Sendable (DeezerGenreProgress) -> Void) async -> Bool {
        cancelled.set(false)
        let total = store.count()
        guard total > 0 else { return true }
        let lookups = LookupRun(service: DeezerClient.service, gate: client.gate, cancelled: cancelled, pause: pause)
        let client = client
        var skipped = Set<String>()   // no answer or failed write, see GenreEnricher
        var albumsDone = 0
        var enrichedCount = store.deezerGenreEnrichedCount()
        var checkedCount = store.deezerGenreCheckedCount()
        var lastReport = Date.distantPast

        while !cancelled.get(), !lookups.isDown {
            let groups = store.albumsNeedingDeezerGenre(limit: albumBatch + skipped.count)
                .filter { !skipped.contains("\($0.artist)\u{1f}\($0.album)") }.prefix(albumBatch)
            if groups.isEmpty { break }
            for g in groups {
                if cancelled.get() || lookups.isDown { break }
                let key = "\(g.artist)\u{1f}\(g.album)"
                guard let albumID = await lookups.ask({
                    try await client.trackAlbumID(artist: g.artist, title: g.sampleTitle)
                }) else { skipped.insert(key); continue }
                var genres: [String] = []
                if let albumID {
                    if let cached = genreCache[albumID] {
                        genres = cached
                    } else {
                        guard let answer = await lookups.ask({ try await client.albumGenres(albumID: albumID) })
                        else { skipped.insert(key); continue }
                        genres = answer ?? []
                        genreCache[albumID] = genres
                    }
                }
                guard AnalyzerIssues.shared.write("Deezer genres \(g.artist) - \(g.album)", {
                    try store.setDeezerGenres(matchKeys: g.matchKeys, genres: genres, checkedAt: Self.now())
                }) else { skipped.insert(key); continue }
                if !genres.isEmpty { enrichedCount += g.matchKeys.count }
                checkedCount += g.matchKeys.count
                albumsDone += 1
                let now = Date()
                if now.timeIntervalSince(lastReport) >= 0.25 {
                    lastReport = now
                    onProgress(DeezerGenreProgress(enriched: min(enrichedCount, total),
                                                   checked: min(checkedCount, total),
                                                   albums: albumsDone, total: total))
                }
            }
        }
        onProgress(DeezerGenreProgress(enriched: store.deezerGenreEnrichedCount(),
                                       checked: store.deezerGenreCheckedCount(),
                                       albums: albumsDone, total: total))
        return !lookups.isDown
    }

    private static func now() -> String { ISO8601DateFormatter().string(from: Date()) }
}
