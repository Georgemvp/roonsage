import SwiftUI
import RoonSageCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// Logboek-scherm: toont de staart van het gedeelde logbestand en maakt het in
// één tik kopieerbaar of deelbaar, zodat je het integraal aan Claude kunt geven.
// Werkt identiek op macOS en iOS (RoonSageCore.Log doet het zware werk).
public struct LogConsoleView: View {
    @State private var text: String = ""
    @State private var snapshotURL: URL?
    @State private var copied = false

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(text.isEmpty ? LS("logConsole.emptyLog") : text)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .id("logbottom")
                }
                .onChange(of: text) { _, _ in
                    withAnimation { proxy.scrollTo("logbottom", anchor: .bottom) }
                }
            }
            Divider()
            HStack(spacing: 12) {
                Button {
                    copyAll()
                } label: {
                    Label(copied ? LS("logConsole.copied") : LS("logConsole.copyAll"), systemImage: "doc.on.doc")
                }

                if let snapshotURL {
                    ShareLink(item: snapshotURL) {
                        Label(LS("logConsole.shareSave"), systemImage: "square.and.arrow.up")
                    }
                }

                #if os(macOS)
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([Log.fileURL])
                } label: {
                    Label(LS("logConsole.showInFinder"), systemImage: "folder")
                }
                #endif

                Spacer()

                Button(role: .destructive) {
                    Log.clear()
                    refresh()
                } label: {
                    Label(LS("logConsole.clear"), systemImage: "trash")
                }
            }
            .padding(12)
        }
        .navigationTitle(LS("logConsole.title"))
        .toolbar {
            Button {
                refresh()
            } label: {
                Label(LS("logConsole.refresh"), systemImage: "arrow.clockwise")
            }
        }
        .onAppear(perform: refresh)
    }

    private func refresh() {
        Task {
            let (full, snap) = await Task.detached(priority: .userInitiated) {
                (Log.fullText(), Log.exportSnapshot())
            }.value
            text = full
            snapshotURL = snap
        }
    }

    private func copyAll() {
        Task {
            let full = await Task.detached(priority: .userInitiated) { Log.fullText() }.value
            #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(full, forType: .string)
            #else
            UIPasteboard.general.string = full
            #endif
            copied = true
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}
