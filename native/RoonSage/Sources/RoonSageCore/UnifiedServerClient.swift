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
        case .badStatus(let code, let body): return body.isEmpty ? "HTTP \(code)" : "HTTP \(code): \(body)"
        case .invalidResponse: return CoreStrings.s("core.error.badResponse", "Het antwoord van de server kon niet worden gelezen.")
        }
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

        enum CodingKeys: String, CodingKey {
            case id, title, subtitle, prompt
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
            throw UnifiedServerError.badStatus(http.statusCode, String(decoding: data.prefix(200), as: UTF8.self))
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

    public func savePlaylist(title: String, narrative: String, trackKeys: [String]) async throws -> Bool {
        let data = try await sendJSON(path: "/api/playlist", method: "POST",
                                      payload: ["title": title, "narrative": narrative, "track_keys": trackKeys])
        let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return (obj["success"] as? Bool) ?? false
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

    /// Streams SSE frames from `POST /api/generate/stream`.
    public func streamGenerate(
        prompt: String,
        trackCount: Int = 25,
        seasonal: String = "auto",
        energyArc: String = "auto",
        onEvent: @escaping @Sendable (SSEEvent) async -> Void
    ) async throws {
        let payload: [String: Any] = [
            "prompt": prompt,
            "track_count": trackCount,
            "seasonal": seasonal,
            "energy_arc": energyArc,
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let req = try makeRequest(path: "/api/generate/stream", method: "POST", body: body, accept: "text/event-stream")
        #if os(Linux)
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw UnifiedServerError.invalidResponse }
        guard (200...299).contains(http.statusCode) else {
            throw UnifiedServerError.badStatus(http.statusCode, "")
        }

        var currentEvent = "message"
        var dataLines: [String] = []
        let text = String(decoding: data, as: UTF8.self)
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : String(rawLine)
            if line.isEmpty {
                if !dataLines.isEmpty {
                    let joined = dataLines.joined(separator: "\n")
                    await onEvent(SSEEvent(event: currentEvent, json: Data(joined.utf8)))
                }
                currentEvent = "message"
                dataLines.removeAll(keepingCapacity: true)
            } else if line.hasPrefix("event:") {
                currentEvent = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("data:") {
                dataLines.append(line.dropFirst(5).trimmingCharacters(in: .whitespaces))
            }
        }
        if !dataLines.isEmpty {
            let joined = dataLines.joined(separator: "\n")
            await onEvent(SSEEvent(event: currentEvent, json: Data(joined.utf8)))
        }
        #else
        let (bytes, response) = try await session.bytes(for: req)
        guard let http = response as? HTTPURLResponse else { throw UnifiedServerError.invalidResponse }
        guard (200...299).contains(http.statusCode) else {
            throw UnifiedServerError.badStatus(http.statusCode, "")
        }

        var currentEvent = "message"
        var dataLines: [String] = []
        for try await line in bytes.lines {
            if line.isEmpty {
                if !dataLines.isEmpty {
                    let joined = dataLines.joined(separator: "\n")
                    await onEvent(SSEEvent(event: currentEvent, json: Data(joined.utf8)))
                }
                currentEvent = "message"
                dataLines.removeAll(keepingCapacity: true)
            } else if line.hasPrefix("event:") {
                currentEvent = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("data:") {
                dataLines.append(line.dropFirst(5).trimmingCharacters(in: .whitespaces))
            }
        }
        if !dataLines.isEmpty {
            let joined = dataLines.joined(separator: "\n")
            await onEvent(SSEEvent(event: currentEvent, json: Data(joined.utf8)))
        }
        #endif
    }
}
