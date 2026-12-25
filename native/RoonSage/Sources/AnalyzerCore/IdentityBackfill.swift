import AudioAnalysis
import CLAPEngine
import Foundation

public struct IdentityProgress: Sendable {
    public var checked: Int      // rows whose tags have been read
    public var withIdentity: Int // rows carrying an ISRC or a MusicBrainz id
    public var repaired: Int     // rows whose artist, album or title was wrong, this run
    public var total: Int
}

/// Reads hard identity — ISRC and MusicBrainz ids — off the tags of tracks that
/// were analysed before `MetadataReader` knew how to look for them.
///
/// Cheap compared to every other backfill in here: no audio is decoded, only the
/// tag block is parsed. Measured on the real library (2026-08-23): 80% of files
/// carry an ISRC in their tags while only 52% of rows had one stored — the rest
/// had been read straight past, because the substring matching that harvested
/// artist/album never looked for it.
///
/// It also repairs the damage that same matching did. `DEEZER_ARTIST_ID` and
/// `MUSICBRAINZ_ARTISTID` contain "ARTIST" and `ALBUMARTIST` contains "ALBUM", so
/// whichever tag came first in the file was stored as the artist or album NAME:
/// thousands of rows keyed on a number, unmatchable by anything, and albums named
/// after the artist, which no genre lookup finds. The reader no longer does that,
/// but a stored row stays wrong until someone rewrites it, and a corrected artist
/// produces a different `match_key` (the primary key), so the repair has to move
/// the row.
///
/// Resumable and idempotent: a row is stamped `identity_checked_at` even when it
/// yields nothing, so a cancelled run continues and a finished one costs a single
/// query. Gentle on the disk for the same reason as `LoudnessBackfill` — the
/// library lives on an external drive.
public final class IdentityBackfill {
    private let store: FeatureStore
    private let batch: Int
    private let throttleNanos: UInt64
    private let cancelled = AtomicFlag(false)

    public init(store: FeatureStore, batch: Int = 200, throttleMs: UInt64 = 5) {
        self.store = store
        self.batch = max(1, batch)
        self.throttleNanos = throttleMs * 1_000_000
    }

    public func cancel() { cancelled.set(true) }

    @discardableResult
    public func run(onProgress: @escaping @Sendable (IdentityProgress) -> Void) async -> Int {
        cancelled.set(false)
        let total = store.count()
        guard total > 0 else { return 0 }
        var repaired = 0
        var lastReport = Date.distantPast

        while !cancelled.get() {
            let rows = store.tracksNeedingIdentity(limit: batch)
            if rows.isEmpty { break }
            var pending: [(matchKey: String, isrc: String?, recordingMBID: String?,
                           releaseTrackMBID: String?, albumMBID: String?, artistMBID: String?)] = []
            pending.reserveCapacity(rows.count)
            for row in rows {
                if cancelled.get() { break }
                // Never stamp rows as "no identity" when the external volume is unmounted.
                if MusicVolume.isMissing(for: row.filePath) {
                    AnalyzerIssues.shared.write("\(pending.count) identiteiten") {
                        try store.setIdentityBatch(pending, checkedAt: Self.now())
                    }
                    AnalyzerIssues.shared.record("volume", "music drive not mounted, identity pass stopped")
                    return repaired
                }
                let url = URL(fileURLWithPath: row.filePath)
                let meta = autoreleasepool {
                    FileManager.default.fileExists(atPath: row.filePath)
                        ? MetadataReader.read(url: url)
                        : TrackMetadata()
                }

                // Repair BEFORE writing identity: the repair can move the row to a
                // different primary key, and the identity write addresses it by key.
                var key = row.matchKey
                if let names = Self.repairedNames(row, tags: meta) {
                    do {
                        let outcome = try store.repairIdentityNames(
                            matchKey: row.matchKey, artist: names.artist, album: names.album, title: names.title,
                            newMatchKey: names.key)
                        repaired += 1
                        if outcome == .droppedDuplicate {
                            // The row with the right name takes over the file when it points at the place where this
                            // file used to be, or at an older version of it. Otherwise the next walk would analyse it
                            // again. The time is that of the analysis: a later change must still be noticed.
                            let right = store.rowState(matchKey: names.key)
                            let isOlder = right.map { $0.filePath == row.filePath && $0.fileMtime >= 0 && $0.fileMtime < row.fileMtime }
                            if isOlder == true || LibraryWalker.isMoved(row: right, path: row.filePath) {
                                try store.relink(matchKey: names.key, path: row.filePath, mtime: row.fileMtime)
                            }
                            continue
                        }
                        if outcome == .rekeyed { key = names.key }
                    } catch {
                        AnalyzerIssues.shared.record("write", "identity repair \(row.matchKey): \(error)")
                    }
                }

                pending.append((matchKey: key, isrc: meta.isrc,
                                recordingMBID: meta.recordingMBID,
                                releaseTrackMBID: meta.releaseTrackMBID,
                                albumMBID: meta.albumMBID, artistMBID: meta.artistMBID))
            }
            if !pending.isEmpty {
                AnalyzerIssues.shared.write("\(pending.count) identiteiten") {
                    try store.setIdentityBatch(pending, checkedAt: Self.now())
                }
            }
            let now = Date()
            if now.timeIntervalSince(lastReport) >= 0.25 {
                lastReport = now
                onProgress(IdentityProgress(checked: store.identityCheckedCount(),
                                            withIdentity: store.hardIdentityCount(),
                                            repaired: repaired, total: total))
            }
            if throttleNanos > 0 { try? await Task.sleep(nanoseconds: throttleNanos) }
        }
        onProgress(IdentityProgress(checked: store.identityCheckedCount(),
                                    withIdentity: store.hardIdentityCount(),
                                    repaired: repaired, total: total))
        return repaired
    }

    /// The names the file gives now, when the stored ones differ. nil when nothing has to change, or when the file
    /// has no artist or title (then the stored names are the best there is, unless they are an id).
    ///
    /// The key moves only when the artist or title is really a different one. A row whose names were right keeps the
    /// key it has, also when an older version would spell it differently.
    static func repairedNames(_ row: FeatureStore.IdentityCandidate, tags: TrackMetadata)
        -> (artist: String?, album: String?, title: String?, key: String)? {
        guard let title = tags.title, tags.artist != nil || isMBID(row.artist) else { return nil }
        let artist = tags.artist
        let album = tags.album ?? (isMBID(row.album) || row.album == row.artist ? nil : row.album)
        guard artist != row.artist || album != row.album || title != row.title else { return nil }
        let before = TrackIdentity.matchKey(artist: row.artist, album: nil, title: row.title)
        let after = TrackIdentity.matchKey(artist: artist, album: nil, title: title)
        return (artist, album, title, before == after ? row.matchKey : after)
    }

    /// A stored name that is really a MusicBrainz id. Shape test only — no real
    /// artist or album is spelled as a bare UUID.
    static func isMBID(_ v: String?) -> Bool {
        guard let v else { return false }
        return MetadataReader.looksLikeMBID(v)
    }

    private static func now() -> String { ISO8601DateFormatter().string(from: Date()) }
}
