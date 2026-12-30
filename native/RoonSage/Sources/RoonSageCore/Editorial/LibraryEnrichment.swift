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
    public var deezerEnabled: Bool
    public var audioDBEnabled: Bool
    public var geniusEnabled: Bool
    /// Optional custom file or directory path for `enrichment.db` (`""` = default `library.db`).
    public var storagePath: String

    public init(mode: Mode = .onDemand, scope: Scope = .all, ttlDays: Int = 0,
                wikipediaEnabled: Bool = true, musicBrainzEnabled: Bool = true,
                discogsEnabled: Bool = false, lastfmEnabled: Bool = false,
                deezerEnabled: Bool = true, audioDBEnabled: Bool = true, geniusEnabled: Bool = false,
                storagePath: String = "") {
        self.mode = mode
        self.scope = scope
        self.ttlDays = max(0, ttlDays)
        self.wikipediaEnabled = wikipediaEnabled
        self.musicBrainzEnabled = musicBrainzEnabled
        self.discogsEnabled = discogsEnabled
        self.lastfmEnabled = lastfmEnabled
        self.deezerEnabled = deezerEnabled
        self.audioDBEnabled = audioDBEnabled
        self.geniusEnabled = geniusEnabled
        self.storagePath = storagePath.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static var hasDiscogsToken: Bool {
        !(KeychainStore.load(key: "discogs_token") ?? "").isEmpty
    }

    public static var hasLastfmApiKey: Bool {
        !(KeychainStore.load(key: "lastfm_api_key") ?? "").isEmpty
    }

    public static var hasAudioDBKey: Bool {
        !(KeychainStore.load(key: "audiodb_api_key") ?? "").isEmpty
    }

    public static var hasGeniusToken: Bool {
        !(KeychainStore.load(key: "genius_token") ?? "").isEmpty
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
        let deezer = d.object(forKey: "enrichment_deezer") as? Bool ?? true
        let audioDB = d.object(forKey: "enrichment_audiodb") as? Bool ?? true
        let genius = d.object(forKey: "enrichment_genius") as? Bool ?? hasGeniusToken
        let storagePath = d.string(forKey: "enrichment_storage_path") ?? ""
        return EnrichmentConfig(mode: mode, scope: scope, ttlDays: ttlDays,
                                wikipediaEnabled: wiki, musicBrainzEnabled: mb,
                                discogsEnabled: discogs, lastfmEnabled: lastfm,
                                deezerEnabled: deezer, audioDBEnabled: audioDB, geniusEnabled: genius,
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
        d.set(config.deezerEnabled, forKey: "enrichment_deezer")
        d.set(config.audioDBEnabled, forKey: "enrichment_audiodb")
        d.set(config.geniusEnabled, forKey: "enrichment_genius")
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
            deezerEnabled ? "z" : "-",
            audioDBEnabled ? "a" : "-",
            geniusEnabled ? "g" : "-",
            String(storagePath.hashValue),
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

    private static func ensureColumns(_ db: Database, table: String, columns: [(String, String)]) throws {
        let existing = Set(try Row.fetchAll(db, sql: "PRAGMA table_info(\(table))").compactMap { $0["name"] as String? })
        for (col, type) in columns where !existing.contains(col) {
            try db.execute(sql: "ALTER TABLE \(table) ADD COLUMN \(col) \(type)")
        }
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
                    lastfm_fetched_at TEXT,
                    deezer_fans INTEGER,
                    deezer_similar_json TEXT,
                    deezer_fetched_at TEXT,
                    audiodb_style TEXT,
                    audiodb_mood TEXT,
                    audiodb_label TEXT,
                    audiodb_bio_nl TEXT,
                    audiodb_bio_en TEXT,
                    audiodb_fetched_at TEXT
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
                    discogs_fetched_at TEXT,
                    audiodb_style TEXT,
                    audiodb_mood TEXT,
                    audiodb_label TEXT,
                    audiodb_description TEXT,
                    audiodb_fetched_at TEXT
                );
                CREATE TABLE IF NOT EXISTS song_enrichment (
                    song_key TEXT PRIMARY KEY,
                    artist_name TEXT NOT NULL,
                    song_title TEXT NOT NULL,
                    genius_song_id INTEGER,
                    genius_description TEXT,
                    genius_release_date TEXT,
                    genius_recording_location TEXT,
                    genius_producers_json TEXT,
                    genius_writers_json TEXT,
                    genius_relations_json TEXT,
                    genius_fetched_at TEXT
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
            try ensureColumns(db, table: "artist_enrichment", columns: [
                ("deezer_fans", "INTEGER"), ("deezer_similar_json", "TEXT"), ("deezer_fetched_at", "TEXT"),
                ("audiodb_style", "TEXT"), ("audiodb_mood", "TEXT"), ("audiodb_label", "TEXT"),
                ("audiodb_bio_nl", "TEXT"), ("audiodb_bio_en", "TEXT"), ("audiodb_fetched_at", "TEXT"),
            ])
            try ensureColumns(db, table: "album_enrichment", columns: [
                ("audiodb_style", "TEXT"), ("audiodb_mood", "TEXT"), ("audiodb_label", "TEXT"),
                ("audiodb_description", "TEXT"), ("audiodb_fetched_at", "TEXT"),
            ])
        }
    }

    /// Copies all enrichment rows (artists, albums, songs, and `dj_%` Wikipedia entries) between stores without deleting source data.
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
            "deezer_fans", "deezer_similar_json", "deezer_fetched_at",
            "audiodb_style", "audiodb_mood", "audiodb_label", "audiodb_bio_nl", "audiodb_bio_en", "audiodb_fetched_at",
        ]
        let albumCols = [
            "album_key", "artist_name", "album_title", "first_release_date",
            "studio_album_number", "studio_album_total", "mb_rg_mbid",
            "discogs_release_id", "discogs_label", "discogs_country",
            "discogs_styles_json", "discogs_credits_json", "discogs_notes",
            "mb_fetched_at", "discogs_fetched_at",
            "audiodb_style", "audiodb_mood", "audiodb_label", "audiodb_description", "audiodb_fetched_at",
        ]
        let songCols = [
            "song_key", "artist_name", "song_title", "genius_song_id", "genius_description",
            "genius_release_date", "genius_recording_location", "genius_producers_json",
            "genius_writers_json", "genius_relations_json", "genius_fetched_at",
        ]
        let wikiCols = ["entity_type", "entity_key", "kind", "body", "source", "fetched_at"]

        let fetchAll: @Sendable (Database) throws -> ([[DatabaseValue]], [[DatabaseValue]], [[DatabaseValue]], [[DatabaseValue]]) = { db in
            let artists = try Row.fetchAll(db, sql: "SELECT \(artistCols.joined(separator: ", ")) FROM artist_enrichment")
                .map { row in artistCols.map { row[$0] as DatabaseValue } }
            let albums = try Row.fetchAll(db, sql: "SELECT \(albumCols.joined(separator: ", ")) FROM album_enrichment")
                .map { row in albumCols.map { row[$0] as DatabaseValue } }
            let songs = try Row.fetchAll(db, sql: "SELECT \(songCols.joined(separator: ", ")) FROM song_enrichment")
                .map { row in songCols.map { row[$0] as DatabaseValue } }
            let wiki = try Row.fetchAll(db, sql: "SELECT \(wikiCols.joined(separator: ", ")) FROM editorial_cache WHERE entity_type LIKE 'dj_%'")
                .map { row in wikiCols.map { row[$0] as DatabaseValue } }
            return (artists, albums, songs, wiki)
        }
        let artistRows: [[DatabaseValue]]
        let albumRows: [[DatabaseValue]]
        let songRows: [[DatabaseValue]]
        let wikiRows: [[DatabaseValue]]
        if let srcQueue {
            (artistRows, albumRows, songRows, wikiRows) = try await srcQueue.read(fetchAll)
        } else {
            (artistRows, albumRows, songRows, wikiRows) = try await libraryDB.pool.read(fetchAll)
        }

        let artistSQL = "INSERT OR IGNORE INTO artist_enrichment (\(artistCols.joined(separator: ", "))) VALUES (\(Array(repeating: "?", count: artistCols.count).joined(separator: ", ")))"
        let albumSQL = "INSERT OR IGNORE INTO album_enrichment (\(albumCols.joined(separator: ", "))) VALUES (\(Array(repeating: "?", count: albumCols.count).joined(separator: ", ")))"
        let songSQL = "INSERT OR IGNORE INTO song_enrichment (\(songCols.joined(separator: ", "))) VALUES (\(Array(repeating: "?", count: songCols.count).joined(separator: ", ")))"
        let wikiSQL = "INSERT OR IGNORE INTO editorial_cache (\(wikiCols.joined(separator: ", "))) VALUES (\(Array(repeating: "?", count: wikiCols.count).joined(separator: ", ")))"

        let insertAll: @Sendable (Database) throws -> Void = { db in
            for values in artistRows { try db.execute(sql: artistSQL, arguments: StatementArguments(values)) }
            for values in albumRows { try db.execute(sql: albumSQL, arguments: StatementArguments(values)) }
            for values in songRows { try db.execute(sql: songSQL, arguments: StatementArguments(values)) }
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
    public var songsEnriched = 0
    public var songsTotal = 0
    public var mbArtists = 0
    public var mbAlbums = 0
    public var discogsAlbums = 0
    public var lastfmArtists = 0
    public var deezerArtists = 0
    public var audiodbArtists = 0
    public var audiodbAlbums = 0
    public var geniusSongs = 0
    public var wikiEntries = 0
    public var translationsNL = 0
    public var dataBytes: Int64 = 0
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
    public var deezerFans: Int?
    public var deezerSimilar: [String] = []
    public var deezerFetchedAt: String?
    public var audiodbStyle: String?
    public var audiodbMood: String?
    public var audiodbLabel: String?
    public var audiodbBioNL: String?
    public var audiodbBioEN: String?
    public var audiodbFetchedAt: String?

    public init(artistKey: String, artistName: String, mbid: String? = nil, country: String? = nil,
                area: String? = nil, artistType: String? = nil, beginYear: Int? = nil, endYear: Int? = nil,
                disambiguation: String? = nil, members: [String] = [], studioAlbumCount: Int? = nil,
                lastfmListeners: Int? = nil, lastfmBio: String? = nil, similar: [String] = [],
                mbFetchedAt: String? = nil, lastfmFetchedAt: String? = nil,
                deezerFans: Int? = nil, deezerSimilar: [String] = [], deezerFetchedAt: String? = nil,
                audiodbStyle: String? = nil, audiodbMood: String? = nil, audiodbLabel: String? = nil,
                audiodbBioNL: String? = nil, audiodbBioEN: String? = nil, audiodbFetchedAt: String? = nil) {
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
        self.deezerFans = deezerFans
        self.deezerSimilar = deezerSimilar
        self.deezerFetchedAt = deezerFetchedAt
        self.audiodbStyle = audiodbStyle
        self.audiodbMood = audiodbMood
        self.audiodbLabel = audiodbLabel
        self.audiodbBioNL = audiodbBioNL
        self.audiodbBioEN = audiodbBioEN
        self.audiodbFetchedAt = audiodbFetchedAt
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
    public var audiodbStyle: String?
    public var audiodbMood: String?
    public var audiodbLabel: String?
    public var audiodbDescription: String?
    public var audiodbFetchedAt: String?

    public init(albumKey: String, artistName: String, albumTitle: String, firstReleaseDate: String? = nil,
                studioAlbumNumber: Int? = nil, studioAlbumTotal: Int? = nil, mbReleaseGroupMBID: String? = nil,
                discogsReleaseID: Int? = nil, discogsLabel: String? = nil, discogsCountry: String? = nil,
                discogsStyles: [String] = [], discogsCredits: [String] = [], discogsNotes: String? = nil,
                mbFetchedAt: String? = nil, discogsFetchedAt: String? = nil,
                audiodbStyle: String? = nil, audiodbMood: String? = nil, audiodbLabel: String? = nil,
                audiodbDescription: String? = nil, audiodbFetchedAt: String? = nil) {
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
        self.audiodbStyle = audiodbStyle
        self.audiodbMood = audiodbMood
        self.audiodbLabel = audiodbLabel
        self.audiodbDescription = audiodbDescription
        self.audiodbFetchedAt = audiodbFetchedAt
    }
}

public struct SongEnrichment: Sendable, Equatable {
    public var songKey: String
    public var artistName: String
    public var songTitle: String
    public var geniusSongID: Int?
    public var geniusDescription: String?
    public var geniusReleaseDate: String?
    public var geniusRecordingLocation: String?
    public var geniusProducers: [String] = []
    public var geniusWriters: [String] = []
    public var geniusRelations: [String] = []
    public var geniusFetchedAt: String?

    public init(songKey: String, artistName: String, songTitle: String,
                geniusSongID: Int? = nil, geniusDescription: String? = nil,
                geniusReleaseDate: String? = nil, geniusRecordingLocation: String? = nil,
                geniusProducers: [String] = [], geniusWriters: [String] = [],
                geniusRelations: [String] = [], geniusFetchedAt: String? = nil) {
        self.songKey = songKey
        self.artistName = artistName
        self.songTitle = songTitle
        self.geniusSongID = geniusSongID
        self.geniusDescription = geniusDescription
        self.geniusReleaseDate = geniusReleaseDate
        self.geniusRecordingLocation = geniusRecordingLocation
        self.geniusProducers = geniusProducers
        self.geniusWriters = geniusWriters
        self.geniusRelations = geniusRelations
        self.geniusFetchedAt = geniusFetchedAt
    }
}

// MARK: - Fact formatting

public struct EnrichedFactCard: Sendable, Equatable {
    public let tag: String
    public let source: String?
    public let text: String
    public let kind: String
    public let url: String?
    public let fullText: String?
    public let artists: [String]

    public init(tag: String, source: String?, text: String,
                kind: String = "fact", url: String? = nil,
                fullText: String? = nil, artists: [String] = []) {
        self.tag = tag
        self.source = source
        self.text = text
        self.kind = kind
        self.url = url
        self.fullText = fullText
        self.artists = artists
    }
}

public struct LibraryCrossConnection: Sendable, Equatable {
    public let kind: String      // "studio" | "producer" | "mixer"
    public let name: String      // e.g. "Rockfield Studios", "Craig Silvey"
    public let artists: [String] // up to 3 other artists in the user's library

    public init(kind: String, name: String, artists: [String]) {
        self.kind = kind
        self.name = name
        self.artists = artists
    }
}

public struct EnrichedFactBundle: Sendable, Equatable {
    public var artist: ArtistEnrichment?
    public var album: AlbumEnrichment?
    public var song: SongEnrichment?
    public var similarInLibrary: [String]
    public var crossConnections: [LibraryCrossConnection]

    public init(artist: ArtistEnrichment? = nil, album: AlbumEnrichment? = nil,
                song: SongEnrichment? = nil, similarInLibrary: [String] = [],
                crossConnections: [LibraryCrossConnection] = []) {
        self.artist = artist
        self.album = album
        self.song = song
        self.similarInLibrary = similarInLibrary
        self.crossConnections = crossConnections
    }

    public func factSentences(dutch nl: Bool) -> [String] {
        factCards(dutch: nl).map(\.text)
    }

    private var mbArtistURL: String? {
        artist?.mbid.flatMap { $0.isEmpty ? nil : "https://musicbrainz.org/artist/\($0)" }
    }

    private var mbReleaseGroupURL: String? {
        album?.mbReleaseGroupMBID.flatMap { $0.isEmpty ? nil : "https://musicbrainz.org/release-group/\($0)" }
    }

    private var discogsReleaseURL: String? {
        album?.discogsReleaseID.map { "https://www.discogs.com/release/\($0)" }
    }

    private var geniusSongURL: String? {
        song?.geniusSongID.map { "https://genius.com/songs/\($0)" }
    }

    public func factCards(dutch nl: Bool) -> [EnrichedFactCard] {
        var out: [EnrichedFactCard] = []

        if let a = artist {
            let origin = (a.area ?? a.country).map { Self.translatePlace($0, dutch: nl) }
            let span = a.lifeSpan(dutch: nl)
            let discogSuffix: String
            if album?.studioAlbumNumber == nil, let count = a.studioAlbumCount, count > 1 {
                discogSuffix = nl ? " · \(count) studioalbums" : " · \(count) studio albums"
            } else {
                discogSuffix = ""
            }
            let artistTag = nl ? "Artiest" : "Artist"
            let mbURL = mbArtistURL
            if let origin, let span {
                out.append(EnrichedFactCard(tag: artistTag, source: "MusicBrainz",
                                            text: nl ? "\(a.artistName) komt uit \(origin) (\(span))\(discogSuffix)." : "\(a.artistName) is from \(origin) (\(span))\(discogSuffix).",
                                            kind: "artist", url: mbURL))
            } else if let origin {
                out.append(EnrichedFactCard(tag: artistTag, source: "MusicBrainz",
                                            text: nl ? "\(a.artistName) komt uit \(origin)\(discogSuffix)." : "\(a.artistName) is from \(origin)\(discogSuffix).",
                                            kind: "artist", url: mbURL))
            } else if let span {
                out.append(EnrichedFactCard(tag: artistTag, source: "MusicBrainz",
                                            text: "\(a.artistName) (\(span))\(discogSuffix).",
                                            kind: "artist", url: mbURL))
            } else if let disambig = a.disambiguation, !disambig.isEmpty {
                out.append(EnrichedFactCard(tag: artistTag, source: "MusicBrainz",
                                            text: "\(a.artistName) — \(disambig)\(discogSuffix).",
                                            kind: "artist", url: mbURL))
            } else if !discogSuffix.isEmpty, let count = a.studioAlbumCount {
                out.append(EnrichedFactCard(tag: artistTag, source: "MusicBrainz",
                                            text: nl ? "\(a.artistName) bracht \(count) studioalbums uit." : "\(a.artistName) released \(count) studio albums.",
                                            kind: "artist", url: mbURL))
            }
        }

        if let s = song {
            let gURL = geniusSongURL
            if let loc = s.geniusRecordingLocation, !loc.isEmpty {
                let releaseExtra: String
                if album?.firstReleaseDate == nil, let rDate = s.geniusReleaseDate, !rDate.isEmpty {
                    let formatted = Self.formatDate(rDate, dutch: nl)
                    releaseExtra = nl ? " (verschenen \(formatted))" : " (released \(formatted))"
                } else {
                    releaseExtra = ""
                }
                out.append(EnrichedFactCard(tag: nl ? "Opname" : "Recording", source: "Genius",
                                            text: nl ? "Opgenomen in \(loc)\(releaseExtra)." : "Recorded at \(loc)\(releaseExtra).",
                                            kind: "recording", url: gURL))
            } else if album?.firstReleaseDate == nil, let rDate = s.geniusReleaseDate, !rDate.isEmpty {
                let formatted = Self.formatDate(rDate, dutch: nl)
                out.append(EnrichedFactCard(tag: nl ? "Opname" : "Recording", source: "Genius",
                                            text: nl ? "Verschenen \(formatted)." : "Released \(formatted).",
                                            kind: "recording", url: gURL))
            }
            if !s.geniusWriters.isEmpty || !s.geniusProducers.isEmpty {
                var parts: [String] = []
                if !s.geniusWriters.isEmpty {
                    let w = s.geniusWriters.prefix(3).joined(separator: ", ")
                    parts.append(nl ? "Geschreven door \(w)" : "Written by \(w)")
                }
                if !s.geniusProducers.isEmpty {
                    let p = s.geniusProducers.prefix(3).joined(separator: ", ")
                    parts.append(nl ? "productie: \(p)" : "produced by \(p)")
                }
                out.append(EnrichedFactCard(tag: "Credits", source: "Genius",
                                            text: parts.joined(separator: "; ") + ".",
                                            kind: "credits", url: gURL))
            }
            if !s.geniusRelations.isEmpty {
                let formatted = s.geniusRelations.prefix(3).map { Self.formatRelation($0, dutch: nl) }
                out.append(EnrichedFactCard(tag: nl ? "Verband" : "Connections", source: "Genius",
                                            text: formatted.joined(separator: " · ") + ".",
                                            kind: "connections", url: gURL))
            }
        }

        if let alb = album {
            let rgURL = mbReleaseGroupURL
            let dcURL = discogsReleaseURL
            let dateStr = alb.firstReleaseDate.map { Self.formatDate($0, dutch: nl) }
            let annivPrefix = (alb.firstReleaseDate ?? song?.geniusReleaseDate)
                .flatMap { Self.releaseDayAnniversary($0, dutch: nl) } ?? ""
            if let num = alb.studioAlbumNumber, let total = alb.studioAlbumTotal, total >= num {
                let milestone: String
                if num == 1 {
                    milestone = nl
                        ? "het debuutalbum (1e van \(total) studioalbums)"
                        : "debut album — the 1st of \(total) studio albums"
                } else if num == total, total > 1, artist?.endYear != nil {
                    milestone = nl
                        ? "het laatste (\(num)e) studioalbum"
                        : "the final (\(Self.ordinal(num))) studio album"
                } else {
                    milestone = nl
                        ? "het \(num)e van \(total) studioalbums"
                        : "the \(Self.ordinal(num)) of \(total) studio albums"
                }
                let text: String
                if let dateStr {
                    text = nl
                        ? "\(annivPrefix)\(alb.albumTitle) was \(milestone) (verschenen \(dateStr))."
                        : "\(annivPrefix)\(alb.albumTitle) was \(milestone) (released \(dateStr))."
                } else {
                    text = "\(annivPrefix)\(alb.albumTitle) was \(milestone)."
                }
                out.append(EnrichedFactCard(tag: "Album", source: "MusicBrainz", text: text, kind: "album", url: rgURL))
            } else if let dateStr {
                out.append(EnrichedFactCard(tag: "Album", source: "MusicBrainz",
                                            text: nl
                                                ? "\(annivPrefix)\(alb.albumTitle) verscheen voor het eerst \(dateStr)."
                                                : "\(annivPrefix)\(alb.albumTitle) was first released \(dateStr).",
                                            kind: "album", url: rgURL))
            }

            let releaseLabel = DiscogsClient.realLabel(alb.discogsLabel)
            if releaseLabel != nil || !alb.discogsStyles.isEmpty {
                var parts: [String] = []
                if let label = releaseLabel {
                    let countrySuffix = alb.discogsCountry.map { " (\(Self.translatePlace($0, dutch: nl)))" } ?? ""
                    parts.append(nl ? "Uitgebracht op \(label)\(countrySuffix)" : "Released on \(label)\(countrySuffix)")
                }
                if !alb.discogsStyles.isEmpty {
                    let joined = alb.discogsStyles.prefix(3).joined(separator: ", ")
                    parts.append(nl ? "stijl: \(joined)" : "style: \(joined)")
                }
                out.append(EnrichedFactCard(tag: nl ? "Uitgave" : "Release", source: "Discogs",
                                            text: parts.joined(separator: ", ") + ".",
                                            kind: "release", url: dcURL))
            }
            if !alb.discogsCredits.isEmpty {
                let alreadyCredited = Set(
                    ((song?.geniusWriters ?? []) + (song?.geniusProducers ?? []))
                        .map { TrackIdentity.normalise($0) }
                        .filter { !$0.isEmpty }
                )
                let uniqueCredits = alb.discogsCredits.compactMap { entry -> String? in
                    let stripped = DiscogsClient.stripDisambiguationSuffix(entry)
                    if let colon = stripped.firstIndex(of: ":") {
                        let person = TrackIdentity.normalise(String(stripped[stripped.index(after: colon)...]))
                        if !person.isEmpty, alreadyCredited.contains(person) {
                            return nil
                        }
                    }
                    return Self.translateCreditEntry(stripped, dutch: nl)
                }
                if !uniqueCredits.isEmpty {
                    let joined = uniqueCredits.prefix(3).joined(separator: ", ")
                    out.append(EnrichedFactCard(tag: nl ? "Albumcredits" : "Album credits", source: "Discogs",
                                                text: "Credits: \(joined).",
                                                kind: "album_credits", url: dcURL))
                }
            }
        }

        if let members = artist?.members, !members.isEmpty {
            let label = (artist?.artistType == "Person")
                ? (nl ? "Bekend van" : "Member of")
                : (nl ? "Bandleden" : "Members")
            out.append(EnrichedFactCard(tag: nl ? "Bezetting" : "Line-up", source: "MusicBrainz",
                                        text: "\(label): \(members.prefix(4).joined(separator: ", ")).",
                                        kind: "lineup", url: mbArtistURL))
        }

        let rawMood = album?.audiodbMood ?? artist?.audiodbMood
        let localizedMood = rawMood.flatMap { $0.isEmpty ? nil : Self.translateMood($0, dutch: nl) }
        let rawStyle = album?.audiodbStyle ?? artist?.audiodbStyle
        let moodStyleParts = [localizedMood, rawStyle].compactMap { $0 }.filter { !$0.isEmpty }
        if !moodStyleParts.isEmpty, album?.discogsStyles.isEmpty ?? true {
            let joined = moodStyleParts.joined(separator: " · ")
            out.append(EnrichedFactCard(tag: nl ? "Sfeer & stijl" : "Mood & style", source: "TheAudioDB",
                                        text: nl ? "Sfeer & stijl: \(joined)." : "Mood & style: \(joined).",
                                        kind: "mood"))
        } else if let mood = localizedMood {
            out.append(EnrichedFactCard(tag: nl ? "Sfeer" : "Mood", source: "TheAudioDB",
                                        text: nl ? "Sfeer: \(mood)." : "Mood: \(mood).",
                                        kind: "mood"))
        }

        // Popularity (Last.fm or free Deezer fallback).
        let popTag = nl ? "Populariteit" : "Popularity"
        if let listeners = artist?.lastfmListeners, listeners > 0 {
            let count = Self.formatCount(listeners, dutch: nl)
            let line = listeners < 50_000
                ? (nl ? "Een minder bekende parel met \(count) luisteraars op Last.fm." : "A lesser-known gem with \(count) listeners on Last.fm.")
                : (nl ? "\(count) luisteraars op Last.fm." : "\(count) listeners on Last.fm.")
            out.append(EnrichedFactCard(tag: popTag, source: "Last.fm", text: line, kind: "popularity"))
        } else if let fans = artist?.deezerFans, fans > 0 {
            let count = Self.formatCount(fans, dutch: nl)
            let line = fans < 25_000
                ? (nl ? "Een minder bekende parel met \(count) fans op Deezer." : "A lesser-known gem with \(count) fans on Deezer.")
                : (nl ? "\(count) fans op Deezer." : "\(count) fans on Deezer.")
            out.append(EnrichedFactCard(tag: popTag, source: "Deezer", text: line, kind: "popularity"))
        }

        // Dedicated clickable card for similar artists found in the user's library.
        if !similarInLibrary.isEmpty {
            let peers = Self.humanList(similarInLibrary, lastJoin: nl ? " en " : " and ")
            let simSource: String = (artist?.lastfmListeners != nil) ? "Last.fm" : (artist?.deezerFans != nil ? "Deezer" : "RoonSage")
            out.append(EnrichedFactCard(tag: nl ? "Verwant in bibliotheek" : "Similar in library",
                                        source: simSource,
                                        text: nl ? "In jouw bibliotheek verwant aan \(peers)." : "In your library alongside \(peers).",
                                        kind: "similar",
                                        artists: similarInLibrary))
        }

        // Cross-connections inside the user's own collection (shared recording studio, producer, or mixer).
        for conn in crossConnections.prefix(2) where !conn.artists.isEmpty {
            let peers = Self.humanList(conn.artists, lastJoin: nl ? " en " : " and ")
            let text: String
            switch conn.kind {
            case "studio":
                text = nl
                    ? "Zelfde opnamestudio (\(conn.name)) als \(peers) in jouw bibliotheek."
                    : "Same recording studio (\(conn.name)) as \(peers) in your library."
            case "producer":
                text = nl
                    ? "Producer \(conn.name) werkte ook aan jouw muziek van \(peers)."
                    : "Producer \(conn.name) also worked on your music by \(peers)."
            default:
                text = nl
                    ? "\(conn.name) werkte ook aan jouw albums van \(peers)."
                    : "\(conn.name) also worked on your albums by \(peers)."
            }
            out.append(EnrichedFactCard(tag: nl ? "In jouw collectie" : "In your collection",
                                        source: "RoonSage",
                                        text: text,
                                        kind: "cross_link",
                                        artists: conn.artists))
        }

        return out
    }

    public func triviaCards(dutch nl: Bool) -> [EnrichedFactCard] {
        var out: [EnrichedFactCard] = []
        if let desc = GeniusClient.sanitizeDescription(song?.geniusDescription, maxChars: 1400) {
            let full = Self.compactTrivia(desc, maxChars: 1400)
            out.append(EnrichedFactCard(tag: nl ? "Verhaal" : "Song story", source: "Genius",
                                        text: Self.trimTrivia(full, maxChars: 360),
                                        kind: "story", url: geniusSongURL, fullText: full))
        }
        if let notes = DiscogsClient.cleanNotes(album?.discogsNotes, maxChars: 1400) {
            let full = Self.compactTrivia(notes, maxChars: 1400)
            out.append(EnrichedFactCard(tag: nl ? "Uitgavenotities" : "Release notes", source: "Discogs",
                                        text: Self.trimTrivia(full, maxChars: 360),
                                        kind: "notes", url: discogsReleaseURL, fullText: full))
        }
        if let albDesc = album?.audiodbDescription, !albDesc.isEmpty {
            let full = Self.compactTrivia(albDesc, maxChars: 1400)
            out.append(EnrichedFactCard(tag: nl ? "Over het album" : "About the album", source: "TheAudioDB",
                                        text: Self.trimTrivia(full, maxChars: 360),
                                        kind: "album", fullText: full))
        }
        let adbBio = nl ? (artist?.audiodbBioNL ?? artist?.audiodbBioEN) : (artist?.audiodbBioEN ?? artist?.audiodbBioNL)
        if let adbBio, !adbBio.isEmpty {
            let full = Self.compactTrivia(adbBio, maxChars: 1400)
            out.append(EnrichedFactCard(tag: nl ? "Biografie" : "Biography", source: "TheAudioDB",
                                        text: Self.trimTrivia(full, maxChars: 360),
                                        kind: "biography", fullText: full))
        }
        return out
    }

    private static func compactTrivia(_ text: String, maxChars: Int) -> String {
        let compact = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard compact.count > maxChars else { return compact }
        return trimTrivia(compact, maxChars: maxChars)
    }

    private static func trimTrivia(_ text: String, maxChars: Int) -> String {
        let compact = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard compact.count > maxChars else { return compact }
        let limit = compact.index(compact.startIndex, offsetBy: maxChars)
        let prefix = compact[..<limit]
        for marker in [". ", "! ", "? "] {
            if let range = prefix.range(of: marker, options: .backwards) {
                let candidate = String(prefix[..<range.lowerBound]) + marker.trimmingCharacters(in: .whitespaces)
                if candidate.count >= 60 { return candidate }
            }
        }
        if let space = prefix.lastIndex(of: " ") {
            return String(prefix[..<space]) + "…"
        }
        return String(prefix) + "…"
    }

    public func backgroundNotes(includeBio: Bool, dutch: Bool = false) -> [String] {
        var out = factSentences(dutch: dutch)
        if includeBio {
            if let desc = GeniusClient.sanitizeDescription(song?.geniusDescription, maxChars: 650) {
                out.append("Song story (Genius): \(desc)")
            }
            if let notes = DiscogsClient.cleanNotes(album?.discogsNotes, maxChars: 550) {
                out.append("Release notes: \(notes)")
            }
            if let albDesc = album?.audiodbDescription, !albDesc.isEmpty {
                out.append("Album description (TheAudioDB): \(Self.compactTrivia(albDesc, maxChars: 650))")
            }
            let adbBio = dutch ? (artist?.audiodbBioNL ?? artist?.audiodbBioEN) : (artist?.audiodbBioEN ?? artist?.audiodbBioNL)
            if let adbBio, !adbBio.isEmpty {
                out.append("Artist bio (TheAudioDB): \(Self.compactTrivia(adbBio, maxChars: 650))")
            }
            if let bio = artist?.lastfmBio, !bio.isEmpty {
                out.append("Last.fm bio: \(Self.compactTrivia(bio, maxChars: 650))")
            }
        }
        return out
    }

    private static func formatCount(_ n: Int, dutch nl: Bool) -> String {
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

    static func translateMood(_ raw: String, dutch nl: Bool) -> String {
        guard nl else { return raw }
        let map: [String: String] = [
            "good natured": "Gemoedelijk", "happy": "Vrolijk", "energetic": "Energiek",
            "gritty": "Rauw", "excitable": "Opzwepend", "dreamy": "Dromerig",
            "relaxed": "Ontspannen", "rousing": "Meeslepend", "passionate": "Gepassioneerd",
            "cheerful": "Opgewekt", "quirky": "Eigenzinnig", "gentle": "Zacht",
            "moody": "Sfeervol & donker", "enlightened": "Verhelderend", "carefree": "Zorgeloos",
            "in love": "Verliefd", "bittersweet": "Bitterzoet", "angry": "Fel",
            "smooth": "Soepel", "high": "Euforisch", "reflective": "Beschouwend",
            "intense": "Intens", "epic": "Episch", "philosophical": "Filosofisch",
            "poignant": "Aangrijpend", "hypnotic": "Hypnotisch", "intimate": "Intiem",
            "fun": "Speels", "weird": "Bizar", "confrontational": "Confronterend",
            "political": "Politiek", "sophisticated": "Verfijnd", "sad": "Weemoedig",
            "boisterous": "Uitbundig", "troubled": "Onrustig", "party": "Feestelijk",
            "provocative": "Uitdagend", "needy": "Kwetsbaar", "theatrical": "Theatraal",
            "trippy": "Psychedelisch", "melancholic": "Melancholisch", "calm": "Kalm",
            "dark": "Donker", "uplifting": "Opbeurend", "romantic": "Romantisch",
            "nostalgic": "Nostalgisch", "aggressive": "Agressief", "mellow": "Zwoel",
            "wistful": "Mijmerend", "playful": "Speels", "spiritual": "Spiritueel",
            "anxious": "Onrustig", "earnest": "Oprecht", "warm": "Warm",
        ]
        return map[raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] ?? raw
    }

    static func translateCreditEntry(_ raw: String, dutch nl: Bool) -> String {
        let stripped = DiscogsClient.stripDisambiguationSuffix(raw)
        guard nl, let colon = stripped.firstIndex(of: ":") else { return stripped }
        let roleRaw = stripped[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
        let name = stripped[stripped.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
        let roleMap: [String: String] = [
            "producer": "Productie",
            "producer [produced by]": "Productie",
            "co-producer": "Co-productie",
            "executive-producer": "Uitvoerend producent",
            "compilation producer": "Samenstelling",
            "mixed by": "Mix",
            "mixed by [assistant]": "Assistent-mix",
            "mixed by [assisted by]": "Assistent-mix",
            "recorded by": "Opname",
            "recorded by, mixed by": "Opname & mix",
            "mixed by, mastered by": "Mix & mastering",
            "mastered by": "Mastering",
            "written-by": "Tekst & muziek",
            "written-by, producer": "Geschreven & geproduceerd door",
            "engineer": "Geluidstechniek",
            "engineer [engineered by]": "Geluidstechniek",
            "engineer [assistant]": "Assistent-technicus",
            "engineer [assistant engineer]": "Assistent-technicus",
            "engineer [assistant engineers]": "Assistent-technicus",
            "engineer [assisted by]": "Assistent-technicus",
            "engineer [second]": "Assistent-technicus",
            "engineer [additional]": "Aanvullende techniek",
            "engineer [additional engineering]": "Aanvullende techniek",
            "engineer [additional engineering by]": "Aanvullende techniek",
            "engineer [recording]": "Opnametechnicus",
            "engineer [recording engineer]": "Opnametechnicus",
            "producer, mixed by": "Productie & mix",
            "producer, engineer": "Productie & techniek",
            "engineer, mixed by": "Techniek & mix",
            "arranged by, producer": "Arrangement & productie",
            "producer, arranged by": "Arrangement & productie",
        ]
        let translated = roleMap[roleRaw.lowercased()] ?? roleRaw
        return "\(translated): \(name)"
    }

    static func translatePlace(_ raw: String, dutch nl: Bool) -> String {
        guard nl else { return raw }
        let map: [String: String] = [
            "us": "VS", "usa": "VS", "united states": "VS",
            "uk": "VK", "united kingdom": "VK", "gb": "VK",
            "europe": "Europa", "uk & europe": "VK & Europa", "uk, europe & us": "VK, Europa & VS",
            "germany": "Duitsland", "de": "Duitsland",
            "france": "Frankrijk", "fr": "Frankrijk",
            "netherlands": "Nederland", "nl": "Nederland",
            "belgium": "België", "be": "België",
            "italy": "Italië", "it": "Italië",
            "spain": "Spanje", "es": "Spanje",
            "sweden": "Zweden", "se": "Zweden",
            "norway": "Noorwegen", "no": "Noorwegen",
            "denmark": "Denemarken", "dk": "Denemarken",
            "switzerland": "Zwitserland", "ch": "Zwitserland",
            "austria": "Oostenrijk", "at": "Oostenrijk",
            "australia": "Australië", "au": "Australië",
            "canada": "Canada", "ireland": "Ierland", "japan": "Japan",
            "worldwide": "Wereldwijd",
            "london": "Londen", "paris": "Parijs", "berlin": "Berlijn",
            "vienna": "Wenen", "brussels": "Brussel", "copenhagen": "Kopenhagen",
            "lisbon": "Lissabon", "athens": "Athene", "rome": "Rome",
        ]
        return map[raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] ?? raw
    }

    private static func formatRelation(_ raw: String, dutch nl: Bool) -> String {
        guard nl else { return raw }
        var out = raw
        let prefixes: [(String, String)] = [
            ("Samples: ", "Samplet: "),
            ("Sampled in: ", "Gesampled in: "),
            ("Covered by: ", "Gecoverd door: "),
            ("Cover of: ", "Cover van: "),
            ("Interpolates: ", "Interpoleert: "),
            ("Interpolated in: ", "Geïnterpoleerd in: "),
        ]
        for (en, nlPrefix) in prefixes where out.hasPrefix(en) {
            out = nlPrefix + out.dropFirst(en.count)
            break
        }
        return out.replacingOccurrences(of: " by ", with: " door ")
    }

    private static func parseReleaseDateParts(_ raw: String) -> (year: Int, month: Int?, day: Int?)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let isoParts = trimmed.split(separator: "-").compactMap { Int($0) }
        if !isoParts.isEmpty, isoParts[0] >= 1900, isoParts[0] <= 2100 {
            let month = isoParts.count >= 2 && (1...12).contains(isoParts[1]) ? isoParts[1] : nil
            let day = isoParts.count >= 3 && (1...31).contains(isoParts[2]) ? isoParts[2] : nil
            return (isoParts[0], month, day)
        }
        let enMonths = [
            "january", "february", "march", "april", "may", "june",
            "july", "august", "september", "october", "november", "december",
        ]
        let lower = trimmed.lowercased()
        for (idx, mName) in enMonths.enumerated() where lower.hasPrefix(mName + " ") {
            let rest = trimmed.dropFirst(mName.count + 1)
                .replacingOccurrences(of: ",", with: "")
                .split(whereSeparator: \.isWhitespace)
                .compactMap { Int($0) }
            if rest.count == 2, (1...31).contains(rest[0]), (1900...2100).contains(rest[1]) {
                return (rest[1], idx + 1, rest[0])
            }
            if rest.count == 1, (1900...2100).contains(rest[0]) {
                return (rest[0], idx + 1, nil)
            }
        }
        return nil
    }

    private static func releaseDayAnniversary(_ raw: String, dutch nl: Bool, now: Date = Date()) -> String? {
        guard let parsed = parseReleaseDateParts(raw), let month = parsed.month, let day = parsed.day else { return nil }
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month, .day], from: now)
        guard comps.month == month, comps.day == day, let todayYear = comps.year, parsed.year < todayYear else { return nil }
        let years = todayYear - parsed.year
        return nl
            ? "Op deze dag uitgebracht, precies \(years) jaar geleden! "
            : "Released on this exact day \(years) years ago! "
    }

    private static func formatDate(_ raw: String, dutch nl: Bool) -> String {
        guard let parsed = parseReleaseDateParts(raw) else { return raw }
        let nlMonths = ["januari", "februari", "maart", "april", "mei", "juni",
                        "juli", "augustus", "september", "oktober", "november", "december"]
        let enMonths = ["January", "February", "March", "April", "May", "June",
                        "July", "August", "September", "October", "November", "December"]
        if let month = parsed.month {
            let mName = nl ? nlMonths[month - 1] : enMonths[month - 1]
            if let day = parsed.day {
                return nl ? "op \(day) \(mName) \(parsed.year)" : "on \(mName) \(day), \(parsed.year)"
            }
            return "in \(mName) \(parsed.year)"
        }
        return "in \(parsed.year)"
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
                lastfmFetchedAt: r["lastfm_fetched_at"],
                deezerFans: r["deezer_fans"],
                deezerSimilar: Self.decodeStringList(r["deezer_similar_json"]),
                deezerFetchedAt: r["deezer_fetched_at"],
                audiodbStyle: r["audiodb_style"],
                audiodbMood: r["audiodb_mood"],
                audiodbLabel: r["audiodb_label"],
                audiodbBioNL: r["audiodb_bio_nl"],
                audiodbBioEN: r["audiodb_bio_en"],
                audiodbFetchedAt: r["audiodb_fetched_at"]
            )
        }
        return result.flatMap { $0 }
    }

    /// Upserts artist enrichment, preserving columns belonging to whichever source was not refreshed.
    public func upsertArtistEnrichment(_ e: ArtistEnrichment) async {
        guard !e.artistKey.isEmpty else { return }
        let membersJSON = Self.encodeStringList(e.members)
        let similarJSON = Self.encodeStringList(e.similar)
        let dzSimilarJSON = Self.encodeStringList(e.deezerSimilar)
        await writeEnrichment { db in
            try db.execute(sql: """
                INSERT INTO artist_enrichment (
                    artist_key, artist_name, mbid, country, area, artist_type,
                    begin_year, end_year, disambiguation, members_json, studio_album_count,
                    lastfm_listeners, lastfm_bio, similar_json, mb_fetched_at, lastfm_fetched_at,
                    deezer_fans, deezer_similar_json, deezer_fetched_at,
                    audiodb_style, audiodb_mood, audiodb_label, audiodb_bio_nl, audiodb_bio_en, audiodb_fetched_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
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
                    lastfm_fetched_at = COALESCE(excluded.lastfm_fetched_at, artist_enrichment.lastfm_fetched_at),
                    deezer_fans = COALESCE(excluded.deezer_fans, artist_enrichment.deezer_fans),
                    deezer_similar_json = COALESCE(excluded.deezer_similar_json, artist_enrichment.deezer_similar_json),
                    deezer_fetched_at = COALESCE(excluded.deezer_fetched_at, artist_enrichment.deezer_fetched_at),
                    audiodb_style = COALESCE(excluded.audiodb_style, artist_enrichment.audiodb_style),
                    audiodb_mood = COALESCE(excluded.audiodb_mood, artist_enrichment.audiodb_mood),
                    audiodb_label = COALESCE(excluded.audiodb_label, artist_enrichment.audiodb_label),
                    audiodb_bio_nl = COALESCE(excluded.audiodb_bio_nl, artist_enrichment.audiodb_bio_nl),
                    audiodb_bio_en = COALESCE(excluded.audiodb_bio_en, artist_enrichment.audiodb_bio_en),
                    audiodb_fetched_at = COALESCE(excluded.audiodb_fetched_at, artist_enrichment.audiodb_fetched_at)
                """, arguments: [
                    e.artistKey, e.artistName, e.mbid, e.country, e.area, e.artistType,
                    e.beginYear, e.endYear, e.disambiguation, membersJSON, e.studioAlbumCount,
                    e.lastfmListeners, e.lastfmBio, similarJSON, e.mbFetchedAt, e.lastfmFetchedAt,
                    e.deezerFans, dzSimilarJSON, e.deezerFetchedAt,
                    e.audiodbStyle, e.audiodbMood, e.audiodbLabel, e.audiodbBioNL, e.audiodbBioEN, e.audiodbFetchedAt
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
                discogsFetchedAt: r["discogs_fetched_at"],
                audiodbStyle: r["audiodb_style"],
                audiodbMood: r["audiodb_mood"],
                audiodbLabel: r["audiodb_label"],
                audiodbDescription: r["audiodb_description"],
                audiodbFetchedAt: r["audiodb_fetched_at"]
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
                    mb_fetched_at, discogs_fetched_at,
                    audiodb_style, audiodb_mood, audiodb_label, audiodb_description, audiodb_fetched_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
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
                    discogs_fetched_at = COALESCE(excluded.discogs_fetched_at, album_enrichment.discogs_fetched_at),
                    audiodb_style = COALESCE(excluded.audiodb_style, album_enrichment.audiodb_style),
                    audiodb_mood = COALESCE(excluded.audiodb_mood, album_enrichment.audiodb_mood),
                    audiodb_label = COALESCE(excluded.audiodb_label, album_enrichment.audiodb_label),
                    audiodb_description = COALESCE(excluded.audiodb_description, album_enrichment.audiodb_description),
                    audiodb_fetched_at = COALESCE(excluded.audiodb_fetched_at, album_enrichment.audiodb_fetched_at)
                """, arguments: [
                    e.albumKey, e.artistName, e.albumTitle, e.firstReleaseDate,
                    e.studioAlbumNumber, e.studioAlbumTotal, e.mbReleaseGroupMBID,
                    e.discogsReleaseID, e.discogsLabel, e.discogsCountry,
                    stylesJSON, creditsJSON, e.discogsNotes,
                    e.mbFetchedAt, e.discogsFetchedAt,
                    e.audiodbStyle, e.audiodbMood, e.audiodbLabel, e.audiodbDescription, e.audiodbFetchedAt
                ])
        }
    }

    public func songEnrichment(songKey: String) async -> SongEnrichment? {
        guard !songKey.isEmpty else { return nil }
        let result: SongEnrichment?? = await readEnrichment { db -> SongEnrichment? in
            guard let r = try Row.fetchOne(db, sql: "SELECT * FROM song_enrichment WHERE song_key = ?", arguments: [songKey]) else {
                return nil
            }
            return SongEnrichment(
                songKey: r["song_key"],
                artistName: r["artist_name"],
                songTitle: r["song_title"],
                geniusSongID: r["genius_song_id"],
                geniusDescription: r["genius_description"],
                geniusReleaseDate: r["genius_release_date"],
                geniusRecordingLocation: r["genius_recording_location"],
                geniusProducers: Self.decodeStringList(r["genius_producers_json"]),
                geniusWriters: Self.decodeStringList(r["genius_writers_json"]),
                geniusRelations: Self.decodeStringList(r["genius_relations_json"]),
                geniusFetchedAt: r["genius_fetched_at"]
            )
        }
        return result.flatMap { $0 }
    }

    public func upsertSongEnrichment(_ e: SongEnrichment) async {
        guard !e.songKey.isEmpty else { return }
        let producersJSON = Self.encodeStringList(e.geniusProducers)
        let writersJSON = Self.encodeStringList(e.geniusWriters)
        let relationsJSON = Self.encodeStringList(e.geniusRelations)
        await writeEnrichment { db in
            try db.execute(sql: """
                INSERT INTO song_enrichment (
                    song_key, artist_name, song_title, genius_song_id, genius_description,
                    genius_release_date, genius_recording_location, genius_producers_json,
                    genius_writers_json, genius_relations_json, genius_fetched_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(song_key) DO UPDATE SET
                    artist_name = excluded.artist_name,
                    song_title = excluded.song_title,
                    genius_song_id = COALESCE(excluded.genius_song_id, song_enrichment.genius_song_id),
                    genius_description = COALESCE(excluded.genius_description, song_enrichment.genius_description),
                    genius_release_date = COALESCE(excluded.genius_release_date, song_enrichment.genius_release_date),
                    genius_recording_location = COALESCE(excluded.genius_recording_location, song_enrichment.genius_recording_location),
                    genius_producers_json = COALESCE(excluded.genius_producers_json, song_enrichment.genius_producers_json),
                    genius_writers_json = COALESCE(excluded.genius_writers_json, song_enrichment.genius_writers_json),
                    genius_relations_json = COALESCE(excluded.genius_relations_json, song_enrichment.genius_relations_json),
                    genius_fetched_at = COALESCE(excluded.genius_fetched_at, song_enrichment.genius_fetched_at)
                """, arguments: [
                    e.songKey, e.artistName, e.songTitle, e.geniusSongID, e.geniusDescription,
                    e.geniusReleaseDate, e.geniusRecordingLocation, producersJSON,
                    writersJSON, relationsJSON, e.geniusFetchedAt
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

    public func enrichmentSummaryCounts() async -> (artists: Int, albums: Int, songs: Int, dataBytes: Int64) {
        await readEnrichment { db in
            let a = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM artist_enrichment") ?? 0
            let b = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM album_enrichment") ?? 0
            let s = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM song_enrichment") ?? 0
            let bytes = Self.enrichmentDataBytes(in: db)
            return (a, b, s, bytes)
        } ?? (0, 0, 0, 0)
    }

    private static func enrichmentDataBytes(in db: Database) -> Int64 {
        let dedicatedTables = ["artist_enrichment", "album_enrichment", "song_enrichment"]
        // Prefer SQLite dbstat page sizes (actual disk footprint inside library.db or enrichment.db).
        let dedicatedSQL = """
            SELECT COALESCE(SUM(pgsize), 0) FROM dbstat
            WHERE name IN ('artist_enrichment', 'album_enrichment', 'song_enrichment')
            """
        if let dedicatedPages = try? Int64.fetchOne(db, sql: dedicatedSQL) {
            let nonDJCount = (try? Int.fetchOne(db, sql: "SELECT COUNT(*) FROM editorial_cache WHERE entity_type NOT LIKE 'dj_%'")) ?? 0
            let wikiBytes: Int64
            if nonDJCount == 0 {
                wikiBytes = (try? Int64.fetchOne(db, sql: "SELECT COALESCE(SUM(pgsize), 0) FROM dbstat WHERE name = 'editorial_cache'")) ?? 0
            } else {
                wikiBytes = Self.payloadBytes(in: db, table: "editorial_cache", whereClause: "WHERE entity_type LIKE 'dj_%'")
            }
            return dedicatedPages + wikiBytes
        }
        var total: Int64 = 0
        for table in dedicatedTables {
            total += Self.payloadBytes(in: db, table: table, whereClause: "")
        }
        total += Self.payloadBytes(in: db, table: "editorial_cache", whereClause: "WHERE entity_type LIKE 'dj_%'")
        return total
    }

    private static func payloadBytes(in db: Database, table: String, whereClause: String) -> Int64 {
        guard let rows = try? Row.fetchAll(db, sql: "PRAGMA table_info(\(table))") else { return 0 }
        let cols: [String] = rows.compactMap { $0["name"] }
        guard !cols.isEmpty else { return 0 }
        let expr = cols.map { "COALESCE(LENGTH(CAST(\($0) AS BLOB)), 0)" }.joined(separator: " + ")
        return (try? Int64.fetchOne(db, sql: "SELECT COALESCE(SUM(\(expr)), 0) FROM \(table) \(whereClause)")) ?? 0
    }

    public func enrichmentOverview() async -> EnrichmentOverview {
        var out = await readEnrichment { db -> EnrichmentOverview in
            var stats = EnrichmentOverview()
            stats.artistsEnriched = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM artist_enrichment") ?? 0
            stats.albumsEnriched = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM album_enrichment") ?? 0
            stats.songsEnriched = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM song_enrichment") ?? 0
            stats.mbArtists = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM artist_enrichment WHERE mbid IS NOT NULL AND mbid != ''") ?? 0
            stats.mbAlbums = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM album_enrichment WHERE mb_rg_mbid IS NOT NULL AND mb_rg_mbid != ''") ?? 0
            stats.discogsAlbums = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM album_enrichment WHERE discogs_release_id IS NOT NULL") ?? 0
            stats.lastfmArtists = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM artist_enrichment WHERE lastfm_listeners IS NOT NULL") ?? 0
            stats.deezerArtists = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM artist_enrichment WHERE deezer_fans IS NOT NULL") ?? 0
            stats.audiodbArtists = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM artist_enrichment WHERE audiodb_fetched_at IS NOT NULL AND (audiodb_bio_nl IS NOT NULL OR audiodb_bio_en IS NOT NULL OR audiodb_style IS NOT NULL)") ?? 0
            stats.audiodbAlbums = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM album_enrichment WHERE audiodb_fetched_at IS NOT NULL AND (audiodb_description IS NOT NULL OR audiodb_style IS NOT NULL)") ?? 0
            stats.geniusSongs = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM song_enrichment WHERE genius_song_id IS NOT NULL") ?? 0
            stats.wikiEntries = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM editorial_cache WHERE entity_type LIKE 'dj_%' AND entity_type != 'dj_tr_nl' AND body IS NOT NULL") ?? 0
            stats.translationsNL = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM editorial_cache WHERE entity_type = 'dj_tr_nl' AND body IS NOT NULL") ?? 0
            stats.dataBytes = Self.enrichmentDataBytes(in: db)
            return stats
        } ?? EnrichmentOverview()

        let totals = (try? await pool.read { db -> (Int, Int, Int) in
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
            let songsTotal = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM (
                    SELECT 1 FROM tracks
                    WHERE artist IS NOT NULL AND artist != '' AND LOWER(artist) != 'various artists'
                      AND title IS NOT NULL AND title != ''
                    GROUP BY LOWER(artist), LOWER(title)
                )
                """) ?? 0
            return (artistsTotal, albumsTotal, songsTotal)
        }) ?? (0, 0, 0)
        out.artistsTotal = totals.0
        out.albumsTotal = totals.1
        out.songsTotal = totals.2
        return out
    }

    /// Returns up to 3 candidate artist names that exist in the user's library.
    public func matchingArtistsInLibrary(_ names: [String]) async -> [String] {
        let trimmed = names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !trimmed.isEmpty else { return [] }
        return (try? await pool.read { db in
            var found: [String] = []
            var seen = Set<String>()
            for name in trimmed {
                if let hit = try String.fetchOne(db, sql: """
                    SELECT artist FROM tracks WHERE artist = ? COLLATE NOCASE LIMIT 1
                    """, arguments: [name]),
                   seen.insert(hit.lowercased()).inserted {
                    found.append(hit)
                    if found.count >= 3 { break }
                }
            }
            return found
        }) ?? []
    }

    /// Finds other artists in the user's library sharing the same recording studio, producer, or mixer.
    public func libraryCrossConnections(
        artist: String,
        recordingLocation: String?,
        producers: [String],
        credits: [String]
    ) async -> [LibraryCrossConnection] {
        let selfPrimary = TrackIdentity.normalise(TrackIdentity.primaryArtist(artist))
        guard !selfPrimary.isEmpty else { return [] }

        var rawCandidates: [(kind: String, name: String, artists: [String])] = []

        // 1. Shared recording studio (from Genius recording location)
        if let rawLoc = recordingLocation, !rawLoc.isEmpty {
            let firstSeg = rawLoc.split(whereSeparator: { ";,(".contains($0) }).first.map(String.init) ?? rawLoc
            let studio = firstSeg.trimmingCharacters(in: .whitespacesAndNewlines)
            let genericPlaces: Set<String> = [
                "studio", "studios", "home", "home studio", "london", "new york", "los angeles",
                "paris", "berlin", "nashville", "chicago", "uk", "us", "usa", "england", "california",
            ]
            if studio.count >= 6, !genericPlaces.contains(studio.lowercased()) {
                let pattern = "%\(studio.lowercased())%"
                let peers = await readEnrichment { db -> [String] in
                    try String.fetchAll(db, sql: """
                        SELECT DISTINCT artist_name FROM song_enrichment
                        WHERE LOWER(genius_recording_location) LIKE ?
                        LIMIT 20
                        """, arguments: [pattern])
                } ?? []
                let other = peers.filter { TrackIdentity.normalise(TrackIdentity.primaryArtist($0)) != selfPrimary }
                if !other.isEmpty {
                    let owned = await matchingArtistsInLibrary(other)
                    if !owned.isEmpty {
                        rawCandidates.append((kind: "studio", name: studio, artists: owned))
                    }
                }
            }
        }

        // 2. Shared producer (Genius) or mixer/producer (Discogs)
        var seenPeople = Set<String>()
        var peopleToCheck: [(kind: String, name: String)] = []
        for p in producers.prefix(2) {
            let clean = DiscogsClient.stripDisambiguationSuffix(p)
            let norm = TrackIdentity.normalise(clean)
            if clean.count >= 5, norm != selfPrimary, seenPeople.insert(norm).inserted {
                peopleToCheck.append((kind: "producer", name: clean))
            }
        }
        for c in credits.prefix(5) {
            let stripped = DiscogsClient.stripDisambiguationSuffix(c)
            guard let colon = stripped.firstIndex(of: ":") else { continue }
            let role = stripped[..<colon].lowercased()
            guard role.contains("mix") || role.contains("producer") else { continue }
            let name = stripped[stripped.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            let norm = TrackIdentity.normalise(name)
            if name.count >= 5, norm != selfPrimary, seenPeople.insert(norm).inserted {
                peopleToCheck.append((kind: role.contains("mix") ? "mixer" : "producer", name: name))
            }
        }

        for person in peopleToCheck.prefix(3) {
            let pattern = "%\(person.name.lowercased())%"
            let peers = await readEnrichment { db -> [String] in
                let fromSongs = try String.fetchAll(db, sql: """
                    SELECT DISTINCT artist_name FROM song_enrichment
                    WHERE LOWER(genius_producers_json) LIKE ?
                    LIMIT 15
                    """, arguments: [pattern])
                let fromAlbums = try String.fetchAll(db, sql: """
                    SELECT DISTINCT artist_name FROM album_enrichment
                    WHERE LOWER(discogs_credits_json) LIKE ?
                    LIMIT 15
                    """, arguments: [pattern])
                return fromSongs + fromAlbums
            } ?? []
            let other = peers.filter { TrackIdentity.normalise(TrackIdentity.primaryArtist($0)) != selfPrimary }
            if !other.isEmpty {
                let owned = await matchingArtistsInLibrary(other)
                if !owned.isEmpty {
                    rawCandidates.append((kind: person.kind, name: person.name, artists: owned))
                    if rawCandidates.count >= 2 { break }
                }
            }
        }

        return rawCandidates.prefix(2).map {
            LibraryCrossConnection(kind: $0.kind, name: $0.name, artists: $0.artists)
        }
    }

    /// Aggregates studios, producers, and mixers across an artist's enriched songs and albums,
    /// returning other artists owned in the library who share them.
    public func artistCrossConnections(artist: String, limit: Int = 3) async -> [LibraryCrossConnection] {
        let trimmed = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }
        let gathered = await readEnrichment { db -> (locations: [String], producers: [String], credits: [String]) in
            let songRows = try Row.fetchAll(db, sql: """
                SELECT DISTINCT genius_recording_location, genius_producers_json
                FROM song_enrichment
                WHERE LOWER(artist_name) = LOWER(?)
                LIMIT 25
                """, arguments: [trimmed])
            let albumRows = try Row.fetchAll(db, sql: """
                SELECT DISTINCT discogs_credits_json
                FROM album_enrichment
                WHERE LOWER(artist_name) = LOWER(?)
                LIMIT 20
                """, arguments: [trimmed])
            let decoder = JSONDecoder()
            var locations: [String] = []
            var producers: [String] = []
            var credits: [String] = []
            for row in songRows {
                if let loc = row["genius_recording_location"] as String?, !loc.isEmpty { locations.append(loc) }
                if let pj = row["genius_producers_json"] as String?,
                   let arr = try? decoder.decode([String].self, from: Data(pj.utf8)) {
                    producers.append(contentsOf: arr)
                }
            }
            for row in albumRows {
                if let cj = row["discogs_credits_json"] as String?,
                   let arr = try? decoder.decode([String].self, from: Data(cj.utf8)) {
                    credits.append(contentsOf: arr)
                }
            }
            return (locations, producers, credits)
        }
        guard let gathered else { return [] }

        var found: [LibraryCrossConnection] = []
        var seen = Set<String>()
        for loc in gathered.locations {
            let hits = await libraryCrossConnections(artist: trimmed, recordingLocation: loc, producers: [], credits: [])
            for h in hits where seen.insert("\(h.kind)|\(h.name.lowercased())").inserted {
                found.append(h)
                if found.count >= limit { return found }
            }
        }
        let creditHits = await libraryCrossConnections(
            artist: trimmed,
            recordingLocation: nil,
            producers: gathered.producers,
            credits: gathered.credits
        )
        for h in creditHits where seen.insert("\(h.kind)|\(h.name.lowercased())").inserted {
            found.append(h)
            if found.count >= limit { return found }
        }
        return found
    }

    /// Picks up to `limit` untranslated English enrichment texts (prioritized by play count) for background
    /// Apple Intelligence translation into `editorial_cache` (`dj_tr_nl`).
    func untranslatedEnrichmentTexts(limit: Int) async -> [String] {
        guard limit > 0 else { return [] }
        let existingKeys: Set<String> = await readEnrichment { db -> Set<String> in
            let rows = try String.fetchAll(db, sql: """
                SELECT entity_key FROM editorial_cache
                WHERE entity_type = 'dj_tr_nl' AND body IS NOT NULL AND body != ''
                """)
            return Set(rows)
        } ?? []

        let topArtists: [String] = (try? await pool.read { db in
            try String.fetchAll(db, sql: """
                SELECT LOWER(artist) AS a FROM listening_history
                WHERE artist IS NOT NULL AND artist != ''
                GROUP BY LOWER(artist)
                ORDER BY COUNT(*) DESC
                LIMIT 250
                """)
        }) ?? []
        let priorityRank = Dictionary(topArtists.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })

        let candidates: [(rank: Int, text: String)] = await readEnrichment { db -> [(Int, String)] in
            var pool: [(Int, String)] = []
            for r in try Row.fetchAll(db, sql: """
                SELECT artist_name, genius_description FROM song_enrichment
                WHERE genius_description IS NOT NULL AND LENGTH(genius_description) >= 35
                LIMIT 400
                """) {
                if let raw = r["genius_description"] as String?,
                   let clean = GeniusClient.sanitizeDescription(raw, maxChars: 1400) {
                    let a = ((r["artist_name"] as String?) ?? "").lowercased()
                    pool.append((priorityRank[a] ?? 1000, clean))
                }
            }
            for r in try Row.fetchAll(db, sql: """
                SELECT artist_name, audiodb_description, discogs_notes FROM album_enrichment
                WHERE (audiodb_description IS NOT NULL AND LENGTH(audiodb_description) >= 35)
                   OR (discogs_notes IS NOT NULL AND LENGTH(discogs_notes) >= 35)
                LIMIT 400
                """) {
                let a = ((r["artist_name"] as String?) ?? "").lowercased()
                let rank = (priorityRank[a] ?? 1000) + 1
                if let desc = r["audiodb_description"] as String?, desc.count >= 35 {
                    pool.append((rank, desc))
                }
                if let notes = r["discogs_notes"] as String?,
                   let clean = DiscogsClient.cleanNotes(notes, maxChars: 1200) {
                    pool.append((rank + 2, clean))
                }
            }
            for r in try Row.fetchAll(db, sql: """
                SELECT artist_name, audiodb_bio_en FROM artist_enrichment
                WHERE audiodb_bio_en IS NOT NULL AND LENGTH(audiodb_bio_en) >= 35
                  AND (audiodb_bio_nl IS NULL OR audiodb_bio_nl = '')
                LIMIT 300
                """) {
                if let bio = r["audiodb_bio_en"] as String? {
                    let a = ((r["artist_name"] as String?) ?? "").lowercased()
                    pool.append(((priorityRank[a] ?? 1000) + 1, bio))
                }
            }
            return pool
        } ?? []

        var out: [String] = []
        var seen = existingKeys
        for item in candidates.sorted(by: { $0.rank < $1.rank }) {
            let compact = item.text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
            guard compact.count >= 25, !EditorialTranslator.isDutch(compact) else { continue }
            let key = EditorialTranslator.cacheKey(for: compact)
            if seen.insert(key).inserted {
                out.append(compact)
                if out.count >= limit { break }
            }
        }
        return out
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
        let wantDeezer = config.deezerEnabled
        let wantAudioDB = config.audioDBEnabled
        let wantWiki = config.wikipediaEnabled
        let wikiKind = dutch ? "nl" : "en"

        guard wantMB || wantDiscogs || wantLastfm || wantDeezer || wantAudioDB || wantWiki else { return [] }

        struct ArtistTimestamps: Sendable { let mb, lf, dz, adb: String? }
        struct AlbumTimestamps: Sendable { let mb, dc, adb: String? }

        let caches = await readEnrichment { db -> ([String: ArtistTimestamps], [String: AlbumTimestamps], [String: String]) in
            var artistCache: [String: ArtistTimestamps] = [:]
            for r in try Row.fetchAll(db, sql: "SELECT artist_key, mb_fetched_at, lastfm_fetched_at, deezer_fetched_at, audiodb_fetched_at FROM artist_enrichment") {
                if let k = r["artist_key"] as String? {
                    artistCache[k] = ArtistTimestamps(mb: r["mb_fetched_at"], lf: r["lastfm_fetched_at"], dz: r["deezer_fetched_at"], adb: r["audiodb_fetched_at"])
                }
            }
            var albumCache: [String: AlbumTimestamps] = [:]
            for r in try Row.fetchAll(db, sql: "SELECT album_key, mb_fetched_at, discogs_fetched_at, audiodb_fetched_at FROM album_enrichment") {
                if let k = r["album_key"] as String? {
                    albumCache[k] = AlbumTimestamps(mb: r["mb_fetched_at"], dc: r["discogs_fetched_at"], adb: r["audiodb_fetched_at"])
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
                let needsMB = wantMB && (!LibraryEnricher.isFresh(aRow?.mb, cutoff: cutoff)
                                         || !LibraryEnricher.isFresh(bRow?.mb, cutoff: cutoff))
                let needsLastfm = wantLastfm && !LibraryEnricher.isFresh(aRow?.lf, cutoff: cutoff)
                let needsDiscogs = wantDiscogs && !LibraryEnricher.isFresh(bRow?.dc, cutoff: cutoff)
                let needsDeezer = wantDeezer && !LibraryEnricher.isFresh(aRow?.dz, cutoff: cutoff)
                let needsAudioDB = wantAudioDB && (!LibraryEnricher.isFresh(aRow?.adb, cutoff: cutoff)
                                                   || !LibraryEnricher.isFresh(bRow?.adb, cutoff: cutoff))
                let needsWiki = wantWiki && !LibraryEnricher.isFresh(wikiArtistCache[primary.lowercased()], cutoff: cutoff)
                if needsMB || needsLastfm || needsDiscogs || needsDeezer || needsAudioDB || needsWiki {
                    out.append((artist, album))
                    if out.count >= limit { break }
                }
            }
            return out
        }) ?? []
    }

    /// Picks distinct songs missing or stale in `song_enrichment` for Genius background enrichment,
    /// ordered by play count. Uses no row cap when `config.scope == .all`, and top 500 for `.favorites`.
    func topUnenrichedSongs(config: EnrichmentConfig, limit: Int) async -> [(artist: String, album: String, title: String)] {
        guard config.geniusEnabled && EnrichmentConfig.hasGeniusToken, limit > 0 else { return [] }
        let cutoff: String? = config.ttlDays > 0
            ? Self.isoFormatter.string(from: Date().addingTimeInterval(-Double(config.ttlDays) * 86_400))
            : nil
        let songCache = await readEnrichment { db -> [String: String] in
            var map: [String: String] = [:]
            for r in try Row.fetchAll(db, sql: "SELECT song_key, genius_fetched_at FROM song_enrichment WHERE genius_fetched_at IS NOT NULL") {
                if let k = r["song_key"] as String?, let ts = r["genius_fetched_at"] as String? {
                    map[k] = ts
                }
            }
            return map
        } ?? [:]

        return (try? await pool.read { db -> [(String, String, String)] in
            let sql = config.scope == .favorites
                ? """
                    SELECT t.artist, COALESCE(t.album, '') AS album, t.title, COALESCE(h.plays, 0) AS plays
                    FROM tracks t
                    LEFT JOIN (
                        SELECT LOWER(artist) AS a, LOWER(title) AS ti, COUNT(*) AS plays
                        FROM listening_history
                        GROUP BY LOWER(artist), LOWER(title)
                    ) h ON h.a = LOWER(t.artist) AND h.ti = LOWER(t.title)
                    ORDER BY plays DESC, t.id ASC
                    LIMIT 500
                    """
                : """
                    SELECT t.artist, COALESCE(t.album, '') AS album, t.title, COALESCE(h.plays, 0) AS plays
                    FROM tracks t
                    LEFT JOIN (
                        SELECT LOWER(artist) AS a, LOWER(title) AS ti, COUNT(*) AS plays
                        FROM listening_history
                        GROUP BY LOWER(artist), LOWER(title)
                    ) h ON h.a = LOWER(t.artist) AND h.ti = LOWER(t.title)
                    ORDER BY plays DESC, t.id ASC
                    """
            var out: [(String, String, String)] = []
            var seen = Set<String>()
            let cursor = try Row.fetchCursor(db, sql: sql)
            while let r = try cursor.next() {
                guard let artist = r["artist"] as String?, let title = r["title"] as String? else { continue }
                let album = (r["album"] as String?) ?? ""
                let trimmedArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedArtist.isEmpty, trimmedArtist.lowercased() != "various artists", !trimmedTitle.isEmpty else { continue }
                let primary = TrackIdentity.primaryArtist(trimmedArtist).trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanSong = TrackIdentity.cleanTitle(trimmedTitle).trimmingCharacters(in: .whitespacesAndNewlines)
                let aKey = TrackIdentity.normalise(primary)
                let sKey = "\(aKey)|\(TrackIdentity.normalise(cleanSong))"
                guard !aKey.isEmpty, !cleanSong.isEmpty, seen.insert(sKey).inserted else { continue }
                if LibraryEnricher.isFresh(songCache[sKey], cutoff: cutoff) { continue }
                out.append((trimmedArtist, album, trimmedTitle))
                if out.count >= limit { break }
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
        let cleanSong = TrackIdentity.cleanTitle(track.title).trimmingCharacters(in: .whitespacesAndNewlines)
        let isCollection = OriginalYears.isCollection(track.album)
        let artistKey = TrackIdentity.normalise(primary)
        let albumKey = (!artistKey.isEmpty && !cleanAlbum.isEmpty && !isCollection)
            ? "\(artistKey)|\(TrackIdentity.normalise(cleanAlbum))"
            : ""
        let songKey = (!artistKey.isEmpty && !cleanSong.isEmpty)
            ? "\(artistKey)|\(TrackIdentity.normalise(cleanSong))"
            : ""

        guard !artistKey.isEmpty else { return (EnrichedFactBundle(), []) }

        var artistRow = await database.artistEnrichment(artistKey: artistKey)
        var albumRow = albumKey.isEmpty ? nil : await database.albumEnrichment(albumKey: albumKey)
        var songRow = songKey.isEmpty ? nil : await database.songEnrichment(songKey: songKey)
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
            let needDeezer = config.deezerEnabled && !isFresh(artistRow?.deezerFetchedAt, cutoff: cutoff)
            let needADBArtist = config.audioDBEnabled && !isFresh(artistRow?.audiodbFetchedAt, cutoff: cutoff)
            let needADBAlbum = config.audioDBEnabled && !albumKey.isEmpty && !isFresh(albumRow?.audiodbFetchedAt, cutoff: cutoff)
            let needGenius = config.geniusEnabled && EnrichmentConfig.hasGeniusToken
                && !songKey.isEmpty && !isFresh(songRow?.geniusFetchedAt, cutoff: cutoff)

            if needMB || needLastfm || needDiscogs || needDeezer || needADBArtist || needADBAlbum || needGenius {
                let lfKey = KeychainStore.load(key: "lastfm_api_key") ?? ""
                let discogsToken = KeychainStore.load(key: "discogs_token") ?? ""
                let adbKey = KeychainStore.load(key: "audiodb_api_key")
                let geniusToken = KeychainStore.load(key: "genius_token") ?? ""

                async let mbTask: (ran: Bool, profile: MusicBrainzDiscoveryClient.MBArtistProfile?, studios: [MusicBrainzDiscoveryClient.MBReleaseGroup], fallbackAlbum: MusicBrainzDiscoveryClient.MBReleaseGroup?) = {
                    guard needMB else { return (false, nil, [], nil) }
                    if await MusicBrainzDiscoveryClient.shared.isPaused() { return (false, nil, [], nil) }
                    guard let profile = await MusicBrainzDiscoveryClient.shared.artistProfile(name: primary, allowWait: !interactive) else {
                        let paused = await MusicBrainzDiscoveryClient.shared.isPaused()
                        return (!paused, nil, [], nil)
                    }
                    let studios = await MusicBrainzDiscoveryClient.shared.studioAlbums(artistMbid: profile.mbid)
                    var fallbackAlbum: MusicBrainzDiscoveryClient.MBReleaseGroup?
                    if !albumKey.isEmpty {
                        let cleanNorm = TrackIdentity.normalise(cleanAlbum)
                        let baseNorm = MusicBrainzDiscoveryClient.normalizedAlbumKey(track.album, artist: primary)
                        let studioMatched = studios.contains {
                            TrackIdentity.normalise(TrackIdentity.cleanTitle($0.title)) == cleanNorm
                                || (!baseNorm.isEmpty && MusicBrainzDiscoveryClient.normalizedAlbumKey($0.title, artist: primary) == baseNorm)
                        }
                        if !studioMatched, await !MusicBrainzDiscoveryClient.shared.isPaused() {
                            fallbackAlbum = await MusicBrainzDiscoveryClient.shared.lookupReleaseGroup(artist: primary, album: track.album)
                        }
                    }
                    return (true, profile, studios, fallbackAlbum)
                }()

                async let lfTask: LastfmClient.LastfmArtistInfo? = {
                    guard needLastfm, !lfKey.isEmpty else { return nil }
                    return await LastfmClient.shared.getArtistDetails(artist: primary, apiKey: lfKey, dutch: dutch)
                }()

                async let dcTask: DiscogsClient.DiscogsLookupResult? = {
                    guard needDiscogs, !discogsToken.isEmpty else { return nil }
                    return await DiscogsClient.shared.lookupAlbumInfo(artist: primary, album: cleanAlbum, token: discogsToken)
                }()

                async let dzTask: DeezerFactsClient.LookupResult? = {
                    guard needDeezer else { return nil }
                    return await DeezerFactsClient.shared.artistInfo(name: primary)
                }()

                async let adbArtistTask: AudioDBClient.ArtistResult? = {
                    guard needADBArtist else { return nil }
                    return await AudioDBClient.shared.artistInfo(name: primary, apiKey: adbKey)
                }()

                async let adbAlbumTask: AudioDBClient.AlbumResult? = {
                    guard needADBAlbum else { return nil }
                    return await AudioDBClient.shared.albumInfo(artist: primary, album: cleanAlbum, apiKey: adbKey)
                }()

                async let geniusTask: GeniusClient.LookupResult? = {
                    guard needGenius, !geniusToken.isEmpty else { return nil }
                    return await GeniusClient.shared.lookupSong(artist: primary, title: cleanSong, token: geniusToken)
                }()

                let mbResult = await mbTask
                let lfResult = await lfTask
                let dcResult = await dcTask
                let dzResult = await dzTask
                let adbArtistResult = await adbArtistTask
                let adbAlbumResult = await adbAlbumTask
                let geniusResult = await geniusTask

                if mbResult.ran {
                    if let profile = mbResult.profile {
                        let ordered = mbResult.studios.sorted { ($0.firstReleaseDate ?? "9999") < ($1.firstReleaseDate ?? "9999") }
                        await database.upsertArtistEnrichment(ArtistEnrichment(
                            artistKey: artistKey, artistName: primary, mbid: profile.mbid,
                            country: profile.country, area: profile.area, artistType: profile.type,
                            beginYear: profile.beginYear, endYear: profile.endYear,
                            disambiguation: profile.disambiguation, members: profile.members,
                            studioAlbumCount: ordered.isEmpty ? nil : ordered.count, mbFetchedAt: nowISO
                        ))
                        if !albumKey.isEmpty {
                            let targetNorm = TrackIdentity.normalise(cleanAlbum)
                            let baseNorm = MusicBrainzDiscoveryClient.normalizedAlbumKey(track.album, artist: primary)
                            let idx = ordered.firstIndex {
                                TrackIdentity.normalise(TrackIdentity.cleanTitle($0.title)) == targetNorm
                                    || (!baseNorm.isEmpty && MusicBrainzDiscoveryClient.normalizedAlbumKey($0.title, artist: primary) == baseNorm)
                            }
                            if let idx {
                                let matched = ordered[idx]
                                await database.upsertAlbumEnrichment(AlbumEnrichment(
                                    albumKey: albumKey, artistName: primary, albumTitle: cleanAlbum,
                                    firstReleaseDate: matched.firstReleaseDate,
                                    studioAlbumNumber: idx + 1,
                                    studioAlbumTotal: ordered.count,
                                    mbReleaseGroupMBID: matched.mbid, mbFetchedAt: nowISO
                                ))
                            } else if let fallback = mbResult.fallbackAlbum {
                                await database.upsertAlbumEnrichment(AlbumEnrichment(
                                    albumKey: albumKey, artistName: primary, albumTitle: cleanAlbum,
                                    firstReleaseDate: fallback.firstReleaseDate,
                                    studioAlbumNumber: nil,
                                    studioAlbumTotal: nil,
                                    mbReleaseGroupMBID: fallback.mbid, mbFetchedAt: nowISO
                                ))
                            } else {
                                await database.upsertAlbumEnrichment(AlbumEnrichment(
                                    albumKey: albumKey, artistName: primary, albumTitle: cleanAlbum,
                                    mbFetchedAt: nowISO
                                ))
                            }
                        }
                        touchedSources.append("MB")
                    } else {
                        await database.upsertArtistEnrichment(ArtistEnrichment(artistKey: artistKey, artistName: primary, mbFetchedAt: nowISO))
                        if !albumKey.isEmpty {
                            await database.upsertAlbumEnrichment(AlbumEnrichment(albumKey: albumKey, artistName: primary, albumTitle: cleanAlbum, mbFetchedAt: nowISO))
                        }
                        touchedSources.append("MB:miss")
                    }
                }

                if let lfResult {
                    await database.upsertArtistEnrichment(ArtistEnrichment(
                        artistKey: artistKey, artistName: primary,
                        lastfmListeners: lfResult.listeners, lastfmBio: lfResult.bio,
                        similar: lfResult.similar, lastfmFetchedAt: nowISO
                    ))
                    touchedSources.append("Last.fm")
                }

                if let dcResult, !albumKey.isEmpty {
                    switch dcResult {
                    case let .found(info):
                        await database.upsertAlbumEnrichment(AlbumEnrichment(
                            albumKey: albumKey, artistName: primary, albumTitle: cleanAlbum,
                            discogsReleaseID: info.releaseID, discogsLabel: info.label,
                            discogsCountry: info.country, discogsStyles: info.styles,
                            discogsCredits: info.credits, discogsNotes: info.notes, discogsFetchedAt: nowISO
                        ))
                        touchedSources.append("Discogs")
                    case .notFound:
                        await database.upsertAlbumEnrichment(AlbumEnrichment(
                            albumKey: albumKey, artistName: primary, albumTitle: cleanAlbum, discogsFetchedAt: nowISO
                        ))
                        touchedSources.append("Discogs:miss")
                    case let .unavailable(err):
                        if let err, !err.isEmpty { await LibraryEnricherStatus.shared.recordError(err) }
                    }
                }

                if let dzResult {
                    switch dzResult {
                    case let .found(info):
                        await database.upsertArtistEnrichment(ArtistEnrichment(
                            artistKey: artistKey, artistName: primary,
                            deezerFans: info.fans, deezerSimilar: info.similar, deezerFetchedAt: nowISO
                        ))
                        touchedSources.append("Deezer")
                    case .notFound:
                        await database.upsertArtistEnrichment(ArtistEnrichment(artistKey: artistKey, artistName: primary, deezerFetchedAt: nowISO))
                        touchedSources.append("Deezer:miss")
                    case .unavailable:
                        break
                    }
                }

                if let adbArtistResult {
                    switch adbArtistResult {
                    case let .found(info):
                        await database.upsertArtistEnrichment(ArtistEnrichment(
                            artistKey: artistKey, artistName: primary,
                            audiodbStyle: info.style, audiodbMood: info.mood, audiodbLabel: info.label,
                            audiodbBioNL: info.bioNL, audiodbBioEN: info.bioEN, audiodbFetchedAt: nowISO
                        ))
                        touchedSources.append("AudioDB")
                    case .notFound:
                        await database.upsertArtistEnrichment(ArtistEnrichment(artistKey: artistKey, artistName: primary, audiodbFetchedAt: nowISO))
                    case .unavailable:
                        break
                    }
                }

                if let adbAlbumResult, !albumKey.isEmpty {
                    switch adbAlbumResult {
                    case let .found(info):
                        await database.upsertAlbumEnrichment(AlbumEnrichment(
                            albumKey: albumKey, artistName: primary, albumTitle: cleanAlbum,
                            audiodbStyle: info.style, audiodbMood: info.mood,
                            audiodbLabel: info.label, audiodbDescription: info.description, audiodbFetchedAt: nowISO
                        ))
                        if !touchedSources.contains("AudioDB") { touchedSources.append("AudioDB") }
                    case .notFound:
                        await database.upsertAlbumEnrichment(AlbumEnrichment(
                            albumKey: albumKey, artistName: primary, albumTitle: cleanAlbum, audiodbFetchedAt: nowISO
                        ))
                    case .unavailable:
                        break
                    }
                }

                if let geniusResult, !songKey.isEmpty {
                    switch geniusResult {
                    case let .found(info):
                        await database.upsertSongEnrichment(SongEnrichment(
                            songKey: songKey, artistName: primary, songTitle: cleanSong,
                            geniusSongID: info.songID, geniusDescription: info.description,
                            geniusReleaseDate: info.releaseDate, geniusRecordingLocation: info.recordingLocation,
                            geniusProducers: info.producers, geniusWriters: info.writers,
                            geniusRelations: info.relations, geniusFetchedAt: nowISO
                        ))
                        touchedSources.append("Genius")
                    case .notFound:
                        await database.upsertSongEnrichment(SongEnrichment(
                            songKey: songKey, artistName: primary, songTitle: cleanSong, geniusFetchedAt: nowISO
                        ))
                        touchedSources.append("Genius:miss")
                    case let .unavailable(err):
                        if let err, !err.isEmpty { await LibraryEnricherStatus.shared.recordError(err) }
                    }
                }

                artistRow = await database.artistEnrichment(artistKey: artistKey)
                albumRow = albumKey.isEmpty ? nil : await database.albumEnrichment(albumKey: albumKey)
                songRow = songKey.isEmpty ? nil : await database.songEnrichment(songKey: songKey)
            }
        }

        // Filter output to currently enabled sources so turning a source OFF takes effect immediately.
        if config.mode == .off { return (EnrichedFactBundle(), touchedSources) }

        var filteredArtist = artistRow
        if !config.musicBrainzEnabled {
            filteredArtist?.mbid = nil; filteredArtist?.country = nil; filteredArtist?.area = nil
            filteredArtist?.artistType = nil; filteredArtist?.beginYear = nil; filteredArtist?.endYear = nil
            filteredArtist?.disambiguation = nil; filteredArtist?.members = []; filteredArtist?.studioAlbumCount = nil
        }
        if !config.lastfmEnabled {
            filteredArtist?.lastfmListeners = nil; filteredArtist?.lastfmBio = nil; filteredArtist?.similar = []
        }
        if !config.deezerEnabled {
            filteredArtist?.deezerFans = nil; filteredArtist?.deezerSimilar = []
        }
        if !config.audioDBEnabled {
            filteredArtist?.audiodbStyle = nil; filteredArtist?.audiodbMood = nil; filteredArtist?.audiodbLabel = nil
            filteredArtist?.audiodbBioNL = nil; filteredArtist?.audiodbBioEN = nil
        }

        var filteredAlbum = albumRow
        if !config.musicBrainzEnabled {
            filteredAlbum?.firstReleaseDate = nil; filteredAlbum?.studioAlbumNumber = nil
            filteredAlbum?.studioAlbumTotal = nil; filteredAlbum?.mbReleaseGroupMBID = nil
        }
        if !config.discogsEnabled {
            filteredAlbum?.discogsReleaseID = nil; filteredAlbum?.discogsLabel = nil; filteredAlbum?.discogsCountry = nil
            filteredAlbum?.discogsStyles = []; filteredAlbum?.discogsCredits = []; filteredAlbum?.discogsNotes = nil
        }
        if !config.audioDBEnabled {
            filteredAlbum?.audiodbStyle = nil; filteredAlbum?.audiodbMood = nil
            filteredAlbum?.audiodbLabel = nil; filteredAlbum?.audiodbDescription = nil
        }

        let filteredSong = config.geniusEnabled ? songRow : nil
        var candidateSimilar: [String] = []
        if config.lastfmEnabled { candidateSimilar.append(contentsOf: filteredArtist?.similar ?? []) }
        if config.deezerEnabled { candidateSimilar.append(contentsOf: filteredArtist?.deezerSimilar ?? []) }
        let similarInLibrary = await database.matchingArtistsInLibrary(candidateSimilar)
        let crossConnections = await database.libraryCrossConnections(
            artist: primary,
            recordingLocation: filteredSong?.geniusRecordingLocation,
            producers: filteredSong?.geniusProducers ?? [],
            credits: filteredAlbum?.discogsCredits ?? []
        )

        return (EnrichedFactBundle(
            artist: filteredArtist,
            album: filteredAlbum,
            song: filteredSong,
            similarInLibrary: similarInLibrary,
            crossConnections: crossConnections
        ), touchedSources)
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
                               discogsEnabled: config.discogsEnabled, lastfmEnabled: config.lastfmEnabled,
                               deezerEnabled: config.deezerEnabled, audioDBEnabled: config.audioDBEnabled,
                               geniusEnabled: config.geniusEnabled, storagePath: config.storagePath)
            : config
        let dutch = SmartMixGenerator.isDutch
        let targets = await database.topUnenrichedTargets(config: activeConfig, limit: limit, dutch: dutch)
        let songLimit = targets.isEmpty ? max(limit * 2, 50) : min(limit, 25)
        let songTargets = await database.topUnenrichedSongs(config: activeConfig, limit: songLimit)
        guard !targets.isEmpty || !songTargets.isEmpty else {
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
            if dutch, EditorialTranslator.isAppleIntelligenceAvailable {
                let bundle = await enrich(track: dummy, dutch: true, database: database, config: activeConfig, interactive: false)
                let pending = [
                    bundle.album?.discogsNotes,
                    bundle.album?.audiodbDescription,
                    bundle.artist?.audiodbBioNL == nil ? bundle.artist?.audiodbBioEN : nil,
                ].compactMap { $0 }
                if !pending.isEmpty {
                    let translated = await EditorialTranslator.shared.translateAllToDutch(pending, database: database, allowCloudFallback: false)
                    if !translated.isEmpty { sources.append("NL") }
                }
            }
            await LibraryEnricherStatus.shared.recordCompleted(target: label, sources: sources)
            done += 1
        }
        for (artist, album, title) in songTargets {
            if Task.isCancelled { break }
            let label = "\(artist) — \(title)"
            await LibraryEnricherStatus.shared.setCurrent(label)
            let meta = UnifiedTrackMeta(id: "", title: title, artist: artist, album: album)
            var sources = await enrichWithSources(track: meta, dutch: dutch, database: database,
                                                  config: activeConfig, interactive: false).sources
            if activeConfig.wikipediaEnabled {
                let gotSongWiki = await DJHost.warmSongWikipedia(artist: artist, title: title, dutch: dutch,
                                                                 database: database, maxAgeDays: activeConfig.ttlDays)
                if gotSongWiki { sources.append("Wiki") }
            }
            if dutch, EditorialTranslator.isAppleIntelligenceAvailable {
                let bundle = await enrich(track: meta, dutch: true, database: database, config: activeConfig, interactive: false)
                if let story = bundle.song?.geniusDescription,
                   await EditorialTranslator.shared.translateToDutch(story, database: database, allowCloudFallback: false) != nil {
                    sources.append("NL")
                }
            }
            await LibraryEnricherStatus.shared.recordCompleted(target: label, sources: sources)
            done += 1
        }
        await LibraryEnricherStatus.shared.finish()
        return done
    }
}

extension ArtistEnrichment {
    /// MusicBrainz' life span in words. For a person it is birth and death, for a group the years it existed;
    /// "since 1996" about a singer born in 1996 is simply untrue. With any other or no type we cannot tell, so nothing.
    func lifeSpan(dutch nl: Bool) -> String? {
        guard let begin = beginYear else { return nil }
        switch artistType {
        case "Person":
            if let end = endYear { return "\(begin)–\(end)" }
            return nl ? "geboren in \(begin)" : "born in \(begin)"
        case "Group", "Orchestra", "Choir":
            if let end = endYear { return nl ? "actief \(begin)–\(end)" : "active \(begin)–\(end)" }
            return nl ? "sinds \(begin)" : "since \(begin)"
        default:
            return nil
        }
    }
}
