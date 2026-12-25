import AudioAnalysis
import Foundation
import XCTest
@testable import AnalyzerCore
@testable import RoonSageCore
import RoonSageUI

/// What has to hold before strangers run the analyzer: who gets in, what an update may replace, and what happens to a
/// damaged database.
final class PublicReadinessTests: XCTestCase {

    private var dir = ""

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "public-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: dir) }

    // MARK: - Who gets in

    func testOnlyAddressesNobodyElseCanOwnAreLocal() {
        for host in [nil, "", "127.0.0.1:5766", "100.96.0.1", "192.168.1.4:5767", "[::1]:5766", "localhost:5766", "mini",
                     "Mini.local:5767", "mini.local.", "mini.tail1234.ts.net", "host.docker.internal:5767", "nas.lan",
                     "server.home.arpa"] {
            XCTAssertTrue(HostHeader.isLocal(host), host ?? "nil")
        }
        for host in ["evil.example", "evil.example:5766", "127.0.0.1.evil.example", "192.168.1.4.nip.io:5767",
                     "local", "ts.net", "xts.net", "localhost.evil.example"] where host != "local" {
            XCTAssertFalse(HostHeader.isLocal(host), host)
        }
    }

    func testFeatureServerWantsATokenUnderAPublicName() async throws {
        let store = try FeatureStore(path: ":memory:")
        let server = HTTPServer(port: 57693, store: store, token: "secret")
        try server.start()
        defer { server.stop() }
        for path in ["/genres", "/features", "/diagnostics", "/artwork?match_key=x", "/audio?match_key=x"] {
            let rebound = try await status(port: 57693, path: path, host: "evil.example")
            XCTAssertEqual(rebound, 401, path)
            let local = try await status(port: 57693, path: path, host: "127.0.0.1:57693")
            XCTAssertNotEqual(local, 401, path)
            let withToken = try await status(port: 57693, path: path, host: "evil.example", token: "secret")
            XCTAssertNotEqual(withToken, 401, path)
        }
        let health = try await status(port: 57693, path: "/health", host: "evil.example")
        XCTAssertEqual(health, 200)
    }

    func testShareServerWantsATokenUnderAPublicName() {
        func denied(_ method: String, _ path: String, host: String, loopback: Bool, ip: String) -> Bool {
            LibraryShareServer.authorize(method: method, path: path,
                                         header: "\(method) \(path) HTTP/1.1\r\nHost: \(host)\r\n",
                                         loopback: loopback, peerIP: ip) != nil
        }
        XCTAssertFalse(denied("GET", "/library", host: "127.0.0.1:5767", loopback: true, ip: "127.0.0.1"))
        XCTAssertTrue(denied("GET", "/library", host: "evil.example", loopback: true, ip: "127.0.0.1"))
        XCTAssertTrue(denied("GET", "/library", host: "evil.example", loopback: false, ip: "192.168.1.9"))
        XCTAssertTrue(denied("POST", "/command", host: "evil.example", loopback: false, ip: "192.168.1.9"))
        XCTAssertFalse(denied("GET", "/health", host: "evil.example", loopback: false, ip: "192.168.1.9"))
        // The rule for the home network itself has not changed.
        withHomeNetworkTrusted(true) {
            XCTAssertFalse(denied("GET", "/library", host: "192.168.1.4:5767", loopback: false, ip: "192.168.1.9"))
            XCTAssertTrue(denied("GET", "/library", host: "evil.example", loopback: false, ip: "192.168.1.9"))
        }
        withHomeNetworkTrusted(false) {
            XCTAssertTrue(denied("GET", "/library", host: "192.168.1.4:5767", loopback: false, ip: "192.168.1.9"))
        }
    }

    private func withHomeNetworkTrusted(_ trusted: Bool, _ body: () -> Void) {
        let before = UserDefaults.standard.object(forKey: TrustedNetwork.key)
        defer { UserDefaults.standard.set(before, forKey: TrustedNetwork.key) }
        TrustedNetwork.enabled = trusted
        body()
    }

    /// A website in a browser at home can send a command without reading the answer.
    func testAWebsiteCannotSendCommandsFromTheHomeNetwork() {
        func denied(origin: String?) -> Bool {
            let line = origin.map { "Origin: \($0)\r\n" } ?? ""
            return LibraryShareServer.authorize(method: "POST", path: "/command",
                                                header: "POST /command HTTP/1.1\r\nHost: 192.168.1.4:5767\r\n" + line,
                                                loopback: false, peerIP: "192.168.1.9") != nil
        }
        withHomeNetworkTrusted(true) {
            XCTAssertFalse(denied(origin: nil), "the apps send no Origin")
            XCTAssertFalse(denied(origin: "http://mini.local:8080"))
            XCTAssertTrue(denied(origin: "https://evil.example"))
            XCTAssertTrue(denied(origin: "null"))
        }
    }

    // MARK: - Finding a release

    func testTheNewestTagOfASeriesComesFirst() {
        let refs = Data(#"[{"ref":"refs/tags/clap-coreml-v1.2.0"},{"ref":"refs/tags/clap-coreml-v1.10.0"},{"ref":"refs/tags/clap-coreml-vtest"},{"ref":"refs/tags/clap-coreml-v1.9.1"}]"#.utf8)
        XCTAssertEqual(ReleaseLookup.newestTags(fromRefsJSON: refs, tagPrefix: "clap-coreml-v"),
                       ["clap-coreml-v1.10.0", "clap-coreml-v1.9.1", "clap-coreml-v1.2.0"])
        XCTAssertEqual(ReleaseLookup.newestTags(fromRefsJSON: Data("no json".utf8), tagPrefix: "clap-coreml-v"), [])
    }

    /// The same rules, but over a real connection.
    func testShareServerOverTheNetwork() async throws {
        let database = try DatabaseManager(url: URL(fileURLWithPath: dir + "/library.db"))
        // Without this the server reads the real token, and macOS asks the user for permission.
        LibraryShareServer.cachedToken = "test-token"
        let server = LibraryShareServer(port: 57694, database: database, advertise: false)
        try server.start()
        defer {
            server.stop()
            LibraryShareServer.cachedToken = nil
        }
        try await Task.sleep(for: .milliseconds(300))
        func ask(_ path: String, _ headers: [String], post: Bool = false) async throws -> Int {
            try await status(port: 57694, path: path, host: "127.0.0.1:57694", extra: headers.flatMap { ["-H", $0] }
                + (post ? ["--data", "{}"] : []))
        }
        let health = try await ask("/health", [])
        XCTAssertEqual(health, 200)
        let hidden = try await ask("/command", ["Content-Type: text/plain;a=application/json"], post: true)
        XCTAssertEqual(hidden, 415, "a browser sends this type without asking first")
        let noToken = try await ask("/command", ["Content-Type: application/json; charset=utf-8"], post: true)
        XCTAssertEqual(noToken, 401)
        let foreign = try await ask("/library", ["Origin: https://evil.example"])
        XCTAssertEqual(foreign, 401)
        let known = try await ask("/playlists", ["Origin: https://evil.example", "X-RoonSage-Token: test-token"])
        XCTAssertEqual(known, 200)
        let endless = try await ask("/health", ["X-Long: " + String(repeating: "a", count: 200_000)])
        XCTAssertEqual(endless, 0, "a header without end must be cut off")
    }

    private func status(port: Int, path: String, host: String, token: String? = nil, extra: [String] = []) async throws -> Int {
        // URLSession does not let a test choose the Host header reliably; curl does.
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["-s", "-o", "/dev/null", "-w", "%{http_code}", "--max-time", "10", "-H", "Host: \(host)"]
            + (token.map { ["-H", "\(HTTPServer.tokenHeader): \($0)"] } ?? []) + extra + ["http://127.0.0.1:\(port)\(path)"]
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return try XCTUnwrap(Int(out), out)
    }

    // MARK: - Updates

    func testRequirementNeedsATeam() {
        XCTAssertNil(UpdateInstallScript.requirement(team: nil))
        XCTAssertNil(UpdateInstallScript.requirement(team: "not set"))
        XCTAssertNil(UpdateInstallScript.requirement(team: "AB'; rm -rf"))
        XCTAssertEqual(UpdateInstallScript.requirement(team: "ABCDE12345"),
                       "anchor apple generic and certificate leaf[subject.OU] = \"ABCDE12345\"")
    }

    /// An app signed without a certificate passes `codesign --verify`. It must not replace an app of a known developer.
    func testUpdateFromSomebodyElseIsRefusedAndTheOldAppStays() throws {
        let dmg = try makeUpdate()
        let installed = dir + "/Applications/X.app"
        try run(requirement: UpdateInstallScript.requirement(team: "ABCDE12345"), dmg: dmg, installed: installed)
        XCTAssertEqual(try String(contentsOfFile: installed + "/Contents/version", encoding: .utf8), "old")
        XCTAssertEqual(try String(contentsOfFile: dir + "/failed.txt", encoding: .utf8),
                       "the signature is not from the developer of this app\n")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir + "/relaunched"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: installed + ".new"))
    }

    func testIntactUpdateReplacesTheApp() throws {
        let dmg = try makeUpdate()
        let installed = dir + "/Applications/X.app"
        try run(requirement: nil, dmg: dmg, installed: installed)
        XCTAssertEqual(try String(contentsOfFile: installed + "/Contents/Resources/version", encoding: .utf8), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/failed.txt"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir + "/relaunched"))
    }

    func testDamagedDownloadLeavesTheOldApp() throws {
        _ = try makeUpdate()
        let broken = dir + "/broken.dmg"
        try Data(repeating: 7, count: 5_000).write(to: URL(fileURLWithPath: broken))
        let installed = dir + "/Applications/X.app"
        try run(requirement: nil, dmg: broken, installed: installed)
        XCTAssertEqual(try String(contentsOfFile: installed + "/Contents/version", encoding: .utf8), "old")
        XCTAssertEqual(try String(contentsOfFile: dir + "/failed.txt", encoding: .utf8), "the disk image is damaged\n")
    }

    /// An installed X.app ("old") and a disk image with an ad-hoc signed X.app ("new").
    private func makeUpdate() throws -> String {
        let fm = FileManager.default
        let installed = dir + "/Applications/X.app/Contents"
        try fm.createDirectory(atPath: installed, withIntermediateDirectories: true)
        try "old".write(toFile: installed + "/version", atomically: true, encoding: .utf8)
        let new = dir + "/image/X.app"
        try fm.createDirectory(atPath: new + "/Contents/MacOS", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: new + "/Contents/Resources", withIntermediateDirectories: true)
        try fm.copyItem(atPath: "/usr/bin/true", toPath: new + "/Contents/MacOS/X")
        try "new".write(toFile: new + "/Contents/Resources/version", atomically: true, encoding: .utf8)
        let plist = ["CFBundleExecutable": "X", "CFBundleIdentifier": "com.example.x"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: new + "/Contents/Info.plist"))
        XCTAssertEqual(try shell("/usr/bin/codesign", ["-f", "-s", "-", new]), 0)
        XCTAssertEqual(try shell("/usr/bin/codesign", ["--verify", "--deep", "--strict", new]), 0)
        let dmg = dir + "/update.dmg"
        XCTAssertEqual(try shell("/usr/bin/hdiutil", ["create", "-quiet", "-srcfolder", dir + "/image", "-format", "UDZO", dmg]), 0)
        return dmg
    }

    private func run(requirement: String?, dmg: String, installed: String) throws {
        let script = dir + "/install.sh"
        try UpdateInstallScript.make(requirement: requirement, relaunch: "touch '\(dir)/relaunched'")
            .write(toFile: script, atomically: true, encoding: .utf8)
        _ = try shell("/bin/bash", [script, dmg, installed, dir + "/mnt", dir + "/failed.txt", "99999999"])
    }

    private func shell(_ tool: String, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    // MARK: - Language

    func testTheChosenLanguageDecidesTheTexts() {
        let defaults = UserDefaults.standard, domain = UserDefaults.argumentDomain
        let before = defaults.volatileDomain(forName: domain)
        defer { defaults.setVolatileDomain(before, forName: domain) }
        for (language, text) in [("nl", "Klaar om te starten"), ("en", "Ready to start")] {
            defaults.setVolatileDomain(["appLanguage": language], forName: domain)
            XCTAssertEqual(LS("analyzer.onboarding.readyTitle"), text)
            XCTAssertEqual(LSDynamic("analyzer.onboarding.readyTitle"), text)
        }
    }

    // MARK: - Damaged database

    func testNewestUsableBackupReplacesADamagedDatabase() throws {
        let database = dir + "/analyzer.db", backups = dir + "/backups"
        do {
            let store = try FeatureStore(path: database)
            try store.markUnreadable(path: "/m/a.flac", mtime: 1, at: "2026-01-01T00:00:00Z", reason: "x")
            XCTAssertNotNil(try AnalyzerBackup.runIfDue(store: store, directory: backups))
        }
        let damagedBackup = backups + "/analyzer-manual-later.db"
        try Data(repeating: 1, count: 9_000).write(to: URL(fileURLWithPath: damagedBackup))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: damagedBackup)
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: database + suffix) }
        try Data(repeating: 2, count: 9_000).write(to: URL(fileURLWithPath: database))
        XCTAssertThrowsError(try FeatureStore(path: database))

        let usable = try XCTUnwrap(AnalyzerBackup.newestUsable(in: backups))
        XCTAssertNotEqual(usable, damagedBackup)
        try AnalyzerBackup.restore(from: usable, to: database, now: Date(timeIntervalSince1970: 5))
        XCTAssertEqual(try FeatureStore(path: database).unreadableFiles(limit: 10).map(\.path), ["/m/a.flac"])
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: database + ".damaged-5")).count, 9_000)
    }

    func testDamagedBackupIsNotPutBack() throws {
        let database = dir + "/analyzer.db", bad = dir + "/bad.db"
        try Data("current".utf8).write(to: URL(fileURLWithPath: database))
        try Data(repeating: 1, count: 9_000).write(to: URL(fileURLWithPath: bad))
        XCTAssertThrowsError(try AnalyzerBackup.restore(from: bad, to: database))
        XCTAssertEqual(try String(contentsOfFile: database, encoding: .utf8), "current")
    }
}
