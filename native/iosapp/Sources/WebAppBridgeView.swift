import Network
import RoonSageCore
import SwiftUI
import UIKit
import WebKit
import WidgetKit

/// Hybrid WKWebView shell that hosts the unified RoonSage WebApp while exposing native
/// iOS capabilities (`window.webkit.messageHandlers.roonsage`): haptics, Bonjour discovery,
/// Keychain token storage, and App Group widget / Live Activity syncing.
@MainActor
struct RoonSageWebShellView: View {
    @AppStorage("roonsage_web_server_url") private var serverURLString = ""
    @AppStorage("roonsage_web_fallback_url") private var fallbackURLString = ""
    @AppStorage("roonsage_ui_mode") private var uiMode = "native"
    @State private var showPicker = false

    var body: some View {
        Group {
            if let url = normalizedURL(serverURLString) {
                ZStack(alignment: .topTrailing) {
                    RoonSageWebView(
                        initialURL: url,
                        fallbackOrigin: normalizedURL(fallbackURLString)?.absoluteString ?? ""
                    )
                    .ignoresSafeArea(edges: .bottom)

                    Button {
                        showPicker = true
                    } label: {
                        Image(systemName: "server.rack")
                            .font(.caption.weight(.semibold))
                            .padding(8)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .padding(.top, 6)
                    .padding(.trailing, 10)
                    .accessibilityLabel(Text("shell.switchServer"))
                }
            } else {
                ServerPickerSheet(
                    primaryURL: $serverURLString,
                    fallbackURL: $fallbackURLString,
                    onSwitchNative: { uiMode = "native" }
                )
            }
        }
        .sheet(isPresented: $showPicker) {
            ServerPickerSheet(
                primaryURL: $serverURLString,
                fallbackURL: $fallbackURLString,
                onSwitchNative: {
                    showPicker = false
                    uiMode = "native"
                }
            )
        }
    }

    private func normalizedURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withScheme = (trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")) ? trimmed : "http://\(trimmed)"
        guard let url = URL(string: withScheme), let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}

private struct ServerPickerSheet: View {
    @Binding var primaryURL: String
    @Binding var fallbackURL: String
    let onSwitchNative: () -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var browser = BonjourServerFinder()
    @State private var draftPrimary = ""
    @State private var draftFallback = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("shell.subtitle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Section {
                    if browser.servers.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("shell.scanning")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ForEach(browser.servers) { srv in
                            Button {
                                primaryURL = srv.url
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(srv.name).font(.body.weight(.medium))
                                    Text(srv.url).font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                Section {
                    TextField(String(localized: "shell.urlPlaceholder"), text: $draftPrimary)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField(String(localized: "shell.fallbackPlaceholder"), text: $draftFallback)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button(String(localized: "shell.connect")) {
                        primaryURL = draftPrimary.trimmingCharacters(in: .whitespacesAndNewlines)
                        fallbackURL = draftFallback.trimmingCharacters(in: .whitespacesAndNewlines)
                        dismiss()
                    }
                    .disabled(draftPrimary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Section {
                    Button(String(localized: "shell.useNative"), action: onSwitchNative)
                }
            }
            .navigationTitle(Text("shell.title"))
            .onAppear {
                draftPrimary = primaryURL
                draftFallback = fallbackURL
                browser.start()
            }
            .onDisappear { browser.stop() }
        }
    }
}

private struct DiscoveredServer: Identifiable, Equatable {
    let id: String
    let name: String
    let url: String
}

@MainActor
private final class BonjourServerFinder: ObservableObject {
    @Published var servers: [DiscoveredServer] = []
    private var browser: NWBrowser?

    func start() {
        stop()
        let desc = NWBrowser.Descriptor.bonjour(type: "_roonsage._tcp", domain: nil)
        let params = NWParameters.tcp
        let nw = NWBrowser(for: desc, using: params)
        nw.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                var found: [DiscoveredServer] = []
                for result in results {
                    if case let .service(name, _, _, _) = result.endpoint {
                        let host = name.replacingOccurrences(of: " ", with: "-")
                        let entry = DiscoveredServer(id: name, name: name, url: "http://\(host).local:5767")
                        if !found.contains(entry) { found.append(entry) }
                    }
                }
                self.servers = found
            }
        }
        nw.start(queue: .main)
        browser = nw
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }
}

private struct RoonSageWebView: UIViewRepresentable {
    let initialURL: URL
    let fallbackOrigin: String

    func makeCoordinator() -> Coordinator { Coordinator(fallbackOrigin: fallbackOrigin) }

    func makeUIView(context: Context) -> WKWebView {
        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "roonsage")
        if !fallbackOrigin.isEmpty {
            let escaped = fallbackOrigin.replacingOccurrences(of: "'", with: "\\'")
            let script = WKUserScript(
                source: "window.ROONSAGE_FALLBACK_ORIGIN='\(escaped)';",
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
            contentController.addUserScript(script)
        }
        let cfg = WKWebViewConfiguration()
        cfg.userContentController = contentController
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let webView = WKWebView(frame: .zero, configuration: cfg)
        webView.scrollView.contentInsetAdjustmentBehavior = .automatic
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 0x13/255.0, green: 0x12/255.0, blue: 0x1a/255.0, alpha: 1)
        context.coordinator.webView = webView
        webView.load(URLRequest(url: initialURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.lastLoadedURL != initialURL {
            context.coordinator.lastLoadedURL = initialURL
            uiView.load(URLRequest(url: initialURL))
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler {
        weak var webView: WKWebView?
        var lastLoadedURL: URL?
        let fallbackOrigin: String

        init(fallbackOrigin: String) {
            self.fallbackOrigin = fallbackOrigin
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "roonsage",
                  let body = message.body as? [String: Any],
                  let action = body["action"] as? String else { return }
            let reqId = body["reqId"] as? String

            switch action {
            case "haptic":
                let style = (body["style"] as? String) ?? "light"
                let feedback: UIImpactFeedbackGenerator.FeedbackStyle = (style == "heavy") ? .heavy : (style == "medium" ? .medium : .light)
                UIImpactFeedbackGenerator(style: feedback).impactOccurred()

            case "syncNowPlaying":
                let title = (body["title"] as? String) ?? ""
                guard !title.isEmpty else { return }
                let snap = SharedNowPlaying(
                    title: title,
                    artist: body["artist"] as? String,
                    zoneName: (body["zoneName"] as? String) ?? "Roon",
                    isPlaying: (body["isPlaying"] as? Bool) ?? false,
                    updatedAt: Date()
                )
                SharedNowPlaying.save(snap)
                WidgetCenter.shared.reloadTimelines(ofKind: "ZoneControl")

            case "storeToken":
                if let tok = body["token"] as? String {
                    KeychainStore.save(key: "roonsage_web_token", value: tok)
                }

            case "getToken":
                let tok = KeychainStore.load(key: "roonsage_web_token") ?? ""
                if let reqId { resolve(reqId: reqId, jsonLiteral: "\"\(tok)\"") }

            case "discoverServers":
                if let reqId { resolve(reqId: reqId, jsonLiteral: "[]") }

            default:
                break
            }
        }

        private func resolve(reqId: String, jsonLiteral: String) {
            let safeID = reqId.replacingOccurrences(of: "'", with: "")
            webView?.evaluateJavaScript("window.__roonsageNativeResolve?.('\(safeID)', \(jsonLiteral));")
        }
    }
}
