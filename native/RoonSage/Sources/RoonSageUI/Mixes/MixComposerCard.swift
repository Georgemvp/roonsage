import RoonSageCore
import SwiftUI

/// The options behind the "Adjust" button, shared by the card and its sheet. Stored with @AppStorage so a phone
/// remembers what the listener likes.
enum MixOptionKey {
    static let count = "mixes.opt.count"
    static let arc = "mixes.opt.arc"
    static let adventurous = "mixes.opt.adventurous"
    static let season = "mixes.opt.season"
    static let weather = "mixes.opt.weather"
    static let discovery = "mixes.opt.discovery"
    static let live = "mixes.opt.live"
}

enum MixOptionText {
    static let counts = [15, 25, 40, 60]
    static let arcs = ["auto", "build", "peak", "steady", "wind_down", "high"]
    static let seasons = ["subtle", "strong", "off"]

    static func arc(_ key: String) -> String {
        switch key {
        case "build": LS("mixes.arc.build")
        case "peak": LS("mixes.arc.peak")
        case "steady": LS("mixes.arc.steady")
        case "wind_down": LS("mixes.arc.windDown")
        case "high": LS("mixes.arc.high")
        default: LS("mixes.arc.auto")
        }
    }

    static func season(_ key: String) -> String {
        switch key {
        case "strong": LS("mixes.season.strong")
        case "off": LS("mixes.season.off")
        default: LS("mixes.season.subtle")
        }
    }
}

/// The top card of the mix screen: one wish, one button.
struct MixComposerCard: View {
    private let studio = MixStudio.shared
    private let server = UnifiedServerClient.shared

    @AppStorage(MixOptionKey.count) private var count = 25
    @AppStorage(MixOptionKey.arc) private var arc = "auto"
    @AppStorage(MixOptionKey.adventurous) private var adventurous = 0.5
    @AppStorage(MixOptionKey.season) private var season = "subtle"
    @AppStorage(MixOptionKey.weather) private var weather = true
    @AppStorage(MixOptionKey.discovery) private var discovery = false
    @AppStorage(MixOptionKey.live) private var live = false

    @State private var wish = ""
    @State private var needsWish = false
    @State private var showOptions = false
    @State private var ideas: [Idea] = []
    @FocusState private var focused: Bool

    struct Idea: Identifiable {
        let id = UUID()
        let label: String
        let prompt: String
        let personal: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            Text(LS("mixes.wishTitle"))
                .font(.title2.weight(.bold))
                .accessibilityAddTraits(.isHeader)

            TextField(LS("mixes.wishPlaceholder"), text: $wish, axis: .vertical)
                .font(.title3)
                .lineLimit(2...5)
                .focused($focused)
                .submitLabel(.done)
                .accessibilityIdentifier("mix.wish")
                .padding(Spacing.md)
                .frame(minHeight: 88, alignment: .topLeading)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: Radius.lg))
                .overlay {
                    if needsWish {
                        RoundedRectangle(cornerRadius: Radius.lg).stroke(Color.roonGold, lineWidth: 2)
                    }
                }

            if needsWish {
                Label(LS("mixes.needWish"), systemImage: "arrow.up")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }

            ideaRow

            Button(action: start) {
                Label(studio.isMaking ? LS("mixes.making") : LS("mixes.make"), systemImage: "wand.and.stars")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(Color.roonGold)
            .disabled(studio.isMaking)
            .accessibilityIdentifier("mix.make")

            HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
                Button { showOptions = true } label: {
                    Label(LS("mixes.adjust"), systemImage: "slider.horizontal.3")
                        .font(.subheadline)
                        .tappable44()
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.roonGold)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Spacing.xs) {
                        ForEach(activeChips, id: \.self) { Badge($0) }
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .cardStyle()
        .animation(reduceMotion ? nil : Motion.quick, value: needsWish)
        .sheet(isPresented: $showOptions) { MixOptionsSheet() }
        .task { await loadIdeas() }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var ideaRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Spacing.sm) {
                ForEach(ideas) { idea in
                    Button {
                        Haptics.tap()
                        wish = idea.prompt
                        start()
                    } label: {
                        HStack(spacing: Spacing.xs) {
                            if idea.personal { Image(systemName: "sparkle").font(.caption2) }
                            Text(idea.label).font(.subheadline).lineLimit(1)
                        }
                        .padding(.horizontal, Spacing.md)
                        .frame(minHeight: 44)
                        .background(Color.roonGold.opacity(idea.personal ? 0.2 : 0.1), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(studio.isMaking)
                }
            }
        }
    }

    /// The options that differ from the default, so the listener sees what is switched on without opening the sheet.
    private var activeChips: [String] {
        var chips: [String] = []
        if count != 25 { chips.append(String(format: LS("mixes.opt.countValue"), count)) }
        if arc != "auto" { chips.append(MixOptionText.arc(arc)) }
        if adventurous < 0.35 { chips.append(LS("mixes.chip.familiar")) }
        if adventurous > 0.65 { chips.append(LS("mixes.chip.adventurous")) }
        if season != "subtle" { chips.append(MixOptionText.season(season)) }
        if !weather { chips.append(LS("mixes.chip.noWeather")) }
        if discovery { chips.append(LS("mixes.chip.discovery")) }
        if live { chips.append(LS("mixes.chip.live")) }
        return chips
    }

    private func start() {
        let text = wish.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !studio.isMaking else { return }
        if text.isEmpty && !discovery {
            needsWish = true
            focused = true
            Haptics.error()
            return
        }
        needsWish = false
        focused = false
        Haptics.tap()
        studio.make(SmartMixGenerator.GenerateRequest(
            prompt: text, trackCount: count, excludeLive: !live, seasonal: season,
            useWeather: weather, energyArc: arc, discovery: discovery, adventurousness: adventurous))
    }

    /// Same mix of personal ideas and plain starters as the web page.
    private func loadIdeas() async {
        guard ideas.isEmpty else { return }
        var found: [Idea] = []
        if server.isConfigured, let data = try? await server.fetchIdeas() {
            func some(_ list: [String]?, _ n: Int) -> [String] { Array((list ?? []).shuffled().prefix(n)) }
            found += some(data.moment, 2).map {
                Idea(label: String(format: LS("mixes.idea.moment"), $0), prompt: String(format: LS("mixes.idea.momentPrompt"), $0), personal: true)
            }
            found += some(data.missed, 2).map {
                Idea(label: String(format: LS("mixes.idea.missed"), $0), prompt: String(format: LS("mixes.idea.missedPrompt"), $0), personal: true)
            }
            found += some(data.lately, 1).map {
                Idea(label: String(format: LS("mixes.idea.lately"), $0), prompt: String(format: LS("mixes.idea.latelyPrompt"), $0), personal: true)
            }
            found += some(data.genres, 1).map {
                Idea(label: String(format: LS("mixes.idea.genre"), $0), prompt: String(format: LS("mixes.idea.genrePrompt"), $0), personal: false)
            }
        }
        if found.isEmpty {
            found = [
                Idea(label: LS("mixes.starter1Label"), prompt: LS("mixes.starter1Prompt"), personal: false),
                Idea(label: LS("mixes.starter2Label"), prompt: LS("mixes.starter2Prompt"), personal: false),
                Idea(label: LS("mixes.starter3Label"), prompt: LS("mixes.starter3Prompt"), personal: false),
                Idea(label: LS("mixes.starter4Label"), prompt: LS("mixes.starter4Prompt"), personal: false),
            ]
        }
        ideas = found
    }
}

/// The options, each with one plain line of explanation.
private struct MixOptionsSheet: View {
    @Environment(\.dismiss) private var dismiss

    @AppStorage(MixOptionKey.count) private var count = 25
    @AppStorage(MixOptionKey.arc) private var arc = "auto"
    @AppStorage(MixOptionKey.adventurous) private var adventurous = 0.5
    @AppStorage(MixOptionKey.season) private var season = "subtle"
    @AppStorage(MixOptionKey.weather) private var weather = true
    @AppStorage(MixOptionKey.discovery) private var discovery = false
    @AppStorage(MixOptionKey.live) private var live = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(LS("mixes.opt.count"), selection: $count) {
                        ForEach(MixOptionText.counts, id: \.self) { Text("\($0)").tag($0) }
                    }
                    .pickerStyle(.segmented)
                } header: { Text(LS("mixes.opt.count")) } footer: { Text(LS("mixes.opt.countHelp")) }

                Section {
                    Picker(LS("mixes.opt.arc"), selection: $arc) {
                        ForEach(MixOptionText.arcs, id: \.self) { Text(MixOptionText.arc($0)).tag($0) }
                    }
                } footer: { Text(LS("mixes.opt.arcHelp")) }

                Section {
                    VStack(spacing: Spacing.xs) {
                        Slider(value: $adventurous, in: 0...1)
                            .accessibilityLabel(LS("mixes.opt.adventure"))
                            .accessibilityValue("\(Int((adventurous * 100).rounded()))%")
                        HStack {
                            Text(LS("mixes.opt.familiar"))
                            Spacer()
                            Text(LS("mixes.opt.adventurous"))
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                } header: { Text(LS("mixes.opt.adventure")) } footer: { Text(LS("mixes.opt.adventureHelp")) }

                Section {
                    Picker(LS("mixes.opt.season"), selection: $season) {
                        ForEach(MixOptionText.seasons, id: \.self) { Text(MixOptionText.season($0)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } header: { Text(LS("mixes.opt.season")) } footer: { Text(LS("mixes.opt.seasonHelp")) }

                Section {
                    Toggle(LS("mixes.opt.weather"), isOn: $weather)
                } footer: { Text(LS("mixes.opt.weatherHelp")) }

                Section {
                    Toggle(LS("mixes.opt.discovery"), isOn: $discovery)
                } footer: { Text(LS("mixes.opt.discoveryHelp")) }

                Section {
                    Toggle(LS("mixes.opt.live"), isOn: $live)
                } footer: { Text(LS("mixes.opt.liveHelp")) }

                Section {
                    Button(LS("mixes.opt.reset")) {
                        count = 25; arc = "auto"; adventurous = 0.5; season = "subtle"
                        weather = true; discovery = false; live = false
                    }
                }
            }
            .navigationTitle(LS("mixes.opt.title"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(LS("mixes.opt.done")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
