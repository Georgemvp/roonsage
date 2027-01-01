import RoonSageCore
import RoonSageLocalization
import SwiftUI

@MainActor
struct AnalyzerRootView: View {
    @Environment(AnalyzerModel.self) private var model
    @Environment(RoonClient.self) private var client
    @Binding var section: Section?
    @State private var pendingCount = 0
    @State private var showOnboarding = false

    enum Section: String, CaseIterable, Identifiable {
        case overview, analysis, network, diagnostics, settings
        var id: String { rawValue }

        var title: String {
            switch self {
            case .overview:    LS("analyzer.nav.overview")
            case .analysis:    LS("analyzer.nav.analysis")
            case .network:     LS("analyzer.nav.network")
            case .diagnostics: LS("analyzer.nav.diagnostics")
            case .settings:    LS("analyzer.nav.settings")
            }
        }

        var icon: String {
            switch self {
            case .overview:    "square.grid.2x2"
            case .analysis:    "waveform.path.ecg"
            case .network:     "laptopcomputer.and.iphone"
            case .diagnostics: "stethoscope"
            case .settings:    "gearshape"
            }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $section) {
                ForEach(Section.allCases) { item in
                    Label(item.title, systemImage: item.icon)
                        .badge(badgeValue(for: item))
                        .tag(item)
                }
            }
            .navigationTitle("RoonSage")
            .navigationSplitViewColumnWidth(min: 180, ideal: 204, max: 240)
            .safeAreaInset(edge: .bottom) {
                sidebarFooter
            }
        } detail: {
            NavigationStack {
                detail
            }
        }
        .sheet(isPresented: $showOnboarding) {
            OnboardingWizardView()
                .environment(model)
                .environment(client)
        }
        .onAppear {
            pendingCount = LibraryShareServer.pendingDevices().count
            if model.musicPath.isEmpty && !model.onboardingDismissed {
                showOnboarding = true
            }
        }
        .task {
            while !Task.isCancelled {
                pendingCount = LibraryShareServer.pendingDevices().count
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    private func badgeValue(for item: Section) -> Int {
        switch item {
        case .network:     return pendingCount
        case .analysis:    return model.stats.unreadableCount
        case .diagnostics: return model.diagnostics.activeAlerts.count
        default:           return 0
        }
    }

    private var sidebarFooter: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(model.isServing ? Color.green : Color.secondary)
                .frame(width: 7, height: 7)
            Text(model.isServing ? String(format: LS("analyzer.sidebar.serving"), model.port) : LS("analyzer.sidebar.stopped"))
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer()
            Text("v\(AnalyzerUpdater.currentVersion)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    @ViewBuilder
    private var detail: some View {
        switch section ?? .overview {
        case .overview:    DashboardView(navigateTo: { section = $0 })
        case .analysis:    LibraryAnalysisView()
        case .network:     DevicesNetworkView()
        case .diagnostics: DiagnosticsView()
        case .settings:    AnalyzerSettingsView()
        }
    }
}
