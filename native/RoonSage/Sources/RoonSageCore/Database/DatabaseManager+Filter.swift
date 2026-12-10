import Foundation
import GRDB

extension DatabaseManager {
    // MARK: - Filter tracks (curation)

    public struct FilterOptions: Sendable {
        public var genres:      [String] = []
        public var decades:     [Int]    = []
        public var artists:     [String] = []
        public var keywords:    String   = ""
        public var tags:        [String] = []   // LLM audio tags (matched via track_audio_features)
        /// Work titles (films/games/…). A track matches when its ALBUM starts with
        /// one of them ("Up (Original Motion Picture Soundtrack)") or its TITLE quotes
        /// one ('Le Festin (From "Ratatouille")'). Deliberately not a word search:
        /// "Up" must not pull in "Uprising" or "Waking Up".
        public var titlesAny:   [String] = []
        public var albumKey:    String?  = nil
        public var excludeLive: Bool     = true
        /// Multitag mode: when true a track must match *every* selected genre
        /// (AND), not just one of them (OR) — muffon-style narrowing.
        public var matchAllGenres: Bool  = false
        public var limit:       Int      = 500
        /// Row offset for pagination — powers the filtered library list's infinite scroll.
        public var offset:      Int      = 0
        public init() {}
    }

    public func filterTracks(options: FilterOptions) async throws ->[TrackRecord] {
        try await pool.read { db in
            var conditions: [String] = []
            var args: [DatabaseValueConvertible] = []

            if !options.genres.isEmpty {
                // Each genre matches its own descendant subgenres against either
                // source: Roon genres (track_genres, by track id) OR MusicBrainz
                // genres (track_mb_genres, by content match_key), lowercased.
                func genreClause(_ expanded: [String]) -> String {
                    let ph = expanded.map { _ in "?" }.joined(separator: ",")
                    return """
                        (t.id IN (SELECT track_id FROM track_genres WHERE LOWER(genre) IN (\(ph)))
                         OR t.match_key IN (SELECT match_key FROM track_mb_genres WHERE genre IN (\(ph))))
                    """
                }
                if options.matchAllGenres {
                    // Multitag AND: one clause per selected genre, all required.
                    for g in options.genres {
                        let expanded = try Self.expandGenres(db, [g])
                        conditions.append(genreClause(expanded))
                        args.append(contentsOf: expanded as [DatabaseValueConvertible])   // Roon clause
                        args.append(contentsOf: expanded as [DatabaseValueConvertible])   // MB clause
                    }
                } else {
                    // Any-of (OR): one clause over the union of descendants.
                    let expanded = try Self.expandGenres(db, options.genres)
                    conditions.append(genreClause(expanded))
                    args.append(contentsOf: expanded as [DatabaseValueConvertible])   // Roon clause
                    args.append(contentsOf: expanded as [DatabaseValueConvertible])   // MB clause
                }
            }
            if !options.decades.isEmpty {
                let dc = options.decades.map { _ in "(t.year >= ? AND t.year < ?)" }.joined(separator: " OR ")
                conditions.append("(\(dc))")
                for d in options.decades { args.append(d); args.append(d + 10) }
            }
            if !options.artists.isEmpty {
                let ac = options.artists.map { _ in "LOWER(t.artist) LIKE LOWER(?)" }.joined(separator: " OR ")
                conditions.append("(\(ac))")
                args.append(contentsOf: options.artists.map { "%\($0)%" as DatabaseValueConvertible })
            }
            if !options.keywords.isEmpty, let match = Self.ftsQuery(options.keywords) {
                // FTS5 prefix match per keyword token (AND-combined) — replaces
                // a leading-wildcard LIKE that scanned the whole table.
                conditions.append("t.rowid IN (SELECT rowid FROM tracks_fts WHERE tracks_fts MATCH ?)")
                args.append(match)
            }
            let works = Self.workTitles(options.titlesAny)
            if !works.isEmpty {
                // Whole title only. Multi-word title: the album IS it or starts with
                // "title " / "title:". One-word title ("Up", "Coco", "Hook"): only a
                // soundtrack-shaped album — "title (…", "title: …", "title - …" — because
                // the album "Up" is R.E.M. and "Up All Night" is something else again.
                // Either way the track title may quote it: (From "X") or "X"/Soundtrack.
                var parts: [String] = []
                for w in works {
                    let e = Self.likeEscaped(w)
                    var alts: [String] = []
                    if w.contains(" ") {
                        alts.append("LOWER(t.album) = ?"); args.append(w)
                        alts.append("LOWER(t.album) LIKE ? ESCAPE '\\'"); args.append("\(e) %")
                    } else {
                        alts.append("LOWER(t.album) LIKE ? ESCAPE '\\'"); args.append("\(e) (%")
                        alts.append("LOWER(t.album) LIKE ? ESCAPE '\\'"); args.append("\(e) - %")
                    }
                    alts.append("LOWER(t.album) LIKE ? ESCAPE '\\'"); args.append("\(e):%")
                    alts.append("LOWER(t.title) LIKE ? ESCAPE '\\'"); args.append("%\"\(e)\"%")
                    alts.append("LOWER(t.title) LIKE ? ESCAPE '\\'"); args.append("%\"\(e)/%")
                    parts.append("(" + alts.joined(separator: " OR ") + ")")
                }
                conditions.append("(" + parts.joined(separator: " OR ") + ")")
            }
            if !options.tags.isEmpty {
                let tc = options.tags.map { _ in "LOWER(f.tags) LIKE ?" }.joined(separator: " OR ")
                conditions.append("t.match_key IN (SELECT match_key FROM track_audio_features f WHERE \(tc))")
                args.append(contentsOf: options.tags.map { "%\"\($0.lowercased())\"%" as DatabaseValueConvertible })
            }
            if let key = options.albumKey {
                conditions.append("t.album_key = ?")
                args.append(key as DatabaseValueConvertible)
            }
            if options.excludeLive { conditions.append("t.is_live = 0") }

            let whereClause = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
            let sql = "SELECT t.* FROM tracks t \(whereClause) ORDER BY t.artist, t.year, t.title LIMIT ? OFFSET ?"
            args.append(options.limit)
            args.append(options.offset)

            return try TrackRecord.fetchAll(db, sql: sql, arguments: StatementArguments(args))
        }
    }

    /// Fetch the genre tags for a set of tracks from both sources — Roon
    /// `track_genres` (by id) and MusicBrainz `track_mb_genres` (by content
    /// match_key) — for the generation genre-purity gate. One chunked read per
    /// source; returns a tag list per track id / match_key.
    public func genresForTracks(ids: [String], matchKeys: [String]) async throws
        -> (roon: [String: [String]], mb: [String: [String]]) {
        try await pool.read { db in
            var roon: [String: [String]] = [:]
            var mb: [String: [String]] = [:]
            let chunk = Self.rowsPerChunk(columns: 1)
            var i = 0
            while i < ids.count {
                let slice = ids[i..<min(i + chunk, ids.count)]
                let ph = slice.map { _ in "?" }.joined(separator: ",")
                for r in try Row.fetchAll(db, sql: "SELECT track_id, genre FROM track_genres WHERE track_id IN (\(ph))",
                                          arguments: StatementArguments(Array(slice) as [DatabaseValueConvertible])) {
                    if let id = r["track_id"] as String?, let g = r["genre"] as String? { roon[id, default: []].append(g) }
                }
                i += slice.count
            }
            var k = 0
            while k < matchKeys.count {
                let slice = matchKeys[k..<min(k + chunk, matchKeys.count)]
                let ph = slice.map { _ in "?" }.joined(separator: ",")
                for r in try Row.fetchAll(db, sql: "SELECT match_key, genre FROM track_mb_genres WHERE match_key IN (\(ph))",
                                          arguments: StatementArguments(Array(slice) as [DatabaseValueConvertible])) {
                    if let key = r["match_key"] as String?, let g = r["genre"] as String? { mb[key, default: []].append(g) }
                }
                k += slice.count
            }
            return (roon, mb)
        }
    }

    // MARK: - Playlists

    public struct PlaylistSummary: Sendable, Codable {
        public var id: Int64
        public var name: String
        public var trackCount: Int
        public var createdAt: String
        /// Origin of the playlist: "listenbrainz" for imported ListenBrainz
        /// playlists, nil for user-curated ones. Lets clients show a source badge.
        public var source: String?
    }

    public func savePlaylist(name: String, tracks: [TrackRecord]) async throws ->Int64 {
        try await pool.write { db in
            let iso = Self.isoFormatter.string(from: Date())
            try db.execute(sql: "INSERT INTO playlists (name, created_at) VALUES (?, ?)", arguments: [name, iso])
            let pid = db.lastInsertedRowID
            let chunk = Self.rowsPerChunk(columns: 9)
            var start = 0
            while start < tracks.count {
                let end = min(start + chunk, tracks.count)
                let placeholders = (start..<end).map { _ in "(?,?,?,?,?,?,?,?,?)" }.joined(separator: ",")
                var args: [DatabaseValueConvertible?] = []
                args.reserveCapacity((end - start) * 9)
                for i in start..<end {
                    let t = tracks[i]
                    args.append(contentsOf: [pid, i, t.id, t.title, t.artist, t.album, t.albumKey, t.year, t.isLive] as [DatabaseValueConvertible?])
                }
                try db.execute(sql: """
                    INSERT INTO playlist_tracks
                      (playlist_id, position, track_id, title, artist, album, album_key, year, is_live)
                    VALUES \(placeholders)
                """, arguments: StatementArguments(args))
                start += chunk
            }
            return pid
        }
    }

    /// A playlist imported from an external source (e.g. ListenBrainz). `externalID`
    /// is a stable, source-scoped key ("listenbrainz:<mbid>") used for idempotent sync.
    public struct ExternalPlaylist: Sendable {
        public var externalID: String
        public var name: String
        public var tracks: [TrackRecord]
        public init(externalID: String, name: String, tracks: [TrackRecord]) {
            self.externalID = externalID
            self.name = name
            self.tracks = tracks
        }
    }

    /// Reconcile the set of playlists imported from a given source against the
    /// freshly-fetched `playlists`, all in one transaction:
    ///   • playlists no longer present upstream are removed,
    ///   • existing ones are replaced (refreshing their tracks),
    ///   • new ones are inserted.
    /// `sourcePrefix` scopes the reconcile (e.g. "listenbrainz:") so playlists from
    /// other sources — and user-curated ones (NULL external_id) — are left untouched.
    public func syncExternalPlaylists(sourcePrefix: String, playlists: [ExternalPlaylist]) async throws {
        try await pool.write { db in
            let iso = Self.isoFormatter.string(from: Date())
            let keep = playlists.map { $0.externalID }

            // Prune playlists from this source that are no longer upstream. Deleting
            // the playlist row cascades to its playlist_tracks.
            if keep.isEmpty {
                try db.execute(
                    sql: "DELETE FROM playlists WHERE external_id LIKE ?",
                    arguments: ["\(sourcePrefix)%"]
                )
            } else {
                let ph = keep.map { _ in "?" }.joined(separator: ",")
                var args: [DatabaseValueConvertible] = ["\(sourcePrefix)%"]
                args.append(contentsOf: keep as [DatabaseValueConvertible])
                try db.execute(
                    sql: "DELETE FROM playlists WHERE external_id LIKE ? AND external_id NOT IN (\(ph))",
                    arguments: StatementArguments(args)
                )
            }

            let chunk = Self.rowsPerChunk(columns: 9)
            for pl in playlists {
                // Replace in place: drop the existing copy (cascades its tracks),
                // then re-insert so renamed/reordered upstream playlists stay in sync.
                try db.execute(sql: "DELETE FROM playlists WHERE external_id = ?", arguments: [pl.externalID])
                try db.execute(
                    sql: "INSERT INTO playlists (name, created_at, external_id) VALUES (?, ?, ?)",
                    arguments: [pl.name, iso, pl.externalID]
                )
                let pid = db.lastInsertedRowID
                var start = 0
                while start < pl.tracks.count {
                    let end = min(start + chunk, pl.tracks.count)
                    let placeholders = (start..<end).map { _ in "(?,?,?,?,?,?,?,?,?)" }.joined(separator: ",")
                    var args: [DatabaseValueConvertible?] = []
                    args.reserveCapacity((end - start) * 9)
                    for i in start..<end {
                        let t = pl.tracks[i]
                        args.append(contentsOf: [pid, i, t.id, t.title, t.artist, t.album, t.albumKey, t.year, t.isLive] as [DatabaseValueConvertible?])
                    }
                    try db.execute(sql: """
                        INSERT INTO playlist_tracks
                          (playlist_id, position, track_id, title, artist, album, album_key, year, is_live)
                        VALUES \(placeholders)
                    """, arguments: StatementArguments(args))
                    start += chunk
                }
            }
        }
    }

    public func listPlaylists() async throws ->[PlaylistSummary] {
        try await pool.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT p.id, p.name, p.created_at, p.external_id, COUNT(pt.position) AS cnt
                FROM playlists p LEFT JOIN playlist_tracks pt ON pt.playlist_id = p.id
                GROUP BY p.id ORDER BY p.created_at DESC
            """)
            return rows.map {
                let ext = $0["external_id"] as String?
                let source: String?
                switch ext {
                case let e? where e.hasPrefix("listenbrainz:"): source = "listenbrainz"
                case let e? where e.hasPrefix("lastfm:"):       source = "lastfm"
                // Generated here rather than imported, but the same rule
                // applies: it is not user-curated, so a client must be able to
                // tell it apart and must not treat it as something to preserve.
                case let e? where e.hasPrefix(RecapService.sourcePrefix): source = "recap"
                default:                                        source = nil
                }
                return PlaylistSummary(
                    id: $0["id"] as Int64? ?? 0,
                    name: $0["name"] as String? ?? "",
                    trackCount: $0["cnt"] as Int? ?? 0,
                    createdAt: $0["created_at"] as String? ?? "",
                    source: source
                )
            }
        }
    }

    /// Saved tracks as stored (track_id may be stale after a resync).
    public func playlistTracks(id: Int64) async throws ->[TrackRecord] {
        try await pool.read { db in
            try TrackRecord.fetchAll(db, sql: """
                SELECT track_id AS id, title, artist, album, album_key, year, is_live
                FROM playlist_tracks WHERE playlist_id = ? ORDER BY position
            """, arguments: [id])
        }
    }

    public func deletePlaylist(id: Int64) async throws {
        try await pool.write { db in
            try db.execute(sql: "DELETE FROM playlists WHERE id = ?", arguments: [id])
        }
    }

    /// Re-resolve a saved track to a CURRENT library track (Roon item_keys change
    /// across resyncs). Matches by title + artist, case-insensitive. Drops tracks
    /// that aren't in the library — use `resolveCurrentTracksAligned` when callers
    /// need to know which ones missed (e.g. to fall back to Qobuz).
    public func resolveCurrentTracks(_ saved: [TrackRecord]) async throws ->[TrackRecord] {
        try await resolveCurrentTracksAligned(saved).compactMap { $0 }
    }

    /// Like `resolveCurrentTracks`, but returns one element per input track
    /// (preserving order): the current-library match, or `nil` when the track
    /// isn't in the library. Lets playback fall back to Qobuz for the misses.
    public func resolveCurrentTracksAligned(_ saved: [TrackRecord]) async throws ->[TrackRecord?] {
        guard !saved.isEmpty else { return [] }
        return try await pool.read { db in
            // One query fetching every candidate by title, then resolve in-memory
            // (was one SELECT per saved track).
            let titles = Array(Set(saved.map { $0.title.lowercased() }))
            var byTitle: [String: [TrackRecord]] = [:]
            let chunk = Self.rowsPerChunk(columns: 1)
            var start = 0
            while start < titles.count {
                let slice = titles[start..<min(start + chunk, titles.count)]
                let ph = slice.map { _ in "?" }.joined(separator: ",")
                let rows = try TrackRecord.fetchAll(
                    db, sql: "SELECT * FROM tracks WHERE LOWER(title) IN (\(ph))",
                    arguments: StatementArguments(Array(slice) as [DatabaseValueConvertible])
                )
                for r in rows { byTitle[r.title.lowercased(), default: []].append(r) }
                start += chunk
            }
            return saved.map { s in
                let candidates = byTitle[s.title.lowercased()] ?? []
                let savedArtist = s.artist?.lowercased()
                // Mirror the old WHERE: match when saved artist is nil, the
                // library artist is nil, or both match (case-insensitive).
                return candidates.first { c in
                    savedArtist == nil || c.artist == nil || c.artist?.lowercased() == savedArtist
                }
            }
        }
    }

}
