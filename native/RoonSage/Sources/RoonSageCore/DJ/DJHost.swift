import AudioAnalysis
import Foundation
import GRDB

/// Tells a short story about the song that plays. Combines library facts (year, play count, artist count, tempo/key
/// transition) with cached Wikipedia summaries (song, album, artist) and local label/genre metadata. The idea of a
/// host between the songs comes from SUB/WAVE (github.com/perminder-klair/subwave, MIT).
public actor DJHost {

    public enum Style: String, Sendable, CaseIterable, Codable {
        /// The facts themselves, without AI.
        case facts
        /// Chooses warm, expert or night based on time of day and track familiarity.
        case auto
        case warm, expert, night

        public static func resolve(style: Style, plays: Int, listeners: Int?, now: Date) -> Style {
            guard style == .auto else { return style }
            let hour = Calendar.current.component(.hour, from: now)
            if hour >= 22 || hour < 6 { return .night }
            if plays == 0 || (listeners ?? Int.max) < 50_000 || (18...21).contains(hour) {
                return .expert
            }
            return .warm
        }
    }

    private static let personaKey = "dj_host_persona"

    /// Optional short user instruction shaping the AI host's tone or focus (capped at 240 characters).
    public static var customPersona: String {
        get {
            let raw = UserDefaults.standard.string(forKey: personaKey) ?? ""
            return String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240))
        }
        set {
            let trimmed = String(newValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240))
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: personaKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: personaKey)
            }
        }
    }

    /// Background context gathered for the host: local label/genres, cached Wikipedia notes, and optional enrichment.
    public struct TrackContext: Sendable, Equatable {
        public var label: String?
        public var genres: [String] = []
        public var songNote: String?
        public var albumNote: String?
        public var artistNote: String?
        public var songURL: String?
        public var albumURL: String?
        public var artistURL: String?
        public var listeners: Int?
        public var factSentences: [String] = []
        public var extraNotes: [String] = []
        public var factCards: [EnrichedFactCard] = []
        public var triviaCards: [EnrichedFactCard] = []
        public var themes: [String] = []
        public var themeSummary: String?

        public init(label: String? = nil, genres: [String] = [], songNote: String? = nil,
                    albumNote: String? = nil, artistNote: String? = nil,
                    songURL: String? = nil, albumURL: String? = nil, artistURL: String? = nil,
                    listeners: Int? = nil,
                    factSentences: [String] = [], extraNotes: [String] = [],
                    factCards: [EnrichedFactCard] = [], triviaCards: [EnrichedFactCard] = [],
                    themes: [String] = [], themeSummary: String? = nil) {
            self.label = label
            self.genres = genres
            self.songNote = songNote
            self.albumNote = albumNote
            self.artistNote = artistNote
            self.songURL = songURL
            self.albumURL = albumURL
            self.artistURL = artistURL
            self.listeners = listeners
            self.factSentences = factSentences
            self.extraNotes = extraNotes
            self.factCards = factCards
            self.triviaCards = triviaCards
            self.themes = themes
            self.themeSummary = themeSummary
        }

        public var notes: [String] {
            var out: [String] = []
            if let songNote, !songNote.isEmpty { out.append("Song: \(DJHost.trimExtract(songNote, maxChars: 450))") }
            if let albumNote, !albumNote.isEmpty { out.append("Album: \(DJHost.trimExtract(albumNote, maxChars: 450))") }
            if let artistNote, !artistNote.isEmpty { out.append("Artist: \(DJHost.trimExtract(artistNote, maxChars: 450))") }
            if let themeSummary, !themeSummary.isEmpty {
                let tagStr = themes.isEmpty ? "" : " (\(themes.joined(separator: ", ")))"
                out.append("Lyric themes\(tagStr): \(themeSummary)")
            }
            out.append(contentsOf: extraNotes)
            if let label, !label.isEmpty { out.append("Label: \(label)") }
            if !genres.isEmpty { out.append("Genres: \(genres.joined(separator: ", "))") }
            return out
        }
    }

    /// What is known, each as a sentence that can stand on its own. The most telling comes first.
    struct Facts: Sendable, Equatable {
        var sentences: [String] = []
        /// Editorial background notes (Wikipedia summaries, label, genres) used by AI host styles.
        var notes: [String] = []
        /// Names that may appear in a line besides what the sentences hold.
        var names: [String] = []
    }

    public struct Card: Sendable, Equatable, Codable {
        public let tag: String
        public let source: String?
        public let text: String
        public let ai: Bool
        public let kind: String
        public let url: String?
        public let fullText: String?
        public let artists: [String]

        public init(tag: String, source: String?, text: String, ai: Bool,
                    kind: String = "fact", url: String? = nil,
                    fullText: String? = nil, artists: [String] = []) {
            self.tag = tag
            self.source = source
            self.text = text
            self.ai = ai
            self.kind = kind
            self.url = url
            self.fullText = fullText
            self.artists = artists
        }
    }

    public struct Line: Sendable, Equatable, Codable {
        public let text: String
        public let ai: Bool
        public let cards: [Card]
        public let resolvedStyle: Style?
        public let transitionSummary: String?

        public init(text: String, ai: Bool, cards: [Card] = [],
                    resolvedStyle: Style? = nil, transitionSummary: String? = nil) {
            self.text = text
            self.ai = ai
            self.cards = cards
            self.resolvedStyle = resolvedStyle
            self.transitionSummary = transitionSummary
        }
    }

    private struct SessionNote: Sendable {
        let artistKey: String
        let albumKey: String
        let trackID: String
        let toldArtist: Bool
        let toldAlbum: Bool
    }

    typealias Ask = @Sendable (_ system: String, _ user: String) async -> String?
    typealias FetchContext = @Sendable (_ track: UnifiedTrackMeta, _ style: Style, _ dutch: Bool, _ database: DatabaseManager) async -> TrackContext
    typealias Translate = @Sendable (_ text: String, _ database: DatabaseManager) async -> String?

    private let ask: Ask
    private let fetchContext: FetchContext
    private var translate: Translate = DJHost.liveTranslate
    private var lines: [String: Line] = [:]
    private var asking: [String: Task<Line?, Never>] = [:]
    private var sessionMemory: [String: [SessionNote]] = [:]
    /// Lines made ahead of time for a track that has not played yet, by key. They are not in the session memory until
    /// the track asks for them, so a bio that was not said yet is not counted as said.
    private var prefetched: [String: (zoneID: String, repeatedArtist: Bool, repeatedAlbum: Bool)] = [:]
    /// Keys a real request joined while their prefetch was still running: that line counts as said as soon as it is done.
    private var claimed: Set<String> = []
    private let overBudget: @Sendable () -> Bool
    private static let wikiURLCache = WikiURLCache()

    private actor WikiURLCache {
        private var urls: [String: String] = [:]
        func get(_ key: String) -> String? { urls[key] }
        func set(_ key: String, url: String) {
            if urls.count > 1000 { urls.removeAll() }
            urls[key] = url
        }
    }

    static let noContext: FetchContext = { _, _, _, _ in TrackContext() }
    static let liveTranslate: Translate = { text, db in
        await EditorialTranslator.shared.translateToDutch(text, database: db, allowCloudFallback: true)
    }

    public func clearCache() {
        lines.removeAll()
        sessionMemory.removeAll()
        prefetched.removeAll()
        claimed.removeAll()
    }

    /// Quietly warms the cache for the next track in the queue so transitions feel instant (0 ms).
    ///
    /// `next` has to be the track that will follow `track` when it really plays: the line is kept under a key made of
    /// the track, the one before and the one after, and a line made for other neighbours is never asked for. With
    /// `next` unknown, nothing is made (that would cost an AI call for nothing). A style without AI is not prefetched
    /// either: its lines come from the library at once.
    public func prefetch(for track: UnifiedTrackMeta, after previous: UnifiedTrackMeta? = nil,
                         before next: UnifiedTrackMeta? = nil, style: Style = .facts, dutch: Bool = false,
                         database: DatabaseManager, zoneID: String = "default", now: Date = Date()) async {
        guard next != nil, style != .facts else { return }
        _ = await line(for: track, after: previous, before: next, style: style, dutch: dutch,
                       database: database, zoneID: zoneID, refresh: false, now: now, prefetch: true)
    }

    init(ask: @escaping Ask = DJHost.askLLM, fetchContext: @escaping FetchContext = DJHost.noContext,
         overBudget: @escaping @Sendable () -> Bool = { LLMBudget.isExhausted() }) {
        self.ask = ask
        self.fetchContext = fetchContext
        self.overBudget = overBudget
    }

    func setTranslate(_ translate: @escaping Translate) {
        self.translate = translate
    }

    static let askLLM: Ask = { system, user in
        guard let config = LLMConfigStore.resolve(for: .host) else { return nil }
        guard config.isConfigured else { return nil }
        return try? await LLMClient.shared.complete(system: system, user: user, config: config, temperature: 0.8, maxTokens: 2200, purpose: .host)
    }

    private static func wikiSearchURL(query: String, dutch: Bool) -> String? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
        return "https://\(dutch ? "nl" : "en").wikipedia.org/wiki/Special:Search?search=\(encoded)"
    }

    static let liveContext: FetchContext = { track, style, dutch, database in
        let cfg = EnrichmentConfig.load()
        let meta = await database.trackHostMeta(track)
        let artist = TrackIdentity.actName(track.artist).trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSong = TrackIdentity.cleanTitle(track.title).trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAlbum = TrackIdentity.cleanTitle(track.album).trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = dutch ? "nl" : "en"

        async let enrichedTask = LibraryEnricher.enrich(track: track, dutch: dutch, database: database, config: cfg, interactive: true)

        let fetchWiki = style != .facts && cfg.mode != .off && cfg.wikipediaEnabled
        let readCachedWiki = cfg.mode != .off && cfg.wikipediaEnabled
        async let songHit: (String, String?)? = readCachedWiki ? cachedWikiNote(
            entityType: "dj_song",
            entityKey: "\(artist.lowercased())|\(cleanSong.lowercased())",
            kind: kind,
            database: database,
            maxAgeDays: cfg.ttlDays,
            skip: cleanSong.isEmpty || artist.isEmpty,
            cacheOnly: !fetchWiki,
            searchFallback: "\(cleanSong) \(artist)"
        ) {
            await fetchSongSummary(song: cleanSong, artist: artist, dutch: dutch)
        } : nil
        async let albumHit: (String, String?)? = readCachedWiki ? cachedWikiNote(
            entityType: "dj_album",
            entityKey: "\(artist.lowercased())|\(cleanAlbum.lowercased())",
            kind: kind,
            database: database,
            maxAgeDays: cfg.ttlDays,
            skip: cleanAlbum.isEmpty || artist.isEmpty || OriginalYears.isCollection(track.album),
            cacheOnly: !fetchWiki,
            searchFallback: "\(cleanAlbum) \(artist)"
        ) {
            await fetchAlbumSummary(album: cleanAlbum, artist: artist, dutch: dutch)
        } : nil
        async let artistHit: (String, String?)? = readCachedWiki ? cachedWikiNote(
            entityType: "dj_artist",
            entityKey: artist.lowercased(),
            kind: kind,
            database: database,
            maxAgeDays: cfg.ttlDays,
            skip: artist.isEmpty,
            cacheOnly: !fetchWiki,
            searchFallback: artist
        ) {
            await fetchArtistSummary(artist: artist, dutch: dutch)
        } : nil

        let bundle = await enrichedTask
        let songRes = await songHit
        let albumRes = await albumHit
        let artistRes = await artistHit
        let matchKey = TrackIdentity.matchKey(artist: track.artist, album: nil, title: track.title)
        let lyricTheme = await database.trackLyricTheme(matchKey: matchKey)
        let themeSummary = dutch ? (lyricTheme?.summaryNL ?? lyricTheme?.summaryEN) : (lyricTheme?.summaryEN ?? lyricTheme?.summaryNL)
        return TrackContext(
            label: DiscogsClient.realLabel(meta.label) ?? DiscogsClient.realLabel(bundle.album?.discogsLabel)
                ?? DiscogsClient.realLabel(bundle.album?.audiodbLabel) ?? DiscogsClient.realLabel(bundle.artist?.audiodbLabel),
            genres: meta.genres,
            songNote: songRes?.0,
            albumNote: albumRes?.0,
            artistNote: artistRes?.0,
            songURL: songRes?.1,
            albumURL: albumRes?.1,
            artistURL: artistRes?.1,
            listeners: bundle.artist?.lastfmListeners ?? bundle.artist?.deezerFans,
            factSentences: bundle.factSentences(dutch: dutch),
            extraNotes: bundle.backgroundNotes(includeBio: style != .facts, dutch: dutch),
            factCards: bundle.factCards(dutch: dutch),
            triviaCards: bundle.triviaCards(dutch: dutch),
            themes: lyricTheme?.themes ?? [],
            themeSummary: themeSummary
        )
    }

    /// Pre-warms Wikipedia artist and album summaries into the same `editorial_cache` keys used by `DJHost`.
    static func warmWikipedia(artist: String, album: String, dutch: Bool, database: DatabaseManager, maxAgeDays: Int) async -> Bool {
        let primary = TrackIdentity.actName(artist).trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAlbum = TrackIdentity.cleanTitle(album).trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = dutch ? "nl" : "en"
        guard !primary.isEmpty else { return false }

        async let artistHit = cachedWikiNote(
            entityType: "dj_artist",
            entityKey: primary.lowercased(),
            kind: kind,
            database: database,
            maxAgeDays: maxAgeDays,
            skip: false,
            searchFallback: primary
        ) {
            await fetchArtistSummary(artist: primary, dutch: dutch)
        }
        async let albumHit = cachedWikiNote(
            entityType: "dj_album",
            entityKey: "\(primary.lowercased())|\(cleanAlbum.lowercased())",
            kind: kind,
            database: database,
            maxAgeDays: maxAgeDays,
            skip: cleanAlbum.isEmpty || OriginalYears.isCollection(album),
            searchFallback: "\(cleanAlbum) \(primary)"
        ) {
            await fetchAlbumSummary(album: cleanAlbum, artist: primary, dutch: dutch)
        }
        let a = await artistHit
        let b = await albumHit
        return a != nil || b != nil
    }

    /// Pre-warms Wikipedia song summary into the same `editorial_cache` key used by `DJHost`.
    static func warmSongWikipedia(artist: String, title: String, dutch: Bool, database: DatabaseManager, maxAgeDays: Int) async -> Bool {
        let primary = TrackIdentity.actName(artist).trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSong = TrackIdentity.cleanTitle(title).trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = dutch ? "nl" : "en"
        guard !primary.isEmpty, !cleanSong.isEmpty else { return false }
        let hit = await cachedWikiNote(
            entityType: "dj_song",
            entityKey: "\(primary.lowercased())|\(cleanSong.lowercased())",
            kind: kind,
            database: database,
            maxAgeDays: maxAgeDays,
            skip: false,
            searchFallback: "\(cleanSong) \(primary)"
        ) {
            await fetchSongSummary(song: cleanSong, artist: primary, dutch: dutch)
        }
        return hit != nil
    }

    private static func cachedWikiNote(
        entityType: String,
        entityKey: String,
        kind: String,
        database: DatabaseManager,
        maxAgeDays: Int,
        skip: Bool,
        cacheOnly: Bool = false,
        searchFallback: String = "",
        fetch: @Sendable () async -> WikipediaClient.Summary?
    ) async -> (String, String?)? {
        guard !skip, !entityKey.isEmpty else { return nil }
        let urlKey = "\(entityType)|\(entityKey)|\(kind)"
        switch await database.cachedEnrichmentEditorial(entityType: entityType, entityKey: entityKey, kind: kind, maxAgeDays: maxAgeDays) {
        case .fresh(let editorial):
            guard let body = editorial?.body, !body.isEmpty else { return nil }
            if Self.summaryLooksMusical(body) {
                let cachedURL = await wikiURLCache.get(urlKey) ?? wikiSearchURL(query: searchFallback, dutch: kind == "nl")
                return (body, cachedURL)
            }
            if cacheOnly { return nil }
        case .stale, .missing:
            if cacheOnly { return nil }
        }
        let hit = await fetch()
        let body = hit.map { trimExtract($0.text, maxChars: 1200) }
        let editorial = body.flatMap { $0.isEmpty ? nil : Editorial(body: $0, source: "Wikipedia") }
        await database.saveEnrichmentEditorial(entityType: entityType, entityKey: entityKey, kind: kind, editorial: editorial)
        if let url = hit?.url, !url.isEmpty {
            await wikiURLCache.set(urlKey, url: url)
        }
        guard let finalBody = editorial?.body else { return nil }
        return (finalBody, hit?.url ?? wikiSearchURL(query: searchFallback, dutch: kind == "nl"))
    }

    private static func fetchSongSummary(song: String, artist: String, dutch: Bool) async -> WikipediaClient.Summary? {
        let wiki = WikipediaClient.shared
        if let hit = await wiki.summary(title: "\(song) (\(artist) song)", langs: ["en"], timeout: 5) {
            return hit
        }
        if dutch, let hit = await wiki.summary(title: "\(song) (\(artist))", langs: ["nl"], timeout: 5),
           summaryLooksMusical(hit.text) {
            return hit
        }
        if let hit = await wiki.summary(title: "\(song) (song)", langs: ["en"], timeout: 5),
           summaryMentionsArtist(hit.text, artist: artist) {
            return hit
        }
        if dutch, let hit = await wiki.summary(title: "\(song) (nummer)", langs: ["nl"], timeout: 5),
           summaryMentionsArtist(hit.text, artist: artist) {
            return hit
        }
        return nil
    }

    private static func fetchAlbumSummary(album: String, artist: String, dutch: Bool) async -> WikipediaClient.Summary? {
        let wiki = WikipediaClient.shared
        if dutch, let hit = await wiki.summary(title: "\(album) (album)", langs: ["nl"], timeout: 5),
           summaryMentionsArtist(hit.text, artist: artist) {
            return hit
        }
        if let hit = await wiki.summary(title: "\(album) (\(artist) album)", langs: ["en"], timeout: 5) {
            return hit
        }
        if let hit = await wiki.summary(title: "\(album) (album)", langs: ["en"], timeout: 5),
           summaryMentionsArtist(hit.text, artist: artist) {
            return hit
        }
        if let hit = await wiki.summary(title: album, langs: ["en"], timeout: 5),
           summaryMentionsArtist(hit.text, artist: artist), summaryLooksMusical(hit.text) {
            return hit
        }
        return nil
    }

    private static func fetchArtistSummary(artist: String, dutch: Bool) async -> WikipediaClient.Summary? {
        let wiki = WikipediaClient.shared
        let langs = dutch ? ["nl", "en"] : ["en", "nl"]
        if let hit = await wiki.summary(title: artist, langs: langs, timeout: 5),
           summaryLooksMusical(hit.text) {
            return hit
        }
        let candidates: [(String, String)] = dutch
            ? [("band", "nl"), ("band", "en"), ("zanger", "nl"), ("zangeres", "nl"), ("muzikant", "nl"),
               ("musician", "en"), ("singer", "en"), ("rapper", "en"), ("duo", "en"), ("DJs", "en")]
            : [("band", "en"), ("musician", "en"), ("singer", "en"), ("rapper", "en"), ("duo", "en"), ("DJs", "en")]
        for (suffix, lang) in candidates {
            if let hit = await wiki.summary(title: "\(artist) (\(suffix))", langs: [lang], timeout: 5),
               summaryLooksMusical(hit.text) {
                return hit
            }
        }
        return nil
    }

    static func trimExtract(_ text: String, maxChars: Int = 450) -> String {
        let compact = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard compact.count > maxChars else { return compact }
        let limit = compact.index(compact.startIndex, offsetBy: maxChars)
        let prefix = compact[..<limit]
        for marker in [". ", "! ", "? "] {
            if let range = prefix.range(of: marker, options: .backwards) {
                let candidate = String(prefix[..<range.lowerBound]) + marker.trimmingCharacters(in: .whitespaces)
                if candidate.count >= 80 { return candidate }
            }
        }
        if let space = prefix.lastIndex(of: " ") {
            return String(prefix[..<space]) + "…"
        }
        return String(prefix) + "…"
    }

    static func summaryMentionsArtist(_ summary: String, artist: String) -> Bool {
        let fold: (String) -> String = {
            $0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US"))
        }
        let haystack = fold(summary)
        let needle = fold(artist).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return false }
        if haystack.contains(needle) { return true }
        let tokens = needle.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 3 && $0 != "the" }
        guard tokens.count >= 2 else { return false }
        return tokens.allSatisfy { haystack.contains($0) }
    }

    static func summaryLooksMusical(_ summary: String) -> Bool {
        let compact = summary.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard !compact.isEmpty else { return false }
        let lower = compact.lowercased()
        let firstSentence = lower.components(separatedBy: ". ").first ?? String(lower.prefix(260))

        let strongMusical = #"\b(band|musician|singer|zanger|zangeres|muzikant|album|song|muziek|music|componist|composer|orkest|orchestra|rapper|dj|diskjockey|gitarist|pianist|pianiste|drummer|vocalist|conductor|dirigent|tenor|soundtrack|filmmuziek|muziekproducent|record producer|[a-zà-ÿ]*(?:rockband|popband|folkband|jazzband|indieband|metalband|punkband|waveband|fusionband|eenmansband|popboyband|popgroep|rockgroep|funkgroep|muziekgroep|hiphopgroep|housegroep|bluesgroepen|jazzfunk-groep|hiphopensemble|houseact|producersduo|synthesizerduo|jazzkwartet|zanger|zangeres|muzikant|musicus|componist|saxofonist|contrabassist))\b"#
        let disqualifiers = [
            "is a country", "is a continent", "is the capital", "is a city", "is a town", "is a village",
            "is a municipality", "is a state", "is a landlocked state", "is an island country",
            "is a fertile area", "is the largest of greece", "is een land", "is een gemeente", "is een stad",
            "is een maand", "is a financial institution", "is a medieval fortress", "is a large-caliber",
            "is a muscle", "is a large muscle", "is an even-toed", "is a genus", "is a species",
            "is a basic taste", "is a surname", "is a small object", "is the region between",
            "is the time after", "is an accumulation of historical", "atmosphere of earth",
            "abrahamic religions", "indian religions", "archduke ", "is a bullfighter",
            "is a performer in the activity of bullfighting", "letter of the greek alphabet",
            "superhero film", "animated comedy-drama", "video game", "television series",
            "is a series of connected vehicles", "is a grammatical article",
            "ontvoering, kidnapping", "is een handpop", "is een kinderprogramma", "this is a list of",
        ]
        if disqualifiers.contains(where: { firstSentence.contains($0) }),
           firstSentence.range(of: strongMusical, options: .regularExpression) == nil {
            return false
        }

        let excludedCompounds = [
            "husband", "contraband", "armband", "rubberband", "autoband", "verbond",
            "headband", "wristband", "broadband", "wideband", "narrowband", "sideband",
            "baseband", "passband", "stopband", "disband",
        ]
        var cleaned = lower
        for word in excludedCompounds where cleaned.contains(word) {
            cleaned = cleaned.replacingOccurrences(of: word, with: " ")
        }

        let corePattern = #"\b(band|bands|music|musical|musician|musicians|singer|singers|singer-songwriter|songwriter|songwriters|song|songs|guitarist|pianist|pianiste|drummer|bassist|vocalist|rapper|rappers|composer|orchestra|symphony|choir|ensemble|disc jockey|diskjockey|dj|producer|record producer|record label|album|albums|studio album|debut album|extended play|soundtrack|discography|billboard|grammy|brit award|rock|pop|jazz|blues|hip-hop|hip hop|synthpop|electropop|techno|house|trance|heavy metal|punk|indie|folk|r&b|rhythm-and-blues|soul|funk|reggae|disco|afrobeat|bossa nova|flamenco|gospel|grunge|new wave|newwave|deephouse|concert|concerts|conductor|lp|ep|muziek|muzikaal|muzikale|muzikant|muzikanten|musicus|popmusicus|zanger|zangeres|zangduo|zanggroep|componist|componiste|gitarist|basgitaar|dirigent|dirigente|orkest|platenlabel|platenmaatschappij|hitlijst|hitlijsten|top 40|single|singles|debuutsingle|filmmuziek|cabaretier|chansonnier|liedjesschrijver|frontman|frontvrouw|leadzanger|multi-instrumentalist|boyband|popboyband|girlband|meidenband|meidengroep|supergroep|muziekact|muziekproject|popartiest|rockopera|symfonie|tenor|sopraan|soprano|bariton|baritone|mezzo-soprano|violist|violinist|cellist|saxophonist|saxofonist|trompettist|trumpeter|fluitist|flutist|organist|toetsenist|keyboardist|hiphopformatie|popduo|rockduo|muziekduo|muziektrio|dames-popgroep|house-act|deephouse-act|houseact|producersduo|synthesizerduo|eenmansband|fusionband|jazzkwartet|hiphopensemble|modernsoulcollectief)\b"#
        if cleaned.range(of: corePattern, options: .regularExpression) != nil {
            return true
        }
        let compoundPattern = #"\b[a-zà-ÿ]*(?:rockband|popband|folkband|jazzband|indieband|metalband|punkband|waveband|fusionband|eenmansband|popgroep|rockgroep|funkgroep|muziekgroep|hiphopgroep|housegroep|bluesgroepen|muziektrio|muziekduo|studioalbum|debuutalbum|verzamelalbum|muziekalbum|soloalbum|livealbum|zanger|zangeres|operazangers|muzikant|musicus|componist|gitarist|saxofonist|contrabassist|producent|formatie|rockduo|popduo|diskjockey|collectief)\b"#
        return cleaned.range(of: compoundPattern, options: .regularExpression) != nil
    }

    public func line(for track: UnifiedTrackMeta, after previous: UnifiedTrackMeta?, before next: UnifiedTrackMeta? = nil,
                     style: Style, dutch: Bool, database: DatabaseManager,
                     zoneID: String = "default", refresh: Bool = false, now: Date = Date(), prefetch: Bool = false) async -> Line? {
        let day = Int(now.timeIntervalSince1970 / 86_400)
        let tag = EnrichmentConfig.load().cacheTag
        let hostCfgTag = (LLMConfigStore.loadFeatureSettings()[.host] ?? LLMFeatureSetting()).cacheTag
        let personaTag = Self.customPersona
        let hourBucket = style == .auto ? String(Calendar.current.component(.hour, from: now) / 2) : ""
        let key = [
            track.id, previous?.id ?? "", next?.id ?? "", style.rawValue, hourBucket,
            dutch ? "nl" : "en", String(day), "v11", tag, hostCfgTag, personaTag,
        ].joined(separator: "|")
        let previousText = lines[key]?.text
        if !refresh {
            if let known = lines[key] {
                // The track this line was made for is playing now: only from here on it counts as said.
                if !prefetch, let early = prefetched.removeValue(forKey: key) {
                    remember(known, of: track, zoneID: early.zoneID, repeatedArtist: early.repeatedArtist, repeatedAlbum: early.repeatedAlbum)
                }
                return known
            }
            if let running = asking[key] {
                if !prefetch { claimed.insert(key) }
                return await running.value
            }
        }
        let recent = Array((sessionMemory[zoneID] ?? []).suffix(4))
        let artistKey = TrackIdentity.actName(track.artist).lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let albumKey = TrackIdentity.cleanTitle(track.album).lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let repeatedArtist = !artistKey.isEmpty && recent.contains { $0.artistKey == artistKey && $0.toldArtist && $0.trackID != track.id }
        let repeatedAlbum = !albumKey.isEmpty && !OriginalYears.isCollection(track.album) && recent.contains { $0.albumKey == albumKey && $0.toldAlbum && $0.trackID != track.id }
        let ask = self.ask
        let fetchContext = self.fetchContext
        let translate = self.translate
        let avoidLine = refresh ? previousText : nil
        let overBudget = self.overBudget()
        let task = Task<Line?, Never> {
            let heard = await database.timesHeard(track, before: now.addingTimeInterval(-3600))
            let owned = await database.trackCount(artist: track.artist)
            let milestones = await database.trackMilestones(track, now: now)
            let audioMoods = Self.topMoods(from: track)
            let transition = Self.transitionSummary(from: previous, to: track)
            var facts = Self.facts(
                track, after: previous, before: next,
                plays: heard.count, last: heard.last, first: heard.first,
                ownedByArtist: owned, yearTopRank: milestones.yearTopRank,
                isAlbumTopTrack: milestones.isAlbumTopTrack,
                audioMoods: audioMoods, dutch: dutch, now: now
            )
            let ctx = await fetchContext(track, style, dutch, database)
            facts.notes = ctx.notes
            if let label = ctx.label, !label.isEmpty { facts.names.append(label) }
            if let next, next.id != track.id {
                let upNextNote = Self.upNextText(from: track, to: next, dutch: false)
                facts.notes.append("Up next: \(upNextNote)")
                facts.names.append(next.title)
                if !next.artist.isEmpty { facts.names.append(next.artist) }
            }
            if !audioMoods.isEmpty {
                facts.notes.append("Audio mood tags: \(audioMoods.joined(separator: ", "))")
            }
            let effectiveStyle = Style.resolve(style: style, plays: heard.count, listeners: ctx.listeners, now: now)
            guard !facts.sentences.isEmpty || !facts.notes.isEmpty || !ctx.factSentences.isEmpty || !ctx.factCards.isEmpty || !audioMoods.isEmpty || next != nil else { return nil }
            var aiLine: String?
            // A month's AI budget that is used up leaves the facts: the same line, without the model.
            if effectiveStyle != .facts, !overBudget {
                let prompt = Self.prompt(
                    facts, track: track, style: effectiveStyle, dutch: dutch,
                    customPersona: personaTag,
                    avoidRepeatedBio: repeatedArtist || repeatedAlbum,
                    avoidLine: avoidLine
                )
                if let said = await ask(prompt.system, prompt.user).map(Self.tidy), Self.isTrue(said, to: facts) {
                    aiLine = said
                }
            }
            var cards = Self.buildCards(
                aiLine: aiLine, style: effectiveStyle, track: track, next: next,
                audioMoods: audioMoods, facts: facts, ctx: ctx,
                demoteArtist: repeatedArtist, demoteAlbum: repeatedAlbum, dutch: dutch
            )
            if dutch {
                cards = await Self.localizeNarrativeCards(cards, database: database, translate: translate)
            }
            if let aiLine {
                return Line(text: aiLine, ai: true, cards: cards, resolvedStyle: effectiveStyle, transitionSummary: transition)
            }
            if !ctx.factSentences.isEmpty {
                let combined = Array(facts.sentences.prefix(1)) + Array(ctx.factSentences.prefix(2))
                return Line(text: combined.joined(separator: " "), ai: false, cards: cards, resolvedStyle: effectiveStyle, transitionSummary: transition)
            }
            let fallback = !facts.sentences.isEmpty
                ? facts.sentences.prefix(2).joined(separator: " ")
                : (!cards.isEmpty ? cards[0].text : facts.notes.prefix(1).joined(separator: " "))
            return Line(text: fallback, ai: false, cards: cards, resolvedStyle: effectiveStyle, transitionSummary: transition)
        }
        asking[key] = task
        let line = await task.value
        asking[key] = nil
        if let line {
            if lines.count > 500 { lines.removeAll() }
            lines[key] = line
            if prefetch, !claimed.contains(key) {
                prefetched[key] = (zoneID, repeatedArtist, repeatedAlbum)
            } else {
                prefetched[key] = nil
                claimed.remove(key)
                remember(line, of: track, zoneID: zoneID, repeatedArtist: repeatedArtist, repeatedAlbum: repeatedAlbum)
            }
        }
        return line
    }

    /// Notes what the host has told about this track's artist and album, so the next lines do not repeat it.
    private func remember(_ line: Line, of track: UnifiedTrackMeta, zoneID: String, repeatedArtist: Bool, repeatedAlbum: Bool) {
        var log = sessionMemory[zoneID] ?? []
        log.removeAll { $0.trackID == track.id }
        log.append(SessionNote(
            artistKey: TrackIdentity.actName(track.artist).lowercased().trimmingCharacters(in: .whitespacesAndNewlines),
            albumKey: TrackIdentity.cleanTitle(track.album).lowercased().trimmingCharacters(in: .whitespacesAndNewlines),
            trackID: track.id,
            toldArtist: ctxIncludes(line.cards, kind: "biography") || ctxIncludes(line.cards, kind: "artist") || (line.ai && !repeatedArtist),
            toldAlbum: ctxIncludes(line.cards, kind: "album") || (line.ai && !repeatedAlbum)
        ))
        if log.count > 10 { log.removeFirst(log.count - 10) }
        sessionMemory[zoneID] = log
    }

    private func ctxIncludes(_ cards: [Card], kind: String) -> Bool {
        cards.contains { $0.kind == kind }
    }

    private static func topMoods(from track: UnifiedTrackMeta) -> [String] {
        track.moods
            .filter { $0.value >= 0.35 }
            .sorted { $0.value > $1.value }
            .prefix(2)
            .map { $0.key.replacingOccurrences(of: "_", with: " ") }
    }

    static func transitionSummary(from previous: UnifiedTrackMeta?, to track: UnifiedTrackMeta) -> String? {
        guard let previous, previous.id != track.id else { return nil }
        var parts: [String] = []
        if let pb = previous.bpm, pb > 0, let tb = track.bpm, tb > 0 {
            parts.append("\(Int(pb.rounded())) → \(Int(tb.rounded())) BPM")
        }
        if let pk = previous.camelot, !pk.isEmpty, let tk = track.camelot, !tk.isEmpty {
            parts.append(pk.uppercased() == tk.uppercased() ? tk.uppercased() : "\(pk.uppercased()) → \(tk.uppercased())")
        }
        if parts.isEmpty,
           let py = previous.year, let ty = track.year,
           !OriginalYears.isCollection(previous.album), !OriginalYears.isCollection(track.album),
           py != ty {
            parts.append("\(py) → \(ty)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func upNextText(from track: UnifiedTrackMeta, to next: UnifiedTrackMeta, dutch nl: Bool) -> String {
        let label = next.artist.isEmpty ? next.title : "\(next.artist) — \(next.title)"
        let fit = MixFit(from: track, to: next)
        var extras: [String] = []
        if let change = fit.tempoChange.map({ Int($0.rounded()) }) {
            if abs(change) <= 2 {
                extras.append(nl ? "zelfde tempo" : "same tempo")
            } else if abs(change) >= 6 {
                extras.append(nl ? "\(change > 0 ? "+" : "")\(change) BPM" : "\(change > 0 ? "+" : "")\(change) BPM")
            }
        }
        if let key = fit.key {
            switch key {
            case "same": extras.append(nl ? "dezelfde toonsoort" : "same key")
            case "near": extras.append(nl ? "harmonische overgang" : "harmonic mix")
            default: break
            }
        }
        let suffix = extras.isEmpty ? "" : " (\(extras.joined(separator: ", ")))"
        return nl ? "Straks: \(label)\(suffix)." : "Up next: \(label)\(suffix)."
    }

    private static func styleLabel(_ style: Style, dutch nl: Bool) -> String {
        switch style {
        case .facts: nl ? "Feiten" : "Facts"
        case .auto: nl ? "Auto" : "Auto"
        case .warm: nl ? "Warm" : "Warm"
        case .expert: nl ? "Verzamelaar" : "Collector"
        case .night: nl ? "Nachtradio" : "Late night"
        }
    }

    static func buildCards(aiLine: String?, style: Style, track: UnifiedTrackMeta? = nil, next: UnifiedTrackMeta? = nil,
                           audioMoods: [String] = [], facts: Facts, ctx: TrackContext,
                           demoteArtist: Bool = false, demoteAlbum: Bool = false, dutch nl: Bool) -> [Card] {
        var lead: [Card] = []
        var metaCards: [Card] = []
        var songStoryCards: [Card] = []
        var albumStoryCards: [Card] = []
        var releaseNoteCards: [Card] = []
        var artistBioCards: [Card] = []
        var demoted: [Card] = []

        if let aiLine, !aiLine.isEmpty {
            lead.append(Card(tag: styleLabel(style, dutch: nl), source: "AI DJ", text: aiLine, ai: true, kind: "ai", fullText: aiLine))
        }
        if !facts.sentences.isEmpty {
            lead.append(Card(
                tag: nl ? "Jouw bibliotheek" : "Your library",
                source: "RoonSage",
                text: facts.sentences.prefix(2).joined(separator: " "),
                ai: false,
                kind: "library",
                fullText: facts.sentences.joined(separator: " ")
            ))
        }
        if let track, let next, next.id != track.id {
            let upText = upNextText(from: track, to: next, dutch: nl)
            lead.append(Card(
                tag: nl ? "Straks" : "Up next",
                source: "Queue",
                text: upText,
                ai: false,
                kind: "up_next",
                fullText: upText,
                artists: next.artist.isEmpty ? [] : [TrackIdentity.actName(next.artist)]
            ))
        }

        let hasExternalMood = ctx.factCards.contains { $0.kind == "mood" }
        if !ctx.factCards.isEmpty {
            for fc in ctx.factCards {
                let card = Card(tag: fc.tag, source: fc.source, text: fc.text, ai: false,
                                kind: fc.kind, url: fc.url, fullText: fc.fullText ?? fc.text, artists: fc.artists)
                if (demoteArtist && (fc.kind == "artist" || fc.kind == "lineup")) || (demoteAlbum && fc.kind == "album") {
                    demoted.append(card)
                } else {
                    metaCards.append(card)
                }
            }
        } else {
            for s in ctx.factSentences {
                metaCards.append(Card(tag: nl ? "Muziekfeit" : "Music fact", source: nil, text: s, ai: false, kind: "fact", fullText: s))
            }
        }

        if !hasExternalMood && (!audioMoods.isEmpty || track?.ending != nil) {
            var parts: [String] = []
            if !audioMoods.isEmpty {
                parts.append(nl ? "Klanksfeer: \(audioMoods.joined(separator: ", "))" : "Sonic mood: \(audioMoods.joined(separator: ", "))")
            }
            if let ending = track?.ending, !ending.isEmpty {
                let endLabel: String = ending == "fade" ? (nl ? "zachte fade-out" : "smooth fade-out") : (ending == "cold" ? (nl ? "strak slot" : "cold ending") : ending)
                parts.append(nl ? "einde: \(endLabel)" : "ending: \(endLabel)")
            }
            let text = parts.joined(separator: " · ") + "."
            metaCards.append(Card(tag: nl ? "Klank & sfeer" : "Sound & mood", source: "RoonSage", text: text, ai: false, kind: "mood", fullText: text))
        }

        // Order narrative stories: Genius song story -> Wikipedia song -> AudioDB/Wiki album -> Discogs notes -> Wiki/AudioDB artist bio.
        for tc in ctx.triviaCards where tc.kind == "story" {
            songStoryCards.append(Card(tag: tc.tag, source: tc.source, text: tc.text, ai: false,
                                       kind: tc.kind, url: tc.url, fullText: tc.fullText ?? tc.text, artists: tc.artists))
        }
        if let songNote = ctx.songNote, !songNote.isEmpty {
            songStoryCards.append(Card(tag: nl ? "Over het nummer" : "About the song", source: "Wikipedia",
                                       text: Self.trimExtract(songNote, maxChars: 360), ai: false,
                                       kind: "wiki", url: ctx.songURL, fullText: songNote))
        }
        for tc in ctx.triviaCards where tc.kind == "album" {
            let card = Card(tag: tc.tag, source: tc.source, text: tc.text, ai: false,
                            kind: tc.kind, url: tc.url, fullText: tc.fullText ?? tc.text, artists: tc.artists)
            if demoteAlbum { demoted.append(card) } else { albumStoryCards.append(card) }
        }
        if let albumNote = ctx.albumNote, !albumNote.isEmpty {
            let card = Card(tag: nl ? "Over het album" : "About the album", source: "Wikipedia",
                            text: Self.trimExtract(albumNote, maxChars: 360), ai: false,
                            kind: "album", url: ctx.albumURL, fullText: albumNote)
            if demoteAlbum { demoted.append(card) } else { albumStoryCards.append(card) }
        }
        for tc in ctx.triviaCards where tc.kind == "notes" {
            let card = Card(tag: tc.tag, source: tc.source, text: tc.text, ai: false,
                            kind: tc.kind, url: tc.url, fullText: tc.fullText ?? tc.text, artists: tc.artists)
            if demoteAlbum { demoted.append(card) } else { releaseNoteCards.append(card) }
        }
        if let artistNote = ctx.artistNote, !artistNote.isEmpty {
            let card = Card(tag: nl ? "Over de artiest" : "About the artist", source: "Wikipedia",
                            text: Self.trimExtract(artistNote, maxChars: 360), ai: false,
                            kind: "biography", url: ctx.artistURL, fullText: artistNote)
            if demoteArtist { demoted.append(card) } else { artistBioCards.append(card) }
        }
        for tc in ctx.triviaCards where tc.kind == "biography" {
            let card = Card(tag: tc.tag, source: tc.source, text: tc.text, ai: false,
                            kind: tc.kind, url: tc.url, fullText: tc.fullText ?? tc.text, artists: tc.artists)
            if demoteArtist { demoted.append(card) } else { artistBioCards.append(card) }
        }
        for tc in ctx.triviaCards where !["story", "album", "notes", "biography"].contains(tc.kind) {
            releaseNoteCards.append(Card(tag: tc.tag, source: tc.source, text: tc.text, ai: false,
                                         kind: tc.kind, url: tc.url, fullText: tc.fullText ?? tc.text, artists: tc.artists))
        }

        let bestSong = Self.pickBestStory(songStoryCards, preferDutch: nl)
        let bestAlbum = Self.pickBestStory(albumStoryCards, preferDutch: nl)
        var bestNotes = Self.pickBestStory(releaseNoteCards, preferDutch: nl)
        let bestArtist = Self.pickBestStory(artistBioCards, preferDutch: nl)

        // Drop Discogs release notes if they repeat the album overview or recording location card.
        if let notesCard = bestNotes {
            let notesText = notesCard.fullText ?? notesCard.text
            let recText = metaCards.filter { $0.kind == "recording" }.map(\.text).joined(separator: " ")
            if let albumCard = bestAlbum, storiesOverlap(albumCard.fullText ?? albumCard.text, notesText) {
                bestNotes = nil
            } else if !recText.isEmpty, storiesOverlap(recText, notesText) {
                bestNotes = nil
            }
        }

        // Cross-card metadata fact pruning so micro-cards don't repeat the narrative cards.
        let albumBlob = (bestAlbum?.fullText ?? bestAlbum?.text ?? "").lowercased()
        let artistBlob = (bestArtist?.fullText ?? bestArtist?.text ?? "").lowercased()
        let prunedMeta = metaCards.filter { card in
            switch card.kind {
            case "album":
                guard !albumBlob.isEmpty else { return true }
                let low = card.text.lowercased()
                let hasMilestone = low.contains("debuutalbum") || low.contains("debut")
                    || low.contains("laatste") || low.contains("final")
                    || low.contains("op deze dag") || low.contains("exact day")
                if hasMilestone { return true }
                if let year = card.text.range(of: #"\b(19|20)\d{2}\b"#, options: .regularExpression).map({ String(card.text[$0]) }),
                   albumBlob.contains(year) {
                    return false
                }
                return true
            case "artist":
                guard !artistBlob.isEmpty else { return true }
                let hasYear = card.text.range(of: #"\b(19|20)\d{2}\b"#, options: .regularExpression)
                    .map { artistBlob.contains(String(card.text[$0])) } ?? false
                let originMatch = card.text.range(of: #"(?:komt uit|is from)\s+([^(\n·.]+)"#, options: .regularExpression)
                    .map { m -> String in
                        let sub = String(card.text[m])
                        return sub.replacingOccurrences(of: #"^(?:komt uit|is from)\s+"#, with: "", options: .regularExpression)
                            .trimmingCharacters(in: .whitespaces).lowercased()
                    }
                let hasOrigin = originMatch.map { !$0.isEmpty && artistBlob.contains($0) } ?? false
                return !(hasYear || hasOrigin)
            case "lineup":
                guard !artistBlob.isEmpty else { return true }
                let body = card.text.split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init) ?? card.text
                let names = body.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                    .filter { $0.count >= 4 }
                let hits = names.filter { artistBlob.contains($0) }.count
                return hits < 2
            case "release":
                guard !albumBlob.isEmpty else { return true }
                let hasStyles = card.text.lowercased().contains("stijl:") || card.text.lowercased().contains("style:")
                if hasStyles { return true }
                if let label = card.text.range(of: #"(?:op|on)\s+([^,(.\n]+)"#, options: .regularExpression).map({ m -> String in
                    String(card.text[m]).replacingOccurrences(of: #"^(?:op|on)\s+"#, with: "", options: .regularExpression)
                        .trimmingCharacters(in: .whitespaces).lowercased()
                }), !label.isEmpty, albumBlob.contains(label) {
                    return false
                }
                return true
            default:
                return true
            }
        }

        // Put distinct stories first; demote any story that repeats the AI DJ intro.
        let pickedStories = [bestSong, bestAlbum, bestNotes, bestArtist].compactMap { $0 }
        var freshStories: [Card] = []
        for card in pickedStories {
            if let aiLine, !aiLine.isEmpty, storiesOverlap(aiLine, card.fullText ?? card.text) {
                demoted.insert(card, at: 0)
            } else {
                freshStories.append(card)
            }
        }

        var themeCard: Card?
        if let summary = ctx.themeSummary, !summary.isEmpty {
            let overlapsSong = bestSong.map { storiesOverlap($0.fullText ?? $0.text, summary) } ?? false
            if !overlapsSong {
                let prefix = ctx.themes.isEmpty ? "" : (nl ? "Thema's: \(ctx.themes.joined(separator: ", ")) · " : "Themes: \(ctx.themes.joined(separator: ", ")) · ")
                let text = "\(prefix)\(summary)"
                themeCard = Card(tag: nl ? "Tekstthema" : "Lyric theme", source: "Apple Intelligence",
                                 text: Self.trimExtract(text, maxChars: 320), ai: false,
                                 kind: "theme", fullText: text)
            }
        }

        let crossLinks = prunedMeta.filter { $0.kind == "cross_link" }
        let otherMeta = prunedMeta.filter { $0.kind != "cross_link" }
        let themeList = themeCard.map { [$0] } ?? []
        let ordered = lead + freshStories + crossLinks + themeList + otherMeta + demoted

        var seen = Set<String>()
        var out: [Card] = []
        for card in ordered {
            let trimmed = card.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            out.append(Card(tag: card.tag, source: card.source, text: trimmed, ai: card.ai,
                            kind: card.kind, url: card.url, fullText: card.fullText ?? trimmed, artists: card.artists))
            if out.count >= 8 { break }
        }
        return out
    }

    private static let translatableKinds: Set<String> = ["story", "wiki", "album", "biography", "notes"]

    private static func localizeNarrativeCards(_ cards: [Card], database: DatabaseManager, translate: Translate) async -> [Card] {
        let needsWork = cards.contains { card in
            translatableKinds.contains(card.kind) && !card.ai
                && (card.fullText ?? card.text).count >= 20
                && !EditorialTranslator.isDutch(card.fullText ?? card.text)
        }
        if needsWork { await EditorialTranslator.shared.beginInteractive() }
        var out: [Card] = []
        out.reserveCapacity(cards.count)
        for card in cards {
            guard translatableKinds.contains(card.kind), !card.ai else {
                out.append(card)
                continue
            }
            let source = card.fullText ?? card.text
            guard source.count >= 20, !EditorialTranslator.isDutch(source) else {
                out.append(card)
                continue
            }
            if let translated = await translate(source, database), !translated.isEmpty {
                out.append(Card(
                    tag: card.tag,
                    source: card.source,
                    text: Self.trimExtract(translated, maxChars: 360),
                    ai: false,
                    kind: card.kind,
                    url: card.url,
                    fullText: translated,
                    artists: card.artists
                ))
            } else {
                out.append(card)
            }
        }
        if needsWork { await EditorialTranslator.shared.endInteractive() }
        return out
    }

    private static func looksDutch(_ text: String) -> Bool {
        EditorialTranslator.isDutch(text)
    }

    private static func storiesOverlap(_ a: String, _ b: String) -> Bool {
        func tokens(_ s: String) -> Set<String> {
            Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 4 })
        }
        let setA = tokens(a)
        let setB = tokens(b)
        let minCount = min(setA.count, setB.count)
        guard minCount >= 6 else { return false }
        let overlap = Double(setA.intersection(setB).count) / Double(minCount)
        return overlap >= 0.45
    }

    /// Picks the single best card inside one narrative angle, preferring Dutch prose when requested (else longer text).
    private static func pickBestStory(_ cards: [Card], preferDutch: Bool) -> Card? {
        guard !cards.isEmpty else { return nil }
        return cards.sorted { lhs, rhs in
            let lNL = preferDutch && looksDutch(lhs.fullText ?? lhs.text)
            let rNL = preferDutch && looksDutch(rhs.fullText ?? rhs.text)
            if lNL != rNL { return lNL }
            return (lhs.fullText ?? lhs.text).count > (rhs.fullText ?? rhs.text).count
        }.first
    }

    // MARK: - Facts

    static func facts(_ t: UnifiedTrackMeta, after previous: UnifiedTrackMeta?, before next: UnifiedTrackMeta? = nil,
                      plays: Int, last: Date?, first: Date? = nil, ownedByArtist: Int,
                      yearTopRank: Int? = nil, isAlbumTopTrack: Bool = false, audioMoods: [String] = [],
                      dutch nl: Bool, now: Date) -> Facts {
        var strong: [String] = [], plain: [String] = []
        let calendar = Calendar.current
        // On a collection the year may be that of the collection, and then the line would be wrong.
        if let year = t.year, !OriginalYears.isCollection(t.album), !OriginalYears.looksReissued(t.album), (1902...calendar.component(.year, from: now)).contains(year) {
            let age = calendar.component(.year, from: now) - year
            if age >= 10, age % 5 == 0 {
                strong.append(nl ? "Deze muziek uit \(year) bestaat dit jaar \(age) jaar." : "This music from \(year) turns \(age) this year.")
            } else {
                plain.append(nl ? "Deze muziek komt uit \(year)." : "This music is from \(year).")
            }
        }
        if t.isLive {
            plain.append(nl ? "Een live-opname." : "A live recording.")
        }
        if let rank = yearTopRank, (1...10).contains(rank) {
            strong.append(nl ? "Dit nummer staat op #\(rank) in jouw jaaroverzicht." : "This song is #\(rank) in your year in review.")
        }
        if isAlbumTopTrack, !t.album.isEmpty, !OriginalYears.isCollection(t.album) {
            strong.append(nl ? "Jouw meest gedraaide nummer van \(t.album)." : "Your most-played track from \(t.album).")
        }
        if plays == 0 {
            strong.append(nl ? "Voor zover RoonSage weet, hoor je dit voor het eerst." : "As far as RoonSage knows, you are hearing this for the first time.")
        } else if let last {
            let days = max(0, Int(now.timeIntervalSince(last) / 86_400))
            let ago = Self.ago(days: days, dutch: nl)
            let times = nl ? (plays == 1 ? "één keer" : "\(plays) keer") : (plays == 1 ? "once" : "\(plays) times")
            let sentence = nl ? "Je hoorde dit al \(times), voor het laatst \(ago)." : "You have heard this \(times) before, last \(ago)."
            if days >= 180 || plays >= 20 { strong.append(sentence) } else { plain.append(sentence) }
        }
        if let first, plays >= 2, now.timeIntervalSince(first) > 180 * 86_400 {
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: nl ? "nl_NL" : "en_US")
            fmt.dateFormat = "MMMM yyyy"
            let label = fmt.string(from: first)
            let years = Int(now.timeIntervalSince(first) / (365.25 * 86_400))
            if years >= 3 {
                plain.append(nl
                    ? "Al \(years) jaar in jouw rotatie — je draaide dit voor het eerst in \(label)."
                    : "In your rotation for \(years) years — you first played this in \(label).")
            } else {
                plain.append(nl ? "Je draaide dit voor het eerst in \(label)." : "You first played this in \(label).")
            }
        }
        if ownedByArtist >= 2, !t.artist.isEmpty {
            plain.append(nl ? "In je bibliotheek staan \(ownedByArtist) nummers van \(t.artist)." : "Your library holds \(ownedByArtist) songs by \(t.artist).")
        }
        if let previous, previous.id != t.id {
            let sameArtist = !t.artist.isEmpty && TrackIdentity.actName(t.artist).lowercased() == TrackIdentity.actName(previous.artist).lowercased()
            let sameAlbum = sameArtist && !t.album.isEmpty && TrackIdentity.cleanTitle(t.album).lowercased() == TrackIdentity.cleanTitle(previous.album).lowercased()
            if sameAlbum, !OriginalYears.isCollection(t.album) {
                plain.append(nl ? "Verder op hetzelfde album, \(t.album)." : "Staying on the same album, \(t.album).")
            } else if sameArtist {
                plain.append(nl ? "Twee nummers op rij van \(TrackIdentity.actName(t.artist))." : "Two songs in a row by \(TrackIdentity.actName(t.artist)).")
            }
            if let py = previous.year, let ty = t.year,
               !OriginalYears.isCollection(previous.album), !OriginalYears.isCollection(t.album),
               abs(ty - py) >= 15 {
                let diff = abs(ty - py)
                let dir = ty < py ? (nl ? "terug" : "back") : (nl ? "vooruit" : "forward")
                plain.append(nl ? "Een sprong van \(diff) jaar \(dir) in de tijd, van \(py) naar \(ty)." : "A jump of \(diff) years \(dir) in time, from \(py) to \(ty).")
            }
            if let pe = previous.energy, let te = t.energy, abs(te - pe) >= 0.30 {
                let dir = te > pe ? (nl ? "omhoog" : "up") : (nl ? "omlaag" : "down")
                plain.append(nl ? "De energie schakelt merkbaar \(dir)." : "The energy shifts noticeably \(dir).")
            }
            let fit = MixFit(from: previous, to: t)
            if let change = fit.tempoChange.map({ Int($0.rounded()) }), let key = fit.key {
                let same = key == "same"
                if abs(change) <= 2, key != "far" {
                    plain.append(nl ? "Het houdt het tempo van het vorige nummer vast\(same ? ", in dezelfde toonsoort" : "")."
                        : "It keeps the tempo of the song before\(same ? ", in the same key" : "").")
                } else if abs(change) >= 15 {
                    plain.append(nl ? "Het tempo gaat \(abs(change)) slagen per minuut \(change > 0 ? "omhoog" : "omlaag")."
                        : "The tempo goes \(change > 0 ? "up" : "down") by \(abs(change)) beats per minute.")
                }
            }
        }
        return Facts(sentences: strong + plain, names: [t.title, t.artist, t.album, previous?.title ?? "", previous?.artist ?? "", next?.title ?? "", next?.artist ?? "", "RoonSage"])
    }

    static func ago(days: Int, dutch nl: Bool) -> String {
        switch days {
        case 0: nl ? "vandaag" : "today"
        case 1: nl ? "gisteren" : "yesterday"
        case 2..<14: nl ? "\(days) dagen geleden" : "\(days) days ago"
        case 14..<60: nl ? "\(days / 7) weken geleden" : "\(days / 7) weeks ago"
        case 60..<730: nl ? "\(days / 30) maanden geleden" : "\(days / 30) months ago"
        default: nl ? "\(days / 365) jaar geleden" : "\(days / 365) years ago"
        }
    }

    // MARK: - Words

    static func prompt(_ facts: Facts, track: UnifiedTrackMeta, style: Style, dutch: Bool,
                       customPersona: String = "", avoidRepeatedBio: Bool = false, avoidLine: String? = nil) -> (system: String, user: String) {
        let voice = switch style {
        case .facts, .auto: ""
        case .warm: "Warm, enthusiastic and personal, like a knowledgeable music-loving friend telling a cool story behind the record."
        case .expert: "Sharp, insightful and precise, like a seasoned music historian or vinyl collector sharing crisp trivia without showing off."
        case .night: "Quiet, atmospheric and unhurried, like a late-night radio host sharing one intriguing detail before letting the music breathe."
        }
        let hasNotes = !facts.notes.isEmpty
        let lang = dutch ? "Dutch, and address the listener with \"je\"" : "English"
        var directives = ""
        if !customPersona.isEmpty {
            directives += "\nListener style preference: \(customPersona)"
        }
        if avoidRepeatedBio {
            directives += "\nAvoid repeating general artist bio or album overview (already shared earlier in this session). Focus on this specific song's story, credits, transition, mood, or listener memory instead — keep it fresh and concise."
        }
        if let avoidLine, !avoidLine.isEmpty {
            directives += "\nTell a completely different angle than this previous intro: \(avoidLine)"
        }
        let system: String
        var user = "Song: \(track.title)\nArtist: \(track.artist)\n"
        if !track.album.isEmpty { user += "Album: \(track.album)\n" }
        if hasNotes {
            system = """
                You are a radio host introducing a song with a vivid, factual mini-story. Voice: \(voice)
                Write in \(lang). Write 3 to 4 vivid, natural sentences (roughly 55 to 95 words). No greeting, no emoji, no quotation marks.
                Lead with the single most intriguing concrete detail or anecdote from Background notes (recording studio, sample/cover connection, song origin story, album milestone, or producer craft) rather than a generic encyclopedia opener, and weave in a Listener library fact when it adds warmth.
                Use ONLY the facts provided below. Never invent years, chart positions, sales figures, studio locations, people or trivia that are not in the notes.
                Only write numbers as digits if those exact digits appear in the notes; keep written-out ordinals like fifth/fourth as words (e.g. vijfde/vierde).\(directives)
                """
            user += "Background notes:\n" + facts.notes.map { "- \($0)" }.joined(separator: "\n")
            if !facts.sentences.isEmpty {
                user += "\nListener library facts:\n" + facts.sentences.map { "- \($0)" }.joined(separator: "\n")
            }
        } else {
            system = """
                You are a radio host who says one or two short lines at the start of a song. Voice: \(voice)
                Write in \(lang). One or two sentences, at most 35 words. No greeting, no emoji, no quotation marks.
                Use only the facts you get. Never add anything you know about the song, the artist, its lyrics, its sound or its history.
                Write every number in digits, exactly as given. Leave out facts that do not help the line.\(directives)
                """
            user += "Facts:\n" + facts.sentences.map { "- \($0)" }.joined(separator: "\n")
        }
        return (system, user)
    }

    static func tidy(_ s: String) -> String {
        s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"“”„")))
    }

    /// Extracts canonical numeric values so localized formatting (`50.000` vs `50k`, `1,2 mln` vs `1.2M`)
    /// and decades derived from 4-digit years (`1984` -> `80`/`1980`) pass without admitting invented numbers.
    private static func extractNumbers(_ s: String, expandDerivatives: Bool) -> Set<String> {
        var result = Set<String>()
        var remainder = s

        // Scaled counts: "50k", "1.2M", "2,3 mln", "2,3 miljoen", "1.5 million"
        let scaledPattern = try? NSRegularExpression(pattern: #"(\d+(?:[.,]\d+)?)\s*(k|mln|miljoen|million|m)\b"#, options: .caseInsensitive)
        if let scaledPattern {
            let ns = remainder as NSString
            let matches = scaledPattern.matches(in: remainder, range: NSRange(location: 0, length: ns.length))
            for m in matches.reversed() {
                let numStr = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: ",", with: ".")
                let unit = ns.substring(with: m.range(at: 2)).lowercased()
                if let val = Double(numStr) {
                    let mult: Double = (unit == "k") ? 1_000 : 1_000_000
                    result.insert(String(Int((val * mult).rounded())))
                }
                remainder = (remainder as NSString).replacingCharacters(in: m.range, with: " ")
            }
        }

        // Thousands-grouped integers: "50.000", "2,340,000"
        let groupedPattern = try? NSRegularExpression(pattern: #"\b\d{1,3}(?:[.,]\d{3})+\b"#)
        if let groupedPattern {
            let ns = remainder as NSString
            let matches = groupedPattern.matches(in: remainder, range: NSRange(location: 0, length: ns.length))
            for m in matches.reversed() {
                let raw = ns.substring(with: m.range)
                result.insert(raw.filter(\.isNumber))
                remainder = (remainder as NSString).replacingCharacters(in: m.range, with: " ")
            }
        }

        // Plain integer runs (including "'80" / "80s" -> "80")
        for token in remainder.split(whereSeparator: { !$0.isNumber }) {
            let num = String(token)
            result.insert(num)
            if expandDerivatives, num.count == 4, let year = Int(num), (1900...2099).contains(year) {
                let decade = (year / 10) * 10
                result.insert(String(decade))
                result.insert(String(format: "%02d", decade % 100))
            }
        }
        return result
    }

    /// Whether a line stays with the facts, as far as that can be checked: every number has to be grounded,
    /// and when there are no editorial background notes every capitalized name has to be present verbatim too.
    static func isTrue(_ line: String, to facts: Facts) -> Bool {
        guard (15...760).contains(line.count) else { return false }
        let source = (facts.sentences + facts.notes + facts.names).joined(separator: " ")
        let allowed = extractNumbers(source, expandDerivatives: true)
        let claimed = extractNumbers(line, expandDerivatives: false)
        guard claimed.isSubset(of: allowed) else { return false }
        guard facts.notes.isEmpty else { return true }
        func words(_ s: String) -> [String] { s.split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let known = Set(words(source).map { $0.lowercased() })
        for sentence in line.split(whereSeparator: { ".!?:".contains($0) }) {
            // The first word has a capital anyway; "I" is no name.
            for word in words(String(sentence)).dropFirst() where word.first?.isUppercase == true && word.count > 1 {
                if !known.contains(word.lowercased()) { return false }
            }
        }
        return true
    }
}

extension DatabaseManager {
    /// Local label and top genres for the DJ host's background context.
    func trackHostMeta(_ track: UnifiedTrackMeta) async -> (label: String?, genres: [String]) {
        (try? await pool.read { db in
            let row = try Row.fetchOne(db, sql: """
                SELECT t.match_key, f.label
                FROM tracks t
                LEFT JOIN track_audio_features f ON f.match_key = t.match_key
                WHERE t.id = ?
                """, arguments: [track.id])
            let matchKey = (row?["match_key"] as String?) ?? ""
            let rawLabel = (row?["label"] as String?)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = (rawLabel?.isEmpty == false) ? rawLabel : nil

            var genres = try String.fetchAll(db, sql: "SELECT genre FROM track_genres WHERE track_id = ? LIMIT 3", arguments: [track.id])
            if genres.isEmpty, !matchKey.isEmpty {
                genres = try String.fetchAll(db, sql: "SELECT genre FROM track_mb_genres WHERE match_key = ? LIMIT 3", arguments: [matchKey])
            }
            if genres.isEmpty, !matchKey.isEmpty {
                genres = try String.fetchAll(db, sql: "SELECT genre FROM track_deezer_genres WHERE match_key = ? LIMIT 3", arguments: [matchKey])
            }
            return (label, genres.filter { !$0.isEmpty })
        }) ?? (nil, [])
    }

    /// How often a song was heard, when last and when first, across both Roon history and imported listens.
    func timesHeard(_ t: UnifiedTrackMeta, before: Date) async -> (count: Int, last: Date?, first: Date?) {
        (try? await pool.read { db in
            let iso = ISO8601DateFormatter()
            let cutoff = iso.string(from: before)
            let r: Row?
            if let fetched = try? Row.fetchOne(db, sql: """
                SELECT COUNT(*) AS n, MAX(played_at) AS last, MIN(played_at) AS first FROM (
                    SELECT played_at FROM listening_history
                    WHERE artist = ? COLLATE NOCASE AND title = ? COLLATE NOCASE AND played_at < ?
                    UNION ALL
                    SELECT played_at FROM imported_listens
                    WHERE include_in_stats = 1 AND artist = ? COLLATE NOCASE AND title = ? COLLATE NOCASE AND played_at < ?
                )
                """, arguments: [t.artist, t.title, cutoff, t.artist, t.title, cutoff]) {
                r = fetched
            } else {
                r = try Row.fetchOne(db, sql: """
                    SELECT COUNT(*) AS n, MAX(played_at) AS last, MIN(played_at) AS first FROM listening_history
                    WHERE artist = ? COLLATE NOCASE AND title = ? COLLATE NOCASE AND played_at < ?
                    """, arguments: [t.artist, t.title, cutoff])
            }
            return (
                r?["n"] ?? 0,
                (r?["last"] as String?).flatMap { iso.date(from: $0) },
                (r?["first"] as String?).flatMap { iso.date(from: $0) }
            )
        }) ?? (0, nil, nil)
    }

    /// Counts distinct tracks by this artist, including collaborations where the primary artist matches.
    func trackCount(artist: String) async -> Int {
        let primary = TrackIdentity.actName(artist).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !primary.isEmpty else { return 0 }
        return (try? await pool.read { db in
            let escaped = primary
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            return try Int.fetchOne(db, sql: """
                SELECT COUNT(DISTINCT match_key) FROM tracks
                WHERE artist = ? COLLATE NOCASE
                   OR artist = ? COLLATE NOCASE
                   OR artist LIKE ? ESCAPE '\\' COLLATE NOCASE
                   OR artist LIKE ? ESCAPE '\\' COLLATE NOCASE
                   OR artist LIKE ? ESCAPE '\\' COLLATE NOCASE
                   OR artist LIKE ? ESCAPE '\\' COLLATE NOCASE
                   OR artist LIKE ? ESCAPE '\\' COLLATE NOCASE
                """, arguments: [
                    artist,
                    primary,
                    "\(escaped) feat.%",
                    "\(escaped) ft.%",
                    "\(escaped) & %",
                    "\(escaped), %",
                    "% & \(escaped)",
                ]) ?? 0
        }) ?? 0
    }

    /// Personal listening milestones: current-year Top 10 rank and whether this is the user's most-played track on the album.
    func trackMilestones(_ t: UnifiedTrackMeta, now: Date) async -> (yearTopRank: Int?, isAlbumTopTrack: Bool) {
        guard !t.artist.isEmpty, !t.title.isEmpty else { return (nil, false) }
        return (try? await pool.read { db in
            let year = Calendar(identifier: .gregorian).component(.year, from: now)
            let yearPrefix = "\(year)-%"
            let topRows: [Row]
            if let combined = try? Row.fetchAll(db, sql: """
                SELECT LOWER(artist) AS a, LOWER(title) AS t, COUNT(*) AS c FROM (
                    SELECT artist, title, played_at FROM listening_history WHERE played_at LIKE ?
                    UNION ALL
                    SELECT artist, title, played_at FROM imported_listens WHERE include_in_stats = 1 AND played_at LIKE ?
                )
                GROUP BY LOWER(artist), LOWER(title)
                ORDER BY c DESC
                LIMIT 10
                """, arguments: [yearPrefix, yearPrefix]) {
                topRows = combined
            } else {
                topRows = try Row.fetchAll(db, sql: """
                    SELECT LOWER(artist) AS a, LOWER(title) AS t, COUNT(*) AS c FROM listening_history
                    WHERE played_at LIKE ?
                    GROUP BY LOWER(artist), LOWER(title)
                    ORDER BY c DESC
                    LIMIT 10
                    """, arguments: [yearPrefix])
            }
            let targetArtist = t.artist.lowercased()
            let targetTitle = t.title.lowercased()
            var rank: Int?
            for (idx, row) in topRows.enumerated() {
                if (row["a"] as String?) == targetArtist && (row["t"] as String?) == targetTitle {
                    rank = idx + 1
                    break
                }
            }

            var isAlbumTop = false
            if !t.album.isEmpty, !OriginalYears.isCollection(t.album) {
                let albumTracks = try Int.fetchOne(db, sql: """
                    SELECT COUNT(DISTINCT match_key) FROM tracks
                    WHERE artist = ? COLLATE NOCASE AND album = ? COLLATE NOCASE
                    """, arguments: [t.artist, t.album]) ?? 0
                if albumTracks >= 3 {
                    let albumPlays: [Row]
                    if let combined = try? Row.fetchAll(db, sql: """
                        SELECT LOWER(h.title) AS t, COUNT(*) AS c FROM (
                            SELECT artist, title FROM listening_history
                            UNION ALL
                            SELECT artist, title FROM imported_listens WHERE include_in_stats = 1
                        ) h
                        JOIN tracks tr ON tr.artist = h.artist COLLATE NOCASE AND tr.title = h.title COLLATE NOCASE
                        WHERE tr.artist = ? COLLATE NOCASE AND tr.album = ? COLLATE NOCASE
                        GROUP BY LOWER(h.title)
                        ORDER BY c DESC
                        LIMIT 1
                        """, arguments: [t.artist, t.album]) {
                        albumPlays = combined
                    } else {
                        albumPlays = []
                    }
                    if let top = albumPlays.first,
                       (top["t"] as String?) == targetTitle,
                       (top["c"] as Int? ?? 0) >= 3 {
                        isAlbumTop = true
                    }
                }
            }
            return (rank, isAlbumTop)
        }) ?? (nil, false)
    }
}
