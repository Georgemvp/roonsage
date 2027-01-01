import Network
import RoonSageCore
import SwiftUI
import UIKit
import WebKit
import WidgetKit

/// Hybrid WKWebView shell that hosts the unified RoonSage WebApp while exposing native
/// iOS capabilities (`window.webkit.messageHandlers.roonsage`): haptics, Bonjour discovery,
/// Keychain token storage, and App Group widget / Live Activity syncing.
///
/// Rules the shell keeps (the logic is in `WebShellPolicy`):
/// - only the saved server addresses load here; a link to any other site opens in Safari;
/// - the bridge answers only the main frame of those addresses;
/// - plain http is only accepted for private, Tailscale and `.local` hosts.
@MainActor
struct RoonSageWebShellView: View {
    @AppStorage("roonsage_web_server_url") private var serverURLString = ""
    @AppStorage("roonsage_web_fallback_url") private var fallbackURLString = ""
    @AppStorage("roonsage_ui_mode") private var uiMode = "native"
    @State private var showPicker = false
    @State private var loadError: String?
    @State private var reloadToken = 0

    /// The saved server, only when it is an address the shell accepts.
    private var serverURL: URL? {
        let url = WebShellPolicy.normalizeServer(serverURLString)
        return WebShellPolicy.isAcceptableServer(url) ? url : nil
    }

    private var fallbackURL: URL? {
        let url = WebShellPolicy.normalizeServer(fallbackURLString)
        return WebShellPolicy.isAcceptableServer(url) ? url : nil
    }

    /// A saved address that an older version accepted but this one does not (plain http to a public host).
    private var savedAddressRefused: Bool {
        !serverURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && serverURL == nil
    }

    var body: some View {
        Group {
            if let url = serverURL {
                ZStack(alignment: .topTrailing) {
                    RoonSageWebView(
                        initialURL: url,
                        fallbackURL: fallbackURL,
                        reloadToken: reloadToken,
                        onFailure: { loadError = $0 },
                        onLoaded: { loadError = nil },
                        onChangeServer: { showPicker = true }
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

                    if let message = loadError {
                        LoadErrorView(
                            message: message,
                            onRetry: {
                                loadError = nil
                                reloadToken += 1
                            },
                            onChangeServer: { showPicker = true },
                            onUseNative: { uiMode = "native" }
                        )
                    }
                }
            } else {
                ServerPickerSheet(
                    primaryURL: $serverURLString,
                    fallbackURL: $fallbackURLString,
                    showRefusedNote: savedAddressRefused,
                    onSwitchNative: { uiMode = "native" }
                )
            }
        }
        .sheet(isPresented: $showPicker, onDismiss: {
            // A pasted pairing link for the server that is already open: load it again with the ticket.
            if !PairHandoff.fragment.isEmpty { reloadToken += 1 }
        }) {
            ServerPickerSheet(
                primaryURL: $serverURLString,
                fallbackURL: $fallbackURLString,
                showRefusedNote: false,
                onSwitchNative: {
                    showPicker = false
                    uiMode = "native"
                }
            )
        }
    }
}

/// Shown over the page when the server cannot be reached: what happened, and a way out.
private struct LoadErrorView: View {
    let message: String
    let onRetry: () -> Void
    let onChangeServer: () -> Void
    let onUseNative: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("shell.error.title")
                .font(.title3.weight(.semibold))
            Text("shell.error.body")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(String(localized: "shell.retry"), action: onRetry)
                .buttonStyle(.borderedProminent)
            Button(String(localized: "shell.changeServer"), action: onChangeServer)
            Button(String(localized: "shell.useNative"), action: onUseNative)
                .font(.footnote)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0x13 / 255.0, green: 0x12 / 255.0, blue: 0x1a / 255.0))
        .preferredColorScheme(.dark)
    }
}

private struct ServerPickerSheet: View {
    @Binding var primaryURL: String
    @Binding var fallbackURL: String
    let showRefusedNote: Bool
    let onSwitchNative: () -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var browser = BonjourServerFinder()
    @State private var draftPrimary = ""
    @State private var draftFallback = ""
    @State private var refused = false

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
                    if refused || showRefusedNote {
                        Text("shell.error.plainHttp")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    Button(String(localized: "shell.connect"), action: connect)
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

    private func connect() {
        if let link = WebShellPolicy.pairLink(draftPrimary) {
            guard WebShellPolicy.isAcceptableServer(link.server) else {
                refused = true
                return
            }
            PairHandoff.fragment = link.ticket
            primaryURL = link.server.absoluteString
            fallbackURL = ""
            dismiss()
            return
        }
        let primary = WebShellPolicy.normalizeServer(draftPrimary)
        let trimmedFallback = draftFallback.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = WebShellPolicy.normalizeServer(trimmedFallback)
        let fallbackOK = trimmedFallback.isEmpty || WebShellPolicy.isAcceptableServer(fallback)
        guard WebShellPolicy.isAcceptableServer(primary), fallbackOK else {
            refused = true
            return
        }
        primaryURL = draftPrimary.trimmingCharacters(in: .whitespacesAndNewlines)
        fallbackURL = trimmedFallback
        dismiss()
    }
}

private struct DiscoveredServer: Identifiable, Equatable {
    let id: String
    let name: String
    let url: String
}

/// Finds RoonSage servers with Bonjour. A Bonjour result is only a service name, so each one
/// is opened once with a short TCP connection to learn its real address and port (the service
/// name is not the host name, and the port is whatever the server advertises).
@MainActor
private final class BonjourServerFinder: ObservableObject {
    @Published var servers: [DiscoveredServer] = []
    private var browser: NWBrowser?
    private var probes: [String: NWConnection] = [:]
    private var resolved: [String: DiscoveredServer] = [:]

    func start() {
        stop()
        let desc = NWBrowser.Descriptor.bonjour(type: "_roonsage._tcp", domain: nil)
        let nw = NWBrowser(for: desc, using: NWParameters.tcp)
        nw.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in self?.update(results) }
        }
        nw.start(queue: .main)
        browser = nw
    }

    func stop() {
        browser?.cancel()
        browser = nil
        for probe in probes.values { probe.cancel() }
        probes = [:]
        resolved = [:]
        servers = []
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        var names = Set<String>()
        for result in results {
            guard case let .service(name, _, _, _) = result.endpoint else { continue }
            names.insert(name)
            if resolved[name] == nil, probes[name] == nil {
                probe(name: name, endpoint: result.endpoint)
            }
        }
        for name in Array(resolved.keys) where !names.contains(name) { resolved[name] = nil }
        for (name, probe) in probes where !names.contains(name) {
            probe.cancel()
            probes[name] = nil
        }
        publish()
    }

    private func probe(name: String, endpoint: NWEndpoint) {
        let params = NWParameters.tcp
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        let connection = NWConnection(to: endpoint, using: params)
        probes[name] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                var found: (String, Int)?
                if case let .hostPort(host, port)? = connection.currentPath?.remoteEndpoint {
                    found = (Self.text(of: host), Int(port.rawValue))
                }
                connection.stateUpdateHandler = nil
                connection.cancel()
                Task { @MainActor [weak self] in self?.probeFinished(name: name, address: found) }
            case .failed, .cancelled:
                connection.stateUpdateHandler = nil
                Task { @MainActor [weak self] in self?.probeFinished(name: name, address: nil) }
            default:
                break
            }
        }
        connection.start(queue: .main)
        // A server that never answers must not keep the probe open.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let self, let open = self.probes[name] else { return }
            open.cancel()
        }
    }

    private func probeFinished(name: String, address: (String, Int)?) {
        probes[name] = nil
        if let address, let url = WebShellPolicy.bonjourOrigin(host: address.0, port: address.1) {
            resolved[name] = DiscoveredServer(id: name, name: name, url: url)
            publish()
        }
    }

    private func publish() {
        servers = resolved.values.sorted { $0.name < $1.name }
    }

    nonisolated private static func text(of host: NWEndpoint.Host) -> String {
        switch host {
        case .ipv4(let address): return address.debugDescription
        case .ipv6(let address): return address.debugDescription
        case .name(let name, _): return name
        @unknown default: return ""
        }
    }

    /// One look at what is on the network right now, for the web page's `discoverServers` call.
    func snapshotAfterLooking() async -> [[String: String]] {
        if browser == nil { start() }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        return servers.map { ["name": $0.name, "url": $0.url] }
    }
}

/// A pairing link pasted into the picker: the ticket goes to the page after `#`, once, on the next load.
@MainActor
private enum PairHandoff {
    static var fragment = ""

    /// The address to load: the server itself, or with the pending ticket.
    static func take(_ url: URL) -> URL {
        guard !fragment.isEmpty else { return url }
        defer { fragment = "" }
        return URL(string: url.absoluteString + "/#pair=" + fragment) ?? url
    }
}

private struct RoonSageWebView: UIViewRepresentable {
    let initialURL: URL
    let fallbackURL: URL?
    let reloadToken: Int
    let onFailure: (String) -> Void
    let onLoaded: () -> Void
    let onChangeServer: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let coordinator = context.coordinator
        coordinator.configure(primary: initialURL, fallback: fallbackURL)
        coordinator.update(onFailure: onFailure, onLoaded: onLoaded, onChangeServer: onChangeServer)

        let contentController = WKUserContentController()
        contentController.add(coordinator, name: "roonsage")
        if let fallbackURL {
            let script = WKUserScript(
                source: "window.ROONSAGE_FALLBACK_ORIGIN=\(WebShellPolicy.jsStringLiteral(fallbackURL.absoluteString));",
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
        webView.navigationDelegate = coordinator
        webView.scrollView.contentInsetAdjustmentBehavior = .automatic
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 0x13/255.0, green: 0x12/255.0, blue: 0x1a/255.0, alpha: 1)
        coordinator.webView = webView
        coordinator.lastLoadedURL = initialURL
        coordinator.lastReloadToken = reloadToken
        webView.load(URLRequest(url: PairHandoff.take(initialURL)))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.update(onFailure: onFailure, onLoaded: onLoaded, onChangeServer: onChangeServer)
        if coordinator.lastLoadedURL != initialURL {
            // A different server was chosen: start over with that one.
            coordinator.configure(primary: initialURL, fallback: fallbackURL)
            coordinator.lastLoadedURL = initialURL
            coordinator.lastReloadToken = reloadToken
            uiView.load(URLRequest(url: PairHandoff.take(initialURL)))
        } else if coordinator.lastReloadToken != reloadToken {
            coordinator.lastReloadToken = reloadToken
            coordinator.configure(primary: initialURL, fallback: fallbackURL)
            uiView.load(URLRequest(url: PairHandoff.take(initialURL)))
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        weak var webView: WKWebView?
        var lastLoadedURL: URL?
        var lastReloadToken = 0
        private var primary: URL?
        private var fallback: URL?
        private var triedFallback = false
        private var onFailure: (String) -> Void = { _ in }
        private var onLoaded: () -> Void = {}
        private var onChangeServer: () -> Void = {}
        private let finder = BonjourServerFinder()

        private var allowed: [URL] { [primary, fallback].compactMap { $0 } }

        func configure(primary: URL, fallback: URL?) {
            self.primary = primary
            self.fallback = fallback
            triedFallback = false
        }

        func update(
            onFailure: @escaping (String) -> Void,
            onLoaded: @escaping () -> Void,
            onChangeServer: @escaping () -> Void
        ) {
            self.onFailure = onFailure
            self.onLoaded = onLoaded
            self.onChangeServer = onChangeServer
        }

        // MARK: Navigation: only the server's own pages load here

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            let url = navigationAction.request.url
            if WebShellPolicy.isAllowed(url, allowed: allowed) || WebShellPolicy.isBlankPage(url) {
                decisionHandler(.allow)
                return
            }
            // Another site: Safari opens it, never this view with the bridge in it. A link with
            // target="_blank" has no target frame.
            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
            if isMainFrame, navigationAction.navigationType == .linkActivated, let url,
               let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                UIApplication.shared.open(url)
            }
            decisionHandler(.cancel)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            if navigationResponse.isForMainFrame,
               let http = navigationResponse.response as? HTTPURLResponse, http.statusCode >= 500 {
                onFailure("HTTP \(http.statusCode)")
            }
            decisionHandler(.allow)
        }

        /// iOS ends the page process in the background to free memory; the view then stays white until it is loaded again.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard let target = webView.url ?? primary else { return }
            webView.load(URLRequest(url: target))
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            onLoaded()
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            failed(webView, error: error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            failed(webView, error: error)
        }

        private func failed(_ webView: WKWebView, error: Error) {
            let ns = error as NSError
            // A navigation that was cancelled on purpose (a link sent to Safari) is not a failure.
            if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { return }
            // "Frame load interrupted": the server sent a file (a download) instead of a page. The server is fine.
            if ns.domain == "WebKitErrorDomain", ns.code == 102 { return }
            if !triedFallback, let fallback, webView.url == nil || WebShellPolicy.sameOrigin(webView.url, primary) {
                triedFallback = true
                webView.load(URLRequest(url: fallback))
                return
            }
            onFailure(ns.localizedDescription)
        }

        // MARK: Bridge: only the main frame of the server may call it

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            let origin = message.frameInfo.securityOrigin
            guard message.name == "roonsage",
                  message.frameInfo.isMainFrame,
                  WebShellPolicy.isAllowed(scheme: origin.protocol, host: origin.host, port: origin.port, allowed: allowed),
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
                let zoneName = (body["zoneName"] as? String) ?? ""
                let snap = SharedNowPlaying(
                    title: title,
                    artist: body["artist"] as? String,
                    zoneName: zoneName.isEmpty ? "Roon" : zoneName,
                    isPlaying: (body["isPlaying"] as? Bool) ?? false,
                    updatedAt: Date()
                )
                SharedNowPlaying.save(snap)
                WidgetCenter.shared.reloadTimelines(ofKind: "ZoneControl")

            case "clearNowPlaying":
                // Nothing plays in the zone any more: the widget must not keep the last song.
                SharedNowPlaying.save(nil)
                WidgetCenter.shared.reloadTimelines(ofKind: "ZoneControl")

            case "getPlatformInfo":
                if let reqId {
                    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
                    let info = ["platform": "ios", "shell": "RoonSageiOS", "version": version]
                    resolve(reqId: reqId, jsLiteral: WebShellPolicy.jsonLiteral([info]) + "[0]")
                }

            case "saveFile":
                let name = (body["name"] as? String) ?? ""
                let data = (body["data"] as? String) ?? ""
                let saved = presentSaveSheet(name: name, base64: data)
                if let reqId { resolve(reqId: reqId, jsLiteral: saved ? "true" : "false") }

            case "storeToken":
                // The page sends the token whenever it accepts or saves one, and "" when it drops it.
                let token = (body["token"] as? String) ?? ""
                if token.isEmpty {
                    _ = KeychainStore.delete(key: "roonsage_web_token")
                } else {
                    _ = KeychainStore.save(key: "roonsage_web_token", value: token)
                }

            case "getToken":
                let token = KeychainStore.load(key: "roonsage_web_token") ?? ""
                if let reqId { resolve(reqId: reqId, jsLiteral: WebShellPolicy.jsStringLiteral(token)) }

            case "discoverServers":
                guard let reqId else { return }
                Task { [weak self] in
                    guard let self else { return }
                    let rows = await self.finder.snapshotAfterLooking()
                    self.finder.stop()
                    self.resolve(reqId: reqId, jsLiteral: WebShellPolicy.jsonLiteral(rows))
                }

            case "openExternal":
                if let text = body["url"] as? String, let url = URL(string: text),
                   let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host != nil {
                    UIApplication.shared.open(url)
                }

            case "changeServer":
                onChangeServer()

            default:
                break
            }
        }

        /// A file the page wants saved (CSV, calendar file, picture, bug report): the share sheet offers Files, AirDrop, Mail.
        private func presentSaveSheet(name: String, base64: String) -> Bool {
            guard base64.count <= 12 * 1024 * 1024, let bytes = Data(base64Encoded: base64), !bytes.isEmpty,
                  bytes.count <= 8 * 1024 * 1024, let webView else { return false }
            let safe = name.split(whereSeparator: { "/\\:*?\"<>|".contains($0) || $0.isNewline }).last.map(String.init) ?? ""
            let fileName = String(safe.drop(while: { $0 == "." }).prefix(100))
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let file = dir.appendingPathComponent(fileName.isEmpty ? "roonsage-file" : fileName)
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try bytes.write(to: file)
            } catch { return false }
            guard let scene = webView.window?.windowScene,
                  let top = scene.windows.first(where: \.isKeyWindow)?.rootViewController else { return false }
            var presenter = top
            while let next = presenter.presentedViewController { presenter = next }
            let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = webView
            sheet.popoverPresentationController?.sourceRect = CGRect(x: webView.bounds.midX, y: webView.bounds.midY, width: 1, height: 1)
            sheet.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: dir) }
            presenter.present(sheet, animated: true)
            return true
        }

        private func resolve(reqId: String, jsLiteral: String) {
            let id = WebShellPolicy.jsStringLiteral(reqId)
            webView?.evaluateJavaScript("window.__roonsageNativeResolve?.(\(id), \(jsLiteral));")
        }
    }
}
