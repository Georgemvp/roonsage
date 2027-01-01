import AudioAnalysis
import CLAPEngine
import Foundation
import GRDB
#if canImport(os)
import os
#endif
extension Data {
    /// Append a fixed-width unsigned integer in little-endian byte order.
    mutating func appendLE<T: FixedWidthInteger & UnsignedInteger>(_ value: T) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}

/// Persistent store for analyzed track features on the analysis host.
public struct TrackFeatureRow: Sendable {
    public var matchKey: String
    public var artist: String?
    public var title: String?
    public var album: String?
    public var year: Int?
    public var filePath: String
    public var fileMtime: Double
    public var bpm: Double
    public var bpmConfidence: Double
    public var keyRoot: String
    public var keyMode: String
    public var camelot: String
    public var energy: Double
    /// Which energy scale `energy` is on (`EnergyAnalyzer.model` for a fresh analysis).
    public var energyModel: String?
    /// How sure the key estimate is (0…1) and which estimator produced it (`KeyAnalyzer.model`).
    /// nil on rows written before the learned estimator.
    public var keyConfidence: Double?
    public var keyModel: String?
    public var duration: Double
    public var loudness: Double?      // K-weighted LUFS (BS.1770); nil when uncomputed
    public var tags: String?
    public var analyzedAt: String
    // Track E5 — sonic embedding. `embedding` nil when CLAP unavailable/failed;
    // `embeddingModel` records the version it was processed at (gates re-analysis).
    public var embedding: [Float]?
    public var embeddingModel: String?
    public var moods: String?        // JSON: {"happy":0.4,…}
    public var attributes: String?   // JSON: {"valence":0.6,"danceability":0.4,…}
    // Hard identity straight out of the file's tags. Exact where artist|title is
    // a guess: two files with the same ISRC are the same recording however they
    // are spelled. All optional — a file may carry none of them.
    public var isrc: String?
    public var recordingMBID: String?
    public var releaseTrackMBID: String?
    public var albumMBID: String?
    public var artistMBID: String?

    /// True when the file's tags yielded at least one hard identifier. Drives
    /// `identity_source`: a row that yielded nothing must not claim 'tag', or a
    /// later dataset value would look like it had been overruled by a tag.
    public var hasHardIdentity: Bool {
        isrc != nil || recordingMBID != nil || releaseTrackMBID != nil
            || albumMBID != nil || artistMBID != nil
    }

    public init(matchKey: String, artist: String?, title: String?, album: String?, year: Int?,
                filePath: String, fileMtime: Double, bpm: Double, bpmConfidence: Double,
                keyRoot: String, keyMode: String, camelot: String, energy: Double, duration: Double,
                tags: String?, analyzedAt: String, loudness: Double? = nil,
                embedding: [Float]? = nil, embeddingModel: String? = nil, moods: String? = nil,
                attributes: String? = nil,
                isrc: String? = nil, recordingMBID: String? = nil, releaseTrackMBID: String? = nil,
                albumMBID: String? = nil, artistMBID: String? = nil,
                energyModel: String? = EnergyAnalyzer.model,
                keyConfidence: Double? = nil, keyModel: String? = nil) {
        self.matchKey = matchKey; self.artist = artist; self.title = title; self.album = album
        self.year = year; self.filePath = filePath; self.fileMtime = fileMtime; self.bpm = bpm
        self.bpmConfidence = bpmConfidence; self.keyRoot = keyRoot; self.keyMode = keyMode
        self.camelot = camelot; self.energy = energy; self.duration = duration; self.tags = tags
        self.analyzedAt = analyzedAt; self.loudness = loudness
        self.embedding = embedding; self.embeddingModel = embeddingModel; self.moods = moods
        self.attributes = attributes
        self.isrc = isrc; self.recordingMBID = recordingMBID; self.releaseTrackMBID = releaseTrackMBID
        self.albumMBID = albumMBID; self.artistMBID = artistMBID
        self.energyModel = energyModel
        self.keyConfidence = keyConfidence; self.keyModel = keyModel
    }
}

public final class FeatureStore {
    private let dbWriter: any DatabaseWriter
    public let databasePath: String
    private let cachedCount = OSAllocatedUnfairLock<Int>(initialState: 0)
    private let cachedStats = OSAllocatedUnfairLock<(stats: AnalyzerStats, at: ContinuousClock.Instant)?>(initialState: nil)
    private let statsFlightLock = NSLock()

    private static func nowISO() -> String { Date().ISO8601Format() }

    // (PERF-H1) Memoized current-scheme [matchKey → real file_path] map. The
    // `/audio` endpoint resolves a client's CURRENT-scheme key; when it doesn't
    // match the stored PK (older-scheme rows that were never re-analysed) the
    // resolution used to fall back to a FULL TABLE SCAN that recomputed
    // TrackIdentity.matchKey for every row — on EVERY audio Range request. This
    // caches that map, rebuilt only when the corpus signature changes (same gate
    // the /features HTTP cache uses), so the fallback becomes an O(1) lookup. The
    // in-memory map is process-scoped: a normaliser (scheme) change ships in a new
    // binary → restart → it rebuilds with the current scheme, so it never serves a
    // stale key without re-analysis. `playableMatchKeys()` reuses the same map.
    private let pathMapLock = NSLock()
    private var pathMap: [String: String]?
    private var pathMapSig = ""

    public init(path: String) throws {
        databasePath = path
        // Other processes read this file too (statusdienst, MediaSage, the CLI). Without a timeout a write that meets
        // one of them fails at once with SQLITE_BUSY.
        var config = Configuration()
        config.busyMode = .timeout(15)
        if path == ":memory:" {
            dbWriter = try DatabaseQueue(path: path, configuration: config)
        } else {
            config.prepareDatabase { db in
                try db.execute(sql: "PRAGMA synchronous=NORMAL")
                try db.execute(sql: "PRAGMA temp_store=MEMORY")
                try db.execute(sql: "PRAGMA journal_size_limit=67108864")
            }
            dbWriter = try DatabasePool(path: path, configuration: config)
        }
        try migrate()
        let initial = (try? dbWriter.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track_features") ?? 0 }) ?? 0
        cachedCount.withLock { $0 = initial }
    }

    /// Lock-free cached track count for `/health` so probes stay responsive even during heavy writes.
    public func fastCount() -> Int {
        cachedCount.withLock { $0 }
    }

    /// Runs SQLite's quick integrity check against the live store: "ok", what is damaged, or "error" when the check
    /// could not run for another reason than damage.
    public func verifyIntegrity() -> String {
        do {
            return try dbWriter.read { db in try String.fetchOne(db, sql: "PRAGMA quick_check(1)") ?? "unknown" }
        } catch {
            return Self.isDamage(error) ? "damaged: \(error)" : "error"
        }
    }

    /// File size of the database on disk (including active WAL/SHM sidecars).
    public func databaseSizeBytes() -> Int64 {
        guard databasePath != ":memory:" else { return 0 }
        let fm = FileManager.default
        return ["", "-wal", "-shm"].reduce(Int64(0)) { sum, suffix in
            let p = databasePath + suffix
            let bytes = (try? fm.attributesOfItem(atPath: p)[.size] as? NSNumber)?.int64Value ?? 0
            return sum + bytes
        }
    }

    /// Size of the active SQLite WAL sidecar file in bytes (0 for `:memory:` or when absent).
    public func walSizeBytes() -> Int64 {
        guard databasePath != ":memory:" else { return 0 }
        let p = databasePath + "-wal"
        return (try? FileManager.default.attributesOfItem(atPath: p)[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Runs a non-blocking passive WAL checkpoint to keep `analyzer.db-wal` bounded.
    @discardableResult
    public func checkpointWAL() -> Bool {
        guard databasePath != ":memory:" else { return true }
        let t0 = ContinuousClock.now
        let ok = (try? dbWriter.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA wal_checkpoint(PASSIVE)")
        }) != nil
        AnalyzerDiagnostics.shared.recordDuration(
            category: "db", operation: "wal_checkpoint",
            durationMs: Self.elapsedMs(since: t0), isError: !ok
        )
        return ok
    }

    private static func elapsedMs(since start: ContinuousClock.Instant) -> Double {
        let d = start.duration(to: .now)
        return Double(d.components.seconds) * 1_000.0 + Double(d.components.attoseconds) / 1e15
    }

    /// Reclaim free pages / defragment the file. Safe maintenance; can take a
    /// while on a big DB. The server-of-record's analyses live here.
    public func vacuum() throws {
        let t0 = ContinuousClock.now
        do {
            try dbWriter.writeWithoutTransaction { db in try db.execute(sql: "VACUUM") }
            AnalyzerDiagnostics.shared.recordDuration(category: "db", operation: "vacuum", durationMs: Self.elapsedMs(since: t0), slowThresholdMs: 120_000)
        } catch {
            AnalyzerDiagnostics.shared.recordDuration(category: "db", operation: "vacuum", durationMs: Self.elapsedMs(since: t0), isError: true, slowThresholdMs: 120_000)
            throw error
        }
    }

    /// Write a consistent snapshot copy to `path` (clean, defragmented). Uses
    /// `VACUUM INTO`, which is transactional — no need to stop the server.
    public func backup(toPath path: String) throws {
        let t0 = ContinuousClock.now
        let escaped = path.replacingOccurrences(of: "'", with: "''")
        do {
            try dbWriter.writeWithoutTransaction { db in try db.execute(sql: "VACUUM INTO '\(escaped)'") }
            AnalyzerDiagnostics.shared.recordDuration(category: "db", operation: "backup", durationMs: Self.elapsedMs(since: t0), slowThresholdMs: 120_000)
        } catch {
            AnalyzerDiagnostics.shared.recordDuration(category: "db", operation: "backup", durationMs: Self.elapsedMs(since: t0), isError: true, slowThresholdMs: 120_000)
            throw error
        }
    }

    /// Throws unless the database at `path` passes SQLite's integrity check.
    public static func verify(path: String) throws {
        var config = Configuration()
        config.readonly = true
        let result = try DatabaseQueue(path: path, configuration: config).read { db in
            try String.fetchOne(db, sql: "PRAGMA quick_check(1)")
        }
        guard result == "ok" else { throw DatabaseError(resultCode: .SQLITE_CORRUPT, message: result) }
    }

    public static func defaultPath() -> String {
        let dir = PlatformPaths.isUsingExplicitDataDir
            ? PlatformPaths.dataRoot
            : PlatformPaths.dataRoot.appendingPathComponent("RoonSageAnalyzer", isDirectory: true)
        if PlatformPaths.isUsingExplicitDataDir {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } else {
            PlatformPaths.makePrivate(dir)
        }
        return dir.appendingPathComponent("analyzer.db").path
    }

    private func migrate() throws {
        try dbWriter.write { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS track_features (
                    match_key      TEXT PRIMARY KEY,
                    artist         TEXT, title TEXT, album TEXT, year INTEGER,
                    file_path      TEXT NOT NULL,
                    file_mtime     REAL NOT NULL,
                    bpm            REAL, bpm_confidence REAL,
                    key_root       TEXT, key_mode TEXT, camelot TEXT,
                    energy         REAL, duration REAL,
                    tags           TEXT,
                    analyzed_at    TEXT NOT NULL
                )
            """)
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_tf_path ON track_features(file_path, file_mtime)")

            // Incremental, idempotent column adds (Track E5). No versioned
            // migration table exists here — guard each ADD by inspecting the
            // current columns so re-running migrate() is safe.
            let cols = Set(try Row.fetchAll(db, sql: "PRAGMA table_info(track_features)")
                .compactMap { $0["name"] as String? })
            func addColumn(_ name: String, _ decl: String) throws {
                if !cols.contains(name) {
                    try db.execute(sql: "ALTER TABLE track_features ADD COLUMN \(name) \(decl)")
                }
            }
            try addColumn("embedding", "BLOB")
            try addColumn("embedding_model", "TEXT")
            try addColumn("moods", "TEXT")
            try addColumn("map_x", "REAL")
            try addColumn("map_y", "REAL")
            try addColumn("attributes", "TEXT")
            // MusicBrainz genre enrichment (analyzer-side). `mb_genres` is a JSON
            // string array of controlled-vocabulary genres; `mb_checked_at` marks
            // a row as enriched (incl. "looked up, found nothing") so the worker
            // is resumable and never re-queries a finished album.
            try addColumn("mb_genres", "TEXT")
            try addColumn("mb_checked_at", "TEXT")
            // Artist-level genre fallback: when neither the album nor the recording
            // lookup found genres (MB's release/recording genre coverage is sparse —
            // ~58% of tracks came back empty), the artist almost always carries tags.
            // `mb_artist_checked_at` marks a row as having had that fallback attempted
            // (incl. "found nothing") so it's resumable and re-runs over the existing
            // checked-but-empty backlog without re-doing album lookups.
            try addColumn("mb_artist_checked_at", "TEXT")
            // Deezer global popularity (`rank`, ~0…1_000_000). `popularity_checked_at`
            // marks a row as looked up (incl. "found nothing" → popularity NULL) so
            // the worker is resumable and never re-queries a finished track.
            try addColumn("popularity", "INTEGER")
            try addColumn("popularity_checked_at", "TEXT")
            // F3: perceptual loudness (K-weighted LUFS, BS.1770) — a separate factor
            // in the DJ-set sequencer, alongside BPM/Camelot/energy. NULL until a
            // (re-)analysis computes it; the DJ builder falls back when absent.
            // `loudness_checked_at` marks a row the LoudnessBackfill has attempted
            // (incl. a failed decode → value stays NULL) so it's resumable and never
            // re-decodes a finished/unreadable file.
            try addColumn("loudness", "REAL")
            try addColumn("loudness_checked_at", "TEXT")
            // Energy on the AudioMuse v3.4.0 scale (EnergyAnalyzer). `energy_model`
            // says which scale a row is on; `energy_checked_at` marks a row the
            // backfill tried to refine (incl. an unreadable file), like loudness.
            // On first migration every old RMS value is converted to an estimate
            // on the new scale, so the whole library is on ONE scale immediately.
            let energyIsNew = !cols.contains("energy_model")
            try addColumn("energy_model", "TEXT")
            try addColumn("energy_checked_at", "TEXT")
            if energyIsNew {
                let old = try Row.fetchAll(db, sql: "SELECT match_key, energy FROM track_features WHERE energy IS NOT NULL")
                let upd = try db.makeStatement(sql: "UPDATE track_features SET energy = ?, energy_model = ? WHERE match_key = ?")
                for r in old {
                    guard let mk = r["match_key"] as String?, let e = r["energy"] as Double? else { continue }
                    try upd.execute(arguments: [EnergyAnalyzer.fromLegacyRMS(e), EnergyAnalyzer.estimatedModel, mk])
                }
            }
            // Calibration (SoundCalibration / CalibrationBackfill): energy and valence from trained heads,
            // tempo and key confirmed by Essentia/Deezer. The analyzer's own tempo/key stay in native_*;
            // `calibration_version` is the calibration file a row was last brought in line with.
            try addColumn("native_bpm", "REAL")
            try addColumn("native_bpm_confidence", "REAL")
            try addColumn("native_camelot", "TEXT")
            try addColumn("native_key_root", "TEXT")
            try addColumn("native_key_mode", "TEXT")
            try addColumn("key_confidence", "REAL")
            try addColumn("key_model", "TEXT")
            try addColumn("key_checked_at", "TEXT")
            try addColumn("native_key_confidence", "REAL")
            try addColumn("native_key_model", "TEXT")
            try addColumn("calibration_version", "TEXT")
            try addColumn("calibrated_at", "TEXT")
            // Any OTHER writer of these columns (a re-analysis, the loudness/energy backfill, an attribute
            // refresh — a dozen code paths) makes the row stale, so the next calibration pass redoes it. A new
            // tempo/key from a re-analysis also replaces the stored native value. The calibration's own writes
            // run while the row's calibrated_at is '~applying', so they do not trip it.
            // v2 fires only on a real change: writing a column back with the same value (a backfill that keeps
            // the calibrated energy) used to un-stamp the row anyway.
            try db.execute(sql: "DROP TRIGGER IF EXISTS tf_calibration_stale")
            try db.execute(sql: """
                CREATE TRIGGER IF NOT EXISTS tf_calibration_stale_v2
                AFTER UPDATE OF bpm, bpm_confidence, camelot, energy, attributes, embedding ON track_features
                WHEN NEW.calibrated_at IS NOT '~applying'
                  AND (OLD.calibration_version IS NOT NULL OR OLD.native_bpm_confidence IS NOT NULL
                       OR OLD.native_camelot IS NOT NULL)
                  AND (NEW.bpm IS NOT OLD.bpm OR NEW.bpm_confidence IS NOT OLD.bpm_confidence
                       OR NEW.camelot IS NOT OLD.camelot OR NEW.energy IS NOT OLD.energy
                       OR NEW.attributes IS NOT OLD.attributes OR NEW.embedding IS NOT OLD.embedding)
                BEGIN
                  UPDATE track_features SET
                    calibration_version = NULL,
                    native_bpm = CASE WHEN NEW.bpm IS NOT OLD.bpm THEN NULL ELSE native_bpm END,
                    native_bpm_confidence = CASE WHEN NEW.bpm IS NOT OLD.bpm THEN NULL ELSE native_bpm_confidence END,
                    native_camelot = CASE WHEN NEW.camelot IS NOT OLD.camelot THEN NULL ELSE native_camelot END,
                    native_key_root = CASE WHEN NEW.camelot IS NOT OLD.camelot THEN NULL ELSE native_key_root END,
                    native_key_mode = CASE WHEN NEW.camelot IS NOT OLD.camelot THEN NULL ELSE native_key_mode END,
                    native_key_confidence = CASE WHEN NEW.camelot IS NOT OLD.camelot THEN NULL ELSE native_key_confidence END,
                    native_key_model = CASE WHEN NEW.camelot IS NOT OLD.camelot THEN NULL ELSE native_key_model END
                  WHERE match_key = NEW.match_key;
                END
            """)
            // Dataset-sidecar identity (offline MusicMoveArr dumps). `isrc` and
            // `recording_mbid` are hard cross-source identity; `deezer_bpm` /
            // `deezer_gain` are the dump's DJ metrics (a cross-check next to the
            // native analyzer, not the source of truth). `dataset_checked_at`
            // marks a row as matched against the sidecar (incl. "no match") so
            // the importer is resumable and never redoes a finished row.
            try addColumn("isrc", "TEXT")
            try addColumn("recording_mbid", "TEXT")
            try addColumn("deezer_bpm", "REAL")
            try addColumn("deezer_gain", "REAL")
            try addColumn("dataset_checked_at", "TEXT")
            // Dataset quick-win metadata (same sidecar, same import pass): UPC hard-
            // identifies the ALBUM the way isrc does the track; `label` + `release_date`
            // are more precise than Roon's subtitle-parsed year; `explicit` is a flag
            // Roon never exposes. All NULL until a matching sidecar row supplies them.
            try addColumn("album_upc", "TEXT")
            try addColumn("label", "TEXT")
            try addColumn("release_date", "TEXT")
            try addColumn("explicit", "INTEGER")
            // Deezer genre backfill (DeezerGenreEnricher) — a second genre signal
            // alongside MusicBrainz (mb_genres), whose per-release coverage is
            // sparse. `deezer_genre_checked_at` marks a row as looked up (incl.
            // "no match") so the worker is resumable.
            try addColumn("deezer_genres", "TEXT")
            try addColumn("deezer_genre_checked_at", "TEXT")
            // Hard identity read from the file's OWN tags (MetadataReader), as
            // opposed to `isrc`/`recording_mbid` which until now could only be
            // filled by the offline dataset sidecar — a fuzzy metadata match.
            // Measured on a 385-file sample of the real library (2026-08-23):
            // 80% of files carry an ISRC in their tags while only 52% of rows had
            // one stored, so 41% of the library's hard identity was being read
            // past. `identity_source` records which of the two wrote the value
            // ('tag' beats 'dataset': the tag is IN the file). `identity_checked_at`
            // makes the backfill resumable and stops it re-reading a finished row.
            try addColumn("release_track_mbid", "TEXT")
            try addColumn("album_mbid", "TEXT")
            try addColumn("artist_mbid", "TEXT")
            try addColumn("identity_source", "TEXT")
            try addColumn("identity_checked_at", "TEXT")
            // Zero-shot CLAP tagging (ClapTagger): which vocabulary version wrote
            // this row's `tags`. NULL = legacy Ollama tags (or untagged); the
            // tagger re-stamps every row whose version lags, so bumping
            // `ClapTagVocabulary.version` retags the library resumable-y.
            try addColumn("tags_model", "TEXT")

            // Genre hierarchy (parent ← subgenre), built from MusicBrainz. `parent`
            // is NULL for a root genre (or when MB exposes no relation for it).
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS genre_taxonomy (
                    genre  TEXT PRIMARY KEY,
                    parent TEXT,
                    mbid   TEXT
                )
            """)

            // Incremental sync cursor: bumped on any mutation so `/features?since=`
            // and `/embeddings?since=` can serve deltas instead of the full corpus.
            let updatedIsNew = !cols.contains("updated_at")
            try addColumn("updated_at", "TEXT")
            if updatedIsNew {
                try db.execute(sql: "UPDATE track_features SET updated_at = analyzed_at WHERE updated_at IS NULL")
            }
            // Guarantee updated_at is never NULL so `updated_at > ?` can use idx_tf_updated_at.
            try db.execute(sql: "UPDATE track_features SET updated_at = analyzed_at WHERE updated_at IS NULL")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_tf_updated_at ON track_features(updated_at)")

            // Duplicate/twin paths that share a `match_key` owned by another file.
            // Remembering them lets subsequent walks skip the tag read completely.
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS known_twins (
                    path       TEXT PRIMARY KEY,
                    file_mtime REAL NOT NULL,
                    match_key  TEXT NOT NULL
                )
            """)
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_kt_match_key ON known_twins(match_key)")

            // Small key/value table for analyzer-internal flags — e.g. whether the
            // full MusicBrainz genre vocabulary has been fetched completely (so a
            // partial fetch is retried instead of cementing a broken hierarchy).
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS analyzer_meta (
                    key   TEXT PRIMARY KEY,
                    value TEXT
                )
            """)

            // Up to 2.1.0 a lookup during an outage was stamped as "looked up, nothing found" (measured: 24,615 rows
            // stamped faster than MusicBrainz allows, all without genres). Which stamps are false cannot be told
            // afterwards, so every fruitless one is dropped once and asked again.
            if try String.fetchOne(db, sql: "SELECT value FROM analyzer_meta WHERE key = 'fruitless_lookups_reset'") == nil {
                try db.execute(sql: """
                    UPDATE track_features SET mb_checked_at = NULL, mb_artist_checked_at = NULL
                    WHERE mb_genres IS NULL AND mb_checked_at IS NOT NULL
                """)
                try db.execute(sql: "UPDATE track_features SET deezer_genre_checked_at = NULL WHERE deezer_genres IS NULL")
                try db.execute(sql: "UPDATE track_features SET popularity_checked_at = NULL WHERE popularity IS NULL")
                try db.execute(sql: "INSERT INTO analyzer_meta (key, value) VALUES ('fruitless_lookups_reset', '1')")
            }

            // Up to 2.1.0 the tag reader took an artist id for the artist and the album artist for the album. The file
            // still has the right names, so every row is read once more and repaired (`IdentityBackfill`).
            if try String.fetchOne(db, sql: "SELECT value FROM analyzer_meta WHERE key = 'names_reread'") == nil {
                try db.execute(sql: "UPDATE track_features SET identity_checked_at = NULL")
                try db.execute(sql: "INSERT INTO analyzer_meta (key, value) VALUES ('names_reread', '1')")
            }

            // Files the walk could not analyse (nearly always damaged audio). Without this memory every daily walk
            // decoded them again, and the only list of them was the log. Read by the status service.
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS unreadable_files (
                    path       TEXT PRIMARY KEY,
                    file_mtime REAL NOT NULL,
                    attempts   INTEGER NOT NULL DEFAULT 1,
                    first_at   TEXT NOT NULL,
                    last_at    TEXT NOT NULL,
                    last_error TEXT
                )
            """)
            let unreadableCols = try Row.fetchAll(db, sql: "PRAGMA table_info(unreadable_files)")
                .compactMap { $0["name"] as? String }
            if !unreadableCols.contains("last_error") {
                try db.execute(sql: "ALTER TABLE unreadable_files ADD COLUMN last_error TEXT")
            }

            // Preview-embedding backfill memo: which library-only tracks (no local
            // file — Qobuz-added) we already tried to resolve to a Deezer 30s
            // preview, INCLUDING "looked, found nothing" — so the trickle worker
            // is resumable and never re-queries a finished track. Successful rows
            // land in track_features under a "preview://deezer/…" pseudo path.
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS preview_lookups (
                    match_key  TEXT PRIMARY KEY,
                    found      INTEGER NOT NULL DEFAULT 0,
                    checked_at TEXT NOT NULL
                )
            """)

            // Lyrics read off the music volume — `.lrc` sidecars and embedded
            // SYLT/USLT/Vorbis frames. Its own table rather than columns on
            // track_features for two reasons: a plain transcription is a few kB
            // and would multiply the size of every /features export, and the
            // backfill has to record "looked, found nothing" (found = 0) so a
            // library without lyrics is not re-read on every launch.
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS track_lyrics (
                    match_key  TEXT PRIMARY KEY,
                    plain      TEXT,
                    synced     TEXT,
                    source     TEXT,
                    found      INTEGER NOT NULL DEFAULT 0,
                    checked_at TEXT NOT NULL
                )
            """)
            // Covering index so `stats()` counts lyrics without scanning 73+ MB of inline text.
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_tl_found ON track_lyrics(found)")

            // Compact covering expression index so `stats()` never scans 493 MB of inline embedding BLOBs.
            // Integer CASE WHEN expressions ensure SQLite matches AST verbatim with 0 main-table reads.
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_tf_stats_cover ON track_features (
                    embedding_model,
                    tags_model,
                    (CASE WHEN tags IS NOT NULL THEN 1 ELSE 0 END),
                    (CASE WHEN attributes IS NOT NULL THEN 1 ELSE 0 END),
                    (CASE WHEN attributes LIKE '%"arousal"%' THEN 1 ELSE 0 END),
                    (CASE WHEN mb_genres IS NOT NULL THEN 1 ELSE 0 END),
                    (CASE WHEN deezer_genres IS NOT NULL THEN 1 ELSE 0 END),
                    (CASE WHEN popularity IS NOT NULL THEN 1 ELSE 0 END),
                    (CASE WHEN loudness IS NOT NULL THEN 1 ELSE 0 END),
                    (CASE WHEN native_camelot IS NOT NULL THEN native_key_model ELSE key_model END),
                    (CASE WHEN (isrc IS NOT NULL AND isrc != '') OR (recording_mbid IS NOT NULL AND recording_mbid != '') OR (release_track_mbid IS NOT NULL AND release_track_mbid != '') THEN 1 ELSE 0 END),
                    (CASE WHEN isrc IS NOT NULL AND isrc != '' THEN 1 ELSE 0 END)
                )
            """)
            // Covering index for `keyProgressCounts()` so `/api/analyzer/progress` skips the 493 MB table.
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_tf_key_progress ON track_features (
                    (CASE WHEN file_path NOT LIKE 'preview://%' THEN 1 ELSE 0 END),
                    (CASE WHEN native_camelot IS NOT NULL THEN native_key_model ELSE key_model END),
                    key_checked_at
                )
            """)
            // Partial indexes so MB/Deezer genre enricher queues skip already-checked rows.
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_tf_mb_pending ON track_features(artist, album)
                WHERE mb_checked_at IS NULL AND bpm IS NOT NULL
            """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_tf_deezer_pending ON track_features(artist, album)
                WHERE deezer_genre_checked_at IS NULL AND bpm IS NOT NULL
            """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_tf_mb_artist_pending ON track_features(artist)
                WHERE mb_genres IS NULL AND mb_checked_at IS NOT NULL AND mb_artist_checked_at IS NULL AND bpm IS NOT NULL
            """)
        }
    }

    // MARK: - Lyrics (from the music volume)

    /// Stored lyrics for a match key, or `nil` when nothing has been read yet.
    /// A row with `found = 0` returns a `Resolved` with no content — that is how
    /// the caller tells "checked, none" from "never checked".
    public func lyrics(matchKey: String) -> LyricsProvider.Resolved? {
        (try? dbWriter.read { db -> LyricsProvider.Resolved? in
            guard let row = try Row.fetchOne(db,
                sql: "SELECT plain, synced, source FROM track_lyrics WHERE match_key = ?",
                arguments: [matchKey]) else { return nil }
            let syncedJSON: String? = row["synced"]
            let synced = syncedJSON
                .flatMap { $0.data(using: .utf8) }
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] }
                .map { arr in
                    arr.compactMap { entry -> LRCParser.Line? in
                        guard let t = entry["time"] as? Double else { return nil }
                        return LRCParser.Line(time: t, text: entry["text"] as? String ?? "")
                    }
                }
            return LyricsProvider.Resolved(plain: row["plain"], synced: synced,
                                           source: row["source"] ?? "")
        })
    }

    /// Record what a read found — including nothing. `checkedAt` is stamped
    /// either way, which is what makes `LyricsBackfill` resumable.
    public func setLyrics(matchKey: String, lyrics: LyricsProvider.Resolved?, checkedAt: String) throws {
        let syncedJSON = lyrics?.synced
            .map { lines in lines.map { ["time": $0.time, "text": $0.text] as [String: Any] } }
            .flatMap { try? JSONSerialization.data(withJSONObject: $0) }
            .flatMap { String(data: $0, encoding: .utf8) }
        try dbWriter.write { db in
            try db.execute(sql: """
                INSERT INTO track_lyrics (match_key, plain, synced, source, found, checked_at)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(match_key) DO UPDATE SET
                  plain=excluded.plain, synced=excluded.synced, source=excluded.source,
                  found=excluded.found, checked_at=excluded.checked_at
            """, arguments: [matchKey, lyrics?.plain, syncedJSON, lyrics?.source,
                             (lyrics?.hasContent ?? false) ? 1 : 0, checkedAt])
        }
    }

    /// Rows with a real on-disk file that have never been checked for lyrics.
    /// Preview-analysed rows are excluded — there is no file to read.
    public func tracksNeedingLyrics(limit: Int) -> [(matchKey: String, filePath: String)] {
        (try? dbWriter.read { db in
            try Row.fetchAll(db, sql: """
                SELECT f.match_key AS mk, f.file_path AS path
                FROM track_features f
                LEFT JOIN track_lyrics l ON l.match_key = f.match_key
                WHERE l.match_key IS NULL
                  AND f.file_path IS NOT NULL AND f.file_path <> ''
                  AND f.file_path NOT LIKE ?
                LIMIT ?
            """, arguments: [Self.previewPathPrefix + "%", limit])
            .map { (matchKey: $0["mk"] as String? ?? "", filePath: $0["path"] as String? ?? "") }
            .filter { !$0.matchKey.isEmpty && !$0.filePath.isEmpty }
        }) ?? []
    }

    /// (tracks with lyrics, tracks checked, total analysed) — the coverage readout.
    public func lyricsCounts() -> (withLyrics: Int, checked: Int, total: Int) {
        (try? dbWriter.read { db -> (Int, Int, Int) in
            let found = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track_lyrics WHERE found = 1") ?? 0
            let checked = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track_lyrics") ?? 0
            let total = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track_features") ?? 0
            return (found, checked, total)
        }) ?? (0, 0, 0)
    }

    // MARK: - Preview-embedding backfill (Qobuz-only tracks)

    /// Marker prefix of feature rows analyzed from a streaming PREVIEW instead of
    /// a local file. Excluded from local-playback (`/audio`, playable keys);
    /// everything else — export, embeddings bundle, radios — treats them as
    /// regular analyzed tracks.
    public static let previewPathPrefix = "preview://deezer/"

    public func hasRow(matchKey: String) -> Bool {
        (try? dbWriter.read { db in
            try Bool.fetchOne(db, sql: "SELECT 1 FROM track_features WHERE match_key = ?",
                              arguments: [matchKey]) ?? false
        }) ?? false
    }

    public func previewChecked(matchKey: String) -> Bool {
        (try? dbWriter.read { db in
            try Bool.fetchOne(db, sql: "SELECT 1 FROM preview_lookups WHERE match_key = ?",
                              arguments: [matchKey]) ?? false
        }) ?? false
    }

    public func markPreviewChecked(matchKey: String, found: Bool, checkedAt: String) throws {
        try dbWriter.write { db in
            try db.execute(sql: """
                INSERT INTO preview_lookups (match_key, found, checked_at) VALUES (?, ?, ?)
                ON CONFLICT(match_key) DO UPDATE SET found=excluded.found, checked_at=excluded.checked_at
            """, arguments: [matchKey, found ? 1 : 0, checkedAt])
        }
    }

    /// Analyzed-from-preview rows currently in the store.
    public func previewRowCount() -> Int {
        (try? dbWriter.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track_features WHERE file_path LIKE ?",
                             arguments: [Self.previewPathPrefix + "%"]) ?? 0
        }) ?? 0
    }

    /// Preview lookups attempted (found or not) — the worker's resumability meter.
    public func previewCheckedCount() -> Int {
        (try? dbWriter.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM preview_lookups") ?? 0
        }) ?? 0
    }

    // MARK: - [Float] <-> BLOB

    static func blob(_ v: [Float]) -> Data { v.withUnsafeBytes { Data($0) } }
    static func floats(_ d: Data) -> [Float] {
        d.withUnsafeBytes { raw in Array(raw.bindMemory(to: Float.self)) }
    }

    /// Sub-second file mtimes don't round-trip bit-stable through Swift's
    /// `Date.timeIntervalSince1970`, so a fresh disk read drifts a few ULPs from
    /// the stored value. EXACT float equality on `file_mtime` then misses and the
    /// walker re-analyses the file every pass (v3 stagnation, 2026-07-17). Match
    /// within a tolerance far below any real file edit (which moves mtime by
    /// seconds); the sentinel -1 (markAllForReanalysis) stays far outside it.
    /// Interpolated into SQL as a compile-time constant — no user input.
    private static let mtimeMatchSQL = "abs(file_mtime - ?) < 0.5"

    public func isAnalyzed(path: String, mtime: Double) -> Bool {
        (try? dbWriter.read { db in
            try Bool.fetchOne(db, sql: "SELECT 1 FROM track_features WHERE file_path = ? AND \(Self.mtimeMatchSQL)",
                              arguments: [path, mtime]) ?? false
        }) ?? false
    }

    /// Whether a (path, mtime) row exists and the embedding model it carries.
    /// Lets the walker re-process for embeddings *without* recomputing scalars:
    /// `exists && model == currentVersion` ⇒ fully done; otherwise process.
    public func rowState(path: String, mtime: Double) -> (exists: Bool, model: String?) {
        let r = try? dbWriter.read { db in
            try Row.fetchOne(db, sql: "SELECT embedding_model FROM track_features WHERE file_path = ? AND \(Self.mtimeMatchSQL)",
                             arguments: [path, mtime])
        }
        guard let row = r else { return (false, nil) }
        return (true, row["embedding_model"] as String?)
    }

    /// Row identity as the walker sees it, looked up by the STORAGE key
    /// (`match_key`, the primary key) instead of by (file_path, file_mtime).
    ///
    /// The skip-check MUST use the same key the upsert conflicts on. `matchKey`
    /// is `primaryArtist␟cleanTitle` — album- and duration-agnostic by design —
    /// so two different files can normalise to one key (24bit/16bit versions,
    /// live vs studio, a track on both album and compilation: 13.100 files over
    /// 5.743 keys in this library). Keyed on the path, each of those files misses
    /// the other's row, re-analyses, and overwrites it in turn: the walk
    /// ping-pongs and makes zero net progress (2026-07-17 stagnation).
    ///
    /// Returns nil when no row carries this key.
    public func rowState(matchKey: String) -> (model: String?, filePath: String?, fileMtime: Double)? {
        let r = try? dbWriter.read { db in
            try Row.fetchOne(db, sql: """
                SELECT embedding_model, file_path, file_mtime FROM track_features WHERE match_key = ?
                """, arguments: [matchKey])
        }
        guard let row = r else { return nil }
        return (row["embedding_model"] as String?, row["file_path"] as String?, row["file_mtime"] as Double? ?? 0)
    }

    /// Point a row at the file's new location. The measurements stay (same recording); passes that already gave up
    /// on the old path get another try, except a key that the current estimator did determine. The tags are read again
    /// too: while the file was missing, a wrong name could not be corrected.
    public func relink(matchKey: String, path: String, mtime: Double) throws {
        let updatedAt = Self.nowISO()
        try dbWriter.write { db in
            try db.execute(sql: """
                UPDATE track_features SET file_path = ?, file_mtime = ?,
                  key_checked_at = CASE
                    WHEN (CASE WHEN native_camelot IS NOT NULL THEN native_key_model ELSE key_model END) IS ?
                    THEN key_checked_at ELSE NULL END,
                  loudness_checked_at = CASE WHEN loudness IS NULL THEN NULL ELSE loudness_checked_at END,
                  identity_checked_at = NULL,
                  updated_at = ?
                WHERE match_key = ?
                """, arguments: [path, mtime, KeyAnalyzer.model, updatedAt, matchKey])
        }
    }

    // MARK: - Known twin paths (avoids re-reading tags of duplicate files)

    /// Files that the walk does not have to analyse again: songs that are up to date, their duplicates and the files
    /// that cannot be read. An estimate for the remaining time, not a decision about one file.
    func settledFileCount(currentModel: String?) -> Int {
        (try? dbWriter.read { db in
            try Int.fetchOne(db, sql: """
                SELECT (SELECT COUNT(*) FROM track_features
                         WHERE file_mtime >= 0 AND file_path NOT LIKE ? AND (? IS NULL OR embedding_model = ?))
                     + (SELECT COUNT(*) FROM known_twins)
                     + (SELECT COUNT(*) FROM unreadable_files WHERE attempts >= ?)
                """, arguments: [Self.previewPathPrefix + "%", currentModel, currentModel, Self.unreadableAttempts])
        }) ?? nil ?? 0
    }

    /// True when `path` at `mtime` is a remembered duplicate whose owning row
    /// is already up to date (so the walk can skip reading its tags from disk).
    public func isKnownTwin(path: String, mtime: Double, currentModel: String?) -> Bool {
        (try? dbWriter.read { db in
            if let currentModel {
                return try Bool.fetchOne(db, sql: """
                    SELECT 1 FROM known_twins k
                    JOIN track_features t ON t.match_key = k.match_key
                    WHERE k.path = ? AND ABS(k.file_mtime - ?) < 0.5
                      AND t.file_mtime >= 0 AND t.embedding_model = ?
                    """, arguments: [path, mtime, currentModel]) ?? false
            } else {
                return try Bool.fetchOne(db, sql: """
                    SELECT 1 FROM known_twins k
                    JOIN track_features t ON t.match_key = k.match_key
                    WHERE k.path = ? AND ABS(k.file_mtime - ?) < 0.5
                      AND t.file_mtime >= 0
                    """, arguments: [path, mtime]) ?? false
            }
        }) ?? false
    }

    public func markKnownTwin(path: String, mtime: Double, matchKey: String) throws {
        try dbWriter.write { db in
            try db.execute(sql: """
                INSERT INTO known_twins (path, file_mtime, match_key) VALUES (?, ?, ?)
                ON CONFLICT(path) DO UPDATE SET file_mtime = excluded.file_mtime, match_key = excluded.match_key
                """, arguments: [path, mtime, matchKey])
        }
    }

    @discardableResult
    public func pruneKnownTwins(fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) throws -> Int {
        let paths = try dbWriter.read { db in try String.fetchAll(db, sql: "SELECT path FROM known_twins") }
        let gone = paths.filter { !fileExists($0) }
        guard !gone.isEmpty else { return 0 }
        try dbWriter.write { db in
            for path in gone {
                try db.execute(sql: "DELETE FROM known_twins WHERE path = ?", arguments: [path])
            }
        }
        return gone.count
    }

    // MARK: - Unreadable files (memory + UI management)

    public struct UnreadableFile: Sendable, Equatable, Identifiable {
        public var id: String { path }
        public let path: String
        public let mtime: Double
        public let attempts: Int
        public let firstAt: String
        public let lastAt: String
        public let lastError: String?

        public init(path: String, mtime: Double, attempts: Int, firstAt: String, lastAt: String, lastError: String? = nil) {
            self.path = path
            self.mtime = mtime
            self.attempts = attempts
            self.firstAt = firstAt
            self.lastAt = lastAt
            self.lastError = lastError
        }
    }

    public func unreadableFiles(limit: Int = 500) -> [UnreadableFile] {
        (try? dbWriter.read { db in
            try Row.fetchAll(db, sql: """
                SELECT path, file_mtime, attempts, first_at, last_at, last_error
                FROM unreadable_files
                ORDER BY last_at DESC
                LIMIT ?
                """, arguments: [limit]).map { r in
                UnreadableFile(
                    path: r["path"] ?? "",
                    mtime: r["file_mtime"] ?? 0,
                    attempts: r["attempts"] ?? 0,
                    firstAt: r["first_at"] ?? "",
                    lastAt: r["last_at"] ?? "",
                    lastError: r["last_error"]
                )
            }
        }) ?? []
    }

    /// The attempts stay as they are: a check is not another round.
    public func setUnreadableReason(path: String, reason: String) throws {
        try dbWriter.write { db in
            try db.execute(sql: "UPDATE unreadable_files SET last_error = ? WHERE path = ?", arguments: [reason, path])
        }
    }

    public func clearUnreadable(path: String) throws {
        try dbWriter.write { db in
            try db.execute(sql: "DELETE FROM unreadable_files WHERE path = ?", arguments: [path])
        }
    }

    public func clearAllUnreadable() throws {
        try dbWriter.write { db in
            try db.execute(sql: "DELETE FROM unreadable_files")
        }
    }

    // MARK: - Single-query stats snapshot

    public struct AnalyzerStats: Sendable, Equatable {
        public var total: Int = 0
        public var embedded: Int = 0
        public var clapV3: Int = 0
        public var tagged: Int = 0
        public var clapTagged: Int = 0
        public var missingAttributes: Int = 0
        public var missingArousal: Int = 0
        public var mbGenres: Int = 0
        public var deezerGenres: Int = 0
        public var popularity: Int = 0
        public var loudness: Int = 0
        public var currentKey: Int = 0
        public var hardIdentity: Int = 0
        public var isrc: Int = 0
        public var lyricsFound: Int = 0
        public var lyricsChecked: Int = 0
        public var unreadableCount: Int = 0
        public var databaseSizeBytes: Int64 = 0

        public init() {}
    }

    /// Reads all dashboard/pipeline counters in one aggregate pass instead of 11 separate queries.
    /// Pass a positive `maxAge` (seconds) to reuse a recent snapshot and avoid repeated full-table scans.
    public func stats(maxAge: TimeInterval = 0) -> AnalyzerStats {
        if maxAge > 0 {
            let now = ContinuousClock.now
            if let entry = cachedStats.withLock({ $0 }),
               entry.at.duration(to: now) < .seconds(maxAge) {
                return entry.stats
            }
        }
        // Single-flight coalescing: when multiple callers request cached stats simultaneously
        // (e.g. UI refresh + /health + stage callback), run one scan and let waiters
        // reuse the freshly computed snapshot instead of piling up SQLite reads.
        // An explicit `maxAge <= 0` always forces a fresh scan.
        statsFlightLock.lock()
        defer { statsFlightLock.unlock() }
        if maxAge > 0 {
            let now = ContinuousClock.now
            if let entry = cachedStats.withLock({ $0 }),
               entry.at.duration(to: now) < .seconds(maxAge) {
                return entry.stats
            }
        }
        let t0 = ContinuousClock.now
        var s = AnalyzerStats()
        if let res = try? dbWriter.read({ db -> AnalyzerStats in
            var st = AnalyzerStats()
            if let r = try Row.fetchOne(db, sql: """
                SELECT
                    COUNT(*) AS total,
                    COUNT(embedding_model) AS embedded,
                    SUM(CASE WHEN embedding_model LIKE '%-v3' THEN 1 ELSE 0 END) AS clap_v3,
                    SUM(CASE WHEN tags IS NOT NULL THEN 1 ELSE 0 END) AS tagged,
                    SUM(CASE WHEN tags_model = ? THEN 1 ELSE 0 END) AS clap_tagged,
                    SUM(CASE WHEN embedding_model IS NOT NULL AND (CASE WHEN attributes IS NOT NULL THEN 1 ELSE 0 END) = 0 THEN 1 ELSE 0 END) AS missing_attrs,
                    SUM(CASE WHEN embedding_model IS NOT NULL AND (CASE WHEN attributes IS NOT NULL THEN 1 ELSE 0 END) = 1 AND (CASE WHEN attributes LIKE '%"arousal"%' THEN 1 ELSE 0 END) = 0 THEN 1 ELSE 0 END) AS missing_arousal,
                    SUM(CASE WHEN mb_genres IS NOT NULL THEN 1 ELSE 0 END) AS mb_genres,
                    SUM(CASE WHEN deezer_genres IS NOT NULL THEN 1 ELSE 0 END) AS deezer_genres,
                    SUM(CASE WHEN popularity IS NOT NULL THEN 1 ELSE 0 END) AS popularity,
                    SUM(CASE WHEN loudness IS NOT NULL THEN 1 ELSE 0 END) AS loudness,
                    SUM(CASE WHEN (CASE WHEN native_camelot IS NOT NULL THEN native_key_model ELSE key_model END) = ? THEN 1 ELSE 0 END) AS current_key,
                    SUM(CASE WHEN (isrc IS NOT NULL AND isrc != '') OR (recording_mbid IS NOT NULL AND recording_mbid != '') OR (release_track_mbid IS NOT NULL AND release_track_mbid != '') THEN 1 ELSE 0 END) AS hard_id,
                    SUM(CASE WHEN isrc IS NOT NULL AND isrc != '' THEN 1 ELSE 0 END) AS isrc_count
                FROM track_features
                """, arguments: [ClapTagVocabulary.version, KeyAnalyzer.model]) {
                st.total = r["total"] ?? 0
                st.embedded = r["embedded"] ?? 0
                st.clapV3 = r["clap_v3"] ?? 0
                st.tagged = r["tagged"] ?? 0
                st.clapTagged = r["clap_tagged"] ?? 0
                st.missingAttributes = r["missing_attrs"] ?? 0
                st.missingArousal = r["missing_arousal"] ?? 0
                st.mbGenres = r["mb_genres"] ?? 0
                st.deezerGenres = r["deezer_genres"] ?? 0
                st.popularity = r["popularity"] ?? 0
                st.loudness = r["loudness"] ?? 0
                st.currentKey = r["current_key"] ?? 0
                st.hardIdentity = r["hard_id"] ?? 0
                st.isrc = r["isrc_count"] ?? 0
            }
            if let l = try Row.fetchOne(db, sql: """
                SELECT COUNT(*) AS checked, SUM(CASE WHEN found = 1 THEN 1 ELSE 0 END) AS found FROM track_lyrics
                """) {
                st.lyricsChecked = l["checked"] ?? 0
                st.lyricsFound = l["found"] ?? 0
            }
            st.unreadableCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM unreadable_files") ?? 0
            return st
        }) {
            s = res
        }
        s.databaseSizeBytes = databaseSizeBytes()
        let totalCount = s.total
        let snapshot = s
        cachedCount.withLock { $0 = totalCount }
        cachedStats.withLock { $0 = (snapshot, ContinuousClock.now) }
        AnalyzerDiagnostics.shared.recordDuration(category: "db", operation: "stats", durationMs: Self.elapsedMs(since: t0), slowThresholdMs: 500)
        return s
    }

    /// Attempts at an unchanged file before the walk leaves it alone. The second one covers a hiccup of the drive.
    static let unreadableAttempts = 2

    /// Remembers that this version of the file could not be analysed. A changed file starts counting again.
    public func markUnreadable(path: String, mtime: Double, at now: String, reason: String? = nil) throws {
        try dbWriter.write { db in
            try db.execute(sql: """
                INSERT INTO unreadable_files (path, file_mtime, attempts, first_at, last_at, last_error) VALUES (?, ?, 1, ?, ?, ?)
                ON CONFLICT(path) DO UPDATE SET
                  attempts = CASE WHEN ABS(file_mtime - excluded.file_mtime) < 0.5 THEN attempts + 1 ELSE 1 END,
                  first_at = CASE WHEN ABS(file_mtime - excluded.file_mtime) < 0.5 THEN first_at ELSE excluded.first_at END,
                  file_mtime = excluded.file_mtime, last_at = excluded.last_at,
                  last_error = COALESCE(excluded.last_error, last_error)
                """, arguments: [path, mtime, now, now, reason])
        }
    }

    /// True when this exact version of the file failed often enough to skip it.
    public func isUnreadable(path: String, mtime: Double) -> Bool {
        (try? dbWriter.read { db in
            try Bool.fetchOne(db, sql: """
                SELECT attempts >= ? FROM unreadable_files WHERE path = ? AND ABS(file_mtime - ?) < 0.5
                """, arguments: [Self.unreadableAttempts, path, mtime])
        }) ?? nil ?? false
    }

    /// Drops the files that are readable again, replaced by a good copy or gone.
    @discardableResult
    public func pruneUnreadable(fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) throws -> Int {
        let paths = try dbWriter.read { db in try String.fetchAll(db, sql: "SELECT path FROM unreadable_files") }
        let gone = paths.filter { !fileExists($0) }
        try dbWriter.write { db in
            for path in gone { try db.execute(sql: "DELETE FROM unreadable_files WHERE path = ?", arguments: [path]) }
            try db.execute(sql: """
                DELETE FROM unreadable_files WHERE EXISTS (
                  SELECT 1 FROM track_features t WHERE t.file_path = unreadable_files.path
                    AND t.analyzed_at > unreadable_files.last_at)
                """)
        }
        return gone.count
    }

    /// Embedding-only update keyed on `match_key` — the counterpart of
    /// `rowState(matchKey:)` for the walker's `.embeddingOnly` mode, so the write
    /// lands on the row the skip-check actually consulted.
    public func setEmbedding(matchKey: String,
                             embedding: [Float]?, model: String, moods: String?,
                             attributes: String? = nil) throws {
        let updatedAt = Self.nowISO()
        try dbWriter.write { db in
            try db.execute(sql: """
                UPDATE track_features SET embedding = ?, embedding_model = ?, moods = ?, attributes = ?, updated_at = ?
                WHERE match_key = ?
                """, arguments: [embedding.map(Self.blob), model, moods, attributes, updatedAt, matchKey])
        }
    }

    /// Update only the embedding columns for an existing row — used when scalars
    /// are already present and just the embedding needs (re)computing.
    public func setEmbedding(path: String, mtime: Double,
                             embedding: [Float]?, model: String, moods: String?,
                             attributes: String? = nil) throws {
        let updatedAt = Self.nowISO()
        try dbWriter.write { db in
            try db.execute(sql: """
                UPDATE track_features SET embedding = ?, embedding_model = ?, moods = ?, attributes = ?, updated_at = ?
                WHERE file_path = ? AND \(Self.mtimeMatchSQL)
                """, arguments: [embedding.map(Self.blob), model, moods, attributes, updatedAt, path, mtime])
        }
    }

    /// Rows that have an embedding but no attributes yet — the no-re-scan backfill
    /// set. Returns (path, mtime, embedding) so attributes can be derived from the
    /// stored vector without touching the audio file.
    public func attributeBackfillRows(limit: Int) -> [(path: String, mtime: Double, embedding: [Float])] {
        (try? dbWriter.read { db in
            try Row.fetchAll(db, sql: """
                SELECT file_path, file_mtime, embedding FROM track_features
                WHERE embedding IS NOT NULL AND attributes IS NULL LIMIT ?
                """, arguments: [limit])
        })?.compactMap { r in
            guard let blob = r["embedding"] as Data? else { return nil }
            return (r["file_path"] ?? "", r["file_mtime"] ?? 0, Self.floats(blob))
        } ?? []
    }

    /// Embedded rows whose attributes JSON is missing `key` — the re-derivation
    /// feed when a NEW axis (e.g. `arousal`) is added: the plain backfill only
    /// sees `attributes IS NULL`, so existing 4-axis rows would never gain it.
    /// Derived from the STORED embedding, so no audio is re-read.
    ///
    /// Paginated by `rowid` (NOT by the shrinking NOT-LIKE set): advancing a
    /// monotonic cursor makes the whole migration O(n), where re-running the
    /// LIKE scan from the start each batch was O(n²) — the cause of the ~5 rows/s
    /// crawl. Returns the max rowid seen so the caller advances past it.
    public func attributeRefreshRows(missingKey key: String, afterRowid: Int64, limit: Int)
        -> [(rowid: Int64, path: String, mtime: Double, embedding: [Float])] {
        (try? dbWriter.read { db in
            try Row.fetchAll(db, sql: """
                SELECT rowid, file_path, file_mtime, embedding FROM track_features
                WHERE rowid > ?
                  AND embedding IS NOT NULL
                  AND attributes IS NOT NULL
                  AND attributes NOT LIKE ?
                ORDER BY rowid LIMIT ?
                """, arguments: [afterRowid, "%\"\(key)\"%", limit])
        })?.compactMap { r in
            guard let blob = r["embedding"] as Data? else { return nil }
            return (r["rowid"] ?? 0, r["file_path"] ?? "", r["file_mtime"] ?? 0, Self.floats(blob))
        } ?? []
    }

    /// The largest rowid in the table — the pagination end sentinel.
    public func maxRowid() -> Int64 {
        (try? dbWriter.read { db in try Int64.fetchOne(db, sql: "SELECT MAX(rowid) FROM track_features") ?? 0 }) ?? 0
    }

    /// Write many (path, mtime → attributes) in ONE transaction — the re-derive
    /// path updates tens of thousands of rows, and a write-per-row is tens of
    /// thousands of WAL commits contending with the live server.
    public func setAttributesBatch(_ rows: [(path: String, mtime: Double, attributes: String)]) throws {
        guard !rows.isEmpty else { return }
        let updatedAt = Self.nowISO()
        try dbWriter.write { db in
            for r in rows {
                try db.execute(sql: "UPDATE track_features SET attributes = ?, updated_at = ? WHERE file_path = ? AND file_mtime = ?",
                               arguments: [r.attributes, updatedAt, r.path, r.mtime])
            }
        }
    }

    /// Count of embedded rows whose attributes lack `key` (drives the re-derive UI).
    public func attributesMissingKeyCount(_ key: String) -> Int {
        (try? dbWriter.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM track_features
                WHERE embedding IS NOT NULL AND attributes IS NOT NULL AND attributes NOT LIKE ?
                """, arguments: ["%\"\(key)\"%"]) ?? 0
        }) ?? 0
    }

    public func setAttributes(path: String, mtime: Double, attributes: String) throws {
        let updatedAt = Self.nowISO()
        try dbWriter.write { db in
            try db.execute(sql: "UPDATE track_features SET attributes = ?, updated_at = ? WHERE file_path = ? AND file_mtime = ?",
                           arguments: [attributes, updatedAt, path, mtime])
        }
    }

    /// Count of embedded rows still missing attributes (drives the backfill UI).
    public func missingAttributesCount() -> Int {
        (try? dbWriter.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track_features WHERE embedding IS NOT NULL AND attributes IS NULL") ?? 0
        }) ?? 0
    }

    public func upsert(_ r: TrackFeatureRow) throws {
        try upsertBatch([r])
    }

    /// Upsert many rows in ONE write transaction. A per-row `upsert()` opens a
    /// transaction (and WAL commit / fsync) each call — at 24-50k tracks that's as
    /// many commits. The walker buffers results and flushes through here.
    public func upsertBatch(_ rows: [TrackFeatureRow]) throws {
        guard !rows.isEmpty else { return }
        let t0 = ContinuousClock.now
        defer {
            AnalyzerDiagnostics.shared.recordDuration(category: "db", operation: "upsert_batch", durationMs: Self.elapsedMs(since: t0), slowThresholdMs: 1_500)
        }
        let updatedAt = Self.nowISO()
        let total = try dbWriter.write { db -> Int in
            for r in rows {
                try db.execute(sql: """
                    INSERT INTO track_features
                      (match_key, artist, title, album, year, file_path, file_mtime,
                       bpm, bpm_confidence, key_root, key_mode, camelot, energy, duration, tags, analyzed_at,
                       embedding, embedding_model, moods, attributes, loudness,
                       isrc, recording_mbid, release_track_mbid, album_mbid, artist_mbid,
                       identity_source, identity_checked_at, energy_model, key_confidence, key_model, updated_at)
                    VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                    ON CONFLICT(match_key) DO UPDATE SET
                      artist=excluded.artist, title=excluded.title, album=excluded.album, year=excluded.year,
                      file_path=excluded.file_path, file_mtime=excluded.file_mtime,
                      bpm=excluded.bpm, bpm_confidence=excluded.bpm_confidence,
                      key_root=excluded.key_root, key_mode=excluded.key_mode, camelot=excluded.camelot,
                      key_confidence=excluded.key_confidence, key_model=excluded.key_model,
                      energy=excluded.energy, energy_model=excluded.energy_model,
                      duration=excluded.duration, analyzed_at=excluded.analyzed_at,
                      -- An analysis without a vector (no CLAP model, or a failed embed) keeps the vector the
                      -- row had, with everything derived from it. Without a model the row loses its model name,
                      -- so the first walk that does have one computes the vector again.
                      embedding=COALESCE(excluded.embedding, embedding),
                      embedding_model=CASE WHEN excluded.embedding IS NOT NULL OR embedding IS NULL
                                             OR excluded.embedding_model IS NULL
                                           THEN excluded.embedding_model ELSE embedding_model END,
                      moods=CASE WHEN excluded.embedding IS NULL AND embedding IS NOT NULL
                                 THEN moods ELSE excluded.moods END,
                      attributes=CASE WHEN excluded.embedding IS NULL AND embedding IS NOT NULL
                                      THEN attributes ELSE excluded.attributes END,
                      loudness=excluded.loudness,
                      -- COALESCE, not overwrite: a file without an ISRC tag must not
                      -- wipe the one the dataset sidecar supplied. A tag that IS
                      -- present wins, because it is in the file itself.
                      isrc=COALESCE(excluded.isrc, isrc),
                      recording_mbid=COALESCE(excluded.recording_mbid, recording_mbid),
                      release_track_mbid=COALESCE(excluded.release_track_mbid, release_track_mbid),
                      album_mbid=COALESCE(excluded.album_mbid, album_mbid),
                      artist_mbid=COALESCE(excluded.artist_mbid, artist_mbid),
                      identity_source=COALESCE(excluded.identity_source, identity_source),
                      identity_checked_at=excluded.identity_checked_at,
                      updated_at=excluded.updated_at
                """, arguments: [
                    r.matchKey, r.artist, r.title, r.album, r.year, r.filePath, r.fileMtime,
                    r.bpm, r.bpmConfidence, r.keyRoot, r.keyMode, r.camelot, r.energy, r.duration, r.tags, r.analyzedAt,
                    r.embedding.map(Self.blob), r.embeddingModel, r.moods, r.attributes, r.loudness,
                    r.isrc, r.recordingMBID, r.releaseTrackMBID, r.albumMBID, r.artistMBID,
                    r.hasHardIdentity ? Self.identitySourceTag : nil, r.analyzedAt, r.energyModel,
                    r.keyConfidence, r.keyModel, updatedAt,
                ])
            }
            return try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track_features") ?? 0
        }
        cachedCount.withLock { $0 = total }
    }

    /// Mark EVERY row for full re-analysis on the next library walk. The walker
    /// looks the row up by `match_key` and treats a NEGATIVE stored `file_mtime`
    /// as an explicit re-analysis request → mode .full (scalars + embedding both
    /// recomputed — from the full track since the AudioMuse-parity defaults).
    /// The first full pass writes the file's real mtime back, so the sentinel
    /// clears itself and progress is monotone (it is not a "looks new" trick:
    /// keying the skip-check on the path made colliding files overwrite each
    /// other forever — see `rowState(matchKey:)`).
    /// Enrichment survives: the upsert's ON CONFLICT clause never touches
    /// tags/mb_genres/popularity. Returns the number of rows marked.
    @discardableResult
    public func markAllForReanalysis() throws -> Int {
        try dbWriter.write { db in
            try db.execute(sql: "UPDATE track_features SET file_mtime = -1")
            return db.changesCount
        }
    }

    /// Cheap signature of the feature corpus for HTTP response caching + the
    /// server feature-sync's change gate: any add (count), embed, tag, enrichment
    /// or attribute-backfill changes one of the COUNTs, so a stale cache is never
    /// served and clients re-pull.
    public func contentSignature() -> String {
        (try? dbWriter.read { db in
            let r = try Row.fetchOne(db, sql: """
                SELECT COUNT(*) AS c, COUNT(embedding_model) AS e, COUNT(tags) AS t, COUNT(attributes) AS a,
                       COUNT(mb_genres) AS g, COUNT(popularity) AS p, COUNT(deezer_genres) AS dg,
                       SUM(CASE WHEN attributes LIKE '%"arousal"%' THEN 1 ELSE 0 END) AS ar,
                       SUM(CASE WHEN tags_model = ? THEN 1 ELSE 0 END) AS tm,
                       COUNT(identity_checked_at) AS id,
                       MAX(MAX(COALESCE(key_checked_at, ''), COALESCE(calibrated_at, ''))) AS k,
                       strftime('%Y-%m-%dT%H:%M:%SZ', 'now', '-10 minutes') AS quiet
                FROM track_features
            """, arguments: [ClapTagVocabulary.version])
            // `g`/`p`/`dg` fold in MB, popularity and Deezer-genre progress. `ar` (arousal coverage)
            // is folded in because adding a NEW attribute AXIS to already-populated
            // `attributes` JSON leaves COUNT(attributes) unchanged — without this
            // term a re-derived axis would never propagate to clients / library.db.
            // `tm` is the same trap for the CLAP retag: it REPLACES tags in place,
            // so COUNT(tags) never moves — without this term retagged rows would
            // never reach clients.
            // `id` is the same trap once more: the identity backfill REWRITES isrc
            // in place on rows that already had a dataset value, so COUNT(isrc)
            // can stay flat while the corpus genuinely changed. Without this term
            // clients would never re-pull the corrected identity.
            // `k` is that trap for the key: KeyBackfill and the calibration replace camelot/bpm/energy in place, so
            // no COUNT moves (2026-12-22: 4.544 tracks served with an outdated key). By the hour while such a pass
            // runs — a client must not re-pull the whole corpus every 30 s — and exact once it has gone quiet.
            let stamp = r?["k"] as String? ?? "", quiet = r?["quiet"] as String? ?? ""
            let keys = stamp < quiet ? stamp : String(stamp.prefix(13))
            return "\(r?["c"] as Int? ?? 0)/\(r?["e"] as Int? ?? 0)/\(r?["t"] as Int? ?? 0)/\(r?["a"] as Int? ?? 0)/\(r?["g"] as Int? ?? 0)/\(r?["p"] as Int? ?? 0)/\(r?["ar"] as Int? ?? 0)/\(r?["tm"] as Int? ?? 0)/\(r?["id"] as Int? ?? 0)/\(r?["dg"] as Int? ?? 0)/\(keys)"
        }) ?? Self.unreadableSignature
    }

    /// The content signature when the database could not be read. An empty library has a normal signature.
    public static let unreadableSignature = "unreadable"

    /// Resolve a streamable on-disk file for a track's match key — backs the
    /// `/audio` endpoint (local playback on the phone). Tries the stored PK
    /// first, then falls back to a scan that recomputes the key under the
    /// CURRENT TrackIdentity scheme: the `/features` export re-keys this way, so
    /// a client's key can differ from an older stored PK after a normaliser
    /// change (no re-analysis needed to re-key). Returns nil when nothing maps —
    /// i.e. the track is not locally playable (e.g. a Qobuz-only library entry
    /// that was never analysed from a file).
    public func filePath(forMatchKey key: String) -> String? {
        // Preview-analyzed rows have a pseudo path — never serveable audio.
        func real(_ p: String?) -> String? {
            guard let p, !p.isEmpty, !p.hasPrefix(Self.previewPathPrefix) else { return nil }
            return p
        }
        if let p = real((try? dbWriter.read { db in
            try String.fetchOne(db, sql: "SELECT file_path FROM track_features WHERE match_key = ?",
                                arguments: [key])
        })) { return p }
        // Fallback: the stored PK is an older-scheme key. Resolve against the
        // memoized current-scheme map instead of rescanning the whole table.
        return currentKeyPathMap()[key]
    }

    /// Current-scheme `[matchKey → real file_path]` for every locally-playable
    /// row, memoized and rebuilt only when the corpus signature changes (see the
    /// pathMap field note). Only real, non-preview paths are included, so a hit is
    /// always a serveable file. First path wins on a key collision.
    private func currentKeyPathMap() -> [String: String] {
        let sig = contentSignature()
        pathMapLock.lock()
        if pathMapSig == sig, let cached = pathMap { pathMapLock.unlock(); return cached }
        pathMapLock.unlock()

        let built: [String: String] = (try? dbWriter.read { db -> [String: String] in
            let rows = try Row.fetchAll(db, sql: "SELECT artist, album, title, file_path FROM track_features")
            var m = [String: String](minimumCapacity: rows.count)
            for r in rows {
                guard let p = r["file_path"] as String?, !p.isEmpty, !p.hasPrefix(Self.previewPathPrefix) else { continue }
                let k = TrackIdentity.matchKey(artist: r["artist"], album: r["album"], title: r["title"])
                if m[k] == nil { m[k] = p }
            }
            return m
        }) ?? [:]

        pathMapLock.lock(); pathMap = built; pathMapSig = sig; pathMapLock.unlock()
        return built
    }

    /// The current-scheme match key under which each of these files was analysed, also for a second copy whose analysis
    /// sits with the first. Paths are compared in NFC; a file nobody analysed is left out.
    public func matchKeys(forPaths paths: [String]) -> [String: String] {
        let wanted = Set(paths)
        guard !wanted.isEmpty else { return [:] }
        return (try? dbWriter.read { db -> [String: String] in
            var out: [String: String] = [:], current: [String: String] = [:]
            func take(_ path: String?, _ key: String) {
                guard let path = path?.precomposedStringWithCanonicalMapping, wanted.contains(path) else { return }
                out[path] = key
            }
            let rows = try Row.fetchCursor(db, sql: "SELECT match_key, artist, album, title, file_path FROM track_features WHERE bpm IS NOT NULL")
            while let r = try rows.next() {
                let key = TrackIdentity.matchKey(artist: r["artist"], album: r["album"], title: r["title"])
                guard !key.isEmpty else { continue }
                if let stored = r["match_key"] as String? { current[stored] = key }
                take(r["file_path"], key)
            }
            let twins = try Row.fetchCursor(db, sql: "SELECT path, match_key FROM known_twins")
            while let r = try twins.next() {
                if let stored = r["match_key"] as String?, let key = current[stored] { take(r["path"], key) }
            }
            return out
        }) ?? [:]
    }

    /// The locally-playable set: every match key (current scheme) that has an
    /// on-disk file. Every analysed track has a `file_path` (NOT NULL), so this
    /// is effectively "tracks the analyser walked from disk". Recomputes keys to
    /// match the `/features` export the client syncs against.
    public func playableMatchKeys() -> Set<String> {
        // The memoized map's keys ARE the current-scheme keys of every real,
        // non-preview (i.e. locally-playable) row — the same filter this used to
        // scan for, now shared with `/audio` resolution instead of re-scanned.
        Set(currentKeyPathMap().keys)
    }

    /// Full row for a (path, mtime), including the embedding BLOB. Used by tests
    /// and the `/embeddings` export.
    public func featureRow(path: String, mtime: Double) -> TrackFeatureRow? {
        try? dbWriter.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM track_features WHERE file_path = ? AND file_mtime = ?",
                             arguments: [path, mtime]).map(Self.row)
        }
    }

    public func count() -> Int {
        let c = (try? dbWriter.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track_features") ?? 0 }) ?? 0
        cachedCount.withLock { $0 = c }
        return c
    }

    /// Number of tracks that carry a CLAP embedding — used to build the
    /// analyzer's feature-revision signature.
    public func embeddedCount() -> Int {
        (try? dbWriter.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track_features WHERE embedding IS NOT NULL") ?? 0
        }) ?? 0
    }

    public func taggedCount() -> Int {
        (try? dbWriter.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track_features WHERE tags IS NOT NULL") ?? 0 }) ?? 0
    }

    public func untagged(limit: Int) -> [TrackFeatureRow] {
        (try? dbWriter.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM track_features WHERE tags IS NULL AND bpm IS NOT NULL LIMIT ?",
                             arguments: [limit]).map(Self.row)
        }) ?? []
    }

    public func setTags(matchKey: String, tags: String) throws {
        try dbWriter.write { db in
            try db.execute(sql: "UPDATE track_features SET tags = ? WHERE match_key = ?", arguments: [tags, matchKey])
        }
    }

    // MARK: - Zero-shot CLAP tagging (ClapTagger)

    /// Rows still lacking tags from `version`: legacy Ollama tags, an older
    /// vocabulary, or no tags at all. Only embedded rows qualify — the tagger
    /// scores audio, not metadata.
    public func rowsNeedingClapTags(version: String, limit: Int) -> [(matchKey: String, embedding: [Float])] {
        (try? dbWriter.read { db in
            try Row.fetchAll(db, sql: """
                SELECT match_key, embedding FROM track_features
                WHERE embedding IS NOT NULL AND (tags_model IS NULL OR tags_model <> ?)
                LIMIT ?
                """, arguments: [version, limit]).compactMap { r in
                guard let mk = r["match_key"] as String?, let d = r["embedding"] as Data? else { return nil }
                return (mk, Self.floats(d))
            }
        }) ?? []
    }

    /// An evenly-spread sample of embeddings for per-term calibration —
    /// deterministic (rowid stride), no ORDER BY RANDOM() churn.
    public func embeddingSample(limit: Int) -> [[Float]] {
        (try? dbWriter.read { db in
            let n = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track_features WHERE embedding IS NOT NULL") ?? 0
            guard n > 0 else { return [] }
            let step = max(1, n / max(1, limit))
            return try Row.fetchAll(db, sql: """
                SELECT embedding FROM track_features
                WHERE embedding IS NOT NULL AND (rowid % ?) = 0
                LIMIT ?
                """, arguments: [step, limit]).compactMap { r in
                (r["embedding"] as Data?).map(Self.floats)
            }
        }) ?? []
    }

    /// Batch-write one tagging pass: tags + version stamp in a single write.
    public func setClapTags(_ updates: [(matchKey: String, tags: String)], model: String) throws {
        let updatedAt = Self.nowISO()
        try dbWriter.write { db in
            for u in updates {
                try db.execute(sql: "UPDATE track_features SET tags = ?, tags_model = ?, updated_at = ? WHERE match_key = ?",
                               arguments: [u.tags, model, updatedAt, u.matchKey])
            }
        }
    }

    /// Rows already stamped with `version` — the tagger's resumability meter.
    public func clapTaggedCount(version: String) -> Int {
        (try? dbWriter.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track_features WHERE tags_model = ?",
                             arguments: [version]) ?? 0
        }) ?? 0
    }

    // MARK: - MusicBrainz genre enrichment

    /// One album's analyzed tracks: a single MB release lookup enriches them all.
    public struct MBAlbumGroup: Sendable {
        public let artist: String
        public let album: String
        public let matchKeys: [String]
    }

    /// Up to `limit` albums that still have an un-enriched analyzed track. One MB
    /// lookup per album (album-level matching); `matchKeys` is every track on the
    /// album so they're all marked done in one write. Resumable: an interrupted
    /// run just re-selects the albums it didn't reach.
    public func albumsNeedingMBGenres(limit: Int) -> [MBAlbumGroup] {
        (try? dbWriter.read { db in
            let rows = try Row.fetchAll(db, sql: """
                WITH target_albums AS (
                    SELECT LOWER(artist) AS la, LOWER(album) AS lb, MIN(artist) AS artist, MIN(album) AS album
                    FROM track_features
                    WHERE mb_checked_at IS NULL AND bpm IS NOT NULL
                      AND album IS NOT NULL AND album != '' AND artist IS NOT NULL AND artist != ''
                    GROUP BY LOWER(artist), LOWER(album)
                    ORDER BY artist, album
                    LIMIT ?
                )
                SELECT ta.artist, ta.album, json_group_array(tf.match_key) AS mks
                FROM target_albums ta
                JOIN track_features tf
                  ON LOWER(tf.artist) = ta.la AND LOWER(tf.album) = ta.lb
                GROUP BY ta.la, ta.lb
                ORDER BY ta.artist, ta.album
            """, arguments: [limit])
            return rows.compactMap { r in
                guard let artist = r["artist"] as String?,
                      let album = r["album"] as String?,
                      let joined = r["mks"] as String?,
                      let mks = try? JSONDecoder().decode([String].self, from: Data(joined.utf8)) else { return nil }
                return mks.isEmpty ? nil : MBAlbumGroup(artist: artist, album: album, matchKeys: mks)
            }
        }) ?? []
    }

    /// Tracks with no album that still need a recording-level lookup (fallback).
    public func tracksNeedingMBGenres(limit: Int) -> [TrackFeatureRow] {
        (try? dbWriter.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM track_features
                WHERE mb_checked_at IS NULL AND bpm IS NOT NULL
                  AND (album IS NULL OR album = '') AND artist IS NOT NULL AND artist != ''
                LIMIT ?
            """, arguments: [limit]).map(Self.row)
        }) ?? []
    }

    /// Store the genres for a set of tracks and mark them enriched. An empty
    /// `genres` still stamps `mb_checked_at` (so a fruitless lookup isn't retried)
    /// and leaves `mb_genres` as it was: an album lookup covers every track on the
    /// album, also those that already got genres through the artist.
    public func setMBGenres(matchKeys: [String], genres: [String], checkedAt: String) throws {
        guard !matchKeys.isEmpty else { return }
        let value: String? = genres.isEmpty ? nil
            : (try? JSONSerialization.data(withJSONObject: genres)).flatMap { String(data: $0, encoding: .utf8) }
        try dbWriter.write { db in
            // match_keys per album are few; well under SQLite's 999-variable cap.
            let ph = matchKeys.map { _ in "?" }.joined(separator: ",")
            var args: [DatabaseValueConvertible?] = [value, checkedAt, checkedAt]
            args.append(contentsOf: matchKeys as [DatabaseValueConvertible])
            try db.execute(sql: "UPDATE track_features SET mb_genres = COALESCE(?, mb_genres), mb_checked_at = ?, updated_at = ? WHERE match_key IN (\(ph))",
                           arguments: StatementArguments(args))
        }
    }

    public func mbEnrichedCount() -> Int {
        (try? dbWriter.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(mb_genres) FROM track_features") ?? 0 }) ?? 0
    }

    // MARK: - Deezer genre backfill

    public struct DeezerAlbumGroup: Sendable {
        public let artist: String
        public let album: String
        public let sampleTitle: String   // Deezer search needs artist+TRACK, not artist+album
        public let matchKeys: [String]
    }

    /// Up to `limit` albums that still need a Deezer genre lookup. One track
    /// search (to resolve the Deezer album id) + one album-detail lookup per
    /// album; `matchKeys` is every track on the album so they're all marked done
    /// in one write. Resumable: an interrupted run just re-selects the albums it
    /// didn't reach.
    public func albumsNeedingDeezerGenre(limit: Int) -> [DeezerAlbumGroup] {
        (try? dbWriter.read { db in
            let rows = try Row.fetchAll(db, sql: """
                WITH target_albums AS (
                    SELECT LOWER(artist) AS la, LOWER(album) AS lb, MIN(artist) AS artist, MIN(album) AS album
                    FROM track_features
                    WHERE deezer_genre_checked_at IS NULL AND bpm IS NOT NULL
                      AND album IS NOT NULL AND album != '' AND artist IS NOT NULL AND artist != ''
                    GROUP BY LOWER(artist), LOWER(album)
                    ORDER BY artist, album
                    LIMIT ?
                )
                SELECT ta.artist, ta.album,
                       json_group_array(tf.match_key) AS mks,
                       MIN(CASE WHEN tf.title IS NOT NULL AND tf.title != '' THEN tf.title END) AS sample_title
                FROM target_albums ta
                JOIN track_features tf
                  ON LOWER(tf.artist) = ta.la AND LOWER(tf.album) = ta.lb
                GROUP BY ta.la, ta.lb
                ORDER BY ta.artist, ta.album
            """, arguments: [limit])
            return rows.compactMap { r in
                guard let artist = r["artist"] as String?,
                      let album = r["album"] as String?,
                      let joined = r["mks"] as String?,
                      let mks = try? JSONDecoder().decode([String].self, from: Data(joined.utf8)),
                      let sampleTitle = r["sample_title"] as String?, !sampleTitle.isEmpty else { return nil }
                return mks.isEmpty ? nil : DeezerAlbumGroup(artist: artist, album: album, sampleTitle: sampleTitle, matchKeys: mks)
            }
        }) ?? []
    }

    /// Store Deezer genres for a set of tracks and mark them checked. An empty
    /// `genres` still stamps `deezer_genre_checked_at` (so a fruitless lookup
    /// isn't retried) but leaves `deezer_genres` NULL.
    public func setDeezerGenres(matchKeys: [String], genres: [String], checkedAt: String) throws {
        guard !matchKeys.isEmpty else { return }
        let value: String? = genres.isEmpty ? nil
            : (try? JSONSerialization.data(withJSONObject: genres)).flatMap { String(data: $0, encoding: .utf8) }
        try dbWriter.write { db in
            let ph = matchKeys.map { _ in "?" }.joined(separator: ",")
            var args: [DatabaseValueConvertible?] = [value, checkedAt, checkedAt]
            args.append(contentsOf: matchKeys as [DatabaseValueConvertible])
            try db.execute(sql: "UPDATE track_features SET deezer_genres = COALESCE(?, deezer_genres), deezer_genre_checked_at = ?, updated_at = ? WHERE match_key IN (\(ph))",
                           arguments: StatementArguments(args))
        }
    }

    public func deezerGenreEnrichedCount() -> Int {
        (try? dbWriter.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(deezer_genres) FROM track_features") ?? 0 }) ?? 0
    }

    public func deezerGenreCheckedCount() -> Int {
        (try? dbWriter.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(deezer_genre_checked_at) FROM track_features") ?? 0 }) ?? 0
    }

    /// One artist whose tracks still lack genres after the album + recording passes.
    public struct MBArtistGroup: Sendable {
        public let artist: String
        public let matchKeys: [String]
    }

    /// Up to `limit` artists whose analyzed tracks were checked (album/recording)
    /// but got no genres, and haven't had the artist-level fallback tried yet. One
    /// MB lookup per artist covers all their genre-less tracks. Resumable via
    /// `mb_artist_checked_at`; re-runs over the existing checked-but-empty backlog.
    public func artistsNeedingMBGenres(limit: Int) -> [MBArtistGroup] {
        (try? dbWriter.read { db in
            let rows = try Row.fetchAll(db, sql: """
                WITH target_artists AS (
                    SELECT LOWER(artist) AS la, MIN(artist) AS artist
                    FROM track_features
                    WHERE mb_genres IS NULL AND mb_checked_at IS NOT NULL AND mb_artist_checked_at IS NULL
                      AND bpm IS NOT NULL AND artist IS NOT NULL AND artist != ''
                    GROUP BY LOWER(artist)
                    ORDER BY artist
                    LIMIT ?
                )
                SELECT ta.artist, json_group_array(tf.match_key) AS mks
                FROM target_artists ta
                JOIN track_features tf
                  ON LOWER(tf.artist) = ta.la
                 AND tf.mb_genres IS NULL AND tf.mb_artist_checked_at IS NULL
                GROUP BY ta.la
                ORDER BY ta.artist
            """, arguments: [limit])
            return rows.compactMap { r in
                guard let artist = r["artist"] as String?,
                      let joined = r["mks"] as String?,
                      let mks = try? JSONDecoder().decode([String].self, from: Data(joined.utf8)) else { return nil }
                return mks.isEmpty ? nil : MBArtistGroup(artist: artist, matchKeys: mks)
            }
        }) ?? []
    }

    /// Store artist-level genres for a set of tracks and mark the artist fallback
    /// attempted. An empty `genres` still stamps `mb_artist_checked_at` (so a
    /// fruitless lookup isn't retried) but leaves `mb_genres` NULL.
    public func setArtistMBGenres(matchKeys: [String], genres: [String], checkedAt: String) throws {
        guard !matchKeys.isEmpty else { return }
        let value: String? = genres.isEmpty ? nil
            : (try? JSONSerialization.data(withJSONObject: genres)).flatMap { String(data: $0, encoding: .utf8) }
        try dbWriter.write { db in
            for chunk in stride(from: 0, to: matchKeys.count, by: 400).map({ Array(matchKeys[$0..<min($0 + 400, matchKeys.count)]) }) {
                let ph = chunk.map { _ in "?" }.joined(separator: ",")
                var args: [DatabaseValueConvertible?] = [value, checkedAt, checkedAt]
                args.append(contentsOf: chunk as [DatabaseValueConvertible])
                try db.execute(sql: "UPDATE track_features SET mb_genres = ?, mb_artist_checked_at = ?, updated_at = ? WHERE match_key IN (\(ph))",
                               arguments: StatementArguments(args))
            }
        }
    }

    // MARK: - Deezer popularity enrichment

    /// One analyzed track still needing a popularity lookup.
    public struct PopularityTrack: Sendable {
        public let matchKey: String
        public let artist: String
        public let title: String
    }

    /// Up to `limit` analyzed tracks whose popularity hasn't been looked up yet.
    /// One Deezer search per track; resumable — an interrupted run just re-selects
    /// the tracks it didn't reach (rows with `popularity_checked_at IS NULL`).
    public func tracksNeedingPopularity(limit: Int) -> [PopularityTrack] {
        (try? dbWriter.read { db in
            try Row.fetchAll(db, sql: """
                SELECT match_key, artist, title FROM track_features
                WHERE popularity_checked_at IS NULL AND bpm IS NOT NULL
                  AND artist IS NOT NULL AND artist != '' AND title IS NOT NULL AND title != ''
                LIMIT ?
            """, arguments: [limit])
        })?.compactMap { r in
            guard let mk = r["match_key"] as String?,
                  let artist = r["artist"] as String?, let title = r["title"] as String? else { return nil }
            return PopularityTrack(matchKey: mk, artist: artist, title: title)
        } ?? []
    }

    /// Store a track's popularity and mark it looked up. A nil `popularity` still
    /// stamps `popularity_checked_at` (so a fruitless lookup isn't retried) but
    /// leaves the value NULL.
    public func setPopularity(matchKey: String, popularity: Int?, checkedAt: String) throws {
        try dbWriter.write { db in
            try db.execute(sql: "UPDATE track_features SET popularity = COALESCE(?, popularity), popularity_checked_at = ?, updated_at = ? WHERE match_key = ?",
                           arguments: [popularity, checkedAt, checkedAt, matchKey])
        }
    }

    /// Tracks looked up (incl. fruitless) — drives the enricher's progress UI.
    public func popularityCheckedCount() -> Int {
        (try? dbWriter.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(popularity_checked_at) FROM track_features") ?? 0 }) ?? 0
    }

    /// Tracks that got a non-NULL popularity value.
    public func popularityCount() -> Int {
        (try? dbWriter.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(popularity) FROM track_features") ?? 0 }) ?? 0
    }

    public func mbCheckedCount() -> Int {
        (try? dbWriter.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(mb_checked_at) FROM track_features") ?? 0 }) ?? 0
    }

    // MARK: - Dataset-sidecar import (MusicMoveArr)

    /// One analyzed track still needing a sidecar-match. Mirrors `PopularityTrack`.
    public struct DatasetTrack: Sendable {
        public let matchKey: String
        public let artist: String
        public let title: String
        public let album: String?
    }

    /// Up to `limit` tracks not yet matched against the dataset sidecar
    /// (`dataset_checked_at IS NULL`). Resumable, like the other enrichers.
    public func tracksNeedingDatasetCheck(limit: Int) -> [DatasetTrack] {
        (try? dbWriter.read { db in
            try Row.fetchAll(db, sql: """
                SELECT match_key, artist, title, album FROM track_features
                WHERE dataset_checked_at IS NULL
                  AND artist IS NOT NULL AND artist != '' AND title IS NOT NULL AND title != ''
                LIMIT ?
            """, arguments: [limit])
        })?.compactMap { r in
            guard let mk = r["match_key"] as String?,
                  let artist = r["artist"] as String?, let title = r["title"] as String? else { return nil }
            return DatasetTrack(matchKey: mk, artist: artist, title: title, album: r["album"])
        } ?? []
    }

    /// Store one track's sidecar match and stamp `dataset_checked_at`. All-nil
    /// (no match) still stamps the marker. Existing values are never overwritten
    /// by NULL (COALESCE); `popularity` is only filled when the API enricher
    /// hasn't set it yet (the dump's rank is the same metric, but a fresh API
    /// value beats a quarterly snapshot).
    public func setDatasetIdentity(matchKey: String, isrc: String?, recordingMbid: String?,
                                   deezerBpm: Double?, deezerGain: Double?, popularity: Int?,
                                   albumUpc: String? = nil, label: String? = nil,
                                   releaseDate: String? = nil, explicit: Bool? = nil,
                                   checkedAt: String) throws {
        try dbWriter.write { db in
            try db.execute(sql: """
                UPDATE track_features SET
                    isrc = COALESCE(?, isrc),
                    recording_mbid = COALESCE(?, recording_mbid),
                    deezer_bpm = COALESCE(?, deezer_bpm),
                    deezer_gain = COALESCE(?, deezer_gain),
                    popularity = COALESCE(popularity, ?),
                    album_upc = COALESCE(?, album_upc),
                    label = COALESCE(?, label),
                    release_date = COALESCE(?, release_date),
                    explicit = COALESCE(?, explicit),
                    dataset_checked_at = ?,
                    updated_at = ?
                WHERE match_key = ?
            """, arguments: [isrc, recordingMbid, deezerBpm, deezerGain, popularity,
                             albumUpc, label, releaseDate, explicit.map { $0 ? 1 : 0 },
                             checkedAt, checkedAt, matchKey])
        }
    }

    /// Rows matched against the sidecar (incl. "no match") — progress meter.
    public func datasetCheckedCount() -> Int {
        (try? dbWriter.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(dataset_checked_at) FROM track_features") ?? 0 }) ?? 0
    }

    /// Rows that got an ISRC — the identity yield of the import.
    public func isrcCount() -> Int {
        (try? dbWriter.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(isrc) FROM track_features") ?? 0 }) ?? 0
    }

    // MARK: - Key backfill (learned HPCP estimator)

    /// Up to `limit` file-backed rows whose key was not estimated by the current `KeyAnalyzer.model` and that
    /// the key backfill has not attempted yet (`key_checked_at`, also stamped on a failed decode).
    public func tracksNeedingKey(limit: Int) -> [LoudnessTrack] {
        (try? dbWriter.read { db in
            try Row.fetchAll(db, sql: """
                SELECT match_key, file_path, file_mtime FROM track_features
                WHERE (CASE WHEN native_camelot IS NOT NULL THEN native_key_model ELSE key_model END) IS NOT ?
                  AND key_checked_at IS NULL
                  AND file_path IS NOT NULL AND file_path != '' AND file_path NOT LIKE ?
                LIMIT ?
            """, arguments: [KeyAnalyzer.model, Self.previewPathPrefix + "%", limit])
        })?.compactMap { r in
            guard let mk = r["match_key"] as String?, let p = r["file_path"] as String? else { return nil }
            return LoudnessTrack(matchKey: mk, filePath: p, mtime: r["file_mtime"] as Double? ?? 0)
        } ?? []
    }

    /// Rows whose key comes from the current estimator (visible or kept under a calibration override).
    public func currentKeyCount() -> Int {
        (try? dbWriter.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM track_features
                WHERE (CASE WHEN native_camelot IS NOT NULL THEN native_key_model ELSE key_model END) = ?
            """, arguments: [KeyAnalyzer.model]) ?? 0
        }) ?? 0
    }

    /// Store a re-estimated key. A row whose key the calibration overrides (Essentia) keeps showing that key;
    /// the new estimate goes into native_* so it comes back if the override ever goes. The write does not
    /// make the row's calibration stale (energy/valence/tempo did not change). A nil key (decode failed)
    /// only stamps `key_checked_at`, so the file is not retried in a loop.
    public func setKeyBackfill(matchKey: String, camelot: String?, root: String?, mode: String?,
                               confidence: Double?, checkedAt: String) throws {
        try setKeyBackfillBatch([(matchKey: matchKey, camelot: camelot, root: root, mode: mode, confidence: confidence)],
                                checkedAt: checkedAt)
    }

    public func setKeyBackfillBatch(
        _ updates: [(matchKey: String, camelot: String?, root: String?, mode: String?, confidence: Double?)],
        checkedAt: String
    ) throws {
        guard !updates.isEmpty else { return }
        try dbWriter.write { db in
            let failed = try db.makeStatement(sql: "UPDATE track_features SET key_checked_at = ?, updated_at = ? WHERE match_key = ?")
            let readStamp = try db.makeStatement(sql: "SELECT calibrated_at FROM track_features WHERE match_key = ?")
            let writeKey = try db.makeStatement(sql: """
                UPDATE track_features SET
                  calibrated_at = '~applying',
                  camelot = CASE WHEN native_camelot IS NULL THEN :c ELSE camelot END,
                  key_root = CASE WHEN native_camelot IS NULL THEN :r ELSE key_root END,
                  key_mode = CASE WHEN native_camelot IS NULL THEN :m ELSE key_mode END,
                  key_confidence = CASE WHEN native_camelot IS NULL THEN :k ELSE key_confidence END,
                  key_model = CASE WHEN native_camelot IS NULL THEN :model ELSE key_model END,
                  native_camelot = CASE WHEN native_camelot IS NULL THEN NULL ELSE :c END,
                  native_key_root = CASE WHEN native_camelot IS NULL THEN NULL ELSE :r END,
                  native_key_mode = CASE WHEN native_camelot IS NULL THEN NULL ELSE :m END,
                  native_key_confidence = CASE WHEN native_camelot IS NULL THEN NULL ELSE :k END,
                  native_key_model = CASE WHEN native_camelot IS NULL THEN NULL ELSE :model END,
                  key_checked_at = :at,
                  updated_at = :at
                WHERE match_key = :mk
            """)
            let restoreStamp = try db.makeStatement(sql: "UPDATE track_features SET calibrated_at = ? WHERE match_key = ?")
            for u in updates {
                guard let camelot = u.camelot else {
                    try failed.execute(arguments: [checkedAt, checkedAt, u.matchKey])
                    continue
                }
                let stamp: String? = try String.fetchOne(readStamp, arguments: [u.matchKey])
                try writeKey.execute(arguments: ["c": camelot, "r": u.root, "m": u.mode, "k": u.confidence,
                                                 "model": KeyAnalyzer.model, "at": checkedAt, "mk": u.matchKey])
                try restoreStamp.execute(arguments: [stamp, u.matchKey])
            }
        }
    }

    // MARK: - Loudness backfill (F3)

    /// One analyzed track still needing its perceptual loudness computed. Carries
    /// the on-disk path + mtime so the backfill can decode the same excerpt a live
    /// analysis would.
    public struct LoudnessTrack: Sendable {
        public let matchKey: String
        public let filePath: String
        public let mtime: Double
    }

    /// Up to `limit` analyzed tracks whose loudness hasn't been computed yet.
    /// Resumable: rows the backfill already attempted carry `loudness_checked_at`
    /// (even a failed decode), so an interrupted run continues where it left off and
    /// an unreadable file is never retried in a loop. Freshly-analyzed rows already
    /// have `loudness` set, so they're excluded up front.
    public func tracksNeedingLoudness(limit: Int) -> [LoudnessTrack] {
        (try? dbWriter.read { db in
            try Row.fetchAll(db, sql: """
                SELECT match_key, file_path, file_mtime FROM track_features
                WHERE ((loudness IS NULL AND loudness_checked_at IS NULL)
                       OR (energy_model NOT IN (?, ?) AND energy_checked_at IS NULL))
                  AND bpm IS NOT NULL AND file_path IS NOT NULL AND file_path != ''
                LIMIT ?
            """, arguments: [EnergyAnalyzer.model, SoundCalibration.energyModel, limit])
        })?.compactMap { r in
            guard let mk = r["match_key"] as String?, let p = r["file_path"] as String? else { return nil }
            return LoudnessTrack(matchKey: mk, filePath: p, mtime: r["file_mtime"] as Double? ?? 0)
        } ?? []
    }

    /// Store a track's loudness and mark it attempted. A nil `loudness` (decode
    /// failed) still stamps `loudness_checked_at` so the file isn't re-decoded.
    public func setLoudness(matchKey: String, loudness: Double?, checkedAt: String) throws {
        try dbWriter.write { db in
            try db.execute(sql: "UPDATE track_features SET loudness = ?, loudness_checked_at = ?, updated_at = ? WHERE match_key = ?",
                           arguments: [loudness, checkedAt, checkedAt, matchKey])
        }
    }

    /// One backfill result: loudness (only filled where it was missing — an existing
    /// value is kept) and energy on the current scale. Both get their `_checked_at`
    /// stamp, so a file that cannot be decoded is never retried in a loop.
    /// Energy from the calibration (`SoundCalibration.energyModel`) is already current: it is never replaced
    /// by the level-based value, and such rows are not selected for an energy pass at all (otherwise every
    /// calibrated row is decoded again, flipped to the level scale and calibrated back).
    public func setBackfill(matchKey: String, loudness: Double?, energy: Double?, checkedAt: String) throws {
        try setBackfillBatch([(matchKey: matchKey, loudness: loudness, energy: energy)], checkedAt: checkedAt)
    }

    public func setBackfillBatch(
        _ updates: [(matchKey: String, loudness: Double?, energy: Double?)],
        checkedAt: String
    ) throws {
        guard !updates.isEmpty else { return }
        try dbWriter.write { db in
            let stmt = try db.makeStatement(sql: """
                UPDATE track_features SET
                  loudness = COALESCE(loudness, :l),
                  loudness_checked_at = COALESCE(loudness_checked_at, :at),
                  energy = CASE WHEN energy_model = :cal THEN energy ELSE COALESCE(:e, energy) END,
                  energy_model = CASE WHEN energy_model = :cal OR :e IS NULL THEN energy_model ELSE :model END,
                  energy_checked_at = :at,
                  updated_at = :at
                WHERE match_key = :mk
            """)
            for u in updates {
                try stmt.execute(arguments: ["l": u.loudness, "at": checkedAt, "e": u.energy,
                                             "cal": SoundCalibration.energyModel,
                                             "model": EnergyAnalyzer.model, "mk": u.matchKey])
            }
        }
    }

    // MARK: - Calibration (SoundCalibration)

    public struct CalibrationRow: Sendable {
        public let matchKey: String
        public let embedding: [Float]?
        public let embeddingModel: String?
    }

    public struct CalibrationUpdate: Sendable {
        public let matchKey: String
        public var energy: Double?
        public var valence: Double?
        public var override: SoundCalibration.Override?

        public init(matchKey: String, energy: Double? = nil, valence: Double? = nil,
                    override: SoundCalibration.Override? = nil) {
            self.matchKey = matchKey
            self.energy = energy
            self.valence = valence
            self.override = override
        }
    }

    /// Up to `limit` rows not yet brought in line with calibration `version` (new rows, stale rows, or all of
    /// them after a new calibration). Ordered by match_key so a batch loop walks forward deterministically.
    public func rowsNeedingCalibration(version: String, after: String = "", limit: Int) -> [CalibrationRow] {
        (try? dbWriter.read { db in
            try Row.fetchAll(db, sql: """
                SELECT match_key, embedding, embedding_model FROM track_features
                WHERE calibration_version IS NOT ? AND match_key > ?
                ORDER BY match_key LIMIT ?
            """, arguments: [version, after, limit])
        })?.compactMap { r in
            guard let mk = r["match_key"] as String? else { return nil }
            let data = r["embedding"] as Data?
            return CalibrationRow(matchKey: mk, embedding: data.map(Self.floats), embeddingModel: r["embedding_model"])
        } ?? []
    }

    /// Apply one batch in ONE transaction and stamp every row with `version` (also rows with nothing to
    /// change, so they are not visited again).
    /// - energy replaces the level-based value (energy_model `clap-moods-v1`); valence goes into attributes.valence.
    /// - an override moves the analyzer's own tempo/key into native_* the first time (never an earlier override);
    ///   a row that had an override but no longer does gets its own measurement back.
    /// Each row is first marked '~applying' (calibrated_at), so the stale-trigger ignores these writes.
    public func applyCalibration(_ updates: [CalibrationUpdate], version: String, at: String) throws {
        guard !updates.isEmpty else { return }
        try dbWriter.write { db in
            let unstamp = try db.makeStatement(sql: """
                UPDATE track_features SET calibration_version = NULL, calibrated_at = '~applying' WHERE match_key = ?
            """)
            let energy = try db.makeStatement(sql: "UPDATE track_features SET energy = ?, energy_model = ? WHERE match_key = ?")
            let valence = try db.makeStatement(sql: """
                UPDATE track_features SET attributes = json_set(COALESCE(attributes, '{}'), '$.valence', ?) WHERE match_key = ?
            """)
            // native_bpm_confidence -1 = "the analyzer had no confidence"; its presence marks a kept native tempo
            let bpm = try db.makeStatement(sql: """
                UPDATE track_features SET
                  native_bpm = CASE WHEN native_bpm_confidence IS NULL THEN bpm ELSE native_bpm END,
                  native_bpm_confidence = COALESCE(native_bpm_confidence, bpm_confidence, -1),
                  bpm = ?, bpm_confidence = ?
                WHERE match_key = ?
            """)
            let restoreBpm = try db.makeStatement(sql: """
                UPDATE track_features SET bpm = native_bpm, bpm_confidence = NULLIF(native_bpm_confidence, -1),
                  native_bpm = NULL, native_bpm_confidence = NULL
                WHERE match_key = ? AND native_bpm_confidence IS NOT NULL
            """)
            // native_camelot '' = "the analyzer had no key"; its presence marks a kept native key
            let key = try db.makeStatement(sql: """
                UPDATE track_features SET
                  native_key_root = CASE WHEN native_camelot IS NULL THEN key_root ELSE native_key_root END,
                  native_key_mode = CASE WHEN native_camelot IS NULL THEN key_mode ELSE native_key_mode END,
                  native_key_confidence = CASE WHEN native_camelot IS NULL THEN key_confidence ELSE native_key_confidence END,
                  native_key_model = CASE WHEN native_camelot IS NULL THEN key_model ELSE native_key_model END,
                  native_camelot = COALESCE(native_camelot, camelot, ''),
                  camelot = ?, key_root = ?, key_mode = ?, key_confidence = ?, key_model = ?
                WHERE match_key = ?
            """)
            let restoreKey = try db.makeStatement(sql: """
                UPDATE track_features SET camelot = NULLIF(native_camelot, ''), key_root = native_key_root,
                  key_mode = native_key_mode, key_confidence = native_key_confidence, key_model = native_key_model,
                  native_camelot = NULL, native_key_root = NULL, native_key_mode = NULL,
                  native_key_confidence = NULL, native_key_model = NULL
                WHERE match_key = ? AND native_camelot IS NOT NULL
            """)
            let stamp = try db.makeStatement(sql: """
                UPDATE track_features SET calibration_version = ?, calibrated_at = ?, updated_at = ? WHERE match_key = ?
            """)
            for u in updates {
                try unstamp.execute(arguments: [u.matchKey])
                if let e = u.energy {
                    try energy.execute(arguments: [e, SoundCalibration.energyModel, u.matchKey])
                }
                if let v = u.valence {
                    try valence.execute(arguments: [v, u.matchKey])
                }
                if let b = u.override?.bpm {
                    try bpm.execute(arguments: [b, u.override?.bpmConfidence, u.matchKey])
                } else {
                    try restoreBpm.execute(arguments: [u.matchKey])
                }
                if let c = u.override?.camelot, let rm = SoundCalibration.keyRootMode(camelot: c) {
                    try key.execute(arguments: [c, rm.root, rm.mode, u.override?.keyConfidence,
                                                SoundCalibration.overrideKeyModel, u.matchKey])
                } else {
                    try restoreKey.execute(arguments: [u.matchKey])
                }
                try stamp.execute(arguments: [version, at, at, u.matchKey])
            }
        }
    }

    /// Rows brought in line with calibration `version` (for progress).
    public func calibratedCount(version: String) -> Int {
        (try? dbWriter.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track_features WHERE calibration_version = ?",
                             arguments: [version]) ?? 0
        }) ?? 0
    }

    /// Loads one embedding per `match_key` matching `model`, for in-process calibration training.
    public func embeddingsForCalibration(model: String) -> [(key: String, vec: [Float])] {
        (try? dbWriter.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT match_key, embedding FROM track_features
                WHERE embedding IS NOT NULL AND embedding_model = ?
                GROUP BY match_key
                ORDER BY match_key
            """, arguments: [model])
            return rows.compactMap { r in
                guard let mk = r["match_key"] as String?,
                      let data = r["embedding"] as Data?,
                      data.count >= 16,
                      data.count % 4 == 0 else { return nil }
                let vec = data.withUnsafeBytes { raw in Array(raw.bindMemory(to: Float.self)) }
                return (mk, vec)
            }
        }) ?? []
    }

    /// How many rows already carry energy on the current scale (for progress).
    public func energyCurrentCount() -> Int {
        (try? dbWriter.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track_features WHERE energy_model = ?",
                             arguments: [EnergyAnalyzer.model]) ?? 0
        }) ?? 0
    }

    // MARK: - Hard identity (ISRC / MusicBrainz ids, read from the file's tags)

    /// `identity_source` value meaning "read from the file's own tags". The other
    /// writer of `isrc`/`recording_mbid` is the offline dataset sidecar, whose
    /// match is fuzzy metadata — where both have an opinion, the tag wins.
    public static let identitySourceTag = "tag"

    public struct IdentityCandidate: Sendable {
        public let matchKey: String
        public let filePath: String
        public let fileMtime: Double
        public let artist: String?
        public let album: String?
        public let title: String?
    }

    /// Rows whose tags have never been read for identity. Resumable: a row is
    /// stamped `identity_checked_at` even when the file carries nothing, so it is
    /// never re-read.
    public func tracksNeedingIdentity(limit: Int) -> [IdentityCandidate] {
        (try? dbWriter.read { db in
            try Row.fetchAll(db, sql: """
                SELECT match_key, file_path, file_mtime, artist, album, title FROM track_features
                WHERE identity_checked_at IS NULL
                  AND file_path IS NOT NULL AND file_path != ''
                LIMIT ?
            """, arguments: [limit])
        })?.compactMap { r in
            guard let mk = r["match_key"] as String?, let p = r["file_path"] as String? else { return nil }
            return IdentityCandidate(matchKey: mk, filePath: p, fileMtime: r["file_mtime"] as Double? ?? 0,
                                     artist: r["artist"] as String?, album: r["album"] as String?,
                                     title: r["title"] as String?)
        } ?? []
    }

    /// Store what the tags said and mark the row read. Each id is COALESCEd so a
    /// file without the tag keeps whatever the dataset sidecar supplied; a tag
    /// that IS present overwrites it. `identity_source` only claims 'tag' when
    /// the file actually yielded something.
    public func setIdentity(matchKey: String, isrc: String?, recordingMBID: String?,
                            releaseTrackMBID: String?, albumMBID: String?, artistMBID: String?,
                            checkedAt: String) throws {
        try setIdentityBatch([(matchKey: matchKey, isrc: isrc, recordingMBID: recordingMBID,
                               releaseTrackMBID: releaseTrackMBID, albumMBID: albumMBID, artistMBID: artistMBID)],
                             checkedAt: checkedAt)
    }

    public func setIdentityBatch(
        _ updates: [(matchKey: String, isrc: String?, recordingMBID: String?,
                     releaseTrackMBID: String?, albumMBID: String?, artistMBID: String?)],
        checkedAt: String
    ) throws {
        guard !updates.isEmpty else { return }
        try dbWriter.write { db in
            let stmt = try db.makeStatement(sql: """
                UPDATE track_features SET
                  isrc = COALESCE(?, isrc),
                  recording_mbid = COALESCE(?, recording_mbid),
                  release_track_mbid = COALESCE(?, release_track_mbid),
                  album_mbid = COALESCE(?, album_mbid),
                  artist_mbid = COALESCE(?, artist_mbid),
                  identity_source = CASE WHEN ? THEN ? ELSE identity_source END,
                  identity_checked_at = ?,
                  updated_at = ?
                WHERE match_key = ?
            """)
            for u in updates {
                let found = u.isrc != nil || u.recordingMBID != nil || u.releaseTrackMBID != nil
                    || u.albumMBID != nil || u.artistMBID != nil
                try stmt.execute(arguments: [u.isrc, u.recordingMBID, u.releaseTrackMBID, u.albumMBID, u.artistMBID,
                                             found, Self.identitySourceTag, checkedAt, checkedAt, u.matchKey])
            }
        }
    }

    public func setLyricsBatch(
        _ updates: [(matchKey: String, lyrics: LyricsProvider.Resolved?)],
        checkedAt: String
    ) throws {
        guard !updates.isEmpty else { return }
        try dbWriter.write { db in
            let stmt = try db.makeStatement(sql: """
                INSERT INTO track_lyrics (match_key, plain, synced, source, found, checked_at)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(match_key) DO UPDATE SET
                  plain=excluded.plain, synced=excluded.synced, source=excluded.source,
                  found=excluded.found, checked_at=excluded.checked_at
            """)
            for u in updates {
                let syncedJSON = u.lyrics?.synced
                    .map { lines in lines.map { ["time": $0.time, "text": $0.text] as [String: Any] } }
                    .flatMap { try? JSONSerialization.data(withJSONObject: $0) }
                    .flatMap { String(data: $0, encoding: .utf8) }
                try stmt.execute(arguments: [u.matchKey, u.lyrics?.plain, syncedJSON, u.lyrics?.source,
                                             (u.lyrics?.hasContent ?? false) ? 1 : 0, checkedAt])
            }
        }
    }

    /// Outcome of repairing a row whose artist, album or title held something else
    /// than the name (an id, or the artist as album; see `IdentityBackfill`).
    public enum IdentityRepair: String, Sendable { case renamed, rekeyed, droppedDuplicate }

    /// Put the real names back, and move the row to the key those names produce.
    ///
    /// If the key was built from the wrong name, the correct key is a different
    /// string — and `match_key` is the primary key. Three outcomes: the key is
    /// unchanged (just rename), the correct key is free (rename + rekey), or a
    /// correct row already exists (this one is a duplicate of it — drop it, or
    /// the library shows the track twice).
    ///
    /// Lookups that found nothing under the old name are asked again.
    /// `title` nil keeps the stored title.
    @discardableResult
    public func repairIdentityNames(matchKey: String, artist: String?, album: String?, title: String? = nil,
                                    newMatchKey: String) throws -> IdentityRepair {
        let askAgain = """
            mb_checked_at = CASE WHEN mb_genres IS NULL THEN NULL ELSE mb_checked_at END,
            mb_artist_checked_at = CASE WHEN mb_genres IS NULL THEN NULL ELSE mb_artist_checked_at END,
            deezer_genre_checked_at = CASE WHEN deezer_genres IS NULL THEN NULL ELSE deezer_genre_checked_at END,
            popularity_checked_at = CASE WHEN popularity IS NULL THEN NULL ELSE popularity_checked_at END
            """
        return try dbWriter.write { db in
            let updatedAt = Self.nowISO()
            guard newMatchKey != matchKey,
                  !newMatchKey.replacingOccurrences(of: "\u{1f}", with: "").isEmpty else {
                try db.execute(sql: """
                    UPDATE track_features SET artist = ?, album = ?, title = COALESCE(?, title), updated_at = ?, \(askAgain)
                    WHERE match_key = ?
                """, arguments: [artist, album, title, updatedAt, matchKey])
                return .renamed
            }
            let taken = try Bool.fetchOne(
                db, sql: "SELECT EXISTS(SELECT 1 FROM track_features WHERE match_key = ?)",
                arguments: [newMatchKey]) ?? false
            if taken {
                try db.execute(sql: "DELETE FROM track_features WHERE match_key = ?", arguments: [matchKey])
                try db.execute(sql: "DELETE FROM track_lyrics WHERE match_key = ?", arguments: [matchKey])
                return .droppedDuplicate
            }
            try db.execute(sql: """
                UPDATE track_features SET match_key = ?, artist = ?, album = ?, title = COALESCE(?, title), updated_at = ?,
                \(askAgain) WHERE match_key = ?
            """, arguments: [newMatchKey, artist, album, title, updatedAt, matchKey])
            try db.execute(sql: "UPDATE OR REPLACE track_lyrics SET match_key = ? WHERE match_key = ?",
                           arguments: [newMatchKey, matchKey])
            return .rekeyed
        }
    }

    /// Rows whose tags have been read — drives the backfill progress UI.
    public func identityCheckedCount() -> Int {
        (try? dbWriter.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(identity_checked_at) FROM track_features") ?? 0
        }) ?? 0
    }

    /// Rows carrying at least one hard identifier — the number that matters.
    public func hardIdentityCount() -> Int {
        (try? dbWriter.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM track_features
                WHERE (isrc IS NOT NULL AND isrc != '')
                   OR (recording_mbid IS NOT NULL AND recording_mbid != '')
                   OR (release_track_mbid IS NOT NULL AND release_track_mbid != '')
            """) ?? 0
        }) ?? 0
    }

    /// Tracks that have a non-NULL loudness value — drives the backfill progress UI.
    public func loudnessCount() -> Int {
        (try? dbWriter.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(loudness) FROM track_features") ?? 0 }) ?? 0
    }

    /// Distinct genre names appearing across all enriched tracks — the set whose
    /// parents are worth resolving (we don't fetch relations for the ~2000 genres
    /// nobody in this library uses).
    public func genresInUse() -> Set<String> {
        let rows = (try? dbWriter.read { db in
            try String.fetchAll(db, sql: "SELECT mb_genres FROM track_features WHERE mb_genres IS NOT NULL")
        }) ?? []
        var set = Set<String>()
        for s in rows {
            if let d = s.data(using: .utf8), let arr = try? JSONSerialization.jsonObject(with: d) as? [String] {
                for g in arr { set.insert(g) }
            }
        }
        return set
    }

    // MARK: - Genre taxonomy

    /// Upsert the flat genre vocabulary (name + MBID), leaving `parent` untouched.
    public func upsertGenres(_ nodes: [MusicBrainzClient.GenreNode]) throws {
        guard !nodes.isEmpty else { return }
        try dbWriter.write { db in
            for n in nodes {
                try db.execute(sql: """
                    INSERT INTO genre_taxonomy (genre, mbid) VALUES (?, ?)
                    ON CONFLICT(genre) DO UPDATE SET mbid = excluded.mbid
                """, arguments: [n.name, n.mbid])
            }
        }
    }

    public func setGenreParent(genre: String, parent: String?) throws {
        try dbWriter.write { db in
            try db.execute(sql: """
                INSERT INTO genre_taxonomy (genre, parent) VALUES (?, ?)
                ON CONFLICT(genre) DO UPDATE SET parent = excluded.parent
            """, arguments: [genre, parent])
        }
    }

    public func genreMBID(_ genre: String) -> String? {
        (try? dbWriter.read { db in
            try String.fetchOne(db, sql: "SELECT mbid FROM genre_taxonomy WHERE genre = ?", arguments: [genre])
        })
    }

    /// Of `names`, the genres whose parent relation hasn't been resolved yet —
    /// no taxonomy row, or `parent IS NULL`. Roots are stamped with an empty
    /// string (`setGenreParent("")`) so they count as resolved and aren't
    /// re-queried every run.
    public func unresolvedParentGenres(_ names: Set<String>) -> [String] {
        guard !names.isEmpty else { return [] }
        let resolved = Set((try? dbWriter.read { db in
            try String.fetchAll(db, sql: "SELECT genre FROM genre_taxonomy WHERE parent IS NOT NULL")
        }) ?? [])
        return names.filter { !resolved.contains($0) }
    }

    public func taxonomyCount() -> Int {
        (try? dbWriter.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM genre_taxonomy") ?? 0 }) ?? 0
    }

    /// Whether the full MusicBrainz genre vocabulary has been fetched COMPLETELY at
    /// least once. Until it has, `buildTaxonomy` must not treat a genre missing
    /// from `genre_taxonomy` as a free-text root — it may simply live on a page a
    /// transient failure skipped. Replaces the old `taxonomyCount() == 0` guard,
    /// which let one successful page declare the whole vocabulary done.
    public func taxonomyComplete() -> Bool {
        let v = (try? dbWriter.read { db in
            try String.fetchOne(db, sql: "SELECT value FROM analyzer_meta WHERE key = 'taxonomy_complete'")
        })
        return v == "1"
    }

    public func markTaxonomyComplete() throws {
        try dbWriter.write { db in
            try db.execute(sql: """
                INSERT INTO analyzer_meta (key, value) VALUES ('taxonomy_complete', '1')
                ON CONFLICT(key) DO UPDATE SET value = '1'
            """)
        }
    }

    /// Clear provisional root markers (`parent = ''`) so they're re-resolved. Run
    /// once when the vocabulary first becomes complete: a genre stamped as a root
    /// by an earlier *incomplete* run may actually be a subgenre whose parent lived
    /// on a page that hadn't been fetched yet. Resetting costs at most one MB
    /// relation lookup per current root and heals an already-corrupted tree without
    /// a manual DB wipe.
    public func resetProvisionalRoots() throws {
        try dbWriter.write { db in
            try db.execute(sql: "UPDATE genre_taxonomy SET parent = NULL WHERE parent = ''")
        }
    }

    /// The whole genre tree as `[{genre, parent?, mbid?}]` for the `/genres`
    /// endpoint. Only genres that have a parent OR appear in the library matter
    /// to clients, but the vocabulary is small (~2000) so we serve it whole.
    public func taxonomyJSON() -> Data {
        let rows = (try? dbWriter.read { db in
            try Row.fetchAll(db, sql: "SELECT genre, parent, mbid FROM genre_taxonomy")
        }) ?? []
        var arr: [[String: Any]] = []
        arr.reserveCapacity(rows.count)
        for r in rows {
            guard let g = r["genre"] as String? else { continue }
            var o: [String: Any] = ["genre": g]
            if let p = r["parent"] as String? { o["parent"] = p }
            if let m = r["mbid"] as String? { o["mbid"] = m }
            arr.append(o)
        }
        return (try? JSONSerialization.data(withJSONObject: arr)) ?? Data("[]".utf8)
    }

    /// `includeEmbedding` adds the 512-dim vector as base64 (Float32 LE) per
    /// track — large, so off by default; the binary `/embeddings` endpoint is
    /// the preferred bulk path. `moods` + `embedding_model` are always included
    /// (small) and backward-compatible (older clients ignore unknown keys).
    ///
    /// One object per key: rows under an older key scheme come out with the same fresh key as the current row (4.983
    /// keys were in here twice on 2026-12-22, some with a different key or tempo), and which one a client kept
    /// depended on the order. The current row wins; fields only the older one has are kept.
    public func exportJSON(includeEmbedding: Bool = false, since: String? = nil) -> Data {
        let t0 = ContinuousClock.now
        defer {
            AnalyzerDiagnostics.shared.recordDuration(
                category: "db", operation: since == nil ? "export_json" : "export_json_since",
                durationMs: Self.elapsedMs(since: t0), slowThresholdMs: since == nil ? 5_000 : 1_000
            )
        }
        let sinceFilter = (since?.isEmpty == false) ? since : nil
        let rows: [Row] = (try? dbWriter.read { db -> [Row] in
            let whereClause = sinceFilter != nil
                ? "WHERE bpm IS NOT NULL AND updated_at > ?"
                : "WHERE bpm IS NOT NULL"
            let args: StatementArguments = sinceFilter.map { StatementArguments([$0]) } ?? StatementArguments()
            return try Row.fetchAll(db, sql: """
                SELECT match_key, artist, title, album, year, bpm, bpm_confidence, camelot, key_root, key_mode, energy, duration,
                       tags, moods, attributes, mb_genres, popularity, loudness, isrc, recording_mbid, deezer_bpm,
                       album_upc, label, release_date, explicit, deezer_genres, embedding_model, tags_model\(includeEmbedding ? ", embedding" : "")
                FROM track_features \(whereClause) ORDER BY analyzed_at DESC, rowid DESC
            """, arguments: args)
        }) ?? []
        var arr: [[String: Any]] = []
        arr.reserveCapacity(rows.count)
        var position = [String: Int](minimumCapacity: rows.count)
        for r in rows {
            // Compute the match key fresh from artist/title so it always reflects
            // the current TrackIdentity scheme — the stored PK may predate a
            // normaliser change (no re-analysis needed to re-key the export).
            let matchKey = TrackIdentity.matchKey(
                artist: r["artist"], album: r["album"], title: r["title"])
            var obj: [String: Any] = [
                "match_key": matchKey,
                "artist": r["artist"] as String? ?? "",
                "title": r["title"] as String? ?? "",
                "album": r["album"] as String? ?? "",
                "bpm": r["bpm"] as Double? ?? 0,
                "camelot": r["camelot"] as String? ?? "",
                "key_root": r["key_root"] as String? ?? "",
                "key_mode": r["key_mode"] as String? ?? "",
                "energy": r["energy"] as Double? ?? 0,
                "duration": r["duration"] as Double? ?? 0,
            ]
            if let year = r["year"] as Int?, year > 0 { obj["year"] = year }
            // Only emit when actually measured: a pre-column NULL must read as
            // "unknown", not as 0.0 (which the flow sequencer treats as lowest
            // tempo-confidence and wrongly distrusts).
            if let bc = r["bpm_confidence"] as Double? { obj["bpm_confidence"] = bc }
            if let loudness = r["loudness"] as Double? { obj["loudness"] = loudness }
            if let tags = r["tags"] as String? { obj["tags"] = tags }
            // Tag provenance travels WITH the tags — a client that can't tell
            // CLAP zero-shot tags from the old Ollama guesses scores on both.
            if let tm = r["tags_model"] as String?, !tm.isEmpty { obj["tags_model"] = tm }
            // MusicBrainz genres as an actual array (the app parses it directly).
            if let mbg = r["mb_genres"] as String?, let d = mbg.data(using: .utf8),
               let arr = try? JSONSerialization.jsonObject(with: d) as? [String], !arr.isEmpty {
                obj["mb_genres"] = arr
            }
            if let moods = r["moods"] as String? { obj["moods"] = moods }
            if let attributes = r["attributes"] as String? { obj["attributes"] = attributes }
            if let pop = r["popularity"] as Int?, pop > 0 { obj["popularity"] = pop }
            if let isrc = r["isrc"] as String?, !isrc.isEmpty { obj["isrc"] = isrc }
            if let mbid = r["recording_mbid"] as String?, !mbid.isEmpty { obj["recording_mbid"] = mbid }
            if let dbpm = r["deezer_bpm"] as Double?, dbpm > 0 { obj["deezer_bpm"] = dbpm }
            if let upc = r["album_upc"] as String?, !upc.isEmpty { obj["album_upc"] = upc }
            if let label = r["label"] as String?, !label.isEmpty { obj["label"] = label }
            if let rd = r["release_date"] as String?, !rd.isEmpty { obj["release_date"] = rd }
            if let explicit = r["explicit"] as Int? { obj["explicit"] = explicit != 0 }
            if let dg = r["deezer_genres"] as String?, let d = dg.data(using: .utf8),
               let arr = try? JSONSerialization.jsonObject(with: d) as? [String], !arr.isEmpty {
                obj["deezer_genres"] = arr
            }
            if let model = r["embedding_model"] as String? { obj["embedding_model"] = model }
            if includeEmbedding, let blob = r["embedding"] as Data? {
                obj["embedding"] = blob.base64EncodedString()
            }
            if let i = position[matchKey] {
                arr[i] = r["match_key"] as String? == matchKey ? obj.merging(arr[i]) { mine, _ in mine }
                                                               : arr[i].merging(obj) { kept, _ in kept }
                continue
            }
            position[matchKey] = arr.count
            arr.append(obj)
        }
        return (try? JSONSerialization.data(withJSONObject: arr)) ?? Data("[]".utf8)
    }

    /// All (match_key, embedding) pairs that have an embedding. match_key is
    /// recomputed fresh from artist/title to match the current scheme.
    public func allEmbeddings(since: String? = nil) -> [(matchKey: String, embedding: [Float])] {
        let sinceFilter = (since?.isEmpty == false) ? since : nil
        let rows: [Row] = (try? dbWriter.read { db -> [Row] in
            let whereClause = sinceFilter != nil
                ? "WHERE embedding IS NOT NULL AND updated_at > ?"
                : "WHERE embedding IS NOT NULL"
            let args: StatementArguments = sinceFilter.map { StatementArguments([$0]) } ?? StatementArguments()
            return try Row.fetchAll(db, sql: """
                SELECT match_key, artist, album, title, embedding FROM track_features
                \(whereClause) ORDER BY analyzed_at DESC, rowid DESC
            """, arguments: args)
        }) ?? []
        // One vector per key, by the same rule as exportJSON.
        var out: [(matchKey: String, embedding: [Float])] = []
        out.reserveCapacity(rows.count)
        var position = [String: Int](minimumCapacity: rows.count)
        for r in rows {
            guard let blob = r["embedding"] as Data? else { continue }
            let key = TrackIdentity.matchKey(artist: r["artist"], album: r["album"], title: r["title"])
            if let i = position[key] {
                if r["match_key"] as String? == key { out[i].embedding = Self.floats(blob) }
                continue
            }
            position[key] = out.count
            out.append((key, Self.floats(blob)))
        }
        return out
    }

    /// Compact binary embedding bundle for the `/embeddings` endpoint:
    ///   "RSEB" | ver:UInt8=1 | dim:UInt32LE | count:UInt32LE
    ///   then count × ( keyLen:UInt16LE | key:UTF8 | dim×Float32LE )
    public func embeddingsBlob(since: String? = nil) -> Data {
        let t0 = ContinuousClock.now
        defer {
            AnalyzerDiagnostics.shared.recordDuration(
                category: "db", operation: since == nil ? "embeddings_blob" : "embeddings_blob_since",
                durationMs: Self.elapsedMs(since: t0), slowThresholdMs: since == nil ? 5_000 : 1_000
            )
        }
        let all = allEmbeddings(since: since)
        let dim = UInt32(all.first?.embedding.count ?? CLAPModel.embeddingDim)
        var out = Data("RSEB".utf8)
        out.append(1)
        out.appendLE(dim)
        out.appendLE(UInt32(all.count))
        for (key, vec) in all where vec.count == Int(dim) {
            let kb = Array(key.utf8)
            out.appendLE(UInt16(kb.count))
            out.append(contentsOf: kb)
            vec.withUnsafeBytes { out.append(contentsOf: $0) }
        }
        return out
    }

    // MARK: - In-process sync (zero HTTP JSON / RSEB round-trip)

    public struct SyncFeatureExport: Sendable {
        public var matchKey: String
        public var artist: String?
        public var title: String?
        public var album: String?
        public var year: Int?
        public var bpm: Double
        public var bpmConfidence: Double?
        public var camelot: String
        public var keyRoot: String
        public var keyMode: String
        public var energy: Double
        public var duration: Double
        public var loudness: Double?
        public var tags: String?
        public var tagsModel: String?
        public var moods: String?
        public var attributes: String?
        public var popularity: Int?
        public var isrc: String?
        public var recordingMBID: String?
        public var deezerBPM: Double?
        public var albumUPC: String?
        public var label: String?
        public var releaseDate: String?
        public var explicit: Bool?
        public var mbGenres: [String]
        public var deezerGenres: [String]
    }

    /// Progress counts for the key backfill pass (used by `/api/analyzer/progress` so external dashboards never open `analyzer.db`).
    public func keyProgressCounts() -> (total: Int, done: Int, open: Int, notFound: Int, perHour: Int, lastAt: String?) {
        (try? dbWriter.read { db -> (Int, Int, Int, Int, Int, String?) in
            let r = try Row.fetchOne(db, sql: """
                SELECT
                    COUNT(*) AS total,
                    SUM(CASE WHEN (CASE WHEN native_camelot IS NOT NULL THEN native_key_model ELSE key_model END) IS ? THEN 1 ELSE 0 END) AS done,
                    SUM(CASE WHEN NOT ((CASE WHEN native_camelot IS NOT NULL THEN native_key_model ELSE key_model END) IS ?) AND key_checked_at IS NULL THEN 1 ELSE 0 END) AS open_count,
                    SUM(CASE WHEN key_checked_at >= strftime('%Y-%m-%dT%H:%M:%SZ', 'now', '-1 hour') THEN 1 ELSE 0 END) AS per_hour,
                    MAX(key_checked_at) AS last_at
                FROM track_features
                WHERE (CASE WHEN file_path NOT LIKE 'preview://%' THEN 1 ELSE 0 END) = 1
                """, arguments: [KeyAnalyzer.model, KeyAnalyzer.model])
            let total = r?["total"] as Int? ?? 0
            let done = r?["done"] as Int? ?? 0
            let open = r?["open_count"] as Int? ?? 0
            let perHour = r?["per_hour"] as Int? ?? 0
            let lastAt = r?["last_at"] as String?
            return (total, done, open, max(0, total - done - open), perHour, lastAt)
        }) ?? (0, 0, 0, 0, 0, nil)
    }

    /// Exports deduplicated rows and the genre taxonomy directly in Swift structs
    /// so the analyzer app can sync into its own `DatabaseManager` without
    /// serializing 85 MB of JSON over localhost HTTP. Pass `since` (ISO8601) to
    /// export only rows updated after that cursor.
    public func exportForLocalSync(since: String? = nil)
        -> (features: [SyncFeatureExport], taxonomy: [(genre: String, parent: String?, mbid: String?)], maxUpdatedAt: String?) {
        let t0 = ContinuousClock.now
        defer {
            AnalyzerDiagnostics.shared.recordDuration(
                category: "db", operation: "export_local_sync",
                durationMs: Self.elapsedMs(since: t0), slowThresholdMs: 5_000
            )
        }
        let result = try? dbWriter.read { db -> ([SyncFeatureExport], [(String, String?, String?)], String?) in
            let maxUpdatedAt = try String.fetchOne(db, sql: "SELECT MAX(updated_at) FROM track_features")
            let rows: [Row]
            if let since, !since.isEmpty {
                rows = try Row.fetchAll(db, sql: """
                    SELECT match_key, artist, title, album, year, bpm, bpm_confidence, camelot, key_root, key_mode,
                           energy, duration, tags, moods, attributes, mb_genres, popularity, loudness, isrc,
                           recording_mbid, deezer_bpm, album_upc, label, release_date, explicit, deezer_genres, tags_model
                    FROM track_features
                    WHERE bpm IS NOT NULL AND updated_at > ?
                    ORDER BY analyzed_at DESC, rowid DESC
                """, arguments: [since])
            } else {
                rows = try Row.fetchAll(db, sql: """
                    SELECT match_key, artist, title, album, year, bpm, bpm_confidence, camelot, key_root, key_mode,
                           energy, duration, tags, moods, attributes, mb_genres, popularity, loudness, isrc,
                           recording_mbid, deezer_bpm, album_upc, label, release_date, explicit, deezer_genres, tags_model
                    FROM track_features WHERE bpm IS NOT NULL ORDER BY analyzed_at DESC, rowid DESC
                """)
            }
            var out: [SyncFeatureExport] = []
            out.reserveCapacity(rows.count)
            var position = [String: Int](minimumCapacity: rows.count)

            func decodeArray(_ s: String?) -> [String] {
                guard let s, let d = s.data(using: .utf8),
                      let arr = try? JSONSerialization.jsonObject(with: d) as? [String] else { return [] }
                return arr
            }

            for r in rows {
                let storedKey: String = r["match_key"] ?? ""
                let artist: String? = r["artist"]
                let title: String? = r["title"]
                let album: String? = r["album"]
                let matchKey = TrackIdentity.matchKey(artist: artist, album: album, title: title)
                guard !matchKey.isEmpty else { continue }
                let item = SyncFeatureExport(
                    matchKey: matchKey,
                    artist: artist,
                    title: title,
                    album: album,
                    year: (r["year"] as Int?).flatMap { $0 > 1900 ? $0 : nil },
                    bpm: r["bpm"] as Double? ?? 0,
                    bpmConfidence: r["bpm_confidence"],
                    camelot: r["camelot"] as String? ?? "",
                    keyRoot: r["key_root"] as String? ?? "",
                    keyMode: r["key_mode"] as String? ?? "",
                    energy: r["energy"] as Double? ?? 0,
                    duration: r["duration"] as Double? ?? 0,
                    loudness: r["loudness"],
                    tags: r["tags"],
                    tagsModel: (r["tags_model"] as String?).flatMap { $0.isEmpty ? nil : $0 },
                    moods: r["moods"],
                    attributes: r["attributes"],
                    popularity: (r["popularity"] as Int?).flatMap { $0 > 0 ? $0 : nil },
                    isrc: (r["isrc"] as String?).flatMap { $0.isEmpty ? nil : $0 },
                    recordingMBID: (r["recording_mbid"] as String?).flatMap { $0.isEmpty ? nil : $0 },
                    deezerBPM: (r["deezer_bpm"] as Double?).flatMap { $0 > 0 ? $0 : nil },
                    albumUPC: (r["album_upc"] as String?).flatMap { $0.isEmpty ? nil : $0 },
                    label: (r["label"] as String?).flatMap { $0.isEmpty ? nil : $0 },
                    releaseDate: (r["release_date"] as String?).flatMap { $0.isEmpty ? nil : $0 },
                    explicit: (r["explicit"] as Int?).map { $0 != 0 },
                    mbGenres: decodeArray(r["mb_genres"]),
                    deezerGenres: decodeArray(r["deezer_genres"])
                )
                if let i = position[matchKey] {
                    if storedKey == matchKey {
                        var merged = item
                        let old = out[i]
                        if merged.year == nil { merged.year = old.year }
                        if merged.bpmConfidence == nil { merged.bpmConfidence = old.bpmConfidence }
                        if merged.loudness == nil { merged.loudness = old.loudness }
                        if merged.tags == nil { merged.tags = old.tags; merged.tagsModel = old.tagsModel }
                        if merged.moods == nil { merged.moods = old.moods }
                        if merged.attributes == nil { merged.attributes = old.attributes }
                        if merged.popularity == nil { merged.popularity = old.popularity }
                        if merged.isrc == nil { merged.isrc = old.isrc }
                        if merged.recordingMBID == nil { merged.recordingMBID = old.recordingMBID }
                        if merged.deezerBPM == nil { merged.deezerBPM = old.deezerBPM }
                        if merged.albumUPC == nil { merged.albumUPC = old.albumUPC }
                        if merged.label == nil { merged.label = old.label }
                        if merged.releaseDate == nil { merged.releaseDate = old.releaseDate }
                        if merged.explicit == nil { merged.explicit = old.explicit }
                        if merged.mbGenres.isEmpty { merged.mbGenres = old.mbGenres }
                        if merged.deezerGenres.isEmpty { merged.deezerGenres = old.deezerGenres }
                        out[i] = merged
                    }
                    continue
                }
                position[matchKey] = out.count
                out.append(item)
            }

            let taxRows = try Row.fetchAll(db, sql: "SELECT genre, parent, mbid FROM genre_taxonomy")
            let taxonomy: [(String, String?, String?)] = taxRows.compactMap { r in
                guard let g = r["genre"] as String?, !g.isEmpty else { return nil }
                return (g, r["parent"] as String?, r["mbid"] as String?)
            }
            return (out, taxonomy, maxUpdatedAt)
        }
        return result ?? ([], [], nil)
    }

    /// Reads one rowid-paginated batch of raw embedding BLOBs (safe for async callers).
    /// Pass `since` (ISO8601) to read only rows updated after that cursor.
    public func readEmbeddingBatch(afterRowid: Int64, since: String? = nil, limit: Int = 2000) throws
        -> (lastRowid: Int64, items: [(matchKey: String, embedding: Data)]) {
        let chunk = try dbWriter.read { db -> [(rowid: Int64, matchKey: String, embedding: Data)] in
            let rows: [Row]
            if let since, !since.isEmpty {
                rows = try Row.fetchAll(db, sql: """
                    SELECT rowid, artist, album, title, embedding FROM track_features
                    WHERE rowid > ? AND embedding IS NOT NULL AND updated_at > ?
                    ORDER BY rowid LIMIT ?
                """, arguments: [afterRowid, since, max(100, limit)])
            } else {
                rows = try Row.fetchAll(db, sql: """
                    SELECT rowid, artist, album, title, embedding FROM track_features
                    WHERE rowid > ? AND embedding IS NOT NULL
                    ORDER BY rowid LIMIT ?
                """, arguments: [afterRowid, max(100, limit)])
            }
            return rows.compactMap { r in
                guard let blob = r["embedding"] as Data?,
                      let rowid = r["rowid"] as Int64? else { return nil }
                let key = TrackIdentity.matchKey(artist: r["artist"], album: r["album"], title: r["title"])
                return (rowid, key, blob)
            }
        }
        guard let last = chunk.last else { return (afterRowid, []) }
        return (last.rowid, chunk.map { (matchKey: $0.matchKey, embedding: $0.embedding) })
    }

    /// Streams raw embedding BLOBs in bounded batches (no 191 MB spike in RAM).
    public func forEachEmbeddingBatch(batchSize: Int = 2000, _ body: ([(matchKey: String, embedding: Data)]) throws -> Void) throws {
        var lastRowid: Int64 = 0
        while true {
            let page = try readEmbeddingBatch(afterRowid: lastRowid, limit: batchSize)
            guard !page.items.isEmpty else { break }
            lastRowid = page.lastRowid
            try body(page.items)
        }
    }

    private static func row(_ r: Row) -> TrackFeatureRow {
        TrackFeatureRow(
            matchKey: r["match_key"], artist: r["artist"], title: r["title"], album: r["album"], year: r["year"],
            filePath: r["file_path"] ?? "", fileMtime: r["file_mtime"] ?? 0,
            bpm: r["bpm"] ?? 0, bpmConfidence: r["bpm_confidence"] ?? 0,
            keyRoot: r["key_root"] ?? "", keyMode: r["key_mode"] ?? "", camelot: r["camelot"] ?? "",
            energy: r["energy"] ?? 0, duration: r["duration"] ?? 0, tags: r["tags"], analyzedAt: r["analyzed_at"] ?? "",
            loudness: r["loudness"],
            embedding: (r["embedding"] as Data?).map(FeatureStore.floats),
            embeddingModel: r["embedding_model"], moods: r["moods"], attributes: r["attributes"],
            energyModel: r["energy_model"],
            keyConfidence: r["key_confidence"], keyModel: r["key_model"]
        )
    }
}
