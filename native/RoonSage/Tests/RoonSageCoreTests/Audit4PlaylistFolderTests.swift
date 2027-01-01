import XCTest
@testable import RoonSageCore

/// Audit 4, F1/F2/S13: the default playlist folder, "configured" meaning "usable", secrets that cannot be stored.
final class Audit4PlaylistFolderTests: XCTestCase {
    private var root = ""

    override func setUpWithError() throws {
        root = NSTemporaryDirectory() + "audit4-playlists-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: root + "/music", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: root + "/playlists", withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root + "/music")
        try? FileManager.default.removeItem(atPath: root)
    }

    func testMacUsesAFolderInsideTheWritableMusicFolder() {
        let d = RoonM3U8Exporter.defaultDirectory(musicFolder: root + "/music", dockerPlaylists: root + "/playlists", isLinux: false)
        XCTAssertEqual(d, root + "/music/RoonSage Playlists")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root + "/music/RoonSage Playlists"), "made at the first save, not before")
    }

    func testNoDefaultForAMusicFolderThatIsMissingOrReadOnly() throws {
        XCTAssertNil(RoonM3U8Exporter.defaultDirectory(musicFolder: "", isLinux: false))
        XCTAssertNil(RoonM3U8Exporter.defaultDirectory(musicFolder: root + "/unplugged", isLinux: false),
                     "a drive that is not there must not get a folder on the wrong disk")
        XCTAssertNil(RoonM3U8Exporter.defaultDirectory(musicFolder: "relative/path", isLinux: false))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root + "/music")
        XCTAssertNil(RoonM3U8Exporter.defaultDirectory(musicFolder: root + "/music", isLinux: false))
    }

    func testDockerUsesThePlaylistsVolumeOnlyWhenItExists() {
        XCTAssertEqual(RoonM3U8Exporter.defaultDirectory(musicFolder: root + "/music", dockerPlaylists: root + "/playlists", isLinux: true),
                       root + "/playlists")
        XCTAssertNil(RoonM3U8Exporter.defaultDirectory(musicFolder: root + "/music", dockerPlaylists: root + "/nothing", isLinux: true),
                     "the music folder of a container is usually read-only and is never used")
    }

    func testTheFirstSaveMakesTheFolderAndTouchesNothingElse() throws {
        let folder = try XCTUnwrap(RoonM3U8Exporter.defaultDirectory(musicFolder: root + "/music", isLinux: false))
        let track = RoonM3U8Exporter.TrackItem(filePath: root + "/music/a/b.flac", artist: "A", title: "B", durationSeconds: 60)
        let r = RoonM3U8Exporter.writePlaylist(name: "Mix", tracks: [track], folder: folder)
        XCTAssertTrue(r.written, r.error ?? "")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root + "/music"), ["RoonSage Playlists"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder), ["Mix.m3u8"])
    }

    // MARK: F1

    func testAFreshInstallDoesNotCountAsAIConfigured() {
        XCTAssertFalse(LLMConfig(provider: .ollama, explicitlyChosen: false).isConfigured, "nobody chose it")
        XCTAssertTrue(LLMConfig(provider: .ollama, explicitlyChosen: true).isConfigured)
        XCTAssertFalse(LLMConfig(provider: .openai, apiKey: "").isConfigured)
        XCTAssertTrue(LLMConfig(provider: .openai, apiKey: "k").isConfigured)
        XCTAssertFalse(LLMConfigStore.isUsable(LLMConfig(provider: .ollama, explicitlyChosen: false)))
    }

    // MARK: S13

    func testAFileThatCannotBeReadIsNeverWrittenOver() throws {
        let url = URL(fileURLWithPath: root + "/secrets.json")
        XCTAssertTrue(SecretsFileStore.update(at: url) { $0["a"] = "1" })
        XCTAssertTrue(SecretsFileStore.update(at: url) { $0["b"] = "2" })
        guard case .ok(let both) = SecretsFileStore.read(at: url) else { return XCTFail("unreadable") }
        XCTAssertEqual(both, ["a": "1", "b": "2"])
        // Not readable now: refuse instead of replacing "a" and "b" by the new value.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        XCTAssertFalse(SecretsFileStore.update(at: url) { $0["c"] = "3" })
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        guard case .ok(let still) = SecretsFileStore.read(at: url) else { return XCTFail("unreadable") }
        XCTAssertEqual(still, ["a": "1", "b": "2"])
    }

    func testADamagedFileIsKeptAsideAndNoSecretIsLostSilently() throws {
        let url = URL(fileURLWithPath: root + "/secrets.json")
        try Data("not json".utf8).write(to: url)
        XCTAssertTrue(SecretsFileStore.update(at: url) { $0["a"] = "1" })
        let names = try FileManager.default.contentsOfDirectory(atPath: root)
        XCTAssertTrue(names.contains { $0.hasPrefix("secrets.json.corrupt-") })
    }
}

final class Audit4ReconnectTests: XCTestCase {
    func testOnlyATypableHostIsAccepted() {
        for ok in ["192.168.1.20", "roon-core.local", "mini", "fd7a:115c:a1e0::1", "10.0.0.2"] {
            XCTAssertTrue(UnifiedAPIRouter.isPlausibleHost(ok), ok)
        }
        for bad in ["", "a b", "http://x", "x/y", "a;b", "x@y", String(repeating: "a", count: 300)] {
            XCTAssertFalse(UnifiedAPIRouter.isPlausibleHost(bad), bad)
        }
    }
}

final class Audit4ConfigRouteTests: XCTestCase {
    private func router() throws -> (UnifiedAPIRouter, String) {
        let dir = NSTemporaryDirectory() + "audit4-route-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let db = try DatabaseManager(url: URL(fileURLWithPath: dir).appendingPathComponent("library.db"))
        return (UnifiedAPIRouter(database: db), dir)
    }

    func testARefusedConfigChangesNothing() async throws {
        let (r, dir) = try router()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        UserDefaults.standard.removeObject(forKey: "concerts_city")
        let body = Data(#"{"concerts_city":"Testville","roon_playlist_dir":"/etc/nope"}"#.utf8)
        let reply = await r.handle(method: "POST", path: "/api/config", target: "/api/config", body: body)
        XCTAssertEqual(reply?.0, "400 Bad Request")
        XCTAssertNil(UserDefaults.standard.string(forKey: "concerts_city"), "a refused request must not save the fields before the bad one")
    }

    func testReconnectWithATypedAddressIsCheckedAndOwnerOnly() async throws {
        let (r, dir) = try router()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        func post(_ json: String) async -> String? {
            await r.handle(method: "POST", path: "/api/roon/reconnect", target: "/api/roon/reconnect", body: Data(json.utf8))?.0
        }
        let bad = await post(#"{"host":"not a host!"}"#)
        XCTAssertEqual(bad, "400 Bad Request")
        let metadata = await post(#"{"host":"169.254.169.254"}"#)
        XCTAssertEqual(metadata, "400 Bad Request")
        let badPort = await post(#"{"host":"192.168.1.20","port":70000}"#)
        XCTAssertEqual(badPort, "400 Bad Request")
        let guest = await CallerStanding.$mayReadPrivateSettings.withValue(false) { await post(#"{"host":"192.168.1.20"}"#) }
        XCTAssertEqual(guest, "403 Forbidden")
    }

    func testTheConfigReportsTheDefaultFolderAndRedactsForAGuest() async throws {
        let (r, dir) = try router()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        func get(guest: Bool) async throws -> [String: Any] {
            let reply = await CallerStanding.$mayReadPrivateSettings.withValue(!guest) {
                await r.handle(method: "GET", path: "/api/config", target: "/api/config", body: Data())
            }
            return try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(reply).1) as? [String: Any])
        }
        let owner = try await get(guest: false)
        XCTAssertNotNil(owner["roon_playlist_dir_default"])
        XCTAssertNotNil(owner["roon_playlist_dir_is_default"])
        XCTAssertNil(owner["redacted"])
        let guest = try await get(guest: true)
        XCTAssertEqual(guest["redacted"] as? Bool, true)
        XCTAssertEqual(guest["roon_playlist_dir_default"] as? String, "")
        XCTAssertEqual(guest["soulsync_url"] as? String, "")
    }
}
