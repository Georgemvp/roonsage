import Foundation
import os

/// Failures the passes used to swallow (`try?`): counted for `/health`, written to the log. `onIssue` lets the app
/// add its own log file — AnalyzerCore cannot import RoonSageCore, where that lives.
public final class AnalyzerIssues: @unchecked Sendable {
    public static let shared = AnalyzerIssues()
    private let lock = NSLock()
    private let logger = Logger(subsystem: "com.roonsage.analyzer", category: "issues")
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
        logger.error("\(kind, privacy: .public): \(detail, privacy: .public)")
        AnalyzerDiagnostics.shared.recordError(category: kind, kind: kind, message: detail)
        handler?("\(kind): \(detail)")
    }

    /// Runs a store write; a failure is recorded instead of lost.
    public func write(_ what: String, _ body: () throws -> Void) {
        do { try body() } catch { record("write", "\(what): \(error)") }
    }

    public func snapshot() -> [String: Int] { lock.withLock { counts } }
}

public enum MusicVolume {
    /// True when `path` lives on an external volume that is not mounted right now. A pass must stop then, and not
    /// stamp its rows as attempted: they would never be tried again.
    public static func isMissing(for path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "Volumes" else { return false }
        var fs = statfs()
        guard statfs("/Volumes/\(parts[1])", &fs) == 0 else { return true }
        // An empty folder left behind in /Volumes belongs to the startup disk.
        let mount = withUnsafeBytes(of: &fs.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return !mount.hasPrefix("/Volumes/")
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

    private static func snapshots(in directory: String) throws -> [(path: String, date: Date)] {
        try FileManager.default.contentsOfDirectory(atPath: directory).compactMap { name in
            guard name.hasPrefix(prefix), name.hasSuffix(".db"),
                  let t = Double(name.dropFirst(prefix.count).dropLast(3)) else { return nil }
            return ("\(directory)/\(name)", Date(timeIntervalSince1970: t))
        }.sorted { $0.date < $1.date }
    }
}
