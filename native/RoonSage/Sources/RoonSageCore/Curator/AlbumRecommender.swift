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
        let tracks = await database.unifiedTrackRows()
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

    public static func recommend(
        prompt: String,
        database: DatabaseManager,
        genres: [String] = [],
        decades: [Int] = [],
        count: Int = 6,
        llmConfig: LLMConfig = LLMConfigStore.load()
    ) async -> [AlbumSummary] {
        let pool = await preview(database: database, genres: genres, decades: decades, limit: 150)
        guard !pool.isEmpty else { return [] }
        guard llmConfig.provider == .ollama || !llmConfig.apiKey.isEmpty else {
            return Array(pool.prefix(count))
        }
        let numbered = pool.enumerated().map { idx, a in
            "\(idx + 1). \(a.artist) - \(a.album)\(a.year.map { " (\($0))" } ?? "") [\(a.genres.joined(separator: ", "))]"
        }.joined(separator: "\n")
        let system = """
        You recommend albums strictly from the numbered list. Return JSON:
        {"picks": [{"n": 1, "reason": "korte Nederlandse uitleg"}]}.
        Pick \(count) fitting albums.
        """
        guard let reply = try? await LLMClient.shared.completeWithUsage(
            system: system, user: "Request: \(prompt)\n\nAlbums:\n\(numbered)",
            config: llmConfig, jsonMode: true, temperature: 0.4, maxTokens: 1500
        ),
              let s = reply.text.firstIndex(of: "{"),
              let e = reply.text.lastIndex(of: "}"),
              let data = String(reply.text[s...e]).data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let picks = obj["picks"] as? [[String: Any]] else {
            return Array(pool.prefix(count))
        }

        var chosen: [AlbumSummary] = []
        var seen: Set<String> = []
        for p in picks {
            guard let n = p["n"] as? Int, n >= 1, n <= pool.count else { continue }
            let base = pool[n - 1]
            guard seen.insert(base.albumKey).inserted else { continue }
            chosen.append(AlbumSummary(
                albumKey: base.albumKey, album: base.album, artist: base.artist,
                year: base.year, trackCount: base.trackCount, imageKey: base.imageKey,
                genres: base.genres, avgEnergy: base.avgEnergy,
                reason: p["reason"] as? String
            ))
            if chosen.count >= count { break }
        }
        return chosen.isEmpty ? Array(pool.prefix(count)) : chosen
    }
}
