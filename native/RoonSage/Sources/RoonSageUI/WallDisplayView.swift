import RoonSageCore
import SwiftUI

/// A dedicated "listening room" display for a TV or tablet, on top of the
/// immersive Now Playing: large artwork on a dominant-colour wash, with an
/// info panel that auto-rotates between the track, the artist bio, and the album
/// review (reusing the editorial cache from feature #3). Chrome — a close button
/// and the rotation-interval stepper — is hidden until you tap.
///
/// (Related-artists and an optional YouTube panel are future additions; this
/// ships the rotating art + editorial core.)
@MainActor
struct WallDisplayView: View {
    @Environment(RoonClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    // Reads the ACTIVE output rather than taking a zone: the wall display used
    // to be constructed with `WallDisplayView(zone:)` from the zone hero only, so
    // it was unreachable on this device — the one output most likely to be
    // propped up on a shelf as a display.

    @AppStorage("wallDisplayInterval") private var interval: Double = 12   // seconds per panel
    @AppStorage("djHostMode") private var djHostMode = "facts"
    @State private var panelIndex = 0
    @State private var tint: Color = .black
    @State private var bio: Editorial?
    @State private var review: Editorial?
    @State private var hostLine: DJHost.Line?
    @State private var lastTrack: (title: String, artist: String?, album: String?)?
    @State private var loadingHost = false
    @State private var showLinerNotes = false
    @State private var showChrome = false

    private enum Panel: Equatable {
        case track
        case host(DJHost.Card)
        case bio(Editorial)
        case review(Editorial)
    }

    private var currentHostMode: DJHostMode { DJHostMode(rawValue: djHostMode) ?? .facts }

    /// Panels grow as DJ Host cards / editorial load; `panelIndex` is always taken modulo count.
    private var panels: [Panel] {
        var p: [Panel] = [.track]
        if currentHostMode != .off, let cards = hostLine?.cards, !cards.isEmpty {
            p.append(contentsOf: cards.map { .host($0) })
        } else {
            if let bio, !bio.body.isEmpty { p.append(.bio(bio)) }
            if let review, !review.body.isEmpty { p.append(.review(review)) }
        }
        return p
    }

    private var artURL: URL? {
        client.activeNowPlaying?.imageKey.flatMap { client.imageURL(forKey: $0, size: 1200) }
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [tint.opacity(0.85), .black], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            content
            if showChrome { chrome.transition(.opacity) }
        }
        .environment(\.colorScheme, .dark)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(Motion.quick) { showChrome.toggle() } }
        .task(id: artURL) { await loadArtTint() }
        .task(id: "\(client.activeNowPlaying?.title ?? "")|\(djHostMode)") { await loadEditorial(refresh: false) }
        .task(id: interval) { await rotate() }
        .sheet(isPresented: $showLinerNotes) {
            if let np = client.activeNowPlaying {
                DJHostLinerNotesSheet(
                    title: np.title, artist: np.artist, album: np.album,
                    line: hostLine, modeRaw: $djHostMode, isLoading: loadingHost,
                    onRefresh: { Task { await loadEditorial(refresh: true) } }
                )
            }
        }
        #if os(macOS)
        .frame(minWidth: 800, minHeight: 600)
        #endif
    }

    // MARK: - Layout

    private var content: some View {
        // Landscape (TV/iPad/Mac) reads best side-by-side; a narrow phone stacks.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 48) {
                artwork.frame(maxWidth: 520)
                panel.frame(maxWidth: 520)
            }
            .padding(56)
            VStack(spacing: 32) {
                artwork.frame(maxHeight: 360)
                panel
            }
            .padding(32)
        }
    }

    private var artwork: some View {
        Group {
            if let artURL {
                CachedArtImage(url: artURL) { ProgressView().controlSize(.large) }
                    .aspectRatio(1, contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: 24).fill(.white.opacity(0.1))
                    .overlay(Image(systemName: "music.note").font(.system(size: 90)).foregroundStyle(.white.opacity(0.5)))
                    .aspectRatio(1, contentMode: .fit)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .shadow(color: .black.opacity(0.5), radius: 30, y: 16)
    }

    @ViewBuilder
    private var panel: some View {
        let np = client.activeNowPlaying
        VStack(alignment: .leading, spacing: 16) {
            switch panels[panelIndex % max(1, panels.count)] {
            case .track:
                Text(np?.title.displayTitle ?? "Er speelt niets")
                    .font(.system(size: 40, weight: .bold))
                    .lineLimit(3)
                if let artist = np?.artist {
                    Text(artist).font(.system(size: 28, weight: .medium)).foregroundStyle(.white.opacity(0.8))
                }
                if let album = np?.album {
                    Text(album).font(.system(size: 20)).foregroundStyle(.white.opacity(0.6))
                }
            case .host(let card):
                HStack(spacing: 8) {
                    Label(card.tag.uppercased(), systemImage: djHostSymbol(for: card.kind))
                        .font(.caption.bold())
                        .foregroundStyle(djHostAccent(for: card.kind))
                    Spacer()
                    if let src = card.source, !src.isEmpty {
                        if let raw = card.url, raw.lowercased().hasPrefix("https://"), let url = URL(string: raw) {
                            Link("\(src) ↗", destination: url)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.65))
                        } else {
                            Text(src).font(.caption2).foregroundStyle(.white.opacity(0.5))
                        }
                    }
                }
                Text(card.fullText ?? card.text).font(.system(size: 24)).lineLimit(12)
                if let trans = hostLine?.transitionSummary, !trans.isEmpty {
                    Text(trans).font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.55))
                }
            case .bio(let editorial):
                panelHeader("Over de artiest", source: editorial.source)
                Text(editorial.body).font(.system(size: 22)).lineLimit(12)
            case .review(let editorial):
                panelHeader("Over dit album", source: editorial.source)
                Text(editorial.body).font(.system(size: 22)).lineLimit(12)
            }
            Spacer(minLength: 0)
            if panels.count > 1 { panelDots }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .id(panelIndex)
        .transition(.opacity)
    }

    private func panelHeader(_ title: String, source: String) -> some View {
        HStack {
            Text(title.uppercased()).font(.caption.bold()).foregroundStyle(Color.roonGold)
            Spacer()
            Text("bron: \(source)").font(.caption2).foregroundStyle(.white.opacity(0.5))
        }
    }

    private var panelDots: some View {
        HStack(spacing: 8) {
            ForEach(0..<panels.count, id: \.self) { i in
                Circle()
                    .fill(i == panelIndex % panels.count ? Color.roonGold : Color.white.opacity(0.3))
                    .frame(width: 8, height: 8)
            }
        }
    }

    private var chrome: some View {
        VStack {
            HStack {
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title).foregroundStyle(.white.opacity(0.85))
                }
                .buttonStyle(.plain).padding().accessibilityLabel("Sluit wanddisplay")
            }
            Spacer()
            HStack(spacing: 12) {
                Menu {
                    ForEach(DJHostMode.allCases) { m in
                        Button {
                            djHostMode = m.rawValue
                        } label: {
                            Label(m.label, systemImage: m.rawValue == djHostMode ? "checkmark" : "sparkles")
                        }
                    }
                } label: {
                    Label(currentHostMode.label, systemImage: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                if hostLine != nil {
                    Button {
                        showLinerNotes = true
                    } label: {
                        Image(systemName: "doc.text")
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(LS("djHost.linerNotes"))
                }

                Divider().frame(height: 18).opacity(0.35)

                Image(systemName: "timer").foregroundStyle(.white.opacity(0.7))
                Stepper("Wissel elke \(Int(interval)) s", value: $interval, in: 4...60, step: 2)
                    .frame(maxWidth: 260)
                    .foregroundStyle(.white)
            }
            .padding()
            .background(.ultraThinMaterial, in: Capsule())
            .padding(.bottom, 24)
        }
    }

    // MARK: - Data

    @MainActor
    private func loadArtTint() async {
        guard let artURL, let colour = await ImageCache.shared.dominantColor(for: artURL) else { return }
        withAnimation(.easeInOut(duration: 0.6)) { tint = colour }
    }

    @MainActor
    private func loadEditorial(refresh: Bool) async {
        if !refresh {
            panelIndex = 0
            bio = nil; review = nil
            hostLine = nil
        }
        guard let np = client.activeNowPlaying else { return }
        if let style = currentHostMode.hostStyle {
            loadingHost = true
            let nextItem = client.queueItems.count > 1 ? client.queueItems[1] : nil
            let nextArtist = nextItem?.subtitle?
                .components(separatedBy: " • ")
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let prev = lastTrack?.title != np.title ? lastTrack : nil
            let fetched = await client.djHostLine(
                title: np.title,
                artist: np.artist,
                album: np.album,
                previousTitle: prev?.title,
                previousArtist: prev?.artist,
                previousAlbum: prev?.album,
                nextTitle: nextItem?.title,
                nextArtist: nextArtist,
                style: style,
                dutch: DJHostMode.isDutch,
                zoneID: client.selectedZone?.id ?? "wall",
                refresh: refresh
            )
            loadingHost = false
            hostLine = fetched
            lastTrack = (np.title, np.artist, np.album)
            if fetched != nil { return }
        }
        if let artist = np.artist { bio = await client.artistEditorial(name: artist) }
        if let album = np.album { review = await client.albumReview(album: album, artist: np.artist) }
    }

    private func rotate() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(max(4, interval) * 1_000_000_000))
            if Task.isCancelled { break }
            let count = panels.count
            guard count > 1 else { continue }
            withAnimation(.easeInOut(duration: 0.5)) { panelIndex = (panelIndex + 1) % count }
        }
    }
}
