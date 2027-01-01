import RoonSageCore
import SwiftUI

/// What the history rail and its full page share: the mixes, and what can be done with them.
@MainActor
@Observable
final class MixHistoryModel {
    struct Row: Identifiable {
        let result: UnifiedServerClient.ResultSummaryDTO
        let when: String
        var id: String { result.id }
        var cover: String? { result.artKey.flatMap { $0.isEmpty ? nil : UnifiedServerClient.artKeyPrefix + $0 } }
        var detail: String {
            String(format: LS("mixrail.history.tracks"), result.trackCount) + (when.isEmpty ? "" : " · " + when)
        }
    }

    private(set) var rows: [Row] = []
    private(set) var loading = true
    private(set) var failure: String?
    private(set) var hidden = false
    private(set) var busyID: String?
    var notice: String?

    func load() async {
        if rows.isEmpty { loading = true }
        failure = nil
        defer { loading = false }
        do {
            let found = try await UnifiedServerClient.shared.fetchResults(limit: 24)
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = LocalePreference.current.locale ?? .current
            formatter.unitsStyle = .full
            rows = found.map { result in
                let date = Self.parseDate(result.createdAt)
                return Row(result: result, when: date.map { formatter.localizedString(for: $0, relativeTo: Date()) } ?? "")
            }
            hidden = false
        } catch {
            if mixRailServerLacks(error) { hidden = true; rows = [] } else { failure = error.localizedDescription }
        }
    }

    func play(_ row: Row, on client: RoonClient) async {
        guard busyID == nil else { return }
        busyID = row.id
        notice = nil
        defer { busyID = nil }
        do {
            let tracks = try await UnifiedServerClient.shared.fetchResultDetail(id: row.id).tracks
            if await mixRailPlay(tracks, on: client) {
                Haptics.success()
            } else {
                notice = tracks.isEmpty ? LS("mixrail.history.emptyMix") : LS("mixrail.noOutput")
            }
        } catch {
            notice = error.localizedDescription
        }
    }

    func delete(_ row: Row) async {
        notice = nil
        do {
            try await UnifiedServerClient.shared.deleteResult(id: row.id)
            rows.removeAll { $0.id == row.id }
        } catch {
            notice = error.localizedDescription
        }
    }

    /// The server writes ISO 8601 with or without fractions of a second.
    private static func parseDate(_ text: String) -> Date? {
        if let date = ISO8601DateFormatter().date(from: text) { return date }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }
}

/// "Made earlier": the latest mixes as covers, with a page for all of them.
@MainActor
struct MixHistoryRail: View {
    let open: (String) -> Void

    @Environment(RoonClient.self) private var client
    @State private var model = MixHistoryModel()
    @State private var pendingDelete: MixHistoryModel.Row?

    var body: some View {
        Group {
            if !model.hidden {
                VStack(alignment: .leading, spacing: Spacing.md) {
                    sectionHeader(LS("mixrail.history.title")) {
                        if model.rows.count > 6 {
                            NavigationLink {
                                MixHistoryPage(model: model, open: open)
                            } label: {
                                Text(LS("mixrail.history.showAll")).font(.subheadline).frame(minHeight: 44)
                            }
                        }
                    }
                    content
                    if let notice = model.notice {
                        Label(notice, systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task { await model.load() }
        .onChange(of: MixStudio.shared.isMaking) { _, making in
            if !making { Task { await model.load() } }
        }
        .mixDeleteConfirmation($pendingDelete) { row in Task { await model.delete(row) } }
    }

    @ViewBuilder private var content: some View {
        if let failure = model.failure {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                Text(failure).font(.subheadline).foregroundStyle(.secondary)
                Button(LS("state.retry")) { Task { await model.load() } }
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
            }
        } else if model.loading {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(rows: rowGrid, spacing: Spacing.md) {
                    ForEach(0..<4, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: Radius.lg).fill(.quaternary).frame(width: 260)
                    }
                }
            }
            .frame(height: 2 * 84 + Spacing.sm)
            .scrollDisabled(true)
            .accessibilityHidden(true)
        } else if model.rows.isEmpty {
            Text(LS("mixrail.history.empty")).font(.subheadline).foregroundStyle(.secondary)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(rows: rowGrid, spacing: Spacing.md) {
                    ForEach(model.rows.prefix(6)) { row in cell(row) }
                }
            }
            .frame(height: 2 * 84 + Spacing.sm)
        }
    }

    private var rowGrid: [GridItem] { [GridItem(.fixed(84), spacing: Spacing.sm), GridItem(.fixed(84))] }

    private func cell(_ row: MixHistoryModel.Row) -> some View {
        HStack(spacing: Spacing.sm) {
            Button { open(row.id) } label: {
                HStack(spacing: Spacing.md) {
                    AlbumArtView(imageKey: row.cover, size: 68, cornerRadius: Radius.md)
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text(row.result.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Text(row.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(row.result.title)
            .accessibilityValue(row.detail)
            MixPlayDot(busy: model.busyID == row.id, title: row.result.title) {
                Task { await model.play(row, on: client) }
            }
            .disabled(model.busyID != nil)
        }
        .frame(width: 290, height: 84)
        .contextMenu { mixMenu(row) }
    }

    @ViewBuilder private func mixMenu(_ row: MixHistoryModel.Row) -> some View {
        Button { Task { await model.play(row, on: client) } } label: {
            Label(LS("mixrail.history.play"), systemImage: "play.fill")
        }
        Button(role: .destructive) { pendingDelete = row } label: {
            Label(LS("action.delete"), systemImage: "trash")
        }
    }
}

/// Small play button with a 44 pt target.
private struct MixPlayDot: View {
    let busy: Bool
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if busy { ProgressView().controlSize(.small) } else { Image(systemName: "play.fill").font(.footnote) }
            }
            .frame(width: 36, height: 36)
            .background(.quaternary, in: Circle())
            .tappable44()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(format: LS("mixrail.scenes.playLabel"), title))
    }
}

private extension View {
    /// One confirmation before a mix is deleted for good.
    func mixDeleteConfirmation(_ row: Binding<MixHistoryModel.Row?>, confirm: @escaping (MixHistoryModel.Row) -> Void) -> some View {
        confirmationDialog(
            LS("mixrail.history.deleteTitle"),
            isPresented: Binding(get: { row.wrappedValue != nil }, set: { if !$0 { row.wrappedValue = nil } }),
            titleVisibility: .visible, presenting: row.wrappedValue
        ) { item in
            Button(LS("action.delete"), role: .destructive) { confirm(item) }
            Button(LS("mixrail.cancel"), role: .cancel) {}
        } message: { item in
            Text(String(format: LS("mixrail.history.deleteMessage"), item.result.title))
        }
    }
}

/// Every earlier mix in a calm grid.
@MainActor
private struct MixHistoryPage: View {
    let model: MixHistoryModel
    let open: (String) -> Void

    @Environment(RoonClient.self) private var client
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var pendingDelete: MixHistoryModel.Row?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.md) {
                if let notice = model.notice {
                    Label(notice, systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary)
                }
                if model.rows.isEmpty {
                    Text(LS("mixrail.history.empty")).font(.subheadline).foregroundStyle(.secondary)
                }
                LazyVGrid(columns: coverGridColumns(compact: sizeClass == .compact), alignment: .leading, spacing: Spacing.lg) {
                    ForEach(model.rows) { row in tile(row) }
                }
            }
            .padding(Spacing.lg)
        }
        .navigationTitle(LS("mixrail.history.title"))
        .mixDeleteConfirmation($pendingDelete) { row in Task { await model.delete(row) } }
    }

    private func tile(_ row: MixHistoryModel.Row) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Button { open(row.id) } label: {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    AlbumArtView(imageKey: row.cover, fillingWidth: 200, cornerRadius: Radius.lg)
                    Text(row.result.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text(row.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(row.result.title)
            .accessibilityValue(row.detail)
        }
        .overlay(alignment: .topTrailing) {
            MixPlayDot(busy: model.busyID == row.id, title: row.result.title) {
                Task { await model.play(row, on: client) }
            }
            .disabled(model.busyID != nil)
            .padding(Spacing.xs)
        }
        .contextMenu {
            Button { Task { await model.play(row, on: client) } } label: {
                Label(LS("mixrail.history.play"), systemImage: "play.fill")
            }
            Button(role: .destructive) { pendingDelete = row } label: {
                Label(LS("action.delete"), systemImage: "trash")
            }
        }
    }
}
