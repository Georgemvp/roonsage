import AVFoundation
import RoonSageCore
import SwiftUI
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// User-facing DJ Host mode stored in `@AppStorage("djHostMode")`.
enum DJHostMode: String, CaseIterable, Identifiable {
    case off
    case facts
    case auto
    case warm
    case expert
    case night

    var id: String { rawValue }

    var hostStyle: DJHost.Style? {
        switch self {
        case .off: nil
        case .facts: .facts
        case .auto: .auto
        case .warm: .warm
        case .expert: .expert
        case .night: .night
        }
    }

    var label: String {
        switch self {
        case .off: LS("djHost.mode.off")
        case .facts: LS("djHost.mode.facts")
        case .auto: LS("djHost.mode.auto")
        case .warm: LS("djHost.mode.warm")
        case .expert: LS("djHost.mode.expert")
        case .night: LS("djHost.mode.night")
        }
    }

    static var isDutch: Bool {
        if let locale = LocalePreference.current.locale {
            return locale.language.languageCode?.identifier == "nl"
        }
        return Locale.preferredLanguages.first?.hasPrefix("nl") == true
    }
}

func djHostSymbol(for kind: String) -> String {
    switch kind {
    case "ai": "sparkles"
    case "library": "heart.fill"
    case "recording": "mic.fill"
    case "credits": "slider.horizontal.3"
    case "connections": "link"
    case "album": "opticaldisc"
    case "release": "tag.fill"
    case "lineup": "person.3.fill"
    case "mood": "waveform"
    case "popularity": "star.fill"
    case "similar": "point.3.connected.trianglepath.dotted"
    case "up_next": "forward.end.fill"
    case "story": "book.pages"
    case "notes": "doc.text"
    case "biography": "person.text.rectangle"
    case "wiki": "globe"
    default: "music.note"
    }
}

func djHostAccent(for kind: String) -> Color {
    switch kind {
    case "ai": Color.roonGold
    case "library": Color(red: 0.99, green: 0.55, blue: 0.65)
    case "recording": Color(red: 0.96, green: 0.54, blue: 0.78)
    case "credits", "lineup": Color(red: 0.54, green: 0.76, blue: 0.98)
    case "connections", "similar": Color(red: 0.74, green: 0.64, blue: 0.99)
    case "mood": Color(red: 0.35, green: 0.88, blue: 0.82)
    case "popularity": Color(red: 0.99, green: 0.78, blue: 0.34)
    case "up_next": Color(red: 0.38, green: 0.88, blue: 0.65)
    default: .white.opacity(0.86)
    }
}

private func djSafeURL(_ raw: String?) -> URL? {
    guard let raw, raw.lowercased().hasPrefix("https://"), let url = URL(string: raw) else { return nil }
    return url
}

private func copyToClipboard(_ text: String) {
    #if canImport(AppKit)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #elseif canImport(UIKit)
    UIPasteboard.general.string = text
    #endif
}

@MainActor
@Observable
final class DJHostSpeaker: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    var speakingCardID: String?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func toggle(text: String, cardID: String, dutch: Bool) {
        if speakingCardID == cardID {
            stop()
            return
        }
        stop()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: trimmed)
        let prefix = dutch ? "nl" : "en"
        let matching = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.lowercased().hasPrefix(prefix) }
        if let best = matching.sorted(by: { $0.quality.rawValue > $1.quality.rawValue }).first {
            utterance.voice = best
        } else {
            utterance.voice = AVSpeechSynthesisVoice(language: dutch ? "nl-NL" : "en-US")
        }
        speakingCardID = cardID
        synthesizer.speak(utterance)
    }

    func stop() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        speakingCardID = nil
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.speakingCardID = nil }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.speakingCardID = nil }
    }
}

/// Compact frosted-glass rotating DJ Host card shared by `PlayerScreen` and other native views.
@MainActor
struct DJHostCardView: View {
    let line: DJHost.Line
    let mode: DJHostMode
    let isLoading: Bool
    let onRefresh: () -> Void
    let onExpand: () -> Void

    @State private var index = 0
    @State private var paused = false
    @State private var speaker = DJHostSpeaker()

    private var cards: [DJHost.Card] { line.cards }
    private var current: DJHost.Card? {
        guard !cards.isEmpty else { return nil }
        return cards[index % cards.count]
    }

    var body: some View {
        if let card = current {
            let accent = djHostAccent(for: card.kind)
            let cardID = "\(index % max(1, cards.count))|\(card.tag)"
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    HStack(spacing: 5) {
                        Image(systemName: djHostSymbol(for: card.kind))
                            .font(.caption2.weight(.bold))
                        Text(card.tag.uppercased())
                            .font(.caption2.weight(.bold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(accent.opacity(0.18), in: Capsule())

                    if let src = card.source, !src.isEmpty {
                        if let url = djSafeURL(card.url) {
                            Link(destination: url) {
                                Text("\(src) ↗")
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.65))
                                    .lineLimit(1)
                            }
                        } else {
                            Text(src)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.55))
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 4)

                    if cards.count > 1 {
                        Button {
                            Haptics.tap()
                            paused.toggle()
                        } label: {
                            Image(systemName: paused ? "play.fill" : "pause.fill")
                                .font(.caption2)
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(paused ? LS("djHost.resume") : LS("djHost.pause"))
                    }

                    Button {
                        Haptics.tap()
                        speaker.toggle(text: card.fullText ?? card.text, cardID: cardID, dutch: DJHostMode.isDutch)
                    } label: {
                        Image(systemName: speaker.speakingCardID == cardID ? "stop.fill" : "speaker.wave.2")
                            .font(.caption2)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(speaker.speakingCardID == cardID ? LS("djHost.stopSpeaking") : LS("djHost.speak"))

                    if mode != .facts {
                        Button {
                            Haptics.tap()
                            onRefresh()
                        } label: {
                            if isLoading {
                                ProgressView().controlSize(.mini).frame(width: 24, height: 24)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.caption2)
                                    .frame(width: 24, height: 24)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(isLoading)
                        .accessibilityLabel(LS("djHost.refresh"))
                    }

                    Button {
                        Haptics.tap()
                        onExpand()
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption2)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(LS("djHost.linerNotes"))
                }

                Text(card.text)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentShape(Rectangle())
                    .onTapGesture { onExpand() }

                if cards.count > 1 {
                    HStack(spacing: 8) {
                        HStack(spacing: 4) {
                            ForEach(0..<cards.count, id: \.self) { idx in
                                Capsule()
                                    .fill(idx == (index % cards.count) ? Color.roonGold : Color.white.opacity(0.28))
                                    .frame(width: idx == (index % cards.count) ? 14 : 6, height: 5)
                                    .onTapGesture {
                                        withAnimation(Motion.quick) { index = idx }
                                    }
                            }
                        }
                        Spacer()
                        Button {
                            withAnimation(Motion.quick) { index = (index - 1 + cards.count) % cards.count }
                        } label: {
                            Image(systemName: "chevron.left").font(.caption2.weight(.semibold))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(LS("djHost.previous"))

                        Text("\((index % cards.count) + 1)/\(cards.count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.6))

                        Button {
                            withAnimation(Motion.quick) { index = (index + 1) % cards.count }
                        } label: {
                            Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(LS("djHost.next"))
                    }
                }
            }
            .padding(12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Radius.md))
            .overlay(RoundedRectangle(cornerRadius: Radius.md).stroke(.white.opacity(0.14), lineWidth: 1))
            .foregroundStyle(.white)
            .task(id: "\(line.text)|\(paused)|\(cards.count)") {
                guard cards.count > 1, !paused else { return }
                while !Task.isCancelled {
                    let delaySec: UInt64 = (cards[index % cards.count].ai ? 18 : 13) * 1_000_000_000
                    try? await Task.sleep(nanoseconds: delaySec)
                    if Task.isCancelled || paused { break }
                    withAnimation(.easeInOut(duration: 0.35)) {
                        index = (index + 1) % cards.count
                    }
                }
            }
            .onChange(of: line.text) { _, _ in index = 0 }
            .onDisappear { speaker.stop() }
        }
    }
}

/// Full scrollable Liner Notes sheet showing every DJ Host card untruncated with links, copy, speak and mode switching.
@MainActor
struct DJHostLinerNotesSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let artist: String?
    let album: String?
    let line: DJHost.Line?
    @Binding var modeRaw: String
    let isLoading: Bool
    let onRefresh: () -> Void

    @State private var speaker = DJHostSpeaker()
    @State private var copiedIdx: Int?

    private var currentMode: DJHostMode {
        DJHostMode(rawValue: modeRaw) ?? .facts
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.md) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title.displayTitle)
                            .font(.title2.bold())
                        let meta = [artist, album].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                        if !meta.isEmpty {
                            Text(meta)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        if let trans = line?.transitionSummary, !trans.isEmpty {
                            Text(trans)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .padding(.top, 2)
                        }
                    }

                    if let cards = line?.cards, !cards.isEmpty {
                        ForEach(Array(cards.enumerated()), id: \.offset) { idx, card in
                            cardRow(card, index: idx)
                        }
                    } else if isLoading {
                        HStack(spacing: 8) {
                            ProgressView()
                            LT("djHost.loading")
                        }
                        .padding(.vertical, Spacing.lg)
                    } else {
                        ContentUnavailableView(LS("djHost.emptyTitle"), systemImage: "text.bubble")
                    }
                }
                .padding(Spacing.lg)
            }
            .navigationTitle(LS("djHost.linerNotes"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LS("nowPlaying.close")) { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    HStack(spacing: 8) {
                        Menu {
                            ForEach(DJHostMode.allCases) { m in
                                Button {
                                    modeRaw = m.rawValue
                                } label: {
                                    Label(m.label, systemImage: m.rawValue == modeRaw ? "checkmark" : "waveform")
                                }
                            }
                        } label: {
                            Label(currentMode.label, systemImage: "sparkles")
                        }
                        if currentMode != .facts && currentMode != .off {
                            Button {
                                onRefresh()
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .disabled(isLoading)
                            .accessibilityLabel(LS("djHost.refresh"))
                        }
                    }
                }
            }
        }
        .onDisappear { speaker.stop() }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 520)
        #endif
    }

    private func cardRow(_ card: DJHost.Card, index: Int) -> some View {
        let accent = djHostAccent(for: card.kind)
        let cardID = "sheet|\(index)|\(card.tag)"
        let fullText = card.fullText ?? card.text
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(card.tag, systemImage: djHostSymbol(for: card.kind))
                    .font(.caption.bold())
                    .foregroundStyle(accent)
                Spacer()
                if let src = card.source, !src.isEmpty {
                    if let url = djSafeURL(card.url) {
                        Link("\(src) ↗", destination: url)
                            .font(.caption)
                    } else {
                        Text(src)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Text(fullText)
                .font(.body)
                .textSelection(.enabled)

            HStack(spacing: 12) {
                Button {
                    copyToClipboard(fullText)
                    copiedIdx = index
                    Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        if copiedIdx == index { copiedIdx = nil }
                    }
                } label: {
                    Label(copiedIdx == index ? LS("djHost.copied") : LS("djHost.copy"),
                          systemImage: copiedIdx == index ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    speaker.toggle(text: fullText, cardID: cardID, dutch: DJHostMode.isDutch)
                } label: {
                    Label(speaker.speakingCardID == cardID ? LS("djHost.stopSpeaking") : LS("djHost.speak"),
                          systemImage: speaker.speakingCardID == cardID ? "stop.fill" : "speaker.wave.2")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(card.ai ? Color.roonGold.opacity(0.12) : Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: Radius.md))
        .overlay(RoundedRectangle(cornerRadius: Radius.md).stroke(card.ai ? Color.roonGold.opacity(0.35) : Color.primary.opacity(0.08), lineWidth: 1))
    }
}
