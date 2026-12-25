import Foundation
import os

/// Central router for the unified `/api/*` HTTP + SSE contract (MediaSage + MacStatus + Sonic/DJ + Analyzer).
public final class UnifiedAPIRouter: Sendable {

    public let database: DatabaseManager
    private let bridgeLock: OSAllocatedUnfairLock<AnalyzerBridge>
    public var bridge: AnalyzerBridge { bridgeLock.withLock { $0 } }
    public let tasteModel = TasteModelV2()
    public let discoveryEngine = DiscoveryCornerEngine()
    public let mixScheduler = MixScheduler()
    public let lbRecs = ListenBrainzRecs()
    public let runLog: RunLogStore

    public init(database: DatabaseManager, bridge: AnalyzerBridge = .empty, runLog: RunLogStore = .shared) {
        self.database = database
        self.bridgeLock = OSAllocatedUnfairLock(initialState: bridge)
        self.runLog = runLog
    }

    public func updateBridge(_ newBridge: AnalyzerBridge) {
        bridgeLock.withLock { $0 = newBridge }
    }

    public static func jsonResponse(_ obj: Any, status: String = "200 OK") -> (String, Data, String) {
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [])) ?? Data("{}".utf8)
        return (status, data, "application/json")
    }

    public static func encodableResponse<T: Encodable>(_ value: T, status: String = "200 OK") -> (String, Data, String) {
        let data = (try? JSONEncoder().encode(value)) ?? Data("{}".utf8)
        return (status, data, "application/json")
    }

    public static func errorResponse(_ status: String, _ message: String) -> (String, Data, String) {
        jsonResponse(["detail": message, "error": message], status: status)
    }

    public static func queryParams(from target: String) -> [String: String] {
        guard let q = target.split(separator: "?", maxSplits: 1).dropFirst().first else { return [:] }
        var out: [String: String] = [:]
        for pair in q.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            guard let k = kv.first.map(String.init) else { continue }
            let rawV = kv.count == 2 ? String(kv[1]) : ""
            out[k] = rawV.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? rawV
        }
        return out
    }

    public static func parseJSONBody(_ body: Data) -> [String: Any] {
        guard !body.isEmpty,
              let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return [:] }
        return obj
    }

    /// Resolves the active Plex client from `RoonClient.shared` (or local prefs token on macOS).
    public static func currentPlexClient() async -> PlexClient? {
        let baseStr = await MainActor.run { RoonClient.shared.plexBaseURL }
        guard let url = URL(string: baseStr),
              let token = PlexClient.availableToken(), !token.isEmpty else { return nil }
        return PlexClient(baseURL: url, token: token)
    }

    /// Handles non-SSE `/api/*` requests. Returns `nil` when path doesn't start with `/api/`.
    public func handle(method: String, path: String, target: String, body: Data) async -> (String, Data, String)? {
        guard path.hasPrefix("/api/") || path == "/api" else { return nil }
        let query = Self.queryParams(from: target)

        // Health, livez, config, models
        if method == "GET", path == "/api/livez" {
            return Self.jsonResponse(["status": "ok"])
        }
        if method == "GET", path == "/api/health" {
            let trackCount = (try? await database.trackCount()) ?? 0
            let taste = await tasteModel.status(database: database)
            let lbState = await database.listenBrainzRecState()
            let calState = await database.loadCalibrationState()
            let analyzer = bridge.analyzerHealth?() ?? ["status": "unavailable"]
            let roonSummary = await database.roonPlaySummary(days: 7)
            return Self.jsonResponse([
                "status": "ok",
                "backend": "roonsage-unified-swift",
                "library_tracks": trackCount,
                "taste": taste,
                "calibration": calState,
                "analyzer": analyzer,
                "listening": [
                    "recommendations": lbState,
                    "roon_plays_7d": roonSummary.byOutcome,
                    "roon_plays_total": roonSummary.total,
                ] as [String: Any],
            ])
        }
        if method == "GET", path == "/api/models" {
            return Self.jsonResponse(["providers": ModelCatalog.groupedByProvider().mapValues { list in
                list.map { e in
                    [
                        "id": e.model, "label": e.label, "context": e.context,
                        "input_cost": e.inputCostPerMillion, "output_cost": e.outputCostPerMillion,
                        "legacy": e.legacy,
                    ] as [String: Any]
                }
            }])
        }
        if path == "/api/config" {
            if method == "GET" {
                let llm = LLMConfigStore.load()
                return Self.jsonResponse([
                    "llm_provider": llm.provider.rawValue,
                    "llm_model": llm.effectiveModel,
                    "llm_base_url": llm.baseURL,
                    "has_api_key": !llm.apiKey.isEmpty,
                    "playlist_language": SmartMixGenerator.playlistLanguage,
                    "roon_playlist_dir": RoonM3U8Exporter.playlistDirectory,
                    "weather_enabled": WeatherService.isEnabled,
                    "weather_lat": WeatherService.latitude,
                    "weather_lon": WeatherService.longitude,
                    "listenbrainz_user": UserDefaults.standard.string(forKey: "listenbrainz_user") ?? "",
                ])
            }
            if method == "POST" {
                let d = Self.parseJSONBody(body)
                if let lang = d["playlist_language"] as? String { SmartMixGenerator.playlistLanguage = lang }
                if let dir = d["roon_playlist_dir"] as? String { RoonM3U8Exporter.playlistDirectory = dir }
                if let we = d["weather_enabled"] as? Bool { UserDefaults.standard.set(we, forKey: "weather_enabled") }
                if let lat = d["weather_lat"] as? Double { UserDefaults.standard.set(lat, forKey: "weather_lat") }
                if let lon = d["weather_lon"] as? Double { UserDefaults.standard.set(lon, forKey: "weather_lon") }
                if let lb = d["listenbrainz_user"] as? String { UserDefaults.standard.set(lb, forKey: "listenbrainz_user") }
                var llm = LLMConfigStore.load()
                var llmChanged = false
                if let pStr = d["llm_provider"] as? String, let prov = LLMConfig.Provider(rawValue: pStr) {
                    llm.provider = prov; llmChanged = true
                }
                if let m = d["llm_model"] as? String { llm.model = m; llmChanged = true }
                if let b = d["llm_base_url"] as? String { llm.baseURL = b; llmChanged = true }
                if let k = d["llm_api_key"] as? String, !k.isEmpty { llm.apiKey = k; llmChanged = true }
                if llmChanged { LLMConfigStore.save(llm) }
                return Self.jsonResponse(["ok": true])
            }
        }

        // Delegate to modular route groups
        if let res = await handleMixRoutes(method: method, path: path, query: query, body: body) { return res }
        if let res = await handleScheduleRoutes(method: method, path: path, query: query, body: body) { return res }
        if let res = await handleTasteInsightsRoutes(method: method, path: path, query: query, body: body) { return res }
        if let res = await handleRoonAndLibraryRoutes(method: method, path: path, query: query, body: body) { return res }
        if let res = await handleSonicAndDJRoutes(method: method, path: path, query: query, body: body) { return res }

        return Self.errorResponse("404 Not Found", "Unknown API route: \(method) \(path)")
    }

    /// Formats one Server-Sent Event frame.
    public static func formatSSE(event: String, data: [String: Any]) -> Data {
        let json = (try? JSONSerialization.data(withJSONObject: data, options: []))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return Data("event: \(event)\ndata: \(json)\n\n".utf8)
    }

    /// Runs SSE-streaming POST endpoints (`/api/generate/stream`, `/api/journey/stream`).
    public func streamPOST(
        path: String,
        body: Data,
        sendChunk: @escaping @Sendable (Data) -> Void
    ) async -> Bool {
        if path == "/api/generate/stream" {
            let req = (try? JSONDecoder().decode(SmartMixGenerator.GenerateRequest.self, from: body))
                ?? SmartMixGenerator.GenerateRequest(prompt: Self.parseJSONBody(body)["prompt"] as? String)
            do {
                _ = try await SmartMixGenerator.generate(
                    request: req,
                    database: database,
                    tasteModel: tasteModel,
                    discoveryEngine: discoveryEngine,
                    runLog: runLog
                ) { event, payload in
                    sendChunk(Self.formatSSE(event: event, data: payload))
                }
            } catch {
                sendChunk(Self.formatSSE(event: "error", data: ["message": error.localizedDescription]))
            }
            return true
        }

        if path == "/api/journey/stream" {
            let d = Self.parseJSONBody(body)
            let startKey = (d["start_key"] as? String) ?? ""
            let endKey = (d["end_key"] as? String) ?? ""
            let count = (d["track_count"] as? Int) ?? 25
            guard !startKey.isEmpty, !endKey.isEmpty else {
                sendChunk(Self.formatSSE(event: "error", data: ["message": "start_key and end_key are required"]))
                return true
            }
            sendChunk(Self.formatSSE(event: "progress", data: ["step": "fetching", "message": "Bibliotheek en klankvectoren laden..."]))
            let pool = await database.unifiedTrackRows()
            guard let matrix = await database.embeddingsMatrix() else {
                sendChunk(Self.formatSSE(event: "error", data: ["message": "Geen klankvectoren beschikbaar."]))
                return true
            }
            let (bonuses, _) = await tasteModel.bonuses(database: database)
            let banned = await database.bannedTrackIDs().subtracting([startKey, endKey])
            do {
                let pathTracks = try JourneyEngine.findPath(
                    startID: startKey, endID: endKey, count: max(3, min(80, count)),
                    pool: pool, matrix: matrix, tasteBonus: bonuses, banned: banned
                )
                let isDutch = SmartMixGenerator.playlistLanguage.lowercased() == "dutch"
                let reasons = JourneyEngine.stepReasons(tracks: pathTracks, dutch: isDutch)
                let title = "Van \(pathTracks.first?.title ?? "") naar \(pathTracks.last?.title ?? "")"
                let narrative = isDutch
                    ? "Een muzikale reis door de klankruimte in \(pathTracks.count) stappen."
                    : "A musical journey through sound space in \(pathTracks.count) steps."
                sendChunk(Self.formatSSE(event: "narrative", data: [
                    "playlist_title": title, "narrative": narrative, "track_reasons": reasons,
                ]))
                let dtos = pathTracks.map { t in
                    SmartMixGenerator.GeneratedTrackDTO(
                        ratingKey: t.id, title: t.title, artist: t.artist, album: t.album,
                        year: t.year, durationMs: t.duration.map { Int($0 * 1000) },
                        imageKey: t.imageKey, bpm: t.bpm, camelot: t.camelot,
                        energy: t.energy, reason: reasons[t.id], group: nil, taste: nil
                    )
                }
                var idx = 0
                while idx < dtos.count {
                    let chunk = Array(dtos[idx..<min(idx + 5, dtos.count)])
                    if let data = try? JSONEncoder().encode(chunk),
                       let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                        sendChunk(Self.formatSSE(event: "tracks", data: ["batch": arr, "index": idx]))
                    }
                    idx += 5
                }
                sendChunk(Self.formatSSE(event: "complete", data: [
                    "track_count": dtos.count, "playlist_title": title,
                    "narrative": narrative, "track_reasons": reasons,
                ]))
            } catch {
                sendChunk(Self.formatSSE(event: "error", data: ["message": error.localizedDescription]))
            }
            return true
        }
        return false
    }
}
