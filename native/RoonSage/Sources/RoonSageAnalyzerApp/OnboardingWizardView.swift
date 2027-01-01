import AppKit
import RoonSageCore
import RoonSageLocalization
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct OnboardingWizardView: View {
    @Environment(AnalyzerModel.self) private var model
    @Environment(RoonClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var step: Int
    @State private var showFolderPicker = false
    private enum AIChoice: Hashable { case current, apple, key, none }
    @State private var aiChoice: AIChoice
    /// The AI that already works here; the guide proposes to keep it.
    private let savedAI: String?
    @State private var aiProvider: LLMConfig.Provider = .gemini
    @State private var aiAPIKey = ""
    @State private var aiTesting = false
    @State private var aiTestResult: (ok: Bool, text: String)?
    @State private var phoneTicket: String?
    private let totalSteps = 4

    /// The Music folder of this Mac, as a proposal: most people only have to press Next.
    private let suggestedFolder: String? = {
        guard let url = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first,
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url.path
    }()
    /// `startAt` is for the pictures in the README.
    init(startAt step: Int = 0, savedAI: String? = LLMConfigStore.isUsable() ? LLMConfigStore.load().provider.rawValue : nil) {
        _step = State(initialValue: step)
        self.savedAI = savedAI
        _aiChoice = State(initialValue: savedAI != nil ? .current : EditorialTranslator.isAppleIntelligenceAvailable ? .apple : .none)
    }

    private var chosenFolder: String { model.musicPath.isEmpty ? (suggestedFolder ?? "") : model.musicPath }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(24)
            Divider()
            footer
        }
        .frame(width: 560, height: 580)
        .fileImporter(isPresented: $showFolderPicker, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                model.musicPath = url.path
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(LS("analyzer.onboarding.title"))
                    .font(.headline)
                Text(String(format: LS("analyzer.onboarding.step"), step + 1, totalSteps))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case 0:
            folderStepView
        case 1:
            roonStepView
        case 2:
            aiStepView
        default:
            ScrollView { readyStepView }
        }
    }

    private var folderStepView: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 14) {
            stepTitle(LS("analyzer.onboarding.folderTitle"), LS("analyzer.onboarding.folderBody"))
            HStack(spacing: 10) {
                Image(systemName: "folder.fill")
                    .foregroundStyle(chosenFolder.isEmpty ? Color.secondary : Color.accentColor)
                    .accessibilityHidden(true)
                Text(chosenFolder.isEmpty ? LS("analyzer.library.noFolder") : chosenFolder)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .foregroundStyle(chosenFolder.isEmpty ? .secondary : .primary)
                Spacer()
                Button(LS("analyzer.library.choose")) { showFolderPicker = true }
                    .buttonStyle(.bordered)
            }
            .wizardBox()
            VStack(alignment: .leading, spacing: 4) {
                Toggle(LS("analyzer.onboarding.plexToggle"), isOn: Binding(
                    get: { model.libraryMode == .plexAndRoon },
                    set: { model.libraryMode = $0 ? .plexAndRoon : .roonOnly }
                ))
                caption(LS("analyzer.onboarding.plexHelp"))
            }
            .wizardBox()
        }
    }

    private var readyStepView: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 14) {
            stepTitle(LS("analyzer.onboarding.readyTitle"), LS("analyzer.onboarding.readyBody"))
            HStack(alignment: .top, spacing: 16) {
                if let phoneLink {
                    QRCodeView(string: phoneLink, size: 96)
                        .accessibilityLabel(LS("analyzer.onboarding.phoneTitle"))
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(LS("analyzer.onboarding.phoneTitle")).font(.subheadline.weight(.semibold))
                    caption(LS("analyzer.onboarding.phoneBody"))
                    Button(action: openWebPage) {
                        Label(LS("analyzer.onboarding.openWebapp"), systemImage: "safari")
                    }
                    .buttonStyle(.bordered)
                }
            }
            .wizardBox()
            soundModelBox
            VStack(alignment: .leading, spacing: 4) {
                Toggle(LS("analyzer.onboarding.lookups"), isOn: Binding(
                    get: { model.autoEnrich || model.autoDeezerGenre || model.autoPopularity },
                    set: { model.autoEnrich = $0; model.autoDeezerGenre = $0; model.autoPopularity = $0 }
                ))
                caption(LS("analyzer.onboarding.lookupsHelp"))
            }
            caption(LS("analyzer.onboarding.hint"))
        }
        .task {
            if case .missing = model.clapLoadState, !model.isDemoMode { model.downloadCLAPModel() }
            // A code works once and for five minutes; a new one is ready before the old one ends.
            while !Task.isCancelled {
                phoneTicket = model.isDemoMode ? "demo" : LibraryShareServer.issuePairingTicket(ttl: 300)
                try? await Task.sleep(for: .seconds(280))
            }
        }
    }

    /// Nil without a network address: a code for 127.0.0.1 would open the phone itself.
    private var phoneLink: String? {
        guard let phoneTicket, let host = model.localAddresses.first(where: { $0 != "127.0.0.1" }) else { return nil }
        return "http://\(host):\(LibraryShareServer.defaultPort)/#pair=\(phoneTicket)"
    }

    private func openWebPage() {
        let token = model.isDemoMode ? model.demoAccessToken : LibraryShareServer.currentToken()
        let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? token
        let base = "http://127.0.0.1:\(LibraryShareServer.defaultPort)"
        if let url = URL(string: encoded.isEmpty ? base : "\(base)/#token=\(encoded)") { NSWorkspace.shared.open(url) }
    }

    private func stepTitle(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var roonStepView: some View {
        let state = client.connectionState
        let isConnected = state.isConnected
        let isAwaiting: Bool = {
            if case .awaitingAuthorization = state { return true }
            return false
        }()
        return VStack(alignment: .leading, spacing: 14) {
            stepTitle(LS("analyzer.onboarding.roonTitle"), LS("analyzer.onboarding.roonBody"))
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: isConnected ? "checkmark.circle.fill" : (isAwaiting ? "exclamationmark.circle.fill" : "antenna.radiowaves.left.and.right"))
                        .foregroundStyle(isConnected ? .green : (isAwaiting ? .orange : .secondary))
                    Text(isConnected ? LS("analyzer.onboarding.roonConnected") : (isAwaiting ? LS("analyzer.onboarding.roonAwaiting") : LS("analyzer.onboarding.roonSearching")))
                        .font(.subheadline.weight(.medium))
                }
                if !isConnected {
                    caption(LS("analyzer.onboarding.roonSteps"))
                    Button(LS("analyzer.onboarding.roonRetry")) {
                        client.reconnectOnForeground()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .wizardBox()
        }
    }

    private var aiStepView: some View {
        VStack(alignment: .leading, spacing: 12) {
            stepTitle(LS("analyzer.onboarding.aiTitle"), LS("analyzer.onboarding.aiBody"))
            Picker(LS("analyzer.onboarding.aiTitle"), selection: $aiChoice) {
                if let savedAI {
                    Text(String(format: LS("analyzer.onboarding.aiKeep"), savedAI)).tag(AIChoice.current)
                }
                if EditorialTranslator.isAppleIntelligenceAvailable {
                    Text(LS("analyzer.onboarding.aiUseApple")).tag(AIChoice.apple)
                }
                Text(LS("analyzer.onboarding.aiUseKey")).tag(AIChoice.key)
                Text(LS("analyzer.onboarding.aiUseNone")).tag(AIChoice.none)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            switch aiChoice {
            case .current: EmptyView()
            case .apple: caption(LS("analyzer.onboarding.aiAppleHelp"))
            case .none: caption(LS("analyzer.onboarding.aiNoneHelp"))
            case .key: aiKeyBox
            }
        }
    }

    private var aiKeyBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(LS("analyzer.onboarding.aiProvider"), selection: $aiProvider) {
                ForEach([LLMConfig.Provider.gemini, .mistral, .openai, .anthropic], id: \.self) { Text($0.rawValue).tag($0) }
            }
            .onChange(of: aiProvider) { aiTestResult = nil }
            SecureField(LS("analyzer.onboarding.aiKeyPlaceholder"), text: $aiAPIKey)
                .textFieldStyle(.roundedBorder)
            caption(LS("analyzer.onboarding.aiKeyHelp"))
            HStack(spacing: 10) {
                Button(action: testWizardAI) {
                    if aiTesting { ProgressView().controlSize(.small) } else { Text(LS("analyzer.onboarding.aiTestSave")) }
                }
                .buttonStyle(.bordered)
                .disabled(aiTesting || trimmedKey.isEmpty)
                if let res = aiTestResult {
                    Text(res.text)
                        .font(.caption)
                        .foregroundStyle(res.ok ? .green : .orange)
                        .lineLimit(3)
                }
            }
        }
        .wizardBox()
    }

    private var trimmedKey: String { aiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func candidate(_ provider: LLMConfig.Provider, key: String = "") -> LLMConfig {
        var cfg = LLMConfigStore.load()
        cfg.provider = provider
        cfg.model = provider.defaultModel
        cfg.apiKey = key
        return cfg
    }

    private func save(_ config: LLMConfig) {
        guard !model.isDemoMode else { return }
        LLMConfigStore.save(config)
    }

    /// What Next means on each step: the proposal on screen is what gets used.
    private func accept(_ step: Int) {
        switch step {
        case 0 where model.musicPath.isEmpty:
            model.musicPath = chosenFolder
        case 2 where aiChoice == .apple:
            save(candidate(.appleIntelligence))
        case 2 where aiChoice == .key && !trimmedKey.isEmpty && aiTestResult?.ok != false:
            save(candidate(aiProvider, key: trimmedKey))
        default:
            break
        }
    }

    private func testWizardAI() {
        aiTesting = true
        aiTestResult = nil
        let config = candidate(aiProvider, key: trimmedKey)
        Task {
            let err = await LLMClient.shared.test(config: config)
            await MainActor.run {
                aiTesting = false
                if let err {
                    aiTestResult = (false, err)
                } else {
                    save(config)
                    aiTestResult = (true, LS("analyzer.onboarding.aiTestOk"))
                }
            }
        }
    }

    private var soundModelBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LS("analyzer.onboarding.soundTitle")).font(.subheadline.weight(.semibold))
            switch model.clapLoadState {
            case .ready:
                Label(LS("analyzer.onboarding.soundReady"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .loading:
                HStack(spacing: 8) { ProgressView().controlSize(.small); caption(LS("analyzer.onboarding.soundBusy")) }
            case .downloading(let progress):
                caption(LS("analyzer.onboarding.soundBody"))
                HStack(spacing: 10) {
                    ProgressView(value: progress)
                    Text("\(Int((progress * 100).rounded()))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Button(LS("analyzer.onboarding.soundCancel")) { model.cancelCLAPDownload() }
                        .controlSize(.small)
                }
            case .missing, .idle:
                caption(LS("analyzer.onboarding.soundBody"))
                Button(LS("analyzer.onboarding.soundDownload")) { model.downloadCLAPModel() }
                    .buttonStyle(.bordered)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                Button(LS("analyzer.clap.retry")) { model.downloadCLAPModel() }
                    .buttonStyle(.bordered)
            }
        }
        .wizardBox()
    }

    private var footer: some View {
        HStack {
            if step > 0 {
                Button(LS("analyzer.onboarding.back")) { step -= 1 }
            }
            Spacer()
            Button(LS("analyzer.onboarding.skip")) {
                model.onboardingDismissed = true
                dismiss()
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)

            if step < totalSteps - 1 {
                Button(LS("analyzer.onboarding.next")) { accept(step); step += 1 }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(step == 0 && chosenFolder.isEmpty)
            } else {
                Button(LS("analyzer.onboarding.start")) {
                    model.onboardingDismissed = true
                    if !model.musicPath.isEmpty {
                        model.runFullPipeline()
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }
}

private extension View {
    func wizardBox() -> some View {
        padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
