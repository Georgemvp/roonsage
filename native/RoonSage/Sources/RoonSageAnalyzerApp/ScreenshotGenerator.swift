import AppKit
import RoonSageCore
import RoonSageLocalization
import SwiftUI

/// Offscreen Retina PNG renderer for documentation screenshots (`--screenshot-demo <dir>`).
/// Runs strictly on sanitized in-memory demo data without opening databases, reading Keychain,
/// touching `UserDefaults`, or binding network ports.
@MainActor
enum ScreenshotGenerator {
    static func renderAll(to outDir: URL) {
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        UserDefaults.standard.setVolatileDomain(["appLanguage": "en"], forName: UserDefaults.argumentDomain)

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: .darkAqua)

        fputs("Starting screenshot demo render...\n", stderr)
        let model = AnalyzerModel(demoShowcase: true)
        let client = RoonClient(demoMode: true)
        let updater = AnalyzerUpdater()

        let shots: [(name: String, section: AnalyzerRootView.Section, size: CGSize, view: AnyView)] = [
            ("overview.png", .overview, CGSize(width: 1080, height: 720), AnyView(DashboardView())),
            ("pipeline.png", .analysis, CGSize(width: 1080, height: 720), AnyView(LibraryAnalysisView())),
            ("network.png", .network, CGSize(width: 1080, height: 720), AnyView(DevicesNetworkView())),
            ("diagnostics.png", .diagnostics, CGSize(width: 1080, height: 720), AnyView(DiagnosticsView())),
            ("settings.png", .settings, CGSize(width: 1080, height: 790), AnyView(AnalyzerSettingsView())),
        ]

        func render(_ shot: (name: String, section: AnalyzerRootView.Section, size: CGSize, view: AnyView)) {
            fputs("Rendering \(shot.name)...\n", stderr)
            let framed = showcaseShell(selected: shot.section, model: model, size: shot.size, detail: shot.view)
                .environment(model)
                .environment(updater)
                .environment(client)
                .environment(\.locale, Locale(identifier: "en"))
                .environment(\.colorScheme, .dark)
                .environment(\.controlActiveState, .active)
            renderPNG(framed, size: shot.size, to: outDir.appendingPathComponent(shot.name))
        }
        shots.forEach(render)
        model.showDemoCLAP(.missing)
        render(("sound-model.png", .overview, CGSize(width: 1080, height: 720), AnyView(DashboardView())))

        for (step, name) in ["onboarding.png", "onboarding-roon.png", "onboarding-ai.png", "onboarding-ready.png"].enumerated() {
            fputs("Rendering \(name)...\n", stderr)
            let onboarding = OnboardingWizardView(startAt: step, savedAI: nil)
                .environment(model)
                .environment(client)
                .environment(\.locale, Locale(identifier: "en"))
                .environment(\.colorScheme, .dark)
                .environment(\.controlActiveState, .active)
                .background(Color(red: 0.145, green: 0.145, blue: 0.155))
            renderPNG(onboarding, size: CGSize(width: 560, height: 580), to: outDir.appendingPathComponent(name))
        }
        print("Rendered 10 screenshots to \(outDir.path)")
    }

    private static func showcaseShell(selected: AnalyzerRootView.Section, model: AnalyzerModel, size: CGSize, detail: AnyView) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("RoonSage")
                    .font(.headline)
                    .padding(.horizontal, 14)
                    .padding(.top, 18)
                    .padding(.bottom, 10)

                ForEach(AnalyzerRootView.Section.allCases) { item in
                    HStack(spacing: 8) {
                        Image(systemName: item.icon)
                            .frame(width: 18)
                            .foregroundStyle(item == selected ? Color.white : Color.secondary)
                        Text(item.title)
                            .font(.callout.weight(item == selected ? .semibold : .regular))
                            .foregroundStyle(item == selected ? Color.white : Color.primary)
                        Spacer()
                        let count = sidebarBadge(for: item, model: model)
                        if count > 0 {
                            Text("\(count)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(item == selected ? Color.white.opacity(0.25) : Color.secondary.opacity(0.25),
                                            in: Capsule())
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(item == selected ? Color.accentColor : Color.clear,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .padding(.horizontal, 8)
                }

                Spacer()

                HStack(spacing: 8) {
                    Circle().fill(Color.green).frame(width: 7, height: 7)
                    Text("Serving :5766")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("v\(AnalyzerUpdater.currentVersion)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.black.opacity(0.22))
            }
            .frame(width: 210)
            .background(Color(red: 0.115, green: 0.115, blue: 0.125))

            Divider()

            VStack(spacing: 0) {
                HStack {
                    Text(selected.title)
                        .font(.headline)
                    Spacer()
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(Color(red: 0.135, green: 0.135, blue: 0.145))

                Divider()

                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .background(Color(red: 0.145, green: 0.145, blue: 0.155))
        }
        .frame(width: size.width, height: size.height)
    }

    private static func sidebarBadge(for item: AnalyzerRootView.Section, model: AnalyzerModel) -> Int {
        switch item {
        case .network:     return model.demoPendingDevices.count
        case .analysis:    return model.stats.unreadableCount
        case .diagnostics: return model.diagnostics.activeAlerts.count
        default:           return 0
        }
    }

    private static func renderPNG<V: View>(_ view: V, size: CGSize, to url: URL) {
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.appearance = NSAppearance(named: .darkAqua)

        let window = NSWindow(
            contentRect: NSRect(origin: CGPoint(x: -10_000, y: -10_000), size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .windowBackgroundColor
        window.contentView = hosting
        window.displayIfNeeded()
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()

        for _ in 0..<2 {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }

        let scale: CGFloat = 2.0
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * scale),
            pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return
        }
        rep.size = size
        hosting.cacheDisplay(in: hosting.bounds, to: rep)

        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: url, options: .atomic)
        }
        window.orderOut(nil)
    }
}
