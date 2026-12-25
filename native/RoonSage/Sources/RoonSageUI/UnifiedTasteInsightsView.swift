import RoonSageCore
import SwiftUI

/// Displays Taste v2 listener balance, profile highlights, and statistical RunInsights findings.
@MainActor
public struct UnifiedTasteInsightsView: View {
    private let openSettings: () -> Void
    private let server = UnifiedServerClient.shared

    @State private var taste: UnifiedServerClient.TasteProfileSnapshot?
    @State private var insights: UnifiedServerClient.InsightsSnapshot?
    @State private var errorMessage: String?
    @State private var isLoading = false

    public init(openSettings: @escaping () -> Void = {}) {
        self.openSettings = openSettings
    }

    public var body: some View {
        Group {
            if !server.isConfigured {
                ContentUnavailableView {
                    Label(LS("unified.noServerTitle"), systemImage: "chart.bar.xaxis")
                } description: {
                    Text(LS("unified.noServerBody"))
                } actions: {
                    Button(LS("nav.settings")) { openSettings() }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.roonGold)
                }
            } else {
                List {
                    if let errorMessage {
                        Section {
                            Text(errorMessage).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if isLoading && taste == nil {
                        Section { ProgressView().frame(maxWidth: .infinity) }
                    }
                    if let taste {
                        modelSection(taste)
                        balanceSection(taste)
                        profileSection(taste)
                    }
                    if let insights {
                        insightsSection(insights)
                    }
                }
                .refreshable { await load() }
                .task { await load() }
            }
        }
        .navigationTitle(LS("unified.tasteInsightsTitle"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func modelSection(_ t: UnifiedServerClient.TasteProfileSnapshot) -> some View {
        Section(LS("unified.tasteModelSection")) {
            LabeledContent(LS("unified.tasteStatus"), value: t.modelReady ? LS("unified.ready") : LS("unified.training"))
            LabeledContent(LS("unified.listensCount"), value: "\(t.listens)")
            if let auc = t.auc {
                LabeledContent("CV AUC", value: String(format: "%.3f", auc))
            }
        }
    }

    private func balanceSection(_ t: UnifiedServerClient.TasteProfileSnapshot) -> some View {
        Section(LS("unified.balanceSection")) {
            ForEach(["heard", "artist", "new"], id: \.self) { bucket in
                let ownPct = Int(((t.own[bucket] ?? 0) * 100).rounded())
                let tgtPct = Int(((t.target[bucket] ?? 0) * 100).rounded())
                LabeledContent(bucketLabel(bucket), value: "\(ownPct)% → \(tgtPct)%")
            }
        }
    }

    private func profileSection(_ t: UnifiedServerClient.TasteProfileSnapshot) -> some View {
        Section(LS("unified.profileSection")) {
            if !t.lately.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(LS("unified.lately")).font(.caption).foregroundStyle(.secondary)
                    Text(t.lately.prefix(6).joined(separator: " · ")).font(.callout)
                }
            }
            if !t.favourites.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(LS("unified.favourites")).font(.caption).foregroundStyle(.secondary)
                    Text(t.favourites.prefix(6).joined(separator: " · ")).font(.callout)
                }
            }
            if !t.topGenres.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(LS("unified.topGenres")).font(.caption).foregroundStyle(.secondary)
                    Text(t.topGenres.prefix(8).joined(separator: " · ")).font(.callout)
                }
            }
        }
    }

    private func insightsSection(_ ins: UnifiedServerClient.InsightsSnapshot) -> some View {
        Section(LS("unified.insightsSection")) {
            LabeledContent(LS("unified.runsAnalyzed"), value: "\(ins.totalRuns)")
            LabeledContent(LS("unified.playsAnalyzed"), value: "\(ins.totalPlays)")
            if ins.findings.isEmpty {
                Text(LS("unified.noFindings")).font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(ins.findings) { f in
                    Text(f.text).font(.callout)
                }
            }
        }
    }

    private func bucketLabel(_ key: String) -> String {
        switch key {
        case "heard": LS("unified.bucketHeard")
        case "artist": LS("unified.bucketArtist")
        case "new": LS("unified.bucketNew")
        default: key
        }
    }

    private func load() async {
        guard server.isConfigured else { return }
        isLoading = true
        defer { isLoading = false }
        errorMessage = nil
        do {
            async let t = server.fetchTasteProfile()
            async let i = server.fetchInsights(days: 30)
            let (tv, iv) = try await (t, i)
            taste = tv
            insights = iv
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
