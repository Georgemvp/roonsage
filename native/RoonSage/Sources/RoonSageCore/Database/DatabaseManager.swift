import Foundation
import GRDB

/// Manages the GRDB DatabasePool with WAL mode and schema migrations.
/// Thread-safe; GRDB's DatabasePool handles concurrent reads natively.
public final class DatabaseManager: Sendable {

    public let pool: DatabasePool

    /// The one shared copy of the sound matrix (see `embeddingsMatrix`).
    let embeddingCache = EmbeddingMatrixCache()

    /// The parsed listen log (see `combinedListenHistory`).
    let listenHistoryCache = ListenHistoryCache()

    /// Shared ISO8601 formatter — constructing one per call is expensive and
    /// `logListen` fires on every track change. Thread-safe for formatting.
    static let isoFormatter = ISO8601DateFormatter()

    public init(url: URL) throws {
        var config = Configuration()
        // A contended write (e.g. share-server export overlapping a sync
        // batch) should wait briefly instead of throwing SQLITE_BUSY.
        config.busyMode = .timeout(5)
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA journal_mode=WAL")
            try db.execute(sql: "PRAGMA foreign_keys=ON")
            try db.execute(sql: "PRAGMA synchronous=NORMAL")
            try db.execute(sql: "PRAGMA temp_store=MEMORY")
            try db.execute(sql: "PRAGMA journal_size_limit=67108864")
        }
        let p = try DatabasePool(path: url.path, configuration: config)
        pool = p
        try Schema.migrate(p)
    }

    /// Open the database, self-healing from on-disk corruption. On a
    /// corruption-class error the bad file (plus its WAL/SHM sidecars) is
    /// quarantined and the newest backup that passes verification takes its
    /// place. Only without a usable backup does a fresh database start: a resync
    /// brings the track list back, but not the listening history, favorites or
    /// feedback. Without any of this, a corrupt file made the swallowed `try?`
    /// open return nil and the app launched to a permanently empty library with
    /// no error and no recovery.
    public static func open(url: URL) -> DatabaseManager? {
        do {
            let db = try DatabaseManager(url: url)
            db.runStartupIntegrityCheck()
            return db
        } catch {
            guard isCorruption(error) else {
                Log.error("kon database niet openen: \(error)", category: .db)
                return nil
            }
            Log.error("database corrupt — quarantine + herstel: \(error)", category: .db)
            // Copied before the damaged file moves: a crash halfway must not leave
            // an empty spot that the next launch fills with an empty database.
            let restore = stageRestore(for: url)
            quarantine(url)
            if let restore, let db = openRestored(restore, at: url) { return db }
            do {
                return try DatabaseManager(url: url)
            } catch {
                Log.error("database opnieuw aanmaken mislukt na quarantine: \(error)", category: .db)
                return nil
            }
        }
    }

    /// LMS-style startup integrity check, off-main and best-effort. The open
    /// path only catches corruption that *errors*; a silently corrupt page
    /// (container kill / power loss mid-WAL-checkpoint — seen 2026-05-28)
    /// surfaces here instead of as flaky queries weeks later.
    private func runStartupIntegrityCheck() {
        let pool = self.pool
        Task.detached(priority: .utility) {
            do {
                let verdict = try pool.read { db in
                    try String.fetchOne(db, sql: "PRAGMA quick_check") ?? "unknown"
                }
                if verdict == "ok" {
                    Log.info("database quick_check: ok", category: .db)
                } else {
                    Log.error("database quick_check MELDT SCHADE: \(verdict) — stop de server en zet de nieuwste back-up uit de map ‘backups’ terug", category: .db)
                }
            } catch {
                Log.warning("database quick_check kon niet draaien: \(error)", category: .db)
            }
        }
    }

    /// Corruption-class GRDB errors that warrant recreating the cache.
    private static func isCorruption(_ error: Error) -> Bool {
        guard let dbErr = error as? DatabaseError else { return false }
        let primary = dbErr.resultCode.primaryResultCode
        return primary == .SQLITE_CORRUPT || primary == .SQLITE_NOTADB
    }

    /// Move the database file and its WAL/SHM sidecars aside so a fresh one can
    /// be created. Best-effort: a failed move falls through to a failed reopen.
    private static func quarantine(_ url: URL) {
        let fm = FileManager.default
        let stamp = Int(Date().timeIntervalSince1970)
        for suffix in ["", "-wal", "-shm"] {
            let src = URL(fileURLWithPath: url.path + suffix)
            guard fm.fileExists(atPath: src.path) else { continue }
            let dst = URL(fileURLWithPath: url.path + ".corrupt-\(stamp)" + suffix)
            try? fm.moveItem(at: src, to: dst)
        }
    }

    /// Copy the newest usable backup next to the database, ready to move into
    /// place. nil when there is none, or when the copy fails.
    private static func stageRestore(for url: URL) -> URL? {
        guard let backup = newestUsableBackup(for: url) else { return nil }
        let staged = URL(fileURLWithPath: url.path + ".restoring")
        try? FileManager.default.removeItem(at: staged)   // left by an interrupted restore
        do {
            try FileManager.default.copyItem(at: backup, to: staged)
            Log.warning("herstel uit back-up \(backup.lastPathComponent)", category: .db)
            return staged
        } catch {
            Log.error("back-up \(backup.lastPathComponent) kopiëren mislukt: \(error)", category: .db)
            try? FileManager.default.removeItem(at: staged)
            return nil
        }
    }

    /// Move the staged copy into place and open it. On failure the copy is
    /// removed again so the caller can start fresh; the backup itself stays.
    private static func openRestored(_ staged: URL, at url: URL) -> DatabaseManager? {
        let fm = FileManager.default
        do {
            try fm.moveItem(at: staged, to: url)
        } catch {
            // `url` is still occupied (the quarantine failed): leave that file alone.
            Log.error("herstelde database terugzetten mislukt: \(error)", category: .db)
            try? fm.removeItem(at: staged)
            return nil
        }
        do {
            let db = try DatabaseManager(url: url)
            Log.warning("database hersteld uit back-up", category: .db)
            return db
        } catch {
            Log.error("herstelde database openen mislukt: \(error)", category: .db)
            for suffix in ["", "-wal", "-shm"] {
                try? fm.removeItem(at: URL(fileURLWithPath: url.path + suffix))
            }
            return nil
        }
    }

}
