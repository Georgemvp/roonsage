import AnalyzerCore
import AppKit
import Foundation
import Observation
import RoonSageUI

/// Self-updater for RoonSage Analyzer. Checks GitHub Releases across pages for
/// the newest `analyzer-v*` release, verifies SHA-256 (when published) and
/// `codesign --verify --deep --strict` before replacing the app bundle, and
/// hands off cleanly to launchd when supervised by the LaunchAgent.
@MainActor
@Observable
final class AnalyzerUpdater {

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.0.0"
    }

    struct UpdateInfo: Equatable, Sendable {
        let version: String
        let dmgURL: String
        let dmgName: String
        let sha256URL: String?
    }

    var available: UpdateInfo?
    var isChecking = false
    var isInstalling = false
    var lastChecked: Date?
    var statusMessage: String?

    private let releasesBaseURL = "https://api.github.com/repos/Georgemvp/roonsage/releases"
    private let tagPrefix = "analyzer-v"

    func checkOnLaunch() async {
        available = await check()
    }

    func check(maxPages: Int = 5) async -> UpdateInfo? {
        isChecking = true
        statusMessage = nil
        defer {
            isChecking = false
            lastChecked = Date()
        }

        var nextURL: URL? = URL(string: "\(releasesBaseURL)?per_page=100")
        var page = 0
        var best: UpdateInfo?
        var sawSuccess = false

        while let url = nextURL, page < maxPages {
            page += 1
            var req = URLRequest(url: url, timeoutInterval: 10)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
                break
            }
            sawSuccess = true
            if let candidate = Self.newestUpdate(fromReleasesJSON: data, tagPrefix: tagPrefix, currentVersion: Self.currentVersion) {
                if best == nil || Self.isNewer(candidate.version, than: best!.version) {
                    best = candidate
                }
            }
            nextURL = CLAPModelDownloader.nextLinkURL(from: http.value(forHTTPHeaderField: "Link"))
        }

        if !sawSuccess {
            statusMessage = LS("analyzer.update.checkFailed")
        } else if let best {
            statusMessage = String(format: LS("analyzer.update.available"), best.version)
        } else {
            statusMessage = LS("analyzer.update.upToDate")
        }
        return best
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
                best = UpdateInfo(version: ver, dmgURL: dmgURL, dmgName: dmgName, sha256URL: shaURL)
            }
        }
        return best
    }

    func installUpdate() async {
        guard let info = available, !isInstalling else { return }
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

        // Verify SHA-256 when a checksum asset is published alongside the DMG.
        if let shaURLStr = info.sha256URL, let shaURL = URL(string: shaURLStr),
           let (shaData, shaResp) = try? await URLSession.shared.data(from: shaURL),
           (shaResp as? HTTPURLResponse)?.statusCode == 200,
           let expected = CLAPModelDownloader.parseSHA256(String(bytes: shaData, encoding: .utf8) ?? "", forFile: info.dmgName) {
            do {
                let actual = try CLAPModelDownloader.sha256Hex(of: dmg)
                guard actual == expected else {
                    try? FileManager.default.removeItem(at: dmg)
                    statusMessage = LS("analyzer.update.checksumFailed")
                    isInstalling = false
                    return
                }
            } catch {
                try? FileManager.default.removeItem(at: dmg)
                statusMessage = LS("analyzer.update.checksumFailed")
                isInstalling = false
                return
            }
        }

        launchInstaller(dmgURL: dmg, managedByLaunchd: SingleInstance.startedByLaunchAgent)
        try? await Task.sleep(nanoseconds: 600_000_000)
        NSApp.terminate(nil)
    }

    private func launchInstaller(dmgURL: URL, managedByLaunchd: Bool) {
        let destApp = Bundle.main.bundleURL
        let pid = ProcessInfo.processInfo.processIdentifier
        let uid = getuid()
        let tmp = FileManager.default.temporaryDirectory
        let mountPoint = tmp.appendingPathComponent("rsanalyzer-mnt")
        let scriptURL = tmp.appendingPathComponent("rsanalyzer-install.sh")
        let appName = destApp.lastPathComponent
        let relaunch = managedByLaunchd
            ? "launchctl kickstart -k gui/\(uid)/\(SingleInstance.launchAgentLabel) 2>/dev/null || open \"$DEST\""
            : "open \"$DEST\""

        let script = """
        #!/bin/bash
        set -u
        DMG="\(dmgURL.path)"
        DEST="\(destApp.path)"
        MNT="\(mountPoint.path)"
        for _ in $(seq 1 40); do kill -0 \(pid) 2>/dev/null || break; sleep 0.1; done
        if kill -0 \(pid) 2>/dev/null; then kill \(pid) 2>/dev/null; sleep 0.5; kill -9 \(pid) 2>/dev/null; sleep 0.3; fi
        rm -rf "$MNT"; mkdir -p "$MNT"
        hdiutil attach "$DMG" -mountpoint "$MNT" -nobrowse -noautoopen -noverify -quiet || { \(relaunch); exit 1; }
        SRC="$MNT/\(appName)"
        if [ ! -d "$SRC" ]; then hdiutil detach "$MNT" -quiet -force; \(relaunch); exit 1; fi
        if ! codesign --verify --deep --strict "$SRC" >/dev/null 2>&1; then
          hdiutil detach "$MNT" -quiet -force
          \(relaunch)
          exit 1
        fi
        rm -rf "$DEST.new"
        ditto "$SRC" "$DEST.new" || { hdiutil detach "$MNT" -quiet -force; \(relaunch); exit 1; }
        hdiutil detach "$MNT" -quiet -force
        if ! codesign --verify --deep --strict "$DEST.new" >/dev/null 2>&1; then
          rm -rf "$DEST.new"
          \(relaunch)
          exit 1
        fi
        rm -rf "$DEST.old"
        [ -d "$DEST" ] && mv "$DEST" "$DEST.old"
        mv "$DEST.new" "$DEST" || { [ -d "$DEST.old" ] && mv "$DEST.old" "$DEST"; \(relaunch); exit 1; }
        rm -rf "$DEST.old"
        rm -f "$DMG"
        \(relaunch)
        """
        try? script.write(to: scriptURL, atomically: true, encoding: .utf8)
        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/bash")
        launcher.arguments = ["-c", "nohup bash '\(scriptURL.path)' >/dev/null 2>&1 &"]
        try? launcher.run()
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
