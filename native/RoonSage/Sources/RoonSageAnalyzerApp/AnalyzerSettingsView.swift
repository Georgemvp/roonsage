import AppKit
import RoonSageCore
import RoonSageLocalization
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct AnalyzerSettingsView: View {
    @Environment(AnalyzerModel.self) private var model
    @Environment(RoonClient.self) private var client
    @Environment(AnalyzerUpdater.self) private var updater
    @Environment(\.openURL) private var openURL
    @AppStorage("appLanguage") private var appLanguage: LocalePreference = .system

    @State private var tab: SettingsTab = .analysis
    @State private var showCLAPPicker = false
    @State private var revealToken = false
    @State private var unifiedWebPortText = ""
    @State private var roonPlaylistDir = ""
    @State private var listenBrainzUser = ""
    @State private var playlistLanguage = "dutch"
    @State private var weatherEnabled = true
    @State private var weatherLatText = "52.37"
    @State private var weatherLonText = "4.90"
    @State private var unifiedSaved = false
    @State private var enrichMode: EnrichmentConfig.Mode = .onDemand
    @State private var enrichScope: EnrichmentConfig.Scope = .all
    @State private var enrichTTLDays = 0
    @State private var enrichWikipedia = true
    @State private var enrichMusicBrainz = true
    @State private var enrichDiscogs = false
    @State private var enrichLastfm = false
    @State private var enrichDeezer = true
    @State private var enrichAudioDB = true
    @State private var enrichGenius = false
    @State private var geniusToken = ""
    @State private var audioDBKey = ""
    @State private var enrichStoragePath = ""
    @State private var enrichStorageError: String?
    @State private var enrichSpaceSummary = ""

    // Plex
    @State private var plexPinCode: String?
    @State private var plexSigningIn = false
    @State private var plexStatus: String?

    // LLM
    @State private var llmProvider: LLMConfig.Provider = .ollama
    @State private var llmBaseURL = "http://localhost:11434"
    @State private var llmModel = ""
    @State private var llmApiKey = ""
    @State private var llmSaved = false
    @State private var llmTestStatus: String?
    @State private var llmTestOK = false
    @State private var isTestingLLM = false
    @State private var llmFeatures: [LLMFeature: LLMFeatureSetting] = [:]

    // ListenBrainz / Discogs / Last.fm
    @State private var lbToken = ""
    @State private var lbSaved = false
    @State private var lbLovesBusy = false
    @State private var lbLovesResult = ""
    @State private var discogsToken = ""
    @State private var discogsSaved = false
    @State private var lfApiKey = ""
    @State private var lfApiSecret = ""
    @State private var lfUsername = ""
    @State private var lfConnected = false
    @State private var lfPendingToken: String?
    @State private var lfBusy = false
    @State private var lfStatus = ""

    // Discovery / Discover Weekly
    @State private var dwEnabled = true
    @State private var dwInterval = 7
    @State private var dwCount = 30
    @State private var dwExclusion = 30
    @State private var dwLBEnrich = true
    @State private var dwRefreshing = false
    @State private var discAdventure: Double = RoonClient.defaultAdventurousness
    @State private var discDisabled: Set<String> = []
    @State private var discCooldown = 60

    enum SettingsTab: String, CaseIterable, Identifiable {
        case analysis, server, integrations, maintenance
        var id: String { rawValue }
    }

    private let excerptOptions: [(String, Double)] = [
        ("30 s", 30), ("60 s", 60), ("120 s", 120), ("Full track", 0)
    ]
    private let sampleRateOptions: [(String, Double)] = [
        ("22.05 kHz", 22050), ("44.1 kHz", 44100)
    ]
    private let logLevelOptions: [(String, Int)] = [
        ("Debug", 0), ("Info", 1), ("Notice", 2), ("Warning", 3), ("Error", 4)
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $tab) {
                    Text(LS("analyzer.settings.tabAnalysis")).tag(SettingsTab.analysis)
                    Text(LS("analyzer.settings.tabServer")).tag(SettingsTab.server)
                    Text(LS("analyzer.settings.tabIntegrations")).tag(SettingsTab.integrations)
                    Text(LS("analyzer.settings.tabMaintenance")).tag(SettingsTab.maintenance)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 520)
                Spacer()
            }
            .padding(.horizontal, 24)
            .padding(.top, 16)
            .padding(.bottom, 10)

            Divider()

            Form {
                switch tab {
                case .analysis: analysisTab
                case .server: serverTab
                case .integrations: integrationsTab
                case .maintenance: maintenanceTab
                }
            }
            .formStyle(.grouped)
        }
        .navigationTitle(LS("analyzer.nav.settings"))
        .fileImporter(isPresented: $showCLAPPicker, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                model.selectCLAPFolder(url)
            }
        }
        .onAppear(perform: loadState)
    }

    // MARK: - Analysis Tab

    @ViewBuilder
    private var analysisTab: some View {
        @Bindable var model = model
        Section(LS("analyzer.settings.analysisEngine")) {
            Stepper(value: $model.walkerConcurrency, in: 1...12) {
                Text(String(format: LS("analyzer.settings.concurrency"), model.walkerConcurrency))
            }
            Text(LS("analyzer.settings.concurrencyHelp"))
                .font(.caption).foregroundStyle(.secondary)

            Picker(LS("analyzer.settings.excerptLength"), selection: $model.excerptSeconds) {
                ForEach(excerptOptions, id: \.1) { item in
                    Text(item.1 == 0 ? LS("analyzer.settings.fullTrack") : item.0).tag(item.1)
                }
            }
            Picker(LS("analyzer.settings.sampleRate"), selection: $model.analysisSampleRate) {
                ForEach(sampleRateOptions, id: \.1) { Text($0.0).tag($0.1) }
            }
            Toggle(LS("analyzer.library.autoWatch"), isOn: $model.watchMusicFolder)
            Toggle(LS("analyzer.settings.autoStart"), isOn: $model.autoStart)
        }

        Section(LS("analyzer.settings.tempo")) {
            Stepper(value: $model.bpmMin, in: 20...300, step: 5) {
                Text(String(format: LS("analyzer.settings.bpmMin"), Int(model.bpmMin)))
            }
            Stepper(value: $model.bpmMax, in: 40...400, step: 5) {
                Text(String(format: LS("analyzer.settings.bpmMax"), Int(model.bpmMax)))
            }
            Stepper(value: $model.bpmPrior, in: 40...220, step: 1) {
                Text(String(format: LS("analyzer.settings.bpmPrior"), Int(model.bpmPrior)))
            }
            Text(LS("analyzer.settings.tempoHelp"))
                .font(.caption).foregroundStyle(.secondary)
        }

        Section(LS("analyzer.card.clap")) {
            switch model.clapLoadState {
            case .ready(let version, let canText):
                LabeledContent(LS("analyzer.settings.status"), value: version)
                LabeledContent(LS("analyzer.clap.textSearchLabel"), value: canText ? LS("analyzer.yes") : LS("analyzer.no"))
            case .loading:
                HStack { ProgressView().controlSize(.small); Text(LS("analyzer.clap.loading")) }
            case .downloading(let progress):
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: progress)
                    Text(String(format: LS("analyzer.clap.downloading"), Int((progress * 100).rounded())))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            case .missing, .idle:
                Text(LS("analyzer.clap.missing")).font(.caption).foregroundStyle(.orange)
            case .failed(let msg):
                Text(msg).font(.caption).foregroundStyle(.red)
            }

            HStack(spacing: 10) {
                switch model.clapLoadState {
                case .missing, .failed:
                    Button(LS("analyzer.clap.downloadButton")) { model.downloadCLAPModel() }
                        .buttonStyle(.borderedProminent)
                case .downloading:
                    Button(LS("analyzer.onboarding.soundCancel")) { model.cancelCLAPDownload() }
                case .idle, .loading, .ready:
                    EmptyView()
                }
                Button(LS("analyzer.clap.chooseFolder")) { showCLAPPicker = true }
                Button(LS("analyzer.clap.reload")) { model.loadCLAPIfNeeded(forceReload: true) }
            }
        }
    }

    // MARK: - Server & Network Tab

    @ViewBuilder
    private var serverTab: some View {
        @Bindable var model = model
        Section(LS("analyzer.network.endpoints")) {
            HStack {
                TextField("5766", text: $model.port)
                    .frame(width: 90)
                Spacer()
                Button(model.isServing ? LS("analyzer.server.stop") : LS("analyzer.server.start")) {
                    model.toggleServe()
                }
            }
            Toggle(LS("analyzer.server.shareEnabled"), isOn: Binding(
                get: { client.isLibrarySharing },
                set: { client.setLibrarySharing(enabled: $0) }
            ))
            Text(LS("analyzer.server.shareHelp"))
                .font(.caption).foregroundStyle(.secondary)

            HStack {
                Button(LS("analyzer.webapp.open")) {
                    let token = model.isDemoMode ? model.demoAccessToken : LibraryShareServer.currentToken()
                    let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? token
                    if let url = URL(string: "http://127.0.0.1:\(LibraryShareServer.defaultPort)/#token=\(encoded)") {
                        openURL(url)
                    }
                }
                .disabled(!client.isLibrarySharing && !model.isDemoMode)
                Spacer()
            }

            HStack {
                TextField("5765", text: $unifiedWebPortText)
                    .frame(width: 90)
                Spacer()
                Button(LS("analyzer.webapp.applyPort")) {
                    let parsed = Int(unifiedWebPortText.trimmingCharacters(in: .whitespaces)) ?? 0
                    let clamped = (parsed == 0 || (1024...65535).contains(parsed)) ? parsed : 0
                    UserDefaults.standard.set(clamped, forKey: "unified_web_port")
                    unifiedWebPortText = clamped > 0 ? String(clamped) : ""
                    client.restartLibrarySharing()
                }
            }
            Text(LS("analyzer.webapp.aliasPortHelp"))
                .font(.caption).foregroundStyle(.secondary)
        }

        Section(LS("analyzer.devices.securityTitle")) {
            let token = model.isDemoMode ? model.demoAccessToken : LibraryShareServer.currentToken()
            LabeledContent(LS("analyzer.server.accessToken")) {
                HStack(spacing: 6) {
                    Text(revealToken ? token : String(repeating: "•", count: 16))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                    Button { revealToken.toggle() } label: {
                        Image(systemName: revealToken ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    CopyButton(text: token)
                }
            }
            Toggle(LS("analyzer.devices.enforce"), isOn: $model.enforceToken)
            Toggle(LS("analyzer.settings.launchAtLogin"), isOn: $model.launchAtLogin)
            Toggle(LS("analyzer.settings.showMenuBarIcon"), isOn: Binding(
                get: { UserDefaults.standard.object(forKey: "analyzer.showMenuBarIcon") as? Bool ?? true },
                set: {
                    UserDefaults.standard.set($0, forKey: "analyzer.showMenuBarIcon")
                    AnalyzerMenuBarController.shared.setVisible($0)
                }
            ))
            Text(LS("analyzer.settings.showMenuBarIconHelp"))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: - Integrations Tab (NO Qobuz, NO Ollama tagger, NO client playback)

    @ViewBuilder
    private var integrationsTab: some View {
        @Bindable var model = model
        Section(LS("analyzer.mode.title")) {
            Picker(LS("analyzer.mode.title"), selection: $model.libraryMode) {
                Text(LS("analyzer.mode.roonOnly")).tag(LibraryMode.roonOnly)
                Text(LS("analyzer.mode.plexAndRoon")).tag(LibraryMode.plexAndRoon)
            }
            .pickerStyle(.segmented)
            Text(model.libraryMode == .roonOnly ? LS("analyzer.mode.roonHelp") : LS("analyzer.mode.plexHelp"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        if model.libraryMode == .plexAndRoon {
            Section("Plex") {
                if client.plexLinked {
                    LabeledContent(LS("analyzer.settings.status"), value: LS("settings.plexLinked"))
                    Button(LS("settings.plexUnlink"), role: .destructive) {
                        PlexAuth.signOut()
                        plexPinCode = nil
                        plexStatus = nil
                        client.refreshPlexLinkState()
                    }
                } else if let code = plexPinCode {
                    LabeledContent(LS("settings.plexCode"), value: code)
                    Text(LS("settings.plexCodeHelp")).font(.caption).foregroundStyle(.secondary)
                    ProgressView().controlSize(.small)
                } else {
                    Button(LS("onboarding.plexLink")) {
                        plexSigningIn = true
                        plexStatus = nil
                        Task {
                            defer { plexSigningIn = false; plexPinCode = nil }
                            do {
                                _ = try await PlexAuth.signIn { pin in
                                    Task { @MainActor in plexPinCode = pin.code }
                                }
                                client.refreshPlexLinkState()
                            } catch {
                                plexStatus = error.localizedDescription
                            }
                        }
                    }
                    .disabled(plexSigningIn)
                }
                if let plexStatus {
                    Text(plexStatus).font(.caption).foregroundStyle(.secondary)
                }
                Toggle(LS("settings.plexImport"), isOn: Binding(
                    get: { client.plexSyncEnabled },
                    set: { client.plexSyncEnabled = $0 }
                ))
            }
        }

        Section(LS("analyzer.settings.roonSection")) {
            LabeledContent(LS("analyzer.settings.status"), value: client.connectionState.label)
            if let host = client.coreHost {
                LabeledContent("Host", value: "\(host):\(client.corePort)")
            }
            HStack {
                Button(LS("settings.syncNow")) { client.startSync() }
                    .disabled(!client.connectionState.isConnected || client.isSyncing)
                Button(LS("settings.syncGenres")) { client.startGenreSync() }
                    .disabled(!client.connectionState.isConnected || client.isGenreSyncing)
                Spacer()
                Button(LS("settings.disconnect")) { Task { await client.disconnect() } }
                    .disabled(!client.connectionState.isConnected)
                Button(LS("settings.reauthorise"), role: .destructive) {
                    Task { await client.clearAndReauthorize() }
                }
                .disabled(!client.connectionState.isConnected)
            }
        }

        Section("AI / LLM") {
            Picker("Provider", selection: $llmProvider) {
                ForEach(LLMConfig.Provider.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if llmProvider.usesBaseURL {
                TextField("http://localhost:11434", text: $llmBaseURL)
            }
            TextField(llmProvider.defaultModel.isEmpty ? "Model" : llmProvider.defaultModel, text: $llmModel)
            if llmProvider.needsAPIKey {
                SecureField(LS("settings.apiKey"), text: $llmApiKey)
            }
            HStack {
                Button(llmSaved ? LS("analyzer.settings.saved") : LS("settings.save")) {
                    LLMConfigStore.save(LLMConfig(provider: llmProvider, baseURL: llmBaseURL, model: llmModel, apiKey: llmApiKey))
                    llmSaved = true
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        llmSaved = false
                    }
                }
                Button(LS("settings.testConnection")) {
                    Task {
                        isTestingLLM = true
                        defer { isTestingLLM = false }
                        let cfg = client.effectiveLLMConfig(LLMConfig(provider: llmProvider, baseURL: llmBaseURL, model: llmModel, apiKey: llmApiKey))
                        if let err = await LLMClient.shared.test(config: cfg) {
                            llmTestStatus = err; llmTestOK = false
                        } else {
                            llmTestStatus = LS("analyzer.settings.connectionOK"); llmTestOK = true
                        }
                    }
                }
                .disabled(isTestingLLM)
            }
            if let llmTestStatus {
                Text(llmTestStatus)
                    .font(.caption)
                    .foregroundStyle(llmTestOK ? .green : .red)
            }
        }

        Section(LS("analyzer.llm.featuresTitle")) {
            Text(LS("analyzer.llm.featuresIntro"))
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(LLMFeature.allCases, id: \.rawValue) { feature in
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(featureTitle(feature), isOn: Binding(
                        get: { llmFeatures[feature]?.enabled ?? true },
                        set: { value in
                            var s = llmFeatures[feature] ?? LLMFeatureSetting()
                            s.enabled = value
                            llmFeatures[feature] = s
                            saveLLMFeatures()
                        }
                    ))
                    Text(featureHelp(feature))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Picker("", selection: Binding(
                            get: { llmFeatures[feature]?.provider ?? "" },
                            set: { value in
                                var s = llmFeatures[feature] ?? LLMFeatureSetting()
                                s.provider = value
                                llmFeatures[feature] = s
                                saveLLMFeatures()
                            }
                        )) {
                            Text(LS("analyzer.llm.inherit")).tag("")
                            ForEach(LLMConfig.Provider.allCases, id: \.rawValue) { prov in
                                Text(prov.rawValue).tag(prov.rawValue)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 140)
                        TextField(LS("analyzer.llm.modelPlaceholder"), text: Binding(
                            get: { llmFeatures[feature]?.model ?? "" },
                            set: { value in
                                var s = llmFeatures[feature] ?? LLMFeatureSetting()
                                s.model = value
                                llmFeatures[feature] = s
                                saveLLMFeatures()
                            }
                        ))
                    }
                }
                .padding(.vertical, 2)
            }
        }

        Section("ListenBrainz") {
            HStack {
                SecureField(LS("settings.listenbrainzToken"), text: $lbToken)
                Button(lbSaved ? LS("analyzer.settings.saved") : LS("settings.save")) {
                    let trimmed = lbToken.trimmingCharacters(in: .whitespaces)
                    if trimmed.isEmpty {
                        KeychainStore.delete(key: "listenbrainz_token")
                    } else {
                        KeychainStore.save(key: "listenbrainz_token", value: trimmed)
                    }
                    lbSaved = true
                    Task { try? await Task.sleep(for: .seconds(2)); lbSaved = false }
                }
            }
            HStack {
                Button(lbLovesBusy ? "…" : (lbLovesResult.isEmpty ? LS("analyzer.settings.importLoves") : lbLovesResult)) {
                    lbLovesBusy = true
                    Task {
                        let n = await client.importListenBrainzLoves()
                        lbLovesResult = String(format: LS("analyzer.settings.lovesImported"), n)
                        lbLovesBusy = false
                    }
                }
                .disabled(lbLovesBusy)
                Toggle(LS("settings.importListenbrainzPlaylists"), isOn: Binding(
                    get: { client.lbPlaylistSyncEnabled },
                    set: { client.setListenBrainzPlaylistSync(enabled: $0) }
                ))
            }
            if !client.lbPlaylistSyncStatus.isEmpty {
                Text(client.lbPlaylistSyncStatus).font(.caption).foregroundStyle(.secondary)
            }
        }

        Section("Last.fm") {
            if lfConnected {
                LabeledContent(LS("settings.connectedAs"), value: lfUsername.isEmpty ? "✓" : lfUsername)
                HStack {
                    Button(client.lastfmImportInProgress ? "…" : LS("analyzer.settings.importHistory")) {
                        Task { await client.importLastfmHistory() }
                    }
                    .disabled(client.lastfmImportInProgress)
                    Button(LS("settings.disconnectLastfm"), role: .destructive) {
                        KeychainStore.delete(key: "lastfm_session_key")
                        KeychainStore.delete(key: "lastfm_username")
                        lfConnected = false; lfUsername = ""; lfStatus = ""
                    }
                }
                Toggle(LS("settings.importTopTracksAsPlaylists"), isOn: Binding(
                    get: { client.lastfmPlaylistSyncEnabled },
                    set: { client.setLastfmPlaylistSync(enabled: $0) }
                ))
                if !client.lastfmImportStatus.isEmpty {
                    Text(client.lastfmImportStatus).font(.caption).foregroundStyle(.secondary)
                }
            } else {
                SecureField(LS("settings.lastfmApiKey"), text: $lfApiKey)
                SecureField(LS("settings.lastfmApiSecret"), text: $lfApiSecret)
                if lfPendingToken == nil {
                    Button(LS("analyzer.settings.connectLastfm")) { Task { await lfStartAuth() } }
                        .disabled(lfBusy || lfApiKey.isEmpty || lfApiSecret.isEmpty)
                } else {
                    Button(LS("analyzer.settings.completeLastfm")) { Task { await lfCompleteAuth() } }
                        .disabled(lfBusy)
                }
            }
            if !lfStatus.isEmpty {
                Text(lfStatus).font(.caption).foregroundStyle(.secondary)
            }
        }

        Section("Discogs") {
            HStack {
                SecureField(LS("settings.personalAccessToken"), text: $discogsToken)
                Button(discogsSaved ? LS("analyzer.settings.saved") : LS("settings.save")) {
                    let trimmed = discogsToken.trimmingCharacters(in: .whitespaces)
                    if trimmed.isEmpty {
                        KeychainStore.delete(key: "discogs_token")
                    } else {
                        KeychainStore.save(key: "discogs_token", value: trimmed)
                    }
                    discogsSaved = true
                    Task { try? await Task.sleep(for: .seconds(2)); discogsSaved = false }
                }
            }
        }

        Section(LS("analyzer.enrichment.title")) {
            Picker(LS("analyzer.enrichment.mode"), selection: $enrichMode) {
                Text(LS("analyzer.enrichment.off")).tag(EnrichmentConfig.Mode.off)
                Text(LS("analyzer.enrichment.onDemand")).tag(EnrichmentConfig.Mode.onDemand)
                Text(LS("analyzer.enrichment.background")).tag(EnrichmentConfig.Mode.background)
            }
            Picker(LS("analyzer.enrichment.scope"), selection: $enrichScope) {
                Text(LS("analyzer.enrichment.scopeAll")).tag(EnrichmentConfig.Scope.all)
                Text(LS("analyzer.enrichment.scopeFavorites")).tag(EnrichmentConfig.Scope.favorites)
            }
            Picker(LS("analyzer.enrichment.ttl"), selection: $enrichTTLDays) {
                Text(LS("analyzer.enrichment.ttlUnlimited")).tag(0)
                Text(LS("analyzer.enrichment.ttl90")).tag(90)
                Text(LS("analyzer.enrichment.ttl365")).tag(365)
            }
            Toggle("Wikipedia", isOn: $enrichWikipedia)
            Toggle("MusicBrainz", isOn: $enrichMusicBrainz)
            Toggle("Deezer", isOn: $enrichDeezer)
            Toggle("TheAudioDB", isOn: $enrichAudioDB)
            Toggle("Discogs", isOn: $enrichDiscogs)
            Toggle("Genius", isOn: $enrichGenius)
            Toggle("Last.fm (Pro)", isOn: $enrichLastfm)
            HStack {
                SecureField(LS("analyzer.enrichment.geniusToken"), text: $geniusToken)
                Button(LS("settings.save")) {
                    let t = geniusToken.trimmingCharacters(in: .whitespacesAndNewlines)
                    if t.isEmpty { KeychainStore.delete(key: "genius_token") } else { KeychainStore.save(key: "genius_token", value: t) }
                    saveEnrichment()
                }
            }
            HStack {
                SecureField(LS("analyzer.enrichment.audiodbKey"), text: $audioDBKey)
                Button(LS("settings.save")) {
                    let k = audioDBKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    if k.isEmpty { KeychainStore.delete(key: "audiodb_api_key") } else { KeychainStore.save(key: "audiodb_api_key", value: k) }
                    saveEnrichment()
                }
            }
            if !enrichSpaceSummary.isEmpty {
                LabeledContent(LS("analyzer.enrichment.spaceUsed"), value: enrichSpaceSummary)
            }
            HStack {
                TextField(LS("analyzer.enrichment.storageHint"), text: $enrichStoragePath)
                Button(LS("analyzer.enrichment.chooseFolder")) {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.canCreateDirectories = true
                    if panel.runModal() == .OK, let url = panel.url {
                        enrichStoragePath = url.path
                    }
                }
                Button(LS("settings.save")) {
                    Task { await applyEnrichmentStorage() }
                }
                if !enrichStoragePath.isEmpty {
                    Button(LS("analyzer.enrichment.useDefault")) {
                        enrichStoragePath = ""
                        Task { await applyEnrichmentStorage() }
                    }
                }
            }
            if let err = enrichStorageError {
                Text(err).font(.caption).foregroundStyle(.red)
            }
            Text(LS("analyzer.enrichment.help")).font(.caption).foregroundStyle(.secondary)
            .onChange(of: enrichMode) { _, _ in saveEnrichment() }
            .onChange(of: enrichScope) { _, _ in saveEnrichment() }
            .onChange(of: enrichTTLDays) { _, _ in saveEnrichment() }
            .onChange(of: enrichWikipedia) { _, _ in saveEnrichment() }
            .onChange(of: enrichMusicBrainz) { _, _ in saveEnrichment() }
            .onChange(of: enrichDiscogs) { _, _ in saveEnrichment() }
            .onChange(of: enrichLastfm) { _, _ in saveEnrichment() }
            .onChange(of: enrichDeezer) { _, _ in saveEnrichment() }
            .onChange(of: enrichAudioDB) { _, _ in saveEnrichment() }
            .onChange(of: enrichGenius) { _, _ in saveEnrichment() }
        }

        Section(LS("analyzer.settings.dataset")) {
            Text(String(format: LS("analyzer.settings.datasetHelp"), model.stats.isrc, model.stats.total))
                .font(.caption).foregroundStyle(.secondary)
            TextField("metadata.db", text: Binding(
                get: { model.datasetSidecarPath },
                set: { model.datasetSidecarPath = $0 }
            ))
        }

        Section(LS("analyzer.unified.title")) {
            Picker(LS("analyzer.unified.language"), selection: $playlistLanguage) {
                Text("Nederlands").tag("dutch")
                Text("English").tag("english")
            }
            TextField(LS("analyzer.unified.m3uDir"), text: $roonPlaylistDir)
            if roonPlaylistDir.trimmingCharacters(in: .whitespaces).isEmpty, let folder = RoonM3U8Exporter.defaultDirectory {
                Text(String(format: LS("analyzer.unified.m3uDefault"), folder)).font(.caption).foregroundStyle(.secondary)
            }
            TextField(LS("analyzer.unified.lbUser"), text: $listenBrainzUser)
            Toggle(LS("analyzer.unified.weather"), isOn: $weatherEnabled)
            if weatherEnabled {
                HStack {
                    TextField("52.37", text: $weatherLatText).frame(width: 90)
                    TextField("4.90", text: $weatherLonText).frame(width: 90)
                    Spacer()
                }
            }
            Button(unifiedSaved ? LS("analyzer.settings.saved") : LS("settings.save")) {
                SmartMixGenerator.playlistLanguage = playlistLanguage
                RoonM3U8Exporter.playlistDirectory = roonPlaylistDir.trimmingCharacters(in: .whitespaces)
                UserDefaults.standard.set(listenBrainzUser.trimmingCharacters(in: .whitespaces), forKey: "listenbrainz_user")
                UserDefaults.standard.set(weatherEnabled, forKey: "weather_enabled")
                if let lat = Double(weatherLatText.replacingOccurrences(of: ",", with: ".")) {
                    UserDefaults.standard.set(lat, forKey: "weather_lat")
                }
                if let lon = Double(weatherLonText.replacingOccurrences(of: ",", with: ".")) {
                    UserDefaults.standard.set(lon, forKey: "weather_lon")
                }
                unifiedSaved = true
                Task { try? await Task.sleep(for: .seconds(2)); unifiedSaved = false }
            }
        }

        Section(LS("analyzer.settings.discovery")) {
            Toggle(LS("analyzer.settings.dwEnabled"), isOn: $dwEnabled)
                .onChange(of: dwEnabled) { _, v in client.discoverWeeklyEnabled = v }
            Stepper(String(format: LS("analyzer.settings.dwInterval"), dwInterval), value: $dwInterval, in: 1...30)
                .onChange(of: dwInterval) { _, v in client.discoverWeeklyIntervalDays = v }
            Stepper(String(format: LS("analyzer.settings.dwCount"), dwCount), value: $dwCount, in: 10...60, step: 5)
                .onChange(of: dwCount) { _, v in client.discoverWeeklyTrackCount = v }
            Stepper(String(format: LS("analyzer.settings.dwExclusion"), dwExclusion), value: $dwExclusion, in: 0...90)
                .onChange(of: dwExclusion) { _, v in client.discoverWeeklyExclusionDays = v }
            Toggle(LS("analyzer.settings.dwLB"), isOn: $dwLBEnrich)
                .onChange(of: dwLBEnrich) { _, v in client.discoverWeeklyListenBrainzEnrich = v }
            Button(dwRefreshing ? "…" : LS("analyzer.settings.dwRefresh")) {
                dwRefreshing = true
                Task {
                    _ = await client.refreshDiscoverWeekly()
                    dwRefreshing = false
                }
            }
            .disabled(dwRefreshing)

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                Text(LS("analyzer.settings.adventurousness"))
                Slider(value: $discAdventure, in: 0...1, step: 0.05)
                    .onChange(of: discAdventure) { _, v in client.discoveryAdventurousness = v }
            }
            Stepper(String(format: LS("analyzer.settings.cooldown"), discCooldown), value: $discCooldown, in: 7...180)
                .onChange(of: discCooldown) { _, v in client.discoveryRejectionCooldownDays = v }

            DisclosureGroup(LS("analyzer.settings.producers")) {
                ForEach(RoonClient.discoveryProducers, id: \.id) { producer in
                    Toggle(producerLabel(producer.id), isOn: Binding(
                        get: { !discDisabled.contains(producer.id) },
                        set: { enabled in
                            if enabled {
                                discDisabled.remove(producer.id)
                            } else {
                                discDisabled.insert(producer.id)
                            }
                            client.discoveryDisabledProducers = discDisabled
                        }
                    ))
                }
            }
        }
    }

    // MARK: - Maintenance Tab

    @ViewBuilder
    private var maintenanceTab: some View {
        @Bindable var model = model
        Section(LS("analyzer.settings.general")) {
            Picker(LS("settings.language"), selection: $appLanguage) {
                ForEach(LocalePreference.allCases) { Text($0.label).tag($0) }
            }
            Picker(LS("analyzer.settings.logLevel"), selection: $model.logLevelRaw) {
                ForEach(logLevelOptions, id: \.1) { Text($0.0).tag($0.1) }
            }
            NavigationLink {
                LogConsoleView()
            } label: {
                Label(LS("settings.viewShareLog"), systemImage: "doc.text.magnifyingglass")
            }
        }

        Section(LS("analyzer.settings.database")) {
            LabeledContent(LS("analyzer.settings.dbSize"), value: AnalyzerFormatters.bytes(model.stats.databaseSizeBytes))
            LabeledContent(LS("analyzer.settings.memory"), value: "\(model.memoryUsageMB) MB")
            HStack(spacing: 10) {
                Button(LS("analyzer.maintenance.backup")) { model.backupDatabase() }
                Button(LS("analyzer.maintenance.vacuum")) { model.vacuumDatabase() }
                Button(LS("analyzer.maintenance.revealData")) {
                    let dir = (model.databasePath as NSString).deletingLastPathComponent
                    NSWorkspace.shared.selectFile(model.databasePath, inFileViewerRootedAtPath: dir)
                }
            }
            if let s = model.maintenanceStatus {
                Text(s).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }

        Section(LS("settings.about")) {
            LabeledContent(LS("settings.version"), value: "v\(AnalyzerUpdater.currentVersion)")
            HStack {
                Button(updater.isChecking ? "…" : LS("analyzer.update.checkNow")) {
                    Task { updater.available = await updater.check() }
                }
                .disabled(updater.isChecking)
                if let url = URL(string: "https://github.com/Georgemvp/roonsage/releases") {
                    Button(LS("analyzer.update.releaseNotes")) { openURL(url) }
                }
                if let url = URL(string: "https://github.com/Georgemvp/roonsage") {
                    Button("GitHub") { openURL(url) }
                }
            }
            if let msg = updater.statusMessage {
                Text(msg).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Helpers

    private func producerLabel(_ id: String) -> String {
        switch id {
        case "similar-artist-web": LS("analyzer.producer.similarArtistWeb")
        case "charts": LS("analyzer.producer.charts")
        case "release-radar": LS("analyzer.producer.releaseRadar")
        case "gap-fill": LS("analyzer.producer.gapFill")
        case "artist-relationships": LS("analyzer.producer.artistRelationships")
        case "listenbrainz-radio": LS("analyzer.producer.listenbrainzRadio")
        case "listenbrainz-exploration": LS("analyzer.producer.listenbrainzExploration")
        case "ai-picks": LS("analyzer.producer.aiPicks")
        case "discogs-labels": LS("analyzer.producer.discogsLabels")
        case "deezer-related": LS("analyzer.producer.deezerRelated")
        default: id
        }
    }

    private func loadState() {
        guard !model.isDemoMode else {
            llmProvider = .ollama
            llmBaseURL = "http://localhost:11434"
            llmModel = "llama3.1"
            return
        }
        lbToken = KeychainStore.load(key: "listenbrainz_token") ?? ""
        discogsToken = KeychainStore.load(key: "discogs_token") ?? ""
        lfApiKey = KeychainStore.load(key: "lastfm_api_key") ?? ""
        lfApiSecret = KeychainStore.load(key: "lastfm_api_secret") ?? ""
        lfUsername = KeychainStore.load(key: "lastfm_username") ?? ""
        lfConnected = !(KeychainStore.load(key: "lastfm_session_key") ?? "").isEmpty
        let cfg = LLMConfigStore.load()
        llmProvider = cfg.provider
        llmBaseURL = cfg.baseURL
        llmModel = cfg.model
        llmApiKey = cfg.apiKey
        llmFeatures = LLMConfigStore.loadFeatureSettings()
        dwEnabled = client.discoverWeeklyEnabled
        dwInterval = client.discoverWeeklyIntervalDays
        dwCount = client.discoverWeeklyTrackCount
        dwExclusion = client.discoverWeeklyExclusionDays
        dwLBEnrich = client.discoverWeeklyListenBrainzEnrich
        discAdventure = client.discoveryAdventurousness
        discDisabled = client.discoveryDisabledProducers
        discCooldown = client.discoveryRejectionCooldownDays
        let webPort = UserDefaults.standard.integer(forKey: "unified_web_port")
        unifiedWebPortText = webPort > 0 ? String(webPort) : ""
        playlistLanguage = SmartMixGenerator.playlistLanguage.lowercased()
        roonPlaylistDir = RoonM3U8Exporter.playlistDirectory
        listenBrainzUser = UserDefaults.standard.string(forKey: "listenbrainz_user") ?? ""
        weatherEnabled = WeatherService.isEnabled
        weatherLatText = String(format: "%.2f", WeatherService.latitude)
        weatherLonText = String(format: "%.2f", WeatherService.longitude)
        let enrich = EnrichmentConfig.load()
        enrichMode = enrich.mode
        enrichScope = enrich.scope
        enrichTTLDays = enrich.ttlDays
        enrichWikipedia = enrich.wikipediaEnabled
        enrichMusicBrainz = enrich.musicBrainzEnabled
        enrichDiscogs = enrich.discogsEnabled
        enrichLastfm = enrich.lastfmEnabled
        enrichDeezer = enrich.deezerEnabled
        enrichAudioDB = enrich.audioDBEnabled
        enrichGenius = enrich.geniusEnabled
        geniusToken = KeychainStore.load(key: "genius_token") ?? ""
        audioDBKey = KeychainStore.load(key: "audiodb_api_key") ?? ""
        enrichStoragePath = enrich.storagePath
        Task { await refreshEnrichmentSpace() }
    }

    private func refreshEnrichmentSpace() async {
        guard let db = client.database else { return }
        let s = await db.enrichmentSummaryCounts()
        let size = ByteCountFormatter.string(fromByteCount: s.dataBytes, countStyle: .file)
        enrichSpaceSummary = String(format: LS("analyzer.enrichment.spaceSummary"), size, s.artists, s.albums, s.songs)
    }

    private func saveEnrichment() {
        EnrichmentConfig.save(EnrichmentConfig(
            mode: enrichMode,
            scope: enrichScope,
            ttlDays: enrichTTLDays,
            wikipediaEnabled: enrichWikipedia,
            musicBrainzEnabled: enrichMusicBrainz,
            discogsEnabled: enrichDiscogs,
            lastfmEnabled: enrichLastfm,
            deezerEnabled: enrichDeezer,
            audioDBEnabled: enrichAudioDB,
            geniusEnabled: enrichGenius,
            storagePath: EnrichmentConfig.load().storagePath
        ))
    }

    private func applyEnrichmentStorage() async {
        let trimmed = enrichStoragePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = EnrichmentConfig.load().storagePath
        guard trimmed != current else { return }
        do {
            _ = try await EnrichmentStore.shared.validateAndPrepare(rawPath: trimmed)
            if let db = client.database {
                _ = try await EnrichmentStore.shared.migrate(from: current, to: trimmed, libraryDB: db)
            }
            var updated = EnrichmentConfig.load()
            updated.storagePath = trimmed
            EnrichmentConfig.save(updated)
            enrichStoragePath = trimmed
            enrichStorageError = nil
            await refreshEnrichmentSpace()
            await client.unifiedRouter?.clearHostCache()
        } catch {
            enrichStorageError = error.localizedDescription
        }
    }

    private func saveLLMFeatures() {
        LLMConfigStore.saveFeatureSettings(llmFeatures)
        Task { await client.unifiedRouter?.clearHostCache() }
    }

    private func featureTitle(_ feature: LLMFeature) -> String {
        switch feature {
        case .mix: LS("analyzer.llm.feature.mix.title")
        case .host: LS("analyzer.llm.feature.host.title")
        case .prompt: LS("analyzer.llm.feature.prompt.title")
        case .album: LS("analyzer.llm.feature.album.title")
        case .discovery: LS("analyzer.llm.feature.discovery.title")
        case .chat: LS("analyzer.llm.feature.chat.title")
        }
    }

    private func featureHelp(_ feature: LLMFeature) -> String {
        switch feature {
        case .mix: LS("analyzer.llm.feature.mix.help")
        case .host: LS("analyzer.llm.feature.host.help")
        case .prompt: LS("analyzer.llm.feature.prompt.help")
        case .album: LS("analyzer.llm.feature.album.help")
        case .discovery: LS("analyzer.llm.feature.discovery.help")
        case .chat: LS("analyzer.llm.feature.chat.help")
        }
    }

    private func lfStartAuth() async {
        lfBusy = true; defer { lfBusy = false }
        let key = lfApiKey.trimmingCharacters(in: .whitespaces)
        let secret = lfApiSecret.trimmingCharacters(in: .whitespaces)
        KeychainStore.save(key: "lastfm_api_key", value: key)
        KeychainStore.save(key: "lastfm_api_secret", value: secret)
        guard let token = await LastfmClient.shared.getToken(apiKey: key, apiSecret: secret) else {
            lfStatus = LS("analyzer.settings.lastfmFailed")
            return
        }
        lfPendingToken = token
        if let url = LastfmClient.shared.authURL(apiKey: key, token: token) { openURL(url) }
        lfStatus = LS("analyzer.settings.lastfmApprove")
    }

    private func lfCompleteAuth() async {
        guard let token = lfPendingToken else { return }
        lfBusy = true; defer { lfBusy = false }
        let key = lfApiKey.trimmingCharacters(in: .whitespaces)
        let secret = lfApiSecret.trimmingCharacters(in: .whitespaces)
        guard let session = await LastfmClient.shared.getSession(apiKey: key, apiSecret: secret, token: token) else {
            lfStatus = LS("analyzer.settings.lastfmFailed")
            return
        }
        KeychainStore.save(key: "lastfm_session_key", value: session.key)
        KeychainStore.save(key: "lastfm_username", value: session.name)
        lfUsername = session.name
        lfConnected = true
        lfPendingToken = nil
        lfStatus = ""
    }
}
