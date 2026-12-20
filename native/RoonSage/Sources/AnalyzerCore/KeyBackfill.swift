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
/// Same manners as LoudnessBackfill: one file at a time with a pause, because the library is on a slow
/// external drive. Resumable and idempotent: every attempted row gets `key_checked_at` (also on a failed
/// decode) and rows already on the current model are never selected. A key the calibration took over from
/// Essentia stays visible; the new estimate is kept underneath (see FeatureStore.setKeyBackfill).
public final class KeyBackfill {
    private let store: FeatureStore
    private let batch: Int
    private let maxSeconds: Double
    private let sampleRate: Double
    private let throttleNanos: UInt64
    private var cancelled = false

    /// `maxSeconds` 360 is the window the templates were trained on (native/scripts/key-lab/features.py).
    public init(store: FeatureStore, batch: Int = 50, maxSeconds: Double = 360,
                sampleRate: Double = 22050, throttleMs: UInt64 = 120) {
        self.store = store
        self.batch = max(1, batch)
        self.maxSeconds = maxSeconds
        self.sampleRate = sampleRate
        self.throttleNanos = throttleMs * 1_000_000
    }

    public func cancel() { cancelled = true }

    /// Returns the number of rows attempted.
    @discardableResult
    public func run(onProgress: @escaping @Sendable (KeyBackfillProgress) -> Void) async -> Int {
        let total = store.count()
        guard total > 0 else { return 0 }
        var attempted = 0
        while !cancelled {
            let tracks = store.tracksNeedingKey(limit: batch)
            if tracks.isEmpty { break }
            for t in tracks {
                if cancelled { break }
                let e = Self.estimate(path: t.filePath, maxSeconds: maxSeconds, sampleRate: sampleRate)
                try? store.setKeyBackfill(
                    matchKey: t.matchKey,
                    camelot: e.map { Camelot.code(rootIndex: $0.rootIndex, mode: $0.mode) },
                    root: e.map { Camelot.note(rootIndex: $0.rootIndex) }, mode: e?.mode,
                    confidence: e?.confidence, checkedAt: Self.now())
                attempted += 1
                if attempted % 25 == 0 { onProgress(KeyBackfillProgress(done: store.currentKeyCount(), total: total)) }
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
