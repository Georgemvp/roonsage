import AudioAnalysis
import Foundation
@testable import RoonSageCore
import XCTest

final class SoulSyncFeaturesTests: XCTestCase {

    private func makeRouter() async throws -> (UnifiedAPIRouter, DatabaseManager) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rs-ss-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let db = try DatabaseManager(url: dir.appendingPathComponent("test.db"))
        return (UnifiedAPIRouter(database: db, plexClient: { nil }), db)
    }

    private func call(_ router: UnifiedAPIRouter, _ method: String, _ target: String, body: Any? = nil) async throws -> (String, [String: Any]) {
        let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
        let data = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data()
        let res = await router.handle(method: method, path: path, target: target, body: data)
        let (status, respData, _) = try XCTUnwrap(res, "No handler for \(method) \(target)")
        let obj = (try? JSONSerialization.jsonObject(with: respData)) as? [String: Any] ?? [:]
        return (status, obj)
    }

    func testHolidayFilterWrapAroundAndDetection() {
        let fmt = ISO8601DateFormatter()
        let july = fmt.date(from: "2026-07-15T12:00:00Z")!
        let dec = fmt.date(from: "2026-12-20T12:00:00Z")!
        let janEarly = fmt.date(from: "2026-01-03T12:00:00Z")!

        XCTAssertFalse(HolidayFilter.isInSeason(date: july, start: "11-15", end: "01-06", timeZone: TimeZone(secondsFromGMT: 0)!))
        XCTAssertTrue(HolidayFilter.isInSeason(date: dec, start: "11-15", end: "01-06", timeZone: TimeZone(secondsFromGMT: 0)!))
        XCTAssertTrue(HolidayFilter.isInSeason(date: janEarly, start: "11-15", end: "01-06", timeZone: TimeZone(secondsFromGMT: 0)!))

        XCTAssertTrue(HolidayFilter.looksLikeHoliday(title: "Jingle Bells", album: "Winter Hits", genres: []))
        XCTAssertTrue(HolidayFilter.looksLikeHoliday(title: "Track 1", album: "Album", genres: ["Christmas"]))
        XCTAssertFalse(HolidayFilter.looksLikeHoliday(title: "So What", album: "Kind of Blue", genres: ["Jazz"]))
        XCTAssertTrue(HolidayFilter.promptAsksForHoliday("gezellige kerstmuziek"))
        XCTAssertFalse(HolidayFilter.promptAsksForHoliday("late night ambient jazz"))
    }

    func testAdventurousnessDialAdjustShares() {
        let base = ["heard": 0.35, "artist": 0.45, "new": 0.20]
        let same = ListenerBalance.adjustShares(base, adventurousness: 0.5)
        XCTAssertEqual(same["new"] ?? 0, 0.20, accuracy: 0.001)

        let safe = ListenerBalance.adjustShares(base, adventurousness: 0.0)
        XCTAssertGreaterThan(safe["heard"] ?? 0, 0.60)
        XCTAssertLessThan(safe["new"] ?? 1, 0.15)

        let bold = ListenerBalance.adjustShares(base, adventurousness: 1.0)
        XCTAssertGreaterThan(bold["new"] ?? 0, 0.55)
        XCTAssertLessThan(bold["heard"] ?? 1, 0.15)
        XCTAssertEqual(bold.values.reduce(0, +), 1.0, accuracy: 0.001)
    }

    func testTasteExclusionsAndHistoryImportAndYearInReview() async throws {
        let (router, db) = try await makeRouter()

        // Import Spotify-style plays
        let (impStatus, impBody) = try await call(router, "POST", "/api/history/import", body: [
            "source": "spotify",
            "include_in_stats": true,
            "plays": [
                ["title": "Blue in Green", "artist": "Miles Davis", "album": "Kind of Blue", "played_at": "2026-05-01T20:00:00Z"],
                ["title": "Blue in Green", "artist": "Miles Davis", "album": "Kind of Blue", "played_at": "2026-05-01T20:00:00Z"], // dup
                ["title": "Lullaby", "artist": "Sleep Sound", "album": "Rain", "played_at": "2026-05-02T23:00:00Z"],
            ],
        ])
        XCTAssertTrue(impStatus.hasPrefix("200"))
        XCTAssertEqual(impBody["inserted"] as? Int, 2)

        // Exclude Sleep Sound from taste
        let (exStatus, _) = try await call(router, "POST", "/api/taste/exclusions", body: [
            "kind": "artist", "value": "Sleep Sound", "label": "Sleep Sound",
        ])
        XCTAssertTrue(exStatus.hasPrefix("201"))

        let forTaste = await db.combinedListenHistory(since: 0, respectExclusions: true)
        XCTAssertEqual(forTaste.count, 1)
        XCTAssertEqual(forTaste.first?.artist, "Miles Davis")

        // Stats (Year in Review) still count all plays
        let (_, yrBody) = try await call(router, "GET", "/api/year-in-review?year=2026")
        XCTAssertEqual(yrBody["total_plays"] as? Int, 2)

        // Delete import cleanly
        let (_, delBody) = try await call(router, "DELETE", "/api/history/import/spotify")
        XCTAssertEqual(delBody["deleted"] as? Int, 2)
    }

    func testSmartPlaylistsActivityAndHealthInboxRoutes() async throws {
        let (router, db) = try await makeRouter()

        // Lyric offset round-trip
        _ = try await call(router, "PUT", "/api/lyrics/offset", body: ["key": "local::abc", "offset_ms": 400])
        let (_, offBody) = try await call(router, "GET", "/api/lyrics/offset?key=local::abc")
        XCTAssertEqual(offBody["offset_ms"] as? Int, 400)

        // Smart playlist CRUD
        let (spSt, spBody) = try await call(router, "POST", "/api/smart-playlists", body: [
            "name": "Late Jazz",
            "rules": ["genres": ["Jazz"], "bpm_min": 70, "bpm_max": 120],
        ])
        XCTAssertTrue(spSt.hasPrefix("201"))
        let spID = try XCTUnwrap(spBody["id"] as? String)
        let (_, spList) = try await call(router, "GET", "/api/smart-playlists")
        XCTAssertEqual((spList["playlists"] as? [[String: Any]])?.count, 1)
        _ = try await call(router, "DELETE", "/api/smart-playlists/\(spID)")

        // ProviderGate outage pause + resume via /api/activity
        await ProviderGate.shared.recordFailure(for: "discogs", error: "429")
        await ProviderGate.shared.recordFailure(for: "discogs", error: "429")
        await ProviderGate.shared.recordFailure(for: "discogs", error: "429")
        let (_, actBody) = try await call(router, "GET", "/api/activity")
        let provs = try XCTUnwrap(actBody["providers"] as? [[String: Any]])
        let discogs = try XCTUnwrap(provs.first { ($0["provider"] as? String) == "discogs" })
        XCTAssertEqual(discogs["available"] as? Bool, false)
        _ = try await call(router, "POST", "/api/providers/resume", body: ["provider": "discogs"])
        let statusAfter = await ProviderGate.shared.status(for: "discogs")
        XCTAssertTrue(statusAfter.isAvailable)

        // Health inbox & artist profile
        let (hiSt, hiBody) = try await call(router, "GET", "/api/analyzer/health-inbox")
        XCTAssertTrue(hiSt.hasPrefix("200"))
        XCTAssertEqual(hiBody["score"] as? Int, 100)

        try await db.logListen(title: "Nardis", artist: "Bill Evans", album: "Explorations", zoneID: "z1", zoneName: "Living Room")
        let (_, apBody) = try await call(router, "GET", "/api/artist/profile?name=Bill%20Evans")
        XCTAssertEqual(apBody["total_plays"] as? Int, 1)
        XCTAssertEqual(apBody["rank"] as? Int, 1)
    }

    /// Every tap on a scene is another draw, and never two versions of one song.
    func testSceneMixIsRandomAndHasEverySongOnce() async throws {
        let (router, db) = try await makeRouter()
        try await db.pool.write { d in
            for i in 0..<120 {
                for (copy, title) in ["Song \(i)", "Song \(i) (2012 Remaster)", "Song \(i) - Single Version"].enumerated() {
                    let id = "plex::\(i)-\(copy)", key = "mk-\(i)-\(copy)"
                    try d.execute(sql: """
                        INSERT INTO tracks (id, title, artist, album, album_key, year, is_live, match_key, source)
                        VALUES (?, ?, ?, ?, ?, 1987, 0, ?, 'plex')
                        """, arguments: [id, title, "Artist \(i % 30)", "Album \(copy)", "plex::a\(copy)", key])
                    try d.execute(sql: "INSERT INTO track_audio_features (match_key, bpm, camelot, energy) VALUES (?, 120, '8A', 0.9)", arguments: [key])
                    try d.execute(sql: "INSERT INTO track_genres (track_id, genre) VALUES (?, 'Pop')", arguments: [id])
                }
            }
        }
        let (_, cards) = try await call(router, "GET", "/api/sonic/scenes")
        let card = try XCTUnwrap((cards["scenes"] as? [[String: Any]])?.first)
        XCTAssertEqual(card["track_count"] as? Int, 120, "three versions count as one song")
        let id = try XCTUnwrap(card["id"] as? String)

        var draws: [[String]] = []
        for _ in 0..<3 {
            let (status, mix) = try await call(router, "POST", "/api/sonic/scenes/mix", body: ["id": id])
            XCTAssertEqual(status, "200 OK")
            let tracks = try XCTUnwrap(mix["tracks"] as? [[String: Any]])
            let songs = tracks.map { VarietyEngine.songKey(artist: $0["artist"] as? String ?? "", title: $0["title"] as? String ?? "") }
            XCTAssertEqual(songs.count, 25)
            XCTAssertEqual(Set(songs).count, 25)
            XCTAssertLessThanOrEqual(Dictionary(grouping: tracks) { $0["artist"] as? String ?? "" }.values.map(\.count).max() ?? 0, 2)
            draws.append(songs)
        }
        XCTAssertEqual(Set(draws).count, 3)
        let (unknown, _) = try await call(router, "POST", "/api/sonic/scenes/mix", body: ["id": "nope"])
        XCTAssertEqual(unknown, "404 Not Found")

        // A list that is put together elsewhere loses its doubles when it is played or shown.
        let bad = ["Bad (2012 Remaster)", "Bad", "Beat It"].map { UnifiedTrackMeta(id: $0, title: $0, artist: "Michael Jackson") }
        XCTAssertEqual(VarietyEngine.distinctSongs(bad).map(\.id), ["Bad (2012 Remaster)", "Beat It"])
    }

    func testAppleIntelligenceRoutesThemesArtistFallbackAndConfigFlag() async throws {
        let (router, db) = try await makeRouter()
        try await db.pool.write { d in
            try d.execute(sql: """
                INSERT INTO tracks (id, title, artist, album, album_key, year, is_live, match_key, source)
                VALUES ('plex::1', 'Yellow', 'Coldplay', 'Parachutes', 'plex::a1', 2000, 0, 'mk-1', 'plex'),
                       ('plex::2', 'Supermassive', 'Muse', 'Black Holes', 'plex::a2', 2006, 0, 'mk-2', 'plex')
                """)
            try d.execute(sql: """
                INSERT INTO song_enrichment (song_key, artist_name, song_title, genius_recording_location, genius_producers_json)
                VALUES ('coldplay|yellow', 'Coldplay', 'Yellow', 'Rockfield Studios, Wales', '["Ken Nelson"]'),
                       ('muse|supermassive', 'Muse', 'Supermassive', 'Rockfield Studios, Wales', '["Rich Costey"]')
                """)
        }
        await db.upsertTrackLyricTheme(TrackLyricTheme(
            matchKey: "mk-1", themes: ["verlangen", "toewijding"], mood: "warm",
            summaryNL: "Gaat over onvoorwaardelijke toewijding.", summaryEN: "About unconditional devotion."
        ))
        await db.saveEnrichmentEditorial(
            entityType: "dj_artist",
            entityKey: TrackIdentity.normalisedPrimaryArtist("Coldplay"),
            kind: "nl",
            editorial: Editorial(body: "Coldplay is een Britse rockband die in 1997 in Londen werd opgericht.", source: "Wikipedia")
        )

        let (_, cfgBody) = try await call(router, "GET", "/api/config")
        XCTAssertNotNil(cfgBody["apple_intelligence_available"] as? Bool)

        let (_, topBody) = try await call(router, "GET", "/api/lyric-themes/top?limit=10")
        let topThemes = try XCTUnwrap(topBody["themes"] as? [[String: Any]])
        XCTAssertEqual(topThemes.first?["count"] as? Int, 1)
        XCTAssertTrue(topThemes.contains { ($0["theme"] as? String) == "verlangen" })

        let searchRes = await router.handle(method: "GET", path: "/api/library/search", target: "/api/library/search?theme=toewijding&limit=10", body: Data())
        let (_, searchData, _) = try XCTUnwrap(searchRes)
        let searchArr = try XCTUnwrap(try? JSONSerialization.jsonObject(with: searchData) as? [[String: Any]])
        XCTAssertEqual(searchArr.map { $0["title"] as? String }, ["Yellow"])

        let (_, profBody) = try await call(router, "GET", "/api/artist/profile?name=Coldplay&lang=nl")
        let enr = try XCTUnwrap(profBody["enrichment"] as? [String: Any])
        XCTAssertTrue((enr["bio"] as? String)?.contains("Britse rockband") ?? false)
        let themes = try XCTUnwrap(profBody["lyric_themes"] as? [[String: Any]])
        XCTAssertTrue(themes.contains { ($0["theme"] as? String) == "verlangen" })
        let conns = try XCTUnwrap(profBody["cross_connections"] as? [[String: Any]])
        XCTAssertTrue(conns.contains { ($0["name"] as? String) == "Rockfield Studios" && (($0["artists"] as? [String])?.contains("Muse") ?? false) })

        let (yrStatus, yrBody) = try await call(router, "GET", "/api/year-in-review/story?year=2026&lang=nl")
        XCTAssertEqual(yrStatus, "200 OK")
        XCTAssertEqual(yrBody["available"] as? Bool, false)
    }
}
