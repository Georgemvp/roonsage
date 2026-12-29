import AudioAnalysis
import Foundation
import GRDB

// MARK: - User-configurable enrichment settings

public struct EnrichmentConfig: Sendable, Equatable {
    public enum Mode: String, Sendable, CaseIterable {
        case off
        case onDemand
        case background
    }

    public var mode: Mode
    public var wikipediaEnabled: Bool
    public var musicBrainzEnabled: Bool
    public var discogsEnabled: Bool
    public var lastfmEnabled: Bool

    public init(mode: Mode = .onDemand, wikipediaEnabled: Bool = true, musicBrainzEnabled: Bool = true,
                discogsEnabled: Bool = false, lastfmEnabled: Bool = false) {
        self.mode = mode
        self.wikipediaEnabled = wikipediaEnabled
        self.musicBrainzEnabled = musicBrainzEnabled
        self.discogsEnabled = discogsEnabled
        self.lastfmEnabled = lastfmEnabled
    }

    public static var hasDiscogsToken: Bool {
        !(KeychainStore.load(key: "discogs_token") ?? "").isEmpty
    }

    public static var hasLastfmApiKey: Bool {
        !(KeychainStore.load(key: "lastfm_api_key") ?? "").isEmpty
    }

    public static func load() -> EnrichmentConfig {
        let d = UserDefaults.standard
        let mode = d.string(forKey: "enrichment_mode").flatMap(Mode.init) ?? .onDemand
        let wiki = d.object(forKey: "enrichment_wikipedia") as? Bool ?? true
        let mb = d.object(forKey: "enrichment_musicbrainz") as? Bool ?? true
        let discogs = d.object(forKey: "enrichment_discogs") as? Bool ?? hasDiscogsToken
        let lastfm = d.object(forKey: "enrichment_lastfm") as? Bool ?? hasLastfmApiKey
        return EnrichmentConfig(mode: mode, wikipediaEnabled: wiki, musicBrainzEnabled: mb,
                                discogsEnabled: discogs, lastfmEnabled: lastfm)
    }

    public static func save(_ config: EnrichmentConfig) {
        let d = UserDefaults.standard
        d.set(config.mode.rawValue, forKey: "enrichment_mode")
        d.set(config.wikipediaEnabled, forKey: "enrichment_wikipedia")
        d.set(config.musicBrainzEnabled, forKey: "enrichment_musicbrainz")
        d.set(config.discogsEnabled, forKey: "enrichment_discogs")
        d.set(config.lastfmEnabled, forKey: "enrichment_lastfm")
    }

    /// Compact signature representing active options so DJHost caches invalidate when toggles change.
    public var cacheTag: String {
        [
            mode.rawValue,
            wikipediaEnabled ? "w" : "-",
            musicBrainzEnabled ? "m" : "-",
            discogsEnabled ? "d" : "-",
            lastfmEnabled ? "l" : "-"
        ].joined(separator: "")
    }
}

// MARK: - Cached enrichment records

public struct ArtistEnrichment: Sendable, Equatable {
    public var artistKey: String
    public var artistName: String
    public var mbid: String?
    public var country: String?
    public var area: String?
    public var artistType: String?
    public var beginYear: Int?
    public var endYear: Int?
    public var disambiguation: String?
    public var members: [String] = []
    public var studioAlbumCount: Int?
    public var lastfmListeners: Int?
    public var lastfmBio: String?
    public var similar: [String] = []
    public var mbFetchedAt: String?
    public var lastfmFetchedAt: String?

    public init(artistKey: String, artistName: String, mbid: String? = nil, country: String? = nil,
                area: String? = nil, artistType: String? = nil, beginYear: Int? = nil, endYear: Int? = nil,
                disambiguation: String? = nil, members: [String] = [], studioAlbumCount: Int? = nil,
                lastfmListeners: Int? = nil, lastfmBio: String? = nil, similar: [String] = [],
                mbFetchedAt: String? = nil, lastfmFetchedAt: String? = nil) {
        self.artistKey = artistKey
        self.artistName = artistName
        self.mbid = mbid
        self.country = country
        self.area = area
        self.artistType = artistType
        self.beginYear = beginYear
        self.endYear = endYear
        self.disambiguation = disambiguation
        self.members = members
        self.studioAlbumCount = studioAlbumCount
        self.lastfmListeners = lastfmListeners
        self.lastfmBio = lastfmBio
        self.similar = similar
        self.mbFetchedAt = mbFetchedAt
        self.lastfmFetchedAt = lastfmFetchedAt
    }
}

public struct AlbumEnrichment: Sendable, Equatable {
    public var albumKey: String
    public var artistName: String
    public var albumTitle: String
    public var firstReleaseDate: String?
    public var studioAlbumNumber: Int?
    public var studioAlbumTotal: Int?
    public var mbReleaseGroupMBID: String?
    public var discogsReleaseID: Int?
    public var discogsLabel: String?
    public var discogsCountry: String?
    public var discogsStyles: [String] = []
    public var discogsCredits: [String] = []
    public var discogsNotes: String?
    public var mbFetchedAt: String?
    public var discogsFetchedAt: String?

    public init(albumKey: String, artistName: String, albumTitle: String, firstReleaseDate: String? = nil,
                studioAlbumNumber: Int? = nil, studioAlbumTotal: Int? = nil, mbReleaseGroupMBID: String? = nil,
                discogsReleaseID: Int? = nil, discogsLabel: String? = nil, discogsCountry: String? = nil,
                discogsStyles: [String] = [], discogsCredits: [String] = [], discogsNotes: String? = nil,
                mbFetchedAt: String? = nil, discogsFetchedAt: String? = nil) {
        self.albumKey = albumKey
        self.artistName = artistName
        self.albumTitle = albumTitle
        self.firstReleaseDate = firstReleaseDate
        self.studioAlbumNumber = studioAlbumNumber
        self.studioAlbumTotal = studioAlbumTotal
        self.mbReleaseGroupMBID = mbReleaseGroupMBID
        self.discogsReleaseID = discogsReleaseID
        self.discogsLabel = discogsLabel
        self.discogsCountry = discogsCountry
        self.discogsStyles = discogsStyles
        self.discogsCredits = discogsCredits
        self.discogsNotes = discogsNotes
        self.mbFetchedAt = mbFetchedAt
        self.discogsFetchedAt = discogsFetchedAt
    }
}

// MARK: - Fact formatting

public struct EnrichedFactBundle: Sendable, Equatable {
    public var artist: ArtistEnrichment?
    public var album: AlbumEnrichment?
    public var similarInLibrary: [String]

    public init(artist: ArtistEnrichment? = nil, album: AlbumEnrichment? = nil, similarInLibrary: [String] = []) {
        self.artist = artist
        self.album = album
        self.similarInLibrary = similarInLibrary
    }

    public func factSentences(dutch nl: Bool) -> [String] {
        var out: [String] = []

        if let a = artist {
            let origin = a.area ?? a.country
            let span: String?
            if let begin = a.beginYear, let end = a.endYear {
                span = nl ? "actief \(begin)–\(end)" : "active \(begin)–\(end)"
            } else if let begin = a.beginYear {
                span = nl ? "sinds \(begin)" : "since \(begin)"
            } else {
                span = nil
            }
            if let origin, let span {
                out.append(nl ? "\(a.artistName) komt uit \(origin) (\(span))." : "\(a.artistName) is from \(origin) (\(span)).")
            } else if let origin {
                out.append(nl ? "\(a.artistName) komt uit \(origin)." : "\(a.artistName) is from \(origin).")
            } else if let span {
                out.append("\(a.artistName) (\(span)).")
            }
        }

        if let alb = album {
            let dateStr = alb.firstReleaseDate.map { Self.formatDate($0, dutch: nl) }
            if let num = alb.studioAlbumNumber, let total = alb.studioAlbumTotal, total >= num {
                if let dateStr {
                    out.append(nl
                        ? "\(alb.albumTitle) was het \(num)e van \(total) studioalbums (verschenen \(dateStr))."
                        : "\(alb.albumTitle) was the \(Self.ordinal(num)) of \(total) studio albums (released \(dateStr)).")
                } else {
                    out.append(nl
                        ? "\(alb.albumTitle) was het \(num)e van \(total) studioalbums."
                        : "\(alb.albumTitle) was the \(Self.ordinal(num)) of \(total) studio albums.")
                }
            } else if let dateStr {
                out.append(nl
                    ? "\(alb.albumTitle) verscheen voor het eerst \(dateStr)."
                    : "\(alb.albumTitle) was first released \(dateStr).")
            }

            if alb.discogsLabel != nil || !alb.discogsStyles.isEmpty {
                var parts: [String] = []
                if let label = alb.discogsLabel, !label.isEmpty {
                    let countrySuffix = alb.discogsCountry.map { " (\($0))" } ?? ""
                    parts.append(nl ? "Uitgebracht op \(label)\(countrySuffix)" : "Released on \(label)\(countrySuffix)")
                }
                if !alb.discogsStyles.isEmpty {
                    let joined = alb.discogsStyles.prefix(3).joined(separator: ", ")
                    parts.append(nl ? "stijl: \(joined)" : "style: \(joined)")
                }
                out.append(parts.joined(separator: ", ") + ".")
            }
            if !alb.discogsCredits.isEmpty {
                let joined = alb.discogsCredits.prefix(3).joined(separator: ", ")
                out.append("Credits: \(joined).")
            }
        }

        if let members = artist?.members, !members.isEmpty {
            let label = (artist?.artistType == "Person")
                ? (nl ? "Bekend van" : "Member of")
                : (nl ? "Bandleden" : "Members")
            out.append("\(label): \(members.prefix(4).joined(separator: ", ")).")
        }

        if let listeners = artist?.lastfmListeners, listeners > 0 {
            let count = Self.formatListeners(listeners, dutch: nl)
            var line: String
            if listeners < 50_000 {
                line = nl
                    ? "Een minder bekende parel met \(count) luisteraars op Last.fm"
                    : "A lesser-known gem with \(count) listeners on Last.fm"
            } else {
                line = nl ? "\(count) luisteraars op Last.fm" : "\(count) listeners on Last.fm"
            }
            if !similarInLibrary.isEmpty {
                let joinWord = nl ? " en " : " and "
                let peers = Self.humanList(similarInLibrary, lastJoin: joinWord)
                line += nl ? "; in je bibliotheek verwant aan \(peers)" : "; in your library alongside \(peers)"
            }
            out.append(line + ".")
        } else if !similarInLibrary.isEmpty {
            let joinWord = nl ? " en " : " and "
            let peers = Self.humanList(similarInLibrary, lastJoin: joinWord)
            out.append(nl ? "In je bibliotheek verwant aan \(peers)." : "In your library alongside \(peers).")
        }

        return out
    }

    public func backgroundNotes(includeBio: Bool) -> [String] {
        var out = factSentences(dutch: false)
        if includeBio {
            if let notes = album?.discogsNotes, !notes.isEmpty {
                out.append("Release notes: \(notes)")
            }
            if let bio = artist?.lastfmBio, !bio.isEmpty {
                out.append("Last.fm bio: \(bio)")
            }
        }
        return out
    }

    private static func formatListeners(_ n: Int, dutch nl: Bool) -> String {
        if n >= 1_000_000 {
            let m = Double(n) / 1_000_000.0
            let formatted = String(format: "%.1f", m)
            let num = nl ? formatted.replacingOccurrences(of: ".", with: ",") : formatted
            return nl ? "\(num) mln" : "\(num)M"
        }
        if n >= 1_000 {
            let k = n / 1_000
            return nl ? "\(k).000" : "\(k)k"
        }
        return String(n)
    }

    private static func formatDate(_ raw: String, dutch nl: Bool) -> String {
        let parts = raw.split(separator: "-").compactMap { Int($0) }
        guard let year = parts.first else { return raw }
        if parts.count == 3 {
            let nlMonths = ["januari", "februari", "maart", "april", "mei", "juni",
                            "juli", "augustus", "september", "oktober", "november", "december"]
            let enMonths = ["January", "February", "March", "April", "May", "June",
                            "July", "August", "September", "October", "November", "December"]
            let monthIdx = parts[1] - 1
            if (0..<12).contains(monthIdx) {
                let month = nl ? nlMonths[monthIdx] : enMonths[monthIdx]
                return nl ? "op \(parts[2]) \(month) \(year)" : "on \(parts[2]) \(month) \(year)"
            }
        }
        return nl ? "in \(year)" : "in \(year)"
    }

    private static func ordinal(_ n: Int) -> String {
        let rem100 = n % 100
        if (11...13).contains(rem100) { return "\(n)th" }
        switch n % 10 {
        case 1: return "\(n)st"
        case 2: return "\(n)nd"
        case 3: return "\(n)rd"
        default: return "\(n)th"
        }
    }

    private static func humanList(_ items: [String], lastJoin: String) -> String {
        guard let last = items.last else { return "" }
        if items.count == 1 { return last }
        return items.dropLast().joined(separator: ", ") + lastJoin + last
    }
}

// MARK: - Database persistence

extension DatabaseManager {
    private static func encodeStringList(_ list: [String]) -> String? {
        guard !list.isEmpty, let data = try? JSONEncoder().encode(list) else { return nil }
        return String(bytes: data, encoding: .utf8)
    }

    private static func decodeStringList(_ json: String?) -> [String] {
        guard let json, !json.isEmpty,
              let list = try? JSONDecoder().decode([String].self, from: Data(json.utf8)) else { return [] }
        return list
    }

    public func artistEnrichment(artistKey: String) async -> ArtistEnrichment? {
        guard !artistKey.isEmpty else { return nil }
        return try? await pool.read { db in
            guard let r = try Row.fetchOne(db, sql: "SELECT * FROM artist_enrichment WHERE artist_key = ?", arguments: [artistKey]) else {
                return nil
            }
            return ArtistEnrichment(
                artistKey: r["artist_key"],
                artistName: r["artist_name"],
                mbid: r["mbid"],
                country: r["country"],
                area: r["area"],
                artistType: r["artist_type"],
                beginYear: r["begin_year"],
                endYear: r["end_year"],
                disambiguation: r["disambiguation"],
                members: Self.decodeStringList(r["members_json"]),
                studioAlbumCount: r["studio_album_count"],
                lastfmListeners: r["lastfm_listeners"],
                lastfmBio: r["lastfm_bio"],
                similar: Self.decodeStringList(r["similar_json"]),
                mbFetchedAt: r["mb_fetched_at"],
                lastfmFetchedAt: r["lastfm_fetched_at"]
            )
        }
    }

    /// Upserts artist enrichment, preserving columns belonging to whichever source was not refreshed.
    public func upsertArtistEnrichment(_ e: ArtistEnrichment) async {
        guard !e.artistKey.isEmpty else { return }
        let membersJSON = Self.encodeStringList(e.members)
        let similarJSON = Self.encodeStringList(e.similar)
        try? await pool.write { db in
            try db.execute(sql: """
                INSERT INTO artist_enrichment (
                    artist_key, artist_name, mbid, country, area, artist_type,
                    begin_year, end_year, disambiguation, members_json, studio_album_count,
                    lastfm_listeners, lastfm_bio, similar_json, mb_fetched_at, lastfm_fetched_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(artist_key) DO UPDATE SET
                    artist_name = excluded.artist_name,
                    mbid = COALESCE(excluded.mbid, artist_enrichment.mbid),
                    country = COALESCE(excluded.country, artist_enrichment.country),
                    area = COALESCE(excluded.area, artist_enrichment.area),
                    artist_type = COALESCE(excluded.artist_type, artist_enrichment.artist_type),
                    begin_year = COALESCE(excluded.begin_year, artist_enrichment.begin_year),
                    end_year = COALESCE(excluded.end_year, artist_enrichment.end_year),
                    disambiguation = COALESCE(excluded.disambiguation, artist_enrichment.disambiguation),
                    members_json = COALESCE(excluded.members_json, artist_enrichment.members_json),
                    studio_album_count = COALESCE(excluded.studio_album_count, artist_enrichment.studio_album_count),
                    lastfm_listeners = COALESCE(excluded.lastfm_listeners, artist_enrichment.lastfm_listeners),
                    lastfm_bio = COALESCE(excluded.lastfm_bio, artist_enrichment.lastfm_bio),
                    similar_json = COALESCE(excluded.similar_json, artist_enrichment.similar_json),
                    mb_fetched_at = COALESCE(excluded.mb_fetched_at, artist_enrichment.mb_fetched_at),
                    lastfm_fetched_at = COALESCE(excluded.lastfm_fetched_at, artist_enrichment.lastfm_fetched_at)
                """, arguments: [
                    e.artistKey, e.artistName, e.mbid, e.country, e.area, e.artistType,
                    e.beginYear, e.endYear, e.disambiguation, membersJSON, e.studioAlbumCount,
                    e.lastfmListeners, e.lastfmBio, similarJSON, e.mbFetchedAt, e.lastfmFetchedAt
                ])
        }
    }

    public func albumEnrichment(albumKey: String) async -> AlbumEnrichment? {
        guard !albumKey.isEmpty else { return nil }
        return try? await pool.read { db in
            guard let r = try Row.fetchOne(db, sql: "SELECT * FROM album_enrichment WHERE album_key = ?", arguments: [albumKey]) else {
                return nil
            }
            return AlbumEnrichment(
                albumKey: r["album_key"],
                artistName: r["artist_name"],
                albumTitle: r["album_title"],
                firstReleaseDate: r["first_release_date"],
                studioAlbumNumber: r["studio_album_number"],
                studioAlbumTotal: r["studio_album_total"],
                mbReleaseGroupMBID: r["mb_rg_mbid"],
                discogsReleaseID: r["discogs_release_id"],
                discogsLabel: r["discogs_label"],
                discogsCountry: r["discogs_country"],
                discogsStyles: Self.decodeStringList(r["discogs_styles_json"]),
                discogsCredits: Self.decodeStringList(r["discogs_credits_json"]),
                discogsNotes: r["discogs_notes"],
                mbFetchedAt: r["mb_fetched_at"],
                discogsFetchedAt: r["discogs_fetched_at"]
            )
        }
    }

    /// Upserts album enrichment, preserving columns belonging to whichever source was not refreshed.
    public func upsertAlbumEnrichment(_ e: AlbumEnrichment) async {
        guard !e.albumKey.isEmpty else { return }
        let stylesJSON = Self.encodeStringList(e.discogsStyles)
        let creditsJSON = Self.encodeStringList(e.discogsCredits)
        try? await pool.write { db in
            try db.execute(sql: """
                INSERT INTO album_enrichment (
                    album_key, artist_name, album_title, first_release_date,
                    studio_album_number, studio_album_total, mb_rg_mbid,
                    discogs_release_id, discogs_label, discogs_country,
                    discogs_styles_json, discogs_credits_json, discogs_notes,
                    mb_fetched_at, discogs_fetched_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(album_key) DO UPDATE SET
                    artist_name = excluded.artist_name,
                    album_title = excluded.album_title,
                    first_release_date = COALESCE(excluded.first_release_date, album_enrichment.first_release_date),
                    studio_album_number = COALESCE(excluded.studio_album_number, album_enrichment.studio_album_number),
                    studio_album_total = COALESCE(excluded.studio_album_total, album_enrichment.studio_album_total),
                    mb_rg_mbid = COALESCE(excluded.mb_rg_mbid, album_enrichment.mb_rg_mbid),
                    discogs_release_id = COALESCE(excluded.discogs_release_id, album_enrichment.discogs_release_id),
                    discogs_label = COALESCE(excluded.discogs_label, album_enrichment.discogs_label),
                    discogs_country = COALESCE(excluded.discogs_country, album_enrichment.discogs_country),
                    discogs_styles_json = COALESCE(excluded.discogs_styles_json, album_enrichment.discogs_styles_json),
                    discogs_credits_json = COALESCE(excluded.discogs_credits_json, album_enrichment.discogs_credits_json),
                    discogs_notes = COALESCE(excluded.discogs_notes, album_enrichment.discogs_notes),
                    mb_fetched_at = COALESCE(excluded.mb_fetched_at, album_enrichment.mb_fetched_at),
                    discogs_fetched_at = COALESCE(excluded.discogs_fetched_at, album_enrichment.discogs_fetched_at)
                """, arguments: [
                    e.albumKey, e.artistName, e.albumTitle, e.firstReleaseDate,
                    e.studioAlbumNumber, e.studioAlbumTotal, e.mbReleaseGroupMBID,
                    e.discogsReleaseID, e.discogsLabel, e.discogsCountry,
                    stylesJSON, creditsJSON, e.discogsNotes,
                    e.mbFetchedAt, e.discogsFetchedAt
                ])
        }
    }

    public func enrichmentCounts() async -> (artists: Int, albums: Int) {
        (try? await pool.read { db in
            let a = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM artist_enrichment") ?? 0
            let b = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM album_enrichment") ?? 0
            return (a, b)
        }) ?? (0, 0)
    }

    /// Returns up to 3 candidate artist names that exist in the user's library.
    public func matchingArtistsInLibrary(_ names: [String]) async -> [String] {
        let trimmed = names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !trimmed.isEmpty else { return [] }
        return (try? await pool.read { db in
            var found: [String] = []
            for name in trimmed {
                if let hit = try String.fetchOne(db, sql: """
                    SELECT artist FROM tracks WHERE artist = ? COLLATE NOCASE LIMIT 1
                    """, arguments: [name]) {
                    found.append(hit)
                    if found.count >= 3 { break }
                }
            }
            return found
        }) ?? []
    }

    /// Picks the most-played (then largest) artist+album pairs that are missing or stale for any enabled source.
    func topUnenrichedTargets(config: EnrichmentConfig, limit: Int) async -> [(artist: String, album: String)] {
        let cutoff = Self.isoFormatter.string(from: Date().addingTimeInterval(-Double(LibraryEnricher.ttlDays) * 86_400))
        let rows: [(String, String)] = (try? await pool.read { db in
            let fetched = try Row.fetchAll(db, sql: """
                SELECT t.artist, t.album,
                       COUNT(DISTINCT t.match_key) AS track_n,
                       COALESCE(h.plays, 0) AS plays
                FROM tracks t
                LEFT JOIN (
                    SELECT LOWER(artist) AS a, COUNT(*) AS plays FROM listening_history GROUP BY LOWER(artist)
                ) h ON h.a = LOWER(t.artist)
                WHERE t.artist IS NOT NULL AND t.artist != '' AND LOWER(t.artist) != 'various artists'
                  AND t.album IS NOT NULL AND t.album != ''
                GROUP BY t.artist, t.album
                ORDER BY plays DESC, track_n DESC
                LIMIT ?
                """, arguments: [max(limit * 6, 120)])
            return fetched.compactMap { r in
                guard let a = r["artist"] as String?, let b = r["album"] as String? else { return nil }
                return (a, b)
            }
        }) ?? []

        var out: [(artist: String, album: String)] = []
        let wantMB = config.musicBrainzEnabled
        let wantDiscogs = config.discogsEnabled && EnrichmentConfig.hasDiscogsToken
        let wantLastfm = config.lastfmEnabled && EnrichmentConfig.hasLastfmApiKey
        for (artist, album) in rows {
            if OriginalYears.isCollection(album) { continue }
            let primary = TrackIdentity.primaryArtist(artist)
            let cleanAlbum = TrackIdentity.cleanTitle(album).trimmingCharacters(in: .whitespacesAndNewlines)
            let aKey = TrackIdentity.normalise(primary)
            let bKey = "\(aKey)|\(TrackIdentity.normalise(cleanAlbum))"
            let aRow = await artistEnrichment(artistKey: aKey)
            let bRow = await albumEnrichment(albumKey: bKey)
            let needsMB = wantMB && (!LibraryEnricher.isFresh(aRow?.mbFetchedAt, cutoff: cutoff)
                                     || !LibraryEnricher.isFresh(bRow?.mbFetchedAt, cutoff: cutoff))
            let needsLastfm = wantLastfm && !LibraryEnricher.isFresh(aRow?.lastfmFetchedAt, cutoff: cutoff)
            let needsDiscogs = wantDiscogs && !LibraryEnricher.isFresh(bRow?.discogsFetchedAt, cutoff: cutoff)
            if needsMB || needsLastfm || needsDiscogs {
                out.append((artist, album))
                if out.count >= limit { break }
            }
        }
        return out
    }
}

// MARK: - Orchestrator

public enum LibraryEnricher {
    public static let ttlDays = 90

    static func isFresh(_ timestamp: String?, cutoff: String) -> Bool {
        guard let timestamp, !timestamp.isEmpty else { return false }
        return timestamp >= cutoff
    }

    public static func enrich(
        track: UnifiedTrackMeta,
        dutch: Bool,
        database: DatabaseManager,
        config: EnrichmentConfig = .load(),
        interactive: Bool = true
    ) async -> EnrichedFactBundle {
        let primary = TrackIdentity.primaryArtist(track.artist).trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAlbum = TrackIdentity.cleanTitle(track.album).trimmingCharacters(in: .whitespacesAndNewlines)
        let isCollection = OriginalYears.isCollection(track.album)
        let artistKey = TrackIdentity.normalise(primary)
        let albumKey = (!artistKey.isEmpty && !cleanAlbum.isEmpty && !isCollection)
            ? "\(artistKey)|\(TrackIdentity.normalise(cleanAlbum))"
            : ""

        guard !artistKey.isEmpty else { return EnrichedFactBundle() }

        var artistRow = await database.artistEnrichment(artistKey: artistKey)
        var albumRow = albumKey.isEmpty ? nil : await database.albumEnrichment(albumKey: albumKey)

        if config.mode != .off {
            let nowISO = DatabaseManager.isoFormatter.string(from: Date())
            let cutoff = DatabaseManager.isoFormatter.string(from: Date().addingTimeInterval(-Double(ttlDays) * 86_400))

            let needMBArtist = config.musicBrainzEnabled && !isFresh(artistRow?.mbFetchedAt, cutoff: cutoff)
            let needMBAlbum = config.musicBrainzEnabled && !albumKey.isEmpty && !isFresh(albumRow?.mbFetchedAt, cutoff: cutoff)
            let needMB = needMBArtist || needMBAlbum
            let needLastfm = config.lastfmEnabled && EnrichmentConfig.hasLastfmApiKey
                && !isFresh(artistRow?.lastfmFetchedAt, cutoff: cutoff)
            let needDiscogs = config.discogsEnabled && EnrichmentConfig.hasDiscogsToken
                && !albumKey.isEmpty && !isFresh(albumRow?.discogsFetchedAt, cutoff: cutoff)

            if needMB || needLastfm || needDiscogs {
                let lfKey = KeychainStore.load(key: "lastfm_api_key") ?? ""
                let discogsToken = KeychainStore.load(key: "discogs_token") ?? ""

                async let mbTask: (MusicBrainzDiscoveryClient.MBArtistProfile?, [MusicBrainzDiscoveryClient.MBReleaseGroup])? = {
                    guard needMB else { return nil }
                    if interactive, await MusicBrainzDiscoveryClient.shared.isPaused() { return nil }
                    guard let profile = await MusicBrainzDiscoveryClient.shared.artistProfile(name: primary, allowWait: !interactive) else {
                        return nil
                    }
                    let studios = await MusicBrainzDiscoveryClient.shared.studioAlbums(artistMbid: profile.mbid)
                    return (profile, studios)
                }()

                async let lfTask: LastfmClient.LastfmArtistInfo? = {
                    guard needLastfm, !lfKey.isEmpty else { return nil }
                    return await LastfmClient.shared.getArtistDetails(artist: primary, apiKey: lfKey, dutch: dutch)
                }()

                async let dcTask: DiscogsClient.DiscogsAlbumInfo? = {
                    guard needDiscogs, !discogsToken.isEmpty else { return nil }
                    return await DiscogsClient.shared.albumInfo(artist: primary, album: cleanAlbum, token: discogsToken)
                }()

                let mbResult = await mbTask
                let lfResult = await lfTask
                let dcResult = await dcTask

                if let (profile, studios) = mbResult, let profile {
                    let ordered = studios.sorted { ($0.firstReleaseDate ?? "9999") < ($1.firstReleaseDate ?? "9999") }
                    let updatedArtist = ArtistEnrichment(
                        artistKey: artistKey,
                        artistName: primary,
                        mbid: profile.mbid,
                        country: profile.country,
                        area: profile.area,
                        artistType: profile.type,
                        beginYear: profile.beginYear,
                        endYear: profile.endYear,
                        disambiguation: profile.disambiguation,
                        members: profile.members,
                        studioAlbumCount: ordered.isEmpty ? nil : ordered.count,
                        mbFetchedAt: nowISO
                    )
                    await database.upsertArtistEnrichment(updatedArtist)
                    artistRow = await database.artistEnrichment(artistKey: artistKey)

                    if !albumKey.isEmpty {
                        let targetNorm = TrackIdentity.normalise(cleanAlbum)
                        let idx = ordered.firstIndex {
                            TrackIdentity.normalise(TrackIdentity.cleanTitle($0.title)) == targetNorm
                        }
                        let matched = idx.map { ordered[$0] }
                        let updatedAlbum = AlbumEnrichment(
                            albumKey: albumKey,
                            artistName: primary,
                            albumTitle: cleanAlbum,
                            firstReleaseDate: matched?.firstReleaseDate,
                            studioAlbumNumber: idx.map { $0 + 1 },
                            studioAlbumTotal: matched != nil ? ordered.count : nil,
                            mbReleaseGroupMBID: matched?.mbid,
                            mbFetchedAt: nowISO
                        )
                        await database.upsertAlbumEnrichment(updatedAlbum)
                        albumRow = await database.albumEnrichment(albumKey: albumKey)
                    }
                }

                if let lfResult {
                    let updated = ArtistEnrichment(
                        artistKey: artistKey,
                        artistName: primary,
                        lastfmListeners: lfResult.listeners,
                        lastfmBio: lfResult.bio,
                        similar: lfResult.similar,
                        lastfmFetchedAt: nowISO
                    )
                    await database.upsertArtistEnrichment(updated)
                    artistRow = await database.artistEnrichment(artistKey: artistKey)
                }

                if let dcResult, !albumKey.isEmpty {
                    let updated = AlbumEnrichment(
                        albumKey: albumKey,
                        artistName: primary,
                        albumTitle: cleanAlbum,
                        discogsReleaseID: dcResult.releaseID,
                        discogsLabel: dcResult.label,
                        discogsCountry: dcResult.country,
                        discogsStyles: dcResult.styles,
                        discogsCredits: dcResult.credits,
                        discogsNotes: dcResult.notes,
                        discogsFetchedAt: nowISO
                    )
                    await database.upsertAlbumEnrichment(updated)
                    albumRow = await database.albumEnrichment(albumKey: albumKey)
                }
            }
        }

        // Filter output to currently enabled sources so turning a source OFF takes effect immediately.
        if config.mode == .off { return EnrichedFactBundle() }

        var filteredArtist = artistRow
        if !config.musicBrainzEnabled {
            filteredArtist?.mbid = nil
            filteredArtist?.country = nil
            filteredArtist?.area = nil
            filteredArtist?.artistType = nil
            filteredArtist?.beginYear = nil
            filteredArtist?.endYear = nil
            filteredArtist?.disambiguation = nil
            filteredArtist?.members = []
            filteredArtist?.studioAlbumCount = nil
        }
        if !config.lastfmEnabled {
            filteredArtist?.lastfmListeners = nil
            filteredArtist?.lastfmBio = nil
            filteredArtist?.similar = []
        }

        var filteredAlbum = albumRow
        if !config.musicBrainzEnabled {
            filteredAlbum?.firstReleaseDate = nil
            filteredAlbum?.studioAlbumNumber = nil
            filteredAlbum?.studioAlbumTotal = nil
            filteredAlbum?.mbReleaseGroupMBID = nil
        }
        if !config.discogsEnabled {
            filteredAlbum?.discogsReleaseID = nil
            filteredAlbum?.discogsLabel = nil
            filteredAlbum?.discogsCountry = nil
            filteredAlbum?.discogsStyles = []
            filteredAlbum?.discogsCredits = []
            filteredAlbum?.discogsNotes = nil
        }

        let similarInLibrary = config.lastfmEnabled
            ? await database.matchingArtistsInLibrary(filteredArtist?.similar ?? [])
            : []
        return EnrichedFactBundle(artist: filteredArtist, album: filteredAlbum, similarInLibrary: similarInLibrary)
    }

    /// Background enrichment pass prioritized by play count and library size.
    public static func enrichBatch(
        database: DatabaseManager,
        limit: Int = 20,
        config: EnrichmentConfig = .load(),
        force: Bool = false
    ) async -> Int {
        guard force || config.mode == .background else { return 0 }
        let activeConfig = force && config.mode == .off
            ? EnrichmentConfig(mode: .background, wikipediaEnabled: config.wikipediaEnabled,
                               musicBrainzEnabled: config.musicBrainzEnabled,
                               discogsEnabled: config.discogsEnabled, lastfmEnabled: config.lastfmEnabled)
            : config
        let targets = await database.topUnenrichedTargets(config: activeConfig, limit: limit)
        guard !targets.isEmpty else { return 0 }
        var done = 0
        for (artist, album) in targets {
            if Task.isCancelled { break }
            let dummy = UnifiedTrackMeta(id: "", title: "", artist: artist, album: album)
            _ = await enrich(track: dummy, dutch: SmartMixGenerator.playlistLanguage == "dutch",
                             database: database, config: activeConfig, interactive: false)
            done += 1
        }
        return done
    }
}
