import AudioAnalysis
import Foundation
import GRDB

/// Keeps the stored map (`map_x`/`map_y`) up to date and hands it out in one compact piece.
public actor SoundMapService {
    static let versionKey = "sound_map_version"
    private var building: Task<Int, Never>?
    private var lastTry: Date?

    public init() {}

    public var isBuilding: Bool { building != nil }

    public struct State: Sendable, Equatable {
        public let withVector: Int
        public let placed: Int
        public let current: Bool
        /// A few new tracks can wait; a map of another kind, or one that misses more than 3 %, is made again.
        public var isStale: Bool { withVector >= 3 && (!current || Double(withVector - placed) > max(20, Double(withVector) * 0.03)) }
    }

    static func state(_ database: DatabaseManager) async -> State {
        (try? await database.pool.read { db in
            let r = try Row.fetchOne(db, sql: """
                SELECT COUNT(*) AS n, COUNT(map_x) AS placed FROM track_audio_features WHERE embedding IS NOT NULL
                """)
            let version = try String.fetchOne(db, sql: "SELECT value FROM sync_state WHERE key = ?", arguments: [versionKey])
            return State(withVector: r?["n"] ?? 0, placed: r?["placed"] ?? 0, current: version == SoundMap.version)
        }) ?? State(withVector: 0, placed: 0, current: false)
    }

    /// Makes the map again when it is out of date. Callers that arrive meanwhile wait for the same one.
    @discardableResult
    public func refreshIfStale(_ database: DatabaseManager) async -> Int {
        if let building { return await finish(building) }
        // A map that could not be made is not tried again on every visit.
        if let lastTry, Date().timeIntervalSince(lastTry) < 1800 { return 0 }
        guard await Self.state(database).isStale else { return 0 }
        if let building { return await finish(building) }
        lastTry = Date()
        let task = Task.detached(priority: .utility) { await Self.build(database) }
        building = task
        return await finish(task)
    }

    /// Whoever is first to hear that it is done clears it, so nobody is told that it is still being made.
    private func finish(_ task: Task<Int, Never>) async -> Int {
        let placed = await task.value
        if building == task { building = nil }
        return placed
    }

    /// The same in the background, for a page that shows what there is meanwhile.
    public func startIfStale(_ database: DatabaseManager, whenDone: @escaping @Sendable () async -> Void) async -> Bool {
        if building != nil { return true }
        if let lastTry, Date().timeIntervalSince(lastTry) < 1800 { return false }
        guard await Self.state(database).isStale else { return false }
        Task { if await self.refreshIfStale(database) > 0 { await whenDone() } }
        return true
    }

    private static func build(_ database: DatabaseManager) async -> Int {
        let started = Date()
        guard let vectors = await database.featureVectors() else { return 0 }
        let points = SoundMap.project(flat: vectors.flat, n: vectors.keys.count, dim: vectors.dim)
        guard points.count == vectors.keys.count else { return 0 }
        do {
            try await database.updateMapCoords(zip(vectors.keys, points).map { ($0, Double($1.x), Double($1.y)) })
            try await database.setSoundMapVersion(SoundMap.version)
        } catch {
            Log.warning("Klankkaart opslaan mislukt: \(error)", category: .app)
            return 0
        }
        Log.info("Klankkaart: \(points.count) nummers geplaatst in \(Int(Date().timeIntervalSince(started))) s", category: .app)
        return points.count
    }
}

extension DatabaseManager {
    struct FeatureVectors: Sendable { let keys: [String]; let flat: [Float]; let dim: Int }

    /// Every stored sound vector once, by match key.
    func featureVectors() async -> FeatureVectors? {
        (try? await pool.read { db -> FeatureVectors? in
            var keys: [String] = [], flat: [Float] = [], dim = 0
            let rows = try Row.fetchCursor(db, sql: "SELECT match_key, embedding FROM track_audio_features WHERE embedding IS NOT NULL ORDER BY match_key")
            while let r = try rows.next() {
                guard let key = r["match_key"] as String?, let data = r["embedding"] as Data?, data.count >= 8, data.count % 4 == 0 else { continue }
                if dim == 0 { dim = data.count / 4 }
                guard data.count == dim * 4 else { continue }
                keys.append(key)
                data.withUnsafeBytes { flat.append(contentsOf: $0.bindMemory(to: Float.self)) }
            }
            return keys.isEmpty ? nil : FeatureVectors(keys: keys, flat: flat, dim: dim)
        }) ?? nil
    }

    func setSoundMapVersion(_ version: String) async throws {
        try await pool.write { db in
            try db.execute(sql: "INSERT INTO sync_state (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                           arguments: [SoundMapService.versionKey, version])
        }
    }

    /// The whole library as a map, in columns: tens of thousands of tracks as separate objects would be ten times the size.
    /// Coordinates run from 0 to 4095; -1 (or 0 for a year) means unknown. `live` is 1 when there is only a live recording.
    func soundMapColumns() async -> [String: any Sendable] {
        let plays = Dictionary(((try? await playStatsByMatchKey()) ?? []).map { ($0.matchKey, ($0.count, $0.lastPlayed)) }, uniquingKeysWith: { a, _ in a })
        let now = Date()
        return (try? await pool.read { db -> [String: any Sendable] in
            let hasPlex = try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM tracks WHERE id LIKE 'plex::%')") ?? false
            // Every track gets the most telling of its genres: the rarest that still names a real group. "Pop/Rock" on a
            // third of a library says nothing.
            let notGenres: Set<String> = ["special purpose", "special purpose artist", "other", "unknown", "music", "miscellaneous", "non-music"]
            var genresOf: [String: Set<String>] = [:]
            for sql in ["SELECT match_key, genre FROM track_mb_genres", "SELECT match_key, genre FROM track_deezer_genres",
                        "SELECT t.match_key, g.genre FROM track_genres g JOIN tracks t ON t.id = g.track_id WHERE t.match_key IS NOT NULL"] {
                let rows = try Row.fetchCursor(db, sql: sql)
                while let r = try rows.next() {
                    guard let key = r[0] as String?, let genre = (r[1] as String?)?.lowercased(), !genre.isEmpty, !notGenres.contains(genre) else { continue }
                    genresOf[key, default: []].insert(genre)
                }
            }
            var sizes: [String: Int] = [:]
            for set in genresOf.values { for g in set { sizes[g, default: 0] += 1 } }
            let enough = max(8, genresOf.count / 250)
            var ids: [String] = [], x: [Int] = [], y: [Int] = [], energy: [Int] = [], year: [Int] = [], genre: [Int] = []
            var count: [Int] = [], ago: [Int] = [], live: [Int] = [], keyCol: [Int] = [], bpmCol: [Int] = []
            var names: [String] = [], indexOf: [String: Int] = [:], idByMatchKey: [String: String] = [:]
            let iso = ISO8601DateFormatter()
            let camelotIndex: (String?) -> Int = { raw in
                guard let raw, !raw.isEmpty else { return -1 }
                let s = raw.trimmingCharacters(in: .whitespaces).uppercased()
                guard let letter = s.last, letter == "A" || letter == "B",
                      let num = Int(s.dropLast()), (1...12).contains(num) else { return -1 }
                return (num - 1) + (letter == "B" ? 12 : 0)
            }
            let rows = try Row.fetchCursor(db, sql: """
                SELECT COALESCE(MIN(CASE WHEN t.is_live = 0 THEN t.id END), MIN(t.id)) AS id, MIN(t.is_live) AS live, t.match_key AS mk,
                       f.map_x AS x, f.map_y AS y, f.energy AS e, f.camelot AS k, f.bpm AS bpm, COALESCE(oy.year, MIN(t.year)) AS year
                FROM tracks t JOIN track_audio_features f ON f.match_key = t.match_key
                LEFT JOIN track_original_year oy ON oy.match_key = t.match_key
                WHERE f.map_x IS NOT NULL \(hasPlex ? "AND t.id LIKE 'plex::%'" : "")
                GROUP BY t.match_key ORDER BY t.match_key
                """)
            while let r = try rows.next() {
                guard let id = r["id"] as String?, let mk = r["mk"] as String?, let px = r["x"] as Double?, let py = r["y"] as Double? else { continue }
                ids.append(id); x.append(Int(px * 4095)); y.append(Int(py * 4095))
                idByMatchKey[mk] = id
                energy.append((r["e"] as Double?).map { Int(max(0, min(1, $0)) * 100) } ?? -1)
                year.append((r["year"] as Int?).flatMap { (1900...2035).contains($0) ? $0 : nil } ?? 0)
                keyCol.append(camelotIndex(r["k"] as String?))
                bpmCol.append((r["bpm"] as Double?).flatMap { $0 > 20 && $0 < 300 ? Int($0.rounded()) : nil } ?? 0)
                let best = genresOf[mk]?.filter { sizes[$0, default: 0] >= enough }.min { (sizes[$0]!, $0) < (sizes[$1]!, $1) }
                if let best {
                    if indexOf[best] == nil { indexOf[best] = names.count; names.append(best) }
                    genre.append(indexOf[best]!)
                } else { genre.append(-1) }
                live.append((r["live"] as Int?) ?? 0)
                let p = plays[mk]
                count.append(p?.0 ?? 0)
                ago.append(p.flatMap { iso.date(from: $0.1) }.map { max(0, Int(now.timeIntervalSince($0) / 86_400)) } ?? -1)
            }
            // Chronological recent listening trail on the map (oldest → newest, max 12 tracks).
            let trail: [String] = plays
                .filter { !$0.value.1.isEmpty && idByMatchKey[$0.key] != nil }
                .sorted { $0.value.1 > $1.value.1 }
                .prefix(12)
                .reversed()
                .compactMap { idByMatchKey[$0.key] }
            // A song on three albums is one dot, so the number of dots says little about how much was analysed.
            let songs = try Row.fetchOne(db, sql: """
                SELECT COUNT(*) AS total, COUNT(f.match_key) AS analysed FROM tracks t
                LEFT JOIN track_audio_features f ON f.match_key = t.match_key AND f.embedding IS NOT NULL
                \(hasPlex ? "WHERE t.id LIKE 'plex::%'" : "")
                """)
            return ["count": ids.count, "live": live, "analysed": (songs?["analysed"] as Int?) ?? 0, "total": (songs?["total"] as Int?) ?? 0,
                    "ids": ids, "x": x, "y": y, "energy": energy, "year": year, "genre": genre,
                    "key": keyCol, "bpm": bpmCol, "trail": trail,
                    "genres": names, "plays": count, "days_ago": ago]
        }) ?? [:]
    }
}
