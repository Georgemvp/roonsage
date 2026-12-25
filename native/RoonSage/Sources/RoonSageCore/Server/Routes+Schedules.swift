import Foundation

extension UnifiedAPIRouter {

    func handleScheduleRoutes(method: String, path: String, query: [String: String], body: Data) async -> (String, Data, String)? {
        // Dayparts & Seasons
        if method == "GET", path == "/api/dayparts" {
            let now = Date()
            let coming = Dayparts.coming(now: now)
            let label = Dayparts.labelNL(weekday: coming.weekday, daypart: coming.daypart)
            let weather = await WeatherService.shared.forNow().summary
            let all = await database.listScheduledMixes().filter { $0.frequency == "dayparts" }
            return Self.jsonResponse([
                "coming": ["weekday": coming.weekday, "daypart": coming.daypart, "label": label] as [String: Any],
                "weather": weather.map { ["temp": $0.temp as Any, "rain_mm": $0.rainMm, "nl": $0.nl, "en": $0.en] as [String: Any] } ?? NSNull(),
                "schedules": all.map(Self.scheduleDict),
            ])
        }

        if method == "POST", path == "/api/dayparts/playlist" {
            let d = Self.parseJSONBody(body)
            let taste = (d["taste"] as? String) ?? ""
            let count = (d["track_count"] as? Int) ?? 25
            guard let sched = try? await MixScheduler.createDagdeelmix(database: database, taste: taste, trackCount: count) else {
                return Self.errorResponse("500 Internal Server Error", "Failed to create Dagdeelmix")
            }
            let db = database; let tm = tasteModel; let de = discoveryEngine; let ms = mixScheduler; let rl = runLog
            Task.detached {
                let plex = await Self.currentPlexClient()
                _ = try? await ms.runSchedule(id: sched.id, database: db, tasteModel: tm, discoveryEngine: de, plexClient: plex, runLog: rl)
            }
            return Self.jsonResponse(["accepted": true, "schedule": Self.scheduleDict(sched)], status: "202 Accepted")
        }

        if method == "GET", path == "/api/seasons/now" {
            var info = DutchSeasons.describeNL()
            if let w = await WeatherService.shared.forNow().summary {
                info["weer"] = ["temp": w.temp as Any, "regen_mm": w.rainMm, "wind_kmh": w.windKmh as Any, "omschrijving": w.nl]
            }
            return Self.jsonResponse(info)
        }

        // Discovery Mix ("Ontdekkingsmix")
        if method == "GET", path == "/api/discovery" {
            let hist = await database.recentDiscoveryHistoryV2(weeks: 8)
            let scheds = await database.listScheduledMixes().filter { $0.id == "ontdekkingsmix" || $0.requestJSON.contains("\"discovery\":true") }
            return Self.jsonResponse([
                "history": hist.map { ["at": $0.at, "label": $0.label, "tracks": $0.trackIDs.count] as [String: Any] },
                "schedules": scheds.map(Self.scheduleDict),
            ])
        }

        if method == "POST", path == "/api/discovery/playlist" {
            let d = Self.parseJSONBody(body)
            let wd = (d["weekday"] as? Int) ?? 4
            let hour = (d["hour"] as? Int) ?? 7
            let count = (d["track_count"] as? Int) ?? 25
            guard let sched = try? await MixScheduler.createOntdekkingsmix(database: database, weekday: wd, hour: hour, trackCount: count) else {
                return Self.errorResponse("500 Internal Server Error", "Failed to create Ontdekkingsmix")
            }
            let db = database; let tm = tasteModel; let de = discoveryEngine; let ms = mixScheduler; let rl = runLog
            Task.detached {
                let plex = await Self.currentPlexClient()
                _ = try? await ms.runSchedule(id: sched.id, database: db, tasteModel: tm, discoveryEngine: de, plexClient: plex, runLog: rl)
            }
            return Self.jsonResponse(["accepted": true, "schedule": Self.scheduleDict(sched)], status: "202 Accepted")
        }

        // Schedules CRUD
        if path == "/api/schedules" {
            if method == "GET" {
                let list = await database.listScheduledMixes()
                return Self.jsonResponse(["schedules": list.map(Self.scheduleDict)])
            }
            if method == "POST" {
                let d = Self.parseJSONBody(body)
                let title = (d["playlist_title"] as? String) ?? "Geplande mix"
                let freq = (d["frequency"] as? String) ?? "daily"
                let hour = (d["hour"] as? Int) ?? 6
                let wd = (d["weekday"] as? Int) ?? 0
                let tz = (d["timezone"] as? String) ?? "Europe/Amsterdam"
                let reqObj = d["request"] ?? ["prompt": d["prompt"] as? String ?? title]
                let reqJSON = (try? JSONSerialization.data(withJSONObject: reqObj)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                let iso = ISO8601DateFormatter()
                let rec = ScheduledMixRecord(
                    id: UUID().uuidString, playlistID: d["playlist_id"] as? String, playlistTitle: title,
                    frequency: freq, hour: hour, weekday: wd, timezone: tz, requestJSON: reqJSON,
                    enabled: (d["enabled"] as? Bool) ?? true,
                    nextRunAt: iso.string(from: MixScheduler.nextRunAt(frequency: freq, hour: hour, weekday: wd, timeZoneIdentifier: tz)),
                    lastRunAt: nil, runningSince: nil, failureCount: 0, lastError: nil, costPerRun: 0,
                    createdAt: iso.string(from: Date())
                )
                try? await database.upsertScheduledMix(rec)
                return Self.jsonResponse(Self.scheduleDict(rec))
            }
        }

        if path.hasPrefix("/api/schedules/") {
            let tail = String(path.dropFirst("/api/schedules/".count))
            let comps = tail.split(separator: "/").map(String.init)
            guard let id = comps.first else { return nil }

            if comps.count == 1 {
                if method == "PATCH" {
                    guard var sched = await database.getScheduledMix(id: id) else {
                        return Self.errorResponse("404 Not Found", "Schedule not found")
                    }
                    let d = Self.parseJSONBody(body)
                    if let t = d["playlist_title"] as? String, !t.isEmpty {
                        if t != sched.playlistTitle {
                            RoonM3U8Exporter.renamePlaylist(old: sched.playlistTitle, new: t)
                            if let pid = sched.playlistID, let plex = await Self.currentPlexClient() {
                                try? await plex.renamePlaylist(playlistID: pid, title: t)
                            }
                            sched.playlistTitle = t
                        }
                    }
                    if let en = d["enabled"] as? Bool { sched.enabled = en; if en { sched.failureCount = 0 } }
                    if let f = d["frequency"] as? String { sched.frequency = f }
                    if let h = d["hour"] as? Int { sched.hour = h }
                    if let w = d["weekday"] as? Int { sched.weekday = w }
                    if let reqObj = d["request"],
                       let reqData = try? JSONSerialization.data(withJSONObject: reqObj),
                       let reqStr = String(data: reqData, encoding: .utf8) {
                        sched.requestJSON = reqStr
                    }
                    sched.nextRunAt = ISO8601DateFormatter().string(
                        from: MixScheduler.nextRunAt(frequency: sched.frequency, hour: sched.hour,
                                                     weekday: sched.weekday, timeZoneIdentifier: sched.timezone)
                    )
                    try? await database.upsertScheduledMix(sched)
                    return Self.jsonResponse(Self.scheduleDict(sched))
                }
                if method == "DELETE" {
                    if let sched = await database.getScheduledMix(id: id) {
                        let delPL = query["delete_playlist"] == "true" || query["delete_playlist"] == "1"
                        if delPL {
                            RoonM3U8Exporter.deletePlaylist(name: sched.playlistTitle)
                            if let pid = sched.playlistID, let plex = await Self.currentPlexClient() {
                                try? await plex.deletePlaylist(playlistID: pid)
                            }
                        }
                    }
                    try? await database.deleteScheduledMix(id: id)
                    return Self.jsonResponse(["deleted": true])
                }
            }

            if comps.count == 2 {
                let sub = comps[1]
                if method == "POST", sub == "run" {
                    guard await database.getScheduledMix(id: id) != nil else {
                        return Self.errorResponse("404 Not Found", "Schedule not found")
                    }
                    let db = database; let tm = tasteModel; let de = discoveryEngine; let ms = mixScheduler; let rl = runLog
                    Task.detached {
                        let plex = await Self.currentPlexClient()
                        _ = try? await ms.runSchedule(id: id, database: db, tasteModel: tm, discoveryEngine: de, plexClient: plex, runLog: rl)
                    }
                    return Self.jsonResponse(["started": true, "schedule_id": id], status: "202 Accepted")
                }
                if method == "GET", sub == "history" {
                    let runs = await database.scheduleRuns(scheduleID: id, limit: 40)
                    return Self.encodableResponse(["runs": runs])
                }
                if method == "GET", sub == "tracks" {
                    guard let latest = (await database.scheduleRuns(scheduleID: id, limit: 1)).first else {
                        return Self.jsonResponse(["tracks": []])
                    }
                    let ids = (try? JSONDecoder().decode([String].self, from: Data(latest.trackIDsJSON.utf8))) ?? []
                    let reasons = latest.reasonsJSON.flatMap { try? JSONDecoder().decode([String: String].self, from: Data($0.utf8)) } ?? [:]
                    let all = await database.unifiedTrackRows()
                    let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                    let tracks: [[String: Any]] = ids.compactMap { tid in
                        guard let t = byID[tid] else { return nil }
                        return [
                            "rating_key": t.id, "title": t.title, "artist": t.artist, "album": t.album,
                            "bpm": t.bpm as Any, "camelot": t.camelot as Any, "energy": t.energy as Any,
                            "reason": reasons[tid] as Any, "image_key": t.imageKey as Any,
                        ]
                    }
                    return Self.jsonResponse(["run_id": latest.id, "moment_label": latest.momentLabel as Any,
                                              "narrative": latest.narrative as Any, "tracks": tracks])
                }
                if method == "POST", sub == "cover" {
                    guard let sched = await database.getScheduledMix(id: id),
                          let pid = sched.playlistID,
                          let plex = await Self.currentPlexClient() else {
                        return Self.errorResponse("400 Bad Request", "Schedule has no Plex playlist")
                    }
                    let latest = (await database.scheduleRuns(scheduleID: id, limit: 1)).first
                    let title = latest?.momentLabel?.capitalized ?? sched.playlistTitle
                    if let png = PlaylistCoverRenderer.render(images: [], title: title, subtitle: sched.playlistTitle) {
                        try? await plex.uploadPlaylistPoster(playlistID: pid, pngData: png)
                        return Self.jsonResponse(["ok": true])
                    }
                    return Self.errorResponse("500 Internal Server Error", "Cover render failed")
                }
            }
        }
        return nil
    }

    static func scheduleDict(_ s: ScheduledMixRecord) -> [String: Any] {
        let reqObj = (try? JSONSerialization.jsonObject(with: Data(s.requestJSON.utf8))) ?? [:]
        let monthlyFactor: Double = s.frequency == "dayparts" ? (4 * 365.0 / 12.0) : (s.frequency == "weekly" ? (52.0 / 12.0) : (365.0 / 12.0))
        return [
            "id": s.id,
            "playlist_id": s.playlistID as Any,
            "playlist_title": s.playlistTitle,
            "frequency": s.frequency,
            "hour": s.hour,
            "weekday": s.weekday,
            "timezone": s.timezone,
            "request": reqObj,
            "prompt": (reqObj as? [String: Any])?["prompt"] as? String ?? "",
            "enabled": s.enabled,
            "next_run_at": s.nextRunAt as Any,
            "last_run_at": s.lastRunAt as Any,
            "is_running": s.runningSince != nil,
            "failure_count": s.failureCount,
            "last_error": s.lastError as Any,
            "cost_per_run": s.costPerRun,
            "cost_per_month": s.costPerRun * monthlyFactor,
        ]
    }
}
