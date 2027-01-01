import AudioAnalysis
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// SoulSync-inspired routes: taste exclusions, artist personal profile, universal link resolver,
/// SoulSync wishlist bridge, Listening Room nerds/offset/translate, sonic scenes, smart playlists,
/// Year in Review, global activity + provider outage pauses, history import, library health inbox,
/// and optional concerts/music news.
extension UnifiedAPIRouter {

    private static let newsFeeds: [(source: String, url: String)] = [
        ("Pitchfork", "https://pitchfork.com/feed/feed-news/rss"),
        ("Stereogum", "https://www.stereogum.com/feed/"),
        ("NME", "https://www.nme.com/news/music/feed"),
        ("Resident Advisor", "https://ra.co/xml/news.xml"),
    ]

    func handleSoulSyncFeatureRoutes(method: String, path: String, query: [String: String], body: Data) async -> (String, Data, String)? {
        // 1. Taste Exclusions
        if path == "/api/taste/exclusions" {
            if method == "GET" {
                let items = await database.listTasteExclusions()
                return Self.encodableResponse(["exclusions": items])
            }
            if method == "POST" {
                let d = Self.parseJSONBody(body)
                let kind = (d["kind"] as? String ?? "").lowercased()
                let value = (d["value"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let label = (d["label"] as? String ?? value).trimmingCharacters(in: .whitespacesAndNewlines)
                guard ["track", "artist", "schedule"].contains(kind), !value.isEmpty else {
                    return Self.errorResponse("400 Bad Request", "kind (track|artist|schedule) and value required")
                }
                do {
                    let rec = try await database.addTasteExclusion(kind: kind, value: value, label: label)
                    await forgetListens()
                    return Self.encodableResponse(rec, status: "201 Created")
                } catch {
                    return Self.errorResponse("500 Internal Server Error", error.localizedDescription)
                }
            }
        }
        if method == "DELETE", path.hasPrefix("/api/taste/exclusions/") {
            let rawID = String(path.dropFirst("/api/taste/exclusions/".count))
            let id = rawID.removingPercentEncoding ?? rawID
            return await Self.deleted(["id": id]) {
                try await database.deleteTasteExclusion(id: id)
                await forgetListens()
            }
        }

        // 2. Artist Personal Profile ("Jij & deze artiest") & AI Portrait
        if method == "GET", path == "/api/artist/profile" {
            let name = (query["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return Self.errorResponse("400 Bad Request", "name required") }
            let dutch = Self.resolveDutch(query)
            var profile = await artistProfile(name)
            if var enr = profile["enrichment"] as? [String: Any] {
                if dutch, let country = enr["country"] as? String, !country.isEmpty {
                    enr["country"] = EnrichedFactBundle.translatePlace(country, dutch: true)
                }
                if dutch, let bio = enr["bio"] as? String, bio.count > 20, !EditorialTranslator.isDutch(bio) {
                    await EditorialTranslator.shared.beginInteractive()
                    let translated = await EditorialTranslator.shared.translateToDutch(
                        bio, database: database, allowCloudFallback: false
                    )
                    await EditorialTranslator.shared.endInteractive()
                    if let translated {
                        enr["bio"] = translated
                        enr["bio_translated"] = true
                    }
                }
                profile["enrichment"] = enr
            }
            return Self.jsonResponse(profile)
        }
        if method == "GET", path == "/api/artist/story" {
            let name = (query["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return Self.errorResponse("400 Bad Request", "name required") }
            let dutch = Self.resolveDutch(query)
            let refresh = query["refresh"] == "1" || query["refresh"] == "true"
            let profile = await artistProfile(name)
            let enr = profile["enrichment"] as? [String: Any] ?? [:]
            let topTracks = (profile["top_tracks"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String }
            let themes = (profile["lyric_themes"] as? [[String: Any]] ?? []).compactMap { $0["theme"] as? String }
            let conns = (profile["cross_connections"] as? [[String: Any]] ?? []).compactMap { c -> String? in
                guard let cn = c["name"] as? String, let arts = c["artists"] as? [String], !arts.isEmpty else { return nil }
                return "\(cn): \(arts.prefix(3).joined(separator: ", "))"
            }
            let input = ArtistPortraitInput(
                name: name,
                totalPlays: profile["total_plays"] as? Int ?? 0,
                rank: profile["rank"] as? Int,
                totalArtists: profile["total_artists"] as? Int ?? 0,
                firstPlayed: (profile["first_played"] as? String).map { String($0.prefix(10)) },
                lastPlayed: (profile["last_played"] as? String).map { String($0.prefix(10)) },
                albumCount: (profile["albums"] as? [[String: Any]])?.count ?? 0,
                topTracks: topTracks,
                bioExcerpt: enr["bio"] as? String ?? "",
                lyricThemes: themes,
                connections: conns
            )
            guard let story = await EditorialTranslator.shared.artistPortrait(
                for: input, dutch: dutch, refresh: refresh, database: database
            ) else {
                return Self.jsonResponse(["available": false])
            }
            return Self.jsonResponse([
                "available": true,
                "tagline": story.tagline,
                "portrait": story.portrait,
                "source": story.source,
            ])
        }

        // 3. Universal Music Link Resolver (Odesli/song.link + direct catalog fallback)
        if method == "POST", path == "/api/links/resolve" {
            let d = Self.parseJSONBody(body)
            let rawURL = (d["url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsed = URL(string: rawURL), let scheme = parsed.scheme?.lowercased(),
                  ["http", "https"].contains(scheme), parsed.host != nil else {
                return Self.errorResponse("400 Bad Request", "Valid music URL required")
            }
            return await resolveMusicLink(rawURL, parsed: parsed)
        }

        // 4. SoulSync Wishlist Bridge (user-configured URL + Keychain API key)
        if method == "POST", path == "/api/soulsync/wishlist" {
            let d = Self.parseJSONBody(body)
            let artist = (d["artist"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let album = (d["album"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (d["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let kind = (d["kind"] as? String ?? (album.isEmpty ? "artist" : "album"))
            guard !artist.isEmpty else { return Self.errorResponse("400 Bad Request", "artist required") }
            return await sendToSoulSyncWishlist(artist: artist, album: album, title: title, kind: kind)
        }

        // 5. Listening Room Extras: Stats for Nerds, Lyric Offset, Lyric Translate
        if method == "GET", path == "/api/track/nerds" {
            let key = (query["key"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, let detail = await database.trackNerdsDetail(id: key) else {
                return Self.errorResponse("404 Not Found", ServerText.say("Dit nummer is niet gevonden.", "This track was not found."))
            }
            return Self.jsonResponse(detail)
        }
        if path == "/api/lyrics/offset" {
            if method == "GET" {
                let key = (query["key"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty else { return Self.jsonResponse(["offset_ms": 0]) }
                return Self.jsonResponse(["key": key, "offset_ms": await database.lyricOffsetMs(trackKey: key)])
            }
            if method == "PUT" || method == "POST" {
                let d = Self.parseJSONBody(body)
                let key = (d["key"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let offset = (d["offset_ms"] as? NSNumber)?.intValue ?? 0
                guard !key.isEmpty else { return Self.errorResponse("400 Bad Request", "key required") }
                try? await database.saveLyricOffsetMs(trackKey: key, offsetMs: offset)
                return Self.jsonResponse(["ok": true, "key": key, "offset_ms": await database.lyricOffsetMs(trackKey: key)])
            }
        }
        if method == "POST", path == "/api/lyrics/translate" {
            return await translateLyrics(Self.parseJSONBody(body))
        }

        // 6. Sounds of Your Library (Sonic Scenes) & Lyric Themes
        if method == "GET", path == "/api/sonic/scenes" {
            let dutch = Self.resolveDutch(query)
            let scenes = await sonicScenes()
            var uncached: [SceneCopyInput] = []
            var out: [[String: Any]] = []
            for sc in scenes {
                let copy = await EditorialTranslator.shared.cachedSceneCopy(
                    sceneID: sc.id, bpm: sc.bpm, dutch: dutch, database: database
                )
                if copy == nil {
                    uncached.append(SceneCopyInput(
                        id: sc.id,
                        primaryGenre: sc.primaryGenre,
                        bpm: sc.bpm,
                        energy: sc.energy,
                        trackCount: sc.trackIDs.count,
                        sampleArtists: sc.sampleArtists
                    ))
                }
                out.append([
                    "id": sc.id,
                    "title": copy?.title ?? sc.title,
                    "tagline": Self.orNull(copy?.tagline),
                    "ai_curated": copy != nil,
                    "ai_source": Self.orNull(copy?.source),
                    "subtitle": "\(sc.trackIDs.count) tracks · \(sc.bpm) bpm",
                    "track_count": sc.trackIDs.count,
                    "avg_bpm": sc.bpm,
                    "avg_energy": sc.energy,
                    "art_keys": sc.artKeys,
                ])
            }
            let pending = !uncached.isEmpty && EditorialTranslator.isAppleIntelligenceAvailable
            if pending {
                let db = database
                let batch = uncached
                Task.detached(priority: .utility) {
                    await EditorialTranslator.shared.warmSceneCopies(batch, dutch: dutch, database: db)
                }
            }
            return Self.jsonResponse(["scenes": out, "ai_pending": pending])
        }
        if method == "GET", path == "/api/lyric-themes/top" {
            let limit = min(40, max(1, Int(query["limit"] ?? "18") ?? 18))
            let db = database
            let top = await cache.value("lyric-themes", seconds: 900, stale: 86_400) {
                await db.topLyricThemes(limit: 40).map { ThemeCount(theme: $0.theme, count: $0.count) }
            }.prefix(limit)
            let counts = await database.lyricThemeCounts()
            return Self.jsonResponse([
                "themes": top.map { ["theme": $0.theme, "count": $0.count] as [String: Any] },
                "total_analyzed": counts.enriched,
                "total_lyrics": counts.total,
                "apple_intelligence_available": EditorialTranslator.isAppleIntelligenceAvailable,
            ])
        }
        if method == "POST", path == "/api/sonic/scenes/mix" {
            let id = Self.parseJSONBody(body)["id"] as? String ?? ""
            let tracks = await sceneMix(id)
            guard !tracks.isEmpty else { return Self.errorResponse("404 Not Found", ServerText.say("Deze sfeer bestaat niet.", "This scene does not exist.")) }
            return Self.jsonResponse(["tracks": tracks.map(Self.trackDict)])
        }

        // 7. Web Smart Playlists
        if path == "/api/smart-playlists/preview", method == "POST" {
            let rules = Self.parseJSONBody(body)
            let res = await database.previewWebSmartPlaylist(rules)
            return Self.jsonResponse([
                "total": res.total,
                "tracks": res.tracks.map(Self.trackDict),
            ])
        }
        if path == "/api/smart-playlists" {
            if method == "GET" {
                return Self.jsonResponse(["playlists": await database.listWebSmartPlaylists()])
            }
            if method == "POST" {
                let d = Self.parseJSONBody(body)
                let name = (d["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return Self.errorResponse("400 Bad Request", "name required") }
                let rulesObj = d["rules"] ?? [String: Any]()
                let rulesJSON = (try? JSONSerialization.data(withJSONObject: rulesObj)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                do {
                    let saved = try await database.saveWebSmartPlaylist(id: d["id"] as? String, name: name, rulesJSON: rulesJSON)
                    return Self.jsonResponse(saved, status: "201 Created")
                } catch {
                    return Self.errorResponse("500 Internal Server Error", error.localizedDescription)
                }
            }
        }
        if method == "DELETE", path.hasPrefix("/api/smart-playlists/") {
            let id = String(path.dropFirst("/api/smart-playlists/".count))
            return await Self.deleted { try await database.deleteWebSmartPlaylist(id: id) }
        }

        // 8. Year in Review ("Jouw Jaar") & AI Listening Stories
        if method == "GET", path == "/api/year-in-review" {
            let curYear = Calendar(identifier: .gregorian).component(.year, from: Date())
            let year = query["year"].flatMap(Int.init) ?? curYear
            return Self.jsonResponse(await yearReview(year))
        }
        if method == "GET", path == "/api/year-in-review/story" {
            let curYear = Calendar(identifier: .gregorian).component(.year, from: Date())
            let year = query["year"].flatMap(Int.init) ?? curYear
            let dutch = Self.resolveDutch(query)
            let refresh = query["refresh"] == "1" || query["refresh"] == "true"
            let review = await yearReview(year)
            let totalPlays = review["total_plays"] as? Int ?? 0
            guard totalPlays > 0 else { return Self.jsonResponse(["available": false]) }
            let biggestDay: (date: String, count: Int)? = (review["biggest_day"] as? [String: Any]).flatMap { d in
                guard let date = d["date"] as? String, let count = d["count"] as? Int else { return nil }
                return (date, count)
            }
            let topArtists = (review["top_artists"] as? [[String: Any]] ?? []).compactMap { a -> YearStoryInput.CountItem? in
                guard let n = a["artist"] as? String, let c = a["plays"] as? Int else { return nil }
                return YearStoryInput.CountItem(name: n, plays: c)
            }
            let topTracks = (review["top_tracks"] as? [[String: Any]] ?? []).compactMap { tr -> YearStoryInput.TrackItem? in
                guard let t = tr["title"] as? String, let a = tr["artist"] as? String, let c = tr["plays"] as? Int else { return nil }
                return YearStoryInput.TrackItem(title: t, artist: a, plays: c)
            }
            let topGenres = (review["top_genres"] as? [[String: Any]] ?? []).compactMap { g -> YearStoryInput.CountItem? in
                guard let n = g["genre"] as? String, let c = g["plays"] as? Int else { return nil }
                return YearStoryInput.CountItem(name: n, plays: c)
            }
            let input = YearStoryInput(
                year: year,
                totalPlays: totalPlays,
                hours: Int((Double(review["estimated_minutes"] as? Int ?? 0) / 60.0).rounded()),
                distinctArtists: review["distinct_artists"] as? Int ?? 0,
                distinctTracks: review["distinct_tracks"] as? Int ?? 0,
                longestStreak: review["longest_streak"] as? Int ?? 0,
                peakHour: review["peak_hour"] as? Int ?? 20,
                biggestDay: biggestDay,
                topArtists: topArtists,
                topTracks: topTracks,
                topGenres: topGenres
            )
            guard let story = await EditorialTranslator.shared.yearStory(
                for: input, dutch: dutch, refresh: refresh, database: database
            ) else {
                return Self.jsonResponse(["available": false])
            }
            return Self.jsonResponse([
                "available": true,
                "year": year,
                "persona": story.persona,
                "headline": story.headline,
                "paragraphs": story.paragraphs,
                "highlight": story.highlight,
                "source": story.source,
            ])
        }
        if method == "GET", path == "/api/taste/story" {
            let dutch = Self.resolveDutch(query)
            let refresh = query["refresh"] == "1" || query["refresh"] == "true"
            let prof = await profile()
            let hist = await history()
            let status = await tasteModel.status(database: database)
            let weights = (status["weights"] as? [String: Double]) ?? [:]
            let pos = weights.filter { $0.value > 0.05 }.sorted { $0.value > $1.value }.prefix(4).map(\.key)
            let neg = weights.filter { $0.value < -0.05 }.sorted { $0.value < $1.value }.prefix(3).map(\.key)
            let input = TastePortraitInput(
                favourites: prof.favourites,
                lately: prof.lately,
                topGenres: prof.genres,
                eras: prof.years,
                familiarShare: hist.ownMix["heard"] ?? 0,
                artistShare: hist.ownMix["artist"] ?? 0,
                discoveryShare: hist.ownMix["new"] ?? 0,
                topPositiveSignals: Array(pos),
                topNegativeSignals: Array(neg)
            )
            guard let portrait = await EditorialTranslator.shared.tastePortrait(
                for: input, dutch: dutch, refresh: refresh, database: database
            ) else {
                return Self.jsonResponse(["available": false])
            }
            return Self.jsonResponse([
                "available": true,
                "headline": portrait.headline,
                "summary": portrait.summary,
                "source": portrait.source,
            ])
        }

        // 9. Global Activity & Provider Outage Pauses
        if method == "GET", path == "/api/activity" {
            let iso = DatabaseManager.isoFormatter
            let tasks = await TaskScheduler.shared.info().map { t in
                [
                    "name": t.name,
                    "running": t.isRunning,
                    "last_status": Self.orNull(t.lastStatus),
                    "last_run_at": Self.orNull(t.lastExecution.map { iso.string(from: $0) }),
                    "next_run_at": Self.orNull(t.nextExecution.map { iso.string(from: $0) }),
                    "run_count": t.runCount,
                ] as [String: Any]
            }
            let enrich = await LibraryEnricherStatus.shared.snapshot()
            let providers = await ProviderGate.shared.allStatuses().map { p in
                [
                    "provider": p.provider,
                    "available": p.isAvailable,
                    "consecutive_failures": p.consecutiveFailures,
                    "disabled_until": Self.orNull(p.disabledUntil.map { iso.string(from: $0) }),
                    "last_error": Self.orNull(p.lastError),
                ] as [String: Any]
            }
            let runs = runLog.read(kind: "runs", limit: 10).map { r -> [String: Any] in
                [
                    "title": r["title"] ?? r["prompt"] ?? "Mix",
                    "at": r["at"] ?? r["started_at"] ?? NSNull(),
                    "ok": r["ok"] ?? (r["error"] == nil),
                    "error": Self.orNull(r["error"] as? String),
                ]
            }
            return Self.jsonResponse([
                "tasks": tasks,
                "enrichment": [
                    "running": enrich.running,
                    "current_target": Self.orNull(enrich.currentTarget),
                    "session_completed": enrich.sessionCompleted,
                    "last_error": Self.orNull(enrich.lastError),
                ] as [String: Any],
                "providers": providers,
                "recent_runs": runs,
            ])
        }
        if method == "POST", path == "/api/providers/resume" {
            let d = Self.parseJSONBody(body)
            let prov = (d["provider"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            await ProviderGate.shared.reset(for: prov?.isEmpty == false ? prov : nil)
            return Self.jsonResponse(["ok": true, "provider": Self.orNull(prov)])
        }
        if method == "POST", path == "/api/activity/retry" {
            let d = Self.parseJSONBody(body)
            let task = (d["task"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !task.isEmpty else { return Self.errorResponse("400 Bad Request", "task required") }
            let started = await TaskScheduler.shared.runNow(task)
            return Self.jsonResponse(["ok": true, "started": started, "task": task])
        }

        // 10. History Imports (Spotify / YouTube Music)
        if method == "GET", path == "/api/history/imports" {
            return Self.jsonResponse(["imports": await database.listImportedListenSources()])
        }
        if method == "POST", path == "/api/history/import" {
            let d = Self.parseJSONBody(body)
            let source = (d["source"] as? String ?? "spotify").lowercased()
            let includeInStats = (d["include_in_stats"] as? Bool) ?? true
            guard let rawPlays = d["plays"] as? [[String: Any]], !rawPlays.isEmpty else {
                return Self.errorResponse("400 Bad Request", "plays array required")
            }
            let plays = rawPlays.prefix(5000).compactMap { row -> DatabaseManager.ImportedListenRow? in
                guard let title = row["title"] as? String, !title.isEmpty,
                      let artist = row["artist"] as? String, !artist.isEmpty,
                      let at = row["played_at"] as? String, !at.isEmpty else { return nil }
                return DatabaseManager.ImportedListenRow(title: title, artist: artist, album: row["album"] as? String, playedAt: at)
            }
            do {
                let inserted = try await database.importListens(source: source, includeInStats: includeInStats, plays: plays)
                await forgetListens()
                return Self.jsonResponse(["ok": true, "source": source, "received": plays.count, "inserted": inserted])
            } catch {
                return Self.errorResponse("500 Internal Server Error", error.localizedDescription)
            }
        }
        if method == "DELETE", path.hasPrefix("/api/history/import/") {
            let src = String(path.dropFirst("/api/history/import/".count))
            do {
                let deleted = try await database.deleteImportedListens(source: src)
                await forgetListens()
                return Self.jsonResponse(["deleted": deleted, "source": src])
            } catch { return Self.errorResponse("500 Internal Server Error", error.localizedDescription) }
        }

        // 11. Library Health Inbox
        if method == "GET", path == "/api/analyzer/health-inbox" {
            // The count takes 0.2 s on a big library and the page asks on every visit: remember it for a minute,
            // and answer from the old one while a new one is made. A fix that was started clears it.
            let db = self.database
            let data = await cache.value("health-inbox.\(LibraryMode.explicit?.rawValue ?? "-")", seconds: 60, stale: 600) {
                (try? JSONSerialization.data(withJSONObject: await db.libraryHealthInbox())) ?? Data("{}".utf8)
            }
            return ("200 OK", data, "application/json")
        }
        if method == "POST", path == "/api/analyzer/health-fix" {
            let d = Self.parseJSONBody(body)
            let action = (d["action"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard ["feature-sync", "original-years", "track-endings", "sound-map"].contains(action) else {
                return Self.errorResponse("400 Bad Request", "Unsupported health fix action")
            }
            let started = await TaskScheduler.shared.runNow(action)
            await cache.forget(prefix: "health-inbox.")
            return Self.jsonResponse(["ok": true, "action": action, "started": started])
        }

        // 12. Optional Concerts & Music News
        if method == "GET", path == "/api/discover/concerts" {
            let city = (UserDefaults.standard.string(forKey: "concerts_city") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !city.isEmpty else {
                return Self.jsonResponse(["configured": false, "city": "", "concerts": [] as [[String: Any]]])
            }
            let db = self.database
            let data = await cache.value("concerts_\(city.lowercased())", seconds: 21_600, stale: 86_400) {
                let items = await Self.fetchConcerts(city: city, database: db)
                return (try? JSONSerialization.data(withJSONObject: ["configured": true, "city": city, "concerts": items]))
                    ?? Data("{\"configured\":true,\"concerts\":[]}".utf8)
            }
            return ("200 OK", data, "application/json")
        }
        if method == "GET", path == "/api/discover/news" {
            let enabled = UserDefaults.standard.bool(forKey: "news_feeds_enabled")
            guard enabled else {
                return Self.jsonResponse(["enabled": false, "items": [] as [[String: Any]]])
            }
            let db = self.database
            let data = await cache.value("music_news_v1", seconds: 3600, stale: 21_600) {
                let items = await Self.fetchMusicNews(database: db)
                return (try? JSONSerialization.data(withJSONObject: ["enabled": true, "items": items]))
                    ?? Data("{\"enabled\":true,\"items\":[]}".utf8)
            }
            return ("200 OK", data, "application/json")
        }

        return nil
    }

    // MARK: - Helpers

    private func resolveMusicLink(_ rawURL: String, parsed: URL) async -> (String, Data, String) {
        var artist = "", title = "", album = "", kind = "track", source = parsed.host ?? "link"
        // Try Odesli / song.link API first (6s timeout)
        if var comps = URLComponents(string: "https://api.song.link/v1-alpha.1/links") {
            comps.queryItems = [URLQueryItem(name: "url", value: rawURL)]
            if let apiURL = comps.url {
                var req = URLRequest(url: apiURL, timeoutInterval: 6)
                req.setValue("RoonSage/3.14", forHTTPHeaderField: "User-Agent")
                if let (data, resp) = try? await URLSession.shared.data(for: req),
                   (resp as? HTTPURLResponse)?.statusCode == 200,
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let entities = obj["entitiesByUniqueId"] as? [String: [String: Any]] {
                    if let first = entities.values.first(where: { ($0["title"] as? String)?.isEmpty == false }) {
                        title = first["title"] as? String ?? ""
                        artist = first["artistName"] as? String ?? ""
                        kind = (first["type"] as? String) ?? "track"
                        source = (first["apiProvider"] as? String) ?? source
                    }
                }
            }
        }
        // Fallback: extract readable slug from URL path
        if title.isEmpty {
            let slug = parsed.lastPathComponent
                .replacingOccurrences(of: "-", with: " ")
                .replacingOccurrences(of: "_", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if slug.count > 2, slug.lowercased() != "track", slug.lowercased() != "album" {
                title = slug
            }
        }
        var matched: [UnifiedTrackMeta] = []
        if !artist.isEmpty && !title.isEmpty {
            if kind == "album" {
                matched = await database.albumTracks(artist: artist, album: title)
            } else if let hit = await database.libraryTrack(artist: artist, title: title) {
                matched = [hit]
            }
        }
        if matched.isEmpty && !title.isEmpty {
            let q = [artist, title].filter { !$0.isEmpty }.joined(separator: " ")
            matched = Array(await database.searchUnifiedTracks(q, limit: 8))
        }
        return Self.jsonResponse([
            "resolved": [
                "url": rawURL, "source": source, "kind": kind,
                "artist": artist, "title": title, "album": album,
            ] as [String: Any],
            "in_library": !matched.isEmpty,
            "matched_tracks": matched.prefix(8).map(Self.trackDict),
        ])
    }

    private func sendToSoulSyncWishlist(artist: String, album: String, title: String, kind: String) async -> (String, Data, String) {
        let baseRaw = (UserDefaults.standard.string(forKey: "soulsync_url") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !baseRaw.isEmpty, let baseURL = URL(string: baseRaw),
              let scheme = baseURL.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            return Self.errorResponse("400 Bad Request", ServerText.say("Vul eerst het SoulSync-adres in bij Instellingen.", "Enter the SoulSync address in Settings first."))
        }
        let mcpURL = baseRaw.hasSuffix("/mcp") ? baseRaw : "\(baseRaw.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/mcp"
        guard let url = URL(string: mcpURL) else {
            return Self.errorResponse("400 Bad Request", ServerText.say("Het SoulSync-adres klopt niet.", "The SoulSync address is not valid."))
        }
        let apiKey = KeychainStore.load(key: "soulsync_api_key") ?? ""
        var args: [String: Any] = ["artist": artist]
        if !album.isEmpty { args["album"] = album }
        if !title.isEmpty { args["title"] = title }
        args["type"] = kind
        let payload: [String: Any] = [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": "add_to_wishlist", "arguments": args],
        ]
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else {
                return Self.errorResponse("502 Bad Gateway", ServerText.say("SoulSync gaf een fout terug (\(code)).", "SoulSync returned an error (\(code))."))
            }
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
                return Self.errorResponse("502 Bad Gateway", msg)
            }
            return Self.jsonResponse(["ok": true, "artist": artist, "album": album])
        } catch {
            return Self.errorResponse("502 Bad Gateway", ServerText.say("SoulSync is niet bereikbaar.", "SoulSync cannot be reached."))
        }
    }

    private func translateLyrics(_ d: [String: Any]) async -> (String, Data, String) {
        let lines = Array(((d["lines"] as? [String]) ?? []).prefix(120))
        let targetLang = (d["target_lang"] as? String) == "nl" ? "Dutch" : "English"
        guard !lines.isEmpty else { return Self.errorResponse("400 Bad Request", "lines required") }

        let joined = lines.enumerated().map { "\($0.offset): \($0.element)" }.joined(separator: "\n")
        let entityType = "lyr_tr_\(targetLang.lowercased())"
        let entityKey = EditorialTranslator.cacheKey(for: joined)
        if case let .fresh(ed) = await database.cachedEnrichmentEditorial(
            entityType: entityType, entityKey: entityKey, kind: targetLang.lowercased(), maxAgeDays: 0
        ), let body = ed?.body, let cachedData = body.data(using: .utf8), cachedData.count > 2 {
            return ("200 OK", cachedData, "application/json")
        }

        let system = "Translate each numbered lyric line naturally into \(targetLang). Keep the exact same number of lines and preserve numbering 'N: <translation>'. Output ONLY the translated lines."

        // Prefer free on-device Apple Intelligence in 15-line chunks (fits 4k context cleanly).
        if EditorialTranslator.isAppleIntelligenceAvailable {
            await EditorialTranslator.shared.beginInteractive()
            var map: [Int: String] = [:]
            let chunkSize = 15
            var offset = 0
            while offset < lines.count {
                let end = min(offset + chunkSize, lines.count)
                let chunk = (offset..<end).map { "\($0): \(lines[$0])" }.joined(separator: "\n")
                if let text = await EditorialTranslator.shared.completeOnDevice(system: system, user: chunk) {
                    for raw in text.split(separator: "\n") {
                        let s = String(raw).trimmingCharacters(in: .whitespaces)
                        if let colon = s.firstIndex(of: ":"), let idx = Int(s[..<colon].trimmingCharacters(in: .whitespaces)) {
                            let val = String(s[s.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                            if !val.isEmpty { map[idx] = val }
                        }
                    }
                }
                offset = end
            }
            await EditorialTranslator.shared.endInteractive()
            if !map.isEmpty {
                let outLines = lines.enumerated().map { map[$0.offset] ?? $0.element }
                if let payload = try? JSONSerialization.data(withJSONObject: [
                    "lines": outLines, "lang": targetLang, "source": "Apple Intelligence",
                ]), let bodyStr = String(data: payload, encoding: .utf8) {
                    await database.saveEnrichmentEditorial(
                        entityType: entityType, entityKey: entityKey, kind: targetLang.lowercased(),
                        editorial: Editorial(body: bodyStr, source: "Apple Intelligence")
                    )
                    return ("200 OK", payload, "application/json")
                }
            }
        }

        guard let llm = LLMConfigStore.resolve(for: .host), llm.isConfigured else {
            return Self.errorResponse("400 Bad Request", ServerText.say("De AI staat uit of is nog niet ingesteld.", "The AI is off or not set up yet."))
        }
        guard let reply = try? await LLMClient.shared.completeWithUsage(
            system: system, user: joined, config: llm, jsonMode: false, maxTokens: 2500, purpose: .host
        ) else {
            return Self.errorResponse("502 Bad Gateway", ServerText.say("Vertalen is niet gelukt.", "Translating did not work."))
        }
        var map: [Int: String] = [:]
        for raw in reply.text.split(separator: "\n") {
            let s = String(raw).trimmingCharacters(in: .whitespaces)
            if let colon = s.firstIndex(of: ":"), let idx = Int(s[..<colon].trimmingCharacters(in: .whitespaces)) {
                map[idx] = String(s[s.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        let outLines = lines.enumerated().map { map[$0.offset] ?? $0.element }
        guard let data = try? JSONSerialization.data(withJSONObject: [
            "lines": outLines, "lang": targetLang, "source": llm.provider.rawValue,
        ]), let bodyStr = String(data: data, encoding: .utf8) else {
            return Self.errorResponse("502 Bad Gateway", ServerText.say("Vertalen is niet gelukt.", "Translating did not work."))
        }
        await database.saveEnrichmentEditorial(
            entityType: entityType, entityKey: entityKey, kind: targetLang.lowercased(),
            editorial: Editorial(body: bodyStr, source: llm.provider.rawValue)
        )
        return ("200 OK", data, "application/json")
    }

    static func resolveDutch(_ query: [String: String]) -> Bool {
        if let rawLang = query["lang"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !rawLang.isEmpty {
            return rawLang == "nl"
        }
        return SmartMixGenerator.isDutch
    }

    /// A mood and a genre with all its songs, one version of each. The card shows its best-known songs; every mix is
    /// drawn from the whole of it.
    struct ThemeCount: Sendable { let theme: String; let count: Int }

    /// Where a track with several genres belongs. Film music is also tagged Classical, but nobody looks for it there.
    static func sceneGenre(_ genres: Set<String>) -> String? {
        genres.contains("Stage & Screen") ? "Stage & Screen" : genres.sorted().first
    }

    /// Orchestral music has no groove; a title made from that word promises a dance.
    static func sceneMood(energy: Double, genre: String) -> String {
        let orchestral = ["Classical", "Stage & Screen", "New Age", "Avant-Garde"].contains(genre)
        if energy < 0.38 { return orchestral ? "Quiet" : "Chill" }
        if energy > 0.70 { return orchestral ? "Dramatic" : "High-Energy" }
        return orchestral ? "Flowing" : "Groove"
    }

    struct SonicScene: Sendable {
        let id: String
        let title: String
        let primaryGenre: String
        let sampleArtists: [String]
        let trackIDs: [String]
        let bpm: Int
        let energy: Double
        let artKeys: [String]
    }

    private func sonicScenes() async -> [SonicScene] {
        let db = database
        return await cache.value("sonic_scenes_v4", seconds: 1800, stale: 86_400) { await Self.buildSonicScenes(database: db) }
    }

    static func buildSonicScenes(database: DatabaseManager) async -> [SonicScene] {
        let all = MixSelection.playable(await database.unifiedTrackRows())
            .filter { !$0.isLive && $0.energy != nil && $0.bpm != nil && !TrackIdentity.looksLikeOuttake(title: $0.title) }
        guard !all.isEmpty else { return [] }
        let genresByID = await database.trackGenresMap()
        let skipHoliday = HolidayFilter.isEnabled && !HolidayFilter.isInSeason()
        var buckets: [String: [UnifiedTrackMeta]] = [:]
        for t in all {
            let genres = genresByID[t.id] ?? []
            guard let primary = sceneGenre(genres), !primary.isEmpty else { continue }
            if skipHoliday, HolidayFilter.looksLikeHoliday(title: t.title, album: t.album, genres: genres.sorted()) { continue }
            buckets["\(sceneMood(energy: t.energy ?? 0.5, genre: primary)) \(primary)", default: []].append(t)
        }
        var noScores: [String: Double] = [:]
        let songs = buckets.mapValues { VarietyEngine.bestVersions(pool: $0, scores: &noScores).kept }
        let chosen = songs.filter { $0.value.count >= 12 }
            .sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }.prefix(8)
        var usedArt = Set<String>()
        return chosen.map { key, tracks in
            let sample = Array(tracks.sorted { ($0.popularity ?? 0) > ($1.popularity ?? 0) }.prefix(25))
            let primary = genresByID[sample[0].id].flatMap(sceneGenre) ?? "Music"
            let avgE = sample.compactMap(\.energy).reduce(0, +) / Double(sample.count)
            let avgB = sample.compactMap(\.bpm).reduce(0, +) / Double(sample.count)
            let moodLabel = avgE < 0.38 ? "Late-Night" : (avgE > 0.70 ? "Peak-Time" : "Warm")
            var artKeys: [String] = []
            var sampleArtists: [String] = []
            var seenArtists = Set<String>()
            var artArtists = Set<String>()
            for t in sample {
                let artist = TrackIdentity.actName(t.artist)
                // Four different artists, and no cover that another scene already shows.
                if let ak = t.albumKey, !ak.isEmpty, artKeys.count < 4, !usedArt.contains(ak),
                   artArtists.insert(artist.lowercased()).inserted {
                    artKeys.append(ak)
                    usedArt.insert(ak)
                }
                if !artist.isEmpty, seenArtists.insert(artist.lowercased()).inserted, sampleArtists.count < 6 {
                    sampleArtists.append(artist)
                }
            }
            return SonicScene(
                id: key,
                title: "\(moodLabel) \(primary)",
                primaryGenre: primary,
                sampleArtists: sampleArtists,
                trackIDs: tracks.map(\.id),
                bpm: Int(avgB.rounded()),
                energy: (avgE * 100).rounded() / 100,
                artKeys: artKeys
            )
        }
    }

    /// Another draw on every call: `count` songs from the whole scene, at most two of one artist while there are others.
    func sceneMix(_ id: String, count: Int = 25) async -> [UnifiedTrackMeta] {
        guard let scene = await sonicScenes().first(where: { $0.id == id }) else { return [] }
        let ids = Array(scene.trackIDs.shuffled().prefix(count * 12))
        let byID = await database.unifiedTracks(ids: ids)
        let drawn = VarietyEngine.distinctSongs(ids.compactMap { byID[$0] })
        var perArtist: [String: Int] = [:]
        var picked: [UnifiedTrackMeta] = [], spare: [UnifiedTrackMeta] = []
        for t in drawn {
            let artist = TrackIdentity.normalisedPrimaryArtist(t.artist)
            if perArtist[artist, default: 0] < 2 { perArtist[artist, default: 0] += 1; picked.append(t) } else { spare.append(t) }
        }
        return Array((picked + spare).prefix(count))
    }

    private static func fetchConcerts(city: String, database: DatabaseManager) async -> [[String: Any]] {
        // Lightweight public MusicBrainz event query matching user's configured area/city (never IP).
        let snap = (try? await database.listenSnapshot(topLimit: 8, recentLimit: 0))
        let artists = snap?.topArtists.map(\.artist) ?? []
        guard !artists.isEmpty else { return [] }
        var out: [[String: Any]] = []
        let lowCity = city.lowercased()
        for artist in artists.prefix(5) {
            guard await ProviderGate.shared.awaitSlot(for: "musicbrainz") else { break }
            guard var comps = URLComponents(string: "https://musicbrainz.org/ws/2/event") else { continue }
            comps.queryItems = [
                URLQueryItem(name: "query", value: "artist:\"\(artist)\" AND area:\"\(city)\""),
                URLQueryItem(name: "fmt", value: "json"),
                URLQueryItem(name: "limit", value: "3"),
            ]
            guard let url = comps.url else { continue }
            var req = URLRequest(url: url, timeoutInterval: 5)
            req.setValue("RoonSage/3.14 (https://github.com/Georgemvp/roonsage)", forHTTPHeaderField: "User-Agent")
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let events = obj["events"] as? [[String: Any]] else { continue }
            for ev in events {
                let name = ev["name"] as? String ?? artist
                let span = ev["life-span"] as? [String: Any]
                let begin = span?["begin"] as? String ?? ""
                guard !begin.isEmpty, begin >= String(DatabaseManager.isoFormatter.string(from: Date()).prefix(10)) else { continue }
                let id = ev["id"] as? String ?? UUID().uuidString
                if lowCity.isEmpty { continue }
                out.append([
                    "id": id,
                    "artist": artist,
                    "title": name,
                    "date": begin,
                    "city": city,
                    "url": "https://musicbrainz.org/event/\(id)",
                ])
            }
        }
        return out.sorted { ($0["date"] as? String ?? "") < ($1["date"] as? String ?? "") }
    }

    private static func fetchMusicNews(database: DatabaseManager) async -> [[String: Any]] {
        let topArtists = ((try? await database.listenSnapshot(topLimit: 60, recentLimit: 0))?.topArtists ?? [])
            .map { $0.artist.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 3 }
        var items: [[String: Any]] = []
        for feed in newsFeeds {
            guard let url = URL(string: feed.url) else { continue }
            var req = URLRequest(url: url, timeoutInterval: 5)
            req.setValue("RoonSage/3.14", forHTTPHeaderField: "User-Agent")
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200 else { continue }
            let xml = String(decoding: data, as: UTF8.self)
            let chunks = xml.components(separatedBy: "<item").dropFirst().prefix(8)
            for chunk in chunks {
                guard let title = xmlTag("title", in: chunk), let link = xmlTag("link", in: chunk),
                      let linkScheme = URL(string: link)?.scheme?.lowercased(),
                      linkScheme == "http" || linkScheme == "https" else { continue }
                let pubDate = xmlTag("pubDate", in: chunk) ?? ""
                let matched = topArtists.first { artist in
                    if artist.count <= 4 {
                        return title.range(of: "\\b\(NSRegularExpression.escapedPattern(for: artist))\\b", options: [.regularExpression, .caseInsensitive]) != nil
                    }
                    return title.localizedCaseInsensitiveContains(artist)
                }
                items.append([
                    "source": feed.source,
                    "title": decodeHTML(title),
                    "url": link,
                    "date": pubDate,
                    "for_you": matched != nil,
                    "artist": matched ?? NSNull(),
                ])
            }
        }
        return items.sorted { a, b in
            let fa = (a["for_you"] as? Bool) ?? false
            let fb = (b["for_you"] as? Bool) ?? false
            if fa != fb { return fa }
            return Self.feedDate(a["date"] as? String) > Self.feedDate(b["date"] as? String)
        }
    }

    /// RSS dates ("Tue, 29 Dec 2026 10:00:00 +0000") and Atom dates; unreadable ones sort last.
    static func feedDate(_ raw: String?) -> Date {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return .distantPast }
        if let iso = ISO8601DateFormatter().date(from: raw) { return iso }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        for pattern in ["EEE, d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm:ss zzz", "d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm Z"] {
            format.dateFormat = pattern
            if let date = format.date(from: raw) { return date }
        }
        return .distantPast
    }

    private static func xmlTag(_ name: String, in text: String) -> String? {
        guard let r1 = text.range(of: "<\(name)[^>]*>", options: .regularExpression),
              let r2 = text.range(of: "</\(name)>", range: r1.upperBound..<text.endIndex) else { return nil }
        var val = String(text[r1.upperBound..<r2.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        if val.hasPrefix("<![CDATA["), val.hasSuffix("]]>") {
            val = String(val.dropFirst(9).dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return val.isEmpty ? nil : val
    }

    private static func decodeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&#8217;", with: "’")
            .replacingOccurrences(of: "&#8216;", with: "‘")
    }
}
