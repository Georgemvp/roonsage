import RoonSageCore
import RoonSageLocalization
import SwiftUI

@MainActor
struct DevicesNetworkView: View {
    @Environment(AnalyzerModel.self) private var model
    @State private var pending: [LibraryShareServer.PendingDevice] = []
    @State private var approved: [LibraryShareServer.ApprovedDevice] = []
    @State private var enforce = LibraryShareServer.enforceToken
    @State private var trustHome = TrustedNetwork.enabled
    @State private var selectedIP = ""
    @State private var showQR = true
    @State private var pairTicket: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                endpointsCard
                pendingSection
                approvedSection
                enforceSection
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .navigationTitle(LS("analyzer.nav.network"))
        .task {
            reload()
            if selectedIP.isEmpty { selectedIP = model.localAddresses.first ?? "127.0.0.1" }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2.5))
                guard !Task.isCancelled else { return }
                reload()
            }
        }
    }

    private var endpointsCard: some View {
        let host = selectedIP.isEmpty ? (model.localAddresses.first ?? "127.0.0.1") : selectedIP
        let featureURL = "http://\(host):\(model.port)"
        let shareURL = "http://\(host):\(LibraryShareServer.defaultPort)"

        return AnalyzerCard(
            title: LS("analyzer.network.endpoints"),
            icon: "network",
            tint: model.isServing ? .green : .secondary,
            trailingBadge: model.isServing ? LS("analyzer.state.active") : LS("analyzer.sidebar.stopped"),
            trailingColor: model.isServing ? .green : .secondary
        ) {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    if model.localAddresses.count > 1 {
                        Picker(LS("analyzer.network.address"), selection: $selectedIP) {
                            ForEach(model.localAddresses, id: \.self) { ip in
                                Text(ip).tag(ip)
                            }
                        }
                        .frame(maxWidth: 260)
                    }

                    endpointRow(label: LS("analyzer.network.featureAPI"), url: featureURL)
                    endpointRow(label: LS("analyzer.network.shareServer"), url: shareURL)

                    Text(LS("analyzer.network.pairingHint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle(LS("analyzer.network.showQR"), isOn: $showQR)
                        .font(.caption)

                    Button(pairTicket == nil ? LS("analyzer.network.qrOneTime") : LS("analyzer.network.qrOneTimeRefresh")) {
                        pairTicket = LibraryShareServer.issuePairingTicket(ttl: 300)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    if pairTicket != nil {
                        Text(LS("analyzer.network.qrOneTimeHint"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                if showQR {
                    Spacer()
                    let qrTarget = pairTicket.map { "\(shareURL)/#pair=\($0)" } ?? shareURL
                    QRCodeView(string: qrTarget, size: 132)
                }
            }
        }
    }

    private func endpointRow(label: String, url: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Text(url).font(.callout.monospaced()).textSelection(.enabled)
                CopyButton(text: url)
            }
        }
    }

    private var pendingSection: some View {
        AnalyzerCard(
            title: LS("analyzer.devices.pendingTitle"),
            icon: "person.crop.circle.badge.questionmark",
            tint: pending.isEmpty ? .secondary : .orange,
            trailingBadge: pending.isEmpty ? nil : "\(pending.count)",
            trailingColor: .orange
        ) {
            if pending.isEmpty {
                Text(LS("analyzer.devices.pendingEmpty"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(pending) { d in
                    deviceRow(name: d.name, subtitle: "\(d.ip) · \(relative(d.firstSeen))") {
                        Button(LS("analyzer.devices.reject")) {
                            LibraryShareServer.rejectDevice(token: d.token)
                            reload()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Button(LS("analyzer.devices.approve")) {
                            LibraryShareServer.approveDevice(token: d.token)
                            reload()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private var approvedSection: some View {
        AnalyzerCard(
            title: LS("analyzer.devices.approvedTitle"),
            icon: "checkmark.shield",
            tint: .green
        ) {
            if approved.isEmpty {
                Text(LS("analyzer.devices.approvedEmpty"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(approved) { d in
                    deviceRow(name: d.name, subtitle: relative(d.approvedAt)) {
                        Button(LS("analyzer.devices.revoke"), role: .destructive) {
                            LibraryShareServer.revokeDevice(tokenHash: d.tokenHash)
                            reload()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private var enforceSection: some View {
        AnalyzerCard(
            title: LS("analyzer.devices.securityTitle"),
            icon: "lock.shield",
            tint: .blue
        ) {
            Toggle(LS("analyzer.devices.trustHome"), isOn: Binding(
                get: { trustHome },
                set: {
                    trustHome = $0
                    model.trustHomeNetwork = $0
                }
            ))
            Text(trustHome ? LS("analyzer.devices.trustHomeOn") : LS("analyzer.devices.trustHomeOff"))
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle(LS("analyzer.devices.enforce"), isOn: Binding(
                get: { enforce },
                set: {
                    enforce = $0
                    LibraryShareServer.enforceToken = $0
                }
            ))
            Text(LS("analyzer.devices.enforceHelp"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func deviceRow<Buttons: View>(name: String, subtitle: String,
                                          @ViewBuilder buttons: () -> Buttons) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "laptopcomputer.and.iphone")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.body.weight(.medium))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            buttons()
        }
        .padding(10)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func reload() {
        if model.isDemoMode {
            pending = model.demoPendingDevices
            approved = model.demoApprovedDevices
            enforce = true
            trustHome = model.trustHomeNetwork
            return
        }
        pending = LibraryShareServer.pendingDevices()
        approved = LibraryShareServer.approvedDevices()
        enforce = LibraryShareServer.enforceToken
        trustHome = model.trustHomeNetwork
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    private func relative(_ date: Date) -> String {
        Self.relativeFormatter.localizedString(for: date, relativeTo: Date())
    }
}
