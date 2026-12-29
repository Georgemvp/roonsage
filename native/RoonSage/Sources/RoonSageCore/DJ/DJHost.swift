import AudioAnalysis
import Foundation
import GRDB

/// Tells a short story about the song that plays. Combines library facts (year, play count, artist count, tempo/key
/// transition) with cached Wikipedia summaries (song, album, artist) and local label/genre metadata. The idea of a
/// host between the songs comes from SUB/WAVE (github.com/perminder-klair/subwave, MIT).
public actor DJHost {

    public enum Style: String, Sendable, CaseIterable {
        /// The facts themselves, without AI.
        case facts
        case warm, expert, night
    }

    /// Background context gathered for the host: local label/genres, cached Wikipedia notes, and optional enrichment.
    public struct TrackContext: Sendable, Equatable {
        public var label: String?
        public var genres: [String] = []
        public var songNote: String?
        public var albumNote: String?
        public var artistNote: String?
        public var factSentences: [String] = []
        public var extraNotes: [String] = []
        public var factCards: [EnrichedFactCard] = []
        public var triviaCards: [EnrichedFactCard] = []

        public init(label: String? = nil, genres: [String] = [], songNote: String? = nil,
                    albumNote: String? = nil, artistNote: String? = nil,
                    factSentences: [String] = [], extraNotes: [String] = [],
                    factCards: [EnrichedFactCard] = [], triviaCards: [EnrichedFactCard] = []) {
            self.label = label
            self.genres = genres
            self.songNote = songNote
            self.albumNote = albumNote
            self.artistNote = artistNote
            self.factSentences = factSentences
            self.extraNotes = extraNotes
            self.factCards = factCards
            self.triviaCards = triviaCards
        }

        public var notes: [String] {
            var out: [String] = []
            if let songNote, !songNote.isEmpty { out.append("Song: \(songNote)") }
            if let albumNote, !albumNote.isEmpty { out.append("Album: \(albumNote)") }
            if let artistNote, !artistNote.isEmpty { out.append("Artist: \(artistNote)") }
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

    public struct Card: Sendable, Equatable {
        public let tag: String
        public let source: String?
        public let text: String
        public let ai: Bool

        public init(tag: String, source: String?, text: String, ai: Bool) {
            self.tag = tag
            self.source = source
            self.text = text
            self.ai = ai
        }
    }

    public struct Line: Sendable, Equatable {
        public let text: String
        public let ai: Bool
        public let cards: [Card]

        public init(text: String, ai: Bool, cards: [Card] = []) {
            self.text = text
            self.ai = ai
            self.cards = cards
        }
    }

    typealias Ask = @Sendable (_ system: String, _ user: String) async -> String?
    typealias FetchContext = @Sendable (_ track: UnifiedTrackMeta, _ style: Style, _ dutch: Bool, _ database: DatabaseManager) async -> TrackContext

    private let ask: Ask
    private let fetchContext: FetchContext
    private var lines: [String: Line] = [:]
    private var asking: [String: Task<Line?, Never>] = [:]

    static let noContext: FetchContext = { _, _, _, _ in TrackContext() }

    public func clearCache() {
        lines.removeAll()
    }

    init(ask: @escaping Ask = DJHost.askLLM, fetchContext: @escaping FetchContext = DJHost.noContext) {
        self.ask = ask
        self.fetchContext = fetchContext
    }

    static let askLLM: Ask = { system, user in
        guard let config = LLMConfigStore.resolve(for: .host) else { return nil }
        guard config.provider == .ollama || !config.apiKey.isEmpty else { return nil }
        return try? await LLMClient.shared.complete(system: system, user: user, config: config, temperature: 0.8, maxTokens: 2200, purpose: .host)
    }

    static let liveContext: FetchContext = { track, style, dutch, database in
        let cfg = EnrichmentConfig.load()
        let meta = await database.trackHostMeta(track)
        let artist = TrackIdentity.primaryArtist(track.artist).trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSong = TrackIdentity.cleanTitle(track.title).trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAlbum = TrackIdentity.cleanTitle(track.album).trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = dutch ? "nl" : "en"

        async let enrichedTask = LibraryEnricher.enrich(track: track, dutch: dutch, database: database, config: cfg, interactive: true)

        let fetchWiki = style != .facts && cfg.mode != .off && cfg.wikipediaEnabled
        let readCachedWiki = cfg.mode != .off && cfg.wikipediaEnabled
        async let songNote: String? = readCachedWiki ? cachedWikiNote(
            entityType: "dj_song",
            entityKey: "\(artist.lowercased())|\(cleanSong.lowercased())",
            kind: kind,
            database: database,
            maxAgeDays: cfg.ttlDays,
            skip: cleanSong.isEmpty || artist.isEmpty,
            cacheOnly: !fetchWiki
        ) {
            await fetchSongSummary(song: cleanSong, artist: artist, dutch: dutch)
        } : nil
        async let albumNote: String? = readCachedWiki ? cachedWikiNote(
            entityType: "dj_album",
            entityKey: "\(artist.lowercased())|\(cleanAlbum.lowercased())",
            kind: kind,
            database: database,
            maxAgeDays: cfg.ttlDays,
            skip: cleanAlbum.isEmpty || artist.isEmpty || OriginalYears.isCollection(track.album),
            cacheOnly: !fetchWiki
        ) {
            await fetchAlbumSummary(album: cleanAlbum, artist: artist, dutch: dutch)
        } : nil
        async let artistNote: String? = readCachedWiki ? cachedWikiNote(
            entityType: "dj_artist",
            entityKey: artist.lowercased(),
            kind: kind,
            database: database,
            maxAgeDays: cfg.ttlDays,
            skip: artist.isEmpty,
            cacheOnly: !fetchWiki
        ) {
            await fetchArtistSummary(artist: artist, dutch: dutch)
        } : nil

        let bundle = await enrichedTask
        return TrackContext(
            label: meta.label ?? bundle.album?.discogsLabel ?? bundle.album?.audiodbLabel ?? bundle.artist?.audiodbLabel,
            genres: meta.genres,
            songNote: await songNote,
            albumNote: await albumNote,
            artistNote: await artistNote,
            factSentences: bundle.factSentences(dutch: dutch),
            extraNotes: bundle.backgroundNotes(includeBio: style != .facts, dutch: dutch),
            factCards: bundle.factCards(dutch: dutch),
            triviaCards: bundle.triviaCards(dutch: dutch)
        )
    }

    /// Pre-warms Wikipedia artist and album summaries into the same `editorial_cache` keys used by `DJHost`.
    static func warmWikipedia(artist: String, album: String, dutch: Bool, database: DatabaseManager, maxAgeDays: Int) async -> Bool {
        let primary = TrackIdentity.primaryArtist(artist).trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAlbum = TrackIdentity.cleanTitle(album).trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = dutch ? "nl" : "en"
        guard !primary.isEmpty else { return false }

        async let artistHit = cachedWikiNote(
            entityType: "dj_artist",
            entityKey: primary.lowercased(),
            kind: kind,
            database: database,
            maxAgeDays: maxAgeDays,
            skip: false
        ) {
            await fetchArtistSummary(artist: primary, dutch: dutch)
        }
        async let albumHit = cachedWikiNote(
            entityType: "dj_album",
            entityKey: "\(primary.lowercased())|\(cleanAlbum.lowercased())",
            kind: kind,
            database: database,
            maxAgeDays: maxAgeDays,
            skip: cleanAlbum.isEmpty || OriginalYears.isCollection(album)
        ) {
            await fetchAlbumSummary(album: cleanAlbum, artist: primary, dutch: dutch)
        }
        let a = await artistHit
        let b = await albumHit
        return a != nil || b != nil
    }

    private static func cachedWikiNote(
        entityType: String,
        entityKey: String,
        kind: String,
        database: DatabaseManager,
        maxAgeDays: Int,
        skip: Bool,
        cacheOnly: Bool = false,
        fetch: @Sendable () async -> String?
    ) async -> String? {
        guard !skip, !entityKey.isEmpty else { return nil }
        switch await database.cachedEnrichmentEditorial(entityType: entityType, entityKey: entityKey, kind: kind, maxAgeDays: maxAgeDays) {
        case .fresh(let editorial):
            return editorial?.body
        case .stale, .missing:
            if cacheOnly { return nil }
        }
        let body = await fetch().map { trimExtract($0) }
        let editorial = body.flatMap { $0.isEmpty ? nil : Editorial(body: $0, source: "Wikipedia") }
        await database.saveEnrichmentEditorial(entityType: entityType, entityKey: entityKey, kind: kind, editorial: editorial)
        return editorial?.body
    }

    private static func fetchSongSummary(song: String, artist: String, dutch: Bool) async -> String? {
        let wiki = WikipediaClient.shared
        if let hit = await wiki.summary(title: "\(song) (\(artist) song)", langs: ["en"], timeout: 5) {
            return hit.text
        }
        if dutch, let hit = await wiki.summary(title: "\(song) (\(artist))", langs: ["nl"], timeout: 5),
           summaryLooksMusical(hit.text) {
            return hit.text
        }
        if let hit = await wiki.summary(title: "\(song) (song)", langs: ["en"], timeout: 5),
           summaryMentionsArtist(hit.text, artist: artist) {
            return hit.text
        }
        if dutch, let hit = await wiki.summary(title: "\(song) (nummer)", langs: ["nl"], timeout: 5),
           summaryMentionsArtist(hit.text, artist: artist) {
            return hit.text
        }
        return nil
    }

    private static func fetchAlbumSummary(album: String, artist: String, dutch: Bool) async -> String? {
        let wiki = WikipediaClient.shared
        if dutch, let hit = await wiki.summary(title: "\(album) (album)", langs: ["nl"], timeout: 5),
           summaryMentionsArtist(hit.text, artist: artist) {
            return hit.text
        }
        if let hit = await wiki.summary(title: "\(album) (\(artist) album)", langs: ["en"], timeout: 5) {
            return hit.text
        }
        if let hit = await wiki.summary(title: "\(album) (album)", langs: ["en"], timeout: 5),
           summaryMentionsArtist(hit.text, artist: artist) {
            return hit.text
        }
        if let hit = await wiki.summary(title: album, langs: ["en"], timeout: 5),
           summaryMentionsArtist(hit.text, artist: artist), summaryLooksMusical(hit.text) {
            return hit.text
        }
        return nil
    }

    private static func fetchArtistSummary(artist: String, dutch: Bool) async -> String? {
        let wiki = WikipediaClient.shared
        let langs = dutch ? ["nl", "en"] : ["en", "nl"]
        if let hit = await wiki.summary(title: artist, langs: langs, timeout: 5),
           summaryLooksMusical(hit.text) {
            return hit.text
        }
        let candidates: [(String, String)] = dutch
            ? [("band", "nl"), ("band", "en"), ("zanger", "nl"), ("muzikant", "nl"), ("musician", "en"), ("singer", "en")]
            : [("band", "en"), ("musician", "en"), ("singer", "en")]
        for (suffix, lang) in candidates {
            if let hit = await wiki.summary(title: "\(artist) (\(suffix))", langs: [lang], timeout: 5),
               summaryLooksMusical(hit.text) {
                return hit.text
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
        let lower = summary.lowercased()
        let markers = [
            "song", "single", "album", "band", "rock", "pop", "jazz", "soul", "funk", "hip hop", "hip-hop",
            "musician", "singer", "songwriter", "guitarist", "pianist", "drummer", "composer", "producer",
            "record", "recording", "music", "track", "lp", "ep", "chart", "billboard", "grammy",
            "nummer", "lied", "muzikant", "zanger", "zangeres", "componist", "gitarist", "muziek",
            "platenlabel", "muziekgroep", "popgroep", "rockband", "debuutalbum", "studioalbum", "hitlijst",
        ]
        return markers.contains { lower.contains($0) }
    }

    func line(for track: UnifiedTrackMeta, after previous: UnifiedTrackMeta?, style: Style, dutch: Bool,
              database: DatabaseManager, now: Date = Date()) async -> Line? {
        let day = Int(now.timeIntervalSince1970 / 86_400)
        let tag = EnrichmentConfig.load().cacheTag
        let hostCfgTag = (LLMConfigStore.loadFeatureSettings()[.host] ?? LLMFeatureSetting()).cacheTag
        let key = [track.id, previous?.id ?? "", style.rawValue, dutch ? "nl" : "en", String(day), "v5", tag, hostCfgTag].joined(separator: "|")
        if let known = lines[key] { return known }
        if let running = asking[key] { return await running.value }
        let ask = self.ask
        let fetchContext = self.fetchContext
        let task = Task<Line?, Never> {
            let heard = await database.timesHeard(track, before: now.addingTimeInterval(-3600))
            let owned = await database.trackCount(artist: track.artist)
            var facts = Self.facts(track, after: previous, plays: heard.count, last: heard.last, ownedByArtist: owned, dutch: dutch, now: now)
            let ctx = await fetchContext(track, style, dutch, database)
            facts.notes = ctx.notes
            if let label = ctx.label, !label.isEmpty { facts.names.append(label) }
            guard !facts.sentences.isEmpty || !facts.notes.isEmpty || !ctx.factSentences.isEmpty || !ctx.factCards.isEmpty else { return nil }
            var aiLine: String?
            if style != .facts {
                let prompt = Self.prompt(facts, track: track, style: style, dutch: dutch)
                if let said = await ask(prompt.system, prompt.user).map(Self.tidy), Self.isTrue(said, to: facts) {
                    aiLine = said
                }
            }
            let cards = Self.buildCards(aiLine: aiLine, style: style, facts: facts, ctx: ctx, dutch: dutch)
            if let aiLine {
                return Line(text: aiLine, ai: true, cards: cards)
            }
            if !ctx.factSentences.isEmpty {
                let combined = Array(facts.sentences.prefix(1)) + Array(ctx.factSentences.prefix(2))
                return Line(text: combined.joined(separator: " "), ai: false, cards: cards)
            }
            let fallback = !facts.sentences.isEmpty
                ? facts.sentences.prefix(2).joined(separator: " ")
                : facts.notes.prefix(1).joined(separator: " ")
            return Line(text: fallback, ai: false, cards: cards)
        }
        asking[key] = task
        let line = await task.value
        asking[key] = nil
        if lines.count > 500 { lines.removeAll() }
        lines[key] = line
        return line
    }

    private static func styleLabel(_ style: Style, dutch nl: Bool) -> String {
        switch style {
        case .facts: nl ? "Feiten" : "Facts"
        case .warm: nl ? "Warm" : "Warm"
        case .expert: nl ? "Verzamelaar" : "Collector"
        case .night: nl ? "Nachtradio" : "Late night"
        }
    }

    static func buildCards(aiLine: String?, style: Style, facts: Facts, ctx: TrackContext, dutch nl: Bool) -> [Card] {
        var candidates: [Card] = []
        if let aiLine, !aiLine.isEmpty {
            candidates.append(Card(tag: styleLabel(style, dutch: nl), source: "AI DJ", text: aiLine, ai: true))
        }
        if !facts.sentences.isEmpty {
            candidates.append(Card(
                tag: nl ? "Jouw bibliotheek" : "Your library",
                source: "RoonSage",
                text: facts.sentences.prefix(2).joined(separator: " "),
                ai: false
            ))
        }
        if !ctx.factCards.isEmpty {
            for fc in ctx.factCards {
                candidates.append(Card(tag: fc.tag, source: fc.source, text: fc.text, ai: false))
            }
        } else {
            for s in ctx.factSentences {
                candidates.append(Card(tag: nl ? "Muziekfeit" : "Music fact", source: nil, text: s, ai: false))
            }
        }
        if let songNote = ctx.songNote, !songNote.isEmpty {
            candidates.append(Card(tag: nl ? "Over het nummer" : "About the song", source: "Wikipedia",
                                   text: Self.trimExtract(songNote, maxChars: 220), ai: false))
        }
        if let albumNote = ctx.albumNote, !albumNote.isEmpty {
            candidates.append(Card(tag: nl ? "Over het album" : "About the album", source: "Wikipedia",
                                   text: Self.trimExtract(albumNote, maxChars: 220), ai: false))
        }
        if let artistNote = ctx.artistNote, !artistNote.isEmpty {
            candidates.append(Card(tag: nl ? "Over de artiest" : "About the artist", source: "Wikipedia",
                                   text: Self.trimExtract(artistNote, maxChars: 220), ai: false))
        }
        for tc in ctx.triviaCards {
            candidates.append(Card(tag: tc.tag, source: tc.source, text: tc.text, ai: false))
        }

        var seen = Set<String>()
        var out: [Card] = []
        for card in candidates {
            let trimmed = card.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            out.append(Card(tag: card.tag, source: card.source, text: trimmed, ai: card.ai))
            if out.count >= 8 { break }
        }
        return out
    }

    // MARK: - Facts

    static func facts(_ t: UnifiedTrackMeta, after previous: UnifiedTrackMeta?, plays: Int, last: Date?, ownedByArtist: Int,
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
        if plays == 0 {
            strong.append(nl ? "Voor zover RoonSage weet, hoor je dit voor het eerst." : "As far as RoonSage knows, you are hearing this for the first time.")
        } else if let last {
            let days = max(0, Int(now.timeIntervalSince(last) / 86_400))
            let ago = Self.ago(days: days, dutch: nl)
            let times = nl ? (plays == 1 ? "één keer" : "\(plays) keer") : (plays == 1 ? "once" : "\(plays) times")
            let sentence = nl ? "Je hoorde dit al \(times), voor het laatst \(ago)." : "You have heard this \(times) before, last \(ago)."
            if days >= 180 || plays >= 20 { strong.append(sentence) } else { plain.append(sentence) }
        }
        if ownedByArtist >= 2, !t.artist.isEmpty {
            plain.append(nl ? "In je bibliotheek staan \(ownedByArtist) nummers van \(t.artist)." : "Your library holds \(ownedByArtist) songs by \(t.artist).")
        }
        if let previous, previous.id != t.id {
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
        return Facts(sentences: strong + plain, names: [t.title, t.artist, t.album, previous?.title ?? "", previous?.artist ?? "", "RoonSage"])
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

    static func prompt(_ facts: Facts, track: UnifiedTrackMeta, style: Style, dutch: Bool) -> (system: String, user: String) {
        let voice = switch style {
        case .facts: ""
        case .warm: "Warm, enthusiastic and personal, like a knowledgeable music-loving friend telling a cool story behind the record."
        case .expert: "Sharp, insightful and precise, like a seasoned music historian or vinyl collector sharing crisp trivia without showing off."
        case .night: "Quiet, atmospheric and unhurried, like a late-night radio host sharing one intriguing detail before letting the music breathe."
        }
        let hasNotes = !facts.notes.isEmpty
        let lang = dutch ? "Dutch, and address the listener with \"je\"" : "English"
        let system: String
        var user = "Song: \(track.title)\nArtist: \(track.artist)\n"
        if !track.album.isEmpty { user += "Album: \(track.album)\n" }
        if hasNotes {
            system = """
                You are a radio host introducing a song with a vivid, factual mini-story. Voice: \(voice)
                Write in \(lang). Write 2 to 3 natural sentences (roughly 35 to 65 words). No greeting, no emoji, no quotation marks.
                Lead with the most interesting real fact from Background notes (about the song, the album, the artist or the label), and optionally weave in one Listener library fact if it adds warmth or context.
                Use ONLY the facts provided below. Never invent years, chart positions, sales figures, studio locations, people or trivia that are not in the notes.
                Only write numbers as digits if those exact digits appear in the notes; keep written-out ordinals like fifth/fourth as words (e.g. vijfde/vierde).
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
                Write every number in digits, exactly as given. Leave out facts that do not help the line.
                """
            user += "Facts:\n" + facts.sentences.map { "- \($0)" }.joined(separator: "\n")
        }
        return (system, user)
    }

    static func tidy(_ s: String) -> String {
        s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"“”„")))
    }

    /// Whether a line stays with the facts, as far as that can be checked: every number has to be grounded,
    /// and when there are no editorial background notes every capitalized name has to be present verbatim too.
    static func isTrue(_ line: String, to facts: Facts) -> Bool {
        guard (15...520).contains(line.count) else { return false }
        let source = (facts.sentences + facts.notes + facts.names).joined(separator: " ")
        func numbers(_ s: String) -> Set<String> { Set(s.split { !$0.isNumber }.map(String.init)) }
        guard numbers(line).isSubset(of: numbers(source)) else { return false }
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

    /// How often a song was heard and when last, not counting what plays now.
    func timesHeard(_ t: UnifiedTrackMeta, before: Date) async -> (count: Int, last: Date?) {
        (try? await pool.read { db in
            let iso = ISO8601DateFormatter()
            let r = try Row.fetchOne(db, sql: """
                SELECT COUNT(*) AS n, MAX(played_at) AS last FROM listening_history
                WHERE artist = ? COLLATE NOCASE AND title = ? COLLATE NOCASE AND played_at < ?
                """, arguments: [t.artist, t.title, iso.string(from: before)])
            return (r?["n"] ?? 0, (r?["last"] as String?).flatMap { iso.date(from: $0) })
        }) ?? (0, nil)
    }

    func trackCount(artist: String) async -> Int {
        guard !artist.isEmpty else { return 0 }
        return (try? await pool.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(DISTINCT match_key) FROM tracks WHERE artist = ?", arguments: [artist]) ?? 0
        }) ?? 0
    }
}
