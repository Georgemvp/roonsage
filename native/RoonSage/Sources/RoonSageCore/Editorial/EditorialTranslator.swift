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
                You are a Dutch music editor summarizing song lyrics objectively in the third person.
                Write crisp, natural Dutch (never literal word-for-word lyric translations, never first-person 'ik' or 'mijn').
                Pick specific themes that genuinely match the song; avoid generic filler words.
                """
            let session = LanguageModelSession(instructions: instructions)
            do {
                let prompt = "Song: \(title) by \(artist)\nLyrics excerpt:\n\(String(lyrics.prefix(1400)))"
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
}

#if canImport(FoundationModels)
@available(macOS 26.0, iOS 26.0, *)
@Generable
private struct OnDeviceLyricAnalysis {
    @Guide(description: "2 to 4 distinct lowercase Dutch thematic keywords describing the song's topic (single noun each, specific to this song)")
    var themes: [String]
    @Guide(description: "One lowercase Dutch mood adjective describing the emotional tone of the lyrics")
    var mood: String
    @Guide(description: "One natural Dutch sentence in third-person starting with 'Gaat over' or 'Beschrijft' summarizing what the lyrics are about; never translate lyric lines literally or use first-person 'ik'")
    var summaryNL: String
    @Guide(description: "One natural English sentence in third-person summarizing what the lyrics are about")
    var summaryEN: String
}
#endif
