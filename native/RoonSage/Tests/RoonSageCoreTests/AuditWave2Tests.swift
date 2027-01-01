import AudioAnalysis
import Foundation
import GRDB
import XCTest
@testable import AnalyzerCore
@testable import RoonSageCore

/// Regression tests for Wave 2 (security, DB/memory optimizations, AI upgrades) and Wave 3 pairing tickets.
final class AuditWave2Tests: XCTestCase {

    // MARK: - Security (Wave 2A)

    func testURLSafetyBlocksMetadataAndUnsafeSchemes() {
        XCTAssertNil(URLSafety.validateOutboundURL("http://169.254.169.254/latest/meta-data/", allowPrivateLAN: true))
        XCTAssertNil(URLSafety.validateOutboundURL("http://metadata.google.internal/computeMetadata/v1/", allowPrivateLAN: true))
        XCTAssertNil(URLSafety.validateOutboundURL("http://[::ffff:169.254.169.254]/", allowPrivateLAN: true))
        XCTAssertNil(URLSafety.validateOutboundURL("http://0.0.0.0:8080/", allowPrivateLAN: true))
        XCTAssertNil(URLSafety.validateOutboundURL("file:///etc/passwd", allowPrivateLAN: true))
        XCTAssertNil(URLSafety.validateOutboundURL("http://192.168.1.10:8008", allowPrivateLAN: false))
        XCTAssertNotNil(URLSafety.validateOutboundURL("http://192.168.1.10:8008", allowPrivateLAN: true))
        XCTAssertNotNil(URLSafety.validateOutboundURL("https://api.openai.com/v1/chat/completions", allowPrivateLAN: false))
    }

    func testURLSafetyValidatesUserDirectoryPaths() {
        XCTAssertEqual(URLSafety.validateUserDirectoryPath("  "), "")
        XCTAssertNil(URLSafety.validateUserDirectoryPath("relative/path"))
        XCTAssertNil(URLSafety.validateUserDirectoryPath("/Users/test/../etc"))
        XCTAssertNil(URLSafety.validateUserDirectoryPath("/etc/ssh"))
        XCTAssertNil(URLSafety.validateUserDirectoryPath("/System/Library"))
        XCTAssertNil(URLSafety.validateUserDirectoryPath("/tmp/bad\0path"))
        XCTAssertEqual(URLSafety.validateUserDirectoryPath("/Users/test/Music/Playlists"), "/Users/test/Music/Playlists")
    }

    func testM3U8ExporterStripsNewlinesAndNUL() {
        let out = RoonM3U8Exporter.buildM3U8(
            name: "Mix\r\n#EXT-X-EVIL",
            tracks: [.init(filePath: "/music/a\nb.flac", artist: "Artist\r\nEvil", title: "Title\0One", durationSeconds: 180)],
            folder: "/music"
        )
        XCTAssertEqual(out.count, 1)
        let lines = out.content.split(separator: "\n")
        XCTAssertEqual(lines.count, 4, "Each track must occupy strictly 2 lines (no header/newline injection)")
        XCTAssertFalse(out.content.contains("\0"))
        XCTAssertFalse(out.content.contains("\r"))
    }

    func testOneTimePairingTicketIsSingleUseAndRegistersApprovedDevice() {
        let prevEnforce = LibraryShareServer.enforceToken
        LibraryShareServer.enforceToken = true
        defer { LibraryShareServer.enforceToken = prevEnforce }

        let ticket = LibraryShareServer.issuePairingTicket(ttl: 300)
        XCTAssertFalse(ticket.isEmpty)
        let minted = LibraryShareServer.redeemPairingTicket(ticket, deviceName: "Test Phone")
        XCTAssertNotNil(minted)
        // Replaying the same ticket must fail immediately.
        XCTAssertNil(LibraryShareServer.redeemPairingTicket(ticket, deviceName: "Replay"))

        // Clean up the synthetic approved device created by the test.
        if let minted {
            let hash = SecretsEnvelope.tokenHash(minted)
            XCTAssertTrue(LibraryShareServer.approvedDevices().contains { $0.tokenHash == hash })
            LibraryShareServer.revokeDevice(tokenHash: hash)
        }
    }

    func testRequireLoopbackTokenAndTrustedProxies() {
        let prevEnforce = LibraryShareServer.enforceToken
        let prevTrust = UserDefaults.standard.object(forKey: TrustedNetwork.key)
        let prevReqLoopback = LibraryShareServer.requireLoopbackToken
        let prevProxies = LibraryShareServer.trustedProxies
        LibraryShareServer.enforceToken = true
        TrustedNetwork.enabled = true
        defer {
            LibraryShareServer.enforceToken = prevEnforce
            UserDefaults.standard.set(prevTrust, forKey: TrustedNetwork.key)
            LibraryShareServer.requireLoopbackToken = prevReqLoopback
            LibraryShareServer.trustedProxies = prevProxies
        }

        LibraryShareServer.requireLoopbackToken = true
        XCTAssertNotNil(LibraryShareServer.authorize(
            method: "POST", path: "/api/feedback",
            header: "POST /api/feedback HTTP/1.1\r\nHost: 127.0.0.1:5767\r\n",
            loopback: true, peerIP: "127.0.0.1"
        ), "Strict loopback mode must reject unauthenticated loopback POSTs")

        LibraryShareServer.requireLoopbackToken = false
        LibraryShareServer.trustedProxies = ["127.0.0.1"]
        // Trusted proxy forwarding a LAN client is allowed for non-management routes...
        XCTAssertNil(LibraryShareServer.authorize(
            method: "POST", path: "/api/feedback",
            header: "POST /api/feedback HTTP/1.1\r\nHost: 127.0.0.1:5767\r\nX-Forwarded-For: 192.168.1.55\r\n",
            loopback: true, peerIP: "127.0.0.1"
        ))
        // ...but NEVER for management routes!
        XCTAssertNotNil(LibraryShareServer.authorize(
            method: "POST", path: "/api/config",
            header: "POST /api/config HTTP/1.1\r\nHost: 127.0.0.1:5767\r\nX-Forwarded-For: 192.168.1.55\r\n",
            loopback: true, peerIP: "127.0.0.1"
        ))
        // ...and NEVER for public forwarded IPs!
        XCTAssertNotNil(LibraryShareServer.authorize(
            method: "POST", path: "/api/feedback",
            header: "POST /api/feedback HTTP/1.1\r\nHost: 127.0.0.1:5767\r\nX-Forwarded-For: 203.0.113.99\r\n",
            loopback: true, peerIP: "127.0.0.1"
        ))
    }

    // MARK: - DB & Memory Optimizations (Wave 2B)

    func testSQLFilterPreviewLiveDJFTSAndSubsetEmbeddings() async throws {
        let dir = NSTemporaryDirectory() + "wave2-db-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }

        let db = try DatabaseManager(url: URL(fileURLWithPath: dir).appendingPathComponent("library.db"))
        let emb1 = [Float](repeating: 0.5, count: 8)
        let emb2 = [Float](repeating: -0.5, count: 8)
        try await db.pool.write { wdb in
            try wdb.execute(sql: """
                INSERT INTO tracks (id, title, artist, album, album_key, year, match_key, is_live) VALUES
                ('plex::1', 'Midnight Pulse', 'Solaris', 'Nightfall', 'alb1', 2021, 'mk1', 0),
                ('plex::2', 'Dawn Echo', 'Horizon', 'Morning Light', 'alb2', 1995, 'mk2', 0),
                ('plex::3', 'Concert Jam', 'Solaris', 'Live 2022', 'alb3', 2022, 'mk3', 1)
            """)
            try wdb.execute(sql: "INSERT INTO track_genres (track_id, genre) VALUES ('plex::1', 'Electronic'), ('plex::2', 'Ambient')")
            let d1 = emb1.withUnsafeBufferPointer { Data(buffer: $0) }
            let d2 = emb2.withUnsafeBufferPointer { Data(buffer: $0) }
            try wdb.execute(sql: """
                INSERT INTO track_audio_features (match_key, bpm, camelot, embedding) VALUES
                ('mk1', 120.0, '8A', ?),
                ('mk2', 122.0, '8A', ?),
                ('mk3', 150.0, '2B', NULL)
            """, arguments: [d1, d2])
        }

        let preview = await db.filterPreviewCounts(excludeLive: true, decades: [2020], includeUntagged: false, genres: ["Electronic"])
        XCTAssertEqual(preview.total, 3)
        XCTAssertEqual(preview.count, 1)

        let live = await db.liveDJSuggestions(seedKey: "plex::1", limit: 10)
        XCTAssertEqual(live.seed?.id, "plex::1")
        XCTAssertEqual(live.suggestions.map(\.id), ["plex::2"])

        let albums = try await db.searchAlbums(query: "Nightfall")
        XCTAssertEqual(albums.map(\.album), ["Nightfall"])
        let artists = try await db.searchArtists(query: "Horizon")
        XCTAssertEqual(artists.map(\.name), ["Horizon"])

        let subset = await db.embeddingsForTracks(ids: ["plex::2"])
        XCTAssertEqual(subset?.dim, 8)
        XCTAssertEqual(subset?.vectors.keys.sorted(), ["plex::2"])
    }

    func testFeatureStoreSingleQueryGenreQueues() throws {
        let dir = NSTemporaryDirectory() + "wave2-fs-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }

        let store = try FeatureStore(path: dir + "/analyzer.db")
        let dbq = try DatabaseQueue(path: dir + "/analyzer.db")
        try dbq.write { db in
            try db.execute(sql: """
                INSERT INTO track_features (match_key, file_path, file_mtime, artist, album, title, bpm, mb_checked_at, analyzed_at, updated_at) VALUES
                ('a,1', '/m/1.flac', 1.0, 'AC/DC', 'Highway', 'Track 1', 120.0, NULL, '2026-01-01', '2026-01-01'),
                ('a,2', '/m/2.flac', 1.0, 'AC/DC', 'Highway', 'Track 2', 122.0, NULL, '2026-01-01', '2026-01-01'),
                ('b,1', '/m/3.flac', 1.0, 'Artist B', 'Solo', 'Track 3', 100.0, '2026-01-01', '2026-01-01', '2026-01-01')
            """)
        }

        let mbAlbums = store.albumsNeedingMBGenres(limit: 10)
        XCTAssertEqual(mbAlbums.count, 1)
        XCTAssertEqual(Set(mbAlbums[0].matchKeys), Set(["a,1", "a,2"]), "Commas in match_key must not break GROUP_CONCAT")

        let dzAlbums = store.albumsNeedingDeezerGenre(limit: 10)
        XCTAssertEqual(dzAlbums.count, 2)
        XCTAssertTrue(dzAlbums.contains { $0.artist == "AC/DC" && $0.matchKeys.count == 2 })

        let mbArtists = store.artistsNeedingMBGenres(limit: 10)
        XCTAssertEqual(mbArtists.map(\.artist), ["Artist B"])
        XCTAssertEqual(mbArtists.first?.matchKeys, ["b,1"])
    }

    // MARK: - AI Upgrades (Wave 2C)

    func testSmartCandidateLimitTightensDefaultAndHonorsOverride() {
        let cfg = LLMConfig(provider: .gemini, baseURL: "", model: "gemini-2.5-flash", apiKey: "k")
        XCTAssertEqual(MixSelection.smartCandidateLimit(config: cfg, requested: 2000), MixSelection.defaultSmartCandidates)
        XCTAssertEqual(MixSelection.smartCandidateLimit(config: cfg, requested: nil), MixSelection.defaultSmartCandidates)
        XCTAssertEqual(MixSelection.smartCandidateLimit(config: cfg, requested: 600), 600)
    }

    func testRadioEngineAcceptsMultiPrototypeTasteIslands() {
        let t1 = DatabaseManager.SonicTrack(id: "t1", title: "Seed", artist: "A", album: "Al", imageKey: nil, matchKey: "m1", bpm: 120, camelot: "8A", rmsEnergy: 0.5, tags: [], embedding: [1, 0, 0, 0])
        let t2 = DatabaseManager.SonicTrack(id: "t2", title: "JazzPocket", artist: "B", album: "Bl", imageKey: nil, matchKey: "m2", bpm: 120, camelot: "8A", rmsEnergy: 0.5, tags: [], embedding: [0.8, 0.6, 0, 0])
        let t3 = DatabaseManager.SonicTrack(id: "t3", title: "Other", artist: "C", album: "Cl", imageKey: nil, matchKey: "m3", bpm: 120, camelot: "8A", rmsEnergy: 0.5, tags: [], embedding: [0.8, -0.6, 0, 0])
        let idx = VectorIndex(tracks: [t1, t2, t3])!
        let ranked = RadioEngine.rank(
            seeds: [t1],
            library: [t1, t2, t3],
            index: idx,
            options: .init(adventurousness: 0.2, poolLimit: 10, sequence: false, scalarCoherence: 0),
            context: .init(tastePrototypes: [[0, 1, 0, 0]])
        )
        XCTAssertEqual(ranked.first?.track.id, "t2", "Track matching the listener's taste island should rank first")
    }

    func testTasteModelDaypartBonusesAndDJHostPrefetch() async throws {
        let dir = NSTemporaryDirectory() + "wave2-ai-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }

        let db = try DatabaseManager(url: URL(fileURLWithPath: dir).appendingPathComponent("library.db"))
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        let morningDate = Calendar.current.date(bySettingHour: 8, minute: 30, second: 0, of: yesterday)!
        let ts = Int(morningDate.timeIntervalSince1970)
        try await db.pool.write { wdb in
            try wdb.execute(sql: "INSERT INTO tracks (id, title, artist, album, match_key) VALUES ('plex::m1', 'Sun', 'Dawn', 'AM', 'mk1')")
            try wdb.execute(sql: "INSERT INTO tracks (id, title, artist, album, match_key) VALUES ('plex::a1', 'Noon', 'Zenith', 'PM', 'mk2')")
            for i in 0..<66 {
                try wdb.execute(sql: """
                    INSERT INTO roon_play_events (started_at, zone, artist, title, album, length_s, played_s, outcome, track_id)
                    VALUES (?, 'Living', 'Zenith', 'Noon', 'PM', 200, 200, 'completed', 'plex::a1')
                """, arguments: [ts + 6 * 3600 - i * 86_400])
            }
            for i in 0..<22 {
                try wdb.execute(sql: """
                    INSERT INTO roon_play_events (started_at, zone, artist, title, album, length_s, played_s, outcome, track_id)
                    VALUES (?, 'Living', 'Dawn', 'Sun', 'AM', 200, 200, 'completed', 'plex::m1')
                """, arguments: [ts - i * 86_400])
            }
        }
        let taste = TasteModelV2()
        let morningBonuses = await taste.daypartBonuses(database: db, hour: 9)
        XCTAssertEqual(morningBonuses["plex::m1"] ?? 0, 1.0, accuracy: 0.001)
        XCTAssertNil(morningBonuses["plex::a1"])
        let nightBonuses = await taste.daypartBonuses(database: db, hour: 23)
        XCTAssertTrue(nightBonuses.isEmpty)

        // DJHost.prefetch populates the cache without crashing or duplicating work.
        let host = DJHost(ask: { _, _ in nil }, fetchContext: DJHost.noContext)
        let meta = UnifiedTrackMeta(id: "plex::m1", title: "Sun", artist: "Dawn", album: "AM")
        await host.prefetch(for: meta, style: .facts, dutch: false, database: db)
        let cached = await host.line(for: meta, after: nil, style: .facts, dutch: false, database: db)
        XCTAssertNotNil(cached)
    }
}
