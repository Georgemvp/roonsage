import AudioAnalysis
import CLAPEngine
import Foundation
#if canImport(os)
import os
#endif

/// Goes through the list of unreadable files again, one by one: a file that decodes to its end leaves the list and is
/// analysed in the next round, for the others the reason is written down. The music files are only read.
/// A damaged file can keep the drive busy for a minute, so it runs in the background and is asked how far it is.
public final class UnreadableCheck: Sendable {
    public static let shared = UnreadableCheck()

    public struct Progress: Sendable, Equatable {
        public var running = false
        public var done = 0
        public var total = 0
        public var healthy = 0

        public var json: [String: Any] {
            ["ok": true, "running": running, "done": done, "total": total, "healthy": healthy]
        }
    }

    private let state = OSAllocatedUnfairLock(initialState: Progress())

    public init() {}

    public var progress: Progress { state.withLock { $0 } }

    /// Starts a check unless one is running. `finished` gets the number of files that turned out fine.
    @discardableResult
    public func start(store: FeatureStore, finished: @escaping @Sendable (Int) -> Void) -> Progress {
        let files = store.unreadableFiles(limit: 5000).map(\.path)
        let mine = state.withLock { s -> Bool in
            guard !s.running, !files.isEmpty else { return false }
            s = Progress(running: true, total: files.count)
            return true
        }
        guard mine else { return progress }
        Task.detached(priority: .utility) {
            self.run(files, store: store)
            finished(self.progress.healthy)
        }
        return progress
    }

    func run(_ files: [String], store: FeatureStore) {
        for path in files {
            // A drive that is gone says nothing about the audio.
            if MusicVolume.isMissing(for: path) { break }
            if FileManager.default.fileExists(atPath: path) {
                let reason = Self.problem(with: URL(fileURLWithPath: path))
                AnalyzerIssues.shared.write("check of \(path)") {
                    if let reason { try store.setUnreadableReason(path: path, reason: reason) } else { try store.clearUnreadable(path: path) }
                }
                if reason == nil { state.withLock { $0.healthy += 1 } }
            }
            state.withLock { $0.done += 1 }
        }
        state.withLock { $0.running = false }
    }

    /// Nil when the whole file can be decoded.
    static func problem(with url: URL) -> String? {
        do {
            var seconds = 0
            try AudioDecoder.decodeWindows(url: url, targetSampleRate: 8000, windowSamples: 8000, hopSamples: 8000) { _ in seconds += 1 }
            return seconds > 0 ? nil : AudioDecodeError.empty.localizedDescription
        } catch { return error.localizedDescription }
    }
}
