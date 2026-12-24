import AppKit
import RoonSageCore
import RoonSageUI
import SwiftUI

@MainActor
struct AnalyzerMenuBarContent: View {
    @Environment(AnalyzerModel.self) private var model
    @Environment(AnalyzerUpdater.self) private var updater
    @Environment(RoonClient.self) private var client
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            Divider()

            VStack(alignment: .leading, spacing: 12) {
                servicesRow
                pipelineSummary

                if !model.diagnostics.activeAlerts.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "stethoscope")
                            .font(.caption)
                            .foregroundStyle(model.diagnostics.overallStatus == "critical" ? .red : .orange)
                        Text(String(format: LS("analyzer.diagnostics.bannerTitle"), model.diagnostics.activeAlerts.count))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else if model.stats.unreadableCount > 0 || model.totalIssueCount > 0 {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text(String(format: LS("analyzer.banner.issuesTitle"), model.stats.unreadableCount, model.totalIssueCount))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .padding(14)

            Divider()
            footerActions
        }
        .frame(width: 330)
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 28, height: 28)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 1) {
                Text("RoonSage Analyzer")
                    .font(.callout.weight(.semibold))
                Text("v\(AnalyzerUpdater.currentVersion) · \(model.memoryUsageMB) MB RAM")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            StatusPill(text: badgeText, color: badgeColor)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var badgeText: String {
        if model.volumeMissing { return LS("analyzer.state.volumeMissing") }
        if model.isPausedAll { return LS("analyzer.state.paused") }
        if model.isAnyWorkerActive { return LS("analyzer.state.working") }
        if model.isServing { return LS("analyzer.state.active") }
        return LS("analyzer.state.idle")
    }

    private var badgeColor: Color {
        if model.volumeMissing { return .red }
        if model.isPausedAll { return .orange }
        if model.isAnyWorkerActive { return .blue }
        if model.isServing { return .green }
        return .secondary
    }

    private var servicesRow: some View {
        HStack(spacing: 8) {
            miniService(title: "API", value: model.isServing ? ":\(model.port)" : "Off",
                        color: model.isServing ? .green : .secondary)
            miniService(title: "CLAP", value: model.clapReady ? "OK" : "—",
                        color: model.clapReady ? .green : .orange)
            miniService(title: "Roon", value: client.connectionState.isConnected ? "OK" : "—",
                        color: client.connectionState.isConnected ? .green : .secondary)
        }
    }

    private func miniService(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(title).font(.caption2.weight(.semibold))
            }
            Text(value).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var pipelineSummary: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(String(format: LS("analyzer.card.tracksAnalyzed"), model.stats.total))
                    .font(.caption.weight(.medium).monospacedDigit())
                Spacer()
                Button {
                    if model.isAnyWorkerActive && !model.isPausedAll {
                        model.pauseAll()
                    } else {
                        model.resumeAll()
                    }
                } label: {
                    Image(systemName: (model.isAnyWorkerActive && !model.isPausedAll) ? "pause.circle.fill" : "play.circle.fill")
                        .font(.title3)
                        .foregroundStyle((model.isAnyWorkerActive && !model.isPausedAll) ? Color.orange : Color.accentColor)
                }
                .buttonStyle(.plain)
                .disabled(model.musicPath.isEmpty)
                .help((model.isAnyWorkerActive && !model.isPausedAll) ? LS("analyzer.action.pauseAll") : LS("analyzer.action.resumePipeline"))
            }

            if model.isAnalyzing, let p = model.analyze, p.total > 0 {
                ProgressView(value: Double(p.done + p.failed), total: Double(p.total))
                Text(String(format: LS("analyzer.progress.walk"),
                            p.done + p.failed, p.total, AnalyzerFormatters.tracksPerHour(p.rate),
                            AnalyzerFormatters.eta(p.etaSeconds), p.failed))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                Text(String(format: LS("analyzer.card.taggedAndLoudness"), model.stats.clapTagged, model.stats.loudness))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var footerActions: some View {
        HStack {
            Button(LS("analyzer.menubar.open")) {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Spacer()

            Button(LS("analyzer.update.checkShort")) {
                Task { updater.available = await updater.check() }
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.secondary)

            Button(LS("analyzer.menubar.quit")) {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
