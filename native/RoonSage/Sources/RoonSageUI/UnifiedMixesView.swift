import RoonSageCore
import SwiftUI

/// Unified Mixes view (prompt SSE mix generator, Dagdeelmix/Ontdekkingsmix schedules, saved results).
/// Works cleanly in Plex-only mode by showing an optional server setup prompt when no Analyzer server is linked.
@MainActor
public struct UnifiedMixesView: View {
    @Environment(RoonClient.self) private var client
    private let openSettings: () -> Void

    @State private var prompt = ""
    @State private var trackCount = 25
    @State private var energyArc = "auto"
    @State private var seasonal = "auto"

    @State private var isGenerating = false
    @State private var progressMessage = ""
    @State private var generatedTitle = ""
    @State private var generatedNarrative = ""
    @State private var generatedTracks: [UnifiedServerClient.TrackDTO] = []

    @State private var schedules: [UnifiedServerClient.ScheduleDTO] = []
    @State private var recentResults: [UnifiedServerClient.ResultSummaryDTO] = []
    @State private var statusMessage: String?
    @State private var isLoadingLists = false

    private let server = UnifiedServerClient.shared

    public init(openSettings: @escaping () -> Void = {}) {
        self.openSettings = openSettings
    }

    public var body: some View {
        Group {
            if !server.isConfigured {
                plexOnlyView
            } else {
                List {
                    generatorSection
                    if !generatedTracks.isEmpty || isGenerating {
                        resultSection
                    }
                    schedulesSection
                    historySection
                }
                .refreshable { await loadLists() }
                .task { await loadLists() }
            }
        }
        .navigationTitle(LS("unified.tabMixes"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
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

    private var generatorSection: some View {
        Section(LS("unified.mixPromptSection")) {
            TextField(LS("unified.mixPromptPlaceholder"), text: $prompt, axis: .vertical)
                .lineLimit(2...4)
            Stepper(String(format: LS("unified.trackCount"), trackCount), value: $trackCount, in: 10...60, step: 5)
            Picker(LS("unified.energyArc"), selection: $energyArc) {
                Text(LS("unified.arcAuto")).tag("auto")
                Text(LS("unified.arcBuild")).tag("build")
                Text(LS("unified.arcPeak")).tag("peak")
                Text(LS("unified.arcWindDown")).tag("wind_down")
            }
            Picker(LS("unified.season"), selection: $seasonal) {
                Text(LS("unified.seasonAuto")).tag("auto")
                Text(LS("unified.seasonOff")).tag("off")
            }
            Button {
                generate()
            } label: {
                HStack {
                    if isGenerating { ProgressView().controlSize(.small) }
                    Text(isGenerating ? LS("unified.generating") : LS("unified.generateButton"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.roonGold)
            .disabled(isGenerating)

            if isGenerating && !progressMessage.isEmpty {
                Text(progressMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var resultSection: some View {
        Section(generatedTitle.isEmpty ? LS("unified.resultTitle") : generatedTitle) {
            if !generatedNarrative.isEmpty {
                Text(generatedNarrative)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if !generatedTracks.isEmpty {
                HStack(spacing: Spacing.sm) {
                    Button {
                        Task { await client.playToActiveOutput(generatedTracks.map(\.asTrackRecord)) }
                    } label: {
                        Label(LS("simple.play"), systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.roonGold)

                    Button {
                        saveGeneratedPlaylist()
                    } label: {
                        Label(LS("unified.savePlaylist"), systemImage: "tray.and.arrow.down")
                    }
                    .buttonStyle(.bordered)
                }
            }
            ForEach(Array(generatedTracks.enumerated()), id: \.element.id) { idx, track in
                trackRow(index: idx + 1, track: track)
            }
        }
    }

    private var schedulesSection: some View {
        Section(LS("unified.schedulesTitle")) {
            HStack(spacing: Spacing.sm) {
                Button(LS("unified.createDagdeel")) {
                    Task {
                        do {
                            try await server.createDagdeelmix()
                            statusMessage = LS("unified.scheduleStarted")
                            await loadLists()
                        } catch {
                            statusMessage = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.bordered)

                Button(LS("unified.createOntdekking")) {
                    Task {
                        do {
                            try await server.createOntdekkingsmix()
                            statusMessage = LS("unified.scheduleStarted")
                            await loadLists()
                        } catch {
                            statusMessage = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.bordered)
            }

            if isLoadingLists && schedules.isEmpty {
                ProgressView()
            } else if schedules.isEmpty {
                Text(LS("unified.noSchedules"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(schedules) { sched in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sched.playlistTitle).font(.subheadline.weight(.semibold))
                            Text(sched.frequency)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(LS("unified.runNow")) {
                            Task {
                                do {
                                    try await server.runSchedule(id: sched.id)
                                    statusMessage = LS("unified.scheduleStarted")
                                } catch {
                                    statusMessage = error.localizedDescription
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private var historySection: some View {
        Section(LS("unified.historyTitle")) {
            if recentResults.isEmpty {
                Text(LS("unified.noHistory"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(recentResults) { res in
                    Button {
                        Task { await openResult(res) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(res.title).foregroundStyle(.primary).lineLimit(1)
                                Text(res.subtitle ?? "\(res.trackCount)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
    }

    private func trackRow(index: Int, track: UnifiedServerClient.TrackDTO) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(index). \(track.title)").font(.subheadline).lineLimit(1)
                    Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button {
                    vote(track, value: "up")
                } label: { Image(systemName: "hand.thumbsup") }
                .buttonStyle(.borderless)
                Button {
                    vote(track, value: "down")
                } label: { Image(systemName: "hand.thumbsdown") }
                .buttonStyle(.borderless)
            }
            HStack(spacing: 6) {
                if let bpm = track.bpm {
                    Badge("\(Int(bpm.rounded())) BPM")
                }
                if let cam = track.camelot, !cam.isEmpty {
                    Badge(cam, tint: .roonGold)
                }
                if let e = track.energy {
                    Badge("E \(Int((e * 100).rounded()))%")
                }
                if let g = track.group, !g.isEmpty {
                    Badge(g)
                }
                if let taste = track.taste {
                    Badge("\(Int((taste * 100).rounded()))%")
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func generate() {
        let finalPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        isGenerating = true
        progressMessage = LS("unified.generating")
        statusMessage = nil
        generatedTitle = ""
        generatedNarrative = ""
        generatedTracks = []
        Task {
            defer { isGenerating = false }
            do {
                try await server.streamGenerate(
                    prompt: finalPrompt.isEmpty ? "Verrassende mix passend bij het moment" : finalPrompt,
                    trackCount: trackCount,
                    seasonal: seasonal,
                    energyArc: energyArc
                ) { event in
                    await MainActor.run { handleSSE(event) }
                }
                await loadLists()
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    private func handleSSE(_ event: UnifiedServerClient.SSEEvent) {
        guard let obj = try? JSONSerialization.jsonObject(with: event.json) as? [String: Any] else { return }
        switch event.event {
        case "progress":
            progressMessage = (obj["message"] as? String) ?? (obj["step"] as? String) ?? ""
        case "narrative":
            generatedTitle = (obj["playlist_title"] as? String) ?? ""
            generatedNarrative = (obj["narrative"] as? String) ?? ""
        case "tracks":
            if let rawBatch = obj["batch"],
               let bData = try? JSONSerialization.data(withJSONObject: rawBatch),
               let batch = try? JSONDecoder().decode([UnifiedServerClient.TrackDTO].self, from: bData) {
                generatedTracks.append(contentsOf: batch)
            }
        case "complete":
            if let t = obj["playlist_title"] as? String, !t.isEmpty { generatedTitle = t }
            if let n = obj["narrative"] as? String, !n.isEmpty { generatedNarrative = n }
            progressMessage = ""
        case "error":
            statusMessage = (obj["message"] as? String) ?? "Error"
        default:
            break
        }
    }

    private func saveGeneratedPlaylist() {
        let title = generatedTitle.isEmpty ? "RoonSage Mix" : generatedTitle
        let keys = generatedTracks.map(\.ratingKey)
        Task {
            do {
                let ok = try await server.savePlaylist(title: title, narrative: generatedNarrative, trackKeys: keys)
                statusMessage = ok ? LS("unified.playlistSaved") : LS("unified.playlistSaveFailed")
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    private func vote(_ track: UnifiedServerClient.TrackDTO, value: String) {
        Task {
            do {
                try await server.sendFeedback(ratingKey: track.ratingKey, vote: value)
                statusMessage = value == "up" ? LS("unified.votedUp") : LS("unified.votedDown")
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    private func openResult(_ summary: UnifiedServerClient.ResultSummaryDTO) async {
        do {
            let detail = try await server.fetchResultDetail(id: summary.id)
            generatedTitle = detail.title
            generatedNarrative = detail.prompt ?? ""
            generatedTracks = detail.tracks
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func loadLists() async {
        guard server.isConfigured else { return }
        isLoadingLists = true
        defer { isLoadingLists = false }
        async let s = try? server.fetchSchedules()
        async let r = try? server.fetchResults(limit: 15)
        let (loadedS, loadedR) = await (s, r)
        if let loadedS { schedules = loadedS }
        if let loadedR { recentResults = loadedR }
    }
}
