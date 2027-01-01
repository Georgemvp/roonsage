import AnalyzerCore
import AppKit
import AudioAnalysis
import CLAPEngine
import Darwin
import Foundation
import Observation
import os
import RoonSageCore
import RoonSageLocalization
import RoonSageWebApp
import ServiceManagement

@MainActor
@Observable
final class AnalyzerModel {
    // MARK: - Persisted Settings

    let isDemoMode: Bool
    var demoPendingDevices: [LibraryShareServer.PendingDevice] = []
    var demoApprovedDevices: [LibraryShareServer.ApprovedDevice] = []
    let demoAccessToken = "demo-token-hidden-00000000"

    var musicPath: String {
        didSet {
            guard !isDemoMode else { return }
            UserDefaults.standard.set(musicPath, forKey: "music_path")
            reconfigureWatcher()
            refreshVolumeState()
        }
    }
    var clapModelDir: String {
        didSet { guard !isDemoMode else { return }; UserDefaults.standard.set(clapModelDir, forKey: "clap_model_dir") }
    }
    var port: String { didSet { guard !isDemoMode else { return }; UserDefaults.standard.set(port, forKey: "serve_port") } }
    var autoStart: Bool { didSet { guard !isDemoMode else { return }; UserDefaults.standard.set(autoStart, forKey: "auto_start") } }
    var watchMusicFolder: Bool {
        didSet {
            guard !isDemoMode else { return }
            UserDefaults.standard.set(watchMusicFolder, forKey: "watch_music_folder")
            reconfigureWatcher()
        }
    }
    var autoEnrich: Bool { didSet { guard !isDemoMode else { return }; UserDefaults.standard.set(autoEnrich, forKey: "auto_enrich") } }
    var autoPopularity: Bool { didSet { guard !isDemoMode else { return }; UserDefaults.standard.set(autoPopularity, forKey: "auto_popularity") } }
    var autoLoudness: Bool { didSet { guard !isDemoMode else { return }; UserDefaults.standard.set(autoLoudness, forKey: "auto_loudness") } }
    var autoIdentity: Bool { didSet { guard !isDemoMode else { return }; UserDefaults.standard.set(autoIdentity, forKey: "auto_identity") } }
    var autoLyrics: Bool { didSet { guard !isDemoMode else { return }; UserDefaults.standard.set(autoLyrics, forKey: "auto_lyrics") } }
    var autoDeezerGenre: Bool { didSet { guard !isDemoMode else { return }; UserDefaults.standard.set(autoDeezerGenre, forKey: "auto_deezer_genre") } }
    var onboardingDismissed: Bool { didSet { guard !isDemoMode else { return }; UserDefaults.standard.set(onboardingDismissed, forKey: "analyzer_onboarding_done") } }

    // Analysis tuning (applies on next (re-)analysis).
    var walkerConcurrency: Int { didSet { guard !isDemoMode else { return }; UserDefaults.standard.set(walkerConcurrency, forKey: "walker_concurrency") } }
    var excerptSeconds: Double { didSet { guard !isDemoMode else { return }; UserDefaults.standard.set(excerptSeconds, forKey: "excerpt_seconds") } }
    var analysisSampleRate: Double { didSet { guard !isDemoMode else { return }; UserDefaults.standard.set(analysisSampleRate, forKey: "analysis_sample_rate") } }
    var bpmMin: Double { didSet { guard !isDemoMode else { return }; UserDefaults.standard.set(bpmMin, forKey: "bpm_min") } }
    var bpmMax: Double { didSet { guard !isDemoMode else { return }; UserDefaults.standard.set(bpmMax, forKey: "bpm_max") } }
    var bpmPrior: Double { didSet { guard !isDemoMode else { return }; UserDefaults.standard.set(bpmPrior, forKey: "bpm_prior") } }

    // Maintenance & security.
    var launchAtLogin: Bool { didSet { guard !isDemoMode else { return }; applyLaunchAtLogin(launchAtLogin) } }
    var logLevelRaw: Int {
        didSet {
            guard !isDemoMode else { return }
            UserDefaults.standard.set(logLevelRaw, forKey: "log_level")
            Log.minimumLevel = LogLevel(rawValue: logLevelRaw) ?? .info
        }
    }
    var enforceToken: Bool {
        get { isDemoMode ? true : LibraryShareServer.enforceToken }
        set { guard !isDemoMode else { return }; LibraryShareServer.enforceToken = newValue }
    }
    /// Devices on the home network and the tailnet come in without a token (`TrustedNetwork`).
    var trustHomeNetwork: Bool {
        get { isDemoMode ? false : TrustedNetwork.enabled }
        set { guard !isDemoMode else { return }; TrustedNetwork.enabled = newValue }
    }
    /// User choice between Roon-only (local folder + M3U8) and Plex + Roon.
    var libraryMode: LibraryMode {
        get { isDemoMode ? .roonOnly : LibraryMode.current }
        set {
            guard !isDemoMode else { return }
            LibraryMode.current = newValue
            RoonClient.shared.plexSyncEnabled = newValue.usesPlex
        }
    }
    var datasetSidecarPath: String {
        get { RoonClient.shared.datasetSidecarPath }
        set { RoonClient.shared.datasetSidecarPath = newValue }
    }

    // MARK: - Observable State (ZERO SQLite queries on @MainActor!)

    private(set) var stats = FeatureStore.AnalyzerStats()
    private(set) var diagnostics = AnalyzerDiagnostics.shared.snapshot()
    private(set) var unreadableFiles: [FeatureStore.UnreadableFile] = []
    private(set) var issues: [String: Int] = [:]
    private(set) var memoryUsageMB: Int = 0
    private(set) var volumeMissing: Bool = false
    private(set) var isWatchingFolder: Bool = false
    private(set) var localAddresses: [String] = []
    private(set) var isPausedAll: Bool = false
    private(set) var llmConfigured: Bool = false
    private(set) var llmModelLabel: String = ""

    private(set) var analyze: AnalyzeProgress?
    private(set) var isAnalyzing = false
    private(set) var tag: ClapTagProgress?
    private(set) var isTagging = false
    private(set) var enrich: EnrichProgress?
    private(set) var isEnriching = false
    private(set) var popularity: PopularityProgress?
    private(set) var isPopularityEnriching = false
    private(set) var loudness: LoudnessProgress?
    private(set) var isLoudnessBackfilling = false
    private(set) var isKeyBackfilling = false
    private(set) var keyProgress: KeyBackfillProgress?
    private(set) var identity: IdentityProgress?
    private(set) var isIdentityBackfilling = false
    private(set) var lyrics: LyricsProgress?
    private(set) var isLyricsBackfilling = false
    private(set) var deezerGenre: DeezerGenreProgress?
    private(set) var isDeezerGenreEnriching = false
    private(set) var isBackfilling = false
    private(set) var calibration: CalibrationProgress?
    private(set) var isCalibrating = false
    private(set) var isServing = false
    private(set) var maintenanceStatus: String?
    /// Why the database can't be used: it doesn't open, or it failed its integrity check. Without this the app looked
    /// like a fresh install: empty, and no server.
    private(set) var databaseProblem: String?
    /// The backup that can replace a damaged database.
    private(set) var restorableBackup: String?
    var status = ""

    enum CLAPLoadState: Equatable {
        case idle
        case loading
        case downloading(Double)
        case ready(modelVersion: String, canEmbedText: Bool)
        case missing
        case failed(String)
    }

    private(set) var clapLoadState: CLAPLoadState = .idle
    var clapReady: Bool {
        if case .ready = clapLoadState { return true }
        return false
    }

    var isAnyWorkerActive: Bool {
        isAnalyzing || isTagging || isBackfilling || isLoudnessBackfilling
            || isKeyBackfilling || isIdentityBackfilling || isLyricsBackfilling
            || isEnriching || isDeezerGenreEnriching || isPopularityEnriching || isCalibrating
    }

    var totalIssueCount: Int {
        issues.values.reduce(0, +)
    }

    var databasePath: String {
        store?.databasePath ?? FeatureStore.defaultPath()
    }

    // Convenience counters backed purely by cached `stats`.
    var trackCount: Int { stats.total }
    var taggedCount: Int { stats.tagged }
    var missingAttributes: Int { stats.missingAttributes }

    // MARK: - Private Services

    private let store: FeatureStore?
    private var walker: LibraryWalker?
    private var tagger: ClapTagger?
    private var enricher: GenreEnricher?
    private var popularityEnricher: PopularityEnricher?
    private var loudnessBackfill: LoudnessBackfill?
    private var keyBackfill: KeyBackfill?
    private var calibrationBackfill: CalibrationBackfill?
    private var identityBackfill: IdentityBackfill?
    private var lyricsBackfill: LyricsBackfill?
    private var folderWatcher: FolderWatcher?
    private var deezerGenreEnricher: DeezerGenreEnricher?
    private var server: HTTPServer?
    private var clap: CLAPModel?
    private let clapBox = CLAPBox()
    private let stateSnapshotBox = OSAllocatedUnfairLock<(paused: Bool, activeStages: [String])>(initialState: (false, []))

    private func publishStateSnapshot() {
        let snap = (paused: isPausedAll, activeStages: activeStageNames())
        stateSnapshotBox.withLock { $0 = snap }
    }

    private nonisolated func currentCLAP() -> CLAPModel? {
        clapBox.get()
    }

    private func setSharedCLAP(_ model: CLAPModel?) {
        clapBox.set(model)
    }

    private var diskPipelineTask: Task<Void, Never>?
    private var networkPipelineTask: Task<Void, Never>?
    private var calibrationLoop: Task<Void, Never>?
    private var upkeepLoop: Task<Void, Never>?
    private var revisionRefreshTask: Task<Void, Never>?
    private var memoryPressureSource: (any DispatchSourceMemoryPressure)?
    private var autoPausedForMemory = false
    private var watchdog: MainThreadWatchdog?
    private static let softMemoryEvictMB = 1500
    private static let hardMemoryPauseMB = 2500
    private static let memoryResumeMB = 1200
    private var lastWalkEnd: Date?
    /// Something asked for the pipeline while it was busy: a change in the music folder, a drive that came back, a
    /// model that finished loading. It runs once more when it is done.
    private var diskRerunRequested = false
    private var networkRerunRequested = false
    /// A lookup service stopped answering; the hourly upkeep starts the enrichment again.
    private var enrichmentIncomplete = false
    private var walkedWithoutCLAP = false
    /// The sound model arrived halfway a round without it: that round stops and starts again with the model.
    private var restartWalkWithCLAP = false
    private static let restoreKey = "restore_backup"
    private static let volumeNotifications = [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification]

    // MARK: - Init

    init() {
        isDemoMode = false
        let d = UserDefaults.standard
        let database = FeatureStore.defaultPath()
        // Asked for in the previous session. Only here is it certain that nothing has the database open.
        if let snapshot = d.string(forKey: Self.restoreKey) {
            d.removeObject(forKey: Self.restoreKey)
            do {
                try AnalyzerBackup.restore(from: snapshot, to: database)
            } catch {
                AnalyzerIssues.shared.record("database", "restore of \(snapshot) failed: \(error)")
            }
        }
        do {
            store = try FeatureStore(path: database)
        } catch {
            store = nil
            databaseProblem = error.localizedDescription
            AnalyzerIssues.shared.record("database", "cannot open \(database): \(error)")
        }
        musicPath = d.string(forKey: "music_path") ?? ""
        clapModelDir = d.string(forKey: "clap_model_dir") ?? ""
        port = d.string(forKey: "serve_port") ?? "5766"
        autoStart = d.object(forKey: "auto_start") as? Bool ?? true
        watchMusicFolder = d.object(forKey: "watch_music_folder") as? Bool ?? true
        autoEnrich = d.object(forKey: "auto_enrich") as? Bool ?? true
        autoPopularity = d.object(forKey: "auto_popularity") as? Bool ?? true
        autoLoudness = d.object(forKey: "auto_loudness") as? Bool ?? true
        autoIdentity = d.object(forKey: "auto_identity") as? Bool ?? true
        autoLyrics = d.object(forKey: "auto_lyrics") as? Bool ?? true
        autoDeezerGenre = d.object(forKey: "auto_deezer_genre") as? Bool ?? true
        onboardingDismissed = d.bool(forKey: "analyzer_onboarding_done")
        walkerConcurrency = d.object(forKey: "walker_concurrency") as? Int ?? 3
        if !d.bool(forKey: "full_track_analysis_migrated") {
            d.set(0.0, forKey: "excerpt_seconds")
            d.set(true, forKey: "full_track_analysis_migrated")
        }
        excerptSeconds = d.object(forKey: "excerpt_seconds") as? Double ?? 0
        analysisSampleRate = d.object(forKey: "analysis_sample_rate") as? Double ?? 22050
        bpmMin = d.object(forKey: "bpm_min") as? Double ?? 60
        bpmMax = d.object(forKey: "bpm_max") as? Double ?? 200
        bpmPrior = d.object(forKey: "bpm_prior") as? Double ?? 120
        if #available(macOS 13.0, *) {
            launchAtLogin = SMAppService.mainApp.status == .enabled
        } else {
            launchAtLogin = false
        }
        logLevelRaw = d.object(forKey: "log_level") as? Int ?? LogLevel.info.rawValue
        Log.minimumLevel = LogLevel(rawValue: logLevelRaw) ?? .info
        localAddresses = Self.detectLocalIPv4Addresses()
        refresh()
        refreshVolumeState()
    }

    /// Privacy-safe in-memory state used exclusively by `--screenshot-demo`.
    /// Never opens `analyzer.db`, touches `UserDefaults`, reads Keychain, or starts servers.
    init(demoShowcase: Bool) {
        isDemoMode = demoShowcase
        store = nil
        musicPath = "/Volumes/Music"
        clapModelDir = ""
        port = "5766"
        autoStart = true
        watchMusicFolder = true
        autoEnrich = true
        autoPopularity = true
        autoLoudness = true
        autoIdentity = true
        autoLyrics = true
        autoDeezerGenre = true
        onboardingDismissed = false
        walkerConcurrency = 3
        excerptSeconds = 0
        analysisSampleRate = 22050
        bpmMin = 60
        bpmMax = 200
        bpmPrior = 120
        launchAtLogin = false
        logLevelRaw = LogLevel.info.rawValue
        localAddresses = ["192.168.1.42"]
        isServing = true
        isWatchingFolder = true
        memoryUsageMB = 88
        clapLoadState = .ready(modelVersion: "clap-laion-v3", canEmbedText: true)
        status = "Library up to date — FSEvents watching /Volumes/Music"

        var s = FeatureStore.AnalyzerStats()
        s.total = 42_810
        s.embedded = 42_190
        s.clapV3 = 42_190
        s.tagged = 41_950
        s.clapTagged = 41_950
        s.missingAttributes = 0
        s.loudness = 42_810
        s.currentKey = 42_680
        s.hardIdentity = 38_420
        s.isrc = 35_910
        s.lyricsChecked = 42_810
        s.lyricsFound = 29_440
        s.mbGenres = 39_120
        s.deezerGenres = 34_890
        s.popularity = 37_610
        s.unreadableCount = 3
        s.databaseSizeBytes = 248_000_000
        stats = s

        unreadableFiles = [
            FeatureStore.UnreadableFile(path: "/Volumes/Music/Examples/Album A/04 - Damaged Intro.flac", mtime: 1_735_000_000, attempts: 2, firstAt: "2026-12-23T14:20:00Z", lastAt: "2026-12-24T10:05:12Z", lastError: "Corrupt FLAC frame header"),
            FeatureStore.UnreadableFile(path: "/Volumes/Music/Examples/Album B/09 - Truncated.m4a", mtime: 1_734_900_000, attempts: 2, firstAt: "2026-12-22T09:11:44Z", lastAt: "2026-12-24T10:05:18Z", lastError: "Unexpected EOF while decoding"),
            FeatureStore.UnreadableFile(path: "/Volumes/Music/Examples/Album C/01 - Empty.wav", mtime: 1_734_800_000, attempts: 2, firstAt: "2026-12-21T18:45:03Z", lastAt: "2026-12-24T10:05:22Z", lastError: "Zero audio frames"),
        ]

        let now = Date()
        demoApprovedDevices = [
            LibraryShareServer.ApprovedDevice(tokenHash: "demo-1", name: "Living Room iPhone", approvedAt: now.addingTimeInterval(-86_400 * 5)),
            LibraryShareServer.ApprovedDevice(tokenHash: "demo-2", name: "Studio MacBook Pro", approvedAt: now.addingTimeInterval(-86_400 * 2)),
        ]
        demoPendingDevices = [
            LibraryShareServer.PendingDevice(token: "demo-pending-1", name: "Travel iPad", ip: "192.168.1.87", firstSeen: now.addingTimeInterval(-180), lastSeen: now.addingTimeInterval(-15)),
        ]

        diagnostics = DiagnosticsSnapshot(
            generatedAt: "2026-12-24T22:00:00Z",
            uptimeSeconds: 18_420,
            overallStatus: "healthy",
            activeAlerts: [],
            metrics: DiagnosticsMetrics(
                memoryMB: 88,
                peakMemoryMB: 142,
                walSizeBytes: 1_572_864,
                databaseSizeBytes: 248_000_000,
                httpCacheEntries: 3,
                httpCacheBytes: 18_400_000,
                httpCacheHitRate: 94.2,
                httpCacheCoalesced: 6,
                uiHitchCount: 0,
                maxUiHitchMs: 12,
                totalHttpRequests: 1_482,
                httpErrorCount: 0,
                slowOperationCount: 0,
                totalErrorEvents: 0
            ),
            slowestOperations: [
                OperationStats(key: "db:export_json", category: "db", operation: "export_json", count: 8, errorCount: 0, slowCount: 0, avgMs: 612, p50Ms: 590, p95Ms: 740, maxMs: 785),
                OperationStats(key: "audio:analyze_track", category: "audio", operation: "analyze_track", count: 142, errorCount: 0, slowCount: 0, avgMs: 418, p50Ms: 385, p95Ms: 820, maxMs: 1_190),
                OperationStats(key: "http:/features", category: "http", operation: "/features", count: 64, errorCount: 0, slowCount: 0, avgMs: 42, p50Ms: 14, p95Ms: 180, maxMs: 620),
                OperationStats(key: "db:stats", category: "db", operation: "stats", count: 310, errorCount: 0, slowCount: 0, avgMs: 68, p50Ms: 64, p95Ms: 92, maxMs: 145),
                OperationStats(key: "http:/health", category: "http", operation: "/health", count: 1_120, errorCount: 0, slowCount: 0, avgMs: 0.4, p50Ms: 0.3, p95Ms: 0.9, maxMs: 2.1),
            ],
            errorClusters: [],
            recentEvents: [
                DiagnosticEvent(timestamp: "2026-12-24T21:58:12Z", severity: .info, category: "http", kind: "cache_hit", message: "Served /features gzipped from ResponseCache (ETag 304 eligible)", durationMs: 14),
                DiagnosticEvent(timestamp: "2026-12-24T21:52:40Z", severity: .info, category: "audio", kind: "walk_done", message: "Incremental FSEvents scan completed: 4 new tracks analyzed", durationMs: 1_640),
                DiagnosticEvent(timestamp: "2026-12-24T21:45:03Z", severity: .info, category: "db", kind: "wal_checkpoint", message: "WAL size nominal (1.5 MB), quick_check ok", durationMs: 18),
                DiagnosticEvent(timestamp: "2026-12-24T21:30:11Z", severity: .info, category: "sync", kind: "local_feature_sync", message: "In-process sync updated 42,810 track features cleanly", durationMs: 3_120),
                DiagnosticEvent(timestamp: "2026-12-24T21:00:00Z", severity: .info, category: "clap", kind: "model_ready", message: "Loaded clap-laion-v3 (audio + text tower) off main actor", durationMs: 1_890),
            ],
            samples: []
        )
    }

    // MARK: - Coordinated Startup

    /// Starts all headless server work cleanly without launching 12 competing jobs at once.
    func startAutomaticWork() {
        AnalyzerIssues.shared.onIssue = { Log.error($0, category: .audio) }
        registerLocalFeatureSync()
        registerUnifiedBridgeAndJobs()
        startServingIfNeeded()
        loadCLAPIfNeeded()
        autoCalibrationLoop()
        autoUpkeepLoop()
        reconfigureWatcher()
        observeVolumes()
        startWatchdog()
        registerMemoryPressureMonitor()

        if let store {
            Task { [weak self] in
                let verdict = await Task.detached(priority: .utility) { store.verifyIntegrity() }.value
                guard verdict != "ok" else { return }
                AnalyzerIssues.shared.record("database", "integrity check failed: \(verdict)")
                self?.databaseProblem = verdict
                self?.findRestorableBackup()
            }
        } else {
            findRestorableBackup()
        }

        if autoStart, !musicPath.isEmpty {
            runFullPipeline()
        } else {
            startNetworkEnrichmentPipeline()
        }
    }

    // MARK: - Async Off-Main Refresh

    func refresh() {
        guard !isDemoMode else { return }
        issues = AnalyzerIssues.shared.snapshot()
        memoryUsageMB = Self.currentMemoryFootprintMB()
        localAddresses = Self.detectLocalIPv4Addresses()
        diagnostics = AnalyzerDiagnostics.shared.snapshot()
        refreshLLMSummary()
        guard let store else { return }
        let statsMaxAge: TimeInterval = PipelineCoordinator.statsMaxAge(isActive: isAnyWorkerActive)
        Task { [weak self] in
            let s = await Task.detached(priority: .utility) { store.stats(maxAge: statsMaxAge) }.value
            guard let self else { return }
            self.stats = s
            self.publishFeatureRevision()
        }
    }

    func refreshLLMSummary() {
        guard !isDemoMode else {
            llmConfigured = true
            llmModelLabel = "Mistral 5 Flash"
            return
        }
        Task { [weak self] in
            let summary = await Task.detached(priority: .utility) { () -> (Bool, String) in
                let llm = LLMConfigStore.load()
                let configured = llm.isConfigured
                return (configured, llm.effectiveModel)
            }.value
            guard let self else { return }
            self.llmConfigured = summary.0
            self.llmModelLabel = summary.1
        }
    }

    func refreshDiagnostics() {
        guard !isDemoMode else { return }
        diagnostics = AnalyzerDiagnostics.shared.snapshot()
    }

    func exportDiagnostics(to url: URL) throws {
        let data = AnalyzerDiagnostics.shared.exportJSON(pretty: true)
        try data.write(to: url, options: .atomic)
    }

    func resetDiagnosticsSession() {
        AnalyzerDiagnostics.shared.resetSession()
        diagnostics = AnalyzerDiagnostics.shared.snapshot()
    }

    var stageFlags: PipelineCoordinator.StageFlags {
        PipelineCoordinator.StageFlags(
            audio: isAnalyzing,
            loudness: isLoudnessBackfilling,
            keys: isKeyBackfilling,
            identity: isIdentityBackfilling,
            lyrics: isLyricsBackfilling,
            attributes: isBackfilling,
            tags: isTagging,
            mbGenres: isEnriching,
            deezerGenres: isDeezerGenreEnriching,
            popularity: isPopularityEnriching,
            calibration: isCalibrating
        )
    }

    func activeStageNames() -> [String] {
        stageFlags.activeNames
    }

    private func startWatchdog() {
        watchdog?.stop()
        let dog = MainThreadWatchdog { [weak self] in
            self?.activeStageNames() ?? []
        }
        dog.start()
        watchdog = dog
    }

    func refreshVolumeState() {
        guard !isDemoMode else { return }
        let path = musicPath
        guard !path.isEmpty else { volumeMissing = false; return }
        Task { [weak self] in
            let missing = await Task.detached(priority: .utility) { MusicVolume.isMissing(for: path) }.value
            self?.volumeMissing = missing
        }
    }

    func refreshUnreadableFiles() {
        guard !isDemoMode else { return }
        guard let store else { unreadableFiles = []; return }
        Task { [weak self] in
            let list = await Task.detached(priority: .utility) { store.unreadableFiles(limit: 500) }.value
            self?.unreadableFiles = list
        }
    }

    func retryUnreadable(path: String) {
        guard let store else { return }
        Task { [weak self] in
            let (list, s) = await Task.detached(priority: .utility) {
                AnalyzerIssues.shared.write("clear unreadable \(path)") {
                    try store.clearUnreadable(path: path)
                }
                return (store.unreadableFiles(limit: 500), store.stats())
            }.value
            guard let self else { return }
            self.unreadableFiles = list
            self.stats = s
        }
    }

    func retryAllUnreadable() {
        guard let store else { return }
        Task { [weak self] in
            let s = await Task.detached(priority: .utility) {
                AnalyzerIssues.shared.write("clear all unreadable") {
                    try store.clearAllUnreadable()
                }
                return store.stats()
            }.value
            guard let self else { return }
            self.unreadableFiles = []
            self.stats = s
            self.status = LS("analyzer.status.unreadableCleared")
        }
    }

    // MARK: - Damaged database

    private var backupDirectory: String { (databasePath as NSString).deletingLastPathComponent + "/backups" }

    private func findRestorableBackup() {
        let directory = backupDirectory
        Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { AnalyzerBackup.newestUsable(in: directory) }.value
            self?.restorableBackup = found
        }
    }

    /// Restarts the app, which swaps the database before it opens it.
    func restoreBackupAndRelaunch() {
        guard let restorableBackup else { return }
        UserDefaults.standard.set(restorableBackup, forKey: Self.restoreKey)
        SingleInstance.relaunch()
    }

    // MARK: - Music drive

    /// The drive with the music can come and go: it is often mounted after this app started at login.
    private func observeVolumes() {
        for name in Self.volumeNotifications {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkMusicVolume() }
            }
        }
    }

    private func checkMusicVolume() {
        let path = musicPath
        guard !path.isEmpty else { return }
        Task { [weak self] in
            let missing = await Task.detached(priority: .utility) { MusicVolume.isMissing(for: path) }.value
            guard let self else { return }
            let cameBack = self.volumeMissing && !missing
            if missing != self.volumeMissing || (!missing && !self.isWatchingFolder) {
                self.volumeMissing = missing
                self.reconfigureWatcher()
            }
            if cameBack, self.autoStart {
                Log.info("Music drive is back — starting the pipeline", category: .audio)
                self.requestPipeline()
            }
        }
    }

    // MARK: - FSEvents Folder Watcher

    private func reconfigureWatcher() {
        guard watchMusicFolder, !musicPath.isEmpty else {
            folderWatcher?.stop()
            folderWatcher = nil
            isWatchingFolder = false
            return
        }
        if folderWatcher == nil {
            folderWatcher = FolderWatcher(debounceSeconds: 10) { [weak self] in
                Task { @MainActor in
                    guard let self, self.autoStart, !self.isPausedAll else { return }
                    Log.info("FSEvents detected music library change", category: .audio)
                    self.requestPipeline()
                }
            }
        }
        folderWatcher?.start(path: musicPath)
        isWatchingFolder = folderWatcher?.isRunning ?? false
    }

    // MARK: - Coordinated Pipelines

    /// Runs the disk pipeline sequentially (loudness → key → walk → identity → lyrics → attrs/tags/calibration)
    /// and network enrichment independently so the spinning drive is never thrashed.
    func runFullPipeline() {
        isPausedAll = false
        requestPipeline()
    }

    /// Starts the pipeline, or remembers to run it once more when it is still busy (also when it is winding down after
    /// a pause: two at the same time would skip each other's stages).
    private func requestPipeline() {
        guard !isPausedAll else { return }
        startNetworkEnrichmentPipeline()
        guard let store, !musicPath.isEmpty else { return }
        guard diskPipelineTask == nil, !isAnalyzing else { diskRerunRequested = true; return }
        let path = musicPath
        diskRerunRequested = false
        diskPipelineTask = Task { [weak self] in
            await self?.runDiskStages(store: store, path: path)
            self?.diskPipelineTask = nil
            self?.refresh()
            self?.runRequestedPipeline()
        }
    }

    private func runRequestedPipeline() {
        if diskRerunRequested { requestPipeline() }
    }

    private func runDiskStages(store: FeatureStore, path: String) async {
        if MusicVolume.isMissing(for: path) {
            volumeMissing = true
            status = LS("analyzer.status.volumeMissing")
            return
        }
        volumeMissing = false

        let fresh = await Task.detached(priority: .utility) { store.stats() }.value
        stats = fresh

        // Names first: the lookups wait for them (`awaitRepairedNames`), and the steps below can take days.
        if autoIdentity {
            await runIdentityStage(store: store)
            if Task.isCancelled || isPausedAll { return }
        }

        if autoLoudness, fresh.total > 0 {
            await runLoudnessStage(store: store)
            if Task.isCancelled || isPausedAll { return }
            await runKeyStage(store: store)
            if Task.isCancelled || isPausedAll { return }
        }

        await runWalkStage(store: store, path: path)
        if Task.isCancelled || isPausedAll { return }

        // Again, for the files that the walk found at a new place.
        if autoIdentity {
            await runIdentityStage(store: store)
            if Task.isCancelled || isPausedAll { return }
        }

        if autoLyrics {
            await runLyricsStage(store: store)
            if Task.isCancelled || isPausedAll { return }
        }

        if await awaitCLAP() != nil {
            await runAttributeBackfillStage(store: store)
            if Task.isCancelled || isPausedAll { return }
            await runTagStage(store: store)
            if Task.isCancelled || isPausedAll { return }
        }

        startCalibration()
        startNetworkEnrichmentPipeline()
    }

    func pauseAll() {
        isPausedAll = true
        diskRerunRequested = false
        networkRerunRequested = false
        // The tasks clear themselves once their current stage has stopped.
        diskPipelineTask?.cancel()
        networkPipelineTask?.cancel()
        walker?.cancel()
        loudnessBackfill?.cancel()
        keyBackfill?.cancel()
        identityBackfill?.cancel()
        lyricsBackfill?.cancel()
        tagger?.cancel()
        enricher?.cancel()
        deezerGenreEnricher?.cancel()
        popularityEnricher?.cancel()
        calibrationBackfill?.cancel()
        status = LS("analyzer.status.paused")
        publishStateSnapshot()
    }

    func resumeAll() {
        isPausedAll = false
        publishStateSnapshot()
        runFullPipeline()
    }

    func startAnalyze() {
        guard let store, !musicPath.isEmpty, !isAnalyzing else { return }
        isPausedAll = false
        let path = musicPath
        Task { [weak self] in
            await self?.runWalkStage(store: store, path: path)
            self?.runRequestedPipeline()
        }
    }

    func cancelAnalyze() { walker?.cancel() }

    func reanalyzeAll() {
        guard let store, !musicPath.isEmpty, !isAnalyzing else { return }
        isPausedAll = false
        Task { [weak self] in
            if let db = RoonClient.shared.database {
                try? await db.setSyncState(key: "local_feature_sync_at", value: "")
            }
            _ = await Task.detached(priority: .userInitiated) {
                AnalyzerIssues.shared.write("mark all for reanalysis") {
                    _ = try store.markAllForReanalysis()
                }
            }.value
            self?.runFullPipeline()
        }
    }

    private func runWalkStage(store: FeatureStore, path: String) async {
        guard !isAnalyzing else { return }
        isAnalyzing = true
        analyze = nil
        // A download that is running is worth the wait: without the model every file would be decoded twice.
        if case .downloading = clapLoadState { status = LS("analyzer.status.waitingForCLAP") }
        let loadedClap = await awaitCLAP(includingDownload: true)
        status = LS("analyzer.status.scanning")
        walkedWithoutCLAP = loadedClap == nil
        if loadedClap == nil {
            Log.info("Analysis starting without CLAP model (scalar-only).", category: .audio)
        }
        let w = LibraryWalker(
            store: store, concurrency: walkerConcurrency, clap: loadedClap,
            excerptSeconds: excerptSeconds, sampleRate: analysisSampleRate,
            minBpm: bpmMin, maxBpm: bpmMax, priorBpm: bpmPrior
        )
        walker = w
        // Paused while the model was loading: `pauseAll` had no walker to cancel yet.
        guard !isPausedAll else {
            walker = nil
            isAnalyzing = false
            return
        }
        let (ok, failed, missing) = await Task.detached(priority: .utility) {
            let result = await w.run(musicDir: path) { p in
                Task { @MainActor [weak self] in self?.analyze = p }
            }
            return (result.analyzed, result.failed, MusicVolume.isMissing(for: path))
        }.value
        walker = nil
        isAnalyzing = false
        volumeMissing = missing
        refresh()
        refreshUnreadableFiles()
        if restartWalkWithCLAP {
            restartWalkWithCLAP = false
            if !missing, !isPausedAll, !Task.isCancelled {
                await runWalkStage(store: store, path: path)
                return
            }
        }
        // A round cut short by a missing drive doesn't count as today's round.
        if missing { status = LS("analyzer.status.volumeMissing"); return }
        lastWalkEnd = Date()
        if !isPausedAll { status = String(format: LS("analyzer.status.walkDone"), ok, failed, stats.total) }
    }

    /// A finished step takes its own line away; without this "Computing CLAP tags…" stood there for days.
    private func clearStatus(_ key: String.LocalizationValue) {
        if status == LS(key) { status = "" }
    }

    func startTag() {
        guard let store, !isTagging, stats.total > 0 else { return }
        Task { await runTagStage(store: store) }
    }

    func cancelTag() { tagger?.cancel() }

    private func runTagStage(store: FeatureStore) async {
        guard !isTagging else { return }
        guard let loadedClap = await awaitCLAP() else {
            status = LS("analyzer.status.clapNeededForTags")
            return
        }
        let needs = await Task.detached { !store.rowsNeedingClapTags(version: ClapTagVocabulary.version, limit: 1).isEmpty }.value
        guard needs else { return }
        isTagging = true
        tag = nil
        status = LS("analyzer.status.tagging")
        let t = ClapTagger(store: store, clap: loadedClap)
        tagger = t
        await Task.detached(priority: .utility) {
            await t.run { p in Task { @MainActor [weak self] in self?.tag = p } }
        }.value
        tagger = nil
        isTagging = false
        clearStatus("analyzer.status.tagging")
        refresh()
    }

    func startLoudness() {
        guard let store, !isLoudnessBackfilling, stats.total > 0 else { return }
        Task {
            await runLoudnessStage(store: store)
            if autoLoudness { await runKeyStage(store: store) }
        }
    }

    func cancelLoudness() {
        loudnessBackfill?.cancel()
        keyBackfill?.cancel()
    }

    private func runLoudnessStage(store: FeatureStore) async {
        guard !isLoudnessBackfilling else { return }
        let needs = await Task.detached { !store.tracksNeedingLoudness(limit: 1).isEmpty }.value
        guard needs else { return }
        isLoudnessBackfilling = true
        loudness = nil
        status = LS("analyzer.status.loudness")
        let b = LoudnessBackfill(store: store, excerptSeconds: excerptSeconds, sampleRate: analysisSampleRate)
        loudnessBackfill = b
        await Task.detached(priority: .utility) {
            await b.run { p in Task { @MainActor [weak self] in self?.loudness = p } }
        }.value
        loudnessBackfill = nil
        isLoudnessBackfilling = false
        clearStatus("analyzer.status.loudness")
        refresh()
    }

    private func runKeyStage(store: FeatureStore) async {
        guard !isKeyBackfilling, !isLoudnessBackfilling else { return }
        let needs = await Task.detached { !store.tracksNeedingKey(limit: 1).isEmpty }.value
        guard needs else { return }
        isKeyBackfilling = true
        keyProgress = nil
        status = LS("analyzer.status.keys")
        let b = KeyBackfill(store: store, sampleRate: analysisSampleRate)
        keyBackfill = b
        let attempted = await Task.detached(priority: .utility) {
            await b.run { p in Task { @MainActor [weak self] in self?.keyProgress = p } }
        }.value
        keyBackfill = nil
        isKeyBackfilling = false
        clearStatus("analyzer.status.keys")
        if attempted > 0 {
            Log.info("Key re-estimated for \(attempted) tracks (\(KeyAnalyzer.model)).", category: .audio)
            refresh()
        }
    }

    func startIdentity() {
        guard let store, !isIdentityBackfilling, stats.total > 0 else { return }
        Task { await runIdentityStage(store: store) }
    }

    func cancelIdentity() { identityBackfill?.cancel() }

    private func runIdentityStage(store: FeatureStore) async {
        guard !isIdentityBackfilling else { return }
        let needs = await Task.detached { !store.tracksNeedingIdentity(limit: 1).isEmpty }.value
        guard needs else { return }
        isIdentityBackfilling = true
        identity = nil
        status = LS("analyzer.status.identity")
        let b = IdentityBackfill(store: store)
        identityBackfill = b
        _ = await Task.detached(priority: .utility) {
            await b.run { p in Task { @MainActor [weak self] in self?.identity = p } }
        }.value
        identityBackfill = nil
        isIdentityBackfilling = false
        clearStatus("analyzer.status.identity")
        refresh()
    }

    func startLyrics() {
        guard let store, !isLyricsBackfilling, stats.total > 0 else { return }
        Task { await runLyricsStage(store: store) }
    }

    func cancelLyrics() { lyricsBackfill?.cancel() }

    private func runLyricsStage(store: FeatureStore) async {
        guard !isLyricsBackfilling else { return }
        let needs = await Task.detached { !store.tracksNeedingLyrics(limit: 1).isEmpty }.value
        guard needs else { return }
        isLyricsBackfilling = true
        lyrics = nil
        status = LS("analyzer.status.lyrics")
        let b = LyricsBackfill(store: store)
        lyricsBackfill = b
        _ = await Task.detached(priority: .utility) {
            await b.run { p in Task { @MainActor [weak self] in self?.lyrics = p } }
        }.value
        lyricsBackfill = nil
        isLyricsBackfilling = false
        clearStatus("analyzer.status.lyrics")
        refresh()
    }

    func startAttributeBackfill() {
        guard let store, !isBackfilling else { return }
        Task { await runAttributeBackfillStage(store: store) }
    }

    private func runAttributeBackfillStage(store: FeatureStore) async {
        guard !isBackfilling, let loadedClap = await awaitCLAP() else { return }
        let (missAttrs, missArousal) = await Task.detached {
            (store.missingAttributesCount(), store.attributesMissingKeyCount("arousal"))
        }.value
        guard missAttrs > 0 || missArousal > 0 else { return }
        isBackfilling = true
        status = LS("analyzer.status.attributes")
        let w = LibraryWalker(store: store, clap: loadedClap)
        await Task.detached(priority: .utility) {
            if missAttrs > 0 { _ = await w.backfillAttributes() }
            if missArousal > 0 { _ = await w.refreshAttributes(missingKey: "arousal") }
        }.value
        isBackfilling = false
        clearStatus("analyzer.status.attributes")
        refresh()
    }

    // MARK: - Network Enrichment Pipeline (MusicBrainz → Deezer Genres → Deezer Popularity)

    func startNetworkEnrichmentPipeline() {
        guard let store else { return }
        guard networkPipelineTask == nil else { networkRerunRequested = true; return }
        networkRerunRequested = false
        networkPipelineTask = Task { [weak self] in
            await self?.runNetworkStages(store: store)
            guard let self else { return }
            self.networkPipelineTask = nil
            if self.networkRerunRequested, !self.isPausedAll { self.startNetworkEnrichmentPipeline() }
        }
    }

    private func runNetworkStages(store: FeatureStore) async {
        let fresh = await Task.detached(priority: .utility) { store.stats() }.value
        stats = fresh
        guard fresh.total > 0 || !musicPath.isEmpty else { return }
        enrichmentIncomplete = false
        await awaitRepairedNames(store: store)
        if Task.isCancelled || isPausedAll { return }
        if autoEnrich { await runMBEnrichStage(store: store) }
        if Task.isCancelled || isPausedAll { return }
        if autoDeezerGenre { await runDeezerGenreStage(store: store) }
        if Task.isCancelled || isPausedAll { return }
        if autoPopularity { await runPopularityStage(store: store) }
    }

    /// After an update that reads the names in the files again, a lookup has to wait for the right name. Only while the
    /// disk pipeline is busy: without it (no drive, no folder) nothing is going to change the names.
    private func awaitRepairedNames(store: FeatureStore) async {
        while autoIdentity, diskPipelineTask != nil, !isPausedAll, !Task.isCancelled {
            let waiting = await Task.detached(priority: .utility) { !store.tracksNeedingIdentity(limit: 1).isEmpty }.value
            guard waiting else { return }
            try? await Task.sleep(for: .seconds(10))
        }
    }

    func startEnrich() {
        guard let store, !isEnriching else { return }
        Task { await runMBEnrichStage(store: store) }
    }

    func cancelEnrich() { enricher?.cancel() }

    private func runMBEnrichStage(store: FeatureStore) async {
        guard !isEnriching else { return }
        isEnriching = true
        enrich = nil
        let e = GenreEnricher(store: store, client: .shared)
        enricher = e
        let complete = await Task.detached(priority: .utility) {
            await e.run { p in Task { @MainActor [weak self] in self?.enrich = p } }
        }.value
        if !complete { enrichmentIncomplete = true }
        enricher = nil
        isEnriching = false
        refresh()
    }

    func startDeezerGenre() {
        guard let store, !isDeezerGenreEnriching else { return }
        Task { await runDeezerGenreStage(store: store) }
    }

    func cancelDeezerGenre() { deezerGenreEnricher?.cancel() }

    private func runDeezerGenreStage(store: FeatureStore) async {
        guard !isDeezerGenreEnriching else { return }
        isDeezerGenreEnriching = true
        deezerGenre = nil
        let e = DeezerGenreEnricher(store: store)
        deezerGenreEnricher = e
        let complete = await Task.detached(priority: .utility) {
            await e.run { p in Task { @MainActor [weak self] in self?.deezerGenre = p } }
        }.value
        if !complete { enrichmentIncomplete = true }
        deezerGenreEnricher = nil
        isDeezerGenreEnriching = false
        refresh()
    }

    func startPopularity() {
        guard let store, !isPopularityEnriching else { return }
        Task { await runPopularityStage(store: store) }
    }

    func cancelPopularity() { popularityEnricher?.cancel() }

    private func runPopularityStage(store: FeatureStore) async {
        guard !isPopularityEnriching else { return }
        isPopularityEnriching = true
        popularity = nil
        let e = PopularityEnricher(store: store, client: .shared)
        popularityEnricher = e
        let complete = await Task.detached(priority: .utility) {
            await e.run { p in Task { @MainActor [weak self] in self?.popularity = p } }
        }.value
        if !complete { enrichmentIncomplete = true }
        popularityEnricher = nil
        isPopularityEnriching = false
        refresh()
    }

    // MARK: - Calibration & Upkeep

    func startCalibration() {
        guard let store, !isCalibrating else { return }
        isCalibrating = true
        let b = CalibrationBackfill(store: store)
        calibrationBackfill = b
        Task { [weak self] in
            let outcome = await Task.detached(priority: .utility) {
                await b.run { p in Task { @MainActor [weak self] in self?.calibration = p } }
            }.value
            guard let self else { return }
            self.calibrationBackfill = nil
            self.isCalibrating = false
            if let error = outcome.error {
                Log.error("Calibration \(outcome.version ?? "?") failed: \(error)", category: .audio)
            } else if outcome.updated > 0 {
                Log.info("Calibration \(outcome.version ?? "?"): \(outcome.updated) tracks updated.", category: .audio)
                self.refresh()
            }
        }
    }

    func autoCalibrationLoop() {
        guard calibrationLoop == nil, store != nil else { return }
        calibrationLoop = Task { [weak self] in
            while !Task.isCancelled {
                self?.startCalibration()
                try? await Task.sleep(for: .seconds(30 * 60))
            }
        }
    }

    func autoUpkeepLoop() {
        guard upkeepLoop == nil, let store else { return }
        let backups = backupDirectory
        upkeepLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
                guard let self, !Task.isCancelled else { return }
                self.refresh()
                self.checkMusicVolume()   // for a drive whose notification was missed
                if self.enrichmentIncomplete, !self.isPausedAll { self.startNetworkEnrichmentPipeline() }
                guard !self.isAnalyzing, !self.isLoudnessBackfilling, !self.isKeyBackfilling else { continue }
                await Task.detached(priority: .background) {
                    do {
                        if let path = try AnalyzerBackup.runIfDue(store: store, directory: backups) {
                            Log.info("Weekly analyzer.db backup created: \(path)", category: .audio)
                        }
                    } catch {
                        AnalyzerIssues.shared.record("backup", "\(error)")
                    }
                }.value
                // No finished round yet counts as due: the drive was missing when the app started.
                let due = self.lastWalkEnd.map { Date().timeIntervalSince($0) >= 86_400 } ?? true
                if due, self.diskPipelineTask == nil, !self.isPausedAll, self.autoStart, !self.musicPath.isEmpty,
                   !MusicVolume.isMissing(for: self.musicPath) {
                    self.requestPipeline()
                }
            }
        }
    }

    // MARK: - CLAP Model Loading & One-Click Download

    private func awaitCLAP(includingDownload: Bool = false) async -> CLAPModel? {
        loadCLAPIfNeeded()
        while !Task.isCancelled, !isPausedAll {
            switch clapLoadState {
            case .loading: break
            case .downloading where includingDownload: break
            default: return clap
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return clap
    }

    func loadCLAPIfNeeded(forceReload: Bool = false) {
        if !forceReload {
            switch clapLoadState {
            case .loading, .downloading, .ready: return
            case .idle, .missing, .failed: break
            }
        }
        let customURL = clapModelDir.isEmpty ? nil : URL(fileURLWithPath: clapModelDir)
        guard CLAPModel.resourceDir(customDir: customURL) != nil else {
            clapLoadState = .missing
            clap = nil
            setSharedCLAP(nil)
            server?.attachCLAP(nil)
            return
        }
        clapLoadState = .loading
        Task { [weak self] in
            let loaded = await Task.detached(priority: .utility) { CLAPModel.load(from: customURL) }.value
            guard let self else { return }
            self.clap = loaded
            self.setSharedCLAP(loaded)
            self.server?.attachCLAP(loaded)
            if let loaded {
                Task { await SonicFit.shared.register(ClapSonicFit(clap: loaded)) }
                self.clapLoadState = .ready(modelVersion: loaded.modelVersion, canEmbedText: loaded.canEmbedText)
                if self.walkedWithoutCLAP, self.isAnalyzing, let walker = self.walker {
                    // Waiting for the end would take days and then read every song a second time.
                    self.walkedWithoutCLAP = false
                    self.restartWalkWithCLAP = true
                    walker.cancel()
                } else if self.walkedWithoutCLAP, self.autoStart {
                    self.walkedWithoutCLAP = false
                    self.requestPipeline()
                }
            } else {
                self.clapLoadState = .failed(LS("analyzer.clap.loadFailed"))
            }
        }
    }

    func selectCLAPFolder(_ url: URL) {
        clapModelDir = url.path
        loadCLAPIfNeeded(forceReload: true)
    }

    private var clapDownload: Task<Void, Never>?

    func downloadCLAPModel() {
        if case .downloading = clapLoadState { return }
        clapLoadState = .downloading(0)
        status = LS("analyzer.clap.searching")
        clapDownload = Task { [weak self] in
            do {
                guard let release = try await CLAPModelDownloader.fetchLatestRelease() else {
                    guard let self else { return }
                    self.clapLoadState = .failed(LS("analyzer.clap.noRelease"))
                    self.status = ""
                    return
                }
                try await CLAPModelDownloader.downloadAndInstall(release) { progress in
                    Task { @MainActor [weak self] in
                        self?.clapLoadState = .downloading(progress)
                    }
                }
                guard let self else { return }
                self.clapModelDir = ""
                self.status = String(format: LS("analyzer.clap.installed"), release.version)
                self.loadCLAPIfNeeded(forceReload: true)
            } catch {
                guard let self else { return }
                if Task.isCancelled {
                    self.clapLoadState = .missing
                    self.status = ""
                    return
                }
                Log.error("Sound model download failed: \(error)", category: .audio)
                if case CLAPModelDownloader.DownloadError.notEnoughSpace(let needed) = error {
                    self.clapLoadState = .failed(String(format: LS("analyzer.clap.noSpace"), AnalyzerFormatters.bytes(needed)))
                } else {
                    self.clapLoadState = .failed(LS("analyzer.clap.downloadFailed"))
                }
                self.status = ""
            }
        }
    }

    /// For the pictures in the docs only.
    func showDemoCLAP(_ state: CLAPLoadState) {
        if isDemoMode { clapLoadState = state }
    }

    func cancelCLAPDownload() { clapDownload?.cancel() }

    // MARK: - Maintenance & Dataset

    private func applyLaunchAtLogin(_ on: Bool) {
        guard #available(macOS 13.0, *) else { return }
        func isRegistered() -> Bool { [.enabled, .requiresApproval].contains(SMAppService.mainApp.status) }
        // Putting the switch back below calls this again; then there is nothing left to do.
        guard on != isRegistered() else { return }
        if on, FileManager.default.fileExists(atPath: SingleInstance.launchAgentPlistURL.path) {
            maintenanceStatus = String(format: LS("analyzer.maintenance.launchAgentActive"), SingleInstance.launchAgentLabel)
            launchAtLogin = false
            return
        }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            maintenanceStatus = error.localizedDescription
        }
        if isRegistered() != on { launchAtLogin = !on }
    }

    func backupDatabase() {
        guard let store else { return }
        maintenanceStatus = LS("analyzer.maintenance.backingUp")
        let src = store.databasePath
        let stamp = Date().ISO8601Format().replacingOccurrences(of: ":", with: "-")
        let dst = (src as NSString).deletingLastPathComponent + "/backups/analyzer-manual-\(stamp).db"
        Task { [weak self] in
            let msg = await Task.detached(priority: .utility) { () -> String in
                do {
                    let dir = (dst as NSString).deletingLastPathComponent
                    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                    try store.backup(toPath: dst)
                    return String(format: LS("analyzer.maintenance.backupDone"), (dst as NSString).lastPathComponent)
                } catch {
                    return String(format: LS("analyzer.maintenance.backupFailed"), error.localizedDescription)
                }
            }.value
            self?.maintenanceStatus = msg
        }
    }

    func vacuumDatabase() {
        guard let store else { return }
        maintenanceStatus = LS("analyzer.maintenance.vacuuming")
        Task { [weak self] in
            let msg = await Task.detached(priority: .utility) { () -> String in
                do {
                    try store.vacuum()
                    return LS("analyzer.maintenance.vacuumDone")
                } catch {
                    return String(format: LS("analyzer.maintenance.vacuumFailed"), error.localizedDescription)
                }
            }.value
            guard let self else { return }
            self.maintenanceStatus = msg
            self.refresh()
        }
    }

    // MARK: - HTTP Server & Direct In-Process Sync

    func startServingIfNeeded() {
        if !isServing { toggleServe() }
    }

    func toggleServe() {
        if isServing {
            revisionRefreshTask?.cancel()
            revisionRefreshTask = nil
            server?.stop()
            server = nil
            isServing = false
            return
        }
        guard let store, let p = UInt16(port) else { return }
        let s = HTTPServer(
            port: p,
            store: store,
            clap: clap,
            token: LibraryShareServer.currentToken(),
            isApprovedToken: { LibraryShareServer.isApprovedDevice($0) },
            isTrustedPeer: { TrustedNetwork.isTrusted($0) }
        )
        do {
            try s.start()
            server = s
            isServing = true
            RoonClient.shared.analyzerURL = "http://127.0.0.1:\(p)"
            publishFeatureRevision()
            startRevisionRefresh()
        } catch {
            status = error.localizedDescription
            AnalyzerIssues.shared.record("http", "server start failed on :\(p): \(error.localizedDescription)")
        }
    }

    private func registerLocalFeatureSync() {
        guard let store else { return }
        nonisolated(unsafe) let storeRef = store
        RoonClient.shared.localFeatureSyncHandler = { db in
            await Self.performLocalFeatureSync(store: storeRef, database: db)
        }
    }

    private func registerUnifiedBridgeAndJobs() {
        guard !isDemoMode, let store else { return }
        nonisolated(unsafe) let storeRef = store
        let bridge = AnalyzerBridge(
            textEmbed: { [weak self] query in
                guard let model = self?.currentCLAP() else { return nil }
                return try? model.textEmbedding(query)
            },
            audioEmbed: { [weak self] data, ext in
                guard let model = self?.currentCLAP(), !data.isEmpty else { return nil }
                let safeExt = ext.filter { $0.isLetter || $0.isNumber }.lowercased()
                let fileExt = safeExt.isEmpty ? "m4a" : safeExt
                let tmp = FileManager.default.temporaryDirectory
                    .appendingPathComponent("roonsage-listen-\(UUID().uuidString).\(fileExt)")
                defer { try? FileManager.default.removeItem(at: tmp) }
                do {
                    try data.write(to: tmp, options: .atomic)
                    return try model.embed(url: tmp)
                } catch {
                    return nil
                }
            },
            audioFilePath: { matchKey in
                storeRef.filePath(forMatchKey: matchKey)
            },
            artworkData: { matchKey, size in
                ArtworkProvider.artwork(matchKey: matchKey, maxPixel: size, store: storeRef).map { ($0.data, $0.contentType) }
            },
            transcodeAudio: { sourcePath, format, bitrate in
                guard let codec = AudioTranscoder.Codec(rawValue: format),
                      AudioTranscoder.shouldTranscode(sourcePath: sourcePath, requestedKbps: bitrate),
                      let result = await AudioTranscoder.shared.transcoded(
                          sourcePath: sourcePath, kbps: bitrate, codec: codec) else {
                    return nil
                }
                return (url: result.url, contentType: result.codec.contentType)
            },
            analyzerHealth: { [weak self] in
                let st = storeRef.stats(maxAge: 30)
                let clapReady = self?.currentCLAP() != nil
                return [
                    "status": "ok",
                    "total": st.total,
                    "embedded": st.embedded,
                    "clap_ready": clapReady,
                    "tagged": st.tagged,
                    "loudness": st.loudness,
                ]
            },
            analyzerProgress: { [weak self] in
                let kp = storeRef.keyProgressCounts()
                let snap = self?.stateSnapshotBox.withLock { $0 } ?? (paused: false, activeStages: [])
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
                    "is_paused": snap.paused,
                    "active_stages": snap.activeStages,
                ]
            },
            analyzerUnreadable: {
                storeRef.unreadableFiles(limit: 1000).map { f in
                    [
                        "path": f.path,
                        "last_error": f.lastError as Any? ?? NSNull(),
                        "attempts": f.attempts,
                        "last_at": f.lastAt,
                    ] as [String: Any]
                }
            },
            setAnalyzerPaused: { [weak self] pause in
                await MainActor.run {
                    guard let self else { return false }
                    self.autoPausedForMemory = false
                    if pause { self.pauseAll() } else { self.resumeAll() }
                    return self.isPausedAll
                }
            },
            analyzerDiagnostics: {
                AnalyzerDiagnostics.shared.exportJSON(pretty: false)
            },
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
                await MainActor.run {
                    guard let self else { return ["available": false] }
                    return self.webOverviewSnapshot()
                }
            },
            analyzerAction: { [weak self] action, payload in
                await MainActor.run {
                    guard let self else { return ["ok": false, "error": "Analyzer unavailable"] }
                    return self.performWebAction(action, payload: payload)
                }
            },
            measureEnding: { [weak self] matchKey in
                if self?.stateSnapshotBox.withLock({ $0.paused }) ?? true { return .unavailable }
                return await EndingListener.measure(storeRef.filePath(forMatchKey: matchKey))
            },
            webAppRootURL: WebAppBundle.rootURL
        )
        RoonClient.shared.configureUnifiedServer(bridge: bridge)

        // Register periodic unified intelligence jobs on TaskScheduler (respects persisted last_execution).
        let tasteModel = TasteModelV2()
        let discoveryEngine = DiscoveryCornerEngine()
        let mixScheduler = MixScheduler()
        let lbRecs = ListenBrainzRecs()
        let lbListens = ListenBrainzListens()

        ListeningRoomJobs.register()
        Task {
            await TaskScheduler.shared.register(
                name: "unified-mix-scheduler",
                title: "Geplande mixen uitvoeren",
                interval: 60,
                initialDelay: 45
            ) {
                guard let db = await MainActor.run(body: { RoonClient.shared.database }) else { return .skipped }
                let router = await MainActor.run { RoonClient.shared.unifiedRouter }
                let plex = await UnifiedAPIRouter.currentPlexClient()
                let ran = await (router?.mixScheduler ?? mixScheduler).runDue(
                    database: db,
                    tasteModel: router?.tasteModel ?? tasteModel,
                    discoveryEngine: router?.discoveryEngine ?? discoveryEngine,
                    plexClient: plex,
                    runLog: router?.runLog ?? .shared,
                    textEmbed: router?.bridge.textEmbed
                )
                return ran > 0 ? .completed : .skipped
            }

            await TaskScheduler.shared.register(
                name: "unified-taste-v2-refresh",
                title: "Smaakmodel v2 bijwerken",
                interval: 6 * 3600,
                initialDelay: 120
            ) {
                guard let db = await MainActor.run(body: { RoonClient.shared.database }) else { return .skipped }
                let router = await MainActor.run { RoonClient.shared.unifiedRouter }
                _ = await (router?.tasteModel ?? tasteModel).ranks(database: db, forceRetrain: true)
                return .completed
            }

            await TaskScheduler.shared.register(
                name: "unified-listenbrainz-listens",
                title: "Luistergeschiedenis van ListenBrainz ophalen",
                interval: 3600,
                initialDelay: 90
            ) {
                let defaults = UserDefaults.standard
                let username = (defaults.string(forKey: "listenbrainz_user") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !username.isEmpty,
                      let db = await MainActor.run(body: { RoonClient.shared.database }) else { return .skipped }
                do {
                    try await lbListens.sync(username: username, database: db)
                    defaults.set(ISO8601DateFormatter().string(from: Date()), forKey: "listenbrainz_listens_synced_at")
                    defaults.removeObject(forKey: "listenbrainz_listens_error")
                    return .completed
                } catch {
                    defaults.set(error.localizedDescription, forKey: "listenbrainz_listens_error")
                    return .failed(error.localizedDescription)
                }
            }

            await TaskScheduler.shared.register(
                name: "unified-listenbrainz-recs",
                title: "ListenBrainz-aanbevelingen ophalen",
                interval: 24 * 3600,
                initialDelay: 180
            ) {
                let username = (UserDefaults.standard.string(forKey: "listenbrainz_user") ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !username.isEmpty,
                      let db = await MainActor.run(body: { RoonClient.shared.database }) else { return .skipped }
                let router = await MainActor.run { RoonClient.shared.unifiedRouter }
                let result = await (router?.lbRecs ?? lbRecs).refresh(username: username, database: db)
                return result.error == nil ? .completed : .failed(result.error ?? "LB refresh failed", retryAfter: 3600)
            }

            await TaskScheduler.shared.register(
                name: "unified-moods-and-calibration",
                title: "Plex-moods synchroniseren & kalibreren",
                interval: 24 * 3600,
                initialDelay: 240
            ) {
                guard let db = await MainActor.run(body: { RoonClient.shared.database }) else { return .skipped }
                if let plex = await UnifiedAPIRouter.currentPlexClient(),
                   let section = try? await plex.musicSection(),
                   let tags = try? await plex.moodTags(inSection: section.key) {
                    var pairs: [(trackID: String, mood: String)] = []
                    for tag in tags {
                        let keys = (try? await plex.trackRatingKeys(inSection: section.key, moodID: tag.id)) ?? []
                        for k in keys { pairs.append(("plex::\(k)", tag.title)) }
                    }
                    if !pairs.isEmpty { try? await db.replacePlexMoods(pairs) }
                }
                let moods = await db.plexMoodsByMatchKey()
                let report = await CalibrationTrainer.trainAndApply(store: storeRef, moodsByMatchKey: moods)
                if let version = report.version {
                    try? await db.saveCalibrationState(
                        version: version,
                        energyCVAUC: report.energyCVAUC,
                        valenceCVAUC: report.valenceCVAUC,
                        labelledCount: report.energyLabelled
                    )
                }
                return report.error == nil ? .completed : .failed(report.error ?? "Calibration failed", retryAfter: 3600)
            }
        }
    }

    private nonisolated static func recordSyncError(_ step: String, _ error: Error) {
        Log.error("Local feature sync \(step) failed: \(error)", category: .sync)
        AnalyzerIssues.shared.record("sync", "\(step): \(error.localizedDescription)")
    }

    private nonisolated static func performLocalFeatureSync(store: FeatureStore, database db: DatabaseManager) async -> DatabaseManager.AudioFeatureDiagnostic? {
        let startedAt = ContinuousClock.now
        var hadError = false
        let existingCount = (try? await db.audioFeatureCount()) ?? 0
        let storedCursor = (try? db.syncStateValue(forKey: "local_feature_sync_at"))
        let since: String? = (existingCount > 0 && !(storedCursor ?? "").isEmpty) ? storedCursor : nil

        let diag = await Task.detached(priority: .utility) { () -> (DatabaseManager.AudioFeatureDiagnostic?, Bool, String?) in
            var failed = false
            var (exports, taxonomy, maxUpdatedAt) = store.exportForLocalSync(since: since)
            var features: [DatabaseManager.AudioFeatureRow] = []
            var identities: [DatabaseManager.FeatureIdentity] = []
            var years: [(matchKey: String, year: Int)] = []
            var genres: [(matchKey: String, genres: [String])] = []
            var deezerGenres: [(matchKey: String, genres: [String])] = []
            var localRows: [DatabaseManager.LocalTrackRow] = []
            features.reserveCapacity(exports.count)
            identities.reserveCapacity(exports.count)
            localRows.reserveCapacity(exports.count)

            for item in exports {
                features.append(DatabaseManager.AudioFeatureRow(
                    matchKey: item.matchKey,
                    bpm: item.bpm,
                    camelot: item.camelot,
                    keyRoot: item.keyRoot,
                    keyMode: item.keyMode,
                    energy: item.energy,
                    duration: item.duration,
                    tags: item.tags,
                    moods: item.moods,
                    bpmConfidence: item.bpmConfidence,
                    attributes: item.attributes,
                    popularity: item.popularity,
                    loudness: item.loudness,
                    isrc: item.isrc,
                    recordingMbid: item.recordingMBID,
                    deezerBpm: item.deezerBPM,
                    albumUpc: item.albumUPC,
                    label: item.label,
                    releaseDate: item.releaseDate,
                    explicit: item.explicit,
                    tagsModel: item.tagsModel
                ))
                identities.append(DatabaseManager.FeatureIdentity(
                    matchKey: item.matchKey, artist: item.artist, title: item.title
                ))
                if let y = item.year { years.append((item.matchKey, y)) }
                if !item.mbGenres.isEmpty { genres.append((item.matchKey, item.mbGenres)) }
                if !item.deezerGenres.isEmpty { deezerGenres.append((item.matchKey, item.deezerGenres)) }
                if let title = item.title, !title.isEmpty {
                    localRows.append(DatabaseManager.LocalTrackRow(
                        matchKey: item.matchKey,
                        artist: item.artist.flatMap { $0.isEmpty ? nil : $0 },
                        title: title,
                        album: item.album.flatMap { $0.isEmpty ? nil : $0 },
                        year: item.year
                    ))
                }
            }
            exports.removeAll()

            if !features.isEmpty {
                do { try await db.upsertAudioFeatures(features) } catch { recordSyncError("upsertAudioFeatures", error); failed = true }
                features.removeAll()
            }

            // By file first: that is certain, the names below are a guess.
            nonisolated(unsafe) let files = store
            do { _ = try await db.linkTracksByFile { files.matchKeys(forPaths: $0) } } catch { recordSyncError("linkTracksByFile", error); failed = true }

            // Also without new analyses: no answer at all reads as a failed sync, which is tried again every five minutes.
            var d: DatabaseManager.AudioFeatureDiagnostic?
            do { d = try await db.reconcileFeatureMatches(identities, apply: true) } catch { recordSyncError("reconcileFeatureMatches", error); failed = true }
            identities.removeAll()

            if !localRows.isEmpty {
                do { _ = try await db.ingestLocalTracks(localRows) } catch { recordSyncError("ingestLocalTracks", error); failed = true }
                localRows.removeAll()
            }

            if !years.isEmpty {
                do { _ = try await db.applyTrackYears(years) } catch { recordSyncError("applyTrackYears", error); failed = true }
                years.removeAll()
            }

            if !genres.isEmpty {
                do { _ = try await db.upsertMBGenres(genres) } catch { recordSyncError("upsertMBGenres", error); failed = true }
                genres.removeAll()
            }

            if !deezerGenres.isEmpty {
                do { _ = try await db.upsertDeezerGenres(deezerGenres) } catch { recordSyncError("upsertDeezerGenres", error); failed = true }
                deezerGenres.removeAll()
            }

            if !taxonomy.isEmpty {
                do { try await db.upsertGenreTaxonomy(taxonomy) } catch { recordSyncError("upsertGenreTaxonomy", error); failed = true }
                taxonomy.removeAll()
            }
            return (d, failed, maxUpdatedAt)
        }.value
        hadError = diag.1

        var cursor: Int64 = 0
        while true {
            let currentCursor = cursor
            nonisolated(unsafe) let s = store
            do {
                let page = try await Task.detached(priority: .utility, operation: {
                    try s.readEmbeddingBatch(afterRowid: currentCursor, since: since, limit: 2000)
                }).value
                guard !page.items.isEmpty else { break }
                cursor = page.lastRowid
                _ = try await db.applyEmbeddingsBatch(page.items)
            } catch {
                recordSyncError("embeddingsBatch(cursor=\(currentCursor))", error)
                hadError = true
                break
            }
        }

        if !hadError, let nextCursor = diag.2, !nextCursor.isEmpty {
            try? await db.setSyncState(key: "local_feature_sync_at", value: nextCursor)
        }

        _ = malloc_zone_pressure_relief(nil, 0)
        let elapsed = startedAt.duration(to: .now)
        let ms = Double(elapsed.components.seconds) * 1_000.0 + Double(elapsed.components.attoseconds) / 1e15
        AnalyzerDiagnostics.shared.recordDuration(category: "sync", operation: "local_feature_sync", durationMs: ms, isError: hadError)
        return diag.0
    }

    private func publishFeatureRevision() {
        guard isServing, let store else { return }
        Task.detached(priority: .utility) {
            let sig = store.contentSignature()
            guard sig != FeatureStore.unreadableSignature else { return }
            await MainActor.run {
                if RoonClient.shared.featuresRevision != sig {
                    RoonClient.shared.featuresRevision = sig
                }
            }
        }
    }

    private func startRevisionRefresh() {
        revisionRefreshTask?.cancel()
        revisionRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard let self, !Task.isCancelled else { return }
                self.publishFeatureRevision()
                self.issues = AnalyzerIssues.shared.snapshot()
                let mem = Self.currentMemoryFootprintMB()
                self.memoryUsageMB = mem
                self.evaluateMemoryPressure(currentMB: mem, critical: false)
                let activeWorkers = self.activeStageNames().count
                let cache = await self.server?.cacheStats() ?? (entries: 0, bytes: 0, hits: 0, misses: 0, coalesced: 0)
                if let store = self.store {
                    let (wal, dbBytes) = await Task.detached(priority: .utility) {
                        let w = store.walSizeBytes()
                        if w >= AnalyzerDiagnostics.largeWALWarningBytes {
                            _ = store.checkpointWAL()
                        }
                        return (store.walSizeBytes(), store.databaseSizeBytes())
                    }.value
                    AnalyzerDiagnostics.shared.recordResourceSample(
                        memoryMB: mem, walBytes: wal, dbBytes: dbBytes,
                        cacheEntries: cache.entries, cacheBytes: cache.bytes,
                        cacheHits: cache.hits, cacheMisses: cache.misses,
                        cacheCoalesced: cache.coalesced, activeWorkers: activeWorkers
                    )
                }
                self.updateStageTelemetry()
                _ = AnalyzerDiagnostics.shared.checkStalledStages()
                self.diagnostics = AnalyzerDiagnostics.shared.snapshot()
            }
        }
    }

    private func updateStageTelemetry() {
        publishStateSnapshot()
        let d = AnalyzerDiagnostics.shared
        d.updateStageProgress(stage: "audio", done: analyze?.scanned ?? 0, active: isAnalyzing)
        d.updateStageProgress(stage: "loudness", done: loudness?.done ?? 0, active: isLoudnessBackfilling)
        d.updateStageProgress(stage: "keys", done: keyProgress?.done ?? 0, active: isKeyBackfilling)
        d.updateStageProgress(stage: "identity", done: identity?.checked ?? 0, active: isIdentityBackfilling)
        d.updateStageProgress(stage: "lyrics", done: lyrics?.checked ?? 0, active: isLyricsBackfilling)
        d.updateStageProgress(stage: "tags", done: tag?.tagged ?? 0, active: isTagging)
        d.updateStageProgress(stage: "mb_genres", done: (enrich?.checked ?? 0) + (enrich?.albums ?? 0), active: isEnriching)
        d.updateStageProgress(stage: "deezer_genres", done: deezerGenre?.checked ?? 0, active: isDeezerGenreEnriching)
        d.updateStageProgress(stage: "popularity", done: popularity?.checked ?? 0, active: isPopularityEnriching)
    }

    // MARK: - Self-regulating Memory Pressure Guard

    private func registerMemoryPressureMonitor() {
        guard memoryPressureSource == nil else { return }
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        src.setEventHandler { [weak self] in
            guard let self else { return }
            let event = src.data
            let isCritical = event.contains(.critical)
            let mem = Self.currentMemoryFootprintMB()
            Task { @MainActor in
                self.memoryUsageMB = mem
                self.evaluateMemoryPressure(currentMB: mem, critical: isCritical)
            }
        }
        memoryPressureSource = src
        src.resume()
    }

    private func evaluateMemoryPressure(currentMB mem: Int, critical: Bool) {
        if critical || mem >= Self.hardMemoryPauseMB {
            server?.clearCaches()
            URLCache.shared.removeAllCachedResponses()
            Task { await RoonClient.shared.clearSonicCache() }
            if !isAnalyzing && !isTagging && clap != nil {
                server?.attachCLAP(nil)
                setSharedCLAP(nil)
                clap = nil
                clapLoadState = .idle
                Log.info("memory guard: unloaded idle CLAP model at \(mem) MB", category: .audio)
            }
            _ = malloc_zone_pressure_relief(nil, 0)
            if !isPausedAll {
                pauseAll()
                autoPausedForMemory = true
                Log.warning("memory_self_throttled: paused workers at \(mem) MB (critical=\(critical))", category: .audio)
                AnalyzerIssues.shared.record("memory_self_throttled", "paused workers at \(mem) MB")
                Task { await PlaybackEventHub.shared.publish(event: "analyzer", payload: ["paused": true, "memoryMB": mem, "reason": "memory_self_throttled"]) }
            }
        } else if mem >= Self.softMemoryEvictMB {
            server?.clearCaches()
            URLCache.shared.removeAllCachedResponses()
            Task { await RoonClient.shared.clearSonicCache() }
            _ = malloc_zone_pressure_relief(nil, 0)
            Log.info("memory guard: evicted caches at \(mem) MB", category: .audio)
        } else if autoPausedForMemory, mem < Self.memoryResumeMB {
            autoPausedForMemory = false
            resumeAll()
            Log.info("memory guard: resumed workers at \(mem) MB", category: .audio)
            Task { await PlaybackEventHub.shared.publish(event: "analyzer", payload: ["paused": false, "memoryMB": mem]) }
        }
    }

    // MARK: - Diagnostics Helpers

    static func currentMemoryFootprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
        let kerr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0 }
        return Int(info.phys_footprint / (1024 * 1024))
    }

    static func detectLocalIPv4Addresses() -> [String] {
        var addrs: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: ifa.ifa_name)
            guard name != "lo0" else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count),
                           nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: host)
                if !ip.hasPrefix("169.254."), !addrs.contains(ip) {
                    addrs.append(ip)
                }
            }
        }
        return addrs.sorted()
    }

    // MARK: - Unified WebApp Analyzer Overview & Actions

    func webOverviewSnapshot() -> [String: Any] {
        let clapInfo: [String: Any] = {
            switch clapLoadState {
            case .idle:
                return ["state": "idle", "ready": false, "can_embed_text": false]
            case .loading:
                return ["state": "loading", "ready": false, "can_embed_text": false]
            case .downloading(let progress):
                return ["state": "downloading", "ready": false, "can_embed_text": false, "download_progress": progress]
            case .ready(let version, let canText):
                return ["state": "ready", "ready": true, "version": version, "can_embed_text": canText]
            case .missing:
                return ["state": "missing", "ready": false, "can_embed_text": false]
            case .failed(let message):
                return ["state": "failed", "ready": false, "can_embed_text": false, "error": message]
            }
        }()

        let walkDone = isAnalyzing ? (analyze.map { $0.done + $0.failed } ?? 0) : stats.total
        let walkTotal = isAnalyzing ? (analyze?.total ?? stats.total) : stats.total
        let walkSubtitle: String = {
            if isAnalyzing, let p = analyze { return AnalyzerFormatters.walk(p) }
            return ""
        }()

        let attrsTotal = stats.embedded
        let attrsDone = max(0, stats.embedded - stats.missingAttributes)

        let stages: [[String: Any]] = [
            [
                "id": "audio", "done": walkDone, "total": walkTotal,
                "active": isAnalyzing, "runnable": true,
                "disabled": musicPath.isEmpty, "detail": walkSubtitle,
                "rate": isAnalyzing ? (analyze?.rate ?? 0) : 0,
                "eta_seconds": isAnalyzing ? (analyze?.etaSeconds ?? 0) : 0,
                "failed": isAnalyzing ? (analyze?.failed ?? 0) : 0,
            ],
            [
                // Rows on the older model are files that are gone or have a twin, not work that is waiting.
                "id": "embeddings", "done": stats.embedded, "newest": stats.clapV3, "total": stats.total,
                "active": isAnalyzing && clapReady, "runnable": false, "disabled": !clapReady,
            ],
            [
                "id": "loudness", "done": stats.loudness, "total": stats.total,
                "active": isLoudnessBackfilling, "runnable": true,
                "disabled": stats.total == 0, "auto_key": "auto_loudness", "auto_enabled": autoLoudness,
            ],
            [
                "id": "keys", "done": stats.currentKey, "total": stats.total,
                "active": isKeyBackfilling, "runnable": false, "disabled": stats.total == 0,
            ],
            [
                "id": "attributes", "done": attrsDone, "total": attrsTotal,
                "active": isBackfilling, "runnable": true,
                "disabled": !clapReady || isBackfilling || stats.missingAttributes == 0,
            ],
            [
                "id": "tags", "done": stats.clapTagged, "total": stats.embedded,
                "active": isTagging, "runnable": true,
                "disabled": !clapReady || stats.embedded == 0,
            ],
            [
                "id": "identity", "done": stats.hardIdentity, "total": stats.total,
                "active": isIdentityBackfilling, "runnable": true,
                "disabled": stats.total == 0, "auto_key": "auto_identity", "auto_enabled": autoIdentity,
            ],
            [
                "id": "lyrics", "done": stats.lyricsChecked, "total": stats.total,
                "found": stats.lyricsFound,
                "active": isLyricsBackfilling, "runnable": true,
                "disabled": stats.total == 0, "auto_key": "auto_lyrics", "auto_enabled": autoLyrics,
            ],
            [
                "id": "mb_genres", "done": stats.mbGenres, "total": stats.total,
                "active": isEnriching, "runnable": true,
                "disabled": stats.total == 0, "auto_key": "auto_enrich", "auto_enabled": autoEnrich,
            ],
            [
                "id": "deezer_genres", "done": stats.deezerGenres, "total": stats.total,
                "active": isDeezerGenreEnriching, "runnable": true,
                "disabled": stats.total == 0, "auto_key": "auto_deezer_genre", "auto_enabled": autoDeezerGenre,
            ],
            [
                "id": "popularity", "done": stats.popularity, "total": stats.total,
                "active": isPopularityEnriching, "runnable": true,
                "disabled": stats.total == 0, "auto_key": "auto_popularity", "auto_enabled": autoPopularity,
            ],
        ]

        return [
            "available": true,
            "stats": [
                "total": stats.total,
                "embedded": stats.embedded,
                "clap_v3": stats.clapV3,
                "tagged": stats.tagged,
                "clap_tagged": stats.clapTagged,
                "loudness": stats.loudness,
                "current_key": stats.currentKey,
                "missing_attributes": stats.missingAttributes,
                "hard_identity": stats.hardIdentity,
                "isrc": stats.isrc,
                "lyrics_found": stats.lyricsFound,
                "lyrics_checked": stats.lyricsChecked,
                "mb_genres": stats.mbGenres,
                "deezer_genres": stats.deezerGenres,
                "popularity": stats.popularity,
                "unreadable_count": stats.unreadableCount,
                "database_size_bytes": stats.databaseSizeBytes,
            ] as [String: Any],
            "music_path": musicPath,
            "volume_missing": volumeMissing,
            "is_watching_folder": isWatchingFolder,
            "is_serving": isServing,
            "feature_port": Int(port) ?? 5766,
            "share_port": Int(LibraryShareServer.defaultPort),
            "local_addresses": localAddresses,
            "is_paused": isPausedAll,
            "is_any_worker_active": isAnyWorkerActive,
            "active_stages": activeStageNames(),
            "status": status,
            "maintenance_status": maintenanceStatus as Any? ?? NSNull(),
            "memory_mb": memoryUsageMB,
            "issues": issues,
            "clap": clapInfo,
            "stages": stages,
            "settings": [
                "watch_music_folder": watchMusicFolder,
                "auto_start": autoStart,
                "auto_loudness": autoLoudness,
                "auto_identity": autoIdentity,
                "auto_lyrics": autoLyrics,
                "auto_enrich": autoEnrich,
                "auto_deezer_genre": autoDeezerGenre,
                "auto_popularity": autoPopularity,
                "walker_concurrency": walkerConcurrency,
                "excerpt_seconds": excerptSeconds,
                "analysis_sample_rate": analysisSampleRate,
                "bpm_min": bpmMin,
                "bpm_max": bpmMax,
                "bpm_prior": bpmPrior,
            ] as [String: Any],
        ]
    }

    func performWebAction(_ action: String, payload: [String: Any]) -> [String: Any] {
        switch action {
        case "start_pipeline":
            autoPausedForMemory = false
            runFullPipeline()
            return ["ok": true, "action": action, "is_paused": isPausedAll]
        case "pause_all":
            autoPausedForMemory = false
            pauseAll()
            return ["ok": true, "action": action, "is_paused": isPausedAll]
        case "resume_all":
            autoPausedForMemory = false
            resumeAll()
            return ["ok": true, "action": action, "is_paused": isPausedAll]
        case "reanalyze_all":
            guard !musicPath.isEmpty else {
                return ["ok": false, "error": "Music folder is not configured"]
            }
            autoPausedForMemory = false
            reanalyzeAll()
            return ["ok": true, "action": action]
        case "stage_run":
            guard let stage = payload["stage"] as? String else {
                return ["ok": false, "error": "Missing stage"]
            }
            autoPausedForMemory = false
            switch stage {
            case "audio":         startAnalyze()
            case "loudness":      startLoudness()
            case "attributes":    startAttributeBackfill()
            case "tags":          startTag()
            case "identity":      startIdentity()
            case "lyrics":        startLyrics()
            case "mb_genres":     startEnrich()
            case "deezer_genres": startDeezerGenre()
            case "popularity":    startPopularity()
            default:
                return ["ok": false, "error": "Unknown stage: \(stage)"]
            }
            return ["ok": true, "action": action, "stage": stage]
        case "stage_cancel":
            guard let stage = payload["stage"] as? String else {
                return ["ok": false, "error": "Missing stage"]
            }
            switch stage {
            case "audio":         cancelAnalyze()
            case "loudness":      cancelLoudness()
            case "tags":          cancelTag()
            case "identity":      cancelIdentity()
            case "lyrics":        cancelLyrics()
            case "mb_genres":     cancelEnrich()
            case "deezer_genres": cancelDeezerGenre()
            case "popularity":    cancelPopularity()
            default:
                return ["ok": false, "error": "Stage cannot be cancelled: \(stage)"]
            }
            return ["ok": true, "action": action, "stage": stage]
        case "check_unreadable":
            guard let store, payload["status"] as? Bool != true else { return UnreadableCheck.shared.progress.json }
            return UnreadableCheck.shared.start(store: store) { healthy in
                Task { @MainActor [weak self] in
                    self?.refreshUnreadableFiles()
                    if healthy > 0 { self?.requestPipeline() }
                }
            }.json
        case "retry_unreadable":
            if let path = payload["path"] as? String, !path.isEmpty {
                retryUnreadable(path: path)
            } else {
                retryAllUnreadable()
            }
            return ["ok": true, "action": action]
        case "download_clap":
            downloadCLAPModel()
            return ["ok": true, "action": action]
        case "reload_clap":
            loadCLAPIfNeeded(forceReload: true)
            return ["ok": true, "action": action]
        case "backup_db":
            backupDatabase()
            return ["ok": true, "action": action]
        case "vacuum_db":
            vacuumDatabase()
            return ["ok": true, "action": action]
        case "reset_diagnostics":
            resetDiagnosticsSession()
            return ["ok": true, "action": action]
        case "refresh":
            refresh()
            refreshUnreadableFiles()
            refreshDiagnostics()
            return ["ok": true, "action": action]
        case "update_settings":
            if let p = payload["music_path"] as? String {
                let trimmed = p.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed != musicPath { musicPath = trimmed }
            }
            if let v = payload["watch_music_folder"] as? Bool { watchMusicFolder = v }
            if let v = payload["auto_start"] as? Bool { autoStart = v }
            if let v = payload["auto_loudness"] as? Bool { autoLoudness = v }
            if let v = payload["auto_identity"] as? Bool { autoIdentity = v }
            if let v = payload["auto_lyrics"] as? Bool { autoLyrics = v }
            if let v = payload["auto_enrich"] as? Bool { autoEnrich = v }
            if let v = payload["auto_deezer_genre"] as? Bool { autoDeezerGenre = v }
            if let v = payload["auto_popularity"] as? Bool { autoPopularity = v }
            if let n = (payload["walker_concurrency"] as? Int) ?? (payload["walker_concurrency"] as? Double).map(Int.init) {
                walkerConcurrency = max(1, min(12, n))
            }
            if let d = (payload["excerpt_seconds"] as? Double) ?? (payload["excerpt_seconds"] as? Int).map(Double.init) {
                if [0.0, 30.0, 60.0, 120.0].contains(d) { excerptSeconds = d }
            }
            if let d = (payload["analysis_sample_rate"] as? Double) ?? (payload["analysis_sample_rate"] as? Int).map(Double.init) {
                if [22050.0, 44100.0].contains(d) { analysisSampleRate = d }
            }
            if let d = (payload["bpm_min"] as? Double) ?? (payload["bpm_min"] as? Int).map(Double.init) {
                bpmMin = max(20, min(300, d))
            }
            if let d = (payload["bpm_max"] as? Double) ?? (payload["bpm_max"] as? Int).map(Double.init) {
                bpmMax = max(40, min(400, d))
            }
            if let d = (payload["bpm_prior"] as? Double) ?? (payload["bpm_prior"] as? Int).map(Double.init) {
                bpmPrior = max(40, min(220, d))
            }
            return ["ok": true, "action": action]
        default:
            return ["ok": false, "error": "Unknown action: \(action)"]
        }
    }
}

/// Thread-safe holder exposing the loaded `CLAPModel` to `@Sendable` bridge closures.
private final class CLAPBox: @unchecked Sendable {
    private let lock = NSLock()
    private var model: CLAPModel?

    func get() -> CLAPModel? {
        lock.withLock { model }
    }

    func set(_ newModel: CLAPModel?) {
        lock.withLock { model = newModel }
    }
}

/// Measures main-thread scheduling latency every 500 ms from a background timer
/// and reports hitches >= 150 ms directly to `AnalyzerDiagnostics`.
/// Uses `SuspendingClock` and a wake-jump guard so macOS sleep / App Nap never
/// creates false multi-second UI freeze alerts.
final class MainThreadWatchdog: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.roonsage.analyzer.watchdog", qos: .utility)
    private let activeStages: @MainActor @Sendable () -> [String]
    private var timer: (any DispatchSourceTimer)?
    private struct PingState {
        var sentPing: SuspendingClock.Instant?
        var lastTick: SuspendingClock.Instant?
    }
    /// Read and written on the timer's queue and on the main thread.
    private let state = OSAllocatedUnfairLock<PingState>(initialState: PingState())

    init(activeStages: @escaping @MainActor @Sendable () -> [String]) {
        self.activeStages = activeStages
    }

    func start() {
        stop()
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + .seconds(5), repeating: .milliseconds(500))
        source.setEventHandler { [weak self] in
            self?.tick()
        }
        timer = source
        source.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
        state.withLock { $0 = PingState() }
    }

    private func tick() {
        let sentAt = SuspendingClock.now
        let (waitingSince, wakeJump) = state.withLock { st -> (SuspendingClock.Instant?, Bool) in
            let jumped: Bool
            if let prev = st.lastTick {
                let dt = prev.duration(to: sentAt)
                let gapMs = Double(dt.components.seconds) * 1_000.0 + Double(dt.components.attoseconds) / 1e15
                jumped = gapMs > 1_500
            } else {
                jumped = false
            }
            st.lastTick = sentAt
            if jumped {
                st.sentPing = nil
                return (nil, true)
            }
            if st.sentPing == nil {
                st.sentPing = sentAt
                return (nil, false)
            }
            return (st.sentPing, false)
        }
        if wakeJump { return }
        if let waitingSince {
            // Previous ping still blocked on the main thread — wait until it drains
            // or log once if it has already stalled >= 1500 ms.
            let d = waitingSince.duration(to: sentAt)
            let ms = Double(d.components.seconds) * 1_000.0 + Double(d.components.attoseconds) / 1e15
            if ms >= 1_500 {
                state.withLock { if $0.sentPing != nil { $0.sentPing = sentAt } }
                AnalyzerDiagnostics.shared.recordUIHitch(durationMs: ms, activeStages: ["main-thread-blocked"])
            }
            return
        }
        let stagesProvider = activeStages
        DispatchQueue.main.async { [weak self] in
            let d = sentAt.duration(to: .now)
            let ms = Double(d.components.seconds) * 1_000.0 + Double(d.components.attoseconds) / 1e15
            self?.state.withLock { $0.sentPing = nil }
            if ms >= 150 {
                let stages = MainActor.assumeIsolated { stagesProvider() }
                AnalyzerDiagnostics.shared.recordUIHitch(durationMs: ms, activeStages: stages)
            }
        }
    }

    deinit {
        timer?.cancel()
    }
}
