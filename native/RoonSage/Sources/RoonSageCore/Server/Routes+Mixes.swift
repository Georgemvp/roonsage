import Foundation

extension UnifiedAPIRouter {

    func handleMixRoutes(method: String, path: String, query: [String: String], body: Data) async -> (String, Data, String)? {
        // Prompt & track analysis
        if method == "POST", path == "/api/analyze/prompt" {
            let d = Self.parseJSONBody(body)
            let prompt = (d["prompt"] as? String) ?? ""
            let top = await database.topGenres(limit: 30).map(\.genre)
            let llm = LLMConfigStore.load()
            let lower = prompt.lowercased()
            var matchedGenres = top.filter { lower.contains($0.lowercased()) }
            var arc = "auto"
            if lower.contains("rustig") || lower.contains("calm") || lower.contains("slaap") { arc = "wind_down" }
            else if lower.contains("opbouw") || lower.contains("build") { arc = "build" }
            else if lower.contains("feest") || lower.contains("party") || lower.contains("energie") { arc = "peak" }
            var artists: [String] = []
            if llm.provider == .ollama || !llm.apiKey.isEmpty {
                let sys = "Return JSON: {\"genres\": [...], \"artists\": [...], \"decades\": [], \"arc\": \"auto\"} choosing genres from: \(top.joined(separator: ", "))."
                if let reply = try? await LLMClient.shared.completeWithUsage(
                    system: sys, user: "Request: \(prompt)", config: llm, jsonMode: true, maxTokens: 600
                ),
                   let s = reply.text.firstIndex(of: "{"),
                   let e = reply.text.lastIndex(of: "}"),
                   let obj = try? JSONSerialization.jsonObject(with: Data(reply.text[s...e].utf8)) as? [String: Any] {
                    if let g = obj["genres"] as? [String], !g.isEmpty { matchedGenres = g }
                    if let a = obj["artists"] as? [String] { artists = a }
                    if let ar = obj["arc"] as? String { arc = ar }
                }
            }
            return Self.jsonResponse([
                "genres": matchedGenres, "artists": artists, "energy_arc": arc,
                "instrumental": VarietyEngine.wantsNoVocals(prompt),
            ])
        }

        if method == "POST", path == "/api/analyze/track" {
            let d = Self.parseJSONBody(body)
            let key = (d["rating_key"] as? String) ?? ""
            let rows = await database.unifiedTrackRows()
            guard let t = rows.first(where: { $0.id == key }) else {
                return Self.errorResponse("404 Not Found", "Track not found")
            }
            return Self.jsonResponse([
                "rating_key": t.id, "title": t.title, "artist": t.artist, "album": t.album,
                "bpm": t.bpm as Any, "camelot": t.camelot as Any, "energy": t.energy as Any,
                "tags": t.tags,
            ])
        }

        if method == "POST", path == "/api/filter/preview" {
            let req = (try? JSONDecoder().decode(SmartMixGenerator.GenerateRequest.self, from: body))
                ?? SmartMixGenerator.GenerateRequest()
            let all = await database.unifiedTrackRows()
            let genresByID = await database.trackGenresMap()
            var filtered = all
            if req.excludeLive ?? true { filtered = filtered.filter { !$0.isLive } }
            if let decs = req.decades, !decs.isEmpty {
                let s = Set(decs)
                filtered = filtered.filter { $0.year.map { s.contains(($0 / 10) * 10) } ?? (req.includeUntagged ?? false) }
            }
            if let gs = req.genres, !gs.isEmpty {
                let want = Set(gs.map { $0.lowercased() })
                filtered = filtered.filter { t in (genresByID[t.id] ?? []).contains { want.contains($0.lowercased()) } }
            }
            return Self.jsonResponse(["count": filtered.count, "total": all.count])
        }

        // Save / update Plex playlist + Roon M3U8 export
        if method == "POST", path == "/api/playlist" {
            let d = Self.parseJSONBody(body)
            let title = (d["title"] as? String) ?? "RoonSage Mix"
            let summary = d["narrative"] as? String
            let rawKeys = (d["track_keys"] as? [String]) ?? (d["rating_keys"] as? [String]) ?? []
            guard !rawKeys.isEmpty else { return Self.errorResponse("400 Bad Request", "track_keys required") }

            var plexResult: [String: Any] = ["saved": false]
            if let plex = await Self.currentPlexClient() {
                let pKeys = rawKeys.map { $0.hasPrefix("plex::") ? String($0.dropFirst(6)) : $0 }
                do {
                    let created = try await plex.createPlaylist(title: title, ratingKeys: pKeys, summary: summary)
                    plexResult = ["saved": true, "playlist_id": created.id, "title": created.title, "track_count": created.trackCount]
                } catch {
                    plexResult = ["saved": false, "error": error.localizedDescription]
                }
            }
            var roonResult: [String: Any] = ["written": false]
            if RoonM3U8Exporter.isEnabled {
                let meta = await database.unifiedTrackRows()
                let byID = Dictionary(meta.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                let items = rawKeys.compactMap { k -> RoonM3U8Exporter.TrackItem? in
                    guard let m = byID[k], let fp = m.filePath else { return nil }
                    return .init(filePath: fp, artist: m.artist, title: m.title, durationSeconds: Int(m.duration ?? 0))
                }
                let res = RoonM3U8Exporter.writePlaylist(name: title, tracks: items)
                roonResult = ["written": res.written, "path": res.path as Any, "tracks": res.tracks, "error": res.error as Any]
            }
            return Self.jsonResponse(["success": true, "plex": plexResult, "roon": roonResult])
        }

        if method == "POST", path == "/api/playlist/update" {
            let d = Self.parseJSONBody(body)
            guard let pid = d["playlist_id"] as? String else { return Self.errorResponse("400 Bad Request", "playlist_id required") }
            let rawKeys = (d["track_keys"] as? [String]) ?? (d["rating_keys"] as? [String]) ?? []
            let summary = d["narrative"] as? String
            guard let plex = await Self.currentPlexClient() else {
                return Self.errorResponse("503 Service Unavailable", "Plex not configured")
            }
            do {
                let pKeys = rawKeys.map { $0.hasPrefix("plex::") ? String($0.dropFirst(6)) : $0 }
                try await plex.updatePlaylist(playlistID: pid, ratingKeys: pKeys, summary: summary)
                return Self.jsonResponse(["success": true, "playlist_id": pid])
            } catch {
                return Self.errorResponse("500 Internal Server Error", error.localizedDescription)
            }
        }

        if method == "GET", path == "/api/plex/playlists" {
            guard let plex = await Self.currentPlexClient() else { return Self.jsonResponse(["playlists": []]) }
            let list = (try? await plex.playlists()) ?? []
            return Self.encodableResponse(["playlists": list])
        }

        if method == "GET", path == "/api/plex/clients" {
            guard let plex = await Self.currentPlexClient() else { return Self.jsonResponse(["clients": []]) }
            let list = (try? await plex.playableClients()) ?? []
            return Self.encodableResponse(["clients": list])
        }

        if method == "POST", path == "/api/play-queue" {
            let d = Self.parseJSONBody(body)
            guard let clientID = d["client_id"] as? String,
                  let keys = d["rating_keys"] as? [String],
                  let plex = await Self.currentPlexClient() else {
                return Self.errorResponse("400 Bad Request", "client_id, rating_keys and Plex required")
            }
            let pKeys = keys.map { $0.hasPrefix("plex::") ? String($0.dropFirst(6)) : $0 }
            let qid = try? await plex.playQueue(clientID: clientID, ratingKeys: pKeys, shuffle: d["shuffle"] as? Bool ?? false)
            return Self.jsonResponse(["ok": qid != nil, "queue_id": qid as Any])
        }

        // Album recommender
        if path == "/api/recommend/albums/preview", method == "GET" || method == "POST" {
            let d = method == "POST" ? Self.parseJSONBody(body) : [:]
            let genres = (d["genres"] as? [String]) ?? query["genres"].map { $0.split(separator: ",").map(String.init) } ?? []
            let decades = (d["decades"] as? [Int]) ?? []
            let list = await AlbumRecommender.preview(database: database, genres: genres, decades: decades)
            return Self.encodableResponse(["albums": list])
        }
        if method == "POST", path == "/api/recommend/analyze-prompt" {
            let prompt = (Self.parseJSONBody(body)["prompt"] as? String) ?? ""
            let top = await database.topGenres(limit: 20).map(\.genre)
            let matched = top.filter { prompt.lowercased().contains($0.lowercased()) }
            return Self.jsonResponse(["genres": matched, "decades": []])
        }
        if method == "POST", path == "/api/recommend/questions" {
            return Self.jsonResponse(["questions": []])
        }
        if method == "POST", path == "/api/recommend/switch-mode" {
            return Self.jsonResponse(["ok": true])
        }
        if method == "POST", path == "/api/recommend/generate" {
            let d = Self.parseJSONBody(body)
            let prompt = (d["prompt"] as? String) ?? ""
            let genres = (d["genres"] as? [String]) ?? []
            let decades = (d["decades"] as? [Int]) ?? []
            let count = (d["count"] as? Int) ?? 6
            let list = await AlbumRecommender.recommend(prompt: prompt, database: database, genres: genres, decades: decades, count: count)
            return Self.encodableResponse(["albums": list])
        }

        // Results
        if method == "GET", path == "/api/results" {
            let limit = Int(query["limit"] ?? "40") ?? 40
            let rows = await database.listMixResults(limit: limit)
            return Self.encodableResponse(["results": rows])
        }
        if path.hasPrefix("/api/results/") {
            let id = String(path.dropFirst("/api/results/".count))
            if method == "GET" {
                guard let row = await database.getMixResult(id: id) else {
                    return Self.errorResponse("404 Not Found", "Result not found")
                }
                return Self.encodableResponse(row)
            }
            if method == "DELETE" {
                try? await database.deleteMixResult(id: id)
                return Self.jsonResponse(["deleted": true])
            }
        }

        // Presets
        if path == "/api/presets" {
            if method == "GET" {
                let rows = await database.listMixPresets()
                return Self.encodableResponse(["presets": rows])
            }
            if method == "POST" {
                let d = Self.parseJSONBody(body)
                guard let name = d["name"] as? String, !name.isEmpty else {
                    return Self.errorResponse("400 Bad Request", "name required")
                }
                let reqObj = d["request"] ?? [:]
                let reqJSON = (try? JSONSerialization.data(withJSONObject: reqObj)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                if let saved = try? await database.saveMixPreset(name: name, requestJSON: reqJSON) {
                    return Self.encodableResponse(saved)
                }
                return Self.errorResponse("500 Internal Server Error", "Failed to save preset")
            }
        }
        if method == "DELETE", path.hasPrefix("/api/presets/") {
            let id = String(path.dropFirst("/api/presets/".count))
            try? await database.deleteMixPreset(id: id)
            return Self.jsonResponse(["deleted": true])
        }

        // Genre groups
        if path == "/api/genres/groups" {
            if method == "GET" {
                let groups = await database.loadGenreGroups()
                return Self.jsonResponse(["groups": groups])
            }
            if method == "POST" {
                let d = Self.parseJSONBody(body)
                if let groups = d["groups"] as? [String: [String]] {
                    try? await database.replaceGenreGroups(groups)
                    return Self.jsonResponse(["ok": true, "groups": groups])
                }
                return Self.errorResponse("400 Bad Request", "groups dict required")
            }
        }

        // Feedback (up / down / allow — MacStatus compatible)
        if method == "POST", path == "/api/feedback" {
            let d = Self.parseJSONBody(body)
            let key = (d["rating_key"] as? String) ?? (d["track_id"] as? String) ?? ""
            let vote = (d["vote"] as? String) ?? ""
            guard !key.isEmpty, ["up", "down", "allow"].contains(vote) else {
                return Self.errorResponse("400 Bad Request", "rating_key and vote (up/down/allow) required")
            }
            let schedID = d["schedule_id"] as? String
            try? await database.recordMixVote(trackID: key, scheduleID: schedID, vote: vote)
            runLog.write(kind: "votes", record: ["rating_key": key, "vote": vote, "schedule_id": schedID as Any])
            if let plex = await Self.currentPlexClient() {
                let pKey = key.hasPrefix("plex::") ? String(key.dropFirst(6)) : key
                if vote == "up" { try? await plex.rateTrack(ratingKey: pKey, rating: 10) }
                else if vote == "allow" { try? await plex.rateTrack(ratingKey: pKey, rating: nil) }
            }
            return Self.jsonResponse(["ok": true, "rating_key": key, "vote": vote])
        }

        return nil
    }
}
