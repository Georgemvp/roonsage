import AudioAnalysis
import Foundation
import GRDB

extension FeatureStore {
    /// What `openOrRecover` had to do.
    public enum Recovery: Equatable, Sendable {
        case none
        /// The database was damaged; the newest usable snapshot was put in its place.
        case restored(from: String)
        /// The database was damaged and there was no usable snapshot: analysis starts over with an empty one.
        case startedEmpty
    }

    /// True for the errors that mean the file itself is damaged (and not a full disk, a permission or a busy lock).
    static func isDamage(_ error: Error) -> Bool {
        guard let e = error as? DatabaseError else { return false }
        return e.resultCode.primaryResultCode == .SQLITE_CORRUPT || e.resultCode.primaryResultCode == .SQLITE_NOTADB
    }

    /// Opens the analyzer database for a server that nobody watches (Docker, a NAS). A damaged file (a power cut in the
    /// middle of a write happened on 2026-12-11) must not make the container crash and restart for ever: the damaged
    /// files are moved aside, never deleted, the newest usable snapshot is restored, and only when there is none does it
    /// start with an empty database. Any other failure (permissions, a full disk) is thrown, because moving files
    /// around would not help.
    public static func openOrRecover(path: String, backupDirectory: String,
                                     now: Date = Date()) throws -> (store: FeatureStore, recovery: Recovery) {
        var problem: Error?
        do {
            let store = try FeatureStore(path: path)
            switch store.verifyIntegrity() {
            case "ok":
                return (store, .none)
            case "error":
                // The check itself could not run (a busy lock, a network disk that hiccups). That says nothing about
                // the file, and a backup of last week must not replace a good one.
                AnalyzerIssues.shared.record("database", "the integrity check of analyzer.db could not run; the database is used as it is")
                return (store, .none)
            default:
                break
            }
            problem = DatabaseError(resultCode: .SQLITE_CORRUPT, message: "integrity check failed")
        } catch {
            guard isDamage(error) else { throw error }
            problem = error
        }
        AnalyzerIssues.shared.record("database", "analyzer.db is damaged (\(problem.map { "\($0)" } ?? "?")); recovering")
        if let snapshot = AnalyzerBackup.newestUsable(in: backupDirectory) {
            do {
                try AnalyzerBackup.restore(from: snapshot, to: path, now: now)
                let store = try FeatureStore(path: path)
                return (store, .restored(from: snapshot))
            } catch {
                AnalyzerIssues.shared.record("database", "restoring \(snapshot) failed: \(error)")
            }
        }
        try moveAside(path: path, now: now)
        return (try FeatureStore(path: path), .startedEmpty)
    }

    /// The database and its journal files get a `.damaged-<time>` name. Nothing is deleted.
    static func moveAside(path: String, now: Date) throws {
        let fm = FileManager.default
        for suffix in ["", "-wal", "-shm"] where fm.fileExists(atPath: path + suffix) {
            var target = path + ".damaged-\(Int(now.timeIntervalSince1970))" + suffix
            if fm.fileExists(atPath: target) { target += "-\(UUID().uuidString.prefix(6))" }
            try fm.moveItem(atPath: path + suffix, toPath: target)
        }
    }
}
