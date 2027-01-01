import SwiftUI
import RoonSageCore
#if os(iOS)
import UIKit
#endif

/// Shown when the app is not connected.
///
/// On iPhone and iPad (server mode) this is `ServerConnectFlow`: look for the server, ask the person to approve this
/// device on it, and move on by itself. On the Mac app in direct mode it is the older Roon Core connect screen.
@MainActor
public struct ConnectView: View {
    public init() {}
    @Environment(RoonClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isPresented) private var isPresented

    public var body: some View {
        if client.controlMode == .server {
            ServerConnectFlow(followSaved: true,
                              onDone: { dismiss() },
                              onCancel: isPresented ? { dismiss() } : nil)
        } else {
            DirectConnectView()
        }
    }
}

// MARK: - Model

/// What the connect flow is doing, and the one loop that talks to the server the person chose.
@MainActor
@Observable
final class ServerConnectModel {
    enum Problem: Equatable {
        case unreachable, notRoonSage, full, rateLimited, badInput, badCode, needAddress
    }

    enum Phase: Equatable {
        case searching
        case found([FoundServer])
        case noneFound(localNetworkDenied: Bool)
        case checking
        case waiting(code: String?)
        case connected
        case failed(Problem)
    }

    var phase: Phase = .searching
    /// The server the person picked or typed. Keys and codes only ever go here.
    private(set) var host: String?
    var showManual = false
    let deviceName = LibraryShareServer.thisDeviceName

    private var client: RoonClient?
    private var onDone: (() -> Void)?
    private var searchTask: Task<Void, Never>?
    private var followTask: Task<Void, Never>?

    func begin(client: RoonClient, followSaved: Bool, onDone: @escaping () -> Void) {
        self.client = client
        self.onDone = onDone
        if phase == .connected { return }
        if let host { follow(host) }
        else if followSaved, let saved = client.savedHost { follow(saved) }
        else { search() }
    }

    func stop() {
        searchTask?.cancel()
        followTask?.cancel()
    }

    func retry() {
        if let host { follow(host) } else { search() }
    }

    func search() {
        stop()
        host = nil
        phase = .searching
        searchTask = Task { [weak self] in
            let result = await ServerFinder.search()
            guard let self, !Task.isCancelled else { return }
            if result.servers.isEmpty {
                phase = .noneFound(localNetworkDenied: result.localNetworkDenied)
                showManual = !result.localNetworkDenied
            } else {
                phase = .found(result.servers)
            }
        }
    }

    /// Asks the server at `host` about this device until it says yes. Waiting for a person is normal and shown as
    /// such; an unreachable server keeps being retried quietly, so the page recovers once the Wi-Fi is back.
    func follow(_ host: String) {
        stop()
        self.host = host
        showManual = false
        phase = .checking
        let base = "http://\(host):\(LibraryShareServer.defaultPort)"
        followTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let access = await ServerPairing.checkAccess(baseURL: base, token: LibraryShareServer.ensureDeviceToken(),
                                                             deviceName: deviceName)
                if Task.isCancelled { return }
                var pause = 2.0
                switch access {
                case .approved:
                    await client?.connect(host: host, port: LibraryShareServer.defaultPort)
                    if Task.isCancelled { return }
                    phase = .connected
                    Haptics.success()
                    try? await Task.sleep(for: .seconds(1.2))
                    if Task.isCancelled { return }
                    client?.completeOnboarding()
                    onDone?()
                    return
                case .waiting(let code): phase = .waiting(code: code)
                case .unreachable: phase = .failed(.unreachable); pause = 5
                case .rateLimited: phase = .failed(.rateLimited); pause = 15
                case .notRoonSage: phase = .failed(.notRoonSage); return
                case .full: phase = .failed(.full); return
                }
                try? await Task.sleep(for: .seconds(pause))
            }
        }
    }

    /// One field for everything a person can paste: an address, a pairing link, or just the code.
    func submit(_ text: String) {
        let pairing = ServerPairing.parsePairing(text)
        if let pairing, pairing.address != nil || host != nil {
            redeem(pairing)
        } else if let address = ServerPairing.parseAddress(text) {
            follow(address.host)
        } else {
            phase = .failed(pairing != nil ? .needAddress : .badInput)
        }
    }

    private func redeem(_ pairing: ServerPairing.Pairing) {
        guard let target = pairing.address?.host ?? host else { return }
        let port = pairing.address?.port ?? LibraryShareServer.defaultPort
        stop()
        host = target
        showManual = false
        phase = .checking
        followTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await ServerPairing.redeem(ticket: pairing.ticket, at: "http://\(target):\(port)", deviceName: deviceName)
                if Task.isCancelled { return }
                follow(target)
            } catch let error as ServerPairing.PairingError {
                if Task.isCancelled { return }
                switch error {
                case .invalidTicket: phase = .failed(.badCode)
                case .rateLimited: phase = .failed(.rateLimited)
                case .unreachable: phase = .failed(.unreachable)
                case .server: phase = .failed(.notRoonSage)
                }
            } catch {
                phase = .failed(.unreachable)
            }
        }
    }
}

// MARK: - Flow view

/// The server half of first start, also used on its own as the reconnect screen.
@MainActor
struct ServerConnectFlow: View {
    /// A returning device goes straight to the server it used before.
    let followSaved: Bool
    let onDone: () -> Void
    /// Leaves the flow without connecting. nil hides the button.
    var onCancel: (() -> Void)?

    @Environment(RoonClient.self) private var client
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = ServerConnectModel()
    @State private var manualText = ""
    @State private var pairingText = ""
    @ScaledMetric private var iconSize: CGFloat = 64

    var body: some View {
        ScrollView {
            VStack(spacing: Spacing.xl) {
                header
                content
                if model.showManual && model.phase != .connected { manualEntry }
                footer
            }
            .padding(Spacing.xl)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .animation(reduceMotion ? nil : Motion.standard, value: model.phase)
        .animation(reduceMotion ? nil : Motion.standard, value: model.showManual)
        .task { model.begin(client: client, followSaved: followSaved, onDone: onDone) }
        .onDisappear { model.stop() }
        .onChange(of: model.phase) { _, phase in
            switch phase {
            case .waiting, .connected, .failed, .noneFound:
                AccessibilityNotification.Announcement(summary(for: phase).title).post()
            default: break
            }
        }
    }

    // MARK: Header

    private struct Summary {
        let icon: String
        let tint: Color
        let title: String
        let text: String?
        var busy = false
    }

    private func summary(for phase: ServerConnectModel.Phase) -> Summary {
        let host = model.host ?? ""
        switch phase {
        case .searching:
            return Summary(icon: "antenna.radiowaves.left.and.right", tint: .roonGold,
                           title: LS("connect.searching.title"), text: LS("connect.searching.text"), busy: true)
        case .found:
            return Summary(icon: "server.rack", tint: .roonGold,
                           title: LS("connect.found.title"), text: LS("connect.found.text"))
        case .noneFound(let denied):
            return denied
                ? Summary(icon: "network.slash", tint: .roonWarning,
                          title: LS("connect.localNetwork.title"), text: LS("connect.localNetwork.text"))
                : Summary(icon: "questionmark.circle", tint: .roonWarning,
                          title: LS("connect.noneFound.title"), text: LS("connect.noneFound.text"))
        case .checking:
            return Summary(icon: "arrow.triangle.2.circlepath", tint: .roonGold,
                           title: String(format: LS("connect.checking.title"), host), text: nil, busy: true)
        case .waiting:
            return Summary(icon: "hourglass", tint: .roonGold, title: LS("connect.waiting.title"),
                           text: String(format: LS("connect.waiting.text"), model.deviceName), busy: true)
        case .connected:
            return Summary(icon: "checkmark.circle.fill", tint: .roonSuccess,
                           title: LS("connect.connected.title"),
                           text: String(format: LS("connect.connected.text"), host))
        case .failed(let problem):
            switch problem {
            case .unreachable:
                return Summary(icon: "wifi.exclamationmark", tint: .roonDanger,
                               title: String(format: LS("connect.error.unreachable.title"), host),
                               text: LS("connect.error.unreachable.text"))
            case .notRoonSage:
                return Summary(icon: "exclamationmark.triangle.fill", tint: .roonDanger,
                               title: LS("connect.error.notRoonSage.title"), text: LS("connect.error.notRoonSage.text"))
            case .full:
                return Summary(icon: "person.2.slash", tint: .roonDanger,
                               title: LS("connect.error.full.title"), text: LS("connect.error.full.text"))
            case .rateLimited:
                return Summary(icon: "clock.badge.exclamationmark", tint: .roonDanger,
                               title: LS("connect.error.rateLimited.title"), text: LS("connect.error.rateLimited.text"))
            case .badInput:
                return Summary(icon: "character.cursor.ibeam", tint: .roonDanger,
                               title: LS("connect.error.badInput.title"), text: LS("connect.error.badInput.text"))
            case .badCode:
                return Summary(icon: "key.slash", tint: .roonDanger,
                               title: LS("connect.error.badCode.title"), text: LS("connect.error.badCode.text"))
            case .needAddress:
                return Summary(icon: "questionmark.circle", tint: .roonDanger,
                               title: LS("connect.error.needAddress.title"), text: LS("connect.error.needAddress.text"))
            }
        }
    }

    private var header: some View {
        let s = summary(for: model.phase)
        return VStack(spacing: Spacing.md) {
            Image(systemName: s.icon)
                .font(.system(size: iconSize))
                .foregroundStyle(s.tint)
                .symbolRenderingMode(.hierarchical)
                .symbolEffect(.pulse, isActive: s.busy && !reduceMotion)
                .accessibilityHidden(true)
            Text(s.title)
                .font(.title.bold())
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            if let text = s.text {
                Text(text)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, Spacing.xl)
    }

    // MARK: Content per phase

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .searching, .checking:
            ProgressView().controlSize(.large)

        case .found(let servers):
            VStack(spacing: Spacing.md) {
                ForEach(servers) { server in
                    Button {
                        Haptics.tap()
                        model.follow(server.host)
                    } label: {
                        HStack(spacing: Spacing.md) {
                            Image(systemName: "server.rack")
                                .font(.title2)
                                .foregroundStyle(Color.roonGold)
                                .frame(width: 36)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(server.name).font(.headline)
                                Text(server.host).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .padding(Spacing.lg)
                        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: Radius.lg))
                        .contentShape(RoundedRectangle(cornerRadius: Radius.lg))
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(LS("connect.serverRow.hint"))
                }
                secondaryButton(LS("connect.searchAgain"), icon: "arrow.clockwise") { model.search() }
                if !model.showManual { manualToggle }
            }

        case .noneFound(let denied):
            VStack(spacing: Spacing.md) {
                if denied { settingsButton(prominent: true) }
                secondaryButton(LS("connect.searchAgain"), icon: "arrow.clockwise") { model.search() }
                if !denied && !model.showManual { manualToggle }
            }

        case .waiting(let code):
            VStack(spacing: Spacing.lg) {
                Card {
                    VStack(alignment: .leading, spacing: Spacing.sm) {
                        Label(LS("connect.waiting.whereMac"), systemImage: "desktopcomputer")
                        Label(LS("connect.waiting.whereWeb"), systemImage: "globe")
                        if let code, !code.isEmpty {
                            Divider()
                            Text(LS("connect.waiting.codeLabel")).font(.caption).foregroundStyle(.secondary)
                            Text(code)
                                .font(.system(.title2, design: .monospaced).weight(.bold))
                                .tracking(4)
                                .textSelection(.enabled)
                        }
                    }
                    .font(.callout)
                }
                Text(LS("connect.waiting.auto"))
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                DisclosureGroup(LS("connect.havePairing")) {
                    HStack(spacing: Spacing.sm) {
                        TextField(LS("connect.pairingPlaceholder"), text: $pairingText)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .onSubmit { submitPairing() }
                        Button(LS("connect.pairingUse")) { submitPairing() }
                            .buttonStyle(.borderedProminent)
                            .disabled(pairingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(.top, Spacing.sm)
                }
                .font(.callout)
            }

        case .connected:
            Button {
                Haptics.tap()
                model.stop()
                client.completeOnboarding()
                onDone()
            } label: {
                Text(LS("connect.continue")).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

        case .failed(let problem):
            VStack(spacing: Spacing.md) {
                if problem == .unreachable {
                    Text(LS("connect.autoRetry")).font(.footnote).foregroundStyle(.secondary)
                    settingsButton(prominent: false)
                }
                Button {
                    Haptics.tap()
                    model.retry()
                } label: {
                    Label(LS("state.retry"), systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                secondaryButton(LS("connect.chooseOther"), icon: "magnifyingglass") { model.search() }
                if !model.showManual { manualToggle }
            }
        }
    }

    private func secondaryButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    private var manualToggle: some View {
        Button(LS("connect.enterMyself")) {
            withAnimation(reduceMotion ? nil : Motion.standard) { model.showManual = true }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.roonGold)
        .font(.callout.weight(.medium))
        .tappable44()
    }

    /// Only on iPhone and iPad: that is where the Local Network permission lives.
    @ViewBuilder
    private func settingsButton(prominent: Bool) -> some View {
        #if os(iOS)
        let button = Button {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        } label: {
            Label(LS("connect.openSettings"), systemImage: "gearshape").frame(maxWidth: .infinity)
        }
        .controlSize(.large)
        if prominent { button.buttonStyle(.borderedProminent) } else { button.buttonStyle(.bordered) }
        #endif
    }

    // MARK: Manual entry

    private var manualEntry: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            TextField(LS("connect.manual.placeholder"), text: $manualText)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
                .onSubmit { submitManual() }
            Text(LS("connect.manual.help")).font(.caption).foregroundStyle(.secondary)
            Button {
                submitManual()
            } label: {
                Text(LS("connect.connect")).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(manualText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func submitManual() {
        let text = manualText
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        model.submit(text)
    }

    private func submitPairing() {
        let text = pairingText
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        pairingText = ""
        model.submit(text)
    }

    // MARK: Footer

    @ViewBuilder
    private var footer: some View {
        VStack(spacing: Spacing.sm) {
            // The way in when there is no network at all. Only offered when a synced library exists.
            if client.hasLocalLibrary, model.phase != .connected {
                Button {
                    Haptics.tap()
                    client.enterOfflineMode()
                } label: {
                    Label(LS("offline.useOffline"), systemImage: "arrow.down.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            if let onCancel, model.phase != .connected {
                Button(LS(isWaiting ? "connect.waiting.later" : "connect.cancel")) {
                    model.stop()
                    onCancel()
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .font(.callout)
                .tappable44()
            }
        }
    }

    private var isWaiting: Bool {
        if case .waiting = model.phase { return true }
        return false
    }
}

// MARK: - Roon Core (Mac, direct mode)

/// The older screen for the Mac app talking to a Roon Core directly: last host first, then discovery or a typed IP.
@MainActor
private struct DirectConnectView: View {
    @Environment(RoonClient.self) private var client
    @State private var host       = ""
    @State private var port       = "9330"
    @State private var showManual = false
    /// Keep retrying the saved host until connected (every ~10 s), so a first attempt that fails because the VPN is
    /// not back yet is not a dead end.
    @AppStorage("autoConnectEnabled") private var autoConnectEnabled = true
    @State private var retryCountdown: Int? = nil

    private var isWorking: Bool {
        switch client.connectionState {
        case .discovering, .connecting, .awaitingAuthorization: true
        default: false
        }
    }

    private var isFailed: Bool {
        if case .failed = client.connectionState { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 28) {
            Spacer()

            VStack(spacing: Spacing.md) {
                Image(systemName: "music.note.house.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(Color.roonGold)
                Text("RoonSage")
                    .font(.largeTitle.bold())
                LT("connect.subtitleMac")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }

            if isWorking || isFailed { statusBanner }

            VStack(spacing: Spacing.md) {
                if let saved = client.savedHost {
                    Button {
                        Task { await client.connect(host: saved, port: client.savedPort) }
                    } label: {
                        // A format string, not an interpolated key: the host must not end up inside the lookup key.
                        Label(String(format: LS("connect.reconnectTo"), saved), systemImage: "arrow.clockwise")
                            .frame(minWidth: 240)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(isWorking)
                }

                let discover = Button { Task { await client.discoverAndConnect() } } label: {
                    Label(client.savedHost == nil ? LS("connect.discoverCore") : LS("connect.discoverLocal"),
                          systemImage: "magnifyingglass").frame(minWidth: 240)
                }
                .controlSize(.large)
                .disabled(isWorking)
                if client.savedHost == nil { discover.buttonStyle(.borderedProminent) } else { discover.buttonStyle(.bordered) }

                if client.hasLocalLibrary {
                    Button {
                        Haptics.tap()
                        client.enterOfflineMode()
                    } label: {
                        Label(LS("offline.useOffline"), systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.roonGold)
                }

                Button(LS("connect.enterIPManually")) {
                    withAnimation { showManual.toggle() }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)

                if client.savedHost != nil {
                    Toggle(isOn: $autoConnectEnabled) {
                        HStack(spacing: 6) {
                            LT("connect.autoConnect")
                            if let s = retryCountdown, !isWorking {
                                Text(String(format: LS("connect.retryIn"), s))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        .font(.callout)
                    }
                    .toggleStyle(.switch)
                    .fixedSize()
                }
            }

            if showManual {
                manualEntry
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            Spacer()

            Group {
                if let saved = client.savedHost {
                    Text(String(format: LS("connect.helpSavedVpn"), saved))
                } else {
                    LT("connect.helpLocal")
                }
            }
            .font(.caption)
            .foregroundStyle(.tertiary)
            .multilineTextAlignment(.center)
            .padding(.bottom, Spacing.xl)
        }
        .padding(Spacing.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await autoConnect() }
        // Re-arms on every state change: a failed or dropped attempt schedules the next one ~10 s later.
        .task(id: "\(autoConnectEnabled)|\(client.connectionState.label)") {
            await autoRetryLoop()
        }
    }

    private var statusBanner: some View {
        HStack(spacing: 10) {
            if isWorking {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.roonDanger)
            }
            Text(client.connectionState.label)
                .font(.callout)
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, 10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: Radius.md))
    }

    private var manualEntry: some View {
        HStack(spacing: Spacing.sm) {
            TextField(LS("connect.coreIPPlaceholder"), text: $host)
                .textFieldStyle(.roundedBorder)
                .frame(width: 180)
            TextField(LS("connect.portPlaceholder"), text: $port)
                .textFieldStyle(.roundedBorder)
                .frame(width: 70)
            Button(LS("connect.connect")) {
                let h = host.trimmingCharacters(in: .whitespacesAndNewlines)
                let p = UInt16(port.trimmingCharacters(in: .whitespacesAndNewlines))
                guard let p, !h.isEmpty else { return }
                Task { await client.connect(host: h, port: p) }
            }
            .disabled(host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWorking)
        }
    }

    /// On first appearance, try the saved host silently. Without one, wait for the person to press Find.
    private func autoConnect() async {
        guard let saved = client.savedHost,
              case .disconnected = client.connectionState
        else { return }
        host = saved
        port = String(client.savedPort)
        await client.connect(host: saved, port: client.savedPort)
    }

    /// While disconnected or failed with a known host: count down ~10 s, then try again. Cancelled and restarted by
    /// `.task(id:)` on every connection-state change, so a success ends the loop and a failure schedules the next.
    private func autoRetryLoop() async {
        defer { retryCountdown = nil }
        guard autoConnectEnabled, let saved = client.savedHost else { return }
        switch client.connectionState {
        case .disconnected, .failed: break
        default: return
        }
        for remaining in stride(from: 10, through: 1, by: -1) {
            retryCountdown = remaining
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if Task.isCancelled { return }
        }
        retryCountdown = nil
        await client.connect(host: saved, port: client.savedPort)
    }
}
