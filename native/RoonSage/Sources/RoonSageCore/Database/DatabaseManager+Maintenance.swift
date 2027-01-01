import Foundation
import GRDB

extension DatabaseManager {
    // MARK: - Backup
    //
    // `library.db` is not just a cache any more. Listening history, feedback,
    // favorites, bookmarks, saved playlists, radio configs, labels and the
    // editorial cache all live here, and **none of the first six can be rebuilt
    // from Roon** — a resync restores the track list and nothing else. There was
    // no backup mechanism at all; the only copies on disk were `.bak` files
    // someone made by hand.
    //
    // `VACUUM INTO` is the right tool: it produces a consistent, already-compacted
    // copy from a live WAL database without blocking writers for the duration, and
    // without the "did the -wal file come along?" trap of copying the file.

    /// Where backups live, next to the database itself.
    public static func backupDirectory(for databaseURL: URL) -> URL {
        databaseURL.deletingLastPathComponent().appendingPathComponent("backups", isDirectory: true)
    }

    private static func backupDateFormatter() -> DateFormatter {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.timeZone = TimeZone(identifier: "UTC")
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }

    /// Timestamped backup filename. Sorts chronologically as a string, which is
    /// what `prunableBackups` relies on.
    static func backupFilename(at date: Date) -> String {
        "library-\(backupDateFormatter().string(from: date)).db"
    }

    /// The moment in a backup's filename; nil for any other file.
    static func backupDate(fromFilename name: String) -> Date? {
        guard name.hasPrefix("library-"), name.hasSuffix(".db") else { return nil }
        return backupDateFormatter().date(from: String(name.dropFirst("library-".count).dropLast(".db".count)))
    }

    /// Our own backups of `databaseURL`, newest first.
    ///
    /// Only `library.db` has backups. A client keeps `client-library.db` in the
    /// same folder and must never pick up the server's copies.
    static func backups(for databaseURL: URL) -> [URL] {
        guard databaseURL.lastPathComponent == "library.db" else { return [] }
        let dir = backupDirectory(for: databaseURL)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { backupDate(fromFilename: $0) != nil }
            .sorted(by: >)
            .map { dir.appendingPathComponent($0) }
    }

    /// When the newest backup was made; nil when there is none.
    public static func newestBackupDate(for databaseURL: URL) -> Date? {
        backups(for: databaseURL).first.flatMap { backupDate(fromFilename: $0.lastPathComponent) }
    }

    /// Damaged databases that `open(url:)` moved aside, without their sidecars.
    public static func quarantinedDatabases(for databaseURL: URL) -> [String] {
        let dir = databaseURL.deletingLastPathComponent().path
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return names.filter {
            $0.hasPrefix(databaseURL.lastPathComponent + ".corrupt-") && !$0.hasSuffix("-wal") && !$0.hasSuffix("-shm")
        }.sorted()
    }

    /// Throws unless `url` is an undamaged RoonSage library. An empty or foreign
    /// file opens without complaint in SQLite, so the tables are checked too.
    static func verifyBackup(at url: URL) throws {
        var config = Configuration()
        config.readonly = true
        let problem = try DatabaseQueue(path: url.path, configuration: config).read { db -> String? in
            let tables = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM sqlite_master
                WHERE type = 'table' AND name IN ('grdb_migrations', 'tracks', 'listening_history')
                """) ?? 0
            guard tables == 3 else { return "not a RoonSage library" }
            let verdict = try String.fetchOne(db, sql: "PRAGMA quick_check(1)") ?? "no verdict"
            return verdict == "ok" ? nil : verdict
        }
        if let problem { throw DatabaseError(resultCode: .SQLITE_CORRUPT, message: problem) }
    }

    /// The newest backup that passes `verifyBackup`; damaged ones are skipped.
    static func newestUsableBackup(for databaseURL: URL) -> URL? {
        backups(for: databaseURL).first { url in
            do {
                try verifyBackup(at: url)
                return true
            } catch {
                Log.error("back-up \(url.lastPathComponent) is onbruikbaar: \(error)", category: .db)
                return false
            }
        }
    }

    /// Write a consistent copy to `url`. The destination must not exist —
    /// `VACUUM INTO` refuses to overwrite, which is a feature: a backup that
    /// silently clobbers a good one is worse than no backup.
    public func backup(to url: URL) async throws {
        try await pool.writeWithoutTransaction { db in
            try db.execute(sql: "VACUUM INTO ?", arguments: [url.path])
        }
    }

    /// Which backups to delete, keeping the `keep` newest. Pure so the retention
    /// rule is testable without touching a disk — the half that has historically
    /// gone wrong is "which ones", not "how to unlink".
    public static func prunableBackups(_ filenames: [String], keep: Int) -> [String] {
        let ours = filenames.filter { $0.hasPrefix("library-") && $0.hasSuffix(".db") }
        guard ours.count > keep, keep >= 0 else { return [] }
        // Newest first: the timestamp format sorts lexicographically.
        let sorted = ours.sorted(by: >)
        return Array(sorted.dropFirst(keep)).sorted()
    }

    public enum BackupError: LocalizedError {
        case notEnoughSpace(neededMB: Int, freeMB: Int)
        public var errorDescription: String? {
            switch self {
            case .notEnoughSpace(let needed, let free):
                return "Backup skipped: it needs \(needed) MB of free space and there is \(free) MB. Older backups are kept."
            }
        }
    }

    /// The copy itself plus half a gigabyte for everything else that writes to this disk.
    static func backupSpace(databaseBytes: Int64) -> Int64 { databaseBytes + (512 << 20) }

    static func hasRoomForBackup(databaseBytes: Int64, freeBytes: Int64) -> Bool {
        freeBytes >= backupSpace(databaseBytes: databaseBytes)
    }

    /// Run one backup and enforce retention. Returns the file written.
    ///
    /// Two, not one: the new backup is written before the old ones are pruned,
    /// so there is never a moment without a copy — but with a single slot a
    /// database that went bad during the day overwrites the last good copy that
    /// same night. The second slot buys one day to notice. Each copy is ~700 MB,
    /// which is why this is not seven any more.
    ///
    /// The copy gets its real name only after it passes verification. Until then
    /// it does not count, so a half-written or damaged copy never pushes a good
    /// one out.
    @discardableResult
    public func runBackup(databaseURL: URL, keep: Int = 2, now: Date = Date()) async throws -> URL {
        let dir = Self.backupDirectory(for: databaseURL)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent(Self.backupFilename(at: now))
        // A second run inside the same second would hit the no-overwrite rule.
        if FileManager.default.fileExists(atPath: target.path) { return target }
        // Fixed name: what an interrupted run left behind is replaced, not piled up.
        let partial = dir.appendingPathComponent("library.partial")
        try? FileManager.default.removeItem(at: partial)
        // A backup must not be what fills the disk: a full disk stops the library itself.
        let size = ((try? FileManager.default.attributesOfItem(atPath: databaseURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
        if let free = HealthChecks.freeBytes(at: dir), !Self.hasRoomForBackup(databaseBytes: size, freeBytes: free) {
            throw BackupError.notEnoughSpace(neededMB: Int(Self.backupSpace(databaseBytes: size) >> 20), freeMB: Int(free >> 20))
        }
        do {
            try await backup(to: partial)
            try Self.verifyBackup(at: partial)
            try FileManager.default.moveItem(at: partial, to: target)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }

        let existing = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        for name in Self.prunableBackups(existing, keep: keep) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
        return target
    }

    // MARK: - Housekeeping
    //
    // Deliberately narrow. `editorial_cache` is refetchable and has an explicit
    // TTL, and old recommendation batches are historical feed entries. What is
    // NOT touched: `discovery_rejections` (those are the user's own "no" — pruning
    // them would resurface rejected albums), `track_feedback`, `favorites`,
    // `bookmarks`, `listening_history`, `playlists`. Losing any of those is
    // unrecoverable, and no amount of disk saving is worth it.

    public struct HousekeepingReport: Sendable, Equatable {
        public var expiredEditorial = 0
        public var oldBatches = 0
        public var oldBatchItems = 0
    }

    /// Prune expired caches and stale batches, then compact.
    /// - Parameters:
    ///   - editorialTTLDays: matches the 30-day TTL the editorial fetchers use.
    ///   - batchRetentionDays: how long a recommendation batch stays readable.
    @discardableResult
    public func runHousekeeping(editorialTTLDays: Int = 30,
                                batchRetentionDays: Int = 180,
                                now: Date = Date()) async throws -> HousekeepingReport {
        let editorialCutoff = Self.isoFormatter.string(
            from: now.addingTimeInterval(-Double(editorialTTLDays) * 86_400))
        let batchCutoff = Self.isoFormatter.string(
            from: now.addingTimeInterval(-Double(batchRetentionDays) * 86_400))

        // The counts are RETURNED from the write block, not accumulated into a
        // captured `var`: mutating a captured variable inside the @Sendable
        // closure compiles on some toolchains and is a hard error on others (it
        // broke CI on macos-14 while passing locally on Swift 6.3).
        let keepDJForever = EnrichmentConfig.load().ttlDays <= 0
        let counts = try await pool.write { db -> (editorial: Int, items: Int, batches: Int) in
            if keepDJForever {
                try db.execute(sql: "DELETE FROM editorial_cache WHERE fetched_at < ? AND entity_type NOT LIKE 'dj_%'",
                               arguments: [editorialCutoff])
            } else {
                try db.execute(sql: "DELETE FROM editorial_cache WHERE fetched_at < ?",
                               arguments: [editorialCutoff])
            }
            let editorial = db.changesCount

            // Items first: they reference the batch.
            try db.execute(sql: """
                DELETE FROM recommendation_items
                 WHERE batch_id IN (SELECT id FROM recommendation_batches WHERE created_at < ?)
                """, arguments: [batchCutoff])
            let items = db.changesCount

            try db.execute(sql: "DELETE FROM recommendation_batches WHERE created_at < ?",
                           arguments: [batchCutoff])
            return (editorial, items, db.changesCount)
        }
        var report = HousekeepingReport()
        report.expiredEditorial = counts.editorial
        report.oldBatchItems = counts.items
        report.oldBatches = counts.batches
        // VACUUM cannot run inside a transaction, hence its own write.
        try await pool.writeWithoutTransaction { db in try db.execute(sql: "VACUUM") }
        return report
    }

    /// Whether the most recent discovery batch ran degraded (schema v45). nil when
    /// no batch has run. Read by the health check.
    public func lastBatchDegraded() async throws -> Bool? {
        try await pool.read { db in
            try Bool.fetchOne(db, sql: """
                SELECT degraded FROM recommendation_batches ORDER BY created_at DESC LIMIT 1
                """)
        }
    }

    /// Rows in `track_audio_features` — the numerator of the coverage check.
    public func audioFeatureCount() async throws -> Int {
        try await pool.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track_audio_features") ?? 0
        }
    }

    /// Analysis coverage over UNIQUE songs. The same recording can sit in `tracks`
    /// up to three times (Roon, local file, Plex), so `analysed / rows` read 46%
    /// on 2026-12-11 while ~85% of the distinct songs were analysed. Counts
    /// distinct `match_key`s, and how many of those have audio features.
    public func uniqueFeatureCoverage() async throws -> (analysed: Int, unique: Int) {
        try await pool.read { db in
            let row = try Row.fetchOne(db, sql: """
                SELECT COUNT(DISTINCT t.match_key) AS uniq,
                       COUNT(DISTINCT CASE WHEN f.match_key IS NOT NULL THEN t.match_key END) AS done
                FROM tracks t
                LEFT JOIN track_audio_features f ON f.match_key = t.match_key
                WHERE t.match_key IS NOT NULL AND t.match_key != ''
            """)
            return (analysed: row?["done"] ?? 0, unique: row?["uniq"] ?? 0)
        }
    }
}
