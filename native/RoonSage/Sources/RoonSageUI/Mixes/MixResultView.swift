import RoonSageCore
import SwiftUI

/// One finished mix: what it is, play and save, a way to steer it, and its songs.
struct MixResultView: View {
    /// Called after the mix was deleted from the history, so the lists behind this screen can reload.
    var onDeleted: () -> Void = {}

    @Environment(RoonClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let studio = MixStudio.shared
    private let server = UnifiedServerClient.shared

    private struct Notice: Equatable {
        let id = UUID()
        let text: String
    }

    /// Worked out once per change of the songs, not on every draw.
    private struct Derived: Equatable {
        var covers: [String] = []
        var facts = ""
        var energies: [Double] = []
    }

    @State private var derived = Derived()
    @State private var renaming = false
    @State private var draftTitle = ""
    @State private var confirmDelete = false
    @State private var adjustText = ""
    @State private var saving = false
    @State private var saveNote: (text: String, ok: Bool)?
    @State private var notice: Notice?
    @FocusState private var adjustFocused: Bool

    var body: some View {
        Group {
            if let mix = studio.mix {
                content(mix)
            } else {
                Color.clear.onAppear { dismiss() }
            }
        }
        .navigationTitle("")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    // MARK: Layout

    private func content(_ mix: MixStudio.Mix) -> some View {
        List {
            header(mix)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            ForEach(Array(mix.tracks.enumerated()), id: \.element.id) { index, track in
                row(track, index: index, mix: mix)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(alignment: .top) { backdrop }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button(LS("mixes.rename.menu"), systemImage: "pencil") { beginRename(mix) }
                    if mix.resultID != nil {
                        Button(LS("action.delete"), systemImage: "trash", role: .destructive) { confirmDelete = true }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").tappable44()
                }
                .accessibilityLabel(LS("mixes.result.more"))
            }
        }
        .alert(LS("mixes.rename.title"), isPresented: $renaming) {
            TextField(LS("mixes.rename.placeholder"), text: $draftTitle)
            Button(LS("ask.cancel"), role: .cancel) {}
            Button(LS("ask.save")) {
                let name = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { studio.mix?.title = name }
            }
        }
        .confirmationDialog(LS("mixes.delete.title"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(LS("action.delete"), role: .destructive) { Task { await delete(mix) } }
            Button(LS("ask.cancel"), role: .cancel) {}
        } message: {
            Text(LS("mixes.delete.message"))
        }
        .safeAreaInset(edge: .bottom) {
            if let notice {
                Text(notice.text)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Spacing.lg)
                    .padding(.vertical, Spacing.md)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, Spacing.sm)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : Motion.spring, value: notice)
        .task(id: notice?.id) {
            guard notice != nil else { return }
            try? await Task.sleep(for: .seconds(3))
            notice = nil
        }
        .onChange(of: mix.tracks, initial: true) { derived = Self.derive(mix.tracks) }
    }

    private func header(_ mix: MixStudio.Mix) -> some View {
        VStack(spacing: Spacing.lg) {
            mosaic
                .frame(maxWidth: 280)
                .clipShape(RoundedRectangle(cornerRadius: Radius.xl))
                .shadow(color: .roonShadow, radius: 16, y: 8)
                .accessibilityHidden(true)

            VStack(spacing: Spacing.sm) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
                    Text(mix.title.isEmpty ? LS("mixes.defaultTitle") : mix.title)
                        .font(.title.weight(.bold))
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    Button { beginRename(mix) } label: {
                        Image(systemName: "pencil").font(.subheadline).tappable44()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(LS("mixes.rename.menu"))
                }
                let text = mix.story.isEmpty ? mix.note : mix.story
                if !text.isEmpty {
                    Text(text)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                Text(derived.facts)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: Spacing.sm) {
                Button { play(mix.tracks) } label: {
                    Label(LS("mixes.result.play"), systemImage: "play.fill")
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(.white)
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(Color.roonGold)
                .accessibilityIdentifier("mix.play")

                if server.isConfigured {
                    Button { Task { await save() } } label: {
                        HStack(spacing: Spacing.sm) {
                            if saving { ProgressView().controlSize(.small) }
                            Label(mix.playlistID == nil ? LS("mixes.result.save") : LS("mixes.result.update"),
                                  systemImage: "tray.and.arrow.down")
                        }
                        .frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(saving)

                    if let saveNote {
                        Label(saveNote.text, systemImage: saveNote.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(saveNote.ok ? Color.roonSuccess : Color.roonWarning)
                            .multilineTextAlignment(.center)
                    }
                }
            }

            if derived.energies.count >= 3 { energyLine }

            if mix.request != nil { adjustBlock }
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.top, Spacing.sm)
        .padding(.bottom, Spacing.md)
    }

    // MARK: Covers

    @ViewBuilder private var mosaic: some View {
        if derived.covers.count >= 4 {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    AlbumArtView(imageKey: derived.covers[0], fillingWidth: 140, cornerRadius: 0)
                    AlbumArtView(imageKey: derived.covers[1], fillingWidth: 140, cornerRadius: 0)
                }
                HStack(spacing: 0) {
                    AlbumArtView(imageKey: derived.covers[2], fillingWidth: 140, cornerRadius: 0)
                    AlbumArtView(imageKey: derived.covers[3], fillingWidth: 140, cornerRadius: 0)
                }
            }
        } else {
            AlbumArtView(imageKey: derived.covers.first, fillingWidth: 280, cornerRadius: 0)
        }
    }

    /// The same covers, far too big and blurred, as a soft glow behind the list.
    private var backdrop: some View {
        mosaic
            .frame(maxWidth: .infinity)
            .scaleEffect(1.3)
            .blur(radius: 60)
            .saturation(1.3)
            .opacity(0.45)
            .frame(height: 420, alignment: .top)
            .clipped()
            .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom))
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var energyLine: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(LS("mixes.result.energy")).font(.caption).foregroundStyle(.secondary)
            ZStack {
                EnergyShape(values: derived.energies, closed: true)
                    .fill(LinearGradient(colors: [Color.roonGold.opacity(0.35), Color.roonGold.opacity(0.02)],
                                         startPoint: .top, endPoint: .bottom))
                EnergyShape(values: derived.energies, closed: false)
                    .stroke(Color.roonGold, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            .frame(height: 44)
            .accessibilityElement()
            .accessibilityLabel(LS("mixes.result.energy"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Adjusting

    private var adjustBlock: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text(LS("mixes.adjust.title")).font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Spacing.sm) {
                    ForEach([LS("mixes.adj.calm"), LS("mixes.adj.energy"), LS("mixes.adj.new"), LS("mixes.adj.short")], id: \.self) { label in
                        Button { adjust(label) } label: {
                            Text(label)
                                .font(.subheadline)
                                .padding(.horizontal, Spacing.md)
                                .frame(minHeight: 44)
                                .background(Color.roonGold.opacity(0.12), in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(studio.isMaking)
                    }
                }
            }
            HStack(spacing: Spacing.sm) {
                TextField(LS("mixes.adjust.placeholder"), text: $adjustText)
                    .focused($adjustFocused)
                    .submitLabel(.go)
                    .onSubmit { adjust(adjustText) }
                    .padding(.horizontal, Spacing.md)
                    .frame(minHeight: 44)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: Radius.lg))
                Button { adjust(adjustText) } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title).tappable44()
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.roonGold)
                .disabled(studio.isMaking)
                .accessibilityLabel(LS("mixes.adjust.go"))
            }
            if !studio.kept.isEmpty || !studio.leftOut.isEmpty {
                Text(String(format: LS("mixes.adjust.held"), studio.kept.count, studio.leftOut.count))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Text(LS("mixes.adjust.hint")).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func adjust(_ text: String) {
        let change = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard change.isEmpty == false || !studio.kept.isEmpty || !studio.leftOut.isEmpty else {
            show(LS("mixes.adjust.needChange"))
            return
        }
        adjustFocused = false
        Haptics.tap()
        adjustText = ""
        studio.adjust(change)
        // The progress card is on the screen behind this one.
        dismiss()
    }

    // MARK: Songs

    private func row(_ track: UnifiedServerClient.TrackDTO, index: Int, mix: MixStudio.Mix) -> some View {
        let kept = studio.kept.contains(track.ratingKey)
        let canSteer = mix.request != nil
        return Button { play(Array(mix.tracks[index...])) } label: {
            HStack(spacing: Spacing.md) {
                AlbumArtView(imageKey: track.coverKey, size: 48, cornerRadius: Radius.md)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title.displayTitle).font(.body).lineLimit(1)
                    Text(track.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    if let reason = track.reason, !reason.isEmpty {
                        Text(reason).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                if kept {
                    Image(systemName: "pin.fill").font(.footnote).foregroundStyle(Color.roonGold)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: Spacing.xs, leading: Spacing.lg, bottom: Spacing.xs, trailing: Spacing.lg))
        .listRowBackground(Color.clear)
        .accessibilityElement(children: .combine)
        .accessibilityHint(LS("mixes.row.hint"))
        .accessibilityValue(kept ? LS("mixes.row.pinned") : "")
        .accessibilityAction(named: LS("mixes.row.next")) { queue(track, next: true) }
        .accessibilityAction(named: LS("mixes.row.queue")) { queue(track, next: false) }
        .accessibilityAction(named: LS("mixes.row.like")) { vote(track, "up") }
        .accessibilityAction(named: LS("mixes.row.dislike")) { vote(track, "down") }
        .accessibilityAction(named: LS("mixes.row.remove")) { remove(track) }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button { vote(track, "up") } label: { Label(LS("mixes.row.like"), systemImage: "hand.thumbsup") }
                .tint(Color.roonSuccess)
            Button { vote(track, "down") } label: { Label(LS("mixes.row.dislike"), systemImage: "hand.thumbsdown") }
                .tint(.gray)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { remove(track) } label: { Label(LS("mixes.row.remove"), systemImage: "trash") }
            if canSteer {
                Button { keep(track) } label: {
                    Label(kept ? LS("mixes.row.unpin") : LS("mixes.row.pin"), systemImage: kept ? "pin.slash" : "pin")
                }
                .tint(Color.roonGold)
            }
        }
        .contextMenu {
            Button(LS("mixes.row.playFrom"), systemImage: "play.fill") { play(Array(mix.tracks[index...])) }
            Button(LS("mixes.row.next"), systemImage: "text.insert") { queue(track, next: true) }
            Button(LS("mixes.row.queue"), systemImage: "text.append") { queue(track, next: false) }
            if canSteer {
                Button(kept ? LS("mixes.row.unpin") : LS("mixes.row.pin"), systemImage: kept ? "pin.slash" : "pin") { keep(track) }
            }
            Button(LS("mixes.row.like"), systemImage: "hand.thumbsup") { vote(track, "up") }
            Button(LS("mixes.row.dislike"), systemImage: "hand.thumbsdown") { vote(track, "down") }
            Button(LS("mixes.row.remove"), systemImage: "trash", role: .destructive) { remove(track) }
        }
    }

    // MARK: Actions

    private var hasOutput: Bool { client.localOutputSelected || client.selectedZone != nil }

    private func play(_ tracks: [UnifiedServerClient.TrackDTO]) {
        guard !tracks.isEmpty else { return }
        guard hasOutput else { show(LS("mixes.noOutput")); return }
        Haptics.tap()
        let records = tracks.map(\.asTrackRecord)
        Task { await client.playToActiveOutput(records) }
    }

    private func queue(_ track: UnifiedServerClient.TrackDTO, next: Bool) {
        guard hasOutput else { show(LS("mixes.noOutput")); return }
        Haptics.tap()
        let records = [track.asTrackRecord]
        Task {
            await client.queueToActiveOutput(records, next: next)
            show(next ? LS("mixes.row.nextDone") : LS("mixes.row.queueDone"))
        }
    }

    private func keep(_ track: UnifiedServerClient.TrackDTO) {
        Haptics.tap()
        studio.toggleKept(track.ratingKey)
    }

    private func remove(_ track: UnifiedServerClient.TrackDTO) {
        Haptics.tap()
        withAnimation(reduceMotion ? nil : Motion.standard) { studio.remove(track.ratingKey) }
    }

    private func vote(_ track: UnifiedServerClient.TrackDTO, _ vote: String) {
        Task {
            do {
                try await server.sendFeedback(ratingKey: track.ratingKey, vote: vote)
                Haptics.success()
                show(vote == "up" ? LS("mixes.row.likeDone") : LS("mixes.row.dislikeDone"))
            } catch {
                show(LS("mixes.row.feedbackFailed"))
            }
        }
    }

    private func beginRename(_ mix: MixStudio.Mix) {
        draftTitle = mix.title
        renaming = true
    }

    private func save() async {
        guard let mix = studio.mix, !saving else { return }
        saving = true
        saveNote = nil
        defer { saving = false }
        do {
            let result = try await server.savePlaylist(
                title: mix.title.isEmpty ? LS("mixes.defaultTitle") : mix.title, narrative: mix.story,
                trackKeys: mix.tracks.map(\.ratingKey), playlistID: mix.playlistID)
            if let id = result.playlistID { studio.mix?.playlistID = id }
            let saved = result.inPlex || result.inRoon
            let text: String
            switch (result.inPlex, result.inRoon) {
            case (true, true): text = LS("mixes.save.both")
            case (true, false): text = LS("mixes.save.plex")
            case (false, true): text = LS("mixes.save.roon")
            case (false, false): text = LS("mixes.save.none")
            }
            if let problem = result.error, !problem.isEmpty {
                let lead = saved ? LS("mixes.save.partial") : LS("mixes.save.failed")
                saveNote = (String(format: lead, problem), false)
                Haptics.error()
            } else {
                saveNote = (text, saved)
                saved ? Haptics.success() : Haptics.error()
            }
        } catch {
            saveNote = (String(format: LS("mixes.save.failed"), error.localizedDescription), false)
            Haptics.error()
        }
        if let saveNote { AccessibilityNotification.Announcement(saveNote.text).post() }
    }

    private func delete(_ mix: MixStudio.Mix) async {
        guard let id = mix.resultID else { return }
        do {
            try await server.deleteResult(id: id)
            studio.close()
            onDeleted()
            dismiss()
        } catch {
            show(LS("mixes.delete.failed"))
        }
    }

    private func show(_ text: String) {
        notice = Notice(text: text)
        AccessibilityNotification.Announcement(text).post()
    }

    // MARK: Derived

    private static func derive(_ tracks: [UnifiedServerClient.TrackDTO]) -> Derived {
        // Four different albums make a better mosaic than four covers of one.
        var seen = Set<String>()
        var covers: [String] = []
        for track in tracks {
            let album = track.album.map { "\(track.artist)|\($0)" } ?? track.ratingKey
            if seen.insert(album).inserted { covers.append(track.coverKey) }
            if covers.count == 4 { break }
        }
        if covers.count < 4 { covers = Array(covers.prefix(1)) }

        var parts = [tracks.count == 1 ? LS("mixes.songOne") : String(format: LS("mixes.songMany"), tracks.count)]
        let total = tracks.reduce(0) { $0 + ($1.durationMs ?? 0) } / 1000
        if total >= 60 {
            let formatter = DateComponentsFormatter()
            formatter.allowedUnits = [.hour, .minute]
            formatter.unitsStyle = .short
            formatter.zeroFormattingBehavior = .dropAll
            var calendar = Calendar.current
            calendar.locale = LocalePreference.current.locale ?? .current
            formatter.calendar = calendar
            if let text = formatter.string(from: TimeInterval(total)) { parts.append(text) }
        }
        return Derived(covers: covers, facts: parts.joined(separator: " · "), energies: tracks.compactMap(\.energy))
    }
}

/// The energy of the songs in order, as a line (or, closed, as the area under it).
private struct EnergyShape: Shape {
    let values: [Double]
    let closed: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard values.count > 1 else { return path }
        let step = rect.width / CGFloat(values.count - 1)
        func point(_ i: Int) -> CGPoint {
            CGPoint(x: CGFloat(i) * step, y: rect.maxY - CGFloat(min(1, max(0, values[i]))) * rect.height)
        }
        path.move(to: closed ? CGPoint(x: 0, y: rect.maxY) : point(0))
        if closed { path.addLine(to: point(0)) }
        for i in 1..<values.count { path.addLine(to: point(i)) }
        if closed {
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.closeSubpath()
        }
        return path
    }
}
