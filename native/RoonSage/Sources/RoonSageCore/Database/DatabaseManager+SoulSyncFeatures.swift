import AudioAnalysis
import Foundation
import GRDB

extension DatabaseManager {

    // MARK: - Taste Exclusions ("Don't learn my taste from this")

    public struct TasteExclusionRecord: Sendable, Codable {
        public var id: String
        public var kind: String      // track | artist | schedule
        public var value: String
        public var label: String
        public var createdAt: String

        enum CodingKeys: String, CodingKey {
            case id, kind, value, label
            case createdAt = "created_at"
        }
    }

    public func listTasteExclusions() async -> [TasteExclusionRecord] {
        (try? await pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, kind, value, label, created_at FROM taste_exclusions ORDER BY created_at DESC
                """).map { r in
                TasteExclusionRecord(
                    id: r["id"], kind: r["kind"], value: r["value"],
                    label: r["label"], createdAt: r["created_at"]
                )
            }
        }) ?? []
    }

    @discardableResult
    public func addTasteExclusion(kind: String, value: String, label: String) async throws -> TasteExclusionRecord {
        let normKind = kind.lowercased()
        let normValue: String
        switch normKind {
        case "artist": normValue = TrackIdentity.normalisedPrimaryArtist(value)
        case "track": normValue = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        default: normValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let now = Self.isoFormatter.string(from: Date())
        let id = "\(normKind)::\(normValue)"
        let rec = TasteExclusionRecord(id: id, kind: normKind, value: normValue, label: label.isEmpty ? value : label, createdAt: now)
        try await pool.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO taste_exclusions (id, kind, value, label, created_at)
                VALUES (?, ?, ?, ?, ?)
                """, arguments: [rec.id, rec.kind, rec.value, rec.label, rec.createdAt])
        }
        return rec
    }

    public func deleteTasteExclusion(id: String) async throws {
        try await pool.write { db in
            try db.execute(sql: "DELETE FROM taste_exclusions WHERE id = ?", arguments: [id])
        }
    }

    public func excludedTasteSets() async -> (tracks: Set<String>, artists: Set<String>, schedules: Set<String>) {
        let rows = await listTasteExclusions()
        var tracks: Set<String> = []
        var artists: Set<String> = []
        var schedules: Set<String> = []
        for r in rows {
            switch r.kind {
            case "track": tracks.insert(r.value)
            case "artist": artists.insert(r.value)
            case "schedule": schedules.insert(r.value)
            default: break
            }
        }
        return (tracks, artists, schedules)
    }

    // MARK: - Imported Streaming History (Spotify / YouTube Music)

    public struct ImportedListenRow: Sendable {
        public var title: String
        public var artist: String
        public var album: String?
        public var playedAt: String
        public init(title: String, artist: String, album: String? = nil, playedAt: String) {
            self.title = title; self.artist = artist; self.album = album; self.playedAt = playedAt
        }
    }

    public func listImportedListenSources() async -> [[String: Any]] {
        (try? await pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT source, COUNT(*) AS cnt, MIN(played_at) AS first_at, MAX(played_at) AS last_at,
                       MAX(CASE WHEN include_in_stats THEN 1 ELSE 0 END) AS include_in_stats
                FROM imported_listens GROUP BY source ORDER BY source
                """).map { r in
                [
                    "source": r["source"] as String? ?? "",
                    "count": r["cnt"] as Int? ?? 0,
                    "first_at": r["first_at"] as String? ?? "",
                    "last_at": r["last_at"] as String? ?? "",
                    "include_in_stats": (r["include_in_stats"] as Int? ?? 1) == 1,
                ] as [String: Any]
            }
        }) ?? []
    }

    public func importListens(source: String, includeInStats: Bool, plays: [ImportedListenRow]) async throws -> Int {
        guard !plays.isEmpty else { return 0 }
        return try await pool.write { db in
            var existing: Set<String> = []
            for r in try Row.fetchAll(db, sql: "SELECT played_at, LOWER(artist) AS a, LOWER(title) AS t FROM imported_listens WHERE source = ?", arguments: [source]) {
                existing.insert("\(r["played_at"] as String? ?? "")|\(r["a"] as String? ?? "")|\(r["t"] as String? ?? "")")
            }
            for r in try Row.fetchAll(db, sql: "SELECT SUBSTR(played_at, 1, 16) AS p, LOWER(artist) AS a, LOWER(title) AS t FROM listening_history") {
                existing.insert("\(r["p"] as String? ?? "")|\(r["a"] as String? ?? "")|\(r["t"] as String? ?? "")")
            }
            var inserted = 0
            let stmt = try db.makeStatement(sql: """
                INSERT INTO imported_listens (source, title, artist, album, played_at, include_in_stats)
                VALUES (?, ?, ?, ?, ?, ?)
                """)
            for p in plays {
                let title = p.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let artist = p.artist.trimmingCharacters(in: .whitespacesAndNewlines)
                let at = p.playedAt.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty, !artist.isEmpty, !at.isEmpty else { continue }
                let kFull = "\(at)|\(artist.lowercased())|\(title.lowercased())"
                let kMin = "\(at.prefix(16))|\(artist.lowercased())|\(title.lowercased())"
                if existing.contains(kFull) || existing.contains(kMin) { continue }
                existing.insert(kFull)
                existing.insert(kMin)
                try stmt.execute(arguments: [source, title, artist, p.album, at, includeInStats])
                inserted += 1
            }
            return inserted
        }
    }

    public func deleteImportedListens(source: String) async throws -> Int {
        try await pool.write { db in
            try db.execute(sql: "DELETE FROM imported_listens WHERE source = ?", arguments: [source])
            return db.changesCount
        }
    }

    // MARK: - Per-Track Lyric Offsets

    public func lyricOffsetMs(trackKey: String) async -> Int {
        let key = TrackKey.internalID(trackKey)
        return (try? await pool.read { db in
            try Int.fetchOne(db, sql: "SELECT offset_ms FROM track_lyric_offsets WHERE track_key = ?", arguments: [key])
        }) ?? 0
    }

    public func saveLyricOffsetMs(trackKey: String, offsetMs: Int) async throws {
        let key = TrackKey.internalID(trackKey)
        let clamped = max(-15000, min(15000, offsetMs))
        let now = Self.isoFormatter.string(from: Date())
        try await pool.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO track_lyric_offsets (track_key, offset_ms, updated_at)
                VALUES (?, ?, ?)
                """, arguments: [key, clamped, now])
        }
    }

    // MARK: - Web Smart Playlists

    public func listWebSmartPlaylists() async -> [[String: Any]] {
        (try? await pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, name, rules_json, created_at, updated_at FROM smart_playlists_web ORDER BY updated_at DESC
                """).map { r in
                let rawRules = r["rules_json"] as String? ?? "{}"
                let rulesObj = (try? JSONSerialization.jsonObject(with: Data(rawRules.utf8))) ?? [String: Any]()
                return [
                    "id": r["id"] as String? ?? "",
                    "name": r["name"] as String? ?? "",
                    "rules": rulesObj,
                    "created_at": r["created_at"] as String? ?? "",
                    "updated_at": r["updated_at"] as String? ?? "",
                ] as [String: Any]
            }
        }) ?? []
    }

    public func saveWebSmartPlaylist(id: String?, name: String, rulesJSON: String) async throws -> [String: Any] {
        let now = Self.isoFormatter.string(from: Date())
        let finalID = (id?.isEmpty == false) ? id! : UUID().uuidString
        try await pool.write { db in
            let created = try String.fetchOne(db, sql: "SELECT created_at FROM smart_playlists_web WHERE id = ?", arguments: [finalID]) ?? now
            try db.execute(sql: """
                INSERT OR REPLACE INTO smart_playlists_web (id, name, rules_json, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?)
                """, arguments: [finalID, name, rulesJSON, created, now])
        }
        let rulesObj = (try? JSONSerialization.jsonObject(with: Data(rulesJSON.utf8))) ?? [String: Any]()
        return ["id": finalID, "name": name, "rules": rulesObj, "updated_at": now]
    }

    public func deleteWebSmartPlaylist(id: String) async throws {
        try await pool.write { db in
            try db.execute(sql: "DELETE FROM smart_playlists_web WHERE id = ?", arguments: [id])
        }
    }

    public func previewWebSmartPlaylist(_ rules: [String: Any]) async -> (total: Int, tracks: [UnifiedTrackMeta]) {
        let all = await unifiedTrackRows()
        let genresFilter = ((rules["genres"] as? [String]) ?? []).map { $0.lowercased().trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let yearMin = (rules["year_min"] as? NSNumber)?.intValue
        let yearMax = (rules["year_max"] as? NSNumber)?.intValue
        let bpmMin = (rules["bpm_min"] as? NSNumber)?.doubleValue
        let bpmMax = (rules["bpm_max"] as? NSNumber)?.doubleValue
        let camelot = (rules["camelot"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        let unplayedDays = (rules["unplayed_days"] as? NSNumber)?.intValue ?? 0
        let excludeLive = (rules["exclude_live"] as? Bool) ?? true
        let limit = min(100, max(5, (rules["limit"] as? NSNumber)?.intValue ?? 40))
        let seedKeys = ((rules["seed_keys"] as? [String]) ?? []).map(TrackKey.internalID).filter { !$0.isEmpty }

        let genresByID = genresFilter.isEmpty ? [:] : await trackGenresMap()
        let recentlyPlayed: Set<String>
        if unplayedDays > 0 {
            let cutoff = Date().timeIntervalSince1970 - Double(unplayedDays) * 86_400
            let hist = await combinedListenHistory(since: cutoff, respectExclusions: false)
            recentlyPlayed = Set(hist.map { "\(TrackIdentity.normalisedPrimaryArtist($0.artist))|\(TrackIdentity.normalise($0.title))" })
        } else {
            recentlyPlayed = []
        }

        var filtered = all.filter { t in
            if excludeLive && t.isLive { return false }
            if let yMin = yearMin, yMin > 0, (t.year ?? 0) < yMin { return false }
            if let yMax = yearMax, yMax > 0, (t.year == nil || (t.year ?? 9999) > yMax) { return false }
            if let bMin = bpmMin, bMin > 0, (t.bpm ?? 0) < bMin { return false }
            if let bMax = bpmMax, bMax > 0, (t.bpm == nil || (t.bpm ?? 999) > bMax) { return false }
            if !camelot.isEmpty && (t.camelot ?? "").uppercased() != camelot { return false }
            if !genresFilter.isEmpty {
                let g = (genresByID[t.id] ?? []).map { $0.lowercased() }
                if !genresFilter.contains(where: { want in g.contains(where: { $0.contains(want) }) }) { return false }
            }
            if !recentlyPlayed.isEmpty {
                let sk = "\(TrackIdentity.normalisedPrimaryArtist(t.artist))|\(TrackIdentity.normalise(t.title))"
                if recentlyPlayed.contains(sk) { return false }
            }
            return true
        }

        let total = filtered.count
        if !seedKeys.isEmpty, let matrix = await embeddingsMatrix() {
            let bonuses = SoundAffinity.bonuses(near: seedKeys, matrix: matrix, allowed: Set(filtered.map(\.id)))
            filtered.sort { (bonuses[$0.id] ?? -1) > (bonuses[$1.id] ?? -1) }
        } else {
            filtered.sort { ($0.popularity ?? 0) > ($1.popularity ?? 0) }
        }
        return (total, Array(VarietyEngine.distinctSongs(filtered).prefix(limit)))
    }

    // MARK: - Artist Personal Profile ("Jij & deze artiest")

    public func artistPersonalProfile(name rawName: String) async -> [String: Any] {
        let wanted = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let normWanted = TrackIdentity.normalisedPrimaryArtist(wanted)
        let act = TrackIdentity.actName(wanted), actKey = TrackIdentity.normalise(act)
        let allPlays = await readAllPlayRecords(includeExcludedStats: true)

        var countsByArtist: [String: Int] = [:]
        var artistPlays: [(ts: String, title: String, album: String?)] = []
        for p in allPlays {
            let na = TrackIdentity.normalisedPrimaryArtist(p.artist)
            countsByArtist[na, default: 0] += 1
            if na == normWanted {
                artistPlays.append((p.playedAt, p.title, p.album))
            }
        }
        let sortedRanks = countsByArtist.sorted { $0.value > $1.value }
        let rank = sortedRanks.firstIndex(where: { $0.key == normWanted }).map { $0 + 1 }
        let totalPlays = artistPlays.count
        let firstPlayed = artistPlays.map(\.ts).min()
        let lastPlayed = artistPlays.map(\.ts).max()

        // 12-month buckets (YYYY-MM)
        let cal = Calendar(identifier: .gregorian)
        let now = Date()
        let monthFmt = DateFormatter()
        monthFmt.calendar = cal
        monthFmt.dateFormat = "yyyy-MM"
        var months: [(key: String, count: Int)] = (0..<12).reversed().compactMap { back in
            guard let d = cal.date(byAdding: .month, value: -back, to: now) else { return nil }
            return (monthFmt.string(from: d), 0)
        }
        var monthIdx: [String: Int] = [:]
        for (i, m) in months.enumerated() { monthIdx[m.key] = i }
        var trackCounts: [String: (title: String, album: String?, count: Int)] = [:]
        for p in artistPlays {
            let mk = String(p.ts.prefix(7))
            if let idx = monthIdx[mk] { months[idx].count += 1 }
            let tk = TrackIdentity.normalise(p.title)
            var entry = trackCounts[tk] ?? (p.title, p.album, 0)
            entry.count += 1
            trackCounts[tk] = entry
        }

        let topTrackItems = Array(trackCounts.values.sorted { $0.count > $1.count }.prefix(5))
        let dbInfo: ([String: Any], [[String: Any]], [[String: Any]], [[String: Any]], Bool) = (try? await pool.read { db in
            // Enrichment
            var enr: [String: Any] = [:]
            if let er = try Row.fetchOne(db, sql: """
                SELECT * FROM artist_enrichment WHERE artist_key = ? OR LOWER(artist_name) = LOWER(?) LIMIT 1
                """, arguments: [actKey, wanted]) {
                enr["country"] = er["country"] as String? ?? NSNull()
                enr["area"] = er["area"] as String? ?? NSNull()
                enr["begin_year"] = er["begin_year"] as Int? ?? NSNull()
                enr["end_year"] = er["end_year"] as Int? ?? NSNull()
                enr["deezer_fans"] = er["deezer_fans"] as Int? ?? NSNull()
                enr["lastfm_listeners"] = er["lastfm_listeners"] as Int? ?? NSNull()
                enr["bio"] = (er["audiodb_bio_nl"] as String?) ?? (er["audiodb_bio_en"] as String?) ?? (er["lastfm_bio"] as String?) ?? NSNull()
                if let mJson = er["members_json"] as String?, let arr = try? JSONSerialization.jsonObject(with: Data(mJson.utf8)) { enr["members"] = arr }
                if let sJson = er["deezer_similar_json"] as String? ?? er["similar_json"] as String?,
                   let arr = try? JSONSerialization.jsonObject(with: Data(sJson.utf8)) { enr["similar"] = arr }
            }
            // Owned albums
            let albums = try Row.fetchAll(db, sql: """
                SELECT album, MAX(year) AS yr, MAX(album_key) AS ak, COUNT(*) AS tc
                FROM tracks WHERE LOWER(artist) = LOWER(?) AND album IS NOT NULL AND album <> ''
                GROUP BY album ORDER BY yr DESC, album ASC LIMIT 24
                """, arguments: [wanted]).map { r in
                [
                    "album": r["album"] as String? ?? "",
                    "year": r["yr"] as Int? ?? NSNull(),
                    "album_key": r["ak"] as String? ?? NSNull(),
                    "track_count": r["tc"] as Int? ?? 0,
                ] as [String: Any]
            }
            // Missing albums from discovery
            let missing = try Row.fetchAll(db, sql: """
                SELECT id, album, year, image_url FROM recommendation_items
                WHERE LOWER(artist) = LOWER(?) AND kind = 'album' AND album IS NOT NULL
                ORDER BY id DESC LIMIT 12
                """, arguments: [wanted]).map { r in
                [
                    "id": r["id"] as Int? ?? 0,
                    "album": r["album"] as String? ?? "",
                    "year": r["year"] as Int? ?? NSNull(),
                    "image_url": r["image_url"] as String? ?? NSNull(),
                ] as [String: Any]
            }
            // Top tracks matched to library ids
            let topTracks = try topTrackItems.map { item -> [String: Any] in
                let tr = try Row.fetchOne(db, sql: """
                    SELECT id, album_key, album FROM tracks WHERE LOWER(artist) = LOWER(?) AND LOWER(title) = LOWER(?)
                    ORDER BY id LIKE 'plex::%' DESC LIMIT 1
                    """, arguments: [wanted, item.title])
                return [
                    "title": item.title,
                    "album": (tr?["album"] as String?) ?? item.album ?? "",
                    "rating_key": tr?["id"] as String? ?? NSNull(),
                    "album_key": tr?["album_key"] as String? ?? NSNull(),
                    "plays": item.count,
                ]
            }
            let excluded = (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM taste_exclusions WHERE kind = 'artist' AND value = ?", arguments: [normWanted]) ?? 0) > 0
            return (enr, albums, missing, topTracks, excluded)
        }) ?? ([:], [], [], [], false)

        var enr = dbInfo.0
        if enr["bio"] == nil || enr["bio"] is NSNull {
            for wikiKind in ["nl", "en"] {
                if case let .fresh(editorial) = await cachedEnrichmentEditorial(
                    entityType: "dj_artist",
                    entityKey: act.lowercased(),
                    kind: wikiKind,
                    maxAgeDays: 0
                ), let body = editorial?.body, body.count > 20 {
                    enr["bio"] = body
                    break
                }
            }
        }
        let artistThemes = await artistLyricThemes(artist: wanted, limit: 6)
        let crossLinks = await artistCrossConnections(artist: wanted, limit: 3)
        let artKey = (dbInfo.1.first?["album_key"] as? String) ?? ""
        return [
            "name": wanted,
            "art_key": artKey.isEmpty ? NSNull() : artKey,
            "total_plays": totalPlays,
            "rank": rank ?? NSNull(),
            "total_artists": countsByArtist.count,
            "first_played": firstPlayed ?? NSNull(),
            "last_played": lastPlayed ?? NSNull(),
            "months": months.map { ["month": $0.key, "plays": $0.count] as [String: Any] },
            "top_tracks": dbInfo.3,
            "albums": dbInfo.1,
            "missing_albums": dbInfo.2,
            "enrichment": enr,
            "taste_excluded": dbInfo.4,
            "lyric_themes": artistThemes.themes.map { ["theme": $0.theme, "count": $0.count] as [String: Any] },
            "lyric_mood": artistThemes.dominantMood ?? NSNull(),
            "cross_connections": crossLinks.map { ["kind": $0.kind, "name": $0.name, "artists": $0.artists] as [String: Any] },
        ]
    }

    // MARK: - Year in Review ("Jouw Jaar")

    private struct RawPlayRow: Sendable {
        var title: String
        var artist: String
        var album: String?
        /// The listener's own time, not the stored UTC.
        var playedAt: String
    }

    private static let localPlayedAt = "COALESCE(strftime('%Y-%m-%dT%H:%M:%S', played_at, 'localtime'), played_at) AS played_at"

    private func readAllPlayRecords(includeExcludedStats: Bool) async -> [RawPlayRow] {
        (try? await pool.read { db in
            var out: [RawPlayRow] = []
            for r in try Row.fetchAll(db, sql: "SELECT title, artist, album, \(Self.localPlayedAt) FROM listening_history") {
                out.append(RawPlayRow(
                    title: r["title"] as String? ?? "",
                    artist: r["artist"] as String? ?? "",
                    album: r["album"] as String?,
                    playedAt: r["played_at"] as String? ?? ""
                ))
            }
            let impSQL = includeExcludedStats
                ? "SELECT title, artist, album, \(Self.localPlayedAt) FROM imported_listens WHERE include_in_stats = 1"
                : "SELECT title, artist, album, \(Self.localPlayedAt) FROM imported_listens"
            for r in try Row.fetchAll(db, sql: impSQL) {
                out.append(RawPlayRow(
                    title: r["title"] as String? ?? "",
                    artist: r["artist"] as String? ?? "",
                    album: r["album"] as String?,
                    playedAt: r["played_at"] as String? ?? ""
                ))
            }
            return out
        }) ?? []
    }

    public func yearInReviewWeb(year: Int) async -> [String: Any] {
        let all = await readAllPlayRecords(includeExcludedStats: true)
        let yearsSet = Set(all.compactMap { Int($0.playedAt.prefix(4)) }).sorted(by: >)
        let yPrefix = "\(year)-"
        let plays = all.filter { $0.playedAt.hasPrefix(yPrefix) }

        var byDay: [String: Int] = [:]
        var byHour = [Int](repeating: 0, count: 24)
        var artistCounts: [String: (name: String, count: Int)] = [:]
        var trackCounts: [String: (title: String, artist: String, album: String?, count: Int)] = [:]
        for p in plays {
            let day = String(p.playedAt.prefix(10))
            if day.count == 10 { byDay[day, default: 0] += 1 }
            if p.playedAt.count >= 13, let h = Int(p.playedAt.dropFirst(11).prefix(2)), (0..<24).contains(h) {
                byHour[h] += 1
            }
            let ak = TrackIdentity.normalisedPrimaryArtist(p.artist)
            if !ak.isEmpty {
                var a = artistCounts[ak] ?? (p.artist, 0)
                a.count += 1
                artistCounts[ak] = a
            }
            let tk = "\(ak)|\(TrackIdentity.normalise(p.title))"
            var tr = trackCounts[tk] ?? (p.title, p.artist, p.album, 0)
            tr.count += 1
            trackCounts[tk] = tr
        }

        // Longest daily streak
        let isoDay = DateFormatter()
        isoDay.calendar = Calendar(identifier: .gregorian)
        isoDay.dateFormat = "yyyy-MM-dd"
        let sortedDays = byDay.keys.sorted()
        var longestStreak = 0
        var curStreak = 0
        var prevDate: Date?
        for ds in sortedDays {
            guard let d = isoDay.date(from: ds) else { continue }
            if let prev = prevDate, let diff = isoDay.calendar.dateComponents([.day], from: prev, to: d).day, diff == 1 {
                curStreak += 1
            } else {
                curStreak = 1
            }
            if curStreak > longestStreak { longestStreak = curStreak }
            prevDate = d
        }
        let biggestDay = byDay.max(by: { $0.value < $1.value }).map { ["date": $0.key, "count": $0.value] as [String: Any] }
        let peakHour = byHour.enumerated().max(by: { $0.element < $1.element })?.offset ?? 20

        let topArtistsRaw = artistCounts.values.sorted { $0.count > $1.count }.prefix(10)
        let topTracksRaw = trackCounts.values.sorted { $0.count > $1.count }.prefix(10)

        let enriched: ([[String: Any]], [[String: Any]], [[String: Any]]) = (try? await pool.read { db in
            let artistsOut = try topArtistsRaw.map { item -> [String: Any] in
                let ak = try String.fetchOne(db, sql: """
                    SELECT album_key FROM tracks WHERE LOWER(artist) = LOWER(?) AND album_key IS NOT NULL AND album_key <> '' LIMIT 1
                    """, arguments: [item.name])
                return ["artist": item.name, "plays": item.count, "album_key": ak ?? NSNull()]
            }
            let tracksOut = try topTracksRaw.map { item -> [String: Any] in
                let r = try Row.fetchOne(db, sql: """
                    SELECT id, album_key, album FROM tracks WHERE LOWER(artist) = LOWER(?) AND LOWER(title) = LOWER(?)
                    ORDER BY id LIKE 'plex::%' DESC LIMIT 1
                    """, arguments: [item.artist, item.title])
                return [
                    "title": item.title,
                    "artist": item.artist,
                    "album": (r?["album"] as String?) ?? item.album ?? "",
                    "plays": item.count,
                    "rating_key": r?["id"] as String? ?? NSNull(),
                    "album_key": r?["album_key"] as String? ?? NSNull(),
                ]
            }
            let genreRows = try Row.fetchAll(db, sql: """
                SELECT g.genre AS label, COUNT(*) AS cnt
                FROM listening_history lh
                JOIN tracks t ON LOWER(t.title) = LOWER(lh.title) AND LOWER(t.artist) = LOWER(lh.artist)
                JOIN track_genres g ON g.track_id = t.id
                WHERE strftime('%Y', lh.played_at, 'localtime') = ?
                GROUP BY g.genre ORDER BY cnt DESC LIMIT 8
                """, arguments: [String(year)])
            let genresOut = genreRows.map { ["genre": $0["label"] as String? ?? "", "plays": $0["cnt"] as Int? ?? 0] as [String: Any] }
            return (artistsOut, tracksOut, genresOut)
        }) ?? ([], [], [])

        return [
            "year": year,
            "available_years": yearsSet.isEmpty ? [year] : yearsSet,
            "total_plays": plays.count,
            "estimated_minutes": Int((Double(plays.count) * 3.6).rounded()),
            "distinct_artists": artistCounts.count,
            "distinct_tracks": trackCounts.count,
            "longest_streak": longestStreak,
            "biggest_day": biggestDay ?? NSNull(),
            "peak_hour": peakHour,
            "daily": sortedDays.map { ["date": $0, "count": byDay[$0] ?? 0] as [String: Any] },
            "top_artists": enriched.0,
            "top_tracks": enriched.1,
            "top_genres": enriched.2,
        ]
    }

    // MARK: - Library Health Inbox

    /// Only the tracks a mix can use count: rows of another source that the library mode ignores would show
    /// problems nobody can fix (a healthy Plex library of 76k tracks showed 16k "unanalysed" Roon and local rows).
    public func libraryHealthInbox() async -> [String: Any] {
        let roonOnly = LibraryMode.explicit == .roonOnly
        return (try? await pool.read { db in
            let cond = try Self.playableCondition(db, roonOnly: roonOnly, alias: "tracks")
            let scope = cond.map { " AND " + $0 } ?? ""
            let only = cond.map { " WHERE " + $0 } ?? ""
            let totalTracks = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tracks\(only)") ?? 0
            let missingYear = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tracks WHERE (year IS NULL OR year < 1900)\(scope)") ?? 0
            let missingYearSamples = try Row.fetchAll(db, sql: "SELECT id, title, artist, album FROM tracks WHERE (year IS NULL OR year < 1900)\(scope) LIMIT 10").map { r in
                ["title": r["title"] as String? ?? "", "artist": r["artist"] as String? ?? "", "album": r["album"] as String? ?? ""] as [String: Any]
            }
            let unanalysed = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM tracks
                WHERE NOT EXISTS (SELECT 1 FROM track_audio_features f INDEXED BY idx_taf_embedded
                                  WHERE f.match_key = tracks.match_key AND f.embedding IS NOT NULL)\(scope)
                """) ?? 0
            let unlinkedPlex = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM tracks WHERE id LIKE 'plex::%' AND (match_key IS NULL OR match_key = '')
                """) ?? 0
            // A song on two albums (a compilation) is not a duplicate: the same song twice on ONE album is.
            let dupCount = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM (SELECT match_key FROM tracks WHERE match_key IS NOT NULL AND match_key <> ''\(scope)
                GROUP BY match_key, COALESCE(album_key, '') HAVING COUNT(*) > 1)
                """) ?? 0
            let dupSamples = try Row.fetchAll(db, sql: """
                SELECT MAX(title) AS title, MAX(artist) AS artist, COUNT(*) AS cnt FROM tracks
                WHERE match_key IS NOT NULL AND match_key <> ''\(scope)
                GROUP BY match_key, COALESCE(album_key, '') HAVING COUNT(*) > 1 ORDER BY cnt DESC LIMIT 10
                """).map { r in
                ["title": r["title"] as String? ?? "", "artist": r["artist"] as String? ?? "", "count": r["cnt"] as Int? ?? 2] as [String: Any]
            }

            let denom = Double(max(1, totalTracks))
            let penalty = (Double(unanalysed) / denom) * 45.0
                + (Double(missingYear) / denom) * 20.0
                + (Double(unlinkedPlex) / denom) * 25.0
                + min(10.0, Double(dupCount) / 100.0)
            let score = max(0, min(100, Int((100.0 - penalty).rounded())))

            var findings: [[String: Any]] = []
            if unanalysed > 0 {
                findings.append([
                    "id": "unanalysed", "severity": unanalysed > 500 ? "warning" : "info",
                    "count": unanalysed, "fix_action": "feature-sync", "safe": true,
                    "samples": [] as [[String: Any]],
                ])
            }
            if missingYear > 0 {
                findings.append([
                    "id": "missing_year", "severity": "info",
                    "count": missingYear, "fix_action": "original-years", "safe": true,
                    "samples": missingYearSamples,
                ])
            }
            if unlinkedPlex > 0 {
                findings.append([
                    "id": "unlinked_plex", "severity": "warning",
                    "count": unlinkedPlex, "fix_action": "feature-sync", "safe": true,
                    "samples": [] as [[String: Any]],
                ])
            }
            if dupCount > 0 {
                findings.append([
                    "id": "duplicates", "severity": "review",
                    "count": dupCount, "fix_action": NSNull(), "safe": false,
                    "samples": dupSamples,
                ])
            }
            return [
                "score": score,
                "total_tracks": totalTracks,
                "findings": findings,
            ] as [String: Any]
        }) ?? ["score": 100, "total_tracks": 0, "findings": [] as [[String: Any]]]
    }

    // MARK: - Listening Room "Stats for Nerds"

    public func trackNerdsDetail(id rawID: String) async -> [String: Any]? {
        let tid = TrackKey.internalID(rawID)
        return try? await pool.read { db in
            guard let t = try Row.fetchOne(db, sql: "SELECT * FROM tracks WHERE id = ? LIMIT 1", arguments: [tid]) else { return nil }
            let mk = t["match_key"] as String? ?? ""
            let f = mk.isEmpty ? nil : try Row.fetchOne(db, sql: "SELECT * FROM track_audio_features WHERE match_key = ? LIMIT 1", arguments: [mk])
            let endRow = mk.isEmpty ? nil : try Row.fetchOne(db, sql: "SELECT kind, wind_down FROM track_ending WHERE match_key = ? LIMIT 1", arguments: [mk])
            let genres = try String.fetchAll(db, sql: "SELECT genre FROM track_genres WHERE track_id = ? LIMIT 6", arguments: [tid])
            let title = t["title"] as String? ?? ""
            let artist = t["artist"] as String? ?? ""
            let plays = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM listening_history WHERE LOWER(artist) = LOWER(?) AND LOWER(title) = LOWER(?)", arguments: [artist, title]) ?? 0
            let filePath = t["file_path"] as String? ?? ""
            let ext = URL(fileURLWithPath: filePath).pathExtension.uppercased()
            let moodsRaw = f?["moods"] as String? ?? ""
            let moodsObj = (try? JSONSerialization.jsonObject(with: Data(moodsRaw.utf8))) as? [String: Double] ?? [:]
            let topMoods = moodsObj.sorted { $0.value > $1.value }.prefix(4).map { ["name": $0.key, "score": ($0.value * 100).rounded() / 100] as [String: Any] }
            let attrsRaw = f?["attributes"] as String? ?? ""
            let attrsObj = (try? JSONSerialization.jsonObject(with: Data(attrsRaw.utf8))) as? [String: Double] ?? [:]
            return [
                "rating_key": tid,
                "title": title,
                "artist": artist,
                "album": t["album"] as String? ?? "",
                "year": t["year"] as Int? ?? NSNull(),
                "format": ext.isEmpty ? NSNull() : ext,
                "duration": f?["duration"] as Double? ?? NSNull(),
                "bpm": f?["bpm"] as Double? ?? NSNull(),
                "bpm_confidence": f?["bpm_confidence"] as Double? ?? NSNull(),
                "camelot": f?["camelot"] as String? ?? NSNull(),
                "key_root": f?["key_root"] as String? ?? NSNull(),
                "key_mode": f?["key_mode"] as String? ?? NSNull(),
                "energy": f?["energy"] as Double? ?? NSNull(),
                "valence": attrsObj["valence"] ?? NSNull(),
                "loudness": f?["loudness"] as Double? ?? NSNull(),
                "label": f?["label"] as String? ?? NSNull(),
                "ending_kind": endRow?["kind"] as String? ?? NSNull(),
                "wind_down": endRow?["wind_down"] as Double? ?? NSNull(),
                "genres": genres,
                "moods": topMoods,
                "plays": plays,
                "has_embedding": (f?["embedding"] as Data?) != nil,
                "tags_model": f?["tags_model"] as String? ?? NSNull(),
            ]
        }
    }
}
