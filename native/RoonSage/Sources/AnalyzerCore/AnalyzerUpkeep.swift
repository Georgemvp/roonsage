import Foundation
#if canImport(os)
import os
#endif
/// Failures the passes used to swallow (`try?`): counted for `/health`, written to the log. `onIssue` lets the app
/// add its own log file — AnalyzerCore cannot import RoonSageCore, where that lives.
public final class AnalyzerIssues: @unchecked Sendable {
    public static let shared = AnalyzerIssues()
    private let lock = NSLock()
    #if canImport(os)
    private let logger = Logger(subsystem: "com.roonsage.analyzer", category: "issues")
    #endif
    private var counts: [String: Int] = [:]
    private var handler: (@Sendable (String) -> Void)?

    public init() {}

    public var onIssue: (@Sendable (String) -> Void)? {
        get { lock.withLock { handler } }
        set { lock.withLock { handler = newValue } }
    }

    /// `kind` is a short fixed word (it appears in `/health`, which is public); `detail` goes to the log only.
    public func record(_ kind: String, _ detail: String) {
        let handler = lock.withLock { counts[kind, default: 0] += 1; return self.handler }
        #if canImport(os)
        logger.error("\(kind, privacy: .public): \(detail, privacy: .public)")
        #else
        FileHandle.standardError.write(Data("[\(kind)] \(detail)\n".utf8))
        #endif
        AnalyzerDiagnostics.shared.recordError(category: kind, kind: kind, message: detail)
        handler?("\(kind): \(detail)")
    }

    /// Runs a store write; a failure is recorded instead of lost. Returns whether it worked.
    @discardableResult
    public func write(_ what: String, _ body: () throws -> Void) -> Bool {
        do { try body(); return true } catch { record("write", "\(what): \(error)"); return false }
    }

    public func snapshot() -> [String: Int] { lock.withLock { counts } }
}

public enum MusicVolume {
    /// True when `path` lives on an external volume that is not mounted right now. A pass must stop then, and not
    /// stamp its rows as attempted: they would never be tried again.
    public static func isMissing(for path: String) -> Bool {
        #if canImport(Darwin)
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "Volumes" else { return false }
        var fs = statfs()
        guard statfs("/Volumes/\(parts[1])", &fs) == 0 else { return true }
        // An empty folder left behind in /Volumes belongs to the startup disk.
        let mount = withUnsafeBytes(of: &fs.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return !mount.hasPrefix("/Volumes/")
        #else
        return !path.isEmpty && !FileManager.default.fileExists(atPath: path)
        #endif
    }
}

/// A weekly snapshot of analyzer.db: the database was found damaged on 2026-12-11 and nothing made a copy by itself.
public enum AnalyzerBackup {
    static let prefix = "analyzer-auto-"

    /// Makes a snapshot when the newest one is at least `every` seconds old. Older ones go only after the new one
    /// passed its integrity check, so a damaged database never pushes out a good copy. Returns the new file.
    @discardableResult
    public static func runIfDue(store: FeatureStore, directory: String, every: TimeInterval = 7 * 86_400,
                                keep: Int = 2, now: Date = Date()) throws -> String? {
        let fm = FileManager.default
        try fm.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let existing = try snapshots(in: directory)
        if let newest = existing.last, now.timeIntervalSince(newest.date) < every { return nil }

        let final = "\(directory)/\(prefix)\(Int(now.timeIntervalSince1970)).db", partial = final + ".partial"
        try? fm.removeItem(atPath: partial)
        do {
            try store.backup(toPath: partial)
            try FeatureStore.verify(path: partial)
            try fm.moveItem(atPath: partial, toPath: final)
        } catch {
            try? fm.removeItem(atPath: partial)
            throw error
        }
        for old in try snapshots(in: directory).dropLast(max(1, keep)) { try fm.removeItem(atPath: old.path) }
        return final
    }

    /// The newest snapshot in `directory` that passes its integrity check, whoever made it.
    public static func newestUsable(in directory: String) -> String? {
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(atPath: directory)) ?? [])
            .filter { $0.hasSuffix(".db") }.map { "\(directory)/\($0)" }
        func modified(_ path: String) -> Date {
            (try? fm.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast
        }
        return files.sorted { modified($0) > modified($1) }.first { (try? FeatureStore.verify(path: $0)) != nil }
    }

    /// Puts `snapshot` in the place of `database`. The current files stay next to it under a new name. Nothing may have
    /// the database open.
    public static func restore(from snapshot: String, to database: String, now: Date = Date()) throws {
        let fm = FileManager.default
        try FeatureStore.verify(path: snapshot)
        let aside = ".damaged-\(Int(now.timeIntervalSince1970))"
        let existing = ["", "-wal", "-shm"].filter { fm.fileExists(atPath: database + $0) }
        var moved: [String] = []
        do {
            for suffix in existing {
                try fm.moveItem(atPath: database + suffix, toPath: database + aside + suffix)
                moved.append(suffix)
            }
            try fm.copyItem(atPath: snapshot, toPath: database)
        } catch {
            try? fm.removeItem(atPath: database)
            for suffix in moved { try? fm.moveItem(atPath: database + aside + suffix, toPath: database + suffix) }
            throw error
        }
    }

    private static func snapshots(in directory: String) throws -> [(path: String, date: Date)] {
        try FileManager.default.contentsOfDirectory(atPath: directory).compactMap { name in
            guard name.hasPrefix(prefix), name.hasSuffix(".db"),
                  let t = Double(name.dropFirst(prefix.count).dropLast(3)) else { return nil }
            return ("\(directory)/\(name)", Date(timeIntervalSince1970: t))
        }.sorted { $0.date < $1.date }
    }
}
