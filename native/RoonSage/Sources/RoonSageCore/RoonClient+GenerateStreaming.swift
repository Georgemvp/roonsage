import AudioAnalysis
import Foundation

/// Generate from the whole streaming catalogue (Qobuz via Roon), not just the
/// library (Casper, 2026-12-10: "generate zou met een optie ook via Qobuz alle
/// miljoenen nummers moeten kunnen gebruiken").
///
/// The library pool is what RoonSage has measured; Qobuz has millions of tracks it
/// knows nothing about. So the language model, which does know music, names
/// concrete existing recordings for the request; each is looked up in Roon's global
/// search (which covers Qobuz) and only a real hit on BOTH title and artist is
/// kept. The survivors join the candidates as `qobuz_search::` tracks, which
/// `curateTracks` re-resolves at play time — the same path Discover Weekly uses.
@MainActor
extension RoonClient {
    struct StreamingSuggestion: Sendable, Equatable {
        let artist: String
        let title: String
    }

    /// How many recordings to ask for: twice the target, 20…40 — enough to leave a
    /// real choice after misses, few enough to resolve within the time budget.
    nonisolated static func streamingSuggestionCount(target: Int) -> Int {
        min(40, max(20, target * 2))
    }

    /// Parse `{"tracks":[{"artist":"…","title":"…"}]}`, tolerating prose around it.
    /// Drops empty and duplicate entries.
    nonisolated static func parseStreamingSuggestions(_ text: String, max: Int) -> [StreamingSuggestion] {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let obj = (try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8))) as? [String: Any],
              let arr = obj["tracks"] as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        var out: [StreamingSuggestion] = []
        for e in arr {
            let artist = ((e["artist"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let title = ((e["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !artist.isEmpty, !title.isEmpty,
                  seen.insert("\(artist.lowercased())|\(title.lowercased())").inserted else { continue }
            out.append(StreamingSuggestion(artist: artist, title: title))
            if out.count >= max { break }
        }
        return out
    }

    /// Does a search hit really belong to the suggestion? Both title and artist
    /// must agree — a title alone ("Home", "Intro") matches thousands of tracks.
    nonisolated static func streamingHitMatches(_ hit: TrackRecord, _ s: StreamingSuggestion) -> Bool {
        FuzzyMatch.score(hit.title, s.title) >= 0.6 && FuzzyMatch.score(hit.artist, s.artist) >= 0.5
    }

    /// Mix streaming candidates into the library pool so the curator sees both in
    /// its window: one streaming track after every `every` library tracks, the
    /// rest of either list appended.
    nonisolated static func interleave(library: [TrackRecord], streaming: [TrackRecord], every: Int = 2) -> [TrackRecord] {
        guard !streaming.isEmpty else { return library }
        var out: [TrackRecord] = []
        out.reserveCapacity(library.count + streaming.count)
        var s = streaming.makeIterator()
        for (i, t) in library.enumerated() {
            out.append(t)
            if (i + 1) % max(1, every) == 0, let next = s.next() { out.append(next) }
        }
        while let next = s.next() { out.append(next) }
        return out
    }

    nonisolated static func isStreamingCandidate(_ t: TrackRecord) -> Bool {
        t.id.hasPrefix("qobuz_search::")
    }

    /// Stage 3b — concrete recordings from the streaming catalogue for `request`.
    /// [] when Roon's browse service is unavailable or nothing resolves; never
    /// throws (the library pool still stands on its own).
    func streamingCandidates(request: String, analysis: RequestFilters, target: Int,
                             library: [TrackRecord], config: LLMConfig,
                             trace: GenerationTrace?) async -> [TrackRecord] {
        trace?.section("3b · Qobuz-catalogus")
        guard browseService != nil else {
            trace?.kv("qobuz", "niet beschikbaar (geen Roon-zoekdienst)")
            return []
        }
        let want = Self.streamingSuggestionCount(target: target)
        let works = analysis.titles.prefix(15).joined(separator: ", ")
        let system = """
        You suggest concrete, EXISTING recordings for a music request, as they appear on \
        streaming services (Qobuz/Spotify). Respond with ONLY a JSON object: \
        {"tracks": [{"artist": "...", "title": "..."}]} with up to \(want) entries. \
        Rules: real songs only, no invented titles; use the original title and the main artist; \
        max 2 songs per artist; vary eras and artists; follow the request's language, mood and scene. \
        When the request is about films, series, games or musicals, pick songs FROM those works.
        """
        let user = "Request: \(request)" + (works.isEmpty ? "" : "\nRelevant works: \(works)")
        guard let resp = try? await LLMClient.shared.complete(
            system: system, user: user, config: config,
            jsonMode: true, temperature: 0.5, maxTokens: 1800) else {
            trace?.kv("qobuz", "taalmodel gaf geen voorstellen")
            return []
        }
        let suggestions = Self.parseStreamingSuggestions(resp, max: want)

        // Skip what the pool already holds (same artist + title), so a streaming
        // candidate is genuinely new and not a duplicate of a library track.
        let have = Set(library.map { "\(FuzzyMatch.tokens($0.artist).sorted())|\(FuzzyMatch.tokens($0.title).sorted())" })
        let started = Date()
        var found: [TrackRecord] = []
        var misses = 0, dupes = 0
        for s in suggestions {
            // Roon's search is one session; keep it sequential and bounded in time.
            if Task.isCancelled || Date().timeIntervalSince(started) > 45 { break }
            let hits = await searchQobuz(query: "\(s.artist) \(s.title)", limit: 8)
            guard let best = hits.first(where: { Self.streamingHitMatches($0, s) }) else { misses += 1; continue }
            let key = "\(FuzzyMatch.tokens(best.artist).sorted())|\(FuzzyMatch.tokens(best.title).sorted())"
            if have.contains(key) || found.contains(where: { $0.id == best.id }) { dupes += 1; continue }
            found.append(best)
        }
        trace?.kv("qobuz", "voorgesteld \(suggestions.count) · gevonden \(found.count) · niet gevonden \(misses) · al in pool \(dupes)")
        return found
    }
}
