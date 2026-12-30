import AppKit
import Foundation
import RoonSageCore
import RoonSageLocalization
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

/// Manages the menu bar status item via AppKit instead of SwiftUI `MenuBarExtra(isInserted:)`,
/// which triggers an infinite main-menu update recursion on macOS 27.
@MainActor
final class AnalyzerMenuBarController: NSObject {
    static let shared = AnalyzerMenuBarController()

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var model: AnalyzerModel?
    private var updater: AnalyzerUpdater?
    private var client: RoonClient?
    var openMainWindow: (() -> Void)?

    func configure(model: AnalyzerModel, updater: AnalyzerUpdater, client: RoonClient) {
        self.model = model
        self.updater = updater
        self.client = client
        let visible = UserDefaults.standard.object(forKey: "analyzer.showMenuBarIcon") as? Bool ?? true
        setVisible(visible)
    }

    func setVisible(_ visible: Bool) {
        if visible {
            guard statusItem == nil else { return }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.button?.image = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "RoonSage Analyzer")
            item.button?.imagePosition = .imageOnly
            item.button?.target = self
            item.button?.action = #selector(togglePopover(_:))
            statusItem = item
        } else {
            popover?.performClose(nil)
            popover = nil
            if let item = statusItem {
                NSStatusBar.system.removeStatusItem(item)
                statusItem = nil
            }
        }
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem?.button else { return }
        if let popover, popover.isShown {
            popover.performClose(sender)
            return
        }
        guard let model, let updater, let client else { return }
        let pop = popover ?? {
            let p = NSPopover()
            p.behavior = .transient
            p.animates = true
            let content = AnalyzerMenuBarContent(onOpenMain: { [weak self] in
                self?.popover?.performClose(nil)
                self?.openMainWindow?()
            })
            .environment(model)
            .environment(updater)
            .environment(client)
            .appLanguage()
            p.contentViewController = NSHostingController(rootView: content)
            popover = p
            return p
        }()
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        pop.contentViewController?.view.window?.makeKey()
    }
}

private struct WindowOpenerRegistrar: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                AnalyzerMenuBarController.shared.openMainWindow = { openWindow(id: "main") }
            }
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
        Task { @MainActor in
            AnalyzerMenuBarController.shared.configure(model: model, updater: updater, client: client)
        }
        model.startAutomaticWork()
    }

    var body: some Scene {
        Window("RoonSage Analyzer", id: "main") {
            AnalyzerRootView(section: $section)
                .background(WindowOpenerRegistrar())
                .environment(model)
                .environment(updater)
                .environment(client)
                .appLanguage()
                .frame(minWidth: 820, minHeight: 580)
        }
        .defaultSize(width: 980, height: 680)
    }
}
