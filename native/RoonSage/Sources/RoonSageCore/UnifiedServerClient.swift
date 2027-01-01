import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
public enum UnifiedServerError: Error, LocalizedError, Sendable {
    case notConfigured
    case badStatus(Int, String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return CoreStrings.s("core.error.noServer", "Geen verbinding met de RoonSage-server.")
        case .badStatus(let code, let body): return Self.message(status: code, body: body)
        case .invalidResponse: return CoreStrings.s("core.error.badResponse", "Het antwoord van de server kon niet worden gelezen.")
        }
    }

    /// What the server says is meant for people, so it is shown as it is. Only without such a sentence does the code matter.
    static func message(status: Int, body: String) -> String {
        if status == 401 || status == 403 {
            return CoreStrings.s("core.error.notApproved", "Dit toestel is nog niet goedgekeurd. Keur het goed in RoonSage op je Mac of server.")
        }
        if let obj = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
           let text = (obj["error"] as? String) ?? (obj["detail"] as? String), !text.isEmpty {
            return text
        }
        if status == 429 {
            return CoreStrings.s("core.error.tooMany", "Even te veel verzoeken. Probeer het over een minuut opnieuw.")
        }
        return String(format: CoreStrings.s("core.error.serverStatus", "De server antwoordde met een fout (%d). Probeer het zo opnieuw."), status)
    }
}

/// Cuts a byte stream into Server-Sent Events. Not built on `bytes.lines`: that skips empty lines, and the empty line is
/// what ends an event.
struct SSEParser {
    private var line: [UInt8] = []
    private var event = "message"
    private var data: [String] = []

    mutating func feed(_ byte: UInt8) -> UnifiedServerClient.SSEEvent? {
        guard byte == 0x0A else { line.append(byte); return nil }
        if line.last == 0x0D { line.removeLast() }
        let text = String(decoding: line, as: UTF8.self)
        line.removeAll(keepingCapacity: true)
        if text.isEmpty { return finish() }
        if text.hasPrefix("event:") {
            event = text.dropFirst(6).trimmingCharacters(in: .whitespaces)
        } else if text.hasPrefix("data:") {
            data.append(text.dropFirst(5).trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    /// The event that is complete now; also called once when the stream ends.
    mutating func finish() -> UnifiedServerClient.SSEEvent? {
        defer { event = "message"; data.removeAll(keepingCapacity: true) }
        guard !data.isEmpty else { return nil }
        return .init(event: event, json: Data(data.joined(separator: "\n").utf8))
    }
}

/// Async HTTP + SSE client for the unified `RoonSage Analyzer` `/api/*` contract.
/// Gracefully reports `isConfigured == false` in Plex-only mode when no server URL is stored.
public final class UnifiedServerClient: Sendable {
    public static let shared = UnifiedServerClient()

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public var baseURL: URL? {
        let raw = (UserDefaults.standard.string(forKey: "library_import_url") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !raw.isEmpty, let url = URL(string: raw) else { return nil }
        return url
    }

    public var isConfigured: Bool { baseURL != nil }

    // MARK: - Covers

    /// An image key with this prefix is fetched through the server (`/api/art`), which knows the cover of every track,
    /// album and mix. `RoonClient.imageURL(forKey:size:)` understands it, so every cover view does.
    public static let artKeyPrefix = "server-art::"

    public func artURL(_ key: String, size: Int) -> URL? {
        guard let base = baseURL, !key.isEmpty,
              let encoded = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return URL(string: "/api/art/\(encoded)?size=\(size)&width=\(size)", relativeTo: base)?.absoluteURL
    }

    /// The request for a picture. Only the own server gets this device's token, and never in the address.
    public func imageRequest(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        if url.path.hasPrefix("/api/art/"), let base = baseURL,
           url.scheme == base.scheme, url.host == base.host, url.port == base.port {
            request.setValue(LibraryShareServer.ensureDeviceToken(), forHTTPHeaderField: LibraryShareServer.tokenHeader)
        }
        return request
    }

    // MARK: - DTOs

    public struct TrackDTO: Sendable, Codable, Identifiable, Hashable {
        public var id: String { ratingKey }
        public let ratingKey: String
        public let title: String
        public let artist: String
        public let album: String?
        public let year: Int?
        public let durationMs: Int?
        public let imageKey: String?
        public let bpm: Double?
        public let camelot: String?
        public let energy: Double?
        public let reason: String?
        public let group: String?
        public let taste: Double?

        enum CodingKeys: String, CodingKey {
            case title, artist, album, year, bpm, camelot, energy, reason, group, taste
            case ratingKey = "rating_key"
            case durationMs = "duration_ms"
            case imageKey = "image_key"
        }

        /// The cover through the server: a track's own picture is often missing, its id finds the album.
        public var coverKey: String { UnifiedServerClient.artKeyPrefix + ratingKey }

        public var asTrackRecord: TrackRecord {
            TrackRecord(id: ratingKey, title: title, artist: artist, album: album, imageKey: imageKey)
        }
    }

    public struct ScheduleDTO: Sendable, Codable, Identifiable {
        public let id: String
        public let playlistTitle: String
        public let frequency: String
        public let hour: Int
        public let weekday: Int
        public let enabled: Bool
        public let nextRunAt: String?
        public let lastRunAt: String?
        public let lastError: String?

        enum CodingKeys: String, CodingKey {
            case id, frequency, hour, weekday, enabled
            case playlistTitle = "playlist_title"
            case nextRunAt = "next_run_at"
            case lastRunAt = "last_run_at"
            case lastError = "last_error"
        }
    }

    public struct ResultSummaryDTO: Sendable, Codable, Identifiable {
        public let id: String
        public let resultType: String
        public let title: String
        public let subtitle: String?
        public let prompt: String?
        public let trackCount: Int
        public let snapshotJSON: String
        public let createdAt: String
        public let artKey: String?
        public let requestJSON: String?

        enum CodingKeys: String, CodingKey {
            case id, title, subtitle, prompt
            case artKey = "art_key"
            case requestJSON = "request_json"
            case resultType = "result_type"
            case trackCount = "track_count"
            case snapshotJSON = "snapshot_json"
            case createdAt = "created_at"
        }

        public var tracks: [TrackDTO] {
            guard let data = snapshotJSON.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode([TrackDTO].self, from: data) else { return [] }
            return decoded
        }
    }

    public struct TasteProfileSnapshot: Sendable {
        public let own: [String: Double]
        public let target: [String: Double]
        public let topGenres: [String]
        public let lately: [String]
        public let favourites: [String]
        public let finds: [String]
        public let modelReady: Bool
        public let listens: Int
        public let auc: Double?
    }

    public struct InsightFinding: Sendable, Identifiable {
        public let id = UUID()
        public let text: String
        public let metric: String?
    }

    public struct InsightsSnapshot: Sendable {
        public let findings: [InsightFinding]
        public let totalRuns: Int
        public let totalPlays: Int
    }

    /// A mood of the library ("Sounds of your library"): a group of tracks that sound alike.
    public struct SceneDTO: Sendable, Codable, Identifiable, Hashable {
        public let id: String
        public let title: String
        public let tagline: String?
        public let trackCount: Int
        public let bpm: Int
        public let artKeys: [String]

        enum CodingKeys: String, CodingKey {
            case id, title, tagline
            case trackCount = "track_count"
            case bpm = "avg_bpm"
            case artKeys = "art_keys"
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            title = try c.decode(String.self, forKey: .title)
            tagline = try? c.decodeIfPresent(String.self, forKey: .tagline)
            trackCount = (try? c.decode(Int.self, forKey: .trackCount)) ?? 0
            bpm = (try? c.decode(Double.self, forKey: .bpm)).map { Int($0.rounded()) } ?? 0
            artKeys = (try? c.decode([String].self, forKey: .artKeys)) ?? []
        }
    }

    /// Artists and genres to start a wish from, out of the listening history.
    public struct IdeasDTO: Sendable, Codable {
        public var moment: [String]?
        public var lately: [String]?
        public var missed: [String]?
        public var genres: [String]?
    }

    /// How a mix that is being made is doing (`GET /api/mix/status`).
    public struct MixStatusDTO: Sendable, Codable, Equatable {
        public var state: String
        public var step: String?
        public var resultID: String?
        public var message: String?

        enum CodingKeys: String, CodingKey {
            case state, step, message
            case resultID = "result_id"
        }

        public init(state: String, step: String? = nil, resultID: String? = nil, message: String? = nil) {
            self.state = state; self.step = step; self.resultID = resultID; self.message = message
        }
    }

    /// Where a saved mix went to.
    public struct SavedPlaylist: Sendable, Equatable {
        public var playlistID: String?
        public var inPlex: Bool
        public var inRoon: Bool
        public var error: String?

        public init(playlistID: String? = nil, inPlex: Bool, inRoon: Bool, error: String? = nil) {
            self.playlistID = playlistID; self.inPlex = inPlex; self.inRoon = inRoon; self.error = error
        }
    }

    public struct SSEEvent: Sendable {
        public let event: String
        public let json: Data
    }

    // MARK: - Request Builder

    private func makeRequest(path: String, method: String = "GET", body: Data? = nil, accept: String = "application/json") throws -> URLRequest {
        guard let base = baseURL else { throw UnifiedServerError.notConfigured }
        guard let url = URL(string: path, relativeTo: base) else { throw UnifiedServerError.invalidResponse }
        var req = URLRequest(url: url, timeoutInterval: method == "POST" ? 120 : 30)
        req.httpMethod = method
        req.setValue(accept, forHTTPHeaderField: "Accept")
        req.setValue(LibraryShareServer.ensureDeviceToken(), forHTTPHeaderField: LibraryShareServer.tokenHeader)
        req.setValue(LibraryShareServer.thisDeviceName, forHTTPHeaderField: LibraryShareServer.deviceHeader)
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if method == "POST" || method == "PATCH" {
            req.httpBody = Data("{}".utf8)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return req
    }

    private func sendJSON(path: String, method: String = "GET", payload: [String: Any]? = nil) async throws -> Data {
        let body = try payload.map { try JSONSerialization.data(withJSONObject: $0) }
        let req = try makeRequest(path: path, method: method, body: body)
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw UnifiedServerError.invalidResponse }
        guard (200...299).contains(http.statusCode) else {
            throw UnifiedServerError.badStatus(http.statusCode, String(decoding: data.prefix(2000), as: UTF8.self))
        }
        return data
    }

    // MARK: - Endpoints

    public func fetchHealth() async throws -> [String: Any] {
        let data = try await sendJSON(path: "/api/health")
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    public func fetchSchedules() async throws -> [ScheduleDTO] {
        let data = try await sendJSON(path: "/api/schedules")
        struct Wrapper: Codable { let schedules: [ScheduleDTO] }
        return try JSONDecoder().decode(Wrapper.self, from: data).schedules
    }

    public func runSchedule(id: String) async throws {
        _ = try await sendJSON(path: "/api/schedules/\(id)/run", method: "POST")
    }

    public func createDagdeelmix(taste: String = "", trackCount: Int = 25) async throws {
        _ = try await sendJSON(path: "/api/dayparts/playlist", method: "POST",
                               payload: ["taste": taste, "track_count": trackCount])
    }

    public func createOntdekkingsmix(weekday: Int = 4, hour: Int = 7, trackCount: Int = 25) async throws {
        _ = try await sendJSON(path: "/api/discovery/playlist", method: "POST",
                               payload: ["weekday": weekday, "hour": hour, "track_count": trackCount])
    }

    public func fetchResults(limit: Int = 20) async throws -> [ResultSummaryDTO] {
        let data = try await sendJSON(path: "/api/results?limit=\(limit)")
        struct Wrapper: Codable { let results: [ResultSummaryDTO] }
        return try JSONDecoder().decode(Wrapper.self, from: data).results
    }

    public func fetchResultDetail(id: String) async throws -> ResultSummaryDTO {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let data = try await sendJSON(path: "/api/results/\(encoded)")
        return try JSONDecoder().decode(ResultSummaryDTO.self, from: data)
    }

    public func sendFeedback(ratingKey: String, vote: String, scheduleID: String? = nil) async throws {
        var payload: [String: Any] = ["rating_key": ratingKey, "vote": vote]
        if let scheduleID { payload["schedule_id"] = scheduleID }
        _ = try await sendJSON(path: "/api/feedback", method: "POST", payload: payload)
    }

    /// Saves the mix in Plex and for Roon. With `playlistID` the earlier playlist is updated instead of made again.
    public func savePlaylist(title: String, narrative: String, trackKeys: [String], playlistID: String? = nil) async throws -> SavedPlaylist {
        var payload: [String: Any] = ["title": title, "narrative": narrative, "track_keys": trackKeys]
        if let playlistID { payload["playlist_id"] = playlistID }
        let data = try await sendJSON(path: playlistID == nil ? "/api/playlist" : "/api/playlist/update", method: "POST", payload: payload)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw UnifiedServerError.invalidResponse }
        let roon = obj["roon"] as? [String: Any]
        return SavedPlaylist(
            playlistID: obj["playlist_id"] as? String, inPlex: ((obj["plex"] as? [String: Any])?["saved"] as? Bool) ?? false,
            inRoon: (roon?["written"] as? Bool) ?? false,
            error: (obj["error"] as? String) ?? (roon?["error"] as? String))
    }

    public func fetchMixStatus(runKey: String) async throws -> MixStatusDTO {
        try JSONDecoder().decode(MixStatusDTO.self, from: await sendJSON(path: "/api/mix/status?run=\(runKey)"))
    }

    public func fetchScenes(dutch: Bool) async throws -> [SceneDTO] {
        struct Wrapper: Codable { let scenes: [SceneDTO] }
        return try JSONDecoder().decode(Wrapper.self, from: await sendJSON(path: "/api/sonic/scenes?lang=\(dutch ? "nl" : "en")")).scenes
    }

    /// Another mix from the scene on every call.
    public func fetchSceneMix(id: String) async throws -> [TrackDTO] {
        struct Wrapper: Codable { let tracks: [TrackDTO] }
        return try JSONDecoder().decode(Wrapper.self, from: await sendJSON(path: "/api/sonic/scenes/mix", method: "POST", payload: ["id": id])).tracks
    }

    public func fetchIdeas() async throws -> IdeasDTO {
        try JSONDecoder().decode(IdeasDTO.self, from: await sendJSON(path: "/api/listening/ideas"))
    }

    /// The daily mix with an occasion out of today ("Smart-AI Mixes").
    public func createSmartAIMix(hour: Int = 6, trackCount: Int = 25) async throws {
        _ = try await sendJSON(path: "/api/today/playlist", method: "POST",
                               payload: ["hour": hour, "track_count": trackCount, "timezone": TimeZone.current.identifier])
    }

    public func deleteResult(id: String) async throws {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        _ = try await sendJSON(path: "/api/results/\(encoded)", method: "DELETE")
    }

    /// True when an AI is set up; without one the server picks by taste and sound.
    public func fetchAIReady() async throws -> Bool {
        let obj = try JSONSerialization.jsonObject(with: await sendJSON(path: "/api/config")) as? [String: Any]
        return (obj?["llm_configured"] as? Bool) ?? false
    }

    public func playOnRoon(zoneID: String, title: String) async throws {
        _ = try await sendJSON(path: "/api/roon/play", method: "POST",
                               payload: ["zone_id": zoneID, "title": title])
    }

    public func sonicSearch(query: String, limit: Int = 25) async throws -> [TrackDTO] {
        let data = try await sendJSON(path: "/api/sonic/search", method: "POST",
                                      payload: ["query": query, "limit": limit])
        struct Wrapper: Codable { let tracks: [TrackDTO] }
        return try JSONDecoder().decode(Wrapper.self, from: data).tracks
    }

    public func fetchTasteProfile() async throws -> TasteProfileSnapshot {
        let data = try await sendJSON(path: "/api/taste/profile")
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw UnifiedServerError.invalidResponse
        }
        let own = (obj["own"] as? [String: Double]) ?? [:]
        let target = (obj["target"] as? [String: Double]) ?? [:]
        let profile = (obj["profile"] as? [String: Any]) ?? [:]
        let model = (obj["model"] as? [String: Any]) ?? [:]
        let genres = ((profile["genres"] as? [String]) ?? [])
        let lately = (profile["lately"] as? [String]) ?? []
        let favs = (profile["favourites"] as? [String]) ?? []
        let finds = (profile["finds"] as? [String]) ?? []
        return TasteProfileSnapshot(
            own: own,
            target: target,
            topGenres: genres,
            lately: lately,
            favourites: favs,
            finds: finds,
            modelReady: (model["ready"] as? Bool) ?? false,
            listens: (model["listens"] as? Int) ?? 0,
            auc: model["auc"] as? Double
        )
    }

    public func fetchInsights(days: Int = 30) async throws -> InsightsSnapshot {
        let data = try await sendJSON(path: "/api/insights?days=\(days)")
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw UnifiedServerError.invalidResponse
        }
        let rawFindings = (obj["findings"] as? [[String: Any]]) ?? []
        let findings = rawFindings.compactMap { item -> InsightFinding? in
            guard let text = item["text"] as? String, !text.isEmpty else { return nil }
            return InsightFinding(text: text, metric: item["metric"] as? String)
        }
        return InsightsSnapshot(
            findings: findings,
            totalRuns: (obj["runs"] as? Int) ?? 0,
            totalPlays: (obj["plays"] as? Int) ?? 0
        )
    }

    /// Makes a mix (`POST /api/generate/stream`) and hands over every event the moment it arrives.
    /// `runKey` lets `fetchMixStatus` find the mix back when the connection is lost.
    public func streamGenerate(
        _ request: SmartMixGenerator.GenerateRequest, runKey: String,
        onEvent: @escaping @Sendable (SSEEvent) async -> Void
    ) async throws {
        var payload = (try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any]) ?? [:]
        payload["run_key"] = runKey
        var req = try makeRequest(path: "/api/generate/stream", method: "POST",
                                  body: JSONSerialization.data(withJSONObject: payload), accept: "text/event-stream")
        // Choosing with AI can be silent for minutes. A connection that is really gone is noticed through the status.
        req.timeoutInterval = 600
        var parser = SSEParser()
        #if os(Linux)
        let (data, response) = try await session.data(for: req)
        try Self.check(response)
        for byte in data { if let event = parser.feed(byte) { await onEvent(event) } }
        #else
        let (bytes, response) = try await session.bytes(for: req)
        try Self.check(response)
        for try await byte in bytes { if let event = parser.feed(byte) { await onEvent(event) } }
        #endif
        if let event = parser.finish() { await onEvent(event) }
    }

    private static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw UnifiedServerError.invalidResponse }
        guard (200...299).contains(http.statusCode) else { throw UnifiedServerError.badStatus(http.statusCode, "") }
    }
}
