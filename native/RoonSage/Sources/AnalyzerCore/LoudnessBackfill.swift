import AudioAnalysis
import CLAPEngine
import Foundation

public struct LoudnessProgress: Sendable {
    public var done: Int       // tracks with a loudness value now
    public var total: Int      // total analyzed tracks
}

/// Backfills perceptual loudness (K-weighted LUFS, BS.1770) onto tracks analyzed
/// BEFORE F3 — the only way to fill it, since loudness can't be derived from the
/// stored embedding (unlike attributes); it needs the audio decoded again.
///
/// Deliberately GENTLE on the disk (the library lives on a slow external drive):
/// single-threaded with a small pause between files, so it trickles in the
/// background instead of saturating the drive like a full (parallel) analysis pass.
/// Resumable + idempotent — only rows with no loudness AND no `loudness_checked_at`
/// are decoded, so it stops the moment coverage is complete and a cancelled run
/// continues next launch. Uses the SAME excerpt window as a live analysis, so a
/// backfilled value is directly comparable to a freshly-analyzed one.
public final class LoudnessBackfill {
    private let store: FeatureStore
    private let batch: Int
    private let excerptSeconds: Double
    private let sampleRate: Double
    private let throttleNanos: UInt64
    private let cancelled = AtomicFlag(false)

    public init(store: FeatureStore, batch: Int = 50, excerptSeconds: Double = 120,
                sampleRate: Double = 22050, throttleMs: UInt64 = 120) {
        self.store = store
        self.batch = max(1, batch)
        self.excerptSeconds = excerptSeconds
        self.sampleRate = sampleRate
        self.throttleNanos = throttleMs * 1_000_000
    }

    public func cancel() { cancelled.set(true) }

    public func run(onProgress: @escaping @Sendable (LoudnessProgress) -> Void) async {
        cancelled.set(false)
        let total = store.count()
        guard total > 0 else { return }
        var doneCount = store.loudnessCount()
        var lastReport = Date.distantPast
        var pending: [(matchKey: String, loudness: Double?, energy: Double?)] = []
        pending.reserveCapacity(25)

        func flush() {
            guard !pending.isEmpty else { return }
            let batchCopy = pending
            pending.removeAll(keepingCapacity: true)
            AnalyzerIssues.shared.write("\(batchCopy.count) loudness-metingen") {
                try store.setBackfillBatch(batchCopy, checkedAt: Self.now())
            }
        }

        while !cancelled.get() {
            let tracks = store.tracksNeedingLoudness(limit: batch)
            if tracks.isEmpty { break }
            for t in tracks {
                if cancelled.get() { break }
                // Decode off the current task hop is fine — one file at a time keeps
                // the drive from thrashing. A missing/corrupt file → nil → marked
                // checked so it isn't retried.
                // One decode, two results: loudness where it was missing, and energy
                // on the AudioMuse v3.4.0 scale (EnergyAnalyzer) for older rows.
                await FilePrefetch.load(t.filePath)
                let m = autoreleasepool {
                    Self.measure(path: t.filePath, excerptSeconds: excerptSeconds, sampleRate: sampleRate)
                }
                if m == nil {
                    if MusicVolume.isMissing(for: t.filePath) {
                        flush()
                        AnalyzerIssues.shared.record("volume", "muziekschijf niet aangekoppeld, loudness gestopt")
                        onProgress(LoudnessProgress(done: store.loudnessCount(), total: total))
                        return
                    }
                    AnalyzerIssues.shared.record("loudness", "niet te lezen: \(t.filePath)")
                } else if m?.lufs != nil {
                    doneCount += 1
                }
                pending.append((matchKey: t.matchKey, loudness: m?.lufs, energy: m?.energy))
                if pending.count >= 25 { flush() }

                let now = Date()
                if now.timeIntervalSince(lastReport) >= 0.25 {
                    lastReport = now
                    onProgress(LoudnessProgress(done: min(doneCount, total), total: total))
                }
                if throttleNanos > 0 { try? await Task.sleep(nanoseconds: throttleNanos) }
            }
            flush()
        }
        flush()
        onProgress(LoudnessProgress(done: store.loudnessCount(), total: total))
    }

    /// Decode the representative excerpt and K-weight it to LUFS. Nil on any decode
    /// failure. `nonisolated`/static so it runs off the caller's actor.
    private static func measure(path: String, excerptSeconds: Double, sampleRate: Double) -> (lufs: Double?, energy: Double)? {
        guard let audio = try? AudioDecoder.decode(
            url: URL(fileURLWithPath: path), targetSampleRate: sampleRate,
            maxSeconds: excerptSeconds, startFraction: 0), !audio.samples.isEmpty
        else { return nil }
        return (LoudnessAnalyzer.integratedLUFS(audio.samples, sampleRate: audio.sampleRate),
                EnergyAnalyzer.perceptual(audio.samples))
    }

    private static func now() -> String { ISO8601DateFormatter().string(from: Date()) }
}
