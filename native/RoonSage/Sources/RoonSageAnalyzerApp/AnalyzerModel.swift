import AnalyzerCore
import AudioAnalysis
import CLAPEngine
import Darwin
import Foundation
import Observation
import RoonSageCore
import RoonSageUI
import ServiceManagement

@MainActor
@Observable
final class AnalyzerModel {
    // MARK: - Persisted Settings

    var musicPath: String {
        didSet {
            UserDefaults.standard.set(musicPath, forKey: "music_path")
            reconfigureWatcher()
            refreshVolumeState()
        }
    }
    var clapModelDir: String {
        didSet { UserDefaults.standard.set(clapModelDir, forKey: "clap_model_dir") }
    }
    var port: String { didSet { UserDefaults.standard.set(port, forKey: "serve_port") } }
    var autoStart: Bool { didSet { UserDefaults.standard.set(autoStart, forKey: "auto_start") } }
    var watchMusicFolder: Bool {
        didSet {
            UserDefaults.standard.set(watchMusicFolder, forKey: "watch_music_folder")
            reconfigureWatcher()
        }
    }
    var autoEnrich: Bool { didSet { UserDefaults.standard.set(autoEnrich, forKey: "auto_enrich") } }
    var autoPopularity: Bool { didSet { UserDefaults.standard.set(autoPopularity, forKey: "auto_popularity") } }
    var autoLoudness: Bool { didSet { UserDefaults.standard.set(autoLoudness, forKey: "auto_loudness") } }
    var autoIdentity: Bool { didSet { UserDefaults.standard.set(autoIdentity, forKey: "auto_identity") } }
    var autoLyrics: Bool { didSet { UserDefaults.standard.set(autoLyrics, forKey: "auto_lyrics") } }
    var autoDeezerGenre: Bool { didSet { UserDefaults.standard.set(autoDeezerGenre, forKey: "auto_deezer_genre") } }
    var onboardingDismissed: Bool { didSet { UserDefaults.standard.set(onboardingDismissed, forKey: "analyzer_onboarding_done") } }

    // Analysis tuning (applies on next (re-)analysis).
    var walkerConcurrency: Int { didSet { UserDefaults.standard.set(walkerConcurrency, forKey: "walker_concurrency") } }
    var excerptSeconds: Double { didSet { UserDefaults.standard.set(excerptSeconds, forKey: "excerpt_seconds") } }
    var analysisSampleRate: Double { didSet { UserDefaults.standard.set(analysisSampleRate, forKey: "analysis_sample_rate") } }
    var bpmMin: Double { didSet { UserDefaults.standard.set(bpmMin, forKey: "bpm_min") } }
    var bpmMax: Double { didSet { UserDefaults.standard.set(bpmMax, forKey: "bpm_max") } }
    var bpmPrior: Double { didSet { UserDefaults.standard.set(bpmPrior, forKey: "bpm_prior") } }

    // Maintenance & security.
    var launchAtLogin: Bool { didSet { applyLaunchAtLogin(launchAtLogin) } }
    var logLevelRaw: Int {
        didSet {
            UserDefaults.standard.set(logLevelRaw, forKey: "log_level")
            Log.minimumLevel = LogLevel(rawValue: logLevelRaw) ?? .info
        }
    }
    var enforceToken: Bool {
        get { LibraryShareServer.enforceToken }
        set { LibraryShareServer.enforceToken = newValue }
    }
    var datasetSidecarPath: String {
        get { RoonClient.shared.datasetSidecarPath }
        set { RoonClient.shared.datasetSidecarPath = newValue }
    }

    // MARK: - Observable State (ZERO SQLite queries on @MainActor!)

    private(set) var stats = FeatureStore.AnalyzerStats()
    private(set) var unreadableFiles: [FeatureStore.UnreadableFile] = []
    private(set) var issues: [String: Int] = [:]
    private(set) var memoryUsageMB: Int = 0
    private(set) var volumeMissing: Bool = false
    private(set) var isWatchingFolder: Bool = false
    private(set) var localAddresses: [String] = []
    private(set) var isPausedAll: Bool = false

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
    private(set) var isFetchingDataset = false
    private(set) var datasetFetchStatus: String?
    private(set) var maintenanceStatus: String?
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

    private var diskPipelineTask: Task<Void, Never>?
    private var networkPipelineTask: Task<Void, Never>?
    private var calibrationLoop: Task<Void, Never>?
    private var upkeepLoop: Task<Void, Never>?
    private var revisionRefreshTask: Task<Void, Never>?
    private var lastWalkEnd: Date?

    // MARK: - Init

    init() {
        store = try? FeatureStore(path: FeatureStore.defaultPath())
        let d = UserDefaults.standard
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

    // MARK: - Coordinated Startup

    /// Starts all headless server work cleanly without launching 12 competing jobs at once.
    func startAutomaticWork() {
        AnalyzerIssues.shared.onIssue = { Log.error($0, category: .audio) }
        registerLocalFeatureSync()
        startServingIfNeeded()
        loadCLAPIfNeeded()
        autoCalibrationLoop()
        autoUpkeepLoop()
        reconfigureWatcher()

        if let store {
            Task.detached(priority: .utility) {
                let verdict = store.verifyIntegrity()
                if verdict != "ok" {
                    AnalyzerIssues.shared.record("database", "integrity check failed: \(verdict)")
                }
            }
        }

        if autoStart, !musicPath.isEmpty {
            runFullPipeline()
        } else {
            startNetworkEnrichmentPipeline()
        }
    }

    // MARK: - Async Off-Main Refresh

    func refresh() {
        issues = AnalyzerIssues.shared.snapshot()
        memoryUsageMB = Self.currentMemoryFootprintMB()
        localAddresses = Self.detectLocalIPv4Addresses()
        guard let store else { return }
        Task.detached(priority: .utility) { [weak self] in
            let s = store.stats()
            await MainActor.run {
                guard let self else { return }
                self.stats = s
                self.publishFeatureRevision()
            }
        }
    }

    func refreshVolumeState() {
        let path = musicPath
        guard !path.isEmpty else { volumeMissing = false; return }
        Task.detached(priority: .utility) { [weak self] in
            let missing = MusicVolume.isMissing(for: path)
            await MainActor.run { self?.volumeMissing = missing }
        }
    }

    func refreshUnreadableFiles() {
        guard let store else { unreadableFiles = []; return }
        Task.detached(priority: .utility) { [weak self] in
            let list = store.unreadableFiles(limit: 500)
            await MainActor.run { self?.unreadableFiles = list }
        }
    }

    func retryUnreadable(path: String) {
        guard let store else { return }
        Task.detached(priority: .utility) { [weak self] in
            AnalyzerIssues.shared.write("clear unreadable \(path)") {
                try store.clearUnreadable(path: path)
            }
            let list = store.unreadableFiles(limit: 500)
            let s = store.stats()
            await MainActor.run {
                self?.unreadableFiles = list
                self?.stats = s
            }
        }
    }

    func retryAllUnreadable() {
        guard let store else { return }
        Task.detached(priority: .utility) { [weak self] in
            AnalyzerIssues.shared.write("clear all unreadable") {
                try store.clearAllUnreadable()
            }
            let s = store.stats()
            await MainActor.run {
                self?.unreadableFiles = []
                self?.stats = s
                self?.status = LS("analyzer.status.unreadableCleared")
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
                    guard let self, self.autoStart, !self.isPausedAll, !self.isAnalyzing else { return }
                    Log.info("FSEvents detected music library change — starting incremental walk", category: .audio)
                    self.startAnalyze()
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
        guard diskPipelineTask == nil else { return }
        startNetworkEnrichmentPipeline()
        guard let store, !musicPath.isEmpty else { return }
        let path = musicPath

        diskPipelineTask = Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    self?.diskPipelineTask = nil
                    self?.refresh()
                }
            }
            guard let self else { return }

            if MusicVolume.isMissing(for: path) {
                self.volumeMissing = true
                self.status = LS("analyzer.status.volumeMissing")
                return
            }
            self.volumeMissing = false

            let fresh = await Task.detached(priority: .utility) { store.stats() }.value
            self.stats = fresh

            if self.autoLoudness, fresh.total > 0 {
                await self.runLoudnessStage(store: store)
                if Task.isCancelled || self.isPausedAll { return }
                await self.runKeyStage(store: store)
                if Task.isCancelled || self.isPausedAll { return }
            }

            await self.runWalkStage(store: store, path: path)
            if Task.isCancelled || self.isPausedAll { return }

            if self.autoIdentity {
                await self.runIdentityStage(store: store)
                if Task.isCancelled || self.isPausedAll { return }
            }

            if self.autoLyrics {
                await self.runLyricsStage(store: store)
                if Task.isCancelled || self.isPausedAll { return }
            }

            if await self.awaitCLAP() != nil {
                await self.runAttributeBackfillStage(store: store)
                if Task.isCancelled || self.isPausedAll { return }
                await self.runTagStage(store: store)
                if Task.isCancelled || self.isPausedAll { return }
            }

            self.startCalibration()
            self.startNetworkEnrichmentPipeline()
        }
    }

    func pauseAll() {
        isPausedAll = true
        diskPipelineTask?.cancel()
        diskPipelineTask = nil
        networkPipelineTask?.cancel()
        networkPipelineTask = nil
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
    }

    func resumeAll() {
        isPausedAll = false
        runFullPipeline()
    }

    func startAnalyze() {
        guard let store, !musicPath.isEmpty, !isAnalyzing else { return }
        isPausedAll = false
        let path = musicPath
        Task { [weak self] in
            await self?.runWalkStage(store: store, path: path)
        }
    }

    func cancelAnalyze() { walker?.cancel() }

    func reanalyzeAll() {
        guard let store, !musicPath.isEmpty, !isAnalyzing else { return }
        isPausedAll = false
        Task.detached(priority: .userInitiated) { [weak self] in
            AnalyzerIssues.shared.write("mark all for reanalysis") {
                _ = try store.markAllForReanalysis()
            }
            await MainActor.run {
                self?.runFullPipeline()
            }
        }
    }

    private func runWalkStage(store: FeatureStore, path: String) async {
        guard !isAnalyzing else { return }
        isAnalyzing = true
        analyze = nil
        status = LS("analyzer.status.scanning")
        let loadedClap = await awaitCLAP()
        if loadedClap == nil {
            Log.info("Analysis starting without CLAP model (scalar-only).", category: .audio)
        }
        let w = LibraryWalker(
            store: store, concurrency: walkerConcurrency, clap: loadedClap,
            excerptSeconds: excerptSeconds, sampleRate: analysisSampleRate,
            minBpm: bpmMin, maxBpm: bpmMax, priorBpm: bpmPrior
        )
        walker = w
        let (ok, failed) = await Task.detached(priority: .utility) {
            await w.run(musicDir: path) { p in
                Task { @MainActor [weak self] in self?.analyze = p }
            }
        }.value
        walker = nil
        isAnalyzing = false
        lastWalkEnd = Date()
        refresh()
        refreshUnreadableFiles()
        status = String(format: LS("analyzer.status.walkDone"), ok, failed, stats.total)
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
        refresh()
    }

    // MARK: - Network Enrichment Pipeline (MusicBrainz → Deezer Genres → Deezer Popularity)

    func startNetworkEnrichmentPipeline() {
        guard networkPipelineTask == nil, let store else { return }
        networkPipelineTask = Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in self?.networkPipelineTask = nil }
            }
            guard let self else { return }
            let fresh = await Task.detached(priority: .utility) { store.stats() }.value
            self.stats = fresh
            guard fresh.total > 0 || !self.musicPath.isEmpty else { return }
            if self.autoEnrich { await self.runMBEnrichStage(store: store) }
            if Task.isCancelled || self.isPausedAll { return }
            if self.autoDeezerGenre { await self.runDeezerGenreStage(store: store) }
            if Task.isCancelled || self.isPausedAll { return }
            if self.autoPopularity { await self.runPopularityStage(store: store) }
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
        await Task.detached(priority: .utility) {
            await e.run { p in Task { @MainActor [weak self] in self?.enrich = p } }
        }.value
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
        await Task.detached(priority: .utility) {
            await e.run { p in Task { @MainActor [weak self] in self?.deezerGenre = p } }
        }.value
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
        await Task.detached(priority: .utility) {
            await e.run { p in Task { @MainActor [weak self] in self?.popularity = p } }
        }.value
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
        Task.detached(priority: .utility) { [weak self] in
            let outcome = await b.run { p in Task { @MainActor [weak self] in self?.calibration = p } }
            await MainActor.run {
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
        let backups = (store.databasePath as NSString).deletingLastPathComponent + "/backups"
        upkeepLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
                guard let self, !Task.isCancelled else { return }
                self.refresh()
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
                if let end = self.lastWalkEnd, Date().timeIntervalSince(end) >= 86_400,
                   !self.isPausedAll, self.autoStart, !self.musicPath.isEmpty,
                   !MusicVolume.isMissing(for: self.musicPath) {
                    self.runFullPipeline()
                }
            }
        }
    }

    // MARK: - CLAP Model Loading & One-Click Download

    private func awaitCLAP() async -> CLAPModel? {
        loadCLAPIfNeeded()
        while case .loading = clapLoadState {
            try? await Task.sleep(for: .milliseconds(100))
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
            server?.attachCLAP(nil)
            return
        }
        clapLoadState = .loading
        Task.detached(priority: .utility) { [weak self] in
            let loaded = CLAPModel.load(from: customURL)
            await MainActor.run {
                guard let self else { return }
                self.clap = loaded
                self.server?.attachCLAP(loaded)
                if let loaded {
                    Task { await SonicFit.shared.register(ClapSonicFit(clap: loaded)) }
                    self.clapLoadState = .ready(modelVersion: loaded.modelVersion, canEmbedText: loaded.canEmbedText)
                } else {
                    self.clapLoadState = .failed(LS("analyzer.clap.loadFailed"))
                }
            }
        }
    }

    func selectCLAPFolder(_ url: URL) {
        clapModelDir = url.path
        loadCLAPIfNeeded(forceReload: true)
    }

    func downloadCLAPModel() {
        if case .downloading = clapLoadState { return }
        clapLoadState = .downloading(0)
        status = LS("analyzer.clap.searching")
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let release = await CLAPModelDownloader.fetchLatestRelease() else {
                await MainActor.run {
                    self?.clapLoadState = .missing
                    self?.status = LS("analyzer.clap.noRelease")
                }
                return
            }
            do {
                try await CLAPModelDownloader.downloadAndInstall(release) { progress in
                    Task { @MainActor [weak self] in
                        self?.clapLoadState = .downloading(progress)
                    }
                }
                await MainActor.run {
                    self?.clapModelDir = ""
                    self?.status = String(format: LS("analyzer.clap.installed"), release.version)
                    self?.loadCLAPIfNeeded(forceReload: true)
                }
            } catch {
                await MainActor.run {
                    self?.clapLoadState = .failed(error.localizedDescription)
                    self?.status = error.localizedDescription
                }
            }
        }
    }

    // MARK: - Maintenance & Dataset

    private func applyLaunchAtLogin(_ on: Bool) {
        guard #available(macOS 13.0, *) else { return }
        if on, FileManager.default.fileExists(atPath: SingleInstance.launchAgentPlistURL.path) {
            launchAtLogin = false
            maintenanceStatus = String(format: LS("analyzer.maintenance.launchAgentActive"), SingleInstance.launchAgentLabel)
            return
        }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            maintenanceStatus = error.localizedDescription
        }
    }

    func backupDatabase() {
        guard let store else { return }
        maintenanceStatus = LS("analyzer.maintenance.backingUp")
        let src = store.databasePath
        let stamp = Date().ISO8601Format().replacingOccurrences(of: ":", with: "-")
        let dst = (src as NSString).deletingLastPathComponent + "/backups/analyzer-manual-\(stamp).db"
        Task.detached(priority: .utility) { [weak self] in
            let msg: String
            do {
                let dir = (dst as NSString).deletingLastPathComponent
                try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                try store.backup(toPath: dst)
                msg = String(format: LS("analyzer.maintenance.backupDone"), (dst as NSString).lastPathComponent)
            } catch {
                msg = String(format: LS("analyzer.maintenance.backupFailed"), error.localizedDescription)
            }
            await MainActor.run { self?.maintenanceStatus = msg }
        }
    }

    func vacuumDatabase() {
        guard let store else { return }
        maintenanceStatus = LS("analyzer.maintenance.vacuuming")
        Task.detached(priority: .utility) { [weak self] in
            let msg: String
            do {
                try store.vacuum()
                msg = LS("analyzer.maintenance.vacuumDone")
            } catch {
                msg = String(format: LS("analyzer.maintenance.vacuumFailed"), error.localizedDescription)
            }
            await MainActor.run {
                self?.maintenanceStatus = msg
                self?.refresh()
            }
        }
    }

    func downloadCuratedDataset() {
        guard let store, !isFetchingDataset else { return }
        isFetchingDataset = true
        datasetFetchStatus = LS("analyzer.dataset.searching")
        Task.detached(priority: .utility) { [weak self] in
            do {
                guard let release = await DatasetFetcher.fetchLatestRelease() else {
                    await MainActor.run {
                        self?.isFetchingDataset = false
                        self?.datasetFetchStatus = LS("analyzer.dataset.none")
                    }
                    return
                }
                await MainActor.run {
                    self?.datasetFetchStatus = String(format: LS("analyzer.dataset.downloading"), release.version)
                }
                let path = DatasetFetcher.defaultSidecarPath()
                try await DatasetFetcher.download(release, to: path)
                let importer = try DatasetImporter(store: store, sidecarPath: path)
                try await importer.run { p in
                    Task { @MainActor [weak self] in
                        self?.datasetFetchStatus = "\(p.matched)/\(p.checked) (\(p.total))"
                    }
                }
                await MainActor.run {
                    self?.datasetSidecarPath = path
                    self?.refresh()
                    self?.isFetchingDataset = false
                    self?.datasetFetchStatus = String(format: LS("analyzer.dataset.done"), release.version)
                }
            } catch {
                await MainActor.run {
                    self?.isFetchingDataset = false
                    self?.datasetFetchStatus = error.localizedDescription
                }
            }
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
        }
    }

    private func registerLocalFeatureSync() {
        guard let store else { return }
        nonisolated(unsafe) let storeRef = store
        RoonClient.shared.localFeatureSyncHandler = { db in
            await Self.performLocalFeatureSync(store: storeRef, database: db)
        }
    }

    private nonisolated static func performLocalFeatureSync(store: FeatureStore, database db: DatabaseManager) async -> DatabaseManager.AudioFeatureDiagnostic? {
        let diag = await Task.detached(priority: .utility) { () -> DatabaseManager.AudioFeatureDiagnostic? in
            let (exports, taxonomy) = store.exportForLocalSync()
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

            try? await db.upsertAudioFeatures(features)
            let d = try? await db.reconcileFeatureMatches(identities, apply: true)
            _ = try? await db.ingestLocalTracks(localRows)
            _ = try? await db.applyTrackYears(years)
            _ = try? await db.upsertMBGenres(genres)
            _ = try? await db.upsertDeezerGenres(deezerGenres)
            if !taxonomy.isEmpty {
                try? await db.upsertGenreTaxonomy(taxonomy)
            }
            return d
        }.value

        var cursor: Int64 = 0
        while true {
            let currentCursor = cursor
            nonisolated(unsafe) let s = store
            guard let page = try? await Task.detached(priority: .utility, operation: {
                try s.readEmbeddingBatch(afterRowid: currentCursor, limit: 2000)
            }).value, !page.items.isEmpty else { break }
            cursor = page.lastRowid
            _ = try? await db.applyEmbeddingsBatch(page.items)
        }

        return diag
    }

    private func publishFeatureRevision() {
        guard isServing, let store else { return }
        Task.detached(priority: .utility) {
            let sig = store.contentSignature()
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
                self.memoryUsageMB = Self.currentMemoryFootprintMB()
            }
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
}
