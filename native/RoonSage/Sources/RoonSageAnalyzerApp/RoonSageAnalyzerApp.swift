import Foundation
import RoonSageCore
import RoonSageUI
import SwiftUI

@MainActor
@main
enum AnalyzerEntry {
    static func main() {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--screenshot-demo"), idx + 1 < args.count {
            let outDir = URL(fileURLWithPath: args[idx + 1], isDirectory: true)
            ScreenshotGenerator.renderAll(to: outDir)
            return
        }
        RoonSageAnalyzerApp.main()
    }
}

@MainActor
struct RoonSageAnalyzerApp: App {
    @State private var model: AnalyzerModel
    @State private var updater: AnalyzerUpdater
    @State private var client: RoonClient
    @State private var section: AnalyzerRootView.Section? = .overview

    init() {
        SingleInstance.enforce()
        SingleInstance.reconcileAutostart()
        installCoreStringsTranslator()

        // Disable all Qobuz background mirrors/producers in Analyzer v2.
        RoonClient.disableQobuzServerSync = true
        RoonClient.useServerIdentity()

        let client = RoonClient.shared
        let model = AnalyzerModel()
        let updater = AnalyzerUpdater()
        _client = State(initialValue: client)
        _model = State(initialValue: model)
        _updater = State(initialValue: updater)

        let d = UserDefaults.standard
        if !d.bool(forKey: "device_approval_migrated") {
            LibraryShareServer.enforceToken = true
            d.set(true, forKey: "device_approval_migrated")
        }

        // Start all headless server work from init() (Window scenes may never
        // activate when the host Mac's display is asleep).
        Task { await updater.checkDaily() }
        model.startAutomaticWork()
    }

    var body: some Scene {
        Window("RoonSage Analyzer", id: "main") {
            AnalyzerRootView(section: $section)
                .environment(model)
                .environment(updater)
                .environment(client)
                .appLanguage()
                .frame(minWidth: 820, minHeight: 580)
        }
        .defaultSize(width: 980, height: 680)

        MenuBarExtra("RoonSage Analyzer", systemImage: "waveform.path.ecg") {
            AnalyzerMenuBarContent()
                .environment(model)
                .environment(updater)
                .environment(client)
                .appLanguage()
        }
        .menuBarExtraStyle(.window)
    }
}
