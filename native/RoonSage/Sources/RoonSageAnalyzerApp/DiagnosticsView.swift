import AnalyzerCore
import AppKit
import RoonSageCore
import RoonSageLocalization
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct DiagnosticsView: View {
    @Environment(AnalyzerModel.self) private var model
    @State private var eventFilter: EventFilter = .all
    @State private var statusBanner: String?

    enum EventFilter: String, CaseIterable, Identifiable {
        case all, warnings, errors
        var id: String { rawValue }
    }

    private var snap: DiagnosticsSnapshot { model.diagnostics }

    private var overallColor: Color {
        switch snap.overallStatus {
        case "critical": return .red
        case "degraded": return .orange
        default:         return .green
        }
    }

    private var overallLabel: String {
        switch snap.overallStatus {
        case "critical": return LS("analyzer.diagnostics.statusCritical")
        case "degraded": return LS("analyzer.diagnostics.statusDegraded")
        default:         return LS("analyzer.diagnostics.statusHealthy")
        }
    }

    private var filteredEvents: [DiagnosticEvent] {
        switch eventFilter {
        case .all:      return snap.recentEvents
        case .warnings: return snap.recentEvents.filter { $0.severity >= .warning }
        case .errors:   return snap.recentEvents.filter { $0.severity >= .error }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header

                if let statusBanner {
                    Text(statusBanner)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                alertsSection
                metricsGrid
                slowestOpsSection
                errorClustersSection
                recentEventsSection
            }
            .padding(24)
        }
        .navigationTitle(LS("analyzer.nav.diagnostics"))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    model.refreshDiagnostics()
                } label: {
                    Label(LS("analyzer.action.refresh"), systemImage: "arrow.clockwise")
                }

                Button {
                    exportReport()
                } label: {
                    Label(LS("analyzer.diagnostics.export"), systemImage: "square.and.arrow.up")
                }

                Button {
                    let dir = AnalyzerDiagnostics.shared.directory
                    NSWorkspace.shared.activateFileViewerSelecting([dir])
                } label: {
                    Label(LS("analyzer.diagnostics.revealLogs"), systemImage: "folder")
                }

                Button(role: .destructive) {
                    model.resetDiagnosticsSession()
                    statusBanner = LS("analyzer.diagnostics.resetDone")
                } label: {
                    Label(LS("analyzer.diagnostics.reset"), systemImage: "arrow.counterclockwise")
                }
            }
        }
        .onAppear {
            model.refreshDiagnostics()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(overallColor.opacity(0.14))
                    .frame(width: 44, height: 44)
                Image(systemName: "stethoscope")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(overallColor)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(LS("analyzer.diagnostics.title"))
                        .font(.title2.bold())
                    StatusPill(text: overallLabel, color: overallColor)
                }
                Text(String(format: LS("analyzer.diagnostics.uptime"), AnalyzerFormatters.eta(snap.uptimeSeconds)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var alertsSection: some View {
        AnalyzerCard(
            title: LS("analyzer.diagnostics.alertsTitle"),
            icon: snap.activeAlerts.isEmpty ? "checkmark.seal.fill" : "exclamationmark.triangle.fill",
            tint: snap.activeAlerts.isEmpty ? .green : overallColor,
            trailingBadge: snap.activeAlerts.isEmpty ? nil : "\(snap.activeAlerts.count)",
            trailingColor: overallColor
        ) {
            if snap.activeAlerts.isEmpty {
                Label(LS("analyzer.diagnostics.noAlerts"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.callout)
            } else {
                ForEach(snap.activeAlerts) { alert in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            StatusPill(text: alert.severity.rawValue.uppercased(), color: severityColor(alert.severity))
                            Text(alert.title)
                                .font(.callout.weight(.semibold))
                            Spacer()
                            Text("×\(alert.count)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Text(alert.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Text(alert.suggestion)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(severityColor(alert.severity).opacity(0.08),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
    }

    private var metricsGrid: some View {
        let m = snap.metrics
        let cols = [GridItem(.adaptive(minimum: 140), spacing: 12)]
        return LazyVGrid(columns: cols, alignment: .leading, spacing: 12) {
            kpiTile(
                title: LS("analyzer.diagnostics.kpiMemory"),
                value: "\(AnalyzerFormatters.number(m.memoryMB)) MB",
                subtitle: String(format: LS("analyzer.diagnostics.kpiPeak"), AnalyzerFormatters.number(m.peakMemoryMB))
            )
            kpiTile(
                title: LS("analyzer.diagnostics.kpiWAL"),
                value: AnalyzerFormatters.bytes(m.walSizeBytes),
                subtitle: String(format: LS("analyzer.diagnostics.kpiDB"), AnalyzerFormatters.bytes(m.databaseSizeBytes))
            )
            kpiTile(
                title: LS("analyzer.diagnostics.kpiCache"),
                value: String(format: "%.0f%%", m.httpCacheHitRate),
                subtitle: String(format: LS("analyzer.diagnostics.kpiCacheDetail"),
                                 m.httpCacheEntries, AnalyzerFormatters.bytes(Int64(m.httpCacheBytes)))
            )
            kpiTile(
                title: LS("analyzer.diagnostics.kpiHitches"),
                value: AnalyzerFormatters.number(m.uiHitchCount),
                subtitle: String(format: LS("analyzer.diagnostics.kpiMaxHitch"), Int(m.maxUiHitchMs.rounded()))
            )
            kpiTile(
                title: LS("analyzer.diagnostics.kpiHTTP"),
                value: AnalyzerFormatters.number(m.totalHttpRequests),
                subtitle: String(format: LS("analyzer.diagnostics.kpiHTTPErrors"), m.httpErrorCount)
            )
        }
    }

    private func kpiTile(title: String, value: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.bold().monospacedDigit())
            Text(subtitle).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var slowestOpsSection: some View {
        AnalyzerCard(
            title: LS("analyzer.diagnostics.slowOpsTitle"),
            icon: "gauge.with.dots.needle.67percent",
            tint: .blue
        ) {
            if snap.slowestOperations.isEmpty {
                Text(LS("analyzer.diagnostics.noData"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    GridRow {
                        Text(LS("analyzer.diagnostics.colOp"))
                        Text(LS("analyzer.diagnostics.colCalls")).gridColumnAlignment(.trailing)
                        Text("p50").gridColumnAlignment(.trailing)
                        Text("p95").gridColumnAlignment(.trailing)
                        Text("Max").gridColumnAlignment(.trailing)
                        Text(LS("analyzer.diagnostics.colStatus")).gridColumnAlignment(.trailing)
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    Divider().gridCellUnsizedAxes(.horizontal)
                    ForEach(snap.slowestOperations.prefix(10)) { op in
                        GridRow {
                            Text(op.key)
                                .font(.callout.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(AnalyzerFormatters.number(op.count))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(String(format: "%.0f ms", op.p50Ms))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(String(format: "%.0f ms", op.p95Ms))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(String(format: "%.0f ms", op.maxMs))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(op.slowCount > 0 ? .orange : .secondary)
                            if op.slowCount > 0 {
                                StatusPill(text: "\(op.slowCount) slow", color: .orange)
                            } else {
                                Text("OK")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                }
            }
        }
    }

    private var errorClustersSection: some View {
        AnalyzerCard(
            title: LS("analyzer.diagnostics.errorsTitle"),
            icon: "ladybug.fill",
            tint: snap.errorClusters.isEmpty ? .secondary : .red
        ) {
            if snap.errorClusters.isEmpty {
                Text(LS("analyzer.diagnostics.noErrors"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(snap.errorClusters.prefix(10)) { cluster in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            StatusPill(text: cluster.category, color: cluster.recent5mCount >= 5 ? .red : .orange)
                            Text("×\(cluster.count)")
                                .font(.caption.bold().monospacedDigit())
                            if cluster.recent5mCount > 0 {
                                Text(String(format: LS("analyzer.diagnostics.recent5m"), cluster.recent5mCount))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.orange)
                            }
                            Spacer()
                            Text(AnalyzerFormatters.localTime(cluster.lastSeen))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .help(cluster.lastSeen)
                        }
                        Text(cluster.sampleMessage)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 3)
                }
            }
        }
    }

    private var recentEventsSection: some View {
        AnalyzerCard(
            title: LS("analyzer.diagnostics.eventsTitle"),
            icon: "list.bullet.rectangle",
            tint: .secondary
        ) {
            HStack {
                Picker("", selection: $eventFilter) {
                    Text(LS("analyzer.diagnostics.filterAll")).tag(EventFilter.all)
                    Text(LS("analyzer.diagnostics.filterWarnings")).tag(EventFilter.warnings)
                    Text(LS("analyzer.diagnostics.filterErrors")).tag(EventFilter.errors)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 320)
                Spacer()
            }

            if filteredEvents.isEmpty {
                Text(LS("analyzer.diagnostics.noEvents"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(filteredEvents.prefix(60)) { event in
                    HStack(alignment: .top, spacing: 8) {
                        Circle()
                            .fill(severityColor(event.severity))
                            .frame(width: 7, height: 7)
                            .padding(.top, 5)
                        Text(AnalyzerFormatters.localTime(event.timestamp))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .frame(width: 96, alignment: .leading)
                            .help(event.timestamp)
                        Text(event.category)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 68, alignment: .leading)
                        Text(event.message)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let ms = event.durationMs {
                            Text(String(format: "%.0f ms", ms))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 1)
                }
            }
        }
    }

    private func severityColor(_ severity: DiagnosticSeverity) -> Color {
        switch severity {
        case .info:     return .blue
        case .warning:  return .orange
        case .error:    return .red
        case .critical: return .purple
        }
    }

    private func exportReport() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "roonsage-analyzer-diagnostics.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.exportDiagnostics(to: url)
            statusBanner = String(format: LS("analyzer.diagnostics.exportDone"), url.lastPathComponent)
        } catch {
            statusBanner = error.localizedDescription
        }
    }
}
