import AudioAnalysis
import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Translates English DJ Host / enrichment prose into natural Dutch using on-device Apple Intelligence
/// (`FoundationModels`, macOS 26+ / iOS 26+) first, caching results permanently in `editorial_cache` (`dj_tr_nl`),
/// with optional LLM fallback on older OSes when explicitly allowed.
public actor EditorialTranslator {
    public static let shared = EditorialTranslator()

    private var inFlight: [String: Task<String?, Never>] = [:]
    private var warmingScenes = Set<String>()
    private var activeInteractiveCount = 0

    public func beginInteractive() { activeInteractiveCount += 1 }
    public func endInteractive() { activeInteractiveCount = max(0, activeInteractiveCount - 1) }
    public func shouldYieldBackground() -> Bool { activeInteractiveCount > 0 }

    /// General-purpose on-device Apple Intelligence completion (`FoundationModels`, macOS 26+ / iOS 26+).
    /// Returns `nil` when Apple Intelligence is unavailable or rejects/fails the request.
    public func completeOnDevice(system: String, user: String) async -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            guard case .available = SystemLanguageModel.default.availability else { return nil }
            let session = LanguageModelSession(instructions: system)
            do {
                let response = try await session.respond(to: user)
                let text = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            } catch {
                return nil
            }
        }
        #endif
        return nil
    }

    /// Structured on-device lyric theme extraction using Swift `@Generable` (macOS 26+ / iOS 26+),
    /// serialized on `EditorialTranslator` so live interactive requests always keep priority.
    public func analyzeLyricThemeOnDevice(title: String, artist: String, lyrics: String) async -> LyricThemeAnalyzer.ParsedTheme? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            guard case .available = SystemLanguageModel.default.availability else { return nil }
            let instructions = """
                Je bent een Nederlandse muziekredacteur die songteksten objectief in de derde persoon samenvat.
                Geef ALLE Nederlandse velden (`themes`, `mood`, `summaryNL`) uitsluitend in natuurlijk Nederlands — nooit Engelse woorden voor thema's of stemming.
                Voorbeelden van goede Nederlandse thema's: verlangen, vriendschap, vrijheid, afscheid, twijfel, nachtleven, verlies, hoop, opstand, heimwee.
                Voorbeelden van goede Nederlandse stemmingen: melancholisch, opgewekt, strijdbaar, dromerig, warm, opstandig, kwetsbaar, speels, gespannen, vredig.
                Vertaal nooit letterlijk songtekstregels en gebruik nooit 'ik' of 'mijn' in de samenvatting.
                """
            let session = LanguageModelSession(instructions: instructions)
            do {
                let prompt = "Nummer: \(title) door \(artist)\nSongtekstfragment:\n\(String(lyrics.prefix(1400)))"
                let response = try await session.respond(to: prompt, generating: OnDeviceLyricAnalysis.self)
                let out = response.content
                var seen = Set<String>()
                let themes = out.themes
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                    .filter { $0.count >= 2 && $0.count <= 32 && seen.insert($0).inserted }
                guard !themes.isEmpty else { return nil }
                let mood = out.mood.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let sumNL = out.summaryNL.trimmingCharacters(in: .whitespacesAndNewlines)
                let sumEN = out.summaryEN.trimmingCharacters(in: .whitespacesAndNewlines)
                return LyricThemeAnalyzer.ParsedTheme(
                    themes: Array(themes.prefix(4)),
                    mood: mood.isEmpty ? nil : mood,
                    summaryNL: sumNL.isEmpty ? nil : DJHost.trimExtract(sumNL, maxChars: 220),
                    summaryEN: sumEN.isEmpty ? nil : DJHost.trimExtract(sumEN, maxChars: 220)
                )
            } catch {
                return nil
            }
        }
        #endif
        return nil
    }

    private static let instructions = """
        You are a precise music-editorial translator. Translate the given English music trivia into natural, idiomatic Dutch.
        Keep artist names, band names, song titles, album titles, studio names, record labels, and years exact.
        Do NOT add, invent, or omit facts. Output ONLY the Dutch translation with no preamble, label, or surrounding quotes.
        """

    public nonisolated static var isAppleIntelligenceAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability {
                return true
            }
        }
        #endif
        return false
    }

    public nonisolated static func isDutch(_ text: String) -> Bool {
        let compact = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard !compact.isEmpty else { return true }
        #if canImport(NaturalLanguage)
        if compact.count >= 25, let lang = NLLanguageRecognizer.dominantLanguage(for: compact) {
            return lang == .dutch
        }
        #endif
        let nlWords: Set<String> = [
            "de", "het", "een", "van", "en", "op", "met", "voor", "door", "werd", "zijn",
            "haar", "uit", "als", "naar", "bij", "ook", "niet", "maar", "opgericht",
            "uitgebracht", "verschenen", "zanger", "zangeres", "muzikant", "nummer",
        ]
        let enWords: Set<String> = [
            "the", "and", "of", "to", "is", "was", "for", "with", "as", "his", "her",
            "from", "by", "that", "this", "were", "which", "their", "about", "into",
            "released", "band", "album", "song", "written", "produced", "recorded",
        ]
        var nlCount = 0
        var enCount = 0
        for raw in compact.lowercased().split(whereSeparator: { !$0.isLetter }) {
            let word = String(raw)
            if nlWords.contains(word) { nlCount += 1 }
            if enWords.contains(word) { enCount += 1 }
        }
        return nlCount >= 2 && nlCount >= enCount
    }

    /// Deterministic 128-bit FNV-1a hex key over normalized whitespace-collapsed text.
    public nonisolated static func cacheKey(for text: String) -> String {
        let compact = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        let bytes = Array(compact.utf8)
        let prime: UInt64 = 0x100000001b3
        var h1: UInt64 = 0xcbf29ce484222325
        var h2: UInt64 = 0x84222325cbf29ce4
        for b in bytes {
            h1 ^= UInt64(b)
            h1 &*= prime
            h2 ^= UInt64(b) &+ 0x9e
            h2 &*= prime
        }
        return String(format: "%016llx%016llx", h1, h2)
    }

    public func translateToDutch(
        _ text: String,
        database: DatabaseManager,
        allowCloudFallback: Bool = false
    ) async -> String? {
        let compact = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard compact.count >= 20 else { return nil }
        if Self.isDutch(compact) { return compact }

        let key = Self.cacheKey(for: compact)
        if case let .fresh(editorial) = await database.cachedEnrichmentEditorial(
            entityType: "dj_tr_nl",
            entityKey: key,
            kind: "nl",
            maxAgeDays: 0
        ), let body = editorial?.body, !body.isEmpty {
            return body
        }

        if let existing = inFlight[key] {
            return await existing.value
        }

        let task = Task<String?, Never> {
            var usedSource = "Apple Intelligence"
            var raw: String? = await Self.translateWithAppleIntelligence(compact)
            if raw == nil, allowCloudFallback,
               let config = LLMConfigStore.resolve(for: .host),
               config.isConfigured, config.provider != .appleIntelligence {
                usedSource = "LLM"
                raw = try? await LLMClient.shared.complete(
                    system: Self.instructions,
                    user: compact,
                    config: config,
                    temperature: 0.2,
                    maxTokens: 600,
                    purpose: .host
                )
            }
            guard let raw, let cleaned = Self.sanitizeTranslation(raw, source: compact) else {
                return nil
            }
            await database.saveEnrichmentEditorial(
                entityType: "dj_tr_nl",
                entityKey: key,
                kind: "nl",
                editorial: Editorial(body: cleaned, source: usedSource)
            )
            return cleaned
        }

        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        return result
    }

    public func translateAllToDutch(
        _ texts: [String],
        database: DatabaseManager,
        allowCloudFallback: Bool = false
    ) async -> [String: String] {
        var out: [String: String] = [:]
        var seen = Set<String>()
        for raw in texts {
            let compact = raw.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
            guard compact.count >= 20, !Self.isDutch(compact), seen.insert(compact).inserted else { continue }
            if let nl = await translateToDutch(compact, database: database, allowCloudFallback: allowCloudFallback) {
                out[compact] = nl
            }
        }
        return out
    }

    /// Translates existing English enrichment backlog into `editorial_cache` (`dj_tr_nl`) via on-device
    /// Apple Intelligence, yielding immediately if a live interactive request arrives.
    public func translateBacklogBatch(database: DatabaseManager, limit: Int = 15) async -> Int {
        guard Self.isAppleIntelligenceAvailable, !shouldYieldBackground(), limit > 0 else { return 0 }
        let candidates = await database.untranslatedEnrichmentTexts(limit: limit)
        var done = 0
        for text in candidates {
            if Task.isCancelled || shouldYieldBackground() { break }
            if await translateToDutch(text, database: database, allowCloudFallback: false) != nil {
                done += 1
            }
        }
        return done
    }

    private static func translateWithAppleIntelligence(_ text: String) async -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            guard case .available = SystemLanguageModel.default.availability else { return nil }
            let session = LanguageModelSession(instructions: Self.instructions)
            do {
                let response = try await session.respond(to: text)
                return response.content
            } catch {
                return nil
            }
        }
        #endif
        return nil
    }

    static func sanitizeTranslation(_ raw: String, source: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["Vertaling:", "Nederlandse vertaling:", "Dutch translation:", "Translation:"] {
            if s.lowercased().hasPrefix(prefix.lowercased()) {
                s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let quotePairs: [(Character, Character)] = [("\"", "\""), ("“", "”"), ("„", "”"), ("„", "\"")]
        for (open, close) in quotePairs where s.count >= 2 && s.first == open && s.last == close {
            let inner = String(s.dropFirst().dropLast())
            if !inner.contains(open) && !inner.contains(close) {
                s = inner
                break
            }
        }
        s = s.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard !s.isEmpty else { return nil }

        let refusals = ["i cannot", "i'm sorry", "ik kan", "here is the", "hier is de", "sorry,"]
        let lower = s.lowercased()
        if refusals.contains(where: { lower.hasPrefix($0) }) { return nil }

        let minLen = max(15, Int(Double(source.count) * 0.4))
        let maxLen = Int(Double(source.count) * 2.0) + 60
        guard s.count >= minLen, s.count <= maxLen else { return nil }
        return s
    }

    // MARK: - Editorial Studio (Sonic Scenes, Year Story, Artist Portrait, Taste Portrait)

    public func cachedSceneCopy(
        sceneID: String,
        bpm: Int,
        dutch: Bool,
        database: DatabaseManager
    ) async -> CuratedSceneCopy? {
        await cachedCodable(
            CuratedSceneCopy.self,
            entityType: "ai_scene",
            entityKey: "v2|\(sceneID)|\(bpm)",
            kind: dutch ? "nl" : "en",
            maxAgeDays: 30,
            database: database
        )
    }

    /// Generates and caches short editorial titles and taglines for Sonic Scenes on-device,
    /// yielding immediately when interactive requests arrive.
    public func warmSceneCopies(
        _ inputs: [SceneCopyInput],
        dutch: Bool,
        database: DatabaseManager
    ) async {
        guard Self.isAppleIntelligenceAvailable, !inputs.isEmpty else { return }
        let lang = dutch ? "nl" : "en"
        for input in inputs {
            if Task.isCancelled || shouldYieldBackground() { break }
            let key = "\(input.id)|\(input.bpm)|\(lang)"
            guard warmingScenes.insert(key).inserted else { continue }
            defer { warmingScenes.remove(key) }
            if await cachedSceneCopy(sceneID: input.id, bpm: input.bpm, dutch: dutch, database: database) != nil {
                continue
            }
            guard let generated = await Self.generateSceneCopyOnDevice(input, dutch: dutch) else { continue }
            await saveCodable(
                generated,
                entityType: "ai_scene",
                entityKey: "v2|\(input.id)|\(input.bpm)",
                kind: lang,
                source: generated.source,
                database: database
            )
        }
    }

    public func yearStory(
        for input: YearStoryInput,
        dutch: Bool,
        refresh: Bool,
        database: DatabaseManager
    ) async -> YearStory? {
        guard input.totalPlays > 0 else { return nil }
        let lang = dutch ? "nl" : "en"
        let firstArtist = input.topArtists.first?.name.lowercased() ?? ""
        // v2: stories from before `YearStoryGuard` may pair numbers wrongly.
        let key = "v2|\(input.year)|\(input.totalPlays / 25)|\(firstArtist)"
        if !refresh, let cached = await cachedCodable(
            YearStory.self,
            entityType: "ai_year_story",
            entityKey: key,
            kind: lang,
            maxAgeDays: 14,
            database: database
        ) {
            return cached
        }
        beginInteractive()
        defer { endInteractive() }
        var story = await Self.generateYearStoryOnDevice(input, dutch: dutch)
        if story == nil {
            story = await Self.generateYearStoryCloud(input, dutch: dutch)
        }
        guard let story = story.map({ YearStoryGuard.apply($0, input: input, dutch: dutch) }) else { return nil }
        await saveCodable(story, entityType: "ai_year_story", entityKey: key, kind: lang, source: story.source, database: database)
        return story
    }

    public func artistPortrait(
        for input: ArtistPortraitInput,
        dutch: Bool,
        refresh: Bool,
        database: DatabaseManager
    ) async -> ArtistPortrait? {
        guard !input.name.isEmpty else { return nil }
        let lang = dutch ? "nl" : "en"
        let key = "\(TrackIdentity.normalisedPrimaryArtist(input.name))|\(input.totalPlays / 10)"
        if !refresh, let cached = await cachedCodable(
            ArtistPortrait.self,
            entityType: "ai_artist_story",
            entityKey: key,
            kind: lang,
            maxAgeDays: 30,
            database: database
        ) {
            return cached
        }
        beginInteractive()
        defer { endInteractive() }
        var portrait = await Self.generateArtistPortraitOnDevice(input, dutch: dutch)
        if portrait == nil {
            portrait = await Self.generateArtistPortraitCloud(input, dutch: dutch)
        }
        guard let portrait else { return nil }
        await saveCodable(portrait, entityType: "ai_artist_story", entityKey: key, kind: lang, source: portrait.source, database: database)
        return portrait
    }

    public func tastePortrait(
        for input: TastePortraitInput,
        dutch: Bool,
        refresh: Bool,
        database: DatabaseManager
    ) async -> TastePortrait? {
        guard !input.topGenres.isEmpty || !input.favourites.isEmpty else { return nil }
        let lang = dutch ? "nl" : "en"
        let key = "\(input.topGenres.prefix(3).joined(separator: ","))|\(input.favourites.prefix(3).joined(separator: ","))"
            .lowercased()
        if !refresh, let cached = await cachedCodable(
            TastePortrait.self,
            entityType: "ai_taste_story",
            entityKey: key,
            kind: lang,
            maxAgeDays: 7,
            database: database
        ) {
            return cached
        }
        beginInteractive()
        defer { endInteractive() }
        var portrait = await Self.generateTastePortraitOnDevice(input, dutch: dutch)
        if portrait == nil {
            portrait = await Self.generateTastePortraitCloud(input, dutch: dutch)
        }
        guard let portrait else { return nil }
        await saveCodable(portrait, entityType: "ai_taste_story", entityKey: key, kind: lang, source: portrait.source, database: database)
        return portrait
    }

    private func cachedCodable<T: Codable>(
        _ type: T.Type,
        entityType: String,
        entityKey: String,
        kind: String,
        maxAgeDays: Int,
        database: DatabaseManager
    ) async -> T? {
        guard case let .fresh(editorial) = await database.cachedEnrichmentEditorial(
            entityType: entityType,
            entityKey: entityKey,
            kind: kind,
            maxAgeDays: maxAgeDays
        ), let body = editorial?.body, let data = body.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func saveCodable<T: Codable>(
        _ value: T,
        entityType: String,
        entityKey: String,
        kind: String,
        source: String,
        database: DatabaseManager
    ) async {
        guard let data = try? JSONEncoder().encode(value),
              let body = String(data: data, encoding: .utf8) else { return }
        await database.saveEnrichmentEditorial(
            entityType: entityType,
            entityKey: entityKey,
            kind: kind,
            editorial: Editorial(body: body, source: source)
        )
    }

    private static func generateSceneCopyOnDevice(_ input: SceneCopyInput, dutch: Bool) async -> CuratedSceneCopy? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            guard case .available = SystemLanguageModel.default.availability else { return nil }
            let instructions = dutch
                ? "Je bent een Nederlandse muziekcurator. Bedenk een sfeervolle, korte playlisttitel in het Nederlands (2–4 woorden, geen aanhalingstekens, geen Engels) en één gewone Nederlandse zin (max 15 woorden) die past bij het genre, tempo en de artiesten. Schrijf bij klassieke muziek en filmmuziek nooit over dansen, feesten of beats. Verzin geen feiten of jaartallen."
                : "You are a music curator. Invent an evocative, concise playlist title (2–4 words, no quotes) and one crisp tagline sentence (max 15 words) matching the genre, tempo, and artists. For classical and film music never mention dancing, parties or beats. Do not invent facts or years."
            let prompt = """
                Scene key: \(input.id)
                Genre: \(input.primaryGenre == "Stage & Screen" ? "Film and TV scores, musicals" : input.primaryGenre)
                Average BPM: \(input.bpm)
                Energy (0-1): \(String(format: "%.2f", input.energy))
                Track count: \(input.trackCount)
                Representative artists: \(input.sampleArtists.prefix(6).joined(separator: ", "))
                """
            let session = LanguageModelSession(instructions: instructions)
            do {
                let res = try await session.respond(to: prompt, generating: OnDeviceSonicSceneCopy.self)
                let title = sanitizeEditorialText(res.content.title, maxChars: 48)
                let tagline = sanitizeEditorialText(res.content.tagline, maxChars: 115)
                guard let title, let tagline else { return nil }
                return CuratedSceneCopy(title: title, tagline: tagline, source: "Apple Intelligence")
            } catch {
                return nil
            }
        }
        #endif
        return nil
    }

    private static func generateYearStoryOnDevice(_ input: YearStoryInput, dutch: Bool) async -> YearStory? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            guard case .available = SystemLanguageModel.default.availability else { return nil }
            let instructions = dutch
                ? "Je bent een warme, redactionele Nederlandse muziekjournalist. Schrijf een persoonlijk jaaroverzicht op basis van de aangeleverde luistercijfers. Gebruik UITSLUITEND feiten, artiesten, nummers, genres en getallen uit de input. Verzin niets. Spreek de luisteraar aan met 'je'."
                : "You are a warm editorial music journalist. Write a personal year-in-review story strictly grounded in the provided listening stats. Use ONLY artists, songs, genres, and numbers from the input. Do not invent anything. Address the listener as 'you'."
            let session = LanguageModelSession(instructions: instructions)
            do {
                let res = try await session.respond(to: yearStoryPrompt(input), generating: OnDeviceYearStory.self)
                return validateYearStory(
                    persona: res.content.persona,
                    headline: res.content.headline,
                    paragraphs: res.content.paragraphs,
                    highlight: res.content.highlight,
                    source: "Apple Intelligence"
                )
            } catch {
                return nil
            }
        }
        #endif
        return nil
    }

    private static func generateYearStoryCloud(_ input: YearStoryInput, dutch: Bool) async -> YearStory? {
        guard let config = LLMConfigStore.resolve(for: .host),
              config.isConfigured, config.provider != .appleIntelligence else { return nil }
        let sys = dutch
            ? "Je schrijft een persoonlijk Nederlands jaaroverzicht op basis van echte luistercijfers. Verzin geen feiten. Antwoord uitsluitend met geldig JSON: {\"persona\":\"...\",\"headline\":\"...\",\"paragraphs\":[\"...\",\"...\"],\"highlight\":\"...\"}."
            : "Write a personal year-in-review story strictly grounded in the provided stats. Do not invent facts. Reply ONLY with valid JSON: {\"persona\":\"...\",\"headline\":\"...\",\"paragraphs\":[\"...\",\"...\"],\"highlight\":\"...\"}."
        guard let raw = try? await LLMClient.shared.complete(
            system: sys, user: yearStoryPrompt(input), config: config,
            temperature: 0.45, maxTokens: 600, purpose: .host
        ), let obj = decodeJSONObject(raw) else { return nil }
        return validateYearStory(
            persona: obj["persona"] as? String ?? "",
            headline: obj["headline"] as? String ?? "",
            paragraphs: obj["paragraphs"] as? [String] ?? [],
            highlight: obj["highlight"] as? String ?? "",
            source: config.provider.rawValue
        )
    }

    private static func yearStoryPrompt(_ input: YearStoryInput) -> String {
        let artists = input.topArtists.prefix(5).map { "\($0.name) (\($0.plays)x)" }.joined(separator: ", ")
        let tracks = input.topTracks.prefix(5).map { "\($0.title) — \($0.artist) (\($0.plays)x)" }.joined(separator: ", ")
        let genres = input.topGenres.prefix(5).map { "\($0.name) (\($0.plays)x)" }.joined(separator: ", ")
        let biggest = input.biggestDay.map { "\($0.date) (\($0.count) plays)" } ?? "none"
        return """
            Year: \(input.year)
            Whole year, all music together: \(input.totalPlays) plays, approx. \(input.hours) hours, \(input.distinctArtists) different artists, \(input.distinctTracks) different tracks
            Longest streak: \(input.longestStreak) days
            Peak listening hour: \(input.peakHour):00
            Biggest day: \(biggest)
            Top artists (plays of that artist): \(artists)
            Top tracks (plays of that track): \(tracks)
            Top genres (plays in that genre): \(genres)
            Never put a whole-year number in a sentence about one artist, track or genre.
            """
    }

    private static func validateYearStory(
        persona: String,
        headline: String,
        paragraphs: [String],
        highlight: String,
        source: String
    ) -> YearStory? {
        guard let cleanPersona = sanitizeEditorialText(persona, maxChars: 48),
              let cleanHeadline = sanitizeEditorialText(headline, maxChars: 96),
              let cleanHighlight = sanitizeEditorialText(highlight, maxChars: 180) else { return nil }
        let cleanParas = paragraphs.compactMap { sanitizeEditorialText($0, maxChars: 420) }.prefix(3)
        guard !cleanParas.isEmpty else { return nil }
        return YearStory(
            persona: cleanPersona,
            headline: cleanHeadline,
            paragraphs: Array(cleanParas),
            highlight: cleanHighlight,
            source: source
        )
    }

    private static func generateArtistPortraitOnDevice(_ input: ArtistPortraitInput, dutch: Bool) async -> ArtistPortrait? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            guard case .available = SystemLanguageModel.default.availability else { return nil }
            let instructions = dutch
                ? "Je bent een muziekredacteur die een korte, persoonlijke mini-schets schrijft over de band tussen de luisteraar ('je') en een artiest. Gebruik ALLEEN de aangeleverde cijfers, biografie, thema's en collectieverbanden. Verzin geen feiten."
                : "You are a music editor writing a brief personal portrait of the listener's connection ('you') with an artist. Use ONLY the provided stats, biography, themes, and library links. Do not invent facts."
            let session = LanguageModelSession(instructions: instructions)
            do {
                let res = try await session.respond(to: artistPortraitPrompt(input), generating: OnDeviceArtistPortrait.self)
                guard let tagline = sanitizeEditorialText(res.content.tagline, maxChars: 80),
                      let portrait = sanitizeEditorialText(res.content.portrait, maxChars: 440) else { return nil }
                return ArtistPortrait(tagline: tagline, portrait: portrait, source: "Apple Intelligence")
            } catch {
                return nil
            }
        }
        #endif
        return nil
    }

    private static func generateArtistPortraitCloud(_ input: ArtistPortraitInput, dutch: Bool) async -> ArtistPortrait? {
        guard let config = LLMConfigStore.resolve(for: .host),
              config.isConfigured, config.provider != .appleIntelligence else { return nil }
        let sys = dutch
            ? "Schrijf een persoonlijk Nederlands portret (1 korte kopregel + 2 zinnen) over de luisteraar en deze artiest. Verzin geen feiten. Antwoord uitsluitend met geldig JSON: {\"tagline\":\"...\",\"portrait\":\"...\"}."
            : "Write a brief personal portrait (1 short tagline + 2 sentences) of the listener and this artist. Do not invent facts. Reply ONLY with valid JSON: {\"tagline\":\"...\",\"portrait\":\"...\"}."
        guard let raw = try? await LLMClient.shared.complete(
            system: sys, user: artistPortraitPrompt(input), config: config,
            temperature: 0.4, maxTokens: 320, purpose: .host
        ), let obj = decodeJSONObject(raw),
           let tagline = sanitizeEditorialText(obj["tagline"] as? String ?? "", maxChars: 80),
           let portrait = sanitizeEditorialText(obj["portrait"] as? String ?? "", maxChars: 440) else { return nil }
        return ArtistPortrait(tagline: tagline, portrait: portrait, source: config.provider.rawValue)
    }

    private static func artistPortraitPrompt(_ input: ArtistPortraitInput) -> String {
        let rankLine = input.rank.map { "#\($0) of \(input.totalArtists)" } ?? "unranked"
        return """
            Artist: \(input.name)
            Plays: \(input.totalPlays) (rank: \(rankLine))
            First played: \(input.firstPlayed ?? "unknown"), last played: \(input.lastPlayed ?? "unknown")
            Owned albums: \(input.albumCount)
            Top tracks: \(input.topTracks.prefix(3).joined(separator: ", "))
            Lyric themes: \(input.lyricThemes.prefix(5).joined(separator: ", "))
            Library connections: \(input.connections.prefix(3).joined(separator: "; "))
            Bio excerpt: \(String(input.bioExcerpt.prefix(360)))
            """
    }

    private static func generateTastePortraitOnDevice(_ input: TastePortraitInput, dutch: Bool) async -> TastePortrait? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            guard case .available = SystemLanguageModel.default.availability else { return nil }
            let instructions = dutch
                ? "Je bent een scherpzinnige Nederlandse muziekcurator. Vat het luisterprofiel samen in een stijlvolle kopregel (3–6 woorden) en twee elegante zinnen die 'je' aanspreken. Gebruik UITSLUITEND de aangeleverde genres, artiesten en kenmerken. Verzin niets."
                : "You are an insightful music curator. Summarize the listener's taste profile in a stylish headline (3–6 words) and two crisp sentences addressing 'you'. Use ONLY the provided genres, artists, and balance signals. Do not invent facts."
            let session = LanguageModelSession(instructions: instructions)
            do {
                let res = try await session.respond(to: tastePortraitPrompt(input), generating: OnDeviceTastePortrait.self)
                guard let headline = sanitizeEditorialText(res.content.headline, maxChars: 72),
                      let summary = sanitizeEditorialText(res.content.summary, maxChars: 360) else { return nil }
                return TastePortrait(headline: headline, summary: summary, source: "Apple Intelligence")
            } catch {
                return nil
            }
        }
        #endif
        return nil
    }

    private static func generateTastePortraitCloud(_ input: TastePortraitInput, dutch: Bool) async -> TastePortrait? {
        guard let config = LLMConfigStore.resolve(for: .host),
              config.isConfigured, config.provider != .appleIntelligence else { return nil }
        let sys = dutch
            ? "Vat dit muziekprofiel samen in een kopregel en 2 elegante Nederlandse zinnen. Verzin niets. Antwoord uitsluitend met geldig JSON: {\"headline\":\"...\",\"summary\":\"...\"}."
            : "Summarize this taste profile in a headline and 2 crisp sentences. Do not invent facts. Reply ONLY with valid JSON: {\"headline\":\"...\",\"summary\":\"...\"}."
        guard let raw = try? await LLMClient.shared.complete(
            system: sys, user: tastePortraitPrompt(input), config: config,
            temperature: 0.4, maxTokens: 280, purpose: .host
        ), let obj = decodeJSONObject(raw),
           let headline = sanitizeEditorialText(obj["headline"] as? String ?? "", maxChars: 72),
           let summary = sanitizeEditorialText(obj["summary"] as? String ?? "", maxChars: 360) else { return nil }
        return TastePortrait(headline: headline, summary: summary, source: config.provider.rawValue)
    }

    private static func tastePortraitPrompt(_ input: TastePortraitInput) -> String {
        """
        Favourite artists: \(input.favourites.prefix(6).joined(separator: ", "))
        Recently played: \(input.lately.prefix(5).joined(separator: ", "))
        Top genres: \(input.topGenres.prefix(6).joined(separator: ", "))
        Eras: \(input.eras.prefix(4).joined(separator: ", "))
        Library balance (0-100%): familiar=\(Int((input.familiarShare * 100).rounded()))%, known artists=\(Int((input.artistShare * 100).rounded()))%, discovery=\(Int((input.discoveryShare * 100).rounded()))%
        Preferred signals: \(input.topPositiveSignals.prefix(4).joined(separator: ", "))
        Avoided signals: \(input.topNegativeSignals.prefix(3).joined(separator: ", "))
        """
    }

    private static func sanitizeEditorialText(_ raw: String, maxChars: Int) -> String? {
        var s = raw.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard !s.isEmpty else { return nil }
        let quotePairs: [(Character, Character)] = [("\"", "\""), ("“", "”"), ("„", "”")]
        for (open, close) in quotePairs where s.count >= 2 && s.first == open && s.last == close {
            let inner = String(s.dropFirst().dropLast())
            if !inner.contains(open) && !inner.contains(close) { s = inner }
        }
        guard !s.isEmpty else { return nil }
        let lower = s.lowercased()
        let refusals = ["i cannot", "i'm sorry", "ik kan", "sorry,", "as an ai", "als ai"]
        if refusals.contains(where: { lower.hasPrefix($0) }) { return nil }
        return s.count > maxChars ? DJHost.trimExtract(s, maxChars: maxChars) : s
    }

    private static func decodeJSONObject(_ raw: String) -> [String: Any]? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            cleaned = cleaned.replacingOccurrences(of: #"^```[a-zA-Z]*\s*"#, with: "", options: .regularExpression)
            cleaned = cleaned.replacingOccurrences(of: #"\s*```$"#, with: "", options: .regularExpression)
        }
        guard let start = cleaned.firstIndex(of: "{"),
              let end = cleaned.lastIndex(of: "}") else { return nil }
        guard let data = String(cleaned[start...end]).data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

// MARK: - Cross-platform Editorial DTOs (macOS 14+ / iOS 17+)

public struct CuratedSceneCopy: Sendable, Equatable, Codable {
    public let title: String
    public let tagline: String
    public let source: String
}

public struct YearStory: Sendable, Equatable, Codable {
    public let persona: String
    public let headline: String
    public let paragraphs: [String]
    public let highlight: String
    public let source: String
}

public struct ArtistPortrait: Sendable, Equatable, Codable {
    public let tagline: String
    public let portrait: String
    public let source: String
}

public struct TastePortrait: Sendable, Equatable, Codable {
    public let headline: String
    public let summary: String
    public let source: String
}

public struct SceneCopyInput: Sendable {
    public let id: String
    public let primaryGenre: String
    public let bpm: Int
    public let energy: Double
    public let trackCount: Int
    public let sampleArtists: [String]

    public init(id: String, primaryGenre: String, bpm: Int, energy: Double, trackCount: Int, sampleArtists: [String]) {
        self.id = id
        self.primaryGenre = primaryGenre
        self.bpm = bpm
        self.energy = energy
        self.trackCount = trackCount
        self.sampleArtists = sampleArtists
    }
}

public struct YearStoryInput: Sendable {
    public struct CountItem: Sendable {
        public let name: String
        public let plays: Int
        public init(name: String, plays: Int) { self.name = name; self.plays = plays }
    }
    public struct TrackItem: Sendable {
        public let title: String
        public let artist: String
        public let plays: Int
        public init(title: String, artist: String, plays: Int) { self.title = title; self.artist = artist; self.plays = plays }
    }

    public let year: Int
    public let totalPlays: Int
    public let hours: Int
    public let distinctArtists: Int
    public let distinctTracks: Int
    public let longestStreak: Int
    public let peakHour: Int
    public let biggestDay: (date: String, count: Int)?
    public let topArtists: [CountItem]
    public let topTracks: [TrackItem]
    public let topGenres: [CountItem]

    public init(
        year: Int,
        totalPlays: Int,
        hours: Int,
        distinctArtists: Int,
        distinctTracks: Int,
        longestStreak: Int,
        peakHour: Int,
        biggestDay: (date: String, count: Int)?,
        topArtists: [CountItem],
        topTracks: [TrackItem],
        topGenres: [CountItem]
    ) {
        self.year = year
        self.totalPlays = totalPlays
        self.hours = hours
        self.distinctArtists = distinctArtists
        self.distinctTracks = distinctTracks
        self.longestStreak = longestStreak
        self.peakHour = peakHour
        self.biggestDay = biggestDay
        self.topArtists = topArtists
        self.topTracks = topTracks
        self.topGenres = topGenres
    }
}

public struct ArtistPortraitInput: Sendable {
    public let name: String
    public let totalPlays: Int
    public let rank: Int?
    public let totalArtists: Int
    public let firstPlayed: String?
    public let lastPlayed: String?
    public let albumCount: Int
    public let topTracks: [String]
    public let bioExcerpt: String
    public let lyricThemes: [String]
    public let connections: [String]

    public init(
        name: String,
        totalPlays: Int,
        rank: Int?,
        totalArtists: Int,
        firstPlayed: String?,
        lastPlayed: String?,
        albumCount: Int,
        topTracks: [String],
        bioExcerpt: String,
        lyricThemes: [String],
        connections: [String]
    ) {
        self.name = name
        self.totalPlays = totalPlays
        self.rank = rank
        self.totalArtists = totalArtists
        self.firstPlayed = firstPlayed
        self.lastPlayed = lastPlayed
        self.albumCount = albumCount
        self.topTracks = topTracks
        self.bioExcerpt = bioExcerpt
        self.lyricThemes = lyricThemes
        self.connections = connections
    }
}

public struct TastePortraitInput: Sendable {
    public let favourites: [String]
    public let lately: [String]
    public let topGenres: [String]
    public let eras: [String]
    public let familiarShare: Double
    public let artistShare: Double
    public let discoveryShare: Double
    public let topPositiveSignals: [String]
    public let topNegativeSignals: [String]

    public init(
        favourites: [String],
        lately: [String],
        topGenres: [String],
        eras: [String],
        familiarShare: Double,
        artistShare: Double,
        discoveryShare: Double,
        topPositiveSignals: [String],
        topNegativeSignals: [String]
    ) {
        self.favourites = favourites
        self.lately = lately
        self.topGenres = topGenres
        self.eras = eras
        self.familiarShare = familiarShare
        self.artistShare = artistShare
        self.discoveryShare = discoveryShare
        self.topPositiveSignals = topPositiveSignals
        self.topNegativeSignals = topNegativeSignals
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, iOS 26.0, *)
@Generable
private struct OnDeviceLyricAnalysis {
    @Guide(description: "2 tot 4 unieke Nederlandse kernwoorden (kleine letters, elk 1 zelfstandig naamwoord) die echt bij het onderwerp van dit nummer passen, bijv. verlangen, vriendschap, vrijheid, afscheid, twijfel")
    var themes: [String]
    @Guide(description: "Eén Nederlands bijvoeglijk naamwoord (kleine letters) voor de emotionele sfeer van de songtekst, bijv. melancholisch, opgewekt, dromerig, strijdbaar, warm, speels, gespannen")
    var mood: String
    @Guide(description: "Eén natuurlijke Nederlandse zin in de derde persoon beginnend met 'Gaat over' of 'Beschrijft' over de inhoud van de tekst; nooit letterlijk vertalen en nooit 'ik' of 'mijn' gebruiken")
    var summaryNL: String
    @Guide(description: "One natural English sentence in third-person summarizing what the lyrics are about")
    var summaryEN: String
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
private struct OnDeviceSonicSceneCopy {
    @Guide(description: "Evocative, concise 2 to 4 word playlist title in the requested language, no quotes or punctuation")
    var title: String
    @Guide(description: "One inviting sentence (max 15 words) in the requested language describing the mood and tempo of the scene")
    var tagline: String
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
private struct OnDeviceYearStory {
    @Guide(description: "Short catchy listener archetype label (2 to 4 words) in the requested language")
    var persona: String
    @Guide(description: "Editorial magazine headline (5 to 10 words) grounded strictly in the provided listening stats")
    var headline: String
    @Guide(description: "2 crisp short paragraphs (2 sentences each) strictly citing only artists, tracks, genres, and numbers from the input")
    var paragraphs: [String]
    @Guide(description: "One memorable closing pull-quote sentence grounded in the listener's year stats")
    var highlight: String
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
private struct OnDeviceArtistPortrait {
    @Guide(description: "Short evocative 3 to 7 word subtitle capturing the listener's relationship with this artist")
    var tagline: String
    @Guide(description: "2 warm editorial sentences in the requested language grounded strictly in the given play counts, rank, bio, themes, and library links")
    var portrait: String
}

@available(macOS 26.0, iOS 26.0, *)
@Generable
private struct OnDeviceTastePortrait {
    @Guide(description: "Stylish 3 to 6 word editorial headline capturing this music taste profile")
    var headline: String
    @Guide(description: "2 insightful sentences in the requested language grounded strictly in the supplied genres, artists, eras, and balance percentages")
    var summary: String
}
#endif
