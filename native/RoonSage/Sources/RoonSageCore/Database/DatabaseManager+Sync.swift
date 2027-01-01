import Foundation
import GRDB

extension DatabaseManager {
    // MARK: - Resumable sync (album checkpoints)
    //
    // A sync run is identified by a monotonically increasing generation.
    // Every completed album is checkpointed under that generation; if the run
    // is interrupted (screen lock / app suspend kills the Roon connection),
    // the next run *resumes* the same generation and skips checkpointed
    // albums. Stale rows are only deleted after a fully completed walk —
    // an interrupted sync never leaves a half-empty library.

    public struct SyncRun: Sendable {
        public var generation: Int
        /// True when this run continues an interrupted one.
        public var resumed: Bool
        /// Fingerprints of albums already completed in this generation.
        public var completedAlbums: Set<String>
    }

    /// Start a sync run: resume the in-progress generation if one was
    /// interrupted, otherwise open a fresh generation (which re-walks every
    /// album — required after match_key-resetting migrations).
    public func beginSyncRun() async throws -> SyncRun {
        try await pool.write { db in
            let inProgress = try String.fetchOne(
                db, sql: "SELECT value FROM sync_state WHERE key='sync_in_progress'") == "1"
            let current = Int(try String.fetchOne(
                db, sql: "SELECT value FROM sync_state WHERE key='sync_generation'") ?? "0") ?? 0

            if inProgress, current > 0 {
                let done = try String.fetchAll(
                    db, sql: "SELECT fingerprint FROM sync_album_checkpoints WHERE generation = ?",
                    arguments: [current])
                return SyncRun(generation: current, resumed: !done.isEmpty, completedAlbums: Set(done))
            }

            let next = current + 1
            try Self.setState(db, "sync_generation", "\(next)")
            try Self.setState(db, "sync_in_progress", "1")
            return SyncRun(generation: next, resumed: false, completedAlbums: [])
        }
    }

    /// Content keys already owned by a source that has the actual file.
    ///
    /// The Roon walk skips those records: a file-backed source is the primary
    /// catalogue (user, 2026-08-23), so a Roon row for a file we walked ourselves
    /// is a duplicate that the very next import displaces anyway — churning
    /// ~51.000 rows every walk. Empty on a machine that has neither source
    /// synced, and then the walk behaves exactly as it always did.
    ///
    /// Fase 3 of PLEX_MIGRATION: Plex joined the analyser here. Without it the
    /// walk re-created a Roon row for every recording Plex owns, and the next
    /// Plex import displaced it again — two systems writing over each other on
    /// every cycle. Filtering at WRITE time (not at browse time) fixes that at
    /// track granularity, so an album Plex covers only partly still gets its
    /// remaining tracks from Roon.
    ///
    /// What survives from Roon is exactly what has no file: the Qobuz/streaming
    /// layer (~13.175 tracks, measured 2026-08-23).
    static func fileBackedOwnedKeys(_ db: Database) throws -> Set<String> {
        Set(try String.fetchAll(db, sql: """
            SELECT match_key FROM tracks
            WHERE source IN ('local', 'plex') AND match_key IS NOT NULL AND match_key != ''
        """))
    }

    /// Records the walk should still write — everything no file-backed source owns.
    static func writableRoonRecords(_ records: [TrackRecord], ownedByFileSource: Set<String>)
    -> [TrackRecord] {
        guard !ownedByFileSource.isEmpty else { return records }
        return records.filter { r in
            guard let k = r.matchKey, !k.isEmpty else { return true }
            return !ownedByFileSource.contains(k)
        }
    }

    /// Years the analyser filled in on an album's rows, keyed by content.
    ///
    /// The walk REPLACES an album: it deletes the album's rows and inserts them
    /// fresh, so the `ON CONFLICT` branch never runs and anything only the
    /// analyser knows is wiped. The year is exactly that — Roon parses it out of
    /// a subtitle string and almost never succeeds (1.071 of 89.752 rows carried
    /// one, measured 2026-08-23), while the file tags supply 59.136 via
    /// `applyTrackYears`. Without this snapshot every walk undid that.
    static func analyzerYears(_ db: Database, fingerprint: String, albumTitle: String) throws
    -> [(matchKey: String, year: Int)] {
        try Row.fetchAll(db, sql: """
            SELECT match_key, year FROM tracks
            WHERE source = 'roon' AND year IS NOT NULL AND year > 0
              AND match_key IS NOT NULL AND match_key != ''
              AND (album_fp = ? OR (album_fp IS NULL AND album = ?))
        """, arguments: [fingerprint, albumTitle]).compactMap { r in
            guard let mk = r["match_key"] as String?, let y = r["year"] as Int? else { return nil }
            return (mk, y)
        }
    }

    /// Put the snapshot back, only where the fresh row has no year of its own —
    /// a year Roon DID supply is a real value and keeps priority.
    static func restoreAnalyzerYears(_ db: Database, _ years: [(matchKey: String, year: Int)]) throws {
        for y in years {
            try db.execute(sql: """
                UPDATE tracks SET year = ?
                WHERE match_key = ? AND source = 'roon' AND (year IS NULL OR year = 0)
            """, arguments: [y.year, y.matchKey])
        }
    }

    /// Atomically replace one album's rows and checkpoint it. `append: true`
    /// skips the delete — used when the same fingerprint occurs twice in the
    /// album list (two editions with identical title/artist/year) so the
    /// second edition doesn't wipe the first.
    public func replaceAlbumTracks(
        _ records: [TrackRecord],
        albumTitle: String,
        fingerprint: String,
        generation: Int,
        append: Bool = false
    ) async throws {
        try await pool.write { db in
            // Snapshot before the delete — see `analyzerYears`.
            let preservedYears = append ? [] : try Self.analyzerYears(db, fingerprint: fingerprint, albumTitle: albumTitle)
            if !append {
                // Old-session rows of this album (item_keys differ, so the id
                // upsert can't dedupe them) + pre-v10 legacy rows by title.
                // Scoped to source='roon': a local (analyser-sourced) row can
                // carry the same album name, and the album_fp IS NULL branch
                // would delete it on every walk of a same-titled Roon album.
                try db.execute(
                    sql: """
                        DELETE FROM tracks WHERE source = 'roon'
                          AND (album_fp = ? OR (album_fp IS NULL AND album = ?))
                    """,
                    arguments: [fingerprint, albumTitle])
            }
            let records = Self.writableRoonRecords(records, ownedByFileSource: try Self.fileBackedOwnedKeys(db))
            let chunk = Self.rowsPerChunk(columns: 10)
            var start = 0
            while start < records.count {
                let slice = records[start..<min(start + chunk, records.count)]
                let placeholders = slice.map { _ in "(?,?,?,?,?,?,?,?,?,?)" }.joined(separator: ",")
                let sql = """
                    INSERT INTO tracks
                      (id, title, artist, album, album_key, year, is_live, match_key, image_key, album_fp)
                    VALUES \(placeholders)
                    ON CONFLICT(id) DO UPDATE SET
                      title=excluded.title, artist=excluded.artist, album=excluded.album,
                      album_key=excluded.album_key, is_live=excluded.is_live,
                      -- COALESCE, geen overschrijving: Roon's jaar komt uit een
                      -- subtitle-string die zelden te parsen valt — 1.071 van de
                      -- 89.752 rijen droegen er een (gemeten 2026-08-23), terwijl
                      -- de bestandstags er 59.136 leveren. Zonder dit wiste élke
                      -- Roon-walk de jaartallen die applyTrackYears net invulde.
                      year=COALESCE(excluded.year, year),
                      match_key=excluded.match_key, image_key=excluded.image_key,
                      album_fp=excluded.album_fp
                    -- Only rows that really changed (see the Plex ingest).
                    WHERE tracks.title IS NOT excluded.title OR tracks.artist IS NOT excluded.artist
                       OR tracks.album IS NOT excluded.album OR tracks.album_key IS NOT excluded.album_key
                       OR tracks.year IS NOT COALESCE(excluded.year, tracks.year)
                       OR tracks.is_live IS NOT excluded.is_live OR tracks.match_key IS NOT excluded.match_key
                       OR tracks.image_key IS NOT excluded.image_key OR tracks.album_fp IS NOT excluded.album_fp
                """
                var args: [DatabaseValueConvertible?] = []
                args.reserveCapacity(slice.count * 10)
                for r in slice {
                    args.append(contentsOf: [r.id, r.title, r.artist, r.album, r.albumKey,
                                             r.year, r.isLive, r.matchKey, r.imageKey,
                                             fingerprint] as [DatabaseValueConvertible?])
                }
                try db.execute(sql: sql, arguments: StatementArguments(args))
                start += chunk
            }
            try Self.restoreAnalyzerYears(db, preservedYears)
            try db.execute(
                sql: """
                    INSERT INTO sync_album_checkpoints (fingerprint, generation) VALUES (?,?)
                    ON CONFLICT(fingerprint) DO UPDATE SET generation=excluded.generation
                """,
                arguments: [fingerprint, generation])
        }
    }

    /// Close out a fully completed walk: drop rows of albums that no longer
    /// exist in Roon (no checkpoint this generation), prune old-generation
    /// checkpoints, and clear the in-progress flag so the next sync starts a
    /// fresh generation.
    ///
    /// `pruneStale: false` skips the destructive delete. Used when albums
    /// failed to browse during the walk: those albums have no checkpoint this
    /// generation, so pruning would silently delete their (still valid) rows —
    /// a flaky connection must never shrink the library.
    public func finishSyncRun(generation: Int, pruneStale: Bool = true) async throws {
        try await pool.write { db in
            if pruneStale {
                // source='roon' scopes the prune to the walk's own rows. Without
                // it every analyser-sourced row is deleted here: it carries no
                // checkpoint of this generation, by construction.
                try db.execute(
                    sql: """
                        DELETE FROM tracks WHERE source = 'roon'
                          AND (album_fp IS NULL OR album_fp NOT IN
                            (SELECT fingerprint FROM sync_album_checkpoints WHERE generation = ?))
                    """,
                    arguments: [generation])
            }
            try db.execute(
                sql: "DELETE FROM sync_album_checkpoints WHERE generation < ?",
                arguments: [generation])
            try Self.setState(db, "sync_in_progress", "0")
        }
    }

    /// Insert/replace up to 25 albums in a single WAL transaction. Same semantics
    /// as `replaceAlbumTracks` but amortises fsync cost over the whole batch.
    public struct AlbumBatchItem: Sendable {
        public var records: [TrackRecord]
        public var albumTitle: String
        public var fingerprint: String
        public var generation: Int
        public var append: Bool
        public init(records: [TrackRecord], albumTitle: String, fingerprint: String, generation: Int, append: Bool) {
            self.records = records; self.albumTitle = albumTitle
            self.fingerprint = fingerprint; self.generation = generation; self.append = append
        }
    }

    public func replaceAlbumBatch(_ items: [AlbumBatchItem]) async throws {
        guard !items.isEmpty else { return }
        try await pool.write { db in
            let owned = try Self.fileBackedOwnedKeys(db)
            let chunk = Self.rowsPerChunk(columns: 10)
            for item in items {
                let records = Self.writableRoonRecords(item.records, ownedByFileSource: owned)
                let preservedYears = item.append ? []
                    : try Self.analyzerYears(db, fingerprint: item.fingerprint, albumTitle: item.albumTitle)
                if !item.append {
                    // Same source='roon' scope as replaceAlbumTracks above.
                    try db.execute(
                        sql: """
                            DELETE FROM tracks WHERE source = 'roon'
                              AND (album_fp = ? OR (album_fp IS NULL AND album = ?))
                        """,
                        arguments: [item.fingerprint, item.albumTitle])
                }
                var start = 0
                while start < records.count {
                    let slice = records[start..<min(start + chunk, records.count)]
                    let placeholders = slice.map { _ in "(?,?,?,?,?,?,?,?,?,?)" }.joined(separator: ",")
                    let sql = """
                        INSERT INTO tracks
                          (id, title, artist, album, album_key, year, is_live, match_key, image_key, album_fp)
                        VALUES \(placeholders)
                        ON CONFLICT(id) DO UPDATE SET
                          title=excluded.title, artist=excluded.artist, album=excluded.album,
                          album_key=excluded.album_key, is_live=excluded.is_live,
                          -- COALESCE, geen overschrijving: Roon's jaar komt uit een
                          -- subtitle-string die zelden te parsen valt — 1.071 van de
                          -- 89.752 rijen droegen er een (gemeten 2026-08-23), terwijl
                          -- de bestandstags er 59.136 leveren. Zonder dit wiste élke
                          -- Roon-walk de jaartallen die applyTrackYears net invulde.
                          year=COALESCE(excluded.year, year),
                          match_key=excluded.match_key, image_key=excluded.image_key,
                          album_fp=excluded.album_fp
                        -- Only rows that really changed (see the Plex ingest).
                        WHERE tracks.title IS NOT excluded.title OR tracks.artist IS NOT excluded.artist
                           OR tracks.album IS NOT excluded.album OR tracks.album_key IS NOT excluded.album_key
                           OR tracks.year IS NOT COALESCE(excluded.year, tracks.year)
                           OR tracks.is_live IS NOT excluded.is_live OR tracks.match_key IS NOT excluded.match_key
                           OR tracks.image_key IS NOT excluded.image_key OR tracks.album_fp IS NOT excluded.album_fp
                    """
                    var args: [DatabaseValueConvertible?] = []
                    args.reserveCapacity(slice.count * 10)
                    for r in slice {
                        args.append(contentsOf: [r.id, r.title, r.artist, r.album, r.albumKey,
                                                 r.year, r.isLive, r.matchKey, r.imageKey,
                                                 item.fingerprint] as [DatabaseValueConvertible?])
                    }
                    try db.execute(sql: sql, arguments: StatementArguments(args))
                    start += chunk
                }
                try Self.restoreAnalyzerYears(db, preservedYears)
                try db.execute(
                    sql: """
                        INSERT INTO sync_album_checkpoints (fingerprint, generation) VALUES (?,?)
                        ON CONFLICT(fingerprint) DO UPDATE SET generation=excluded.generation
                    """,
                    arguments: [item.fingerprint, item.generation])
            }
        }
    }

    private static func setState(_ db: Database, _ key: String, _ value: String) throws {
        try db.execute(
            sql: "INSERT INTO sync_state (key, value) VALUES (?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
            arguments: [key, value])
    }
}
