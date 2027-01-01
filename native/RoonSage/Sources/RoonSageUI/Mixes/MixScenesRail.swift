import RoonSageCore
import SwiftUI

/// Plays server tracks on the chosen output. Returns false, and plays nothing, when no output is chosen.
@MainActor
func mixRailPlay(_ tracks: [UnifiedServerClient.TrackDTO], on client: RoonClient) async -> Bool {
    guard client.localOutputSelected || client.selectedZone != nil, !tracks.isEmpty else { return false }
    await client.playToActiveOutput(tracks.map(\.asTrackRecord))
    return true
}

/// Whether the app currently speaks Dutch, for the few server calls that return text in one language.
func mixRailIsDutch() -> Bool {
    let code = LocalePreference.current.locale?.identifier ?? Locale.preferredLanguages.first ?? "en"
    return code.hasPrefix("nl")
}

/// A server that does not have the feature answers 404 (or there is no server yet): then the rail stays away.
func mixRailServerLacks(_ error: Error) -> Bool {
    if case UnifiedServerError.notConfigured = error { return true }
    if case UnifiedServerError.badStatus(let code, _) = error { return code == 404 }
    return false
}

/// "Sounds of your library": moods the server found in the library, as large cards to scroll through.
@MainActor
struct MixScenesRail: View {
    let open: (MixStudio.Mix) -> Void

    @Environment(RoonClient.self) private var client
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scenes: [UnifiedServerClient.SceneDTO] = []
    @State private var loading = true
    @State private var failure: String?
    @State private var busyID: String?
    @State private var notice: String?

    private let cardWidth: CGFloat = 220

    var body: some View {
        Group {
            if loading || failure != nil || !scenes.isEmpty {
                VStack(alignment: .leading, spacing: Spacing.md) {
                    sectionHeader(LS("mixrail.scenes.title")) { EmptyView() }
                    content
                    if let notice {
                        Label(notice, systemImage: "info.circle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task { await load() }
    }

    @ViewBuilder private var content: some View {
        if let failure {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                Text(failure).font(.subheadline).foregroundStyle(.secondary)
                Button(LS("state.retry")) { Task { await load() } }
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
            }
        } else if loading {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Spacing.md) {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: Radius.xl)
                            .fill(.quaternary)
                            .frame(width: cardWidth, height: cardWidth + 72)
                    }
                }
            }
            .scrollDisabled(true)
            .accessibilityHidden(true)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Spacing.md) {
                    ForEach(scenes) { scene in card(scene) }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
        }
    }

    private func card(_ scene: UnifiedServerClient.SceneDTO) -> some View {
        ZStack(alignment: .topTrailing) {
            Button { Task { await openScene(scene) } } label: {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    mosaic(scene.artKeys)
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text(scene.title).font(.headline).lineLimit(1)
                        if let tagline = scene.tagline, !tagline.isEmpty {
                            Text(tagline).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Text(String(format: LS("mixrail.scenes.tracks"), scene.trackCount))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Spacing.xs)
                    Spacer(minLength: 0)
                }
                .frame(width: cardWidth, height: cardWidth + 72, alignment: .top)
                .contentShape(RoundedRectangle(cornerRadius: Radius.xl))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(scene.title)
            .accessibilityHint(LS("mixrail.scenes.openHint"))

            Button { Task { await playScene(scene) } } label: {
                Group {
                    if busyID == scene.id {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "play.fill")
                    }
                }
                .frame(width: 44, height: 44)
                .background(.regularMaterial, in: Circle())
                .tappable44()
            }
            .buttonStyle(.plain)
            .disabled(busyID != nil)
            .padding(Spacing.sm)
            .offset(y: cardWidth - 60)
            .accessibilityLabel(String(format: LS("mixrail.scenes.playLabel"), scene.title))
        }
        .frame(width: cardWidth)
        .modifier(SceneScale(enabled: !reduceMotion))
    }

    private func mosaic(_ keys: [String]) -> some View {
        let half = cardWidth / 2
        let cells: [String?] = (0..<4).map { $0 < keys.count ? UnifiedServerClient.artKeyPrefix + keys[$0] : nil }
        return VStack(spacing: 0) {
            ForEach(0..<2, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<2, id: \.self) { col in
                        AlbumArtView(imageKey: cells[row * 2 + col], size: half, cornerRadius: 0)
                    }
                }
            }
        }
        .frame(width: cardWidth, height: cardWidth)
        .clipShape(RoundedRectangle(cornerRadius: Radius.xl))
        .accessibilityHidden(true)
    }

    private func load() async {
        loading = true
        failure = nil
        defer { loading = false }
        do {
            scenes = try await UnifiedServerClient.shared.fetchScenes(dutch: mixRailIsDutch())
        } catch {
            scenes = []
            if !mixRailServerLacks(error) { failure = error.localizedDescription }
        }
    }

    private func openScene(_ scene: UnifiedServerClient.SceneDTO) async {
        guard busyID == nil else { return }
        busyID = scene.id
        notice = nil
        defer { busyID = nil }
        do {
            let tracks = try await UnifiedServerClient.shared.fetchSceneMix(id: scene.id)
            guard !tracks.isEmpty else { notice = LS("mixrail.scenes.empty"); return }
            open(MixStudio.Mix(title: scene.title, story: scene.tagline ?? "", tracks: tracks))
        } catch {
            notice = error.localizedDescription
        }
    }

    private func playScene(_ scene: UnifiedServerClient.SceneDTO) async {
        guard busyID == nil else { return }
        busyID = scene.id
        notice = nil
        defer { busyID = nil }
        do {
            let tracks = try await UnifiedServerClient.shared.fetchSceneMix(id: scene.id)
            if await mixRailPlay(tracks, on: client) {
                Haptics.success()
            } else {
                notice = tracks.isEmpty ? LS("mixrail.scenes.empty") : LS("mixrail.noOutput")
            }
        } catch {
            notice = error.localizedDescription
        }
    }
}

/// A subtle shrink for cards that are scrolling away.
private struct SceneScale: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled {
            content.scrollTransition(axis: .horizontal) { view, phase in
                view.scaleEffect(phase.isIdentity ? 1 : 0.94).opacity(phase.isIdentity ? 1 : 0.7)
            }
        } else {
            content
        }
    }
}
