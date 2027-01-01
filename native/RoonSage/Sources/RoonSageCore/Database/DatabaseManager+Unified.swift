import AudioAnalysis
import Foundation
import GRDB

extension DatabaseManager {

    // MARK: - Plex Moods

    public func replacePlexMoods(_ pairs: [(trackID: String, mood: String)]) async throws {
        try await pool.write { db in
            try db.execute(sql: "DELETE FROM plex_moods")
            let stmt = try db.makeStatement(sql: "INSERT OR IGNORE INTO plex_moods (track_id, mood) VALUES (?, ?)")
            for pair in pairs {
                try stmt.execute(arguments: [pair.trackID, pair.mood])
            }
        }
    }

    public func plexMoodsByTrackID() async -> [String: Set<String>] {
        (try? await pool.read { db in
            var map: [String: Set<String>] = [:]
            let rows = try Row.fetchAll(db, sql: "SELECT track_id, mood FROM plex_moods")
            for r in rows {
                guard let tid = r["track_id"] as String?, let mood = r["mood"] as String? else { continue }
                map[tid, default: []].insert(mood)
            }
            return map
        }) ?? [:]
    }

    public func plexMoodsByMatchKey() async -> [String: Set<String>] {
        (try? await pool.read { db in
            var map: [String: Set<String>] = [:]
            let rows = try Row.fetchAll(db, sql: """
                SELECT t.match_key, pm.mood
                FROM plex_moods pm
                JOIN tracks t ON t.id = pm.track_id OR t.id = 'plex::' || pm.track_id
                WHERE t.match_key IS NOT NULL
            """)
            for r in rows {
                guard let mk = r["match_key"] as String?, let mood = r["mood"] as String? else { continue }
                map[mk, default: []].insert(mood)
            }
            return map
        }) ?? [:]
    }

    public func allMoodNames() async -> [(mood: String, count: Int)] {
        (try? await pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT mood, COUNT(*) AS cnt FROM plex_moods GROUP BY mood ORDER BY cnt DESC
            """).compactMap { r in
                guard let m = r["mood"] as String? else { return nil }
                return (m, r["cnt"] as Int? ?? 0)
            }
        }) ?? []
    }

    public func trackIDs(matchingMoods moods: Set<String>) async -> [String: Int] {
        guard !moods.isEmpty else { return [:] }
        return (try? await pool.read { db in
            var counts: [String: Int] = [:]
            let list = Array(moods)
            let placeholders = list.map { _ in "?" }.joined(separator: ",")
            let rows = try Row.fetchAll(db, sql: """
                SELECT track_id, COUNT(*) AS cnt FROM plex_moods
                WHERE mood IN (\(placeholders))
                GROUP BY track_id
            """, arguments: StatementArguments(list))
            for r in rows {
                guard let tid = r["track_id"] as String? else { continue }
                counts[tid] = r["cnt"] as Int? ?? 1
            }
            return counts
        }) ?? [:]
    }

    // MARK: - Track resolution & lookup helpers

    public func resolveTrackID(matchKey: String, artist: String?, title: String?) async -> String? {
        (try? await pool.read { db in
            if !matchKey.isEmpty,
               let id = try String.fetchOne(db, sql: "SELECT id FROM tracks WHERE match_key = ? ORDER BY id LIKE 'plex::%' DESC LIMIT 1",
                                            arguments: [matchKey]) {
                return id
            }
            if let title, !title.isEmpty, let artist, !artist.isEmpty {
                return try String.fetchOne(db, sql: """
                    SELECT id FROM tracks WHERE LOWER(artist) = LOWER(?) AND LOWER(title) = LOWER(?) LIMIT 1
                """, arguments: [artist, title])
            }
            return nil
        })
    }

    private static let trackMetaSelect = """
        SELECT t.id, t.title, t.artist, t.album, t.album_key, COALESCE(oy.year, t.year) AS year, t.is_live, t.match_key,
               t.image_key, t.file_path,
               af.bpm, af.bpm_confidence, af.camelot, af.energy, af.attributes, af.popularity,
               af.loudness, af.recording_mbid, af.duration, af.tags, af.moods, te.kind AS ending
        FROM tracks t
        LEFT JOIN track_audio_features af INDEXED BY idx_taf_meta ON af.match_key = t.match_key
        LEFT JOIN track_original_year oy ON oy.match_key = t.match_key
        LEFT JOIN track_ending te ON te.match_key = t.match_key
        """

    private static func trackMeta(_ r: Row) -> UnifiedTrackMeta {
        UnifiedTrackMeta(
            id: r["id"],
            title: r["title"],
            artist: r["artist"] ?? "",
            album: r["album"] ?? "",
            albumKey: r["album_key"],
            year: r["year"],
            isLive: r["is_live"] ?? false,
            matchKey: r["match_key"],
            imageKey: r["image_key"],
            filePath: r["file_path"],
            bpm: r["bpm"],
            bpmConfidence: r["bpm_confidence"],
            camelot: r["camelot"],
            energy: r["energy"],
            attributesJSON: r["attributes"],
            popularity: r["popularity"],
            loudness: r["loudness"],
            mbid: r["recording_mbid"],
            duration: r["duration"],
            tagsJSON: r["tags"],
            moodsJSON: r["moods"],
            ending: r["ending"]
        )
    }

    /// The whole library. Takes seconds on a big one: only for making a mix, not for answering a page.
    public func unifiedTrackRows() async -> [UnifiedTrackMeta] {
        (try? await pool.read { db in
            try Row.fetchAll(db, sql: Self.trackMetaSelect).map(Self.trackMeta)
        }) ?? []
    }

    /// The tracks whose tempo and key are known, and only those: what a DJ set is made of.
    public func unifiedTrackRowsWithTempoAndKey() async -> [UnifiedTrackMeta] {
        (try? await pool.read { db in
            try Row.fetchAll(db, sql: Self.trackMetaSelect + " WHERE af.bpm IS NOT NULL AND af.camelot IS NOT NULL").map(Self.trackMeta)
        }) ?? []
    }

    /// The library with only what the filters of a mix look at (names, year, live): a fraction of `unifiedTrackRows`.
    func previewTrackRows() async -> [UnifiedTrackMeta] {
        (try? await pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT t.id, t.title, t.artist, t.album, COALESCE(oy.year, t.year) AS year, t.is_live, t.match_key
                FROM tracks t
                LEFT JOIN track_original_year oy ON oy.match_key = t.match_key
                """).map { r in
                UnifiedTrackMeta(id: r["id"], title: r["title"], artist: r["artist"] ?? "", album: r["album"] ?? "",
                                 year: r["year"], isLive: r["is_live"] ?? false, matchKey: r["match_key"])
            }
        }) ?? []
    }

    /// Just these tracks, by library id.
    public func unifiedTracks(ids: [String]) async -> [String: UnifiedTrackMeta] {
        (try? await pool.read { db in
            var out: [String: UnifiedTrackMeta] = [:]
            for start in stride(from: 0, to: ids.count, by: 500) {
                let part = Array(ids[start..<min(start + 500, ids.count)])
                for r in try Row.fetchAll(
                    db, sql: Self.trackMetaSelect + " WHERE t.id IN (\(databaseQuestionMarks(count: part.count)))",
                    arguments: StatementArguments(part)) {
                    let t = Self.trackMeta(r)
                    out[t.id] = t
                }
            }
            return out
        }) ?? [:]
    }

    /// Finds tracks by words from title, artist and album. One row per song: the Plex copy, when there is one.
    public func searchUnifiedTracks(_ query: String, limit: Int) async -> [UnifiedTrackMeta] {
        let words = query.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }
        let match = words.map { "\"\($0)\"*" }.joined(separator: " AND ")
        let rows: [UnifiedTrackMeta] = (try? await pool.read { db in
            try Row.fetchAll(db, sql: Self.trackMetaSelect + """
                 WHERE t.rowid IN (SELECT rowid FROM tracks_fts WHERE tracks_fts MATCH ?)
                ORDER BY t.id LIKE 'plex::%' DESC LIMIT 1500
                """, arguments: [match]).map(Self.trackMeta)
        }) ?? []
        let wanted = words.joined(separator: " ")
        func rank(_ t: UnifiedTrackMeta) -> Int {
            let title = TrackIdentity.normalise(t.title), artist = TrackIdentity.normalise(t.artist)
            if title == wanted { return 0 }
            if title.hasPrefix(wanted) { return 1 }
            if artist == wanted { return 2 }
            return title.contains(wanted) ? 3 : 4
        }
        var seen: Set<String> = []
        let unique = rows.filter { t in
            guard let key = t.matchKey, !key.isEmpty else { return true }
            return seen.insert(key).inserted
        }
        // At the same rank the Plex row goes first: that one can be played, saved and compared by sound.
        return Array(unique.map { (rank($0) * 2 + (TrackKey.isPlex($0.id) ? 0 : 1), $0) }.sorted { $0.0 < $1.0 }.prefix(limit).map(\.1))
    }

    /// The library's copy of a song some other service names, the Plex one first.
    public func libraryTrack(artist: String?, title: String) async -> UnifiedTrackMeta? {
        let key = TrackIdentity.matchKey(artist: artist, album: nil, title: title)
        guard !key.isEmpty else { return nil }
        return (try? await pool.read { db in
            try Row.fetchOne(db, sql: Self.trackMetaSelect + " WHERE t.match_key = ? ORDER BY t.id LIKE 'plex::%' DESC LIMIT 1",
                             arguments: [key]).map(Self.trackMeta)
        })
    }

    public func albumTracks(artist: String, album: String) async -> [UnifiedTrackMeta] {
        (try? await pool.read { db in
            // Only a plain comparison on the artist can use its index.
            let byArtist = artist.isEmpty ? "" : " AND LOWER(t.artist) = LOWER(?)"
            return try Row.fetchAll(db, sql: Self.trackMetaSelect + """
                 WHERE LOWER(t.album) = LOWER(?)\(byArtist)
                ORDER BY t.id LIKE 'plex::%' DESC, t.rowid
                """, arguments: artist.isEmpty ? [album] : [album, artist]).map(Self.trackMeta)
        }) ?? []
    }

    public struct LibraryNumbers: Sendable {
        public var plexTracks = 0
        public var withSound = 0
        public var withVector = 0
        public var moods = 0
        public var moodTagged = 0
        public var decades: [(name: String, count: Int)] = []
        public var moodsSyncedAt: String?
    }

    /// The SQL condition (on `tracks` aliased as `alias`) for the rows a mix can use, or nil when every row counts.
    /// Same rule as `MixSelection.playable`: the Plex rows (or, in Roon-only mode, the others), unless there are none.
    static func playableCondition(_ db: Database, roonOnly: Bool, alias: String = "t") throws -> String? {
        if roonOnly {
            let nonPlex = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tracks WHERE id NOT LIKE 'plex::%'") ?? 0
            return nonPlex > 0 ? "\(alias).id NOT LIKE 'plex::%'" : nil
        }
        let plex = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tracks WHERE id LIKE 'plex::%'") ?? 0
        return plex > 0 ? "\(alias).id LIKE 'plex::%'" : nil
    }

    /// Counts over the tracks a mix can use.
    public func libraryNumbers() async -> LibraryNumbers {
        let roonOnly = LibraryMode.explicit == .roonOnly
        return (try? await pool.read { db in
            var n = LibraryNumbers()
            let filter = try Self.playableCondition(db, roonOnly: roonOnly).map { "WHERE " + $0 } ?? ""
            if let r = try Row.fetchOne(db, sql: """
                SELECT COUNT(*) AS n, COUNT(af.match_key) AS sound,
                       COALESCE(SUM(EXISTS (SELECT 1 FROM track_audio_features e INDEXED BY idx_taf_embedded
                                            WHERE e.match_key = t.match_key AND e.embedding IS NOT NULL)), 0) AS vec
                FROM tracks t LEFT JOIN track_audio_features af ON af.match_key = t.match_key \(filter)
                """) {
                n.plexTracks = r["n"]
                n.withSound = r["sound"]
                n.withVector = r["vec"]
            }
            n.moods = try Int.fetchOne(db, sql: "SELECT COUNT(DISTINCT mood) FROM plex_moods") ?? 0
            n.moodTagged = try Int.fetchOne(db, sql: "SELECT COUNT(DISTINCT track_id) FROM plex_moods") ?? 0
            n.decades = try Row.fetchAll(db, sql: """
                SELECT (t.year / 10) * 10 AS decade, COUNT(*) AS n FROM tracks t
                \(filter.isEmpty ? "WHERE" : filter + " AND") t.year >= 1900 GROUP BY decade ORDER BY decade
                """).map { ("\($0["decade"] as Int? ?? 0)s", $0["n"] ?? 0) }
            return n
        }) ?? LibraryNumbers()
    }

    public func trackGenresMap() async -> [String: Set<String>] {
        (try? await pool.read { db in
            var map: [String: Set<String>] = [:]
            for r in try Row.fetchAll(db, sql: "SELECT track_id, genre FROM track_genres") {
                guard let tid = r["track_id"] as String?, let g = r["genre"] as String? else { continue }
                map[tid, default: []].insert(g)
            }
            return map
        }) ?? [:]
    }

    public func topGenres(limit: Int = 30) async -> [(genre: String, count: Int)] {
        (try? await pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT genre, COUNT(*) AS cnt FROM track_genres GROUP BY genre ORDER BY cnt DESC LIMIT ?
            """, arguments: [limit]).compactMap { r in
                guard let g = r["genre"] as String? else { return nil }
                return (g, r["cnt"] as Int? ?? 0)
            }
        }) ?? []
    }

    public struct EmbeddingSignature: Sendable, Equatable {
        public let count: Int
        public let dim: Int
        public let firstKey: String
        public let lastKey: String
        /// What the first four cannot see: which recordings the rows belong to, when features were last synced and
        /// how often the analyser replaced vectors (see `applyEmbeddingsBatch`).
        public let fingerprint: String
        public init(count: Int, dim: Int, firstKey: String, lastKey: String, fingerprint: String = "") {
            self.count = count; self.dim = dim; self.firstKey = firstKey; self.lastKey = lastKey
            self.fingerprint = fingerprint
        }
        public var tasteSignature: String { "\(count)|\(dim)|\(firstKey)|\(lastKey)" }
        /// For caches: changes when vectors are replaced by others of the same size, too.
        public var fullSignature: String { "\(tasteSignature)|\(fingerprint)" }
    }

    static let embeddingsVersionKey = "embeddings_version"

    /// The signature inside an open read, so the matrix can be read from the same snapshot.
    static func readEmbeddingsSignature(_ db: Database, maxTracks: Int) throws -> EmbeddingSignature? {
        let first = try Row.fetchOne(db, sql: """
            SELECT t.id, LENGTH(af.embedding) AS blen
            FROM tracks t
            JOIN track_audio_features af ON af.match_key = t.match_key
            WHERE af.embedding IS NOT NULL
            ORDER BY t.id
            LIMIT 1
        """)
        guard let blen = first?["blen"] as Int?, blen >= 16, blen % 4 == 0 else { return nil }
        let dim = blen / 4
        let agg = try Row.fetchOne(db, sql: """
            SELECT COUNT(*) AS cnt, MIN(id) AS first_id, MAX(id) AS last_id,
                   SUM(LENGTH(mk)) AS mk_len, MAX(synced) AS synced
            FROM (
                SELECT t.id AS id, t.match_key AS mk, af.synced_at AS synced
                FROM track_audio_features af INDEXED BY idx_taf_embedded
                CROSS JOIN tracks t ON t.match_key = af.match_key
                WHERE af.embedding IS NOT NULL AND LENGTH(af.embedding) = ?
                GROUP BY t.id
                ORDER BY t.id
                LIMIT ?
            )
        """, arguments: [blen, maxTracks])
        guard let cnt = agg?["cnt"] as Int?, cnt > 0,
              let firstKey = agg?["first_id"] as String?,
              let lastKey = agg?["last_id"] as String? else { return nil }
        let version = try String.fetchOne(db, sql: "SELECT value FROM sync_state WHERE key = ?",
                                          arguments: [embeddingsVersionKey]) ?? ""
        let fingerprint = "\(agg?["mk_len"] as Int? ?? 0)|\(agg?["synced"] as String? ?? "")|\(version)"
        return EmbeddingSignature(count: cnt, dim: dim, firstKey: firstKey, lastKey: lastKey, fingerprint: fingerprint)
    }

    /// Lightweight SQL signature matching `embeddingsMatrix(maxTracks:)` without reading 165–330 MB of BLOBs.
    public func embeddingsSignature(maxTracks: Int = 100_000) async -> EmbeddingSignature? {
        try? await pool.read { db in try Self.readEmbeddingsSignature(db, maxTracks: maxTracks) }
    }

    /// The sound matrix. Read once and shared: a later call gets the same copy as long as the signature is the same.
    public func embeddingsMatrix(maxTracks: Int = 100_000) async -> EmbeddingMatrix? {
        guard let sig = await embeddingsSignature(maxTracks: maxTracks) else { return nil }
        return await embeddingCache.matrix(key: "\(sig.fullSignature)|\(maxTracks)") { [self] in
            await readEmbeddingMatrix(maxTracks: maxTracks)
        }
    }

    /// Lets go of the shared copy (the next call reads it again).
    public func dropEmbeddingMatrixCache() { embeddingCache.drop() }

    /// Whether the shared copy is in memory.
    public var holdsEmbeddingMatrix: Bool { embeddingCache.isHolding }

    /// Reads the vectors straight into one array of the right size, so the peak is one copy, not two.
    private func readEmbeddingMatrix(maxTracks: Int) async -> EmbeddingMatrix? {
        try? await pool.read { db in
            // Signature and rows come from one snapshot, so they agree.
            guard let sig = try Self.readEmbeddingsSignature(db, maxTracks: maxTracks) else { return nil }
            let dim = sig.dim
            let total = sig.count
            var keys: [String] = []
            var matchKeys: [String] = []
            keys.reserveCapacity(total)
            matchKeys.reserveCapacity(total)
            let flat = try [Float](unsafeUninitializedCapacity: total * dim) { buffer, initialized in
                initialized = 0
                guard let base = buffer.baseAddress else { return }
                let cursor = try Row.fetchCursor(db, sql: """
                    SELECT t.id, t.match_key, af.embedding
                    FROM tracks t
                    JOIN track_audio_features af ON af.match_key = t.match_key
                    WHERE af.embedding IS NOT NULL AND LENGTH(af.embedding) = ?
                    GROUP BY t.id
                    ORDER BY t.id
                    LIMIT ?
                """, arguments: [dim * 4, maxTracks])
                var rows = 0
                while rows < total, let r = try cursor.next() {
                    guard let tid = r["id"] as String?,
                          let mk = r["match_key"] as String?,
                          let data = r["embedding"] as Data?,
                          data.count == dim * 4 else { continue }
                    data.copyBytes(to: UnsafeMutableRawBufferPointer(start: base + rows * dim, count: dim * 4))
                    keys.append(tid)
                    matchKeys.append(mk)
                    rows += 1
                }
                initialized = rows * dim
            }
            guard !keys.isEmpty else { return nil }
            return EmbeddingMatrix(keys: keys, matchKeys: matchKeys, dim: dim, rawFlat: flat,
                                   signature: sig.fullSignature, cacheKey: "\(sig.fullSignature)|\(maxTracks)")
        }
    }

    /// Loads CLAP embeddings ONLY for the requested track IDs (~1–3 MB instead of the full 330 MB matrix).
    public func embeddingsForTracks(ids: [String]) async -> (dim: Int, vectors: [String: [Float]])? {
        guard !ids.isEmpty else { return nil }
        return try? await pool.read { db in
            var dim = 0
            var out: [String: [Float]] = [:]
            let unique = Array(Set(ids))
            for start in stride(from: 0, to: unique.count, by: 400) {
                let chunk = Array(unique[start..<min(start + 400, unique.count)])
                let ph = chunk.map { _ in "?" }.joined(separator: ",")
                let rows = try Row.fetchAll(db, sql: """
                    SELECT t.id, af.embedding
                    FROM tracks t
                    JOIN track_audio_features af ON af.match_key = t.match_key
                    WHERE af.embedding IS NOT NULL AND t.id IN (\(ph))
                    GROUP BY t.id
                """, arguments: StatementArguments(chunk))
                for r in rows {
                    guard let tid = r["id"] as String?,
                          let data = r["embedding"] as Data?,
                          data.count >= 16, data.count % 4 == 0 else { continue }
                    let rowDim = data.count / 4
                    if dim == 0 { dim = rowDim }
                    guard rowDim == dim else { continue }
                    var vec = [Float](repeating: 0, count: dim)
                    _ = vec.withUnsafeMutableBytes { dst in
                        data.copyBytes(to: dst)
                    }
                    out[tid] = vec
                }
            }
            guard dim > 0, !out.isEmpty else { return nil }
            return (dim, out)
        }
    }

    /// SQL-level playable track count for `/api/filter/preview` without loading all 80k rows into Swift memory.
    public func filterPreviewCounts(
        excludeLive: Bool,
        decades: [Int]?,
        includeUntagged: Bool,
        genres: [String]?
    ) async -> (count: Int, total: Int) {
        (try? await pool.read { db in
            let hasPlex = (try Int.fetchOne(db, sql: "SELECT 1 FROM tracks WHERE id LIKE 'plex::%' LIMIT 1")) != nil
            let baseWhere = hasPlex ? "t.id LIKE 'plex::%'" : "1=1"
            let total = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tracks t WHERE \(baseWhere)") ?? 0

            var conds: [String] = [baseWhere]
            var args: [DatabaseValueConvertible] = []
            if excludeLive {
                conds.append("COALESCE(t.is_live, 0) = 0")
            }
            if let decs = decades, !decs.isEmpty {
                let ph = decs.map { _ in "?" }.joined(separator: ",")
                let yearClause = "(t.year IS NOT NULL AND ((t.year / 10) * 10) IN (\(ph)))"
                if includeUntagged {
                    conds.append("(\(yearClause) OR t.year IS NULL)")
                } else {
                    conds.append(yearClause)
                }
                args.append(contentsOf: decs)
            }
            if let gs = genres, !gs.isEmpty {
                let lowered = gs.map { $0.lowercased() }
                let ph = lowered.map { _ in "?" }.joined(separator: ",")
                conds.append("EXISTS (SELECT 1 FROM track_genres tg WHERE tg.track_id = t.id AND LOWER(tg.genre) IN (\(ph)))")
                args.append(contentsOf: lowered)
            }
            let sql = "SELECT COUNT(*) FROM tracks t WHERE " + conds.joined(separator: " AND ")
            let count = try Int.fetchOne(db, sql: sql, arguments: StatementArguments(args)) ?? 0
            return (count, total)
        }) ?? (0, 0)
    }

    /// SQL-level compatible Camelot/BPM lookup for `/api/dj/live` without materializing the whole library.
    public func liveDJSuggestions(seedKey: String, limit: Int = 20) async -> (seed: UnifiedTrackMeta?, suggestions: [UnifiedTrackMeta]) {
        guard !seedKey.isEmpty else { return (nil, []) }
        guard let seed = await unifiedTracks(ids: [seedKey])[seedKey] else { return (nil, []) }
        let compat = Array(Camelot.compatible(seed.camelot ?? ""))
        guard !compat.isEmpty, let bpm0 = seed.bpm else { return (seed, []) }
        let pickIDs: [String] = (try? await pool.read { db in
            let hasPlex = (try Int.fetchOne(db, sql: "SELECT 1 FROM tracks WHERE id LIKE 'plex::%' LIMIT 1")) != nil
            let plexFilter = hasPlex ? "AND t.id LIKE 'plex::%'" : ""
            let ph = compat.map { _ in "?" }.joined(separator: ",")
            var args: [DatabaseValueConvertible] = [seed.id]
            args.append(contentsOf: compat)
            args.append(bpm0)
            args.append(limit)
            return try String.fetchAll(db, sql: """
                SELECT t.id
                FROM tracks t
                JOIN track_audio_features af ON af.match_key = t.match_key
                WHERE t.id != ?
                  \(plexFilter)
                  AND af.bpm IS NOT NULL
                  AND af.camelot IN (\(ph))
                ORDER BY ABS(af.bpm - ?) ASC
                LIMIT ?
            """, arguments: StatementArguments(args))
        }) ?? []
        let byID = await unifiedTracks(ids: pickIDs)
        let suggestions = pickIDs.compactMap { byID[$0] }
        return (seed, suggestions)
    }

    // MARK: - Roon Play Events

    public func insertRoonPlayEvent(_ evt: RoonPlayTracker.PlayEvent) async throws {
        try await pool.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO roon_play_events
                (started_at, zone, artist, title, album, length_s, played_s, outcome, track_id)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [
                evt.startedAt, evt.zone, evt.artist, evt.title, evt.album,
                evt.lengthSeconds, evt.playedSeconds, evt.outcome.rawValue, evt.trackID
            ])
        }
    }

    public func roonPlayEvents(since: Int = 0, until: Int = Int.max) async -> [RoonPlayTracker.PlayEvent] {
        (try? await pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT started_at, zone, artist, title, album, length_s, played_s, outcome, track_id
                FROM roon_play_events
                WHERE started_at > ? AND started_at <= ?
                ORDER BY started_at ASC
            """, arguments: [since, until]).compactMap { r in
                guard let rawOutcome = r["outcome"] as String?,
                      let outcome = RoonPlayTracker.PlayOutcome(rawValue: rawOutcome) else { return nil }
                return RoonPlayTracker.PlayEvent(
                    startedAt: r["started_at"] ?? 0,
                    zone: r["zone"] ?? "",
                    artist: r["artist"],
                    title: r["title"],
                    album: r["album"],
                    lengthSeconds: r["length_s"],
                    playedSeconds: r["played_s"] ?? 0,
                    outcome: outcome,
                    trackID: r["track_id"]
                )
            }
        }) ?? []
    }

    public func roonPlaySummary(days: Int = 7) async -> (byOutcome: [String: Int], total: Int, newest: Int?) {
        let cutoff = Int(Date().timeIntervalSince1970) - days * 86_400
        return (try? await pool.read { db in
            var byOutcome: [String: Int] = [:]
            for r in try Row.fetchAll(db, sql: """
                SELECT outcome, COUNT(*) AS cnt FROM roon_play_events WHERE started_at > ? GROUP BY outcome
            """, arguments: [cutoff]) {
                if let o = r["outcome"] as String? {
                    byOutcome[o] = r["cnt"] as Int? ?? 0
                }
            }
            let total = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM roon_play_events") ?? 0
            let newest = try Int.fetchOne(db, sql: "SELECT MAX(started_at) FROM roon_play_events")
            return (byOutcome, total, newest)
        }) ?? ([:], 0, nil)
    }

    /// Deduplicated listen log combining `listening_history`, `imported_listens`, and heard/completed `roon_play_events`.
    /// The whole log is built once and remembered while nothing in it changes (10 callers asked for it again and again;
    /// parsing 49k dates alone took 2 s); a period is cut from that copy.
    public func combinedListenHistory(since: Double = 0, until: Double = .greatestFiniteMagnitude, respectExclusions: Bool = true) async -> [CombinedListen] {
        let revision = (try? await pool.read { db -> String in
            func stamp(_ table: String) throws -> String {
                guard try db.tableExists(table) else { return "-" }
                return try String.fetchOne(db, sql: "SELECT COUNT(*) || '.' || IFNULL(MAX(rowid), 0) FROM \(table)") ?? "-"
            }
            // A play event is updated when it ends, so its played time is part of the stamp.
            let events = try String.fetchOne(db, sql: "SELECT COUNT(*) || '.' || IFNULL(MAX(rowid), 0) || '.' || IFNULL(SUM(played_s), 0) || '.' || IFNULL(SUM(track_id IS NOT NULL), 0) FROM roon_play_events") ?? "-"
            return [try stamp("listening_history"), try stamp("imported_listens"), events, try stamp("tracks")].joined(separator: "|")
        }) ?? UUID().uuidString
        var out = await listenHistoryCache.list(revision: revision) { [self] in await buildCombinedListens() }
        if since > 0 || until < .greatestFiniteMagnitude {
            out = out.filter { $0.timestamp > since && $0.timestamp <= until }
        }
        if respectExclusions {
            let excl = await excludedTasteSets()
            if !excl.artists.isEmpty || !excl.tracks.isEmpty {
                out = out.filter { item in
                    let na = TrackIdentity.normalisedPrimaryArtist(item.artist)
                    if excl.artists.contains(na) { return false }
                    if let tid = item.trackID, excl.tracks.contains(tid.lowercased()) { return false }
                    let sk = "\(na)|\(TrackIdentity.normalise(item.title))".lowercased()
                    return !excl.tracks.contains(sk)
                }
            }
        }
        return out
    }

    /// The whole listen log, before exclusions, oldest first.
    func buildCombinedListens() async -> [CombinedListen] {
        let since = 0.0
        let sinceInt = 0
        let untilInt = Int.max
        let roon = await roonPlayEvents(since: sinceInt, until: untilInt)
            .filter { $0.outcome == .completed || $0.outcome == .heard }
        let local: [(ts: Double, artist: String, title: String)] = (try? await pool.read { db in
            var rows = try Row.fetchAll(db, sql: """
                SELECT title, artist, played_at FROM listening_history ORDER BY played_at ASC
                """)
            if (try? db.tableExists("imported_listens")) == true {
                rows.append(contentsOf: try Row.fetchAll(db, sql: """
                    SELECT title, artist, played_at FROM imported_listens ORDER BY played_at ASC
                    """))
            }
            return rows.compactMap { r in
                guard let title = r["title"] as String?,
                      let playedAt = r["played_at"] as String?,
                      let ts = ListenDates.seconds(playedAt) else { return nil }
                guard ts > since else { return nil }
                return (ts, r["artist"] as String? ?? "", title)
            }
        }) ?? []

        // Resolve track IDs in one pass; for a short log only the songs in it
        let keys = Set(roon.map { TrackIdentity.matchKey(artist: $0.artist, album: $0.album, title: $0.title ?? "") }
            + local.prefix(3001).map { TrackIdentity.matchKey(artist: $0.artist, album: nil, title: $0.title) })
        let idMap: [String: String] = (try? await pool.read { db in
            var m: [String: String] = [:]
            if local.count <= 3000 {
                let all = Array(keys)
                for start in stride(from: 0, to: all.count, by: 500) {
                    let part = Array(all[start..<min(start + 500, all.count)])
                    for r in try Row.fetchAll(db, sql: """
                        SELECT id, match_key FROM tracks WHERE match_key IN (\(databaseQuestionMarks(count: part.count)))
                        ORDER BY id LIKE 'plex::%' DESC
                    """, arguments: StatementArguments(part)) {
                        if let mk = r["match_key"] as String?, m[mk] == nil { m[mk] = r["id"] }
                    }
                }
                return m
            }
            for r in try Row.fetchAll(db, sql: """
                SELECT id, match_key FROM tracks WHERE match_key IS NOT NULL
                ORDER BY id LIKE 'plex::%' DESC
            """) {
                if let id = r["id"] as String?, let mk = r["match_key"] as String? {
                    if m[mk] == nil { m[mk] = id }
                }
            }
            return m
        }) ?? [:]

        var seen: Set<String> = []
        var out: [CombinedListen] = []
        for e in roon {
            let bucket = e.startedAt / 300 // 5-minute dedupe window
            let key = "\(bucket)|\(TrackIdentity.matchKey(artist: e.artist, album: nil, title: e.title ?? ""))"
            guard seen.insert(key).inserted else { continue }
            let mk = TrackIdentity.matchKey(artist: e.artist, album: e.album, title: e.title ?? "")
            out.append(CombinedListen(
                timestamp: Double(e.startedAt),
                trackID: e.trackID ?? idMap[mk],
                artist: e.artist ?? "",
                title: e.title ?? ""
            ))
        }
        for l in local {
            let bucket = Int(l.ts) / 300
            let mk = TrackIdentity.matchKey(artist: l.artist, album: nil, title: l.title)
            let key = "\(bucket)|\(mk)"
            guard seen.insert(key).inserted else { continue }
            out.append(CombinedListen(
                timestamp: l.ts,
                trackID: idMap[mk],
                artist: l.artist,
                title: l.title
            ))
        }
        out.sort { $0.timestamp < $1.timestamp }
        return out
    }

    public func listenSignalCount() async -> Int {
        (try? await pool.read { db in
            let a = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM listening_history") ?? 0
            let b = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM roon_play_events") ?? 0
            let c = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mix_votes") ?? 0
            return a + b + c
        }) ?? 0
    }

    // MARK: - ListenBrainz Recommendations

    public func replaceListenBrainzRecs(
        _ rows: [(trackID: String, source: String, score: Double)],
        cfTotal: Int, cfMatched: Int,
        exploreTitle: String?, exploreTotal: Int, exploreMatched: Int,
        error: String? = nil
    ) async throws {
        let iso = Self.isoFormatter.string(from: Date())
        let now = Date().timeIntervalSince1970
        try await pool.write { db in
            try db.execute(sql: "DELETE FROM listenbrainz_recs")
            let stmt = try db.makeStatement(sql: """
                INSERT OR REPLACE INTO listenbrainz_recs (track_id, source, score, synced_at) VALUES (?, ?, ?, ?)
            """)
            for r in rows {
                try stmt.execute(arguments: [r.trackID, r.source, r.score, iso])
            }
            try db.execute(sql: """
                INSERT OR REPLACE INTO listenbrainz_recs_state
                (id, fetched_at, cf_total, cf_matched, explore_title, explore_total, explore_matched, error)
                VALUES (1, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [now, cfTotal, cfMatched, exploreTitle, exploreTotal, exploreMatched, error])
        }
    }

    public func listenBrainzRecBonuses(cfBonus: Double = 0.85, exploreBonus: Double = 1.1) async -> [String: Double] {
        (try? await pool.read { db in
            var out: [String: Double] = [:]
            for r in try Row.fetchAll(db, sql: "SELECT track_id, source, score FROM listenbrainz_recs") {
                guard let tid = r["track_id"] as String?, let src = r["source"] as String? else { continue }
                let s = r["score"] as Double? ?? 0
                out[tid, default: 0] += (src == "explore") ? exploreBonus : cfBonus * s
            }
            return out
        }) ?? [:]
    }

    /// A refresh that failed: note why, and leave the recommendations and their date alone.
    public func recordListenBrainzRecError(_ error: String) async throws {
        try await pool.write { db in
            try db.execute(sql: """
                INSERT INTO listenbrainz_recs_state (id, fetched_at, error) VALUES (1, 0, ?)
                ON CONFLICT(id) DO UPDATE SET error = excluded.error
            """, arguments: [error])
        }
    }

    public func listenBrainzRecState() async -> [String: Any] {
        (try? await pool.read { db in
            guard let r = try Row.fetchOne(db, sql: "SELECT * FROM listenbrainz_recs_state WHERE id = 1") else {
                return ["fetched": false]
            }
            return [
                "fetched": true,
                "fetched_at": r["fetched_at"] as Double? ?? 0,
                "cf_total": r["cf_total"] as Int? ?? 0,
                "cf_matched": r["cf_matched"] as Int? ?? 0,
                "explore_title": r["explore_title"] as String? ?? "",
                "explore_total": r["explore_total"] as Int? ?? 0,
                "explore_matched": r["explore_matched"] as Int? ?? 0,
                "error": r["error"] as String? ?? NSNull(),
            ]
        }) ?? ["fetched": false]
    }

    // MARK: - Taste v2 Storage

    public func saveTasteModelV2(
        version: String, vectorSig: String, infoJSON: String,
        listensCount: Int, keys: [String], scores: [Float]
    ) async throws {
        let iso = Self.isoFormatter.string(from: Date())
        let blob = scores.withUnsafeBytes { Data($0) }
        let keysData = try JSONEncoder().encode(keys)
        let keysJSON = String(data: keysData, encoding: .utf8) ?? "[]"
        try await pool.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO taste_model_v2
                (id, version, vector_sig, info_json, listens_count, scores_blob, keys_json, updated_at)
                VALUES (1, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [version, vectorSig, infoJSON, listensCount, blob, keysJSON, iso])
        }
    }

    public func loadTasteModelV2(version: String, vectorSig: String) async -> (infoJSON: String, listensCount: Int, keys: [String], scores: [Float])? {
        try? await pool.read { db in
            guard let r = try Row.fetchOne(db, sql: """
                SELECT version, vector_sig, info_json, listens_count, keys_json, scores_blob
                FROM taste_model_v2 WHERE id = 1
            """),
                  r["version"] as String? == version,
                  r["vector_sig"] as String? == vectorSig,
                  let infoJSON = r["info_json"] as String?,
                  let keysJSON = r["keys_json"] as String?,
                  let keysData = keysJSON.data(using: .utf8),
                  let keys = try? JSONDecoder().decode([String].self, from: keysData),
                  let blob = r["scores_blob"] as Data? else { return nil }
            let scores = blob.withUnsafeBytes { raw in Array(raw.bindMemory(to: Float.self)) }
            guard scores.count == keys.count else { return nil }
            return (infoJSON, r["listens_count"] as Int? ?? 0, keys, scores)
        }
    }

    public func appendTasteHistoryV2(
        trainedAt: Double, positives: Int, auc: Double?, aucNew: Double?,
        recallAll: Double?, recallNew: Double?, weightsJSON: String?
    ) async throws {
        try await pool.write { db in
            if let last = try Double.fetchOne(db, sql: "SELECT MAX(trained_at) FROM taste_history_v2"),
               trainedAt - last < 20 * 3600 {
                try db.execute(sql: "DELETE FROM taste_history_v2 WHERE trained_at = ?", arguments: [last])
            }
            try db.execute(sql: """
                INSERT INTO taste_history_v2
                (trained_at, positives, auc, auc_new, recall_all, recall_new, weights_json)
                VALUES (?, ?, ?, ?, ?, ?, ?)
            """, arguments: [trainedAt, positives, auc, aucNew, recallAll, recallNew, weightsJSON])
        }
    }

    public func tasteHistoryV2(limit: Int = 60) async -> [[String: Any]] {
        (try? await pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT trained_at, positives, auc, auc_new, recall_all, recall_new, weights_json
                FROM taste_history_v2 ORDER BY trained_at DESC LIMIT ?
            """, arguments: [limit]).map { r in
                var entry: [String: Any] = [
                    "at": r["trained_at"] as Double? ?? 0,
                    "positives": r["positives"] as Int? ?? 0,
                ]
                if let v = r["auc"] as Double? { entry["auc"] = v }
                if let v = r["auc_new"] as Double? { entry["auc_new"] = v }
                if let v = r["recall_all"] as Double? { entry["recall"] = v }
                if let v = r["recall_new"] as Double? { entry["recall_new"] = v }
                if let wj = r["weights_json"] as String?,
                   let wd = wj.data(using: .utf8),
                   let parsed = try? JSONSerialization.jsonObject(with: wd) {
                    entry["weights"] = parsed
                }
                return entry
            }
        }) ?? []
    }

    // MARK: - Discovery Corner Storage

    public func saveDiscoveryClustersV2(
        syncedAt: String, k: Int, assignments: [(trackID: String, cluster: Int)], centroids: [[Float]]
    ) async throws {
        try await pool.write { db in
            try db.execute(sql: "DELETE FROM discovery_clusters_v2")
            try db.execute(sql: "DELETE FROM discovery_centroids_v2")
            let stmt = try db.makeStatement(sql: "INSERT INTO discovery_clusters_v2 (track_id, cluster) VALUES (?, ?)")
            for a in assignments { try stmt.execute(arguments: [a.trackID, a.cluster]) }
            let cStmt = try db.makeStatement(sql: "INSERT INTO discovery_centroids_v2 (cluster, vector) VALUES (?, ?)")
            for (idx, vec) in centroids.enumerated() {
                try cStmt.execute(arguments: [idx, vec.withUnsafeBytes { Data($0) }])
            }
            try db.execute(sql: """
                INSERT OR REPLACE INTO discovery_meta_v2 (id, synced_at, n_tracks, k) VALUES (1, ?, ?, ?)
            """, arguments: [syncedAt, assignments.count, k])
        }
    }

    public func loadDiscoveryClustersV2() async -> (syncedAt: String, k: Int, assignments: [String: Int], centroids: [Int: [Float]])? {
        try? await pool.read { db in
            guard let meta = try Row.fetchOne(db, sql: "SELECT synced_at, k FROM discovery_meta_v2 WHERE id = 1"),
                  let syncedAt = meta["synced_at"] as String?,
                  let k = meta["k"] as Int? else { return nil }
            var assignments: [String: Int] = [:]
            for r in try Row.fetchAll(db, sql: "SELECT track_id, cluster FROM discovery_clusters_v2") {
                if let tid = r["track_id"] as String?, let c = r["cluster"] as Int? {
                    assignments[tid] = c
                }
            }
            var centroids: [Int: [Float]] = [:]
            for r in try Row.fetchAll(db, sql: "SELECT cluster, vector FROM discovery_centroids_v2") {
                if let c = r["cluster"] as Int?, let d = r["vector"] as Data? {
                    centroids[c] = d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                }
            }
            return (syncedAt, k, assignments, centroids)
        }
    }

    public func appendDiscoveryHistoryV2(at: Double, trackIDs: [String], label: String) async throws {
        let json = String(data: try JSONEncoder().encode(trackIDs), encoding: .utf8) ?? "[]"
        try await pool.write { db in
            try db.execute(sql: "INSERT INTO discovery_history_v2 (at, centroid_json, label) VALUES (?, ?, ?)",
                           arguments: [at, json, label])
        }
    }

    public func recentDiscoveryHistoryV2(weeks: Int = 6) async -> [(at: Double, trackIDs: Set<String>, label: String)] {
        let cutoff = Date().timeIntervalSince1970 - Double(weeks * 7 * 86_400)
        return (try? await pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT at, centroid_json, label FROM discovery_history_v2 WHERE at >= ? ORDER BY at DESC
            """, arguments: [cutoff]).map { r in
                let raw = r["centroid_json"] as String? ?? "[]"
                let ids = (try? JSONDecoder().decode([String].self, from: Data(raw.utf8))) ?? []
                return (r["at"] as Double? ?? 0, Set(ids), r["label"] as String? ?? "")
            }
        }) ?? []
    }

    // MARK: - Votes

    public func recordMixVote(trackID: String, scheduleID: String?, vote: String) async throws {
        let iso = Self.isoFormatter.string(from: Date())
        try await pool.write { db in
            try db.execute(sql: """
                INSERT INTO mix_votes (track_id, schedule_id, vote, created_at) VALUES (?, ?, ?, ?)
            """, arguments: [trackID, scheduleID, vote, iso])
        }
    }

    public func mixVotes(vote: String? = nil) async -> [(trackID: String, scheduleID: String?, vote: String, createdAt: String)] {
        (try? await pool.read { db in
            let rows: [Row]
            if let vote {
                rows = try Row.fetchAll(db, sql: """
                    SELECT track_id, schedule_id, vote, created_at FROM mix_votes WHERE vote = ? ORDER BY created_at DESC, rowid DESC
                """, arguments: [vote])
            } else {
                rows = try Row.fetchAll(db, sql: """
                    SELECT track_id, schedule_id, vote, created_at FROM mix_votes ORDER BY created_at DESC, rowid DESC
                """)
            }
            return rows.map { ($0["track_id"] ?? "", $0["schedule_id"], $0["vote"] ?? "", $0["created_at"] ?? "") }
        }) ?? []
    }

    /// Every track with a standing thumbs down, wherever it was given.
    public func bannedTrackIDs() async -> Set<String> {
        await banned { _ in true }
    }

    /// The tracks to keep out of one mix: a thumbs down given on a schedule's page only counts for that schedule.
    /// Pass nil for a mix without a schedule.
    public func bannedTrackIDs(for scheduleID: String?) async -> Set<String> {
        await banned { $0 == nil || $0 == scheduleID }
    }

    /// The newest vote counts, so "allow" or "clear" lifts an earlier thumbs down.
    private func banned(where applies: (String?) -> Bool) async -> Set<String> {
        var decided: Set<String> = []
        var out: Set<String> = []
        for v in await mixVotes() where applies(v.scheduleID) {
            let id = TrackKey.internalID(v.trackID)
            if decided.insert(id).inserted, v.vote == "down" { out.insert(id) }
        }
        return out
    }

    /// Newest vote per track ("up", "down"); taken back votes are left out.
    public func currentVotes() async -> [String: String] {
        var out: [String: String] = [:]
        for v in await mixVotes() {
            let id = TrackKey.internalID(v.trackID)
            if out[id] == nil { out[id] = v.vote }
        }
        return out.filter { $0.value == "up" || $0.value == "down" }
    }

    // MARK: - Presets & Results

    public func listMixPresets() async -> [MixPresetRecord] {
        (try? await pool.read { db in
            try Row.fetchAll(db, sql: "SELECT id, name, request_json, created_at FROM mix_presets ORDER BY name COLLATE NOCASE")
                .map { MixPresetRecord(id: $0["id"], name: $0["name"], requestJSON: $0["request_json"], createdAt: $0["created_at"]) }
        }) ?? []
    }

    public func saveMixPreset(id: String = UUID().uuidString, name: String, requestJSON: String) async throws -> MixPresetRecord {
        let iso = Self.isoFormatter.string(from: Date())
        try await pool.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO mix_presets (id, name, request_json, created_at) VALUES (?, ?, ?, ?)
            """, arguments: [id, name, requestJSON, iso])
        }
        return MixPresetRecord(id: id, name: name, requestJSON: requestJSON, createdAt: iso)
    }

    public func deleteMixPreset(id: String) async throws {
        try await pool.write { db in
            try db.execute(sql: "DELETE FROM mix_presets WHERE id = ?", arguments: [id])
        }
    }

    public func saveMixResult(_ r: MixResultRecord) async throws {
        try await pool.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO mix_results
                (id, result_type, title, subtitle, prompt, snapshot_json, request_json, track_count, art_key, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [r.id, r.resultType, r.title, r.subtitle, r.prompt, r.snapshotJSON,
                             r.requestJSON, r.trackCount, r.artKey, r.createdAt])
        }
    }

    public func listMixResults(limit: Int = 40) async -> [MixResultRecord] {
        (try? await pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, result_type, title, subtitle, prompt, snapshot_json, request_json, track_count, art_key, created_at
                FROM mix_results ORDER BY created_at DESC LIMIT ?
            """, arguments: [limit]).map {
                MixResultRecord(
                    id: $0["id"], resultType: $0["result_type"], title: $0["title"],
                    subtitle: $0["subtitle"], prompt: $0["prompt"], snapshotJSON: $0["snapshot_json"],
                    requestJSON: $0["request_json"], trackCount: $0["track_count"] ?? 0,
                    artKey: $0["art_key"], createdAt: $0["created_at"]
                )
            }
        }) ?? []
    }

    public func getMixResult(id: String) async -> MixResultRecord? {
        try? await pool.read { db in
            guard let r = try Row.fetchOne(db, sql: """
                SELECT id, result_type, title, subtitle, prompt, snapshot_json, request_json, track_count, art_key, created_at
                FROM mix_results WHERE id = ?
            """, arguments: [id]) else { return nil }
            return MixResultRecord(
                id: r["id"], resultType: r["result_type"], title: r["title"],
                subtitle: r["subtitle"], prompt: r["prompt"], snapshotJSON: r["snapshot_json"],
                requestJSON: r["request_json"], trackCount: r["track_count"] ?? 0,
                artKey: r["art_key"], createdAt: r["created_at"]
            )
        }
    }

    public func deleteMixResult(id: String) async throws {
        try await pool.write { db in
            try db.execute(sql: "DELETE FROM mix_results WHERE id = ?", arguments: [id])
        }
    }

    // MARK: - Schedules

    public func listScheduledMixes() async -> [ScheduledMixRecord] {
        (try? await pool.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM scheduled_mixes ORDER BY playlist_title COLLATE NOCASE")
                .map(Self.decodeSchedule)
        }) ?? []
    }

    public func getScheduledMix(id: String) async -> ScheduledMixRecord? {
        try? await pool.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM scheduled_mixes WHERE id = ?", arguments: [id])
                .map(Self.decodeSchedule)
        }
    }

    public func upsertScheduledMix(_ s: ScheduledMixRecord) async throws {
        try await pool.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO scheduled_mixes
                (id, playlist_id, playlist_title, frequency, hour, weekday, timezone, request_json,
                 enabled, next_run_at, last_run_at, running_since, failure_count, last_error, cost_per_run, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [
                s.id, s.playlistID, s.playlistTitle, s.frequency, s.hour, s.weekday, s.timezone,
                s.requestJSON, s.enabled ? 1 : 0, s.nextRunAt, s.lastRunAt, s.runningSince,
                s.failureCount, s.lastError, s.costPerRun, s.createdAt
            ])
        }
    }

    public func deleteScheduledMix(id: String) async throws {
        try await pool.write { db in
            try db.execute(sql: "DELETE FROM schedule_runs WHERE schedule_id = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM scheduled_mixes WHERE id = ?", arguments: [id])
        }
    }

    public func insertScheduleRun(_ r: ScheduleRunRecord) async throws {
        try await pool.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO schedule_runs
                (id, schedule_id, ran_at, moment_label, narrative, track_ids_json, reasons_json, features_json, cost, duration_s, outcome, error)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [
                r.id, r.scheduleID, r.ranAt, r.momentLabel, r.narrative, r.trackIDsJSON,
                r.reasonsJSON, r.featuresJSON, r.cost, r.durationSeconds, r.outcome, r.error
            ])
        }
    }

    public func scheduleRuns(scheduleID: String, limit: Int = 40) async -> [ScheduleRunRecord] {
        (try? await pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM schedule_runs WHERE schedule_id = ? ORDER BY ran_at DESC LIMIT ?
            """, arguments: [scheduleID, limit]).map {
                ScheduleRunRecord(
                    id: $0["id"], scheduleID: $0["schedule_id"], ranAt: $0["ran_at"],
                    momentLabel: $0["moment_label"], narrative: $0["narrative"],
                    trackIDsJSON: $0["track_ids_json"], reasonsJSON: $0["reasons_json"],
                    featuresJSON: $0["features_json"], cost: $0["cost"] ?? 0,
                    durationSeconds: $0["duration_s"] ?? 0, outcome: $0["outcome"], error: $0["error"]
                )
            }
        }) ?? []
    }

    /// What all runs of each schedule cost together, and how many tracks the newest one had.
    public func scheduleRunTotals() async -> [String: (cost: Double, lastTracks: Int)] {
        (try? await pool.read { db in
            var out: [String: (cost: Double, lastTracks: Int)] = [:]
            for r in try Row.fetchAll(db, sql: """
                SELECT schedule_id, SUM(cost) AS cost, track_ids_json, MAX(ran_at) FROM schedule_runs GROUP BY schedule_id
            """) {
                let ids: String = r["track_ids_json"] ?? "[]"
                let n = (try? JSONDecoder().decode([String].self, from: Data(ids.utf8)))?.count ?? 0
                out[r["schedule_id"]] = (r["cost"] ?? 0, n)
            }
            return out
        }) ?? [:]
    }

    /// Match key per track id, for the ids that have one.
    public func matchKeysByTrackID(_ ids: [String]) async -> [String: String] {
        (try? await pool.read { db in
            var out: [String: String] = [:]
            for chunk in stride(from: 0, to: ids.count, by: 500).map({ Array(ids[$0..<min($0 + 500, ids.count)]) }) {
                let marks = databaseQuestionMarks(count: chunk.count)
                for r in try Row.fetchAll(db, sql: "SELECT id, match_key FROM tracks WHERE match_key IS NOT NULL AND id IN (\(marks))",
                                          arguments: StatementArguments(chunk)) {
                    out[r["id"]] = r["match_key"]
                }
            }
            return out
        }) ?? [:]
    }

    // MARK: - Genre Groups & Calibration State

    public func loadGenreGroups() async -> [String: [String]] {
        (try? await pool.read { db in
            var map: [String: [String]] = [:]
            for r in try Row.fetchAll(db, sql: "SELECT name, genres_json FROM genre_groups ORDER BY name") {
                guard let name = r["name"] as String?,
                      let raw = r["genres_json"] as String?,
                      let list = try? JSONDecoder().decode([String].self, from: Data(raw.utf8)) else { continue }
                map[name] = list
            }
            return map
        }) ?? [:]
    }

    public func replaceGenreGroups(_ groups: [String: [String]]) async throws {
        let iso = Self.isoFormatter.string(from: Date())
        try await pool.write { db in
            try db.execute(sql: "DELETE FROM genre_groups")
            let stmt = try db.makeStatement(sql: "INSERT INTO genre_groups (name, genres_json, updated_at) VALUES (?, ?, ?)")
            for (name, genres) in groups {
                let raw = String(data: try JSONEncoder().encode(genres), encoding: .utf8) ?? "[]"
                try stmt.execute(arguments: [name, raw, iso])
            }
        }
    }

    public func saveCalibrationState(
        version: String, energyCVAUC: Double?, valenceCVAUC: Double?, labelledCount: Int
    ) async throws {
        let iso = Self.isoFormatter.string(from: Date())
        try await pool.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO calibration_state
                (id, version, energy_cv_auc, valence_cv_auc, labelled_count, updated_at)
                VALUES (1, ?, ?, ?, ?, ?)
            """, arguments: [version, energyCVAUC, valenceCVAUC, labelledCount, iso])
        }
    }

    public func loadCalibrationState() async -> [String: Any] {
        (try? await pool.read { db in
            guard let r = try Row.fetchOne(db, sql: "SELECT * FROM calibration_state WHERE id = 1") else {
                return ["calibrated": false]
            }
            var out: [String: Any] = [
                "calibrated": true,
                "version": r["version"] as String? ?? "",
                "labelled_count": r["labelled_count"] as Int? ?? 0,
                "updated_at": r["updated_at"] as String? ?? "",
            ]
            if let v = r["energy_cv_auc"] as Double? { out["energy_cv_auc"] = v }
            if let v = r["valence_cv_auc"] as Double? { out["valence_cv_auc"] = v }
            return out
        }) ?? ["calibrated": false]
    }

    private static func decodeSchedule(_ r: Row) -> ScheduledMixRecord {
        ScheduledMixRecord(
            id: r["id"],
            playlistID: r["playlist_id"],
            playlistTitle: r["playlist_title"],
            frequency: r["frequency"],
            hour: r["hour"] ?? 6,
            weekday: r["weekday"] ?? 0,
            timezone: r["timezone"] ?? "Europe/Amsterdam",
            requestJSON: r["request_json"],
            enabled: (r["enabled"] as Int? ?? 1) != 0,
            nextRunAt: r["next_run_at"],
            lastRunAt: r["last_run_at"],
            runningSince: r["running_since"],
            failureCount: r["failure_count"] ?? 0,
            lastError: r["last_error"],
            costPerRun: r["cost_per_run"] ?? 0,
            createdAt: r["created_at"]
        )
    }
}

// MARK: - Unified Models

public struct UnifiedTrackMeta: Sendable, Codable {
    public var id: String
    public var title: String
    public var artist: String
    public var album: String
    public var albumKey: String?
    public var year: Int?
    public var isLive: Bool
    public var matchKey: String?
    public var imageKey: String?
    public var filePath: String?
    public var bpm: Double?
    public var bpmConfidence: Double?
    public var camelot: String?
    public var energy: Double?
    public var attributesJSON: String?
    public var popularity: Int?
    public var loudness: Double?
    public var mbid: String?
    public var duration: Double?
    public var tagsJSON: String?
    public var moodsJSON: String?
    /// "fade" or "cold"; nil when the file has not been listened to yet.
    public var ending: String?

    public init(
        id: String, title: String, artist: String = "", album: String = "",
        albumKey: String? = nil, year: Int? = nil, isLive: Bool = false,
        matchKey: String? = nil, imageKey: String? = nil, filePath: String? = nil,
        bpm: Double? = nil, bpmConfidence: Double? = nil, camelot: String? = nil,
        energy: Double? = nil, attributesJSON: String? = nil, popularity: Int? = nil,
        loudness: Double? = nil, mbid: String? = nil, duration: Double? = nil,
        tagsJSON: String? = nil, moodsJSON: String? = nil, ending: String? = nil
    ) {
        self.id = id; self.title = title; self.artist = artist; self.album = album
        self.albumKey = albumKey; self.year = year; self.isLive = isLive
        self.matchKey = matchKey; self.imageKey = imageKey; self.filePath = filePath
        self.bpm = bpm; self.bpmConfidence = bpmConfidence; self.camelot = camelot
        self.energy = energy; self.attributesJSON = attributesJSON; self.popularity = popularity
        self.loudness = loudness; self.mbid = mbid; self.duration = duration
        self.tagsJSON = tagsJSON; self.moodsJSON = moodsJSON; self.ending = ending
    }

    /// Parses a flat JSON object of numeric values (`{"key":number,...}`) without `JSONDecoder` overhead.
    /// Falls back to `JSONSerialization` when escapes or non-simple formatting are present.
    static func parseFlatDoubleMap(_ raw: String?) -> [String: Double] {
        guard let raw, !raw.isEmpty else { return [:] }
        if raw.contains("\\") { return fallbackParseDoubleMap(raw) }
        let bytes = Array(raw.utf8)
        let n = bytes.count
        var i = 0
        func skipWS() {
            while i < n {
                let b = bytes[i]
                if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D { i += 1 } else { break }
            }
        }
        skipWS()
        guard i < n, bytes[i] == 0x7B else { return fallbackParseDoubleMap(raw) } // '{'
        i += 1
        skipWS()
        if i < n, bytes[i] == 0x7D { // '}'
            i += 1
            skipWS()
            return i == n ? [:] : fallbackParseDoubleMap(raw)
        }
        var out: [String: Double] = [:]
        while i < n {
            guard bytes[i] == 0x22 else { return fallbackParseDoubleMap(raw) } // '"'
            i += 1
            let keyStart = i
            while i < n, bytes[i] != 0x22 { i += 1 }
            guard i < n, let key = String(bytes: bytes[keyStart..<i], encoding: .utf8) else {
                return fallbackParseDoubleMap(raw)
            }
            i += 1
            skipWS()
            guard i < n, bytes[i] == 0x3A else { return fallbackParseDoubleMap(raw) } // ':'
            i += 1
            skipWS()
            let numStart = i
            while i < n {
                let isNum: Bool   // digits - + . e E; a switch, because one long expression is too slow to type-check in CI
                switch bytes[i] {
                case 0x30...0x39, 0x2D, 0x2B, 0x2E, 0x65, 0x45: isNum = true
                default: isNum = false
                }
                if isNum { i += 1 } else { break }
            }
            guard i > numStart,
                  let numStr = String(bytes: bytes[numStart..<i], encoding: .utf8),
                  let val = Double(numStr) else {
                return fallbackParseDoubleMap(raw)
            }
            out[key] = val
            skipWS()
            guard i < n else { return fallbackParseDoubleMap(raw) }
            if bytes[i] == 0x2C { // ','
                i += 1
                skipWS()
                continue
            }
            if bytes[i] == 0x7D { // '}'
                i += 1
                skipWS()
                return i == n ? out : fallbackParseDoubleMap(raw)
            }
            return fallbackParseDoubleMap(raw)
        }
        return fallbackParseDoubleMap(raw)
    }

    private static func fallbackParseDoubleMap(_ raw: String) -> [String: Double] {
        guard let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var out: [String: Double] = [:]
        out.reserveCapacity(dict.count)
        for (k, v) in dict {
            if v is Bool { continue }
            if let d = v as? Double { out[k] = d } else if let n = v as? Int { out[k] = Double(n) }
        }
        return out
    }

    public var attributes: [String: Double] {
        Self.parseFlatDoubleMap(attributesJSON)
    }

    public func attribute(_ key: String) -> Double? {
        attributes[key]
    }

    public var tags: [String] {
        guard let raw = tagsJSON, let data = raw.data(using: .utf8),
              let arr = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return arr
    }

    public var moods: [String: Double] {
        Self.parseFlatDoubleMap(moodsJSON)
    }

    public var floatMoods: [String: Float] {
        moods.mapValues(Float.init)
    }
}

public struct EmbeddingMatrix: Sendable {
    public let keys: [String]
    public let matchKeys: [String]
    public let dim: Int
    public let rawFlat: [Float]
    /// `EmbeddingSignature.fullSignature` of the stored vectors this was read from; empty when made by hand.
    public let signature: String
    /// What the shared copy is filed under: the signature and the row limit it was read with.
    let cacheKey: String

    public init(keys: [String], matchKeys: [String], dim: Int, rawFlat: [Float], signature: String = "", cacheKey: String? = nil) {
        self.keys = keys
        self.matchKeys = matchKeys
        self.dim = dim
        self.rawFlat = rawFlat
        self.signature = signature
        self.cacheKey = cacheKey ?? signature
    }

    public var count: Int { keys.count }

    public func indexByKey() -> [String: Int] {
        var map: [String: Int] = [:]
        map.reserveCapacity(keys.count)
        for (i, k) in keys.enumerated() { map[k] = i }
        return map
    }

    public func vector(at row: Int) -> [Float] {
        guard row >= 0, row < count else { return [] }
        return Array(rawFlat[(row * dim)..<((row + 1) * dim)])
    }
}

public struct CombinedListen: Sendable, Codable {
    public let timestamp: Double
    public let trackID: String?
    public let artist: String
    public let title: String
}

public struct MixPresetRecord: Sendable, Codable {
    public let id: String
    public let name: String
    public let requestJSON: String
    public let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, name
        case requestJSON = "request_json"
        case createdAt = "created_at"
    }
}

public struct MixResultRecord: Sendable, Codable {
    public let id: String
    public let resultType: String
    public let title: String
    public let subtitle: String?
    public let prompt: String?
    public let snapshotJSON: String
    public let requestJSON: String?
    public let trackCount: Int
    public let artKey: String?
    public let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, title, subtitle, prompt
        case resultType = "result_type"
        case snapshotJSON = "snapshot_json"
        case requestJSON = "request_json"
        case trackCount = "track_count"
        case artKey = "art_key"
        case createdAt = "created_at"
    }
}

public struct ScheduledMixRecord: Sendable, Codable {
    public var id: String
    public var playlistID: String?
    public var playlistTitle: String
    public var frequency: String
    public var hour: Int
    public var weekday: Int
    public var timezone: String
    public var requestJSON: String
    public var enabled: Bool
    public var nextRunAt: String?
    public var lastRunAt: String?
    public var runningSince: String?
    public var failureCount: Int
    public var lastError: String?
    public var costPerRun: Double
    public var createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, frequency, hour, weekday, timezone, enabled
        case playlistID = "playlist_id"
        case playlistTitle = "playlist_title"
        case requestJSON = "request_json"
        case nextRunAt = "next_run_at"
        case lastRunAt = "last_run_at"
        case runningSince = "running_since"
        case failureCount = "failure_count"
        case lastError = "last_error"
        case costPerRun = "cost_per_run"
        case createdAt = "created_at"
    }
}

public struct ScheduleRunRecord: Sendable, Codable {
    public let id: String
    public let scheduleID: String
    public let ranAt: String
    public let momentLabel: String?
    public let narrative: String?
    public let trackIDsJSON: String
    public let reasonsJSON: String?
    public let featuresJSON: String?
    public let cost: Double
    public let durationSeconds: Double
    public let outcome: String
    public let error: String?

    enum CodingKeys: String, CodingKey {
        case id, narrative, cost, outcome, error
        case scheduleID = "schedule_id"
        case ranAt = "ran_at"
        case momentLabel = "moment_label"
        case trackIDsJSON = "track_ids_json"
        case reasonsJSON = "reasons_json"
        case featuresJSON = "features_json"
        case durationSeconds = "duration_seconds"
    }
}

/// Reads the fixed-format times that the listen log stores ("2027-01-01T04:52:38Z") without a formatter (44 us each
/// with `ISO8601DateFormatter`, so 2 s for 49k listens). Anything else falls back to the formatter, so the outcome is
/// the same for every text.
enum ListenDates {
    private static let formatter = ISO8601DateFormatter()
    private static let formatterLock = NSLock()

    static func seconds(_ text: String) -> Double? {
        if let fast = fast(text) { return fast }
        formatterLock.lock(); defer { formatterLock.unlock() }
        return formatter.date(from: text)?.timeIntervalSince1970
    }

    static func fast(_ text: String) -> Double? {
        var result: Double?
        var text = text
        text.withUTF8 { b in
            guard b.count == 20, b[4] == 45, b[7] == 45, b[10] == 84, b[13] == 58, b[16] == 58, b[19] == 90 else { return }
            func n(_ i: Int, _ len: Int) -> Int? {
                var v = 0
                for k in i..<(i + len) {
                    let c = Int(b[k]) - 48
                    guard (0...9).contains(c) else { return nil }
                    v = v * 10 + c
                }
                return v
            }
            guard let y = n(0, 4), let mo = n(5, 2), let d = n(8, 2), let h = n(11, 2), let mi = n(14, 2), let sec = n(17, 2),
                  y >= 1970, (1...12).contains(mo), h < 24, mi < 60, sec < 60 else { return }
            let leap = (y % 4 == 0 && y % 100 != 0) || y % 400 == 0
            let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
            guard (1...days[mo - 1]).contains(d) else { return }
            // Days since 1970-01-01 (civil-from-days, Howard Hinnant).
            let yy = mo <= 2 ? y - 1 : y
            let era = yy / 400
            let yoe = yy - era * 400
            let doy = (153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5 + d - 1
            let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
            let day = era * 146_097 + doe - 719_468
            result = Double(day * 86_400 + h * 3_600 + mi * 60 + sec)
        }
        return result
    }
}

/// The parsed listen log, kept while its stamp is the same. Callers at the same time share one build.
final class ListenHistoryCache: @unchecked Sendable {
    private let lock = NSLock()
    private var revision: String?
    private var builtAt = Date.distantPast
    private var value: [CombinedListen] = []
    private var inflight: (revision: String, task: Task<[CombinedListen], Never>)?
    /// A stamp cannot see every kind of change; never trust a copy longer than this.
    static let maxAge: TimeInterval = 300

    func list(revision: String, build: @escaping @Sendable () async -> [CombinedListen]) async -> [CombinedListen] {
        lock.lock()
        if self.revision == revision, Date().timeIntervalSince(builtAt) < Self.maxAge {
            let v = value
            lock.unlock()
            return v
        }
        let task: Task<[CombinedListen], Never>
        if let inflight, inflight.revision == revision {
            task = inflight.task
        } else {
            task = Task { await build() }
            inflight = (revision, task)
        }
        lock.unlock()
        let built = await task.value
        lock.lock()
        self.revision = revision; builtAt = Date(); value = built
        if inflight?.revision == revision { inflight = nil }
        lock.unlock()
        return built
    }
}
