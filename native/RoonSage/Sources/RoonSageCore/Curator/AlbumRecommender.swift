import AudioAnalysis
import Foundation

/// Album recommendation & preview engine aggregated from the local unified library.
/// Port of `mediasage-roon/backend/recommender.py`.
public enum AlbumRecommender {

    public struct AlbumSummary: Sendable, Codable {
        public let albumKey: String
        public let album: String
        public let artist: String
        public let year: Int?
        public let trackCount: Int
        public let imageKey: String?
        public let genres: [String]
        public let avgEnergy: Double?
        public let reason: String?

        enum CodingKeys: String, CodingKey {
            case album, artist, year, genres, reason
            case albumKey = "album_key"
            case trackCount = "track_count"
            case imageKey = "image_key"
            case avgEnergy = "avg_energy"
        }
    }

    public static func preview(
        database: DatabaseManager,
        genres: [String] = [],
        decades: [Int] = [],
        limit: Int = 60
    ) async -> [AlbumSummary] {
        let tracks = MixSelection.playable(await database.unifiedTrackRows())
        let genresByID = await database.trackGenresMap()
        let wantedG = Set(genres.map { $0.lowercased() })
        let wantedD = Set(decades)

        var buckets: [String: [UnifiedTrackMeta]] = [:]
        for t in tracks {
            guard let alb = t.album.isEmpty ? nil : t.album else { continue }
            if !wantedD.isEmpty, let y = t.year, !wantedD.contains((y / 10) * 10) { continue }
            if !wantedG.isEmpty {
                let gs = genresByID[t.id] ?? []
                if gs.isDisjoint(with: wantedG) && !gs.contains(where: { wantedG.contains($0.lowercased()) }) {
                    continue
                }
            }
            let key = t.albumKey ?? "\(t.artist)|\(alb)"
            buckets[key, default: []].append(t)
        }

        let summaries: [AlbumSummary] = buckets.compactMap { key, list in
            guard let first = list.first else { return nil }
            var gSet: Set<String> = []
            var eSum = 0.0; var eCnt = 0
            for t in list {
                gSet.formUnion(genresByID[t.id] ?? [])
                if let e = t.energy { eSum += e; eCnt += 1 }
            }
            return AlbumSummary(
                albumKey: key,
                album: first.album,
                artist: first.artist,
                year: list.compactMap(\.year).min(),
                trackCount: list.count,
                imageKey: list.compactMap(\.imageKey).first,
                genres: Array(gSet).sorted().prefix(4).map { $0 },
                avgEnergy: eCnt > 0 ? ((eSum / Double(eCnt)) * 100).rounded() / 100 : nil,
                reason: nil
            )
        }
        return Array(summaries.sorted { $0.trackCount > $1.trackCount }.prefix(limit))
    }

    /// Albums for a request. The AI chooses from the ones whose sound and genres fit it best and that lie close to the
    /// listener's taste; when it can't, that is an error and not a list of the biggest box sets.
    public static func recommend(
        prompt: String,
        database: DatabaseManager,
        genres: [String] = [],
        decades: [Int] = [],
        count: Int = 6,
        tasteRanks: [String: Double] = [:],
        textEmbed: (@Sendable (String) -> [Float]?)? = nil,
        llmConfig: LLMConfig = LLMConfigStore.load(),
        askAI: SmartMixGenerator.AskAI? = nil
    ) async throws -> [AlbumSummary] {
        guard askAI != nil || LLMConfigStore.isEnabled(for: .album) else { throw LLMError.featureDisabled("album") }
        let effectiveConfig = LLMConfigStore.resolve(for: .album, base: llmConfig) ?? llmConfig
        guard askAI != nil || effectiveConfig.provider == .ollama || !effectiveConfig.apiKey.isEmpty else { throw MixError.aiNotConfigured }
        let ask = askAI ?? { system, user, maxTokens in
            try await LLMClient.shared.completeWithUsage(system: system, user: user, config: effectiveConfig, jsonMode: true,
                                                         temperature: 0.4, maxTokens: maxTokens, timeout: 180, purpose: .album)
        }
        let all = await preview(database: database, genres: genres, decades: decades, limit: .max)
            .filter { $0.trackCount >= 4 && TrackIdentity.normalisedPrimaryArtist($0.artist) != "various artists" }
        guard !all.isEmpty else { throw MixError.emptyPool }

        let tracks = MixSelection.playable(await database.unifiedTrackRows())
        var sound: [String: Double] = [:]
        if let textEmbed, !prompt.isEmpty, let matrix = await database.embeddingsMatrix() {
            let moods = await database.allMoodNames().map(\.mood), tags = await database.topGenres(limit: 80).map(\.genre)
            let brief = (try? await ask(MixBrief.systemPrompt(moods: moods, genres: tags), "Request: \(prompt)", 1500))
                .map { MixBrief.parse($0.text, moods: moods, genres: tags) } ?? MixBrief()
            let texts = brief.sound.isEmpty ? [prompt] : brief.sound
            sound = SoundAffinity.bonuses(queries: texts.compactMap { textEmbed($0) }, matrix: matrix, allowed: Set(tracks.map(\.id)))
        }
        var sums: [String: (total: Double, n: Int)] = [:]
        for t in tracks {
            let key = t.albumKey ?? "\(t.artist)|\(t.album)"
            let e = sums[key] ?? (0, 0)
            sums[key] = (e.total + (sound[t.id] ?? 0) + (tasteRanks[t.id] ?? 0.5) * 1.2, e.n + 1)
        }
        func score(_ a: AlbumSummary) -> Double { sums[a.albumKey].map { $0.total / Double(max(1, $0.n)) } ?? 0 }
        // One album per artist gives the AI more to choose from than ten by the same band.
        var artists: [String: Int] = [:]
        let pool = all.map { ($0, score($0)) }.sorted { $0.1 > $1.1 }.map(\.0).filter { a in
            let key = TrackIdentity.normalisedPrimaryArtist(a.artist)
            artists[key, default: 0] += 1
            return artists[key]! <= 2
        }.prefix(150).shuffled()

        let numbered = pool.enumerated().map { idx, a -> String in
            "\(idx + 1). \(a.artist) - \(a.album)\(a.year.map { " (\($0))" } ?? "") [\(a.genres.joined(separator: ", "))]"
        }.joined(separator: "\n")
        let dutch = SmartMixGenerator.playlistLanguage.lowercased() == "dutch"
        let system = """
        You recommend albums from the listener's own library, strictly from the numbered list. Return JSON:
        {"picks": [{"n": 1, "artist": "...", "reason": "..."}]}. Pick the \(count) albums that fit the request best, \
        at most one per artist. reason: one sentence about the album itself, in \(SmartMixGenerator.languageRule(dutch: dutch)).
        """
        let reply: LLMClient.CompletionWithUsage
        do { reply = try await ask(system, "Request: \(prompt)\n\nAlbums:\n\(numbered)", 3000) } catch {
            throw MixError.aiFailed(error.localizedDescription)
        }
        let picks = MixSelection.jsonObject(in: reply.text)?["picks"] as? [[String: Any]] ?? []
        var seen: Set<String> = []
        let chosen = picks.compactMap { p -> AlbumSummary? in
            guard let n = (p["n"] as? NSNumber)?.intValue ?? (p["n"] as? String).flatMap(Int.init),
                  n >= 1, n <= pool.count, seen.insert(pool[n - 1].albumKey).inserted else { return nil }
            let a = pool[n - 1]
            return AlbumSummary(albumKey: a.albumKey, album: a.album, artist: a.artist, year: a.year, trackCount: a.trackCount,
                                imageKey: a.imageKey, genres: a.genres, avgEnergy: a.avgEnergy, reason: p["reason"] as? String)
        }
        guard !chosen.isEmpty else { throw MixError.noUsablePicks(received: picks.count, matched: 0) }
        return Array(chosen.prefix(count))
    }
}
