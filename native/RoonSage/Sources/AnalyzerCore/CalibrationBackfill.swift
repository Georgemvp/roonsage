import Foundation

public struct CalibrationProgress: Sendable {
    public var version: String
    public var done: Int       // rows in line with this calibration
    public var total: Int      // all rows
}

/// Brings `track_features` in line with `calibration.json` (see `SoundCalibration`): energy and valence from the
/// trained heads, tempo and key where Essentia/Deezer confirmed a better value.
///
/// No audio is decoded and no model is loaded: per row it is one dot product per head (512 floats), so the
/// whole library (~80k rows) takes seconds of CPU. Resumable and idempotent: each row is stamped with the
/// calibration's version, a new file (new version) redoes everything, and any other writer of these columns
/// un-stamps the row (trigger `tf_calibration_stale_v2`, on a real change only), so new and re-analysed tracks are picked up next pass.
public final class CalibrationBackfill: @unchecked Sendable {
    private let store: FeatureStore
    private let path: String
    private let batch: Int
    private let cancelled = AtomicFlag(false)

    public init(store: FeatureStore, path: String = SoundCalibration.defaultPath(), batch: Int = 500) {
        self.store = store
        self.path = path
        self.batch = max(1, batch)
    }

    public func cancel() { cancelled.set(true) }

    public struct Outcome: Sendable {
        public var version: String?
        public var updated = 0
        public var error: String?
    }

    /// What this pass did: nothing (no calibration file, or every row already in line), or `updated` rows.
    @discardableResult
    public func run(onProgress: @escaping @Sendable (CalibrationProgress) -> Void = { _ in }) async -> Outcome {
        guard let cal = SoundCalibration.load(path: path) else { return Outcome() }
        cancelled.set(false)
        var outcome = Outcome(version: cal.version)
        let total = store.count()
        var doneCount = store.calibratedCount(version: cal.version)
        var lastReport = Date.distantPast
        var after = ""
        while !cancelled.get() {
            let rows = store.rowsNeedingCalibration(version: cal.version, after: after, limit: batch)
            guard let last = rows.last else { break }
            after = last.matchKey
            let updates = rows.map { Self.update(for: $0, cal) }
            do {
                try store.applyCalibration(updates, version: cal.version, at: Self.now())
            } catch {
                outcome.error = "\(error)"
                break
            }
            outcome.updated += updates.count
            doneCount += updates.count
            let now = Date()
            if now.timeIntervalSince(lastReport) >= 0.25 {
                lastReport = now
                onProgress(CalibrationProgress(version: cal.version, done: min(doneCount, total), total: total))
            }
            await Task.yield()
        }
        onProgress(CalibrationProgress(version: cal.version, done: store.calibratedCount(version: cal.version),
                                       total: total))
        return outcome
    }

    static func update(for row: FeatureStore.CalibrationRow, _ cal: SoundCalibration) -> FeatureStore.CalibrationUpdate {
        var u = FeatureStore.CalibrationUpdate(matchKey: row.matchKey, override: cal.tracks[row.matchKey])
        if let v = row.embedding, cal.embeddingModel == nil || cal.embeddingModel == row.embeddingModel {
            u.energy = cal.energy?.apply(v)
            u.valence = cal.valence?.apply(v)
        }
        return u
    }

    private static func now() -> String { ISO8601DateFormatter().string(from: Date()) }
}
