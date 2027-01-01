import RoonSageCore
import SwiftUI

/// The mix screen: say what you feel like hearing, watch it being made, open the result.
/// Works cleanly in Plex-only mode by showing an optional server setup prompt when no Analyzer server is linked.
@MainActor
public struct UnifiedMixesView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let openSettings: () -> Void

    @State private var showResult = false
    @State private var visible = false
    @State private var refreshCount = 0
    @State private var openFailure: (id: String, text: String)?

    private let studio = MixStudio.shared
    private let server = UnifiedServerClient.shared

    public init(openSettings: @escaping () -> Void = {}) {
        self.openSettings = openSettings
    }

    public var body: some View {
        Group {
            if server.isConfigured {
                feed
            } else {
                plexOnlyView
            }
        }
        .navigationTitle(LS("unified.tabMixes"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var feed: some View {
        ScrollView {
            LazyVStack(spacing: Spacing.lg) {
                MixComposerCard()

                if studio.isMaking || studio.problem != nil {
                    MixProgressCard()
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if let failure = openFailure { openFailureCard(failure) }

                if let mix = studio.mix { openMixCard(mix) }

                MixScenesRail(open: { mix in
                    studio.show(mix)
                    showResult = true
                })
                .id(refreshCount)

                AutomaticMixesSection()
                    .id(refreshCount)

                MixHistoryRail(open: openHistory)
                    .id(refreshCount)
            }
            .padding(.horizontal, Spacing.lg)
            .padding(.vertical, Spacing.md)
            .animation(reduceMotion ? nil : Motion.standard, value: studio.isMaking)
            .animation(reduceMotion ? nil : Motion.standard, value: studio.problem)
        }
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .refreshable {
            refreshCount += 1
            // Long enough for the spinner to be seen; the rails load themselves.
            try? await Task.sleep(for: .milliseconds(600))
        }
        .navigationDestination(isPresented: $showResult) {
            MixResultView(onDeleted: { refreshCount += 1 })
        }
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .task { studio.resume() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { studio.resume() }
        }
        .onChange(of: studio.isMaking) { was, now in
            guard was, !now, studio.problem == nil, studio.mix != nil, visible else { return }
            Haptics.success()
            withAnimation(reduceMotion ? nil : Motion.spring) { showResult = true }
            refreshCount += 1
        }
    }

    private func openMixCard(_ mix: MixStudio.Mix) -> some View {
        HStack(spacing: Spacing.sm) {
            Button { showResult = true } label: {
                HStack(spacing: Spacing.md) {
                    AlbumArtView(imageKey: mix.tracks.first?.coverKey, size: 56, cornerRadius: Radius.md)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(LS("mixes.open.caption")).font(.caption).foregroundStyle(.secondary)
                        Text(mix.title.isEmpty ? LS("mixes.defaultTitle") : mix.title)
                            .font(.headline)
                            .lineLimit(2)
                        Text(mix.tracks.count == 1 ? LS("mixes.songOne") : String(format: LS("mixes.songMany"), mix.tracks.count))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(LS("mixes.open.hint"))

            Button { studio.close() } label: {
                Image(systemName: "xmark").font(.footnote.weight(.semibold)).tappable44()
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel(LS("mixes.open.close"))
        }
        .cardStyle()
    }

    private func openFailureCard(_ failure: (id: String, text: String)) -> some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            Label(failure.text, systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(.primary)
            HStack(spacing: Spacing.md) {
                Button(LS("state.retry")) { openHistory(failure.id) }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.roonGold)
                Button(LS("mixes.problem.close")) { openFailure = nil }
                    .buttonStyle(.bordered)
            }
        }
        .cardStyle()
    }

    private func openHistory(_ id: String) {
        Task {
            do {
                try await studio.open(resultID: id)
                openFailure = nil
                showResult = true
            } catch MixStudio.Problem.noTracks {
                openFailure = (id, LS("mixes.open.empty"))
            } catch {
                openFailure = (id, LS("mixes.open.failed"))
            }
        }
    }

    private var plexOnlyView: some View {
        ContentUnavailableView {
            Label(LS("unified.noServerTitle"), systemImage: "wand.and.stars")
        } description: {
            Text(LS("unified.noServerBody"))
        } actions: {
            Button(LS("nav.settings")) { openSettings() }
                .buttonStyle(.borderedProminent)
                .tint(Color.roonGold)
        }
    }
}
