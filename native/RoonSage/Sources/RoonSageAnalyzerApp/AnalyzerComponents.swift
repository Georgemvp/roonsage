import AnalyzerCore
import AppKit
import CoreImage.CIFilterBuiltins
import RoonSageLocalization
import SwiftUI

/// Uniform translucent card container used across all Analyzer v2 screens.
@MainActor
struct AnalyzerCard<Content: View>: View {
    let title: String
    let icon: String
    var tint: Color = .accentColor
    var trailingBadge: String?
    var trailingColor: Color = .secondary
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label(title, systemImage: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                Spacer(minLength: 8)
                if let trailingBadge {
                    StatusPill(text: trailingBadge, color: trailingColor)
                }
            }
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

/// Compact semantic status pill.
struct StatusPill: View {
    let text: String
    var color: Color = .accentColor
    var showDot: Bool = true

    var body: some View {
        HStack(spacing: 5) {
            if showDot {
                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
            }
            Text(text)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.12), in: Capsule())
    }
}

/// Uniform row for each stage in the Analysis Pipeline view.
@MainActor
struct PipelineRow: View {
    let icon: String
    let title: String
    let subtitle: String
    let done: Int
    let total: Int
    var isActive: Bool = false
    var progressOverride: Double?
    var actionLabel: String?
    var actionDisabled: Bool = false
    var action: (() -> Void)?
    var toggleTitle: String?
    var toggleBinding: Binding<Bool>?

    private var fraction: Double {
        if let progressOverride { return max(0, min(1, progressOverride)) }
        guard total > 0 else { return 0 }
        return max(0, min(1, Double(done) / Double(total)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill((isActive ? Color.accentColor : (fraction >= 0.999 && total > 0 ? Color.green : Color.secondary)).opacity(0.12))
                        .frame(width: 32, height: 32)
                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isActive ? Color.accentColor : (fraction >= 0.999 && total > 0 ? Color.green : Color.secondary))
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.callout.weight(.semibold))
                        if isActive {
                            ProgressView()
                                .controlSize(.mini)
                        }
                    }
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 12)

                VStack(alignment: .trailing, spacing: 1) {
                    Text("\(AnalyzerFormatters.number(done)) / \(AnalyzerFormatters.number(total))")
                        .font(.caption.monospacedDigit().weight(.medium))
                    Text("\(Int((fraction * 100).rounded()))%")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if let actionLabel, let action {
                    let label = (!isActive && fraction >= 0.999 && total > 0 && actionLabel == LS("analyzer.action.run"))
                        ? LS("analyzer.action.recheck")
                        : actionLabel
                    Button(label, action: action)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(actionDisabled)
                }
            }

            ProgressView(value: fraction)
                .progressViewStyle(.linear)
                .tint(isActive ? .accentColor : (fraction >= 0.999 && total > 0 ? .green : .secondary))

            if let toggleTitle, let toggleBinding {
                Toggle(toggleTitle, isOn: toggleBinding)
                    .font(.caption)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }
}

/// Renders a crisp QR code image using CoreImage without third-party dependencies.
struct QRCodeView: View {
    let string: String
    var size: CGFloat = 156

    var body: some View {
        if let image = makeQRImage(from: string) {
            Image(nsImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .padding(10)
                .background(.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                )
        }
    }

    private func makeQRImage(from text: String) -> NSImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let transformed = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = context.createCGImage(transformed, from: transformed.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: transformed.extent.width, height: transformed.extent.height))
    }
}

/// Small copy-to-clipboard button with checkmark feedback.
struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.caption)
                .foregroundStyle(copied ? .green : .secondary)
        }
        .buttonStyle(.borderless)
        .help(copied ? LS("analyzer.copied") : LS("analyzer.copy"))
    }
}

enum AnalyzerFormatters {
    private static func activeLocale() -> Locale {
        LocalePreference.current.locale ?? .current
    }

    static func number(_ value: Int) -> String {
        let f = NumberFormatter()
        f.locale = activeLocale()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    static func bytes(_ bytes: Int64) -> String {
        let clamped = max(0, bytes)
        return clamped.formatted(.byteCount(style: .file).locale(activeLocale()))
    }

    static func localTime(_ isoString: String) -> String {
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]
        guard let date = isoFrac.date(from: isoString) ?? isoPlain.date(from: isoString) else {
            return isoString
        }
        let cal = Calendar.current
        let f = DateFormatter()
        f.locale = activeLocale()
        if cal.isDateInToday(date) {
            f.dateFormat = "HH:mm:ss"
        } else {
            f.dateFormat = "MMM d, HH:mm"
        }
        return f.string(from: date)
    }

    static func tracksPerHour(_ filesPerSecond: Double) -> String {
        let perHour = Int((filesPerSecond * 3600).rounded())
        return number(perHour)
    }

    /// Progress of a round. In a library that is already analysed only the number of files looked at moves.
    static func walk(_ p: AnalyzeProgress) -> String {
        guard p.total > 0 else { return String(format: LS("analyzer.progress.scanned"), p.scanned) }
        return String(format: LS("analyzer.progress.walk"), p.done + p.failed, p.total,
                      tracksPerHour(p.rate), eta(p.etaSeconds), p.failed)
    }

    static func eta(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "—" }
        let mins = Int((seconds / 60).rounded())
        if mins < 60 { return "\(max(1, mins)) min" }
        let h = mins / 60
        let m = mins % 60
        // Minutes say nothing about work that takes days.
        if h >= 48 { return String(format: LS("analyzer.eta.days"), Int((Double(mins) / 1440).rounded())) }
        if h >= 10 { return String(format: LS("analyzer.eta.hours"), Int((Double(mins) / 60).rounded())) }
        return "\(h)h \(m)m"
    }
}
