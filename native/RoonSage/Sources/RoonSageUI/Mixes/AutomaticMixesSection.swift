import RoonSageCore
import SwiftUI

/// "Mixes that make themselves": the three automatic kinds, whether they are on, and a way to turn one on.
@MainActor
struct AutomaticMixesSection: View {
    private enum Kind: CaseIterable, Identifiable {
        case smart, daypart, discovery
        var id: Self { self }
        var icon: String {
            switch self {
            case .smart: "sparkles"
            case .daypart: "clock"
            case .discovery: "binoculars"
            }
        }
        var title: String {
            switch self {
            case .smart: LS("mixrail.auto.smart.title")
            case .daypart: LS("mixrail.auto.daypart.title")
            case .discovery: LS("mixrail.auto.discovery.title")
            }
        }
        var sentence: String {
            switch self {
            case .smart: LS("mixrail.auto.smart.text")
            case .daypart: LS("mixrail.auto.daypart.text")
            case .discovery: LS("mixrail.auto.discovery.text")
            }
        }
    }

    private enum Pending: Identifiable {
        case turnOn(Kind)
        case refresh(UnifiedServerClient.ScheduleDTO)
        var id: String {
            switch self {
            case .turnOn(let kind): "on-\(kind.title)"
            case .refresh(let schedule): "run-\(schedule.id)"
            }
        }
    }

    @State private var schedules: [UnifiedServerClient.ScheduleDTO] = []
    @State private var loading = true
    @State private var failure: String?
    @State private var hidden = false
    @State private var pending: Pending?
    @State private var working = false
    @State private var notice: String?

    var body: some View {
        Group {
            if !hidden {
                VStack(alignment: .leading, spacing: Spacing.md) {
                    sectionHeader(LS("mixrail.auto.title")) { EmptyView() }
                    if let notice {
                        Label(notice, systemImage: "info.circle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    content
                }
            }
        }
        .task { await load() }
        .confirmationDialog(
            LS("mixrail.auto.confirmTitle"),
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible, presenting: pending
        ) { item in
            Button(confirmLabel(item)) { Task { await perform(item) } }
            Button(LS("mixrail.cancel"), role: .cancel) {}
        } message: { _ in
            Text(LS("mixrail.auto.confirmText"))
        }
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
            RoundedRectangle(cornerRadius: Radius.lg).fill(.quaternary).frame(height: 88)
                .accessibilityHidden(true)
        } else {
            VStack(spacing: Spacing.sm) {
                ForEach(schedules) { row($0) }
                ForEach(Kind.allCases.filter { missing($0) }) { offer($0) }
            }
        }
    }

    private func row(_ schedule: UnifiedServerClient.ScheduleDTO) -> some View {
        let kind = kind(of: schedule)
        return HStack(alignment: .top, spacing: Spacing.md) {
            Image(systemName: kind?.icon ?? "calendar")
                .font(.title3)
                .foregroundStyle(Color.roonGold)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(name(of: schedule)).font(.headline)
                Text(when(schedule)).font(.subheadline).foregroundStyle(.secondary)
                if schedule.lastError?.isEmpty == false {
                    Label(LS("mixrail.auto.lastFailed"), systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(Color.roonWarning)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Button { pending = .refresh(schedule) } label: {
                    Label(LS("mixrail.auto.refreshNow"), systemImage: "arrow.clockwise")
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3).tappable44()
            }
            .disabled(working)
            .accessibilityLabel(LS("mixrail.auto.more"))
        }
        .cardStyle()
    }

    private func offer(_ kind: Kind) -> some View {
        HStack(alignment: .top, spacing: Spacing.md) {
            Image(systemName: kind.icon)
                .font(.title3)
                .foregroundStyle(Color.roonGold)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.sm) {
                Text(kind.title).font(.headline)
                Text(kind.sentence).font(.subheadline).foregroundStyle(.secondary)
                Button(LS("mixrail.auto.turnOn")) { pending = .turnOn(kind) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(working)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .cardStyle()
    }

    // MARK: - Reading the schedules

    /// The list does not carry the request, so the kinds are told apart by the fixed ids the server gives them.
    private func kind(of s: UnifiedServerClient.ScheduleDTO) -> Kind? {
        if s.frequency == "dayparts" || s.id == "dagdeelmix" { return .daypart }
        if s.id == "ontdekkingsmix" { return .discovery }
        if s.id == "dagmix" { return .smart }
        return nil
    }

    private func missing(_ kind: Kind) -> Bool { !schedules.contains { self.kind(of: $0) == kind } }

    private func name(of s: UnifiedServerClient.ScheduleDTO) -> String {
        // "Dagdeelmix · avond": the part of the day is already said by the hour.
        kind(of: s) == .daypart ? String(s.playlistTitle.split(separator: "·").first ?? "").trimmingCharacters(in: .whitespaces) : s.playlistTitle
    }

    private func when(_ s: UnifiedServerClient.ScheduleDTO) -> String {
        let time = String(format: "%02d:00", s.hour)
        let text: String
        switch s.frequency {
        case "dayparts": text = LS("mixrail.auto.whenDayparts")
        case "weekly": text = String(format: LS("mixrail.auto.whenWeekly"), weekdayName(s.weekday), time)
        default: text = String(format: LS("mixrail.auto.whenDaily"), time)
        }
        return s.enabled ? text : text + " · " + LS("mixrail.auto.off")
    }

    /// The server counts from Monday = 0; `weekdaySymbols` starts at Sunday.
    private func weekdayName(_ day: Int) -> String {
        var calendar = Calendar.current
        calendar.locale = LocalePreference.current.locale ?? .current
        let names = calendar.weekdaySymbols
        return names[((day % 7) + 7 + 1) % 7 % names.count]
    }

    private func confirmLabel(_ item: Pending) -> String {
        switch item {
        case .turnOn: LS("mixrail.auto.turnOn")
        case .refresh: LS("mixrail.auto.refreshNow")
        }
    }

    // MARK: - Doing

    private func load() async {
        if schedules.isEmpty { loading = true }
        failure = nil
        defer { loading = false }
        do {
            schedules = try await UnifiedServerClient.shared.fetchSchedules()
            hidden = false
        } catch {
            if mixRailServerLacks(error) { hidden = true } else { failure = error.localizedDescription }
        }
    }

    private func perform(_ item: Pending) async {
        guard !working else { return }
        working = true
        notice = LS("mixrail.auto.started")
        defer { working = false }
        do {
            switch item {
            case .refresh(let schedule):
                try await UnifiedServerClient.shared.runSchedule(id: schedule.id)
            case .turnOn(.smart):
                try await UnifiedServerClient.shared.createSmartAIMix()
            case .turnOn(.daypart):
                try await UnifiedServerClient.shared.createDagdeelmix()
            case .turnOn(.discovery):
                try await UnifiedServerClient.shared.createOntdekkingsmix()
            }
            Haptics.success()
            await load()
        } catch {
            Haptics.error()
            notice = error.localizedDescription
        }
    }
}
