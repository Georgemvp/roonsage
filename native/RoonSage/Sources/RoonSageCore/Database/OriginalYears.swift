import AudioAnalysis
import Foundation
import GRDB

/// Finds out when songs first came out. A file says when its release came out: "Wish You Were Here" on a 2011 reissue
/// counts as 2011, so a 1975 mix leaves it out. Two sources: the release date Deezer has for the recording (already
/// stored by the analyzer), and the first release of the album at MusicBrainz.
///
/// Only an earlier year is ever taken, and only when it is at least two years earlier: one year apart is how sources
/// round a December release.
public enum OriginalYears {
    static let earliest = 1902      // some catalogues write 1900 for "unknown"
    static let margin = 2

    /// What MusicBrainz said about one album.
    public enum Answer: Sendable, Equatable { case found(Int), notFound, noAnswer }

    /// The first word of a title that it is a collection: its own year says nothing about the songs on it.
    static func isCollection(_ album: String) -> Bool {
        album.range(of: #"\b(greatest hits|best of|very best|collection|anthology|essential|hits|ultimate|collected|singles|compilation|works|gold)\b"#,
                    options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func looksReissued(_ album: String) -> Bool {
        album.range(of: #"(remaster|deluxe|anniversary|edition|reissue|expanded|legacy|remix\))"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Picks the album out of a MusicBrainz release-group search. Several albums of the same name by the same artist with
    /// different years ("Peter Gabriel") cannot be told apart, so then there is no answer.
    static func year(in groups: [[String: Any]], artist: String, album: String) -> Int? {
        let wanted = AlbumEdition.keys(artist: artist, album: album)
        guard !wanted.isEmpty else { return nil }
        let years = groups.compactMap { g -> Int? in
            guard let title = g["title"] as? String, let date = g["first-release-date"] as? String, let year = Int(date.prefix(4)),
                  ["Album", "EP"].contains(g["primary-type"] as? String ?? ""), ((g["secondary-types"] as? [String]) ?? []).isEmpty
            else { return nil }
            let credit = (g["artist-credit"] as? [[String: Any]])?.compactMap { $0["name"] as? String }.first ?? ""
            return wanted.isDisjoint(with: AlbumEdition.keys(artist: credit, album: title)) ? nil : year
        }
        return Set(years).count == 1 ? years[0] : nil
    }

    /// One round: the dates that are already here, then at most `limit` albums at MusicBrainz (one request a second).
    /// Returns how many albums are still to be asked.
    public static func update(
        _ database: DatabaseManager, limit: Int = 300, pause: Double = 10,
        ask: @Sendable (_ artist: String, _ album: String) async -> Answer = { await MusicBrainzDiscoveryClient.shared.firstReleaseYear(artist: $0, album: $1) }
    ) async -> Int {
        await database.takeOriginalYearsFromReleaseDates()
        let albums = await database.albumsWithoutYearLookup()
        var open = albums.count, missed = 0
        for a in albums.prefix(limit) {
            if Task.isCancelled { break }
            let answer = await ask(a.artist, a.album)
            if answer == .noAnswer {
                // MusicBrainz is often busy for a moment; five times in a row means busy for longer, or offline.
                missed += 1
                if missed >= 5 { break }
                if pause > 0 { try? await Task.sleep(for: .seconds(pause)) }
                continue
            }
            missed = 0
            open -= 1
            if case let .found(year) = answer { await database.saveAlbumYear(a, year: year) } else { await database.saveAlbumYear(a, year: nil) }
        }
        return open
    }
}

extension DatabaseManager {
    struct AlbumToDate: Sendable { let artist: String; let album: String; let key: String }

    func takeOriginalYearsFromReleaseDates() async {
        _ = try? await pool.write { db in
            try db.execute(sql: """
                INSERT INTO track_original_year (match_key, year, source, found_at)
                SELECT f.match_key, CAST(substr(f.release_date, 1, 4) AS INTEGER) AS y, 'deezer', strftime('%Y-%m-%dT%H:%M:%SZ', 'now')
                FROM track_audio_features f JOIN tracks t ON t.match_key = f.match_key
                WHERE f.release_date IS NOT NULL AND t.is_live = 0
                GROUP BY f.match_key HAVING y >= ? AND y <= MIN(t.year) - ?
                ON CONFLICT(match_key) DO UPDATE SET year = excluded.year, source = excluded.source, found_at = excluded.found_at
                WHERE excluded.year < track_original_year.year
                """, arguments: [OriginalYears.earliest, OriginalYears.margin])
            // Backfill compilation/reissue copies from an earlier non-live edition already in the listener's own library.
            try db.execute(sql: """
                INSERT INTO track_original_year (match_key, year, source, found_at)
                SELECT t.match_key, MIN(t.year) AS y, 'library', strftime('%Y-%m-%dT%H:%M:%SZ', 'now')
                FROM tracks t
                WHERE t.match_key IS NOT NULL AND t.is_live = 0 AND t.year >= ?
                GROUP BY t.match_key
                HAVING MAX(t.year) >= MIN(t.year) + ?
                ON CONFLICT(match_key) DO UPDATE SET year = excluded.year, source = excluded.source, found_at = excluded.found_at
                WHERE excluded.year < track_original_year.year
                """, arguments: [OriginalYears.earliest, OriginalYears.margin])
            // A corrected tag can make a stored year pointless once every edition already carries it or an earlier year.
            try db.execute(sql: """
                DELETE FROM track_original_year WHERE match_key IN (
                  SELECT oy.match_key FROM track_original_year oy JOIN tracks t ON t.match_key = oy.match_key
                  WHERE t.year IS NOT NULL GROUP BY oy.match_key HAVING MAX(t.year) <= oy.year)
                """)
        }
    }

    /// Albums that were never asked about: reissues first, collections and live albums not at all.
    func albumsWithoutYearLookup() async -> [AlbumToDate] {
        (try? await pool.read { db in
            let known = Set(try String.fetchAll(db, sql: "SELECT album_key FROM album_year_lookup"))
            var seen = known, first: [AlbumToDate] = [], rest: [AlbumToDate] = []
            let rows = try Row.fetchCursor(db, sql: """
                SELECT artist, album FROM tracks
                WHERE album IS NOT NULL AND album <> '' AND artist IS NOT NULL AND year IS NOT NULL AND is_live = 0
                GROUP BY album, artist ORDER BY COUNT(*) DESC
                """)
            while let r = try rows.next() {
                let album = r["album"] as String? ?? "", artist = Self.leadArtist(r["artist"] ?? "")
                guard !OriginalYears.isCollection(album), TrackIdentity.normalise(artist) != "various artists",
                      let key = AlbumEdition.keys(artist: artist, album: album).min(), seen.insert(key).inserted else { continue }
                let a = AlbumToDate(artist: artist, album: album, key: key)
                if OriginalYears.looksReissued(album) { first.append(a) } else { rest.append(a) }
            }
            return first + rest
        }) ?? []
    }

    static func leadArtist(_ artist: String) -> String {
        artist.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces) ?? artist
    }

    func saveAlbumYear(_ a: AlbumToDate, year: Int?) async {
        _ = try? await pool.write { db in
            let now = ISO8601DateFormatter().string(from: Date())
            try db.execute(sql: "INSERT OR REPLACE INTO album_year_lookup (album_key, year, checked_at) VALUES (?, ?, ?)", arguments: [a.key, year, now])
            guard let year, year >= OriginalYears.earliest else { return }
            // Every edition of the album in the library, found by the same comparison as the lookup.
            let rows = try Row.fetchAll(db, sql: """
                SELECT match_key, artist, album, year FROM tracks
                WHERE match_key IS NOT NULL AND is_live = 0 AND year >= ? AND (artist = ? OR artist LIKE ?)
                """, arguments: [year + OriginalYears.margin, a.artist, a.artist + ";%"])
            for r in rows {
                guard let mk = r["match_key"] as String?, let album = r["album"] as String?,
                      AlbumEdition.keys(artist: Self.leadArtist(r["artist"] ?? ""), album: album).contains(a.key) else { continue }
                try db.execute(sql: """
                    INSERT INTO track_original_year (match_key, year, source, found_at) VALUES (?, ?, 'musicbrainz', ?)
                    ON CONFLICT(match_key) DO UPDATE SET year = excluded.year, source = excluded.source, found_at = excluded.found_at
                    WHERE excluded.year < track_original_year.year
                    """, arguments: [mk, year, now])
            }
        }
    }

    // MARK: - Endings

    func tracksWithoutEnding(limit: Int) async -> [String] {
        (try? await pool.read { db in
            try String.fetchAll(db, sql: """
                SELECT f.match_key FROM track_audio_features f
                WHERE f.bpm IS NOT NULL AND NOT EXISTS (SELECT 1 FROM track_ending e WHERE e.match_key = f.match_key)
                  AND EXISTS (SELECT 1 FROM tracks t WHERE t.match_key = f.match_key)
                ORDER BY f.match_key LIMIT ?
                """, arguments: [limit])
        }) ?? []
    }

    func saveEndings(_ readings: [(matchKey: String, ending: TrackEnding?)]) async throws {
        try await pool.write { db in
            let now = ISO8601DateFormatter().string(from: Date())
            for r in readings {
                try db.execute(sql: "INSERT OR REPLACE INTO track_ending (match_key, kind, wind_down, checked_at) VALUES (?, ?, ?, ?)",
                               arguments: [r.matchKey, r.ending?.kind.rawValue, r.ending?.windDown, now])
            }
        }
    }
}

/// The slow work behind the map, the years and the endings: a little at a time, only where there is an analyzer.
public enum ListeningRoomJobs {

    /// Listens to the last seconds of songs for at most `seconds`. Returns whether there is more to do right now.
    static func listenToEndings(_ database: DatabaseManager, seconds: TimeInterval = 900, pause: Double = 0.1,
                                measure: @Sendable (String) async -> EndingReading) async -> Bool {
        let until = Date().addingTimeInterval(seconds)
        while Date() < until, !Task.isCancelled {
            let keys = await database.tracksWithoutEnding(limit: 40)
            guard !keys.isEmpty else { return false }
            var done: [(matchKey: String, ending: TrackEnding?)] = []
            var stop = false
            for key in keys {
                switch await measure(key) {
                case let .measured(ending): done.append((key, ending))
                case .unreadable: done.append((key, nil))
                case .unavailable: stop = true
                }
                if stop { break }
                if pause > 0 { try? await Task.sleep(for: .seconds(pause)) }
            }
            do { try await database.saveEndings(done) } catch { return false }
            if stop { return false }
        }
        return true
    }

    /// A job keeps the last interval it was given, so the long one has to be named again when the work is done.
    public static func register() {
        // The database opens a while after the start; after that nobody has to wait for the star map.
        Task(priority: .utility) {
            for _ in 0..<15 {
                try? await Task.sleep(for: .seconds(20))
                if let (_, router) = await current() { await router.galaxyColumns(); return }
            }
        }
        Task {
            await TaskScheduler.shared.register(name: "sound-map", title: "Klankkaart bijwerken", interval: 6 * 3600, initialDelay: 600) {
                guard let (db, router) = await current() else { return .skipped }
                guard await router.soundMap.refreshIfStale(db) > 0 else { return .skipped }
                await router.cache.forget("galaxy")
                await router.galaxyColumns()
                return .completed
            }
            await TaskScheduler.shared.register(name: "original-years", title: "Echte jaartallen zoeken", interval: 24 * 3600, initialDelay: 900) {
                guard let (db, _) = await current() else { return .skipped }
                return await OriginalYears.update(db) > 0 ? .retry(after: 1800) : .retry(after: 24 * 3600)
            }
            await TaskScheduler.shared.register(name: "track-endings", title: "Eindes van nummers beluisteren", interval: 6 * 3600, initialDelay: 1200) {
                guard let (db, router) = await current(), let measure = router.bridge.measureEnding else { return .skipped }
                return await listenToEndings(db, measure: measure) ? .retry(after: 600) : .retry(after: 6 * 3600)
            }
            await TaskScheduler.shared.register(name: "library-enrichment", title: "Muziekfeiten verrijken", interval: 6 * 3600, initialDelay: 60) {
                guard let (db, _) = await current(), EnrichmentConfig.load().mode == .background else { return .skipped }
                return await LibraryEnricher.enrichBatch(database: db, limit: 25) > 0 ? .retry(after: 60) : .retry(after: 6 * 3600)
            }
            await TaskScheduler.shared.register(name: "dj-translate-backlog", title: "Muziekverhalen vertalen", interval: 6 * 3600, initialDelay: 90) {
                guard let (db, _) = await current(),
                      SmartMixGenerator.isDutch,
                      EditorialTranslator.isAppleIntelligenceAvailable else { return .skipped }
                return await EditorialTranslator.shared.translateBacklogBatch(database: db, limit: 15) > 0 ? .retry(after: 90) : .retry(after: 6 * 3600)
            }
            await TaskScheduler.shared.register(name: "lyric-themes", title: "Songtekstthema's analyseren", interval: 6 * 3600, initialDelay: 150) {
                guard let (db, _) = await current(),
                      EditorialTranslator.isAppleIntelligenceAvailable else { return .skipped }
                return await LyricThemeAnalyzer.analyzeBatch(database: db, limit: 12) > 0 ? .retry(after: 120) : .retry(after: 6 * 3600)
            }
        }
    }

    private static func current() async -> (DatabaseManager, UnifiedAPIRouter)? {
        await MainActor.run {
            guard let db = RoonClient.shared.database, let router = RoonClient.shared.unifiedRouter else { return nil }
            return (db, router)
        }
    }
}
