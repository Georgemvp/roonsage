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

    public enum Scope: String, Sendable, CaseIterable {
        case all
        case favorites
    }

    public var mode: Mode
    public var scope: Scope
    /// Days before cached entries are re-fetched; `<= 0` means unlimited (never expire).
    public var ttlDays: Int
    public var wikipediaEnabled: Bool
    public var musicBrainzEnabled: Bool
    public var discogsEnabled: Bool
    public var lastfmEnabled: Bool
    /// Optional custom file or directory path for `enrichment.db` (`""` = default `library.db`).
    public var storagePath: String

    public init(mode: Mode = .onDemand, scope: Scope = .all, ttlDays: Int = 0,
                wikipediaEnabled: Bool = true, musicBrainzEnabled: Bool = true,
                discogsEnabled: Bool = false, lastfmEnabled: Bool = false,
                storagePath: String = "") {
        self.mode = mode
        self.scope = scope
        self.ttlDays = max(0, ttlDays)
        self.wikipediaEnabled = wikipediaEnabled
        self.musicBrainzEnabled = musicBrainzEnabled
        self.discogsEnabled = discogsEnabled
        self.lastfmEnabled = lastfmEnabled
        self.storagePath = storagePath.trimmingCharacters(in: .whitespacesAndNewlines)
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
        let scope = d.string(forKey: "enrichment_scope").flatMap(Scope.init) ?? .all
        let ttlDays = d.object(forKey: "enrichment_ttl_days") != nil ? max(0, d.integer(forKey: "enrichment_ttl_days")) : 0
        let wiki = d.object(forKey: "enrichment_wikipedia") as? Bool ?? true
        let mb = d.object(forKey: "enrichment_musicbrainz") as? Bool ?? true
        let discogs = d.object(forKey: "enrichment_discogs") as? Bool ?? hasDiscogsToken
        let lastfm = d.object(forKey: "enrichment_lastfm") as? Bool ?? hasLastfmApiKey
        let storagePath = d.string(forKey: "enrichment_storage_path") ?? ""
        return EnrichmentConfig(mode: mode, scope: scope, ttlDays: ttlDays,
                                wikipediaEnabled: wiki, musicBrainzEnabled: mb,
                                discogsEnabled: discogs, lastfmEnabled: lastfm,
                                storagePath: storagePath)
    }

    public static func save(_ config: EnrichmentConfig) {
        let d = UserDefaults.standard
        d.set(config.mode.rawValue, forKey: "enrichment_mode")
        d.set(config.scope.rawValue, forKey: "enrichment_scope")
        d.set(max(0, config.ttlDays), forKey: "enrichment_ttl_days")
        d.set(config.wikipediaEnabled, forKey: "enrichment_wikipedia")
        d.set(config.musicBrainzEnabled, forKey: "enrichment_musicbrainz")
        d.set(config.discogsEnabled, forKey: "enrichment_discogs")
        d.set(config.lastfmEnabled, forKey: "enrichment_lastfm")
        d.set(config.storagePath.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "enrichment_storage_path")
    }

    /// Compact signature representing active options so DJHost caches invalidate when toggles change.
    public var cacheTag: String {
        [
            mode.rawValue,
            scope.rawValue,
            String(ttlDays),
            wikipediaEnabled ? "w" : "-",
            musicBrainzEnabled ? "m" : "-",
            discogsEnabled ? "d" : "-",
            lastfmEnabled ? "l" : "-",
            String(storagePath.hashValue)
        ].joined(separator: "")
    }
}

// MARK: - Optional custom storage location (`enrichment.db`)

public actor EnrichmentStore {
    public static let shared = EnrichmentStore()

    private var currentPath: String?
    private var currentQueue: DatabaseQueue?

    public nonisolated static func resolveFileURL(rawPath: String) -> URL? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let lower = expanded.lowercased()
        if lower.hasSuffix(".db") || lower.hasSuffix(".sqlite") || lower.hasSuffix(".sqlite3") {
            return URL(fileURLWithPath: expanded)
        }
        return URL(fileURLWithPath: expanded, isDirectory: true).appendingPathComponent("enrichment.db")
    }

    public nonisolated static func fileSizeBytes(for path: String) -> Int64 {
        let fm = FileManager.default
        var total: Int64 = 0
        for candidate in [path, path + "-wal"] {
            if let attrs = try? fm.attributesOfItem(atPath: candidate),
               let size = attrs[.size] as? NSNumber {
                total += size.int64Value
            }
        }
        return total
    }

    public func reset() {
        currentPath = nil
        currentQueue = nil
    }

    public func queue(for rawPath: String) throws -> DatabaseQueue? {
        guard let url = Self.resolveFileURL(rawPath: rawPath) else {
            currentPath = nil
            currentQueue = nil
            return nil
        }
        if currentPath == url.path, let currentQueue {
            return currentQueue
        }
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        var config = Configuration()
        config.busyMode = .timeout(5)
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA journal_mode=WAL")
            try db.execute(sql: "PRAGMA synchronous=NORMAL")
        }
        let q = try DatabaseQueue(path: url.path, configuration: config)
        try Self.ensureSchema(q)
        currentPath = url.path
        currentQueue = q
        return q
    }

    public func validateAndPrepare(rawPath: String) throws -> URL? {
        guard let url = Self.resolveFileURL(rawPath: rawPath) else {
            reset()
            return nil
        }
        _ = try queue(for: rawPath)
        return url
    }

    private static func ensureSchema(_ dbQueue: DatabaseQueue) throws {
        try dbQueue.write { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS artist_enrichment (
                    artist_key TEXT PRIMARY KEY,
                    artist_name TEXT NOT NULL,
                    mbid TEXT,
                    country TEXT,
                    area TEXT,
                    artist_type TEXT,
                    begin_year INTEGER,
                    end_year INTEGER,
                    disambiguation TEXT,
                    members_json TEXT,
                    studio_album_count INTEGER,
                    lastfm_listeners INTEGER,
                    lastfm_bio TEXT,
                    similar_json TEXT,
                    mb_fetched_at TEXT,
                    lastfm_fetched_at TEXT
                );
                CREATE TABLE IF NOT EXISTS album_enrichment (
                    album_key TEXT PRIMARY KEY,
                    artist_name TEXT NOT NULL,
                    album_title TEXT NOT NULL,
                    first_release_date TEXT,
                    studio_album_number INTEGER,
                    studio_album_total INTEGER,
                    mb_rg_mbid TEXT,
                    discogs_release_id INTEGER,
                    discogs_label TEXT,
                    discogs_country TEXT,
                    discogs_styles_json TEXT,
                    discogs_credits_json TEXT,
                    discogs_notes TEXT,
                    mb_fetched_at TEXT,
                    discogs_fetched_at TEXT
                );
                CREATE TABLE IF NOT EXISTS editorial_cache (
                    entity_type TEXT NOT NULL,
                    entity_key TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    body TEXT,
                    source TEXT,
                    fetched_at TEXT NOT NULL,
                    PRIMARY KEY (entity_type, entity_key, kind)
                );
                """)
        }
    }

    /// Copies all enrichment rows (artists, albums, and `dj_%` Wikipedia entries) between stores without deleting source data.
    @discardableResult
    public func migrate(from oldRawPath: String, to newRawPath: String,
                        libraryDB: DatabaseManager) async throws -> (artists: Int, albums: Int, wiki: Int) {
        let oldURL = Self.resolveFileURL(rawPath: oldRawPath)
        let newURL = Self.resolveFileURL(rawPath: newRawPath)
        let srcPath = oldURL?.path ?? libraryDB.pool.path
        let dstPath = newURL?.path ?? libraryDB.pool.path
        guard srcPath != dstPath else { return (0, 0, 0) }

        let srcQueue: DatabaseQueue? = try oldURL != nil ? queue(for: oldRawPath) : nil
        let dstQueue: DatabaseQueue? = try newURL != nil ? queue(for: newRawPath) : nil

        let artistCols = [
            "artist_key", "artist_name", "mbid", "country", "area", "artist_type",
            "begin_year", "end_year", "disambiguation", "members_json", "studio_album_count",
            "lastfm_listeners", "lastfm_bio", "similar_json", "mb_fetched_at", "lastfm_fetched_at",
        ]
        let albumCols = [
            "album_key", "artist_name", "album_title", "first_release_date",
            "studio_album_number", "studio_album_total", "mb_rg_mbid",
            "discogs_release_id", "discogs_label", "discogs_country",
            "discogs_styles_json", "discogs_credits_json", "discogs_notes",
            "mb_fetched_at", "discogs_fetched_at",
        ]
        let wikiCols = ["entity_type", "entity_key", "kind", "body", "source", "fetched_at"]

        let fetchAll: @Sendable (Database) throws -> ([[DatabaseValue]], [[DatabaseValue]], [[DatabaseValue]]) = { db in
            let artists = try Row.fetchAll(db, sql: "SELECT \(artistCols.joined(separator: ", ")) FROM artist_enrichment")
                .map { row in artistCols.map { row[$0] as DatabaseValue } }
            let albums = try Row.fetchAll(db, sql: "SELECT \(albumCols.joined(separator: ", ")) FROM album_enrichment")
                .map { row in albumCols.map { row[$0] as DatabaseValue } }
            let wiki = try Row.fetchAll(db, sql: "SELECT \(wikiCols.joined(separator: ", ")) FROM editorial_cache WHERE entity_type LIKE 'dj_%'")
                .map { row in wikiCols.map { row[$0] as DatabaseValue } }
            return (artists, albums, wiki)
        }
        let artistRows: [[DatabaseValue]]
        let albumRows: [[DatabaseValue]]
        let wikiRows: [[DatabaseValue]]
        if let srcQueue {
            (artistRows, albumRows, wikiRows) = try await srcQueue.read(fetchAll)
        } else {
            (artistRows, albumRows, wikiRows) = try await libraryDB.pool.read(fetchAll)
        }

        let artistPlaceholders = Array(repeating: "?", count: artistCols.count).joined(separator: ", ")
        let albumPlaceholders = Array(repeating: "?", count: albumCols.count).joined(separator: ", ")
        let wikiPlaceholders = Array(repeating: "?", count: wikiCols.count).joined(separator: ", ")
        let artistSQL = "INSERT OR IGNORE INTO artist_enrichment (\(artistCols.joined(separator: ", "))) VALUES (\(artistPlaceholders))"
        let albumSQL = "INSERT OR IGNORE INTO album_enrichment (\(albumCols.joined(separator: ", "))) VALUES (\(albumPlaceholders))"
        let wikiSQL = "INSERT OR IGNORE INTO editorial_cache (\(wikiCols.joined(separator: ", "))) VALUES (\(wikiPlaceholders))"

        let insertAll: @Sendable (Database) throws -> Void = { db in
            for values in artistRows { try db.execute(sql: artistSQL, arguments: StatementArguments(values)) }
            for values in albumRows { try db.execute(sql: albumSQL, arguments: StatementArguments(values)) }
            for values in wikiRows { try db.execute(sql: wikiSQL, arguments: StatementArguments(values)) }
        }
        if let dstQueue {
            try await dstQueue.write(insertAll)
        } else {
            try await libraryDB.pool.write(insertAll)
        }
        return (artistRows.count, albumRows.count, wikiRows.count)
    }
}

// MARK: - Live background status tracker

public actor LibraryEnricherStatus {
    public static let shared = LibraryEnricherStatus()

    public struct LogEntry: Sendable, Equatable {
        public let target: String
        public let sources: [String]
        public let at: String
    }

    public struct Snapshot: Sendable, Equatable {
        public let running: Bool
        public let currentTarget: String?
        public let lastCompleted: String?
        public let lastRunAt: Date?
        public let sessionCompleted: Int
        public let lastError: String?
        public let recentLog: [LogEntry]
    }

    private var running = false
    private var currentTarget: String?
    private var lastCompleted: String?
    private var lastRunAt: Date?
    private var sessionCompleted = 0
    private var lastError: String?
    private var recentLog: [LogEntry] = []

    public func tryBegin() -> Bool {
        guard !running else { return false }
        running = true
        lastError = nil
        return true
    }

    public func setCurrent(_ target: String) {
        currentTarget = target
    }

    public func recordError(_ message: String) {
        lastError = message
    }

    public func recordCompleted(target: String, sources: [String]) {
        let now = Date()
        lastCompleted = target
        lastRunAt = now
        sessionCompleted += 1
        let iso = DatabaseManager.isoFormatter.string(from: now)
        recentLog.insert(LogEntry(target: target, sources: sources, at: iso), at: 0)
        if recentLog.count > 10 { recentLog.removeLast(recentLog.count - 10) }
    }

    public func finish() {
        running = false
        currentTarget = nil
        lastRunAt = Date()
    }

    public func snapshot() -> Snapshot {
        Snapshot(
            running: running,
            currentTarget: currentTarget,
            lastCompleted: lastCompleted,
            lastRunAt: lastRunAt,
            sessionCompleted: sessionCompleted,
            lastError: lastError,
            recentLog: recentLog
        )
    }
}

public struct EnrichmentOverview: Sendable, Equatable {
    public var artistsEnriched = 0
    public var artistsTotal = 0
    public var albumsEnriched = 0
    public var albumsTotal = 0
    public var mbArtists = 0
    public var mbAlbums = 0
    public var discogsAlbums = 0
    public var lastfmArtists = 0
    public var wikiEntries = 0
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

    private func activeEnrichmentQueue() async -> DatabaseQueue? {
        let path = EnrichmentConfig.load().storagePath
        guard !path.isEmpty else { return nil }
        do {
            return try await EnrichmentStore.shared.queue(for: path)
        } catch {
            await LibraryEnricherStatus.shared.recordError("Enrichment storage error: \(error.localizedDescription)")
            return nil
        }
    }

    public func enrichmentStorageInfo() -> (configuredPath: String, resolvedPath: String, bytes: Int64) {
        let configured = EnrichmentConfig.load().storagePath
        let resolved = EnrichmentStore.resolveFileURL(rawPath: configured)?.path ?? pool.path
        return (configured, resolved, EnrichmentStore.fileSizeBytes(for: resolved))
    }

    private func readEnrichment<T: Sendable>(_ block: @Sendable @escaping (Database) throws -> T) async -> T? {
        if let q = await activeEnrichmentQueue() {
            return try? await q.read(block)
        }
        return try? await pool.read(block)
    }

    private func writeEnrichment(_ block: @Sendable @escaping (Database) throws -> Void) async {
        if let q = await activeEnrichmentQueue() {
            try? await q.write(block)
            return
        }
        try? await pool.write(block)
    }

    public func cachedEnrichmentEditorial(entityType: String, entityKey: String, kind: String,
                                          maxAgeDays: Int) async -> CachedEditorial {
        await readEnrichment { db -> CachedEditorial in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT body, source, fetched_at FROM editorial_cache
                WHERE entity_type = ? AND entity_key = ? AND kind = ?
                """, arguments: [entityType, entityKey, kind]) else { return .missing }
            if maxAgeDays > 0 {
                let fetched = (row["fetched_at"] as String?).flatMap { Self.isoFormatter.date(from: $0) }
                let age = fetched.map { Date().timeIntervalSince($0) } ?? .infinity
                guard age < Double(maxAgeDays) * 86_400 else { return .stale }
            }
            if let body = row["body"] as String? {
                return .fresh(Editorial(body: body, source: (row["source"] as String?) ?? ""))
            }
            return .fresh(nil)
        } ?? .missing
    }

    public func saveEnrichmentEditorial(entityType: String, entityKey: String, kind: String,
                                        editorial: Editorial?) async {
        let now = Self.isoFormatter.string(from: Date())
        await writeEnrichment { db in
            try db.execute(sql: """
                INSERT INTO editorial_cache (entity_type, entity_key, kind, body, source, fetched_at)
                VALUES (?,?,?,?,?,?)
                ON CONFLICT(entity_type, entity_key, kind)
                DO UPDATE SET body = excluded.body, source = excluded.source, fetched_at = excluded.fetched_at
                """, arguments: [entityType, entityKey, kind, editorial?.body, editorial?.source, now])
        }
    }

    public func artistEnrichment(artistKey: String) async -> ArtistEnrichment? {
        guard !artistKey.isEmpty else { return nil }
        let result: ArtistEnrichment?? = await readEnrichment { db -> ArtistEnrichment? in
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
        return result.flatMap { $0 }
    }

    /// Upserts artist enrichment, preserving columns belonging to whichever source was not refreshed.
    public func upsertArtistEnrichment(_ e: ArtistEnrichment) async {
        guard !e.artistKey.isEmpty else { return }
        let membersJSON = Self.encodeStringList(e.members)
        let similarJSON = Self.encodeStringList(e.similar)
        await writeEnrichment { db in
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
        let result: AlbumEnrichment?? = await readEnrichment { db -> AlbumEnrichment? in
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
        return result.flatMap { $0 }
    }

    /// Upserts album enrichment, preserving columns belonging to whichever source was not refreshed.
    public func upsertAlbumEnrichment(_ e: AlbumEnrichment) async {
        guard !e.albumKey.isEmpty else { return }
        let stylesJSON = Self.encodeStringList(e.discogsStyles)
        let creditsJSON = Self.encodeStringList(e.discogsCredits)
        await writeEnrichment { db in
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
        await readEnrichment { db in
            let a = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM artist_enrichment") ?? 0
            let b = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM album_enrichment") ?? 0
            return (a, b)
        } ?? (0, 0)
    }

    public func enrichmentOverview() async -> EnrichmentOverview {
        var out = await readEnrichment { db -> EnrichmentOverview in
            var stats = EnrichmentOverview()
            stats.artistsEnriched = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM artist_enrichment") ?? 0
            stats.albumsEnriched = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM album_enrichment") ?? 0
            stats.mbArtists = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM artist_enrichment WHERE mb_fetched_at IS NOT NULL") ?? 0
            stats.mbAlbums = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM album_enrichment WHERE mb_fetched_at IS NOT NULL") ?? 0
            stats.discogsAlbums = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM album_enrichment WHERE discogs_release_id IS NOT NULL") ?? 0
            stats.lastfmArtists = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM artist_enrichment WHERE lastfm_listeners IS NOT NULL") ?? 0
            stats.wikiEntries = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM editorial_cache WHERE entity_type LIKE 'dj_%' AND body IS NOT NULL") ?? 0
            return stats
        } ?? EnrichmentOverview()

        let totals = (try? await pool.read { db -> (Int, Int) in
            let artistsTotal = try Int.fetchOne(db, sql: """
                SELECT COUNT(DISTINCT LOWER(artist)) FROM tracks
                WHERE artist IS NOT NULL AND artist != '' AND LOWER(artist) != 'various artists'
                """) ?? 0
            let albumsTotal = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM (
                    SELECT 1 FROM tracks
                    WHERE artist IS NOT NULL AND artist != '' AND LOWER(artist) != 'various artists'
                      AND album IS NOT NULL AND album != ''
                    GROUP BY LOWER(artist), LOWER(album)
                )
                """) ?? 0
            return (artistsTotal, albumsTotal)
        }) ?? (0, 0)
        out.artistsTotal = totals.0
        out.albumsTotal = totals.1
        return out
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

    /// Picks artist+album pairs that are missing or stale for any enabled source, ordered by play count then size.
    /// Uses no row limit when `config.scope == .all`, and limits to the top 250 pairs for `.favorites`.
    func topUnenrichedTargets(config: EnrichmentConfig, limit: Int, dutch: Bool = false) async -> [(artist: String, album: String)] {
        let cutoff: String? = config.ttlDays > 0
            ? Self.isoFormatter.string(from: Date().addingTimeInterval(-Double(config.ttlDays) * 86_400))
            : nil
        let wantMB = config.musicBrainzEnabled
        let wantDiscogs = config.discogsEnabled && EnrichmentConfig.hasDiscogsToken
        let wantLastfm = config.lastfmEnabled && EnrichmentConfig.hasLastfmApiKey
        let wantWiki = config.wikipediaEnabled
        let wikiKind = dutch ? "nl" : "en"

        guard wantMB || wantDiscogs || wantLastfm || wantWiki else { return [] }

        let caches = await readEnrichment { db -> ([String: (String?, String?)], [String: (String?, String?)], [String: String]) in
            var artistCache: [String: (String?, String?)] = [:]
            for r in try Row.fetchAll(db, sql: "SELECT artist_key, mb_fetched_at, lastfm_fetched_at FROM artist_enrichment") {
                if let k = r["artist_key"] as String? {
                    artistCache[k] = (r["mb_fetched_at"], r["lastfm_fetched_at"])
                }
            }
            var albumCache: [String: (String?, String?)] = [:]
            for r in try Row.fetchAll(db, sql: "SELECT album_key, mb_fetched_at, discogs_fetched_at FROM album_enrichment") {
                if let k = r["album_key"] as String? {
                    albumCache[k] = (r["mb_fetched_at"], r["discogs_fetched_at"])
                }
            }
            var wikiArtistCache: [String: String] = [:]
            if wantWiki {
                for r in try Row.fetchAll(db, sql: "SELECT entity_key, fetched_at FROM editorial_cache WHERE entity_type = 'dj_artist' AND kind = ?", arguments: [wikiKind]) {
                    if let k = r["entity_key"] as String?, let f = r["fetched_at"] as String? {
                        wikiArtistCache[k] = f
                    }
                }
            }
            return (artistCache, albumCache, wikiArtistCache)
        } ?? ([:], [:], [:])
        let artistCache = caches.0
        let albumCache = caches.1
        let wikiArtistCache = caches.2

        return (try? await pool.read { db -> [(String, String)] in
            let sql = config.scope == .favorites
                ? """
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
                    LIMIT 250
                    """
                : """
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
                    """

            var out: [(String, String)] = []
            let cursor = try Row.fetchCursor(db, sql: sql)
            while let r = try cursor.next() {
                guard let artist = r["artist"] as String?, let album = r["album"] as String? else { continue }
                if OriginalYears.isCollection(album) { continue }
                let primary = TrackIdentity.primaryArtist(artist).trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanAlbum = TrackIdentity.cleanTitle(album).trimmingCharacters(in: .whitespacesAndNewlines)
                let aKey = TrackIdentity.normalise(primary)
                let bKey = "\(aKey)|\(TrackIdentity.normalise(cleanAlbum))"
                guard !aKey.isEmpty, !cleanAlbum.isEmpty else { continue }

                let aRow = artistCache[aKey]
                let bRow = albumCache[bKey]
                let needsMB = wantMB && (!LibraryEnricher.isFresh(aRow?.0, cutoff: cutoff)
                                         || !LibraryEnricher.isFresh(bRow?.0, cutoff: cutoff))
                let needsLastfm = wantLastfm && !LibraryEnricher.isFresh(aRow?.1, cutoff: cutoff)
                let needsDiscogs = wantDiscogs && !LibraryEnricher.isFresh(bRow?.1, cutoff: cutoff)
                let needsWiki = wantWiki && !LibraryEnricher.isFresh(wikiArtistCache[primary.lowercased()], cutoff: cutoff)
                if needsMB || needsLastfm || needsDiscogs || needsWiki {
                    out.append((artist, album))
                    if out.count >= limit { break }
                }
            }
            return out
        }) ?? []
    }
}

// MARK: - Orchestrator

public enum LibraryEnricher {
    static func isFresh(_ timestamp: String?, cutoff: String?) -> Bool {
        guard let timestamp, !timestamp.isEmpty else { return false }
        guard let cutoff else { return true }
        return timestamp >= cutoff
    }

    public static func enrich(
        track: UnifiedTrackMeta,
        dutch: Bool,
        database: DatabaseManager,
        config: EnrichmentConfig = .load(),
        interactive: Bool = true
    ) async -> EnrichedFactBundle {
        await enrichWithSources(track: track, dutch: dutch, database: database, config: config, interactive: interactive).bundle
    }

    public static func enrichWithSources(
        track: UnifiedTrackMeta,
        dutch: Bool,
        database: DatabaseManager,
        config: EnrichmentConfig = .load(),
        interactive: Bool = true
    ) async -> (bundle: EnrichedFactBundle, sources: [String]) {
        let primary = TrackIdentity.primaryArtist(track.artist).trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAlbum = TrackIdentity.cleanTitle(track.album).trimmingCharacters(in: .whitespacesAndNewlines)
        let isCollection = OriginalYears.isCollection(track.album)
        let artistKey = TrackIdentity.normalise(primary)
        let albumKey = (!artistKey.isEmpty && !cleanAlbum.isEmpty && !isCollection)
            ? "\(artistKey)|\(TrackIdentity.normalise(cleanAlbum))"
            : ""

        guard !artistKey.isEmpty else { return (EnrichedFactBundle(), []) }

        var artistRow = await database.artistEnrichment(artistKey: artistKey)
        var albumRow = albumKey.isEmpty ? nil : await database.albumEnrichment(albumKey: albumKey)
        var touchedSources: [String] = []

        if config.mode != .off {
            let nowISO = DatabaseManager.isoFormatter.string(from: Date())
            let cutoff: String? = config.ttlDays > 0
                ? DatabaseManager.isoFormatter.string(from: Date().addingTimeInterval(-Double(config.ttlDays) * 86_400))
                : nil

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

                async let mbTask: (ran: Bool, profile: MusicBrainzDiscoveryClient.MBArtistProfile?, studios: [MusicBrainzDiscoveryClient.MBReleaseGroup]) = {
                    guard needMB else { return (false, nil, []) }
                    if await MusicBrainzDiscoveryClient.shared.isPaused() {
                        if interactive { return (false, nil, []) }
                        return (false, nil, [])
                    }
                    guard let profile = await MusicBrainzDiscoveryClient.shared.artistProfile(name: primary, allowWait: !interactive) else {
                        let paused = await MusicBrainzDiscoveryClient.shared.isPaused()
                        return (!paused, nil, [])
                    }
                    let studios = await MusicBrainzDiscoveryClient.shared.studioAlbums(artistMbid: profile.mbid)
                    return (true, profile, studios)
                }()

                async let lfTask: LastfmClient.LastfmArtistInfo? = {
                    guard needLastfm, !lfKey.isEmpty else { return nil }
                    return await LastfmClient.shared.getArtistDetails(artist: primary, apiKey: lfKey, dutch: dutch)
                }()

                async let dcTask: DiscogsClient.DiscogsLookupResult? = {
                    guard needDiscogs, !discogsToken.isEmpty else { return nil }
                    return await DiscogsClient.shared.lookupAlbumInfo(artist: primary, album: cleanAlbum, token: discogsToken)
                }()

                let mbResult = await mbTask
                let lfResult = await lfTask
                let dcResult = await dcTask

                if mbResult.ran {
                    if let profile = mbResult.profile {
                        let ordered = mbResult.studios.sorted { ($0.firstReleaseDate ?? "9999") < ($1.firstReleaseDate ?? "9999") }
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
                        touchedSources.append("MB")
                    } else {
                        // Confirmed miss: stamp timestamp so background batches advance past unfound artists/albums.
                        await database.upsertArtistEnrichment(ArtistEnrichment(artistKey: artistKey, artistName: primary, mbFetchedAt: nowISO))
                        artistRow = await database.artistEnrichment(artistKey: artistKey)
                        if !albumKey.isEmpty {
                            await database.upsertAlbumEnrichment(AlbumEnrichment(albumKey: albumKey, artistName: primary, albumTitle: cleanAlbum, mbFetchedAt: nowISO))
                            albumRow = await database.albumEnrichment(albumKey: albumKey)
                        }
                        touchedSources.append("MB:miss")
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
                    touchedSources.append("Last.fm")
                }

                if let dcResult, !albumKey.isEmpty {
                    switch dcResult {
                    case let .found(info):
                        let updated = AlbumEnrichment(
                            albumKey: albumKey,
                            artistName: primary,
                            albumTitle: cleanAlbum,
                            discogsReleaseID: info.releaseID,
                            discogsLabel: info.label,
                            discogsCountry: info.country,
                            discogsStyles: info.styles,
                            discogsCredits: info.credits,
                            discogsNotes: info.notes,
                            discogsFetchedAt: nowISO
                        )
                        await database.upsertAlbumEnrichment(updated)
                        albumRow = await database.albumEnrichment(albumKey: albumKey)
                        touchedSources.append("Discogs")
                    case .notFound:
                        await database.upsertAlbumEnrichment(AlbumEnrichment(
                            albumKey: albumKey, artistName: primary, albumTitle: cleanAlbum, discogsFetchedAt: nowISO
                        ))
                        albumRow = await database.albumEnrichment(albumKey: albumKey)
                        touchedSources.append("Discogs:miss")
                    case let .unavailable(err):
                        if let err, !err.isEmpty {
                            await LibraryEnricherStatus.shared.recordError(err)
                        }
                    }
                }
            }
        }

        // Filter output to currently enabled sources so turning a source OFF takes effect immediately.
        if config.mode == .off { return (EnrichedFactBundle(), touchedSources) }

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
        return (EnrichedFactBundle(artist: filteredArtist, album: filteredAlbum, similarInLibrary: similarInLibrary), touchedSources)
    }

    /// Background enrichment pass prioritized by play count and library size.
    public static func enrichBatch(
        database: DatabaseManager,
        limit: Int = 25,
        config: EnrichmentConfig = .load(),
        force: Bool = false
    ) async -> Int {
        guard force || config.mode == .background else { return 0 }
        guard await LibraryEnricherStatus.shared.tryBegin() else { return 0 }
        let activeConfig = force && config.mode == .off
            ? EnrichmentConfig(mode: .background, scope: config.scope, ttlDays: config.ttlDays,
                               wikipediaEnabled: config.wikipediaEnabled,
                               musicBrainzEnabled: config.musicBrainzEnabled,
                               discogsEnabled: config.discogsEnabled, lastfmEnabled: config.lastfmEnabled)
            : config
        let dutch = SmartMixGenerator.playlistLanguage == "dutch"
        let targets = await database.topUnenrichedTargets(config: activeConfig, limit: limit, dutch: dutch)
        guard !targets.isEmpty else {
            await LibraryEnricherStatus.shared.finish()
            return 0
        }
        var done = 0
        for (artist, album) in targets {
            if Task.isCancelled { break }
            let label = "\(artist) — \(album)"
            await LibraryEnricherStatus.shared.setCurrent(label)
            let dummy = UnifiedTrackMeta(id: "", title: "", artist: artist, album: album)
            var sources = await enrichWithSources(track: dummy, dutch: dutch, database: database,
                                                  config: activeConfig, interactive: false).sources
            if activeConfig.wikipediaEnabled {
                let gotWiki = await DJHost.warmWikipedia(artist: artist, album: album, dutch: dutch,
                                                         database: database, maxAgeDays: activeConfig.ttlDays)
                if gotWiki { sources.append("Wiki") }
            }
            await LibraryEnricherStatus.shared.recordCompleted(target: label, sources: sources)
            done += 1
        }
        await LibraryEnricherStatus.shared.finish()
        return done
    }
}
