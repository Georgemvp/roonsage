import Foundation

/// Remembers what is expensive to work out (seconds on a large library) and changes slowly. Pages and MacStatus ask
/// for the same numbers every minute; callers that arrive while a value is being made wait for that one.
actor ResponseCache {
    private struct Entry { let made: Date; let value: any Sendable }
    private var entries: [String: Entry] = [:]
    private var making: [String: Task<any Sendable, Never>] = [:]

    /// With `stale`, a value up to that old is returned at once while a new one is made in the background. The health
    /// check uses it: on a busy Mac, making the numbers took longer than MacStatus waits, which then reported a failure.
    func value<T: Sendable>(_ key: String, seconds: TimeInterval, stale: TimeInterval = 0,
                            _ make: @escaping @Sendable () async -> T) async -> T {
        if let e = entries[key], let v = e.value as? T {
            let age = Date().timeIntervalSince(e.made)
            if age < seconds { return v }
            if age < stale {
                if making[key] == nil { Task { _ = await self.refresh(key, make) } }
                return v
            }
        }
        return await refresh(key, make)
    }

    private func refresh<T: Sendable>(_ key: String, _ make: @escaping @Sendable () async -> T) async -> T {
        if let running = making[key], let v = await running.value as? T { return v }
        let task = Task<any Sendable, Never> { await make() }
        making[key] = task
        let made = await task.value
        making[key] = nil
        entries[key] = Entry(made: Date(), value: made)
        // One entry per artist that was looked at: the oldest go first.
        if entries.count > 200, let oldest = entries.min(by: { $0.value.made < $1.value.made })?.key { entries[oldest] = nil }
        return made as! T  // swiftlint:disable:this force_cast
    }

    func forget(prefix: String) {
        for key in entries.keys where key.hasPrefix(prefix) { entries[key] = nil }
    }

    func forget(_ key: String? = nil) {
        if let key { entries[key] = nil } else { entries.removeAll() }
    }
}

struct CountedNumbers: Sendable {
    let count: Int
    let numbers: DatabaseManager.LibraryNumbers
}

struct HistorySummary: Sendable {
    let songs: Set<String>
    let artists: [String: Int]
    let ownMix: [String: Double]
    let listens: Int
    let matched: Int
    let newest: Double?
}

extension UnifiedAPIRouter {
    /// A page and the story under it ask for the same numbers, and each reads the whole listening history.
    private func remembered(_ key: String, _ make: @escaping @Sendable () async -> [String: Any]) async -> [String: Any] {
        let data = await cache.value(key, seconds: 120, stale: 1800) {
            (try? JSONSerialization.data(withJSONObject: await make())) ?? Data()
        }
        return Self.parseJSONBody(data)
    }

    func artistProfile(_ name: String) async -> [String: Any] {
        let db = database
        return await remembered("listens.artist.\(name.lowercased())") { await db.artistPersonalProfile(name: name) }
    }

    func yearReview(_ year: Int) async -> [String: Any] {
        let db = database
        return await remembered("listens.year.\(year)") { await db.yearInReviewWeb(year: year) }
    }

    /// What counts as listening changed (an import, an exclusion).
    func forgetListens() async { await cache.forget(prefix: "listens.") }

    func history() async -> HistorySummary {
        let db = database
        return await cache.value("history", seconds: 600, stale: 21_600) {
            let listens = await db.combinedListenHistory()
            let s = ListenerBalance.historySummary(listens: listens)
            return HistorySummary(songs: s.songs, artists: s.artists, ownMix: s.ownMix, listens: listens.count,
                                  matched: listens.filter { $0.trackID != nil }.count, newest: listens.last?.timestamp)
        }
    }

    func profile() async -> ListenerBalance.ProfileSummary {
        let db = database
        return await cache.value("profile", seconds: 1800, stale: 86_400) { await ListenerBalance.buildProfile(database: db) }
    }

    func tasteRanks() async -> [String: Double] {
        let db = database, model = tasteModel
        return await cache.value("ranks", seconds: 900) { await model.ranks(database: db).0 }
    }

    /// The cached numbers are only trusted while the track count is the same: a sync that adds tracks must show at
    /// once (the setup page polls this and said "no music yet" for up to ten minutes after the library arrived).
    func numbers() async -> DatabaseManager.LibraryNumbers {
        let db = database
        let count = (try? await db.trackCount()) ?? 0
        let entry = await cache.value("numbers", seconds: 600, stale: 86_400) {
            CountedNumbers(count: count, numbers: await db.libraryNumbers())
        }
        if entry.count == count { return entry.numbers }
        await cache.forget("numbers")
        return await cache.value("numbers", seconds: 600, stale: 86_400) {
            CountedNumbers(count: count, numbers: await db.libraryNumbers())
        }.numbers
    }

    func plexConnected() async -> Bool {
        let plexClient = plexClient
        return await cache.value("plex", seconds: 60, stale: 300) {
            guard let plex = await plexClient() else { return false }
            return (try? await plex.machineIdentifier()) != nil
        }
    }

    /// "1200 → 0.85" group, taste and heart for a set of tracks, keyed by library id.
    func listenerView(of tracks: [UnifiedTrackMeta]) async -> [String: [String: Any]] {
        let hist = await history(), ranks = await tasteRanks(), votes = await database.currentVotes()
        var out: [String: [String: Any]] = [:]
        for t in tracks {
            var e: [String: Any] = [
                "favourite": votes[t.id] == "up",
                "group": ListenerBalance.classify(artist: t.artist, title: t.title,
                                                  heardSongs: hist.songs, artistCounts: hist.artists),
            ]
            if let r = ranks[t.id] { e["taste"] = Self.round2(r) }
            out[t.id] = e
        }
        return out
    }

    static func round2(_ v: Double) -> Double { (v * 100).rounded() / 100 }

    /// nil becomes JSON null.
    static func orNull(_ v: Any?) -> Any { v ?? NSNull() }

    static func trackDict(_ t: UnifiedTrackMeta) -> [String: Any] {
        [
            "rating_key": t.id, "title": t.title, "artist": t.artist, "album": t.album,
            "album_key": orNull(t.albumKey), "image_key": orNull(t.imageKey ?? t.albumKey),
            "year": orNull(t.year), "duration_ms": orNull(t.duration.map { Int($0 * 1000) }),
            "bpm": orNull(t.bpm.map { ($0 * 10).rounded() / 10 }), "camelot": orNull(t.camelot),
            "energy": orNull(t.energy.map(round2)), "ending": orNull(t.ending),
        ]
    }
}
