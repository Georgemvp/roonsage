import AudioAnalysis
import Foundation

extension UnifiedAPIRouter {

    func handleMixRoutes(method: String, path: String, query: [String: String], body: Data) async -> (String, Data, String)? {
        // Prompt & track analysis
        if method == "POST", path == "/api/analyze/prompt" {
            let d = Self.parseJSONBody(body)
            let prompt = (d["prompt"] as? String) ?? ""
            let analysis = await analyse(prompt: prompt)
            return Self.jsonResponse([
                "genres": analysis.genres, "artists": analysis.artists, "energy_arc": analysis.arc,
                "suggested_genres": analysis.genres, "suggested_decades": analysis.decades,
                "suggested_artists": analysis.artists,
                "instrumental": VarietyEngine.wantsNoVocals(prompt),
            ])
        }

        if method == "POST", path == "/api/analyze/track" {
            let d = Self.parseJSONBody(body)
            let key = TrackKey.internalID((d["rating_key"] as? String) ?? "")
            guard let t = await database.unifiedTracks(ids: [key])[key] else {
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
            // The same filters as the mix itself, so the counter shows what the mix will work with.
            let result = await MixPool.preview(request: req, database: database)
            var answer: [String: Any] = ["count": result.count, "total": result.total]
            // false: too few tracks carry the chosen genres, so the mix does not narrow by them.
            if let applied = result.genresApplied { answer["genre_applied"] = applied }
            return Self.jsonResponse(answer)
        }

        // What the AI may cost per month (0 = no limit) and what this month has cost.
        if path == "/api/ai/budget" {
            if method == "POST" {
                let d = Self.parseJSONBody(body)
                guard let limit = (d["monthly_limit"] as? NSNumber)?.doubleValue, limit.isFinite, limit >= 0, limit < 1_000_000 else {
                    return Self.errorResponse("400 Bad Request", "monthly_limit (a number, 0 for no limit) required")
                }
                LLMBudget.monthlyLimit = limit
                LLMBudget.forgetSpent()
            }
            if method == "GET" || method == "POST" {
                let limit = LLMBudget.monthlyLimit
                let spent = LLMBudget.spentThisMonth(runLog: runLog)
                return Self.jsonResponse([
                    "monthly_limit": limit, "spent": spent, "currency": "USD",
                    "exhausted": limit > 0 && spent >= limit,
                ])
            }
        }

        // Save / update Plex playlist + Roon M3U8 export
        if method == "POST", path == "/api/playlist" {
            let d = Self.parseJSONBody(body)
            let title = (d["title"] as? String) ?? (d["name"] as? String) ?? "RoonSage Mix"
            return await savePlaylist(id: nil, title: title, d)
        }

        if method == "POST", path == "/api/playlist/update" {
            let d = Self.parseJSONBody(body)
            guard let pid = d["playlist_id"] as? String else { return Self.errorResponse("400 Bad Request", "playlist_id required") }
            guard !pid.isEmpty, pid.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                return Self.errorResponse("400 Bad Request", "playlist_id must be numeric")
            }
            return await savePlaylist(id: pid, title: (d["title"] as? String) ?? (d["name"] as? String), d)
        }

        if method == "GET", path == "/api/plex/playlists" {
            guard let plex = await plexClient() else {
                return Self.errorResponse("503 Service Unavailable", PlexClient.PlexError.noToken.localizedDescription)
            }
            do {
                let list = try await plex.playlists()
                return Self.jsonResponse(["playlists": list.map {
                    ["id": $0.id, "rating_key": $0.id, "title": $0.title, "track_count": $0.leafCount, "leafCount": $0.leafCount]
                }])
            } catch { return Self.errorResponse("502 Bad Gateway", error.localizedDescription) }
        }

        if method == "GET", path == "/api/plex/clients" {
            guard let plex = await plexClient() else { return Self.jsonResponse(["clients": []]) }
            let list = (try? await plex.playableClients()) ?? []
            return Self.encodableResponse(["clients": list])
        }

        if method == "POST", path == "/api/play-queue" {
            let d = Self.parseJSONBody(body)
            guard let clientID = d["client_id"] as? String,
                  let keys = d["rating_keys"] as? [String],
                  let plex = await plexClient() else {
                return Self.errorResponse("400 Bad Request", "client_id, rating_keys and Plex required")
            }
            let pKeys = keys.compactMap(TrackKey.plexRatingKey)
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
            do {
                let list = try await AlbumRecommender.recommend(
                    prompt: prompt, database: database, genres: genres, decades: decades, count: count,
                    tasteRanks: await tasteRanks(), textEmbed: bridge.textEmbed)
                return Self.encodableResponse(["albums": list])
            } catch { return Self.errorResponse("502 Bad Gateway", error.localizedDescription) }
        }

        // Not under /api/generate: that prefix has the tight budget of starting a mix.
        if method == "GET", path == "/api/mix/status" {
            guard let key = MixProgress.validKey(query["run"]) else {
                return Self.errorResponse("400 Bad Request", "run is required")
            }
            return Self.jsonResponse(MixProgress.shared.status(key))
        }

        // Results
        if method == "GET", path == "/api/results" {
            let limit = Int(query["limit"] ?? "40") ?? 40
            let rows = await database.listMixResults(limit: limit)
            let artIDs = Array(Set(rows.compactMap { $0.artKey.map(TrackKey.internalID) }))
            let artTracks = artIDs.isEmpty ? [:] : await database.unifiedTracks(ids: artIDs)
            return Self.jsonResponse([
                "results": rows.map { r in
                    let albumKey = r.artKey.flatMap { artTracks[TrackKey.internalID($0)]?.albumKey }
                    let artURL: Any = albumKey.map { "/api/art/\($0)" } ?? NSNull()
                    return [
                        "id": r.id, "result_type": r.resultType, "type": r.resultType, "title": r.title,
                        "subtitle": Self.orNull(r.subtitle), "prompt": Self.orNull(r.prompt), "track_count": r.trackCount,
                        "art_key": Self.orNull(r.artKey), "art_rating_key": Self.orNull(r.artKey),
                        "album_key": Self.orNull(albumKey), "art_url": artURL,
                        "created_at": r.createdAt,
                        // The tracks come with the result itself; older apps can't do without the field.
                        "snapshot_json": "[]",
                    ] as [String: Any]
                },
                "total": rows.count,
            ])
        }
        if path.hasPrefix("/api/results/") {
            let id = String(path.dropFirst("/api/results/".count))
            if method == "GET" {
                guard let row = await database.getMixResult(id: id) else {
                    return Self.errorResponse("404 Not Found", "Result not found")
                }
                let tracks = await resultTracks(row)
                return Self.encodableResponse(MixResultRecord(
                    id: row.id, resultType: row.resultType, title: row.title, subtitle: row.subtitle, prompt: row.prompt,
                    snapshotJSON: (try? JSONEncoder().encode(tracks)).map { String(decoding: $0, as: UTF8.self) } ?? "[]",
                    requestJSON: row.requestJSON, trackCount: row.trackCount, artKey: row.artKey, createdAt: row.createdAt))
            }
            if method == "DELETE" {
                return await Self.deleted { try await database.deleteMixResult(id: id) }
            }
        }

        // Server-side "Mijn wens" state (shared across MacStatus, WebApp, iOS & MCP)
        if path == "/api/wish" {
            if method == "GET" {
                let state = await database.loadWishState()
                let currentObj: Any = state.currentJSON
                    .flatMap { $0.data(using: .utf8) }
                    .flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? NSNull()
                let historyObj: Any = state.historyJSON.data(using: .utf8)
                    .flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? [Any]()
                return Self.jsonResponse([
                    "current": currentObj,
                    "history": historyObj,
                    "updated_at": Self.orNull(state.updatedAt),
                ])
            }
            if method == "PUT" {
                let d = Self.parseJSONBody(body)
                let currentJSON: String? = {
                    guard let c = d["current"], !(c is NSNull),
                          let data = try? JSONSerialization.data(withJSONObject: c) else { return nil }
                    return String(data: data, encoding: .utf8)
                }()
                let historyJSON: String = {
                    guard let h = d["history"], JSONSerialization.isValidJSONObject(h),
                          let data = try? JSONSerialization.data(withJSONObject: h) else { return "[]" }
                    return String(data: data, encoding: .utf8) ?? "[]"
                }()
                do {
                    let updatedAt = try await database.saveWishState(currentJSON: currentJSON, historyJSON: historyJSON)
                    await PlaybackEventHub.shared.publish(event: "mix", payload: ["kind": "wish", "updated_at": updatedAt])
                    return Self.jsonResponse(["ok": true, "updated_at": updatedAt])
                } catch {
                    return Self.errorResponse("500 Internal Server Error", error.localizedDescription)
                }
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
            return await Self.deleted { try await database.deleteMixPreset(id: id) }
        }

        // Genre groups
        if path == "/api/genres/groups" {
            if method == "GET" {
                let groups = await database.loadGenreGroups()
                let counts = Dictionary(await database.topGenres(limit: 5000).map { ($0.genre, $0.count) }, uniquingKeysWith: +)
                return Self.jsonResponse([
                    "enabled": !groups.isEmpty, "active": !groups.isEmpty,
                    "groups": groups.map { name, genres in
                        ["name": name, "genres": genres, "count": genres.reduce(0) { $0 + (counts[$1] ?? 0) }] as [String: Any]
                    }.sorted { ($0["count"] as? Int ?? 0) > ($1["count"] as? Int ?? 0) },
                ])
            }
            if method == "POST" {
                let d = Self.parseJSONBody(body)
                if let groups = d["groups"] as? [String: [String]] {
                    do { try await database.replaceGenreGroups(groups) } catch {
                        return Self.errorResponse("500 Internal Server Error", error.localizedDescription)
                    }
                    return Self.jsonResponse(["ok": true, "groups": groups])
                }
                return Self.errorResponse("400 Bad Request", "groups dict required")
            }
        }

        // Feedback (up / down / allow — MacStatus compatible)
        if method == "POST", path == "/api/feedback" {
            let d = Self.parseJSONBody(body)
            let key = TrackKey.internalID((d["rating_key"] as? String) ?? (d["track_id"] as? String) ?? "")
            let vote = (d["vote"] as? String) ?? ""
            guard !key.isEmpty, ["up", "down", "allow", "clear"].contains(vote) else {
                return Self.errorResponse("400 Bad Request", "rating_key and vote (up/down/allow/clear) required")
            }
            let schedID = (d["schedule_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            do {
                try await database.recordMixVote(trackID: key, scheduleID: schedID, vote: vote)
            } catch { return Self.errorResponse("500 Internal Server Error", error.localizedDescription) }
            var answer: [String: Any] = ["ok": true, "rating_key": d["rating_key"] as? String ?? key, "vote": vote]
            // The vote itself is kept; what Plex made of it is told separately.
            if let pKey = TrackKey.plexRatingKey(key), vote != "allow" {
                do {
                    guard let plex = await plexClient() else { throw PlexClient.PlexError.noToken }
                    if vote == "down" {
                        if let schedID, d["remove_now"] as? Bool ?? true,
                           let pid = await database.getScheduledMix(id: schedID)?.playlistID {
                            answer["removed"] = try await plex.removeFromPlaylist(playlistID: pid, ratingKey: pKey)
                        }
                    } else {
                        try await plex.rateTrack(ratingKey: pKey, rating: vote == "up" ? 10 : nil)
                    }
                } catch {
                    answer["plex_error"] = error.localizedDescription
                }
            }
            runLog.write(kind: "votes", record: ["rating_key": key, "vote": vote, "schedule_id": Self.orNull(schedID)])
            return Self.jsonResponse(answer)
        }

        return nil
    }

    struct PromptAnalysis { var genres: [String] = [], decades: [String] = [], artists: [String] = [], arc = "auto" }

    /// What a request says about genres, decades and artists. Without an answer from the AI: the words themselves.
    private func analyse(prompt: String) async -> PromptAnalysis {
        let known = await database.topGenres(limit: 120).map(\.genre)
        let lower = prompt.lowercased()
        var out = PromptAnalysis()
        out.genres = known.filter { $0.count > 2 && lower.contains($0.lowercased()) }
        if ["rustig", "calm", "slaap"].contains(where: lower.contains) { out.arc = "wind_down" } else if ["opbouw", "build"].contains(where: lower.contains) { out.arc = "build" } else if ["feest", "party", "energie"].contains(where: lower.contains) { out.arc = "peak" }
        guard let llm = LLMConfigStore.resolve(for: .prompt),
              !prompt.isEmpty, llm.isConfigured else { return out }
        let system = """
        You read a playlist request. Return JSON: {"genres": [], "decades": [], "artists": []}.
        - genres: up to 8 that fit, exactly as written in: \(known.joined(separator: ", "))
        - decades: only when the request names a period, like "1980s".
        - artists: only when the request asks for tracks BY those artists. An artist named as an example of a mood or \
        style ("like Air", "in de sfeer van Air") does not count: leave it out.
        """
        guard let reply = try? await LLMClient.shared.completeWithUsage(
            system: system, user: "Request: \(prompt)", config: llm, jsonMode: true, maxTokens: 1500, purpose: .prompt),
              let obj = MixSelection.jsonObject(in: reply.text) else { return out }
        let names = Dictionary(known.map { ($0.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        let genres = (obj["genres"] as? [String] ?? []).compactMap { names[$0.lowercased()] }
        if !genres.isEmpty { out.genres = genres }
        out.decades = (obj["decades"] as? [String] ?? []).filter { $0.range(of: #"^(19|20)\d0s$"#, options: .regularExpression) != nil }
        out.artists = obj["artists"] as? [String] ?? []
        return out
    }

    /// Creates or refills a Plex playlist (when configured) and writes the M3U8 file for Roon.
    /// When Plex is not connected, saving succeeds as long as the Roon M3U8 export succeeds.
    private func savePlaylist(id: String?, title givenTitle: String?, _ d: [String: Any]) async -> (String, Data, String) {
        let keys = ((d["track_keys"] as? [String]) ?? (d["rating_keys"] as? [String]) ?? []).map(TrackKey.internalID)
        guard !keys.isEmpty else { return Self.errorResponse("400 Bad Request", "track_keys required") }
        let summary = (d["narrative"] as? String) ?? (d["description"] as? String)
        var answer: [String: Any] = ["success": false, "error": NSNull()]
        var plexResult: [String: Any] = ["saved": false]
        var title = givenTitle
        let plex = await plexClient()
        if let plex {
            do {
                let plexKeys = keys.compactMap(TrackKey.plexRatingKey)
                guard !plexKeys.isEmpty else { throw MixError.nothingPlayableInPlex }
                let playlistID: String
                if let id {
                    try await plex.updatePlaylist(playlistID: id, ratingKeys: plexKeys, summary: summary)
                    let old = try await plex.playlists().first { $0.id == id }?.title
                    if let new = title, let old, new != old {
                        try await plex.renamePlaylist(playlistID: id, title: new)
                        RoonM3U8Exporter.renamePlaylist(old: old, new: new)
                        for var schedule in await database.listScheduledMixes() where schedule.playlistID == id {
                            schedule.playlistTitle = new
                            try await database.upsertScheduledMix(schedule)
                        }
                    }
                    title = title ?? old
                    playlistID = id
                } else {
                    playlistID = try await plex.createPlaylist(title: title ?? "RoonSage Mix", ratingKeys: plexKeys, summary: summary).id
                }
                plexResult = ["saved": true, "playlist_id": playlistID, "title": title ?? "", "track_count": plexKeys.count]
                answer["success"] = true
                answer["playlist_id"] = playlistID
                answer["tracks_added"] = plexKeys.count
            } catch {
                plexResult["error"] = error.localizedDescription
                answer["error"] = error.localizedDescription
            }
            answer["plex"] = plexResult
            if RoonM3U8Exporter.isEnabled, let title {
                let res = await RoonM3U8Exporter.write(name: title, trackIDs: keys, database: database)
                answer["roon"] = ["written": res.written, "path": Self.orNull(res.path), "tracks": res.tracks, "error": Self.orNull(res.error)]
            } else {
                answer["roon"] = NSNull()
            }
        } else {
            plexResult = ["saved": false, "skipped": true]
            answer["plex"] = plexResult
            let destTitle = (title?.isEmpty == false ? title : nil) ?? "RoonSage Mix"
            if RoonM3U8Exporter.isEnabled {
                let res = await RoonM3U8Exporter.write(name: destTitle, trackIDs: keys, database: database)
                answer["roon"] = ["written": res.written, "path": Self.orNull(res.path), "tracks": res.tracks, "error": Self.orNull(res.error)]
                if res.written {
                    answer["success"] = true
                    answer["tracks_added"] = res.tracks
                    answer["title"] = destTitle
                    answer["error"] = NSNull()
                } else {
                    answer["error"] = res.error ?? "Could not write Roon M3U8 playlist."
                }
            } else {
                answer["roon"] = NSNull()
                answer["error"] = MixError.noPlaylistDestination.localizedDescription
            }
        }
        return Self.jsonResponse(answer)
    }

    /// The tracks of a kept mix. Those taken over from MediaSage are stored differently.
    private func resultTracks(_ row: MixResultRecord) async -> [SmartMixGenerator.GeneratedTrackDTO] {
        let data = Data(row.snapshotJSON.utf8)
        if let tracks = try? JSONDecoder().decode([SmartMixGenerator.GeneratedTrackDTO].self, from: data) { return tracks }
        guard let old = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = old["tracks"] as? [[String: Any]] else { return [] }
        let reasons = old["track_reasons"] as? [String: String] ?? [:]
        let byID = await database.unifiedTracks(ids: rows.compactMap { ($0["rating_key"] as? String).map(TrackKey.internalID) })
        // In steps, with types: as one expression this is too much for the compiler on GitHub's machines.
        return rows.compactMap { (r: [String: Any]) -> SmartMixGenerator.GeneratedTrackDTO? in
            guard let key = r["rating_key"] as? String else { return nil }
            let id: String = TrackKey.internalID(key)
            let t: UnifiedTrackMeta? = byID[id]
            let title: String = (r["title"] as? String) ?? t?.title ?? ""
            let artist: String = (r["artist"] as? String) ?? t?.artist ?? ""
            let album: String = (r["album"] as? String) ?? t?.album ?? ""
            let image: String? = t?.imageKey ?? t?.albumKey
            return SmartMixGenerator.GeneratedTrackDTO(
                ratingKey: id, title: title, artist: artist, album: album,
                year: r["year"] as? Int, durationMs: r["duration_ms"] as? Int, imageKey: image,
                bpm: t?.bpm, camelot: t?.camelot, energy: t?.energy, reason: reasons[key], group: nil, taste: nil)
        }
    }
}
