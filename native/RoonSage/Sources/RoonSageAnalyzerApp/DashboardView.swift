import AppKit
import RoonSageCore
import RoonSageLocalization
import SwiftUI

@MainActor
struct DashboardView: View {
    @Environment(RoonClient.self) private var client
    @Environment(AnalyzerModel.self) private var model
    @Environment(AnalyzerUpdater.self) private var updater
    var navigateTo: (AnalyzerRootView.Section) -> Void = { _ in }
    @State private var confirmRestore = false
    /// Why the web page cannot be reached; `listenProblem` is not observable, so this view looks every few seconds.
    @State private var serverProblem: String?

    private let columns = [
        GridItem(.adaptive(minimum: 320), spacing: 16)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header

                if let u = updater.available {
                    updateBanner(u)
                }

                if let failure = updater.installFailure {
                    warningBanner(icon: "arrow.down.circle.dotted", color: .orange,
                                  title: failure, message: LS("analyzer.update.installFailedHelp"))
                }

                if !model.isDemoMode, client.database == nil {
                    warningBanner(icon: "externaldrive.badge.xmark", color: .red,
                                  title: LS("analyzer.banner.libraryTitle"), message: LS("analyzer.banner.libraryBody"))
                }
                soundModelBanner
                if let serverProblem {
                    warningBanner(icon: "network.slash", color: .red,
                                  title: LS("analyzer.banner.serverTitle"), message: serverProblem)
                }

                if let problem = model.databaseProblem {
                    warningBanner(
                        icon: "externaldrive.badge.xmark",
                        color: .red,
                        title: LS("analyzer.banner.databaseTitle"),
                        message: String(format: model.restorableBackup == nil ? LS("analyzer.banner.databaseBodyNoBackup")
                                            : LS("analyzer.banner.databaseBody"), problem),
                        actionTitle: model.restorableBackup == nil ? nil : LS("analyzer.banner.restoreBackup"),
                        action: { confirmRestore = true }
                    )
                } else if model.volumeMissing {
                    warningBanner(
                        icon: "externaldrive.badge.exclamationmark",
                        color: .red,
                        title: LS("analyzer.banner.volumeMissingTitle"),
                        message: String(format: LS("analyzer.banner.volumeMissingBody"), model.musicPath)
                    )
                } else if !model.diagnostics.activeAlerts.isEmpty {
                    warningBanner(
                        icon: "stethoscope",
                        color: model.diagnostics.overallStatus == "critical" ? .red : .orange,
                        title: String(format: LS("analyzer.diagnostics.bannerTitle"), model.diagnostics.activeAlerts.count),
                        message: model.diagnostics.activeAlerts.first?.detail ?? LS("analyzer.banner.issuesBody"),
                        actionTitle: LS("analyzer.diagnostics.openButton"),
                        action: { navigateTo(.diagnostics) }
                    )
                } else if model.totalIssueCount > 0 || model.stats.unreadableCount > 0 {
                    let bannerTitle: String = {
                        if model.totalIssueCount == 0 {
                            return String(format: LS("analyzer.banner.unreadableOnlyTitle"),
                                          AnalyzerFormatters.number(model.stats.unreadableCount))
                        }
                        return String(format: LS("analyzer.banner.issuesTitle"), model.stats.unreadableCount, model.totalIssueCount)
                    }()
                    warningBanner(
                        icon: "exclamationmark.triangle.fill",
                        color: .orange,
                        title: bannerTitle,
                        message: LS("analyzer.banner.issuesBody"),
                        actionTitle: LS("analyzer.banner.viewProblems"),
                        action: { navigateTo(.analysis) }
                    )
                }

                LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                    aiCuratorCard
                    libraryCard
                    clapCard
                    serverCard
                    integrationsCard
                }

                if model.isAnyWorkerActive {
                    activePipelineCard
                }

                if !model.status.isEmpty {
                    Text(model.status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            .padding(24)
        }
        .navigationTitle(LS("analyzer.nav.overview"))
        .task {
            while !Task.isCancelled {
                serverProblem = model.isDemoMode ? nil : LibraryShareServer.listenProblem
                try? await Task.sleep(for: .seconds(4))
            }
        }
        .confirmationDialog(LS("analyzer.banner.restoreBackup"), isPresented: $confirmRestore) {
            Button(LS("analyzer.banner.restoreBackup"), role: .destructive) { model.restoreBackupAndRelaunch() }
        } message: {
            Text(String(format: LS("analyzer.banner.restoreConfirm"),
                        ((model.restorableBackup ?? "") as NSString).lastPathComponent))
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    let token = model.isDemoMode ? model.demoAccessToken : LibraryShareServer.currentToken()
                    let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? token
                    let rawURL = encoded.isEmpty ? "http://127.0.0.1:5767" : "http://127.0.0.1:5767/#token=\(encoded)"
                    if let url = URL(string: rawURL) {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label(LS("analyzer.action.openWebapp"), systemImage: "sparkles")
                }

                if model.isAnyWorkerActive && !model.isPausedAll {
                    Button {
                        model.pauseAll()
                    } label: {
                        Label(LS("analyzer.action.pauseAll"), systemImage: "pause.fill")
                    }
                } else {
                    Button {
                        model.runFullPipeline()
                    } label: {
                        Label(LS("analyzer.action.analyzeNow"), systemImage: "play.fill")
                    }
                    .disabled(model.musicPath.isEmpty)
                }

                Button {
                    model.refresh()
                    model.refreshVolumeState()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help(LS("analyzer.action.refresh"))
            }
        }
        .onAppear {
            model.refresh()
            model.refreshVolumeState()
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0x94/255, green: 0x88/255, blue: 1), Color(red: 0x56/255, green: 0x44/255, blue: 0xcf/255)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 44, height: 44)
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("RoonSage Analyzer")
                        .font(.title2.bold())
                    StatusPill(text: overallStatusLabel, color: overallStatusColor)
                }
                Text(String(format: LS("analyzer.dashboard.subtitle"), AnalyzerUpdater.currentVersion))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var overallStatusLabel: String {
        if model.volumeMissing { return LS("analyzer.state.volumeMissing") }
        if model.isPausedAll { return LS("analyzer.state.paused") }
        if model.isAnyWorkerActive { return LS("analyzer.state.working") }
        if model.isServing { return LS("analyzer.state.active") }
        return LS("analyzer.state.idle")
    }

    private var overallStatusColor: Color {
        if model.volumeMissing { return .red }
        if model.isPausedAll { return .orange }
        if model.isAnyWorkerActive { return .blue }
        if model.isServing { return .green }
        return .secondary
    }

    // MARK: - KPI Cards

    private var aiCuratorCard: some View {
        let configured = model.isDemoMode ? true : model.llmConfigured
        let modelName = model.isDemoMode ? "Mistral 5 Flash" : model.llmModelLabel
        let modeLabel = model.libraryMode == .plexAndRoon ? LS("analyzer.mode.plexAndRoon") : LS("analyzer.mode.roonOnly")

        return AnalyzerCard(
            title: LS("analyzer.card.aiCurator"),
            icon: "sparkles",
            tint: .indigo,
            trailingBadge: configured ? LS("analyzer.ai.badgeReady") : LS("analyzer.ai.badgeSetup"),
            trailingColor: configured ? .green : .orange
        ) {
            Text(configured ? modelName : LS("analyzer.ai.notConfigured"))
                .font(.headline)
                .lineLimit(1)
            Text(String(format: LS("analyzer.ai.modeSummary"), modeLabel))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            HStack(spacing: 12) {
                Button(LS("analyzer.ai.openStudio")) {
                    let token = model.isDemoMode ? model.demoAccessToken : LibraryShareServer.currentToken()
                    let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? token
                    let rawURL = encoded.isEmpty ? "http://127.0.0.1:5767/#maken" : "http://127.0.0.1:5767/#token=\(encoded)"
                    if let url = URL(string: rawURL) {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.link)
                .font(.caption)
                Button(LS("analyzer.ai.configure")) { navigateTo(.settings) }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
    }

    private var libraryCard: some View {
        let pct = model.stats.total > 0 ? Int((Double(model.stats.clapV3) / Double(model.stats.total) * 100).rounded()) : 0
        return AnalyzerCard(
            title: LS("analyzer.card.library"),
            icon: "music.note.list",
            tint: .blue,
            trailingBadge: model.isWatchingFolder ? LS("analyzer.card.liveWatch") : nil,
            trailingColor: .green
        ) {
            Text(String(format: LS("analyzer.card.tracksAnalyzed"), AnalyzerFormatters.number(model.stats.total)))
                .font(.title3.bold().monospacedDigit())
            Text(String(format: LS("analyzer.card.clapCoverage"), AnalyzerFormatters.number(model.stats.clapV3), pct))
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(String(format: LS("analyzer.card.taggedAndLoudness"),
                        AnalyzerFormatters.number(model.stats.clapTagged),
                        AnalyzerFormatters.number(model.stats.loudness)))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button(LS("analyzer.card.openPipeline")) { navigateTo(.analysis) }
                .buttonStyle(.link)
                .font(.caption)
        }
    }

    private var clapCard: some View {
        let badge: (String, Color) = {
            switch model.clapLoadState {
            case .ready:      return (LS("analyzer.clap.badgeReady"), .green)
            case .loading:    return (LS("analyzer.clap.badgeLoading"), .blue)
            case .downloading: return (LS("analyzer.clap.badgeDownloading"), .blue)
            case .missing:    return (LS("analyzer.clap.badgeMissing"), .orange)
            case .failed:     return (LS("analyzer.clap.badgeError"), .red)
            case .idle:       return (LS("analyzer.state.idle"), .secondary)
            }
        }()

        return AnalyzerCard(
            title: LS("analyzer.card.clap"),
            icon: "brain.head.profile",
            tint: .purple,
            trailingBadge: badge.0,
            trailingColor: badge.1
        ) {
            switch model.clapLoadState {
            case .ready(let version, let canText):
                Text(version).font(.headline)
                Text(canText ? LS("analyzer.clap.textSearchReady") : LS("analyzer.clap.audioOnly"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .loading:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(LS("analyzer.clap.loading")).font(.callout)
                }
            case .downloading(let progress):
                ProgressView(value: progress)
                Text(String(format: LS("analyzer.clap.downloading"), Int((progress * 100).rounded())))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            case .missing, .idle:
                Text(LS("analyzer.clap.missing"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button(LS("analyzer.clap.downloadButton")) { model.downloadCLAPModel() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            case .failed(let msg):
                Text(msg).font(.caption).foregroundStyle(.orange).lineLimit(2)
                Button(LS("analyzer.clap.retry")) { model.downloadCLAPModel() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
    }

    private var serverCard: some View {
        let host = model.localAddresses.first ?? "127.0.0.1"
        let endpoint = "http://\(host):\(model.port)"
        return AnalyzerCard(
            title: LS("analyzer.card.server"),
            icon: "dot.radiowaves.left.and.right",
            tint: model.isServing ? .green : .secondary,
            trailingBadge: model.isServing ? LS("analyzer.state.active") : LS("analyzer.sidebar.stopped"),
            trailingColor: model.isServing ? .green : .secondary
        ) {
            HStack(spacing: 6) {
                Text(endpoint)
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                CopyButton(text: endpoint)
            }
            Text(String(format: LS("analyzer.card.ports"), model.port, "5767"))
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(String(format: LS("analyzer.card.resources"), model.memoryUsageMB, AnalyzerFormatters.bytes(model.stats.databaseSizeBytes)))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private var integrationsCard: some View {
        let approved = model.isDemoMode ? model.demoApprovedDevices.count : LibraryShareServer.approvedDevices().count
        let pending = model.isDemoMode ? model.demoPendingDevices.count : LibraryShareServer.pendingDevices().count
        let plexLinked = model.isDemoMode ? true : client.plexLinked
        let roonConfigured = model.isDemoMode ? false : (client.savedHost != nil || client.connectionState.isConnected)

        return AnalyzerCard(
            title: LS("analyzer.card.integrations"),
            icon: "link",
            tint: .teal,
            trailingBadge: pending > 0 ? String(format: LS("analyzer.card.pendingCount"), pending) : nil,
            trailingColor: .orange
        ) {
            HStack(spacing: 6) {
                Circle().fill(plexLinked ? Color.green : Color.secondary).frame(width: 7, height: 7)
                Text(plexLinked ? LS("analyzer.card.plexLinked") : LS("analyzer.card.plexOptional"))
                    .font(.caption)
            }
            HStack(spacing: 6) {
                Circle()
                    .fill(client.connectionState.isConnected ? Color.green : (roonConfigured ? Color.orange : Color.secondary))
                    .frame(width: 7, height: 7)
                Text(roonConfigured ? client.connectionState.label : LS("analyzer.card.roonOptional"))
                    .font(.caption)
                    .lineLimit(1)
                if roonConfigured && !client.connectionState.isConnected {
                    Spacer()
                    Button(LS("analyzer.action.reconnect")) { reconnectRoon() }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
            }
            Text(String(format: LS("analyzer.card.devicesApproved"), approved))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button(LS("analyzer.card.manageDevices")) { navigateTo(.network) }
                .buttonStyle(.link)
                .font(.caption)
        }
    }

    // MARK: - Active Pipeline Card

    @ViewBuilder
    private var activePipelineCard: some View {
        AnalyzerCard(
            title: LS("analyzer.card.activeWork"),
            icon: "gearshape.2",
            tint: .blue
        ) {
            if model.isAnalyzing, let p = model.analyze {
                VStack(alignment: .leading, spacing: 4) {
                    if p.total > 0 {
                        ProgressView(value: Double(p.done + p.failed) / Double(p.total))
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    Text(AnalyzerFormatters.walk(p))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            } else if model.isKeyBackfilling, let p = model.keyProgress {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: p.total > 0 ? Double(p.done) / Double(p.total) : 0)
                    Text(String(format: LS("analyzer.stage.keysActive"), p.done, p.total))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            } else if model.isLoudnessBackfilling, let p = model.loudness {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: p.total > 0 ? Double(p.done) / Double(p.total) : 0)
                    Text(String(format: LS("analyzer.stage.loudnessActive"), p.done, p.total))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(activeSummaryText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var activeSummaryText: String {
        var parts: [String] = []
        if model.isTagging { parts.append(LS("analyzer.stage.tags")) }
        if model.isBackfilling { parts.append(LS("analyzer.stage.attributes")) }
        if model.isIdentityBackfilling { parts.append(LS("analyzer.stage.identity")) }
        if model.isLyricsBackfilling { parts.append(LS("analyzer.stage.lyrics")) }
        if model.isEnriching { parts.append(LS("analyzer.stage.mbGenres")) }
        if model.isDeezerGenreEnriching { parts.append(LS("analyzer.stage.deezerGenres")) }
        if model.isPopularityEnriching { parts.append(LS("analyzer.stage.popularity")) }
        if model.isCalibrating { parts.append(LS("analyzer.stage.calibration")) }
        return parts.joined(separator: " · ")
    }

    // MARK: - Banners

    private func updateBanner(_ info: AnalyzerUpdater.UpdateInfo) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(.blue)
            Text(String(format: LS("analyzer.update.available"), info.version))
                .font(.callout.weight(.medium))
            Spacer()
            if let rawURL = info.releaseURL, let url = URL(string: rawURL) {
                Link(LS("analyzer.update.releaseNotes"), destination: url)
                    .font(.caption)
            }
            if updater.isInstalling {
                ProgressView().controlSize(.small)
            } else {
                Button(LS("analyzer.update.install")) {
                    Task { await updater.installUpdate() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    /// The sound model is not part of the app. Until it is there this stands at the top, with one button; the rest
    /// (checking, installing, going through the music again) happens by itself.
    @ViewBuilder
    private var soundModelBanner: some View {
        switch model.clapLoadState {
        case .missing:
            soundModelBox(message: LS("analyzer.sound.body"), button: LS("analyzer.sound.button"))
        case .failed(let problem):
            soundModelBox(message: problem, button: LS("analyzer.clap.retry"))
        case .downloading(let progress):
            soundModelBox(message: LS("analyzer.sound.busy"), progress: progress)
        case .idle, .loading, .ready:
            EmptyView()
        }
    }

    private func soundModelBox(message: String, button: String? = nil, progress: Double? = nil) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "waveform.badge.magnifyingglass").font(.title2).foregroundStyle(.purple)
            VStack(alignment: .leading, spacing: 4) {
                Text(progress == nil ? LS("analyzer.sound.title") : LS("analyzer.sound.busyTitle")).font(.headline)
                Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let progress {
                    HStack(spacing: 10) {
                        ProgressView(value: progress)
                        Text("\(Int((progress * 100).rounded()))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Button(LS("analyzer.onboarding.soundCancel")) { model.cancelCLAPDownload() }.controlSize(.small)
                    }
                }
            }
            Spacer(minLength: 0)
            if let button {
                Button { model.downloadCLAPModel() } label: { Label(button, systemImage: "arrow.down.circle.fill") }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
        }
        .padding(16)
        .background(Color.purple.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.purple.opacity(0.3), lineWidth: 1))
    }

    private func warningBanner(icon: String, color: Color, title: String, message: String,
                               actionTitle: String? = nil, action: (() -> Void)? = nil) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(12)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(color.opacity(0.25), lineWidth: 1)
        )
    }

    private func reconnectRoon() {
        Task {
            await client.disconnect()
            if let host = client.savedHost {
                await client.connect(host: host, port: client.savedPort)
            } else {
                await client.discoverAndConnect()
            }
        }
    }
}
