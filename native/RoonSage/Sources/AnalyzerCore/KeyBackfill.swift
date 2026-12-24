import AudioAnalysis
import CLAPEngine
import Foundation

public struct KeyBackfillProgress: Sendable {
    public var done: Int       // rows whose key comes from the current KeyAnalyzer.model
    public var total: Int      // all rows
}

/// Re-estimates the key of rows analysed before the learned estimator (`KeyAnalyzer.model`), so the whole
/// library moves to it without a full re-analysis (no CLAP, no tempo: only the key needs the audio again).
///
/// `workers` files at a time (default 4), each read in one go first (FilePrefetch), because the library is on a
/// slow external drive. Resumable and idempotent: every attempted row gets `key_checked_at` (also on a failed
/// decode) and rows already on the current model are never selected. A key the calibration took over from
/// Essentia stays visible; the new estimate is kept underneath (see FeatureStore.setKeyBackfill).
public final class KeyBackfill {
    private let store: FeatureStore
    private let batch: Int
    private let maxSeconds: Double
    private let sampleRate: Double
    private let throttleNanos: UInt64
    private let workers: Int
    private let cancelled = AtomicFlag(false)

    /// `maxSeconds` 360 is the window the templates were trained on (native/scripts/key-lab/features.py).
    /// `workers` files are decoded at the same time: 4 measured as the optimum on the mini with a prefetch
    /// (numbers in FilePrefetch).
    public init(store: FeatureStore, batch: Int = 50, maxSeconds: Double = 360,
                sampleRate: Double = 22050, throttleMs: UInt64 = 20, workers: Int = 4) {
        self.store = store
        self.batch = max(1, batch)
        self.maxSeconds = maxSeconds
        self.sampleRate = sampleRate
        self.throttleNanos = throttleMs * 1_000_000
        self.workers = max(1, workers)
    }

    public func cancel() { cancelled.set(true) }

    /// Returns the number of rows attempted.
    @discardableResult
    public func run(onProgress: @escaping @Sendable (KeyBackfillProgress) -> Void) async -> Int {
        cancelled.set(false)
        let total = store.count()
        guard total > 0 else { return 0 }
        var doneCount = store.currentKeyCount()
        var lastReport = Date.distantPast
        var attempted = 0
        while !cancelled.get() {
            let tracks = store.tracksNeedingKey(limit: batch)
            if tracks.isEmpty { break }
            let (maxSeconds, sampleRate) = (self.maxSeconds, self.sampleRate)
            for start in stride(from: 0, to: tracks.count, by: workers) {
                if cancelled.get() { break }
                let chunk = Array(tracks[start..<min(start + workers, tracks.count)])
                let results = await withTaskGroup(of: (String, KeyAnalyzer.Estimate?).self) { group in
                    for t in chunk {
                        group.addTask {
                            await FilePrefetch.load(t.filePath)
                            return autoreleasepool {
                                (t.matchKey, Self.estimate(path: t.filePath, maxSeconds: maxSeconds, sampleRate: sampleRate))
                            }
                        }
                    }
                    var out: [(String, KeyAnalyzer.Estimate?)] = []
                    for await r in group { out.append(r) }
                    return out
                }
                if results.contains(where: { $0.1 == nil }), MusicVolume.isMissing(for: chunk[0].filePath) {
                    AnalyzerIssues.shared.record("volume", "muziekschijf niet aangekoppeld, toonmeting gestopt")
                    cancelled.set(true)
                    break
                }
                var writes: [(matchKey: String, camelot: String?, root: String?, mode: String?, confidence: Double?)] = []
                writes.reserveCapacity(results.count)
                for (matchKey, e) in results {
                    if e == nil, let t = chunk.first(where: { $0.matchKey == matchKey }) {
                        AnalyzerIssues.shared.record("key", "niet te lezen: \(t.filePath)")
                    } else if e != nil {
                        doneCount += 1
                    }
                    writes.append((
                        matchKey: matchKey,
                        camelot: e.map { Camelot.code(rootIndex: $0.rootIndex, mode: $0.mode) },
                        root: e.map { Camelot.note(rootIndex: $0.rootIndex) },
                        mode: e?.mode,
                        confidence: e?.confidence
                    ))
                    attempted += 1
                }
                AnalyzerIssues.shared.write("\(writes.count) toonsoorten") {
                    try store.setKeyBackfillBatch(writes, checkedAt: Self.now())
                }
                let now = Date()
                if now.timeIntervalSince(lastReport) >= 0.25 {
                    lastReport = now
                    onProgress(KeyBackfillProgress(done: min(doneCount, total), total: total))
                }
                if throttleNanos > 0 { try? await Task.sleep(nanoseconds: throttleNanos) }
            }
        }
        onProgress(KeyBackfillProgress(done: store.currentKeyCount(), total: total))
        return attempted
    }

    static func estimate(path: String, maxSeconds: Double, sampleRate: Double) -> KeyAnalyzer.Estimate? {
        guard let audio = try? AudioDecoder.decode(
            url: URL(fileURLWithPath: path), targetSampleRate: sampleRate,
            maxSeconds: maxSeconds, startFraction: 0), audio.samples.count >= 4096
        else { return nil }
        return KeyAnalyzer.estimate(audio.samples, sampleRate: audio.sampleRate)
    }

    private static func now() -> String { ISO8601DateFormatter().string(from: Date()) }
}
