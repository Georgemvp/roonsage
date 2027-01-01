import AudioAnalysis
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(os)
import os
#endif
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
    let cache = ResponseCache()
    let soundMap = SoundMapService()
    let host = DJHost(fetchContext: DJHost.liveContext)

    /// Where Plex is. Replaceable, so a test can never reach the real server.
    let plexClient: @Sendable () async -> PlexClient?

    public init(
        database: DatabaseManager, bridge: AnalyzerBridge = .empty, runLog: RunLogStore = .shared,
        plexClient: @escaping @Sendable () async -> PlexClient? = { await UnifiedAPIRouter.currentPlexClient() }
    ) {
        self.plexClient = plexClient
        self.database = database
        self.bridgeLock = OSAllocatedUnfairLock(initialState: bridge)
        self.runLog = runLog
    }

    public func updateBridge(_ newBridge: AnalyzerBridge) {
        bridgeLock.withLock { $0 = newBridge }
    }

    public func clearHostCache() async {
        await host.clearCache()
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

    /// Runs a delete and says "deleted" only when it was.
    static func deleted(_ extra: [String: Any] = [:], _ delete: () async throws -> Void) async -> (String, Data, String) {
        do { try await delete() } catch { return errorResponse("500 Internal Server Error", error.localizedDescription) }
        return jsonResponse(extra.merging(["deleted": true]) { _, new in new })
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

    /// Privacy-safe redactor for bug report bundles (paths, e-mail, tokens, keys, private addresses, host names).
    /// The one list of rules is `ShareRedactor`, shared with the analyzer's diagnostics.
    public static func redactForSharing(_ text: String) -> String {
        ShareRedactor.redact(text)
    }

    /// The most that `POST /api/diagnostics/redact` takes.
    static let maxRedactBodyBytes = 64 * 1024

    public static let fallbackVersion = "3.24.0"

    static var appVersion: String {
        if let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String, !v.isEmpty {
            return v
        }
        return fallbackVersion
    }

    /// Resolves the active Plex client from `RoonClient.shared` (or local prefs token on macOS).
    public static func currentPlexClient() async -> PlexClient? {
        // The unit tests run on the same Mac as the real Plex.
        #if os(macOS) || os(iOS)
        guard NSClassFromString("XCTestCase") == nil else { return nil }
        #endif
        guard LibraryMode.current.usesPlex else { return nil }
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
            let numbers = await numbers()
            var taste = await tasteModel.status(database: database)
            if taste["dayparts"] == nil { taste["dayparts"] = [String]() }
            let calState = await database.loadCalibrationState()
            let analyzer = bridge.analyzerHealth?() ?? ["status": "unavailable"]
            let llm = LLMConfigStore.load()
            let folder = RoonM3U8Exporter.effectiveDirectory
            let files = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            let plexOK = await plexConnected()
            return Self.jsonResponse([
                "status": "ok",
                "backend": "roonsage-unified-swift",
                "version": Self.appVersion,
                "library_tracks": numbers.plexTracks,
                "plex_connected": plexOK,
                "library_mode": LibraryMode.current.rawValue,
                "media_server": plexOK ? "plex" : "roon",
                "llm_configured": LLMConfigStore.isUsable(llm),
                "roon": [
                    "enabled": RoonM3U8Exporter.isEnabled, "folder": CallerStanding.mayReadPrivateSettings ? folder : "",
                    "writable": RoonM3U8Exporter.isEnabled
                        && (FileManager.default.isWritableFile(atPath: folder) || RoonM3U8Exporter.playlistDirectory.isEmpty),
                    "playlists": files.filter { $0.hasSuffix(".m3u8") && !$0.hasPrefix(".") }.count,
                ] as [String: Any],
                "sonic": ["moods": numbers.moods, "tagged_tracks": numbers.moodTagged, "syncing": false] as [String: Any],
                "audio": [
                    "available": numbers.withVector > 0, "matched": numbers.withSound, "embedded": numbers.withVector,
                    "library_tracks": numbers.plexTracks, "importing": false,
                ] as [String: Any],
                "taste": taste,
                "calibration": calState,
                "analyzer": analyzer,
                "listening": await listeningStatus(),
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
        if method == "GET", path == "/api/usage" {
            let days = min(max(query["days"].flatMap(Int.init) ?? 62, 1), 400)
            return Self.jsonResponse(LLMUsage.summary(records: runLog.read(kind: LLMUsage.logKind, limit: .max), days: days))
        }
        if method == "POST", path == "/api/ai/test" {
            let d = Self.parseJSONBody(body)
            let current = LLMConfigStore.load()
            guard let ai = Self.aiSettings(from: d, current: current) else {
                return Self.errorResponse("400 Bad Request", "Enter the API key again to test a different AI server address.")
            }
            var candidate = ai.llm ?? current
            if candidate.apiKey.isEmpty {
                candidate.apiKey = KeychainStore.load(key: "llm_apikey_\(candidate.provider.rawValue)") ?? ""
            }
            let t0 = ContinuousClock.now
            let err = await LLMClient.shared.test(config: candidate)
            let elapsed = t0.duration(to: .now)
            let ms = Int((Double(elapsed.components.seconds) * 1_000.0 + Double(elapsed.components.attoseconds) / 1e15).rounded())
            if let err {
                return Self.jsonResponse([
                    "ok": false,
                    "provider": candidate.provider.rawValue,
                    "model": candidate.effectiveModel,
                    "latency_ms": ms,
                    "detail": err,
                ], status: "502 Bad Gateway")
            }
            return Self.jsonResponse([
                "ok": true,
                "provider": candidate.provider.rawValue,
                "model": candidate.effectiveModel,
                "latency_ms": ms,
            ])
        }
        if method == "GET", path == "/api/geocode" {
            let q = (query["q"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard q.count >= 2 else { return Self.jsonResponse(["results": [Any]()]) }
            guard let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  let url = URLSafety.validateOutboundURL(
                      "https://geocoding-api.open-meteo.com/v1/search?name=\(encoded)&count=5&language=\(ServerText.dutch ? "nl" : "en")",
                      allowPrivateLAN: false
                  ) else {
                return Self.jsonResponse(["results": [Any]()])
            }
            var req = URLRequest(url: url, timeoutInterval: 6)
            req.httpMethod = "GET"
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let items = obj["results"] as? [[String: Any]] else {
                return Self.jsonResponse(["results": [Any]()])
            }
            let mapped: [[String: Any]] = items.compactMap { item in
                guard let name = item["name"] as? String,
                      let lat = item["latitude"] as? Double,
                      let lon = item["longitude"] as? Double else { return nil }
                return [
                    "name": name,
                    "admin1": Self.orNull(item["admin1"] as? String),
                    "country": Self.orNull(item["country"] as? String),
                    "lat": (lat * 10_000).rounded() / 10_000,
                    "lon": (lon * 10_000).rounded() / 10_000,
                ]
            }
            return Self.jsonResponse(["results": mapped])
        }
        if method == "GET", path == "/api/release-notes" {
            let releasesURL = "https://github.com/Georgemvp/roonsage/releases"
            if let url = bridge.webAppRootURL?.appendingPathComponent("release-notes.json"),
               let data = try? Data(contentsOf: url),
               var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                obj["version"] = Self.appVersion
                if obj["releases_url"] == nil { obj["releases_url"] = releasesURL }
                return Self.jsonResponse(obj)
            }
            return Self.jsonResponse(["version": Self.appVersion, "releases_url": releasesURL, "entries": []])
        }
        // The web page redacts its own text (alerts, client errors) here before it is shown for copying.
        if method == "POST", path == "/api/diagnostics/redact" {
            guard body.count <= Self.maxRedactBodyBytes else {
                return Self.errorResponse("413 Payload Too Large", "Text to redact is limited to 64 KB.")
            }
            guard let text = Self.parseJSONBody(body)["text"] as? String else {
                return Self.errorResponse("400 Bad Request", "Send {\"text\": \"…\"}.")
            }
            return Self.jsonResponse(["text": Self.redactForSharing(text)])
        }
        if method == "GET", path == "/api/diagnostics/bundle" {
            let numbers = await numbers()
            let llm = LLMConfigStore.load()
            let (roonState, zonesCount) = await MainActor.run {
                let c = RoonClient.shared
                let key: String
                switch c.connectionState {
                case .connected: key = "connected"
                case .awaitingAuthorization: key = "awaiting_authorization"
                case .discovering: key = "discovering"
                case .connecting: key = "connecting"
                case .failed: key = "failed"
                case .disconnected: key = "disconnected"
                }
                return (key, c.zones.count)
            }
            let analyzer = bridge.analyzerHealth?() ?? ["status": "unavailable"]
            var activeAlerts: [[String: Any]] = []
            var topErrors: [[String: Any]] = []
            if let raw = bridge.analyzerDiagnostics?(),
               let snap = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] {
                for a in (snap["activeAlerts"] as? [[String: Any]] ?? []).prefix(8) {
                    activeAlerts.append([
                        "severity": a["severity"] as? String ?? "info",
                        "title": Self.redactForSharing(a["title"] as? String ?? ""),
                        "detail": Self.redactForSharing(a["detail"] as? String ?? ""),
                    ])
                }
                for e in (snap["errorClusters"] as? [[String: Any]] ?? []).prefix(5) {
                    topErrors.append([
                        "category": e["category"] as? String ?? "",
                        "kind": e["kind"] as? String ?? "",
                        "count": e["count"] as? Int ?? 0,
                        "fingerprint": Self.redactForSharing(e["fingerprint"] as? String ?? ""),
                        "sample": Self.redactForSharing(e["sampleMessage"] as? String ?? ""),
                    ])
                }
            }
            #if os(macOS)
            let osName = "macOS"
            #elseif os(Linux)
            let osName = "Linux"
            #else
            let osName = "other"
            #endif
            #if arch(arm64)
            let archName = "arm64"
            #elseif arch(x86_64)
            let archName = "x86_64"
            #else
            let archName = "other"
            #endif
            var bundle: [String: Any] = [
                "version": Self.appVersion,
                "os": osName,
                "arch": archName,
                "library_mode": LibraryMode.current.rawValue,
                "roon_state": roonState,
                "roon_zones_count": zonesCount,
                "ai_provider": llm.provider.rawValue,
                "ai_model": llm.effectiveModel,
                "llm_configured": LLMConfigStore.isUsable(llm),
                "clap_ready": (analyzer["clap_ready"] as? Bool) ?? false,
                "library_tracks": numbers.plexTracks,
                "active_alerts": activeAlerts,
                "top_errors": topErrors,
                "issues_url": "https://github.com/Georgemvp/roonsage/issues/new?template=bug_report.yml",
            ]
            bundle.merge(DiagnosticsExtras.fields()) { existing, _ in existing }
            return Self.jsonResponse(bundle)
        }
        if path == "/api/config" {
            if method == "GET" {
                let llm = LLMConfigStore.load()
                let plexOK = await plexConnected()
                let enrich = EnrichmentConfig.load()
                let summary = await database.enrichmentSummaryCounts()
                let storage = database.enrichmentStorageInfo()
                let featureSettings = LLMConfigStore.loadFeatureSettings()
                var featuresDict: [String: [String: Any]] = [:]
                for feature in LLMFeature.allCases {
                    let s = featureSettings[feature] ?? LLMFeatureSetting()
                    featuresDict[feature.rawValue] = [
                        "enabled": s.enabled,
                        "provider": s.provider,
                        "model": s.model,
                        "base_url": s.baseURL,
                    ]
                }
                var providerKeys: [String: Bool] = [:]
                for prov in LLMConfig.Provider.allCases {
                    providerKeys[prov.rawValue] = !prov.needsAPIKey || LLMConfigStore.hasAPIKey(for: prov)
                }
                let payload: [String: Any] = [
                    "version": Self.appVersion,
                    "llm_provider": llm.provider.rawValue,
                    "llm_providers": LLMConfig.Provider.allCases.map(\.rawValue),
                    "llm_configured": LLMConfigStore.isUsable(llm),
                    "apple_intelligence_available": EditorialTranslator.isAppleIntelligenceAvailable,
                    "plex_connected": plexOK,
                    "library_mode": LibraryMode.current.rawValue,
                    "media_server": plexOK ? "plex" : "roon",
                    "llm_model": llm.effectiveModel,
                    "llm_base_url": llm.baseURL,
                    "has_api_key": !llm.apiKey.isEmpty,
                    "llm_features": featuresDict,
                    "llm_provider_keys": providerKeys,
                    "dj_host_persona": DJHost.customPersona,
                    "playlist_language": SmartMixGenerator.playlistLanguage,
                    "roon_playlist_dir": RoonM3U8Exporter.playlistDirectory,
                    // Used when the folder above is empty; made when the first playlist is saved.
                    "roon_playlist_dir_default": RoonM3U8Exporter.defaultDirectory ?? "",
                    "roon_playlist_dir_in_use": RoonM3U8Exporter.effectiveDirectory,
                    "roon_playlist_dir_is_default": RoonM3U8Exporter.playlistDirectory.isEmpty && RoonM3U8Exporter.defaultDirectory != nil,
                    "weather_enabled": WeatherService.isEnabled,
                    "weather_lat": WeatherService.latitude,
                    "weather_lon": WeatherService.longitude,
                    "listenbrainz_user": UserDefaults.standard.string(forKey: "listenbrainz_user") ?? "",
                    "enrichment_mode": enrich.mode.rawValue,
                    "enrichment_scope": enrich.scope.rawValue,
                    "enrichment_ttl_days": enrich.ttlDays,
                    "enrichment_wikipedia": enrich.wikipediaEnabled,
                    "enrichment_musicbrainz": enrich.musicBrainzEnabled,
                    "enrichment_discogs": enrich.discogsEnabled,
                    "enrichment_lastfm": enrich.lastfmEnabled,
                    "enrichment_deezer": enrich.deezerEnabled,
                    "enrichment_audiodb": enrich.audioDBEnabled,
                    "enrichment_genius": enrich.geniusEnabled,
                    "has_discogs_token": EnrichmentConfig.hasDiscogsToken,
                    "has_lastfm_api_key": EnrichmentConfig.hasLastfmApiKey,
                    "has_audiodb_key": EnrichmentConfig.hasAudioDBKey,
                    "has_genius_token": EnrichmentConfig.hasGeniusToken,
                    "enrichment_artists_count": summary.artists,
                    "enrichment_albums_count": summary.albums,
                    "enrichment_songs_count": summary.songs,
                    "enrichment_data_bytes": summary.dataBytes,
                    "enrichment_storage_path": storage.configuredPath,
                    "enrichment_resolved_path": storage.resolvedPath,
                    "enrichment_db_bytes": storage.bytes,
                    "holiday_filter_enabled": HolidayFilter.isEnabled,
                    "holiday_start_mmdd": HolidayFilter.startMMDD,
                    "holiday_end_mmdd": HolidayFilter.endMMDD,
                    "soulsync_url": UserDefaults.standard.string(forKey: "soulsync_url") ?? "",
                    "has_soulsync_key": !(KeychainStore.load(key: "soulsync_api_key") ?? "").isEmpty,
                    "concerts_city": UserDefaults.standard.string(forKey: "concerts_city") ?? "",
                    "news_feeds_enabled": UserDefaults.standard.bool(forKey: "news_feeds_enabled"),
                ]
                return Self.jsonResponse(CallerStanding.mayReadPrivateSettings ? payload : CallerStanding.redactingConfig(payload))
            }
            if method == "POST" {
                let d = Self.parseJSONBody(body)
                // Checked before anything is written, so a refused request changes nothing.
                guard let ai = Self.aiSettings(from: d) else {
                    return Self.errorResponse("400 Bad Request", "Enter the API key again to use another AI server address.")
                }
                let soulSync = SoulSyncKeyBinding.check(d)
                guard soulSync.allowed else {
                    return Self.errorResponse("400 Bad Request", "Enter the SoulSync API key again to use another address.")
                }
                // Everything that can be refused is checked before anything is written, so that a refused request
                // changes nothing (the page shows one clear error, not a half-saved form).
                var safeRoonDir: String?
                if let dir = d["roon_playlist_dir"] as? String {
                    guard let safe = URLSafety.validateUserDirectoryPath(dir) else {
                        return Self.errorResponse("400 Bad Request", ServerText.say("Ongeldig pad voor de afspeellijstmap.", "Invalid playlist folder path."))
                    }
                    safeRoonDir = safe
                }
                var safeSoulSyncURL: String?
                if let ssURL = d["soulsync_url"] as? String {
                    let trimmedURL = ssURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedURL.isEmpty, URLSafety.validateOutboundURL(trimmedURL, allowPrivateLAN: true) == nil {
                        return Self.errorResponse("400 Bad Request", ServerText.say("Ongeldig SoulSync-adres.", "Invalid SoulSync URL."))
                    }
                    safeSoulSyncURL = trimmedURL
                }
                var enrich = EnrichmentConfig.load()
                var enrichChanged = false
                if let rawStorage = d["enrichment_storage_path"] as? String {
                    guard let trimmed = URLSafety.validateUserDirectoryPath(rawStorage) else {
                        return Self.errorResponse("400 Bad Request", ServerText.say("Ongeldig pad voor de verrijkingsopslag.", "Invalid enrichment storage path."))
                    }
                    if trimmed != enrich.storagePath {
                        do {
                            _ = try await EnrichmentStore.shared.validateAndPrepare(rawPath: trimmed)
                        } catch {
                            return Self.errorResponse("400 Bad Request", "Cannot use enrichment storage path: \(error.localizedDescription)")
                        }
                        // Switching without the data would look like everything collected so far is gone.
                        do {
                            _ = try await EnrichmentStore.shared.migrate(from: enrich.storagePath, to: trimmed, libraryDB: database)
                        } catch {
                            return Self.errorResponse("500 Internal Server Error", "The enrichment data could not be copied, so the old location stays in use: \(error.localizedDescription)")
                        }
                        enrich.storagePath = trimmed
                        enrichChanged = true
                    }
                }
                // A secret that cannot be stored (full disk, read-only folder) is said out loud at the end, not "ok".
                var secretNotStored = false
                func saveSecret(_ key: String, _ raw: Any?) -> Bool {
                    guard let raw = raw as? String else { return false }
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return false }
                    if !KeychainStore.save(key: key, value: trimmed) { secretNotStored = true }
                    return true
                }
                if let persona = d["dj_host_persona"] as? String {
                    DJHost.customPersona = persona
                    await host.clearCache()
                }
                if let lang = d["playlist_language"] as? String, !lang.isEmpty { SmartMixGenerator.playlistLanguage = lang }
                if let modeRaw = d["library_mode"] as? String, let mode = LibraryMode(rawValue: modeRaw) {
                    LibraryMode.current = mode
                    await MainActor.run { RoonClient.shared.plexSyncEnabled = mode.usesPlex }
                    await cache.forget("plex")
                    await cache.forget("numbers")
                }
                if let safeDir = safeRoonDir { RoonM3U8Exporter.playlistDirectory = safeDir }
                if let we = d["weather_enabled"] as? Bool { UserDefaults.standard.set(we, forKey: "weather_enabled") }
                if let lat = d["weather_lat"] as? Double { UserDefaults.standard.set(lat, forKey: "weather_lat") }
                if let lon = d["weather_lon"] as? Double { UserDefaults.standard.set(lon, forKey: "weather_lon") }
                if let lb = d["listenbrainz_user"] as? String { UserDefaults.standard.set(lb, forKey: "listenbrainz_user") }
                if let hf = d["holiday_filter_enabled"] as? Bool { HolidayFilter.isEnabled = hf }
                if let hs = d["holiday_start_mmdd"] as? String { HolidayFilter.startMMDD = hs }
                if let he = d["holiday_end_mmdd"] as? String { HolidayFilter.endMMDD = he }
                if let trimmedURL = safeSoulSyncURL { UserDefaults.standard.set(trimmedURL, forKey: "soulsync_url") }
                if let origin = soulSync.origin { SoulSyncKeyBinding.origin = origin }
                _ = saveSecret("soulsync_api_key", d["soulsync_api_key"])
                if let city = d["concerts_city"] as? String {
                    UserDefaults.standard.set(city.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "concerts_city")
                }
                if let newsOn = d["news_feeds_enabled"] as? Bool {
                    UserDefaults.standard.set(newsOn, forKey: "news_feeds_enabled")
                    await cache.forget("music_news_v1")
                }

                if let mStr = d["enrichment_mode"] as? String, let m = EnrichmentConfig.Mode(rawValue: mStr) {
                    enrich.mode = m; enrichChanged = true
                }
                if let sStr = d["enrichment_scope"] as? String, let s = EnrichmentConfig.Scope(rawValue: sStr) {
                    enrich.scope = s; enrichChanged = true
                }
                if let ttl = d["enrichment_ttl_days"] as? Int, ttl >= 0 {
                    enrich.ttlDays = ttl; enrichChanged = true
                }
                if let w = d["enrichment_wikipedia"] as? Bool { enrich.wikipediaEnabled = w; enrichChanged = true }
                if let mb = d["enrichment_musicbrainz"] as? Bool { enrich.musicBrainzEnabled = mb; enrichChanged = true }
                if let dc = d["enrichment_discogs"] as? Bool { enrich.discogsEnabled = dc; enrichChanged = true }
                if let lf = d["enrichment_lastfm"] as? Bool { enrich.lastfmEnabled = lf; enrichChanged = true }
                if let dz = d["enrichment_deezer"] as? Bool { enrich.deezerEnabled = dz; enrichChanged = true }
                if let adb = d["enrichment_audiodb"] as? Bool { enrich.audioDBEnabled = adb; enrichChanged = true }
                if let gn = d["enrichment_genius"] as? Bool { enrich.geniusEnabled = gn; enrichChanged = true }
                if saveSecret("discogs_token", d["discogs_token"]) { enrichChanged = true }
                if saveSecret("lastfm_api_key", d["lastfm_api_key"]) { enrichChanged = true }
                if saveSecret("audiodb_api_key", d["audiodb_api_key"]) { enrichChanged = true }
                if saveSecret("genius_token", d["genius_token"]) { enrichChanged = true }
                if enrichChanged {
                    EnrichmentConfig.save(enrich)
                    await host.clearCache()
                    if enrich.mode == .background {
                        _ = await TaskScheduler.shared.runNow("library-enrichment")
                    }
                }

                if let llm = ai.llm { LLMConfigStore.save(llm) }
                for (provider, key) in ai.keys where !LLMConfigStore.saveAPIKey(key, for: provider) { secretNotStored = true }
                if let origins = ai.origins { LLMKeyBinding.origins = origins }
                if let features = ai.features {
                    LLMConfigStore.saveFeatureSettings(features)
                    await host.clearCache()
                }
                if secretNotStored {
                    return Self.errorResponse("500 Internal Server Error", ServerText.say(
                        "De sleutel kon niet worden opgeslagen: de map met instellingen is niet beschrijfbaar of de schijf is vol. De andere instellingen zijn wel opgeslagen.",
                        "The key could not be saved: the settings folder is not writable or the disk is full. The other settings were saved."))
                }
                return Self.jsonResponse(["ok": true])
            }
        }

        // Delegate to modular route groups
        if let res = await handleMixRoutes(method: method, path: path, query: query, body: body) { return res }
        if let res = await handleScheduleRoutes(method: method, path: path, query: query, body: body) { return res }
        if let res = await handleTasteInsightsRoutes(method: method, path: path, query: query, body: body) { return res }
        if let res = await handleRoonAndLibraryRoutes(method: method, path: path, query: query, body: body) { return res }
        if let res = await handleAnalyzerRoutes(method: method, path: path, query: query, body: body) { return res }
        if let res = await handleListeningRoomRoutes(method: method, path: path, query: query, body: body) { return res }
        if let res = await handleEnrichmentRoutes(method: method, path: path, query: query, body: body) { return res }
        if let res = await handleSoulSyncFeatureRoutes(method: method, path: path, query: query, body: body) { return res }
        if let res = await handleSonicAndDJRoutes(method: method, path: path, query: query, body: body) { return res }

        return Self.errorResponse("404 Not Found", "Unknown API route: \(method) \(path)")
    }

    struct AISettings {
        /// Changed connection; `apiKey` is empty unless this request brought a new one.
        var llm: LLMConfig?
        var keys: [LLMConfig.Provider: String] = [:]
        var features: [LLMFeature: LLMFeatureSetting]?
        var origins: Set<String>?
    }

    /// The AI part of `POST /api/config`; nil when it would send the stored custom key to a new address.
    static func aiSettings(
        from d: [String: Any], current: LLMConfig = LLMConfigStore.load(),
        currentFeatures: [LLMFeature: LLMFeatureSetting] = LLMConfigStore.loadFeatureSettings(),
        known: Set<String>? = LLMKeyBinding.origins,
        hasCustomKey: Bool = LLMConfigStore.hasAPIKey(for: .custom)
    ) -> AISettings? {
        func provider(_ name: String) -> LLMConfig.Provider? {
            LLMConfig.Provider.allCases.first { $0.rawValue.lowercased() == name.lowercased() }
        }
        var out = AISettings()
        var llm = current
        llm.apiKey = ""
        var changed = false
        if let name = d["llm_provider"] as? String, let p = provider(name) { llm.provider = p; changed = true }
        if let m = d["llm_model"] as? String { llm.model = m; changed = true }
        if let b = d["llm_base_url"] as? String {
            let trimmedB = b.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedB.isEmpty, URLSafety.validateOutboundURL(trimmedB, allowPrivateLAN: true) == nil {
                return nil
            }
            llm.baseURL = trimmedB; changed = true
        }
        if let k = d["llm_api_key"] as? String, !k.isEmpty { llm.apiKey = k; changed = true }
        if changed { out.llm = llm }
        for (name, key) in d["llm_provider_api_keys"] as? [String: String] ?? [:] {
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if let p = provider(name), !trimmed.isEmpty { out.keys[p] = trimmed }
        }
        var features = currentFeatures
        if let raw = d["llm_features"] as? [String: [String: Any]] {
            for (key, obj) in raw {
                guard let feature = LLMFeature(rawValue: key) else { continue }
                var setting = features[feature] ?? LLMFeatureSetting()
                if let en = obj["enabled"] as? Bool { setting.enabled = en }
                if let prov = obj["provider"] as? String { setting.provider = prov.trimmingCharacters(in: .whitespacesAndNewlines) }
                if let mdl = obj["model"] as? String { setting.model = mdl.trimmingCharacters(in: .whitespacesAndNewlines) }
                if let url = obj["base_url"] as? String { setting.baseURL = url.trimmingCharacters(in: .whitespacesAndNewlines) }
                features[feature] = setting
            }
            out.features = features
        }

        let after = LLMKeyBinding.destinations(base: llm, features: features)
        let bringsKey = out.keys[.custom] != nil || (llm.provider == .custom && !llm.apiKey.isEmpty)
        if bringsKey {
            out.origins = after
        } else if hasCustomKey {
            let allowed = known ?? LLMKeyBinding.destinations(base: current, features: currentFeatures)
            guard after.isSubset(of: allowed) else { return nil }
            out.origins = allowed
        }
        return out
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
            let key = MixProgress.validKey(Self.parseJSONBody(body)["run_key"])
            if let key { MixProgress.shared.start(key) }
            let emit: @Sendable (String, [String: Any]) -> Void = { event, payload in
                if let key { MixProgress.shared.record(key, event: event, payload: payload) }
                sendChunk(Self.formatSSE(event: event, data: payload))
            }
            if let usual = MixProgress.usualSeconds(runLog.read(kind: "runs", limit: 20)) {
                emit("estimate", ["low_s": usual.low, "high_s": usual.high])
            }
            do {
                _ = try await SmartMixGenerator.generate(
                    request: req,
                    database: database,
                    tasteModel: tasteModel,
                    discoveryEngine: discoveryEngine,
                    runLog: runLog,
                    textEmbed: bridge.textEmbed,
                    emit: emit
                )
            } catch {
                emit("error", ["message": error.localizedDescription])
            }
            return true
        }

        if path == "/api/journey/stream" {
            let d = Self.parseJSONBody(body)
            let startKey = TrackKey.internalID((d["start_key"] as? String) ?? "")
            let endKey = TrackKey.internalID((d["end_key"] as? String) ?? "")
            let count = (d["track_count"] as? Int) ?? 25
            guard !startKey.isEmpty, !endKey.isEmpty else {
                sendChunk(Self.formatSSE(event: "error", data: ["message": "start_key and end_key are required"]))
                return true
            }
            sendChunk(Self.formatSSE(event: "progress", data: ["step": "fetching", "message": ServerText.say("Bibliotheek laden…", "Loading your library…")]))
            let all = await database.unifiedTrackRows()
            let ends = all.filter { $0.id == startKey || $0.id == endKey }
            let pool = MixSelection.playable(all).filter { $0.id != startKey && $0.id != endKey } + ends
            guard let matrix = await database.embeddingsMatrix() else {
                sendChunk(Self.formatSSE(event: "error", data: ["message": ServerText.say("Er zijn nog geen geanalyseerde nummers.", "There are no analysed tracks yet.")]))
                return true
            }
            let (bonuses, _) = await tasteModel.bonuses(database: database)
            let banned = await database.bannedTrackIDs(for: nil).subtracting([startKey, endKey])
            do {
                let pathTracks = try JourneyEngine.findPath(
                    startID: startKey, endID: endKey, count: max(3, min(80, count)),
                    pool: pool, matrix: matrix, tasteBonus: bonuses, banned: banned
                )
                let isDutch = ServerText.dutch
                let reasons = JourneyEngine.stepReasons(tracks: pathTracks, dutch: isDutch)
                let from = pathTracks.first?.title ?? "", to = pathTracks.last?.title ?? ""
                let title = isDutch ? "Van \(from) naar \(to)" : "From \(from) to \(to)"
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
                    "track_count": dtos.count, "playlist_title": title, "result_id": NSNull(),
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
