import Foundation

public struct PopularityProgress: Sendable {
    public var found: Int      // tracks that got a popularity value
    public var checked: Int    // tracks looked up (incl. fruitless)
    public var total: Int
}

/// Attaches Deezer's global popularity (`rank`) to analyzed tracks, analyzer-side.
/// One Deezer search per track, rate-limited in `ProviderGate` (~6 req/s).
///
/// Resumable: only un-checked rows (`popularity_checked_at IS NULL`) are queried,
/// so an interrupted run continues where it left off, and a row is stamped only
/// after a real answer (`LookupRun`). Mirrors `GenreEnricher`.
public final class PopularityEnricher {
    private let store: FeatureStore
    private let client: DeezerClient
    private let batch: Int
    private let cancelled = AtomicFlag(false)
    /// Replaces the waiting between attempts in tests.
    var pause: (@Sendable (TimeInterval) async -> Void)?

    public init(store: FeatureStore, client: DeezerClient = .shared, batch: Int = 100) {
        self.store = store
        self.client = client
        self.batch = max(1, batch)
    }

    public func cancel() { cancelled.set(true) }

    /// False when Deezer stopped answering: the untouched rows still need a later run.
    @discardableResult
    public func run(onProgress: @escaping @Sendable (PopularityProgress) -> Void) async -> Bool {
        cancelled.set(false)
        let total = store.count()
        guard total > 0 else { return true }
        let lookups = LookupRun(service: DeezerClient.service, gate: client.gate, cancelled: cancelled, pause: pause)
        let client = client
        var skipped = Set<String>()   // no answer or failed write, see GenreEnricher
        var foundCount = store.popularityCount()
        var checkedCount = store.popularityCheckedCount()
        var lastReport = Date.distantPast

        while !cancelled.get(), !lookups.isDown {
            let tracks = store.tracksNeedingPopularity(limit: batch + skipped.count)
                .filter { !skipped.contains($0.matchKey) }.prefix(batch)
            if tracks.isEmpty { break }
            for t in tracks {
                if cancelled.get() || lookups.isDown { break }
                guard let rank = await lookups.ask({
                    try await client.popularity(artist: t.artist, title: t.title)
                }) else { skipped.insert(t.matchKey); continue }
                guard AnalyzerIssues.shared.write("Deezer popularity \(t.matchKey)", {
                    try store.setPopularity(matchKey: t.matchKey, popularity: rank, checkedAt: Self.now())
                }) else { skipped.insert(t.matchKey); continue }
                if rank != nil { foundCount += 1 }
                checkedCount += 1
                let now = Date()
                if now.timeIntervalSince(lastReport) >= 0.25 {
                    lastReport = now
                    onProgress(PopularityProgress(found: min(foundCount, total),
                                                  checked: min(checkedCount, total), total: total))
                }
            }
        }
        onProgress(PopularityProgress(found: store.popularityCount(),
                                      checked: store.popularityCheckedCount(), total: total))
        return !lookups.isDown
    }

    private static func now() -> String { ISO8601DateFormatter().string(from: Date()) }
}
