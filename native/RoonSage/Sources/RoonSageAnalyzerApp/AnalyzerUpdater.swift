import AnalyzerCore
import AppKit
import Foundation
import Observation
import RoonSageLocalization
import Security

/// Self-updater for RoonSage Analyzer. Checks GitHub Releases across pages for
/// the newest `analyzer-v*` release at launch and once a day, verifies the
/// published SHA-256, and replaces the app only with one that is signed by the
/// same developer as the app that is running. Hands off cleanly to launchd when
/// supervised by the LaunchAgent. An update that did not go through is reported
/// at the next launch.
@MainActor
@Observable
final class AnalyzerUpdater {

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "3.25.0"
    }

    struct UpdateInfo: Equatable, Sendable {
        let version: String
        let dmgURL: String
        let dmgName: String
        let sha256URL: String?
        let releaseNotes: String?
        let releaseURL: String?
    }

    var available: UpdateInfo?
    var isChecking = false
    var isInstalling = false
    var lastChecked: Date?
    var statusMessage: String?

    private let tagPrefix = "analyzer-v"

    /// Checks now and then every day: this app runs for months on an always-on Mac.
    func checkDaily() async {
        reportFailedInstall()
        while !Task.isCancelled {
            let failure = installFailure
            available = await check()
            if let failure { statusMessage = failure }
            try? await Task.sleep(for: .seconds(86_400))
        }
    }

    /// Why the last update did not go through, written by the install script.
    private(set) var installFailure: String?
    private static let resultURL = URL(fileURLWithPath: FeatureStore.defaultPath())
        .deletingLastPathComponent().appendingPathComponent("update-failed.txt")

    private func reportFailedInstall() {
        guard let reason = try? String(contentsOf: Self.resultURL, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: Self.resultURL)
        let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        installFailure = String(format: LS("analyzer.update.installFailed"), text)
        AnalyzerIssues.shared.record("update", "update not installed: \(text)")
    }

    /// Team ID in the signature of the running app.
    private static func runningTeamID() -> String? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    func check() async -> UpdateInfo? {
        isChecking = true
        statusMessage = nil
        defer {
            isChecking = false
            lastChecked = Date()
        }
        let prefix = tagPrefix, current = Self.currentVersion
        do {
            let best = try await ReleaseLookup.newest(tagPrefix: prefix) {
                Self.newestUpdate(fromReleasesJSON: $0, tagPrefix: prefix, currentVersion: current)
            }
            statusMessage = best.map { String(format: LS("analyzer.update.available"), $0.version) }
                ?? LS("analyzer.update.upToDate")
            return best
        } catch {
            statusMessage = LS("analyzer.update.checkFailed")
            return nil
        }
    }

    /// Pure parser for unit testing and pagination.
    static func newestUpdate(fromReleasesJSON data: Data, tagPrefix: String = "analyzer-v",
                             currentVersion: String) -> UpdateInfo? {
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        var best: UpdateInfo?
        for rel in arr {
            guard let tag = rel["tag_name"] as? String, tag.hasPrefix(tagPrefix) else { continue }
            let ver = String(tag.dropFirst(tagPrefix.count))
            guard isNewer(ver, than: currentVersion) else { continue }
            let assets = rel["assets"] as? [[String: Any]] ?? []
            guard let dmgAsset = assets.first(where: { ($0["name"] as? String)?.hasSuffix(".dmg") == true }),
                  let dmgName = dmgAsset["name"] as? String,
                  let dmgURL = dmgAsset["browser_download_url"] as? String else { continue }
            let shaURL = assets.first(where: {
                let n = ($0["name"] as? String)?.lowercased() ?? ""
                return n == "\(dmgName.lowercased()).sha256" || n == "sha256sums.txt"
            })?["browser_download_url"] as? String
            if best == nil || isNewer(ver, than: best!.version) {
                let notes = (rel["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let htmlURL = rel["html_url"] as? String
                best = UpdateInfo(
                    version: ver, dmgURL: dmgURL, dmgName: dmgName, sha256URL: shaURL,
                    releaseNotes: (notes?.isEmpty == false) ? notes : nil,
                    releaseURL: htmlURL
                )
            }
        }
        return best
    }

    /// Only an app that is signed by a developer may replace itself. Without a team in its own signature there is
    /// nothing to hold the update to (`codesign --verify` accepts any app that was signed without a certificate), so
    /// a local build gets the new version from the release page instead.
    static var canInstallAutomatically: Bool { runningTeamID() != nil }

    func installUpdate() async {
        guard let info = available, !isInstalling else { return }
        guard Self.canInstallAutomatically else {
            statusMessage = LS("analyzer.update.installFailedHelp")
            AnalyzerIssues.shared.record("update", "automatic update refused: the running app has no signing team")
            return
        }
        isInstalling = true
        statusMessage = LS("analyzer.update.downloading")
        guard let url = URL(string: info.dmgURL),
              let (tmp, resp) = try? await URLSession.shared.download(from: url),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            statusMessage = LS("analyzer.update.downloadFailed")
            isInstalling = false
            return
        }

        let dmg = FileManager.default.temporaryDirectory.appendingPathComponent("RoonSageAnalyzer-update.dmg")
        try? FileManager.default.removeItem(at: dmg)
        do {
            try FileManager.default.moveItem(at: tmp, to: dmg)
        } catch {
            statusMessage = LS("analyzer.update.downloadFailed")
            isInstalling = false
            return
        }

        // A checksum that is missing or can't be read counts as a mismatch.
        guard let shaURL = info.sha256URL.flatMap(URL.init(string:)),
              let (shaData, shaResp) = try? await URLSession.shared.data(from: shaURL),
              (shaResp as? HTTPURLResponse)?.statusCode == 200,
              let expected = CLAPModelDownloader.parseSHA256(String(bytes: shaData, encoding: .utf8) ?? "", forFile: info.dmgName),
              let actual = try? CLAPModelDownloader.sha256Hex(of: dmg), actual == expected else {
            try? FileManager.default.removeItem(at: dmg)
            statusMessage = LS("analyzer.update.checksumFailed")
            isInstalling = false
            return
        }

        do {
            try launchInstaller(dmgURL: dmg, managedByLaunchd: SingleInstance.startedByLaunchAgent)
        } catch {
            statusMessage = String(format: LS("analyzer.update.installFailed"), error.localizedDescription)
            isInstalling = false
            return
        }
        try? await Task.sleep(nanoseconds: 600_000_000)
        NSApp.terminate(nil)
    }

    private func launchInstaller(dmgURL: URL, managedByLaunchd: Bool) throws {
        let tmp = FileManager.default.temporaryDirectory
        let scriptURL = tmp.appendingPathComponent("rsanalyzer-install.sh")
        let relaunch = managedByLaunchd
            ? "launchctl kickstart -k gui/$UID/\(SingleInstance.launchAgentLabel) 2>/dev/null || open \"$DEST\""
            : "open \"$DEST\""
        // `installUpdate` refuses an app without a signing team, so there is always a requirement here.
        guard let requirement = UpdateInstallScript.requirement(team: Self.runningTeamID()) else {
            throw CocoaError(.featureUnsupported)
        }
        try UpdateInstallScript.make(requirement: requirement, relaunch: relaunch)
            .write(to: scriptURL, atomically: true, encoding: .utf8)
        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/usr/bin/nohup")
        launcher.arguments = ["/bin/bash", scriptURL.path, dmgURL.path, Bundle.main.bundleURL.path,
                              tmp.appendingPathComponent("rsanalyzer-mnt").path, Self.resultURL.path,
                              String(ProcessInfo.processInfo.processIdentifier)]
        launcher.standardOutput = FileHandle.nullDevice
        launcher.standardError = FileHandle.nullDevice
        try launcher.run()
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").compactMap { Int($0) }
        let pb = b.split(separator: ".").compactMap { Int($0) }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}
