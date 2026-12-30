import AudioAnalysis
import Foundation
import GRDB

/// Extracted lyrical themes, mood, and one-line summary for a track, generated locally via Apple Intelligence.
public struct TrackLyricTheme: Sendable, Equatable {
    public let matchKey: String
    public let themes: [String]
    public let mood: String?
    public let summaryNL: String?
    public let summaryEN: String?
    public let analyzedAt: String

    public init(
        matchKey: String,
        themes: [String],
        mood: String? = nil,
        summaryNL: String? = nil,
        summaryEN: String? = nil,
        analyzedAt: String = ""
    ) {
        self.matchKey = matchKey
        self.themes = themes
        self.mood = mood
        self.summaryNL = summaryNL
        self.summaryEN = summaryEN
        self.analyzedAt = analyzedAt
    }
}

extension DatabaseManager {
    public func trackLyricTheme(matchKey: String) async -> TrackLyricTheme? {
        guard !matchKey.isEmpty else { return nil }
        return try? await pool.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT match_key, themes_json, mood, summary_nl, summary_en, analyzed_at
                FROM track_lyric_themes WHERE match_key = ?
                """, arguments: [matchKey]) else { return nil }
            let rawJSON: String = row["themes_json"] ?? "[]"
            let themes = (try? JSONDecoder().decode([String].self, from: Data(rawJSON.utf8))) ?? []
            return TrackLyricTheme(
                matchKey: row["match_key"] ?? matchKey,
                themes: themes,
                mood: row["mood"],
                summaryNL: row["summary_nl"],
                summaryEN: row["summary_en"],
                analyzedAt: row["analyzed_at"] ?? ""
            )
        }
    }

    public func upsertTrackLyricTheme(_ item: TrackLyricTheme) async {
        guard !item.matchKey.isEmpty else { return }
        let jsonData = (try? JSONEncoder().encode(item.themes)) ?? Data("[]".utf8)
        let themesJSON = String(bytes: jsonData, encoding: .utf8) ?? "[]"
        let ts = item.analyzedAt.isEmpty ? Self.isoFormatter.string(from: Date()) : item.analyzedAt
        try? await pool.write { db in
            try db.execute(sql: """
                INSERT INTO track_lyric_themes (match_key, themes_json, mood, summary_nl, summary_en, analyzed_at)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(match_key) DO UPDATE SET
                    themes_json = excluded.themes_json,
                    mood = excluded.mood,
                    summary_nl = excluded.summary_nl,
                    summary_en = excluded.summary_en,
                    analyzed_at = excluded.analyzed_at
                """, arguments: [item.matchKey, themesJSON, item.mood, item.summaryNL, item.summaryEN, ts])
        }
    }

    public func lyricThemeCounts() async -> (enriched: Int, total: Int) {
        (try? await pool.read { db in
            let enriched = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track_lyric_themes WHERE themes_json != '[]'") ?? 0
            let total = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM track_lyrics
                WHERE LENGTH(TRIM(COALESCE(plain, ''))) >= 80 AND COALESCE(instrumental, 0) = 0
                """) ?? 0
            return (enriched, total)
        }) ?? (0, 0)
    }

    /// Most-played tracks with lyrics not yet analyzed into `track_lyric_themes`.
    func topUnthemedLyrics(limit: Int) async -> [(matchKey: String, artist: String, title: String, lyrics: String)] {
        guard limit > 0 else { return [] }
        return (try? await pool.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT tl.match_key, MIN(t.artist) AS artist, MIN(t.title) AS title, tl.plain,
                       COALESCE(MAX(h.plays), 0) AS plays
                FROM track_lyrics tl
                JOIN tracks t ON t.match_key = tl.match_key
                LEFT JOIN track_lyric_themes lt ON lt.match_key = tl.match_key
                LEFT JOIN (
                    SELECT LOWER(artist) AS a, LOWER(title) AS ti, COUNT(*) AS plays
                    FROM listening_history
                    GROUP BY LOWER(artist), LOWER(title)
                ) h ON h.a = LOWER(t.artist) AND h.ti = LOWER(t.title)
                WHERE lt.match_key IS NULL
                  AND LENGTH(TRIM(COALESCE(tl.plain, ''))) >= 80
                  AND COALESCE(tl.instrumental, 0) = 0
                GROUP BY tl.match_key
                ORDER BY plays DESC, MIN(t.id) ASC
                LIMIT ?
                """, arguments: [limit])
            return rows.compactMap { r in
                guard let mk = r["match_key"] as String?,
                      let plain = r["plain"] as String?, !plain.isEmpty else { return nil }
                return (mk, (r["artist"] as String?) ?? "", (r["title"] as String?) ?? "", plain)
            }
        }) ?? []
    }

    /// Finds track IDs whose extracted lyrical themes, mood, or summary match a search query.
    public func searchTrackIDsByLyricTheme(_ query: String, limit: Int = 20) async -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.count >= 3, limit > 0 else { return [] }
        let pattern = "%\(trimmed)%"
        return (try? await pool.read { db in
            try String.fetchAll(db, sql: """
                SELECT MIN(t.id) AS id
                FROM track_lyric_themes lt
                JOIN tracks t ON t.match_key = lt.match_key
                WHERE LOWER(lt.themes_json) LIKE ?
                   OR LOWER(COALESCE(lt.mood, '')) LIKE ?
                   OR LOWER(COALESCE(lt.summary_nl, '')) LIKE ?
                   OR LOWER(COALESCE(lt.summary_en, '')) LIKE ?
                GROUP BY lt.match_key
                LIMIT ?
                """, arguments: [pattern, pattern, pattern, pattern, limit])
        }) ?? []
    }
}

public enum LyricThemeAnalyzer {

    public struct ParsedTheme: Sendable, Equatable {
        public let themes: [String]
        public let mood: String?
        public let summaryNL: String?
        public let summaryEN: String?
    }

    private static let instructions = """
        Analyze the given song lyrics and return ONLY a single compact JSON object with keys:
        {"themes":["word1","word2","word3"],"mood":"one Dutch mood word","summary_nl":"one short natural Dutch sentence about what the lyrics express","summary_en":"one short natural English sentence about what the lyrics express"}
        Rules:
        - themes: 2 to 4 lowercase Dutch single words or short phrases (e.g. nostalgie, onderweg, liefdesverdriet, hoop, nacht, vrijheid, verlangen, vriendschap, feest, protest).
        - Stay strictly grounded in the lyrics; never invent biographical facts, years, or studio details.
        - Output ONLY raw JSON without markdown fences or commentary.
        """

    public static func parseThemeJSON(_ raw: String) -> ParsedTheme? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            cleaned = cleaned.replacingOccurrences(of: #"^```[a-zA-Z]*\s*"#, with: "", options: .regularExpression)
            cleaned = cleaned.replacingOccurrences(of: #"\s*```$"#, with: "", options: .regularExpression)
        }
        guard let start = cleaned.firstIndex(of: "{"),
              let end = cleaned.lastIndex(of: "}") else { return nil }
        let slice = String(cleaned[start...end])
        guard let data = slice.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }

        var seen = Set<String>()
        let themes = ((obj["themes"] as? [String]) ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { $0.count >= 2 && $0.count <= 32 && seen.insert($0).inserted }
        guard !themes.isEmpty else { return nil }

        let mood = (obj["mood"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .nilIfEmpty
        let summaryNL = (obj["summary_nl"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
            .map { DJHost.trimExtract($0, maxChars: 220) }
        let summaryEN = (obj["summary_en"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
            .map { DJHost.trimExtract($0, maxChars: 220) }

        return ParsedTheme(
            themes: Array(themes.prefix(4)),
            mood: mood,
            summaryNL: summaryNL,
            summaryEN: summaryEN
        )
    }

    /// Background pass analyzing most-played lyrics via on-device Apple Intelligence, yielding immediately to live requests.
    public static func analyzeBatch(database: DatabaseManager, limit: Int = 12) async -> Int {
        guard EditorialTranslator.isAppleIntelligenceAvailable, limit > 0 else { return 0 }
        guard await !EditorialTranslator.shared.shouldYieldBackground() else { return 0 }

        let targets = await database.topUnthemedLyrics(limit: limit)
        guard !targets.isEmpty else { return 0 }

        var analyzed = 0
        let nowISO = DatabaseManager.isoFormatter.string(from: Date())
        for item in targets {
            if Task.isCancelled { break }
            if await EditorialTranslator.shared.shouldYieldBackground() { break }
            let excerpt = String(item.lyrics.prefix(1600))
            let prompt = "Song: \(item.title) — \(item.artist)\nLyrics:\n\(excerpt)"
            if let raw = await EditorialTranslator.shared.completeOnDevice(system: Self.instructions, user: prompt),
               let parsed = Self.parseThemeJSON(raw) {
                await database.upsertTrackLyricTheme(TrackLyricTheme(
                    matchKey: item.matchKey,
                    themes: parsed.themes,
                    mood: parsed.mood,
                    summaryNL: parsed.summaryNL,
                    summaryEN: parsed.summaryEN,
                    analyzedAt: nowISO
                ))
                analyzed += 1
            } else {
                // Record empty marker so safety-refused or unparseable lyrics don't loop forever.
                await database.upsertTrackLyricTheme(TrackLyricTheme(
                    matchKey: item.matchKey,
                    themes: [],
                    analyzedAt: nowISO
                ))
            }
        }
        return analyzed
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
