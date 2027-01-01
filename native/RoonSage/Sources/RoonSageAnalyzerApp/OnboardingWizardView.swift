import AppKit
import RoonSageCore
import RoonSageLocalization
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct OnboardingWizardView: View {
    @Environment(AnalyzerModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var step = 0
    @State private var showFolderPicker = false
    @State private var aiProvider: LLMConfig.Provider = LLMConfigStore.load().provider
    @State private var aiAPIKey = ""
    @State private var aiModel = LLMConfigStore.load().model
    @State private var aiTesting = false
    @State private var aiTestResult: (ok: Bool, text: String)?
    private let totalSteps = 5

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
        .frame(width: 560, height: 500)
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
            VStack(alignment: .leading, spacing: 14) {
                Text(LS("analyzer.onboarding.folderTitle"))
                    .font(.title3.bold())
                Text(LS("analyzer.onboarding.folderBody"))
                    .font(.callout)
                    .foregroundStyle(.secondary)

                @Bindable var model = model
                VStack(alignment: .leading, spacing: 6) {
                    Text(LS("analyzer.mode.title"))
                        .font(.subheadline.weight(.semibold))
                    Picker(LS("analyzer.mode.title"), selection: $model.libraryMode) {
                        Text(LS("analyzer.mode.roonOnly")).tag(LibraryMode.roonOnly)
                        Text(LS("analyzer.mode.plexAndRoon")).tag(LibraryMode.plexAndRoon)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(model.libraryMode == .roonOnly ? LS("analyzer.mode.roonHelp") : LS("analyzer.mode.plexHelp"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                HStack(spacing: 10) {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(model.musicPath.isEmpty ? Color.secondary : Color.accentColor)
                    Text(model.musicPath.isEmpty ? LS("analyzer.library.noFolder") : model.musicPath)
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .foregroundStyle(model.musicPath.isEmpty ? .secondary : .primary)
                    Spacer()
                    Button(LS("analyzer.library.choose")) { showFolderPicker = true }
                        .buttonStyle(.borderedProminent)
                }
                .padding(12)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        case 1:
            roonStepView
        case 2:
            aiStepView
        case 3:
            VStack(alignment: .leading, spacing: 14) {
                Text(LS("analyzer.onboarding.clapTitle"))
                    .font(.title3.bold())
                Text(LS("analyzer.onboarding.clapBody"))
                    .font(.callout)
                    .foregroundStyle(.secondary)

                clapStatusBox
            }
        default:
            VStack(alignment: .leading, spacing: 14) {
                Text(LS("analyzer.onboarding.readyTitle"))
                    .font(.title3.bold())
                Text(LS("analyzer.onboarding.readyBody"))
                    .font(.callout)
                    .foregroundStyle(.secondary)

                @Bindable var model = model
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(LS("analyzer.onboarding.lookups"), isOn: Binding(
                        get: { model.autoEnrich || model.autoDeezerGenre || model.autoPopularity },
                        set: { model.autoEnrich = $0; model.autoDeezerGenre = $0; model.autoPopularity = $0 }
                    ))
                    Text(LS("analyzer.onboarding.lookupsHelp"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Toggle(LS("analyzer.devices.trustHome"), isOn: $model.trustHomeNetwork)
                    Text(LS("analyzer.onboarding.trustHomeHelp"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent(LS("analyzer.network.featureAPI"), value: "http://\(model.localAddresses.first ?? "127.0.0.1"):\(model.port)")
                    LabeledContent(LS("analyzer.network.shareServer"), value: "http://\(model.localAddresses.first ?? "127.0.0.1"):5767")
                }
                .padding(12)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                Button {
                    let token = model.isDemoMode ? model.demoAccessToken : LibraryShareServer.currentToken()
                    let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? token
                    let rawURL = encoded.isEmpty ? "http://127.0.0.1:5767" : "http://127.0.0.1:5767/#token=\(encoded)"
                    if let url = URL(string: rawURL) {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label(LS("analyzer.onboarding.openWebapp"), systemImage: "safari")
                }
                .buttonStyle(.bordered)

                Text(LS("analyzer.onboarding.hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var roonStepView: some View {
        let state = RoonClient.shared.connectionState
        let isConnected = state.isConnected
        let isAwaiting: Bool = {
            if case .awaitingAuthorization = state { return true }
            return false
        }()
        return VStack(alignment: .leading, spacing: 14) {
            Text(LS("analyzer.onboarding.roonTitle"))
                .font(.title3.bold())
            Text(LS("analyzer.onboarding.roonBody"))
                .font(.callout)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: isConnected ? "checkmark.circle.fill" : (isAwaiting ? "exclamationmark.circle.fill" : "antenna.radiowaves.left.and.right"))
                        .foregroundStyle(isConnected ? .green : (isAwaiting ? .orange : .secondary))
                    Text(isConnected ? LS("analyzer.onboarding.roonConnected") : (isAwaiting ? LS("analyzer.onboarding.roonAwaiting") : LS("analyzer.onboarding.roonSearching")))
                        .font(.subheadline.weight(.medium))
                }
                Text(LS("analyzer.onboarding.roonSteps"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(LS("analyzer.onboarding.roonRetry")) {
                    RoonClient.shared.reconnectOnForeground()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private var aiStepView: some View {
        let hasApple = EditorialTranslator.isAppleIntelligenceAvailable
        return VStack(alignment: .leading, spacing: 12) {
            Text(LS("analyzer.onboarding.aiTitle"))
                .font(.title3.bold())
            Text(LS("analyzer.onboarding.aiBody"))
                .font(.callout)
                .foregroundStyle(.secondary)
            if hasApple {
                Button {
                    aiProvider = .appleIntelligence
                    aiModel = "on-device"
                    saveWizardAI()
                    aiTestResult = (true, LS("analyzer.onboarding.aiSavedLocal"))
                } label: {
                    Label(LS("analyzer.onboarding.aiUseApple"), systemImage: "sparkles")
                }
                .buttonStyle(.borderedProminent)
            }
            VStack(alignment: .leading, spacing: 8) {
                Picker(LS("analyzer.onboarding.aiProvider"), selection: $aiProvider) {
                    ForEach(LLMConfig.Provider.allCases, id: \.self) { prov in
                        Text(prov.rawValue).tag(prov)
                    }
                }
                .onChange(of: aiProvider) { _, next in
                    aiModel = next.defaultModel
                    aiTestResult = nil
                }
                if aiProvider.needsAPIKey {
                    SecureField(LS("analyzer.onboarding.aiKeyPlaceholder"), text: $aiAPIKey)
                        .textFieldStyle(.roundedBorder)
                }
                TextField(LS("analyzer.onboarding.aiModelPlaceholder"), text: $aiModel)
                    .textFieldStyle(.roundedBorder)
                HStack(spacing: 10) {
                    Button {
                        testWizardAI()
                    } label: {
                        if aiTesting {
                            ProgressView().controlSize(.small)
                        } else {
                            Text(LS("analyzer.onboarding.aiTestSave"))
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(aiTesting)
                    if let res = aiTestResult {
                        Text(res.text)
                            .font(.caption)
                            .foregroundStyle(res.ok ? .green : .orange)
                            .lineLimit(2)
                    }
                }
            }
            .padding(12)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private func saveWizardAI() {
        var cfg = LLMConfigStore.load()
        cfg.provider = aiProvider
        cfg.model = aiModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? aiProvider.defaultModel : aiModel
        if !aiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cfg.apiKey = aiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            cfg.apiKey = KeychainStore.load(key: "llm_apikey_\(aiProvider.rawValue)") ?? ""
        }
        LLMConfigStore.save(cfg)
    }

    private func testWizardAI() {
        aiTesting = true
        aiTestResult = nil
        saveWizardAI()
        let candidate = LLMConfigStore.load()
        Task {
            let err = await LLMClient.shared.test(config: candidate)
            await MainActor.run {
                aiTesting = false
                if let err {
                    aiTestResult = (false, err)
                } else {
                    aiTestResult = (true, LS("analyzer.onboarding.aiTestOk"))
                }
            }
        }
    }

    @ViewBuilder
    private var clapStatusBox: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch model.clapLoadState {
            case .ready(let version, _):
                Label(String(format: LS("analyzer.clap.ready"), version), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .loading:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(LS("analyzer.clap.loading"))
                }
            case .downloading(let progress):
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: progress)
                    Text(String(format: LS("analyzer.clap.downloading"), Int((progress * 100).rounded())))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            case .missing, .idle:
                Label(LS("analyzer.clap.missing"), systemImage: "arrow.down.circle")
                    .foregroundStyle(.orange)
                Button(LS("analyzer.clap.downloadButton")) {
                    model.downloadCLAPModel()
                }
                .buttonStyle(.borderedProminent)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Button(LS("analyzer.clap.retry")) {
                    model.downloadCLAPModel()
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
                Button(LS("analyzer.onboarding.next")) { step += 1 }
                    .buttonStyle(.borderedProminent)
            } else {
                Button(LS("analyzer.onboarding.start")) {
                    model.onboardingDismissed = true
                    if !model.musicPath.isEmpty {
                        model.runFullPipeline()
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }
}
