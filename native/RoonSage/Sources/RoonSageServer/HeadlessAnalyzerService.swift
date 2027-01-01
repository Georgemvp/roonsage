import AnalyzerCore
import AudioAnalysis
import CLAPEngine
import Foundation
#if canImport(os)
import os
#endif
import RoonSageCore
import RoonSageWebApp

/// Headless cross-platform analyzer + unified web/API server service (`roonsage-server`).
/// Mirrors `AnalyzerModel`'s background pipeline and `AnalyzerBridge` without AppKit/SwiftUI.
actor HeadlessAnalyzerService {
    private let store: FeatureStore
    private let analyzerPort: UInt16
    private let sharePort: UInt16

    private var musicPath: String
    private var watchMusicFolder: Bool
    private var autoStart: Bool
    private var autoLoudness = true
    private var autoIdentity = true
    private var autoLyrics = true
    private var autoEnrich = true
    private var autoDeezerGenre = true
    private var autoPopularity = true
    private var walkerConcurrency: Int
    private var excerptSeconds: Double
    private var analysisSampleRate: Double
    private var bpmMin: Double
    private var bpmMax: Double
    private var bpmPrior: Double

    private var clap: CLAPModel?
    private var httpServer: HTTPServer?
    private var folderWatcher: FolderWatcher?
    private var stats = FeatureStore.AnalyzerStats()
    private var isPausedAll = false
    private var isAnalyzing = false
    private var isLoudnessBackfilling = false
    private var isKeyBackfilling = false
    private var isIdentityBackfilling = false
    private var isLyricsBackfilling = false
    private var isBackfilling = false
    private var isTagging = false
    private var isEnriching = false
    private var isDeezerGenreEnriching = false
    private var isPopularityEnriching = false
    private var statusText = "Ready"
    private var maintenanceStatus: String?
    private var lastAnalyze: AnalyzeProgress?
    private var diskTask: Task<Void, Never>?
    private var networkTask: Task<Void, Never>?
    private var upkeepTask: Task<Void, Never>?
    private var walker: LibraryWalker?
    private var loudnessBackfill: LoudnessBackfill?
    private var keyBackfill: KeyBackfill?
    private var identityBackfill: IdentityBackfill?
    private var lyricsBackfill: LyricsBackfill?
    private var attributeWalker: LibraryWalker?
    private var tagger: ClapTagger?
    private var enricher: GenreEnricher?
    private var deezerEnricher: DeezerGenreEnricher?
    private var popularityEnricher: PopularityEnricher?
    private var isServing = false

    private let clapBox = HeadlessCLAPBox()
    private let snapshotBox = OSAllocatedUnfairLock<Snapshot>(initialState: Snapshot())

    private struct Snapshot: Sendable {
        var available = true
        var total = 0
        var embedded = 0
        var clapV3 = 0
        var tagged = 0
        var clapTagged = 0
        var loudness = 0
        var currentKey = 0
        var missingAttributes = 0
        var hardIdentity = 0
        var isrc = 0
        var lyricsFound = 0
        var lyricsChecked = 0
        var mbGenres = 0
        var deezerGenres = 0
        var popularity = 0
        var unreadableCount = 0
        var dbSizeBytes: Int64 = 0
        var musicPath = ""
        var isWatching = false
        var isServing = false
        var isPaused = false
        var isAnyActive = false
        var activeStages: [String] = []
        var status = "Ready"
        var maintenanceStatus: String?
        var clapReady = false
        var clapVersion: String?
        var clapCanEmbedText = false
        var autoLoudness = true
        var autoIdentity = true
        var autoLyrics = true
        var autoEnrich = true
        var autoDeezerGenre = true
        var autoPopularity = true
        var watchMusicFolder = true
        var autoStart = true
        var walkerConcurrency = 2
        var excerptSeconds = 0.0
        var analysisSampleRate = 22050.0
        var bpmMin = 60.0
        var bpmMax = 200.0
        var bpmPrior = 120.0
        var isAnalyzing = false
        var isLoudnessBackfilling = false
        var isKeyBackfilling = false
        var isIdentityBackfilling = false
        var isLyricsBackfilling = false
        var isBackfilling = false
        var isTagging = false
        var isEnriching = false
        var isDeezerGenreEnriching = false
        var isPopularityEnriching = false
        var walkDone = 0
        var walkTotal = 0
        var walkRate = 0.0
        var walkEta = 0.0
        var walkFailed = 0
    }

    init(store: FeatureStore, musicPath: String, analyzerPort: UInt16, sharePort: UInt16, autoStart: Bool) {
        self.store = store
        self.analyzerPort = analyzerPort
        self.sharePort = sharePort
        let d = UserDefaults.standard
        self.musicPath = musicPath.isEmpty ? (d.string(forKey: "music_path") ?? "") : musicPath
        self.watchMusicFolder = d.object(forKey: "watch_music_folder") as? Bool ?? true
        self.autoStart = autoStart
        self.walkerConcurrency = d.object(forKey: "walker_concurrency") as? Int ?? max(1, min(4, ProcessInfo.processInfo.activeProcessorCount))
        self.excerptSeconds = d.object(forKey: "excerpt_seconds") as? Double ?? 0
        self.analysisSampleRate = d.object(forKey: "analysis_sample_rate") as? Double ?? 22050
        self.bpmMin = d.object(forKey: "bpm_min") as? Double ?? 60
        self.bpmMax = d.object(forKey: "bpm_max") as? Double ?? 200
        self.bpmPrior = d.object(forKey: "bpm_prior") as? Double ?? 120
    }

    func start() async {
        refreshStats()
        let loaded = await Task.detached(priority: .utility) { CLAPModel.load() }.value
        self.clap = loaded
        self.clapBox.set(loaded)
        if let loaded {
            Log.info("CLAP model loaded: \(loaded.modelVersion) (text=\(loaded.canEmbedText))", category: .audio)
        } else {
            Log.info("CLAP model not present — running in scalar-only + AI Curator mode", category: .audio)
        }

        let srv = HTTPServer(
            port: analyzerPort,
            store: store,
            clap: loaded,
            token: LibraryShareServer.currentToken(),
            isApprovedToken: { LibraryShareServer.isApprovedDevice($0) },
            isTrustedPeer: { TrustedNetwork.isTrusted($0) }
        )
        do {
            try srv.start()
            self.httpServer = srv
            self.isServing = true
            Log.info("Analyzer Feature API listening on 0.0.0.0:\(analyzerPort)", category: .network)
        } catch {
            Log.error("Failed to start Analyzer Feature API on :\(analyzerPort): \(error)", category: .network)
        }

        configureWatcher()
        publishSnapshot()

        let storeRef = self.store
        let clapBoxRef = self.clapBox
        let snapBoxRef = self.snapshotBox
        let fPort = Int(self.analyzerPort)
        let sPort = Int(self.sharePort)

        let bridge = AnalyzerBridge(
            textEmbed: { q in clapBoxRef.get().flatMap { try? $0.textEmbedding(q) } },
            audioEmbed: { data, ext in
                guard let model = clapBoxRef.get(), !data.isEmpty else { return nil }
                let safeExt = ext.filter { $0.isLetter || $0.isNumber }.lowercased()
                let tmp = FileManager.default.temporaryDirectory
                    .appendingPathComponent("roonsage-listen-\(UUID().uuidString).\(safeExt.isEmpty ? "m4a" : safeExt)")
                defer { try? FileManager.default.removeItem(at: tmp) }
                guard (try? data.write(to: tmp, options: .atomic)) != nil else { return nil }
                return try? model.embed(url: tmp)
            },
            audioFilePath: { mk in storeRef.filePath(forMatchKey: mk) },
            artworkData: { mk, sz in
                ArtworkProvider.artwork(matchKey: mk, maxPixel: sz, store: storeRef).map { ($0.data, $0.contentType) }
            },
            transcodeAudio: { src, format, kbps in
                guard let codec = AudioTranscoder.Codec(rawValue: format),
                      case let kbps = AudioTranscoder.clampedKbps(kbps, codec: codec),
                      AudioTranscoder.shouldTranscode(sourcePath: src, requestedKbps: kbps),
                      let result = await AudioTranscoder.shared.transcoded(sourcePath: src, kbps: kbps, codec: codec) else {
                    return nil
                }
                return (url: result.url, contentType: result.codec.contentType)
            },
            analyzerHealth: {
                let st = storeRef.stats(maxAge: 30)
                return [
                    "status": "ok",
                    "total": st.total,
                    "embedded": st.embedded,
                    "clap_ready": clapBoxRef.get() != nil,
                    "clap_downloadable": false,   // on Linux the model is exported once by hand, see docs/DOCKER.md
                    "tagged": st.tagged,
                    "loudness": st.loudness,
                ]
            },
            analyzerProgress: {
                let kp = storeRef.keyProgressCounts()
                let snap = snapBoxRef.withLock { $0 }
                let pct = kp.total > 0 ? ((Double(kp.done) / Double(kp.total)) * 1000).rounded() / 10 : 0.0
                return [
                    "available": true,
                    "total": kp.total,
                    "current_key": kp.done,
                    "open": kp.open,
                    "not_found": kp.notFound,
                    "done": kp.open == 0,
                    "pct": pct,
                    "per_hour": kp.perHour,
                    "last_at": kp.lastAt as Any? ?? NSNull(),
                    "key_model": KeyAnalyzer.model,
                    "is_paused": snap.isPaused,
                    "active_stages": snap.activeStages,
                ]
            },
            analyzerUnreadable: {
                storeRef.unreadableFiles(limit: 1000).map { f in
                    ["path": f.path, "last_error": f.lastError as Any? ?? NSNull(), "attempts": f.attempts, "last_at": f.lastAt] as [String: Any]
                }
            },
            setAnalyzerPaused: { [weak self] pause in
                guard let self else { return false }
                if pause { await self.pauseAll() } else { await self.resumeAll() }
                return await self.isPausedAll
            },
            analyzerDiagnostics: { AnalyzerDiagnostics.shared.exportJSON(pretty: false) },
            runCalibration: {
                guard let db = await MainActor.run(body: { RoonClient.shared.database }) else {
                    return ["changed": false, "error": "Database unavailable"]
                }
                let moods = await db.plexMoodsByMatchKey()
                let report = await CalibrationTrainer.trainAndApply(store: storeRef, moodsByMatchKey: moods)
                var out: [String: Any] = [
                    "changed": report.changed,
                    "embeddingModel": report.embeddingModel,
                    "embeddingCount": report.embeddingCount,
                    "energyLabelled": report.energyLabelled,
                    "valenceLabelled": report.valenceLabelled,
                    "overridesPreserved": report.overridesPreserved,
                    "updatedRows": report.updatedRows,
                ]
                if let v = report.version { out["version"] = v }
                if let e = report.energyCVAUC { out["energyCVAUC"] = e }
                if let a = report.energyCVAccuracy { out["energyCVAccuracy"] = a }
                if let va = report.valenceCVAUC { out["valenceCVAUC"] = va }
                if let err = report.error { out["error"] = err }
                return out
            },
            analyzerOverview: { [weak self] in
                await self?.overviewPayload(featurePort: fPort, sharePort: sPort) ?? ["available": false]
            },
            analyzerAction: { [weak self] action, payload in
                guard let self else { return ["ok": false, "error": "Service unavailable"] }
                return await self.handleAction(action, payload: payload)
            },
            measureEnding: { matchKey in
                if snapBoxRef.withLock({ $0.isPaused }) { return .unavailable }
                return await EndingListener.measure(storeRef.filePath(forMatchKey: matchKey))
            },
            webAppRootURL: WebAppBundle.rootURL
        )

        await MainActor.run {
            RoonClient.shared.localFeatureSyncHandler = { db in
                await Self.performLocalFeatureSync(store: storeRef, database: db)
            }
            RoonClient.shared.analyzerURL = "http://127.0.0.1:\(fPort)"
            RoonClient.shared.configureUnifiedServer(bridge: bridge)
        }

        registerSchedulerJobs()

        if autoStart, !musicPath.isEmpty {
            runFullPipeline()
        }
        startUpkeepLoop()
    }

    func stop() {
        isPausedAll = true
        upkeepTask?.cancel()
        diskTask?.cancel()
        networkTask?.cancel()
        folderWatcher?.stop()
        walker?.cancel()
        loudnessBackfill?.cancel()
        keyBackfill?.cancel()
        identityBackfill?.cancel()
        lyricsBackfill?.cancel()
        cancelAttributeStage()
        tagger?.cancel()
        enricher?.cancel()
        deezerEnricher?.cancel()
        popularityEnricher?.cancel()
        httpServer?.stop()
        httpServer = nil
        _ = store.checkpointWAL()
    }

    private func refreshStats() {
        stats = store.stats(maxAge: 0)
        publishSnapshot()
    }

    private func activeStages() -> [String] {
        var out: [String] = []
        if isAnalyzing { out.append("audio") }
        if isLoudnessBackfilling { out.append("loudness") }
        if isKeyBackfilling { out.append("keys") }
        if isIdentityBackfilling { out.append("identity") }
        if isLyricsBackfilling { out.append("lyrics") }
        if isBackfilling { out.append("attributes") }
        if isTagging { out.append("tags") }
        if isEnriching { out.append("mb_genres") }
        if isDeezerGenreEnriching { out.append("deezer_genres") }
        if isPopularityEnriching { out.append("popularity") }
        return out
    }

    private func publishSnapshot() {
        let active = activeStages()
        var s = Snapshot()
        s.total = stats.total
        s.embedded = stats.embedded
        s.clapV3 = stats.clapV3
        s.tagged = stats.tagged
        s.clapTagged = stats.clapTagged
        s.loudness = stats.loudness
        s.currentKey = stats.currentKey
        s.missingAttributes = stats.missingAttributes
        s.hardIdentity = stats.hardIdentity
        s.isrc = stats.isrc
        s.lyricsFound = stats.lyricsFound
        s.lyricsChecked = stats.lyricsChecked
        s.mbGenres = stats.mbGenres
        s.deezerGenres = stats.deezerGenres
        s.popularity = stats.popularity
        s.unreadableCount = stats.unreadableCount
        s.dbSizeBytes = stats.databaseSizeBytes
        s.musicPath = musicPath
        s.isWatching = folderWatcher?.isRunning ?? false
        s.isServing = isServing
        s.isPaused = isPausedAll
        s.isAnyActive = !active.isEmpty
        s.activeStages = active
        s.status = statusText
        s.maintenanceStatus = maintenanceStatus
        s.clapReady = clap != nil
        s.clapVersion = clap?.modelVersion
        s.clapCanEmbedText = clap?.canEmbedText ?? false
        s.autoLoudness = autoLoudness
        s.autoIdentity = autoIdentity
        s.autoLyrics = autoLyrics
        s.autoEnrich = autoEnrich
        s.autoDeezerGenre = autoDeezerGenre
        s.autoPopularity = autoPopularity
        s.watchMusicFolder = watchMusicFolder
        s.autoStart = autoStart
        s.walkerConcurrency = walkerConcurrency
        s.excerptSeconds = excerptSeconds
        s.analysisSampleRate = analysisSampleRate
        s.bpmMin = bpmMin
        s.bpmMax = bpmMax
        s.bpmPrior = bpmPrior
        s.isAnalyzing = isAnalyzing
        s.isLoudnessBackfilling = isLoudnessBackfilling
        s.isKeyBackfilling = isKeyBackfilling
        s.isIdentityBackfilling = isIdentityBackfilling
        s.isLyricsBackfilling = isLyricsBackfilling
        s.isBackfilling = isBackfilling
        s.isTagging = isTagging
        s.isEnriching = isEnriching
        s.isDeezerGenreEnriching = isDeezerGenreEnriching
        s.isPopularityEnriching = isPopularityEnriching
        if let p = lastAnalyze {
            s.walkDone = p.done + p.failed
            s.walkTotal = p.total
            s.walkRate = p.rate
            s.walkEta = p.etaSeconds
            s.walkFailed = p.failed
        } else {
            s.walkDone = stats.total
            s.walkTotal = stats.total
        }
        let snap = s
        snapshotBox.withLock { $0 = snap }
    }

    private func overviewPayload(featurePort: Int, sharePort: Int) -> [String: Any] {
        refreshStats()
        let s = snapshotBox.withLock { $0 }
        let clapInfo: [String: Any] = s.clapReady
            ? ["state": "ready", "ready": true, "version": s.clapVersion ?? "clap-onnx", "can_embed_text": s.clapCanEmbedText]
            : ["state": "missing", "ready": false, "can_embed_text": false, "downloadable": false]
        let stages: [[String: Any]] = [
            ["id": "audio", "done": s.walkDone, "total": s.walkTotal, "active": s.isAnalyzing, "runnable": true, "disabled": s.musicPath.isEmpty, "rate": s.walkRate, "eta_seconds": s.walkEta, "failed": s.walkFailed],
            ["id": "embeddings", "done": s.clapV3, "total": s.total, "active": s.isAnalyzing && s.clapReady, "runnable": false, "disabled": !s.clapReady],
            ["id": "loudness", "done": s.loudness, "total": s.total, "active": s.isLoudnessBackfilling, "runnable": true, "disabled": s.total == 0, "auto_key": "auto_loudness", "auto_enabled": s.autoLoudness],
            ["id": "keys", "done": s.currentKey, "total": s.total, "active": s.isKeyBackfilling, "runnable": false, "disabled": s.total == 0],
            ["id": "attributes", "done": max(0, s.embedded - s.missingAttributes), "total": s.embedded, "active": s.isBackfilling, "runnable": true, "disabled": !s.clapReady || s.missingAttributes == 0],
            ["id": "tags", "done": s.clapTagged, "total": s.embedded, "active": s.isTagging, "runnable": true, "disabled": !s.clapReady || s.embedded == 0],
            ["id": "identity", "done": s.hardIdentity, "total": s.total, "active": s.isIdentityBackfilling, "runnable": true, "disabled": s.total == 0, "auto_key": "auto_identity", "auto_enabled": s.autoIdentity],
            ["id": "lyrics", "done": s.lyricsChecked, "total": s.total, "found": s.lyricsFound, "active": s.isLyricsBackfilling, "runnable": true, "disabled": s.total == 0, "auto_key": "auto_lyrics", "auto_enabled": s.autoLyrics],
            ["id": "mb_genres", "done": s.mbGenres, "total": s.total, "active": s.isEnriching, "runnable": true, "disabled": s.total == 0, "auto_key": "auto_enrich", "auto_enabled": s.autoEnrich],
            ["id": "deezer_genres", "done": s.deezerGenres, "total": s.total, "active": s.isDeezerGenreEnriching, "runnable": true, "disabled": s.total == 0, "auto_key": "auto_deezer_genre", "auto_enabled": s.autoDeezerGenre],
            ["id": "popularity", "done": s.popularity, "total": s.total, "active": s.isPopularityEnriching, "runnable": true, "disabled": s.total == 0, "auto_key": "auto_popularity", "auto_enabled": s.autoPopularity],
        ]
        return [
            "available": true,
            "stats": [
                "total": s.total, "embedded": s.embedded, "clap_v3": s.clapV3,
                "tagged": s.tagged, "clap_tagged": s.clapTagged, "loudness": s.loudness,
                "current_key": s.currentKey, "missing_attributes": s.missingAttributes,
                "hard_identity": s.hardIdentity, "isrc": s.isrc,
                "lyrics_found": s.lyricsFound, "lyrics_checked": s.lyricsChecked,
                "mb_genres": s.mbGenres, "deezer_genres": s.deezerGenres,
                "popularity": s.popularity, "unreadable_count": s.unreadableCount,
                "database_size_bytes": s.dbSizeBytes,
            ] as [String: Any],
            "music_path": s.musicPath,
            "volume_missing": !s.musicPath.isEmpty && !FileManager.default.fileExists(atPath: s.musicPath),
            "is_watching_folder": s.isWatching,
            "is_serving": s.isServing,
            "feature_port": featurePort,
            "share_port": sharePort,
            "local_addresses": LibraryShareServer.localIPv4Addresses(),
            "is_paused": s.isPaused,
            "is_any_worker_active": s.isAnyActive,
            "active_stages": s.activeStages,
            "status": s.status,
            "maintenance_status": s.maintenanceStatus as Any? ?? NSNull(),
            "memory_mb": 0,
            "issues": AnalyzerIssues.shared.snapshot(),
            "clap": clapInfo,
            "stages": stages,
            "settings": [
                "watch_music_folder": s.watchMusicFolder, "auto_start": s.autoStart,
                "auto_loudness": s.autoLoudness, "auto_identity": s.autoIdentity,
                "auto_lyrics": s.autoLyrics, "auto_enrich": s.autoEnrich,
                "auto_deezer_genre": s.autoDeezerGenre, "auto_popularity": s.autoPopularity,
                "walker_concurrency": s.walkerConcurrency, "excerpt_seconds": s.excerptSeconds,
                "analysis_sample_rate": s.analysisSampleRate,
                "bpm_min": s.bpmMin, "bpm_max": s.bpmMax, "bpm_prior": s.bpmPrior,
            ] as [String: Any],
        ]
    }

    private func handleAction(_ action: String, payload: [String: Any]) async -> [String: Any] {
        switch action {
        case "start_pipeline", "resume_all":
            runFullPipeline()
            return ["ok": true, "action": action]
        case "pause_all":
            pauseAll()
            return ["ok": true, "action": action]
        case "reanalyze_all":
            guard !musicPath.isEmpty else { return ["ok": false, "error": "Music folder is not configured"] }
            _ = try? store.markAllForReanalysis()
            runFullPipeline()
            return ["ok": true, "action": action]
        case "stage_run":
            let st = (payload["stage"] as? String) ?? ""
            isPausedAll = false
            switch st {
            case "audio":         Task { await self.runWalkStage() }
            case "loudness":      Task { await self.runLoudnessStage() }
            case "attributes":    Task { await self.runAttributeStage() }
            case "tags":          Task { await self.runTagStage() }
            case "identity":      Task { await self.runIdentityStage() }
            case "lyrics":        Task { await self.runLyricsStage() }
            case "mb_genres":     Task { await self.runMBEnrichStage() }
            case "deezer_genres": Task { await self.runDeezerGenreStage() }
            case "popularity":    Task { await self.runPopularityStage() }
            default: return ["ok": false, "error": "Unknown stage: \(st)"]
            }
            return ["ok": true, "action": action, "stage": st]
        case "stage_cancel":
            let st = (payload["stage"] as? String) ?? ""
            switch st {
            case "audio":         walker?.cancel()
            case "loudness":      loudnessBackfill?.cancel(); keyBackfill?.cancel()
            case "attributes":    cancelAttributeStage()
            case "tags":          tagger?.cancel()
            case "identity":      identityBackfill?.cancel()
            case "lyrics":        lyricsBackfill?.cancel()
            case "mb_genres":     enricher?.cancel()
            case "deezer_genres": deezerEnricher?.cancel()
            case "popularity":    popularityEnricher?.cancel()
            default: return ["ok": false, "error": "Stage cannot be cancelled: \(st)"]
            }
            return ["ok": true, "action": action, "stage": st]
        case "check_unreadable":
            guard payload["status"] as? Bool != true else { return UnreadableCheck.shared.progress.json }
            return UnreadableCheck.shared.start(store: store) { healthy in
                Task { [weak self] in
                    await self?.refreshStats()
                    if healthy > 0, await self?.isPausedAll == false { await self?.runFullPipeline() }
                }
            }.json
        case "retry_unreadable":
            if let p = payload["path"] as? String, !p.isEmpty { try? store.clearUnreadable(path: p) } else { try? store.clearAllUnreadable() }
            refreshStats()
            return ["ok": true, "action": action]
        case "reload_clap":
            let loaded = CLAPModel.load()
            self.clap = loaded
            self.clapBox.set(loaded)
            self.httpServer?.attachCLAP(loaded)
            publishSnapshot()
            return ["ok": true, "clap_ready": loaded != nil]
        case "backup_db":
            let dst = PlatformPaths.directory("backups").appendingPathComponent("analyzer-manual-\(Int(Date().timeIntervalSince1970)).db").path
            do { try store.backup(toPath: dst); maintenanceStatus = "Backup saved" } catch { maintenanceStatus = "Backup failed: \(error.localizedDescription)" }
            publishSnapshot()
            return ["ok": true, "status": maintenanceStatus ?? ""]
        case "vacuum_db":
            do { try store.vacuum(); maintenanceStatus = "Vacuum complete" } catch { maintenanceStatus = "Vacuum failed: \(error.localizedDescription)" }
            refreshStats()
            return ["ok": true, "status": maintenanceStatus ?? ""]
        case "reset_diagnostics":
            AnalyzerDiagnostics.shared.resetSession()
            return ["ok": true]
        case "refresh":
            refreshStats()
            return ["ok": true]
        case "update_settings":
            let d = UserDefaults.standard
            if let p = payload["music_path"] as? String {
                musicPath = p.trimmingCharacters(in: .whitespacesAndNewlines)
                d.set(musicPath, forKey: "music_path")
                configureWatcher()
            }
            if let v = payload["watch_music_folder"] as? Bool { watchMusicFolder = v; d.set(v, forKey: "watch_music_folder"); configureWatcher() }
            if let v = payload["auto_start"] as? Bool { autoStart = v; d.set(v, forKey: "auto_start") }
            if let v = payload["auto_loudness"] as? Bool { autoLoudness = v }
            if let v = payload["auto_identity"] as? Bool { autoIdentity = v }
            if let v = payload["auto_lyrics"] as? Bool { autoLyrics = v }
            if let v = payload["auto_enrich"] as? Bool { autoEnrich = v }
            if let v = payload["auto_deezer_genre"] as? Bool { autoDeezerGenre = v }
            if let v = payload["auto_popularity"] as? Bool { autoPopularity = v }
            if let n = payload["walker_concurrency"] as? Int { walkerConcurrency = max(1, min(12, n)); d.set(walkerConcurrency, forKey: "walker_concurrency") }
            if let e = payload["excerpt_seconds"] as? Double { if [0.0, 30.0, 60.0, 120.0].contains(e) { excerptSeconds = e; d.set(e, forKey: "excerpt_seconds") } }
            if let sr = payload["analysis_sample_rate"] as? Double { if [22050.0, 44100.0].contains(sr) { analysisSampleRate = sr; d.set(sr, forKey: "analysis_sample_rate") } }
            if let v = payload["bpm_min"] as? Double { bpmMin = max(20, min(300, v)); d.set(bpmMin, forKey: "bpm_min") }
            if let v = payload["bpm_max"] as? Double { bpmMax = max(40, min(400, v)); d.set(bpmMax, forKey: "bpm_max") }
            if let v = payload["bpm_prior"] as? Double { bpmPrior = max(40, min(220, v)); d.set(bpmPrior, forKey: "bpm_prior") }
            publishSnapshot()
            return ["ok": true]
        default:
            return ["ok": false, "error": "Unknown action: \(action)"]
        }
    }

    private func configureWatcher() {
        folderWatcher?.stop()
        folderWatcher = nil
        guard watchMusicFolder, !musicPath.isEmpty else { publishSnapshot(); return }
        let w = FolderWatcher(debounceSeconds: 10) { [weak self] in
            Task { await self?.runFullPipeline() }
        }
        w.start(path: musicPath)
        folderWatcher = w
        publishSnapshot()
    }

    func runFullPipeline() {
        isPausedAll = false
        guard diskTask == nil, !musicPath.isEmpty else { return }
        diskTask = Task {
            await self.runDiskPipeline()
            self.diskTask = nil
            self.refreshStats()
        }
        if networkTask == nil {
            networkTask = Task {
                await self.runNetworkPipeline()
                self.networkTask = nil
                self.refreshStats()
            }
        }
    }

    func pauseAll() {
        isPausedAll = true
        statusText = "Paused"
        diskTask?.cancel(); networkTask?.cancel()
        walker?.cancel(); loudnessBackfill?.cancel(); keyBackfill?.cancel()
        identityBackfill?.cancel(); lyricsBackfill?.cancel(); cancelAttributeStage(); tagger?.cancel()
        enricher?.cancel(); deezerEnricher?.cancel(); popularityEnricher?.cancel()
        publishSnapshot()
    }

    func resumeAll() { runFullPipeline() }

    private func runDiskPipeline() async {
        await runWalkStage()
        guard !isPausedAll && !Task.isCancelled else { return }
        if autoIdentity { await runIdentityStage() }
        guard !isPausedAll && !Task.isCancelled else { return }
        if autoLoudness {
            await runLoudnessStage()
            await runKeyStage()
        }
        guard !isPausedAll && !Task.isCancelled else { return }
        if autoLyrics { await runLyricsStage() }
        if !isPausedAll && !Task.isCancelled { await runAttributeStage() }
        if clap != nil, !isPausedAll && !Task.isCancelled {
            await runTagStage()
        }
        // Push newly analyzed features into RoonClient's unified DB immediately.
        if let db = await MainActor.run(body: { RoonClient.shared.database }) {
            _ = await Self.performLocalFeatureSync(store: store, database: db)
        }
    }

    private func runNetworkPipeline() async {
        if autoEnrich { await runMBEnrichStage() }
        guard !isPausedAll && !Task.isCancelled else { return }
        if autoDeezerGenre { await runDeezerGenreStage() }
        guard !isPausedAll && !Task.isCancelled else { return }
        if autoPopularity { await runPopularityStage() }
    }

    private func runWalkStage() async {
        guard !isAnalyzing, !musicPath.isEmpty else { return }
        isAnalyzing = true; statusText = "Scanning \(musicPath)…"
        publishSnapshot()
        let w = LibraryWalker(
            store: store, concurrency: walkerConcurrency, clap: clap,
            excerptSeconds: excerptSeconds, sampleRate: analysisSampleRate,
            minBpm: bpmMin, maxBpm: bpmMax, priorBpm: bpmPrior
        )
        walker = w
        let result = await w.run(musicDir: musicPath) { p in
            Task { await self.updateAnalyzeProgress(p) }
        }
        walker = nil; isAnalyzing = false
        statusText = "Scan complete: \(result.analyzed) analyzed, \(result.failed) failed"
        refreshStats()
    }

    private func updateAnalyzeProgress(_ p: AnalyzeProgress) {
        lastAnalyze = p
        publishSnapshot()
    }

    private func runLoudnessStage() async {
        guard !isLoudnessBackfilling, !store.tracksNeedingLoudness(limit: 1).isEmpty else { return }
        isLoudnessBackfilling = true; publishSnapshot()
        let b = LoudnessBackfill(store: store, excerptSeconds: excerptSeconds, sampleRate: analysisSampleRate)
        loudnessBackfill = b
        await b.run { _ in }
        loudnessBackfill = nil; isLoudnessBackfilling = false; refreshStats()
    }

    private func runKeyStage() async {
        guard !isKeyBackfilling, !store.tracksNeedingKey(limit: 1).isEmpty else { return }
        isKeyBackfilling = true; publishSnapshot()
        let b = KeyBackfill(store: store, sampleRate: analysisSampleRate)
        keyBackfill = b
        _ = await b.run { _ in }
        keyBackfill = nil; isKeyBackfilling = false; refreshStats()
    }

    private func runIdentityStage() async {
        guard !isIdentityBackfilling, !store.tracksNeedingIdentity(limit: 1).isEmpty else { return }
        isIdentityBackfilling = true; publishSnapshot()
        let b = IdentityBackfill(store: store)
        identityBackfill = b
        _ = await b.run { _ in }
        identityBackfill = nil; isIdentityBackfilling = false; refreshStats()
    }

    private func runLyricsStage() async {
        guard !isLyricsBackfilling, !store.tracksNeedingLyrics(limit: 1).isEmpty else { return }
        isLyricsBackfilling = true; publishSnapshot()
        let b = LyricsBackfill(store: store)
        lyricsBackfill = b
        _ = await b.run { _ in }
        lyricsBackfill = nil; isLyricsBackfilling = false; refreshStats()
    }

    /// Same work as `AnalyzerModel.runAttributeBackfillStage`: from the stored embeddings, no audio is read.
    private func runAttributeStage() async {
        guard !isBackfilling, let clap else { return }
        let missing = store.missingAttributesCount(), missingArousal = store.attributesMissingKeyCount("arousal")
        guard missing > 0 || missingArousal > 0 else { return }
        isBackfilling = true; publishSnapshot()
        let w = LibraryWalker(store: store, clap: clap)
        attributeWalker = w
        if missing > 0 { _ = await w.backfillAttributes() }
        // Each pass clears the walker's cancel flag, so a cancel is remembered by dropping the walker.
        if missingArousal > 0, attributeWalker != nil { _ = await w.refreshAttributes(missingKey: "arousal") }
        attributeWalker = nil; isBackfilling = false; refreshStats()
    }

    private func cancelAttributeStage() {
        attributeWalker?.cancel()
        attributeWalker = nil
    }

    private func runTagStage() async {
        guard !isTagging, let clap else { return }
        guard !store.rowsNeedingClapTags(version: ClapTagVocabulary.version, limit: 1).isEmpty else { return }
        isTagging = true; publishSnapshot()
        let t = ClapTagger(store: store, clap: clap)
        tagger = t
        await t.run { _ in }
        tagger = nil; isTagging = false; refreshStats()
    }

    private func runMBEnrichStage() async {
        guard !isEnriching else { return }
        isEnriching = true; publishSnapshot()
        let e = GenreEnricher(store: store, client: .shared)
        enricher = e
        _ = await e.run { _ in }
        enricher = nil; isEnriching = false; refreshStats()
    }

    private func runDeezerGenreStage() async {
        guard !isDeezerGenreEnriching else { return }
        isDeezerGenreEnriching = true; publishSnapshot()
        let e = DeezerGenreEnricher(store: store)
        deezerEnricher = e
        _ = await e.run { _ in }
        deezerEnricher = nil; isDeezerGenreEnriching = false; refreshStats()
    }

    private func runPopularityStage() async {
        guard !isPopularityEnriching else { return }
        isPopularityEnriching = true; publishSnapshot()
        let e = PopularityEnricher(store: store, client: .shared)
        popularityEnricher = e
        _ = await e.run { _ in }
        popularityEnricher = nil; isPopularityEnriching = false; refreshStats()
    }

    private func startUpkeepLoop() {
        let backups = PlatformPaths.directory("backups").path
        let storeRef = store
        upkeepTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
                guard !Task.isCancelled else { return }
                if !isPausedAll && !isAnalyzing && autoStart && !musicPath.isEmpty {
                    runFullPipeline()
                }
                do { try AnalyzerBackup.runIfDue(store: storeRef, directory: backups) } catch {
                    // A full disk or a read-only folder must not fail in silence: it is the reason a later restore finds nothing.
                    AnalyzerIssues.shared.record("backup", "weekly analyzer backup failed: \(error)")
                }
                refreshStats()
            }
        }
    }

    private func registerSchedulerJobs() {
        let tasteModel = TasteModelV2()
        let discoveryEngine = DiscoveryCornerEngine()
        let mixScheduler = MixScheduler()
        let lbRecs = ListenBrainzRecs()
        let lbListens = ListenBrainzListens()
        ListeningRoomJobs.register()
        Task {
            await TaskScheduler.shared.register(name: "unified-mix-scheduler", title: "Scheduled AI mixes", interval: 60, initialDelay: 45) {
                guard let db = await MainActor.run(body: { RoonClient.shared.database }) else { return .skipped }
                let router = await MainActor.run { RoonClient.shared.unifiedRouter }
                let plex = await UnifiedAPIRouter.currentPlexClient()
                let ran = await (router?.mixScheduler ?? mixScheduler).runDue(
                    database: db, tasteModel: router?.tasteModel ?? tasteModel,
                    discoveryEngine: router?.discoveryEngine ?? discoveryEngine,
                    plexClient: plex, runLog: router?.runLog ?? .shared, textEmbed: router?.bridge.textEmbed
                )
                return ran > 0 ? .completed : .skipped
            }
            await TaskScheduler.shared.register(name: "unified-taste-v2-refresh", title: "Refresh Taste Model v2", interval: 6 * 3600, initialDelay: 120) {
                guard let db = await MainActor.run(body: { RoonClient.shared.database }) else { return .skipped }
                let router = await MainActor.run { RoonClient.shared.unifiedRouter }
                _ = await (router?.tasteModel ?? tasteModel).ranks(database: db, forceRetrain: true)
                return .completed
            }
            await TaskScheduler.shared.register(name: "unified-listenbrainz-listens", title: "Sync ListenBrainz listens", interval: 3600, initialDelay: 90) {
                let username = (UserDefaults.standard.string(forKey: "listenbrainz_user") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !username.isEmpty, let db = await MainActor.run(body: { RoonClient.shared.database }) else { return .skipped }
                do { try await lbListens.sync(username: username, database: db); return .completed } catch { return .failed(error.localizedDescription) }
            }
            await TaskScheduler.shared.register(name: "unified-listenbrainz-recs", title: "Refresh ListenBrainz recs", interval: 24 * 3600, initialDelay: 180) {
                let username = (UserDefaults.standard.string(forKey: "listenbrainz_user") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !username.isEmpty, let db = await MainActor.run(body: { RoonClient.shared.database }) else { return .skipped }
                let router = await MainActor.run { RoonClient.shared.unifiedRouter }
                let res = await (router?.lbRecs ?? lbRecs).refresh(username: username, database: db)
                return res.error == nil ? .completed : .failed(res.error ?? "LB failed", retryAfter: 3600)
            }
        }
    }

    private static func performLocalFeatureSync(store: FeatureStore, database db: DatabaseManager) async -> DatabaseManager.AudioFeatureDiagnostic? {
        let existingCount = (try? await db.audioFeatureCount()) ?? 0
        let storedCursor = (try? db.syncStateValue(forKey: "local_feature_sync_at"))
        let since: String? = (existingCount > 0 && !(storedCursor ?? "").isEmpty) ? storedCursor : nil
        let (exports, taxonomy, maxUpdatedAt) = store.exportForLocalSync(since: since)
        var features: [DatabaseManager.AudioFeatureRow] = []
        var identities: [DatabaseManager.FeatureIdentity] = []
        var localRows: [DatabaseManager.LocalTrackRow] = []
        for item in exports {
            features.append(DatabaseManager.AudioFeatureRow(
                matchKey: item.matchKey, bpm: item.bpm, camelot: item.camelot,
                keyRoot: item.keyRoot, keyMode: item.keyMode, energy: item.energy,
                duration: item.duration, tags: item.tags, moods: item.moods,
                bpmConfidence: item.bpmConfidence, attributes: item.attributes,
                popularity: item.popularity, loudness: item.loudness, isrc: item.isrc,
                recordingMbid: item.recordingMBID, deezerBpm: item.deezerBPM,
                albumUpc: item.albumUPC, label: item.label, releaseDate: item.releaseDate,
                explicit: item.explicit, tagsModel: item.tagsModel
            ))
            identities.append(DatabaseManager.FeatureIdentity(matchKey: item.matchKey, artist: item.artist, title: item.title))
            if let title = item.title, !title.isEmpty {
                localRows.append(DatabaseManager.LocalTrackRow(
                    matchKey: item.matchKey, artist: item.artist, title: title, album: item.album, year: item.year
                ))
            }
        }
        if !features.isEmpty { try? await db.upsertAudioFeatures(features) }
        nonisolated(unsafe) let files = store
        _ = try? await db.linkTracksByFile { files.matchKeys(forPaths: $0) }
        let diag = try? await db.reconcileFeatureMatches(identities, apply: true)
        if !localRows.isEmpty { _ = try? await db.ingestLocalTracks(localRows) }
        if !taxonomy.isEmpty { try? await db.upsertGenreTaxonomy(taxonomy) }
        var cursor: Int64 = 0
        while true {
            guard let page = try? store.readEmbeddingBatch(afterRowid: cursor, since: since, limit: 2000), !page.items.isEmpty else { break }
            cursor = page.lastRowid
            _ = try? await db.applyEmbeddingsBatch(page.items)
        }
        if let maxUpdatedAt, !maxUpdatedAt.isEmpty {
            try? await db.setSyncState(key: "local_feature_sync_at", value: maxUpdatedAt)
        }
        return diag
    }
}

private final class HeadlessCLAPBox: @unchecked Sendable {
    private let lock = NSLock()
    private var model: CLAPModel?
    func get() -> CLAPModel? { lock.withLock { model } }
    func set(_ m: CLAPModel?) { lock.withLock { model = m } }
}
