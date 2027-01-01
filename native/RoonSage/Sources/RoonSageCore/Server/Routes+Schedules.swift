import Foundation

extension UnifiedAPIRouter {

    func handleScheduleRoutes(method: String, path: String, query: [String: String], body: Data) async -> (String, Data, String)? {
        // Dayparts & Seasons
        if method == "GET", path == "/api/dayparts" {
            let now = Date()
            let coming = Dayparts.coming(now: now)
            let label = Dayparts.labelNL(weekday: coming.weekday, daypart: coming.daypart)
            let weather = await WeatherService.shared.forNow().summary
            let all = await database.listScheduledMixes().filter(MixScheduler.isDagdeelmix)
            let current = Dayparts.at(now)
            return Self.jsonResponse([
                "now": Dayparts.labelNL(weekday: current.weekday, daypart: current.daypart),
                "coming": label,
                "coming_moment": ["weekday": coming.weekday, "daypart": coming.daypart, "label": label] as [String: Any],
                "schedule_ids": all.map(\.id),
                "create": Self.creation(of: all),
                "weather": weather.map { ["temp": $0.temp as Any, "rain_mm": $0.rainMm, "nl": $0.nl, "en": $0.en] as [String: Any] } ?? NSNull(),
                "holiday_season": HolidayFilter.isInSeason(date: now),
                "schedules": await scheduleDicts(all),
            ])
        }

        if method == "POST", path == "/api/dayparts/playlist" {
            let d = Self.parseJSONBody(body)
            let taste = (d["taste"] as? String) ?? ""
            let count = (d["track_count"] as? Int) ?? 25
            guard let sched = try? await MixScheduler.createDagdeelmix(
                database: database, title: d["title"] as? String, taste: taste, trackCount: count,
                seasonal: d["seasonal"] as? String ?? "subtle", timezone: Self.timezone(d) ?? "Europe/Amsterdam"
            ) else {
                return Self.errorResponse("500 Internal Server Error", ServerText.say("Aanmaken is niet gelukt.", "Could not create it."))
            }
            startRun(sched.id)
            return Self.jsonResponse(["accepted": true, "schedule": await scheduleDict(sched)], status: "202 Accepted")
        }

        if method == "GET", path == "/api/seasons/now" {
            var info = DutchSeasons.describeNL()
            if let w = await WeatherService.shared.forNow().summary {
                info["weer"] = ["temp": Self.orNull(w.temp), "regen_mm": w.rainMm, "rain_mm": w.rainMm,
                                "wind_kmh": Self.orNull(w.windKmh), "omschrijving": w.nl, "nl": w.nl, "en": w.en] as [String: Any]
            }
            return Self.jsonResponse(info)
        }

        // Discovery Mix ("Ontdekkingsmix")
        if method == "GET", path == "/api/discovery" {
            let hist = await database.recentDiscoveryHistoryV2(weeks: 8).sorted { $0.at > $1.at }
            let scheds = await database.listScheduledMixes().filter(MixScheduler.isOntdekkingsmix)
            let state = Self.creation(of: scheds)
            return Self.jsonResponse([
                "running": state["running"] ?? false, "error": Self.orNull(state["error"]),
                "recent": hist.map { ["at": $0.at, "description": $0.label] as [String: Any] },
                "history": hist.map { ["at": $0.at, "label": $0.label, "tracks": $0.trackIDs.count] as [String: Any] },
                "schedules": await scheduleDicts(scheds),
            ])
        }

        if method == "POST", path == "/api/discovery/playlist" {
            let d = Self.parseJSONBody(body)
            let wd = (d["weekday"] as? Int) ?? 4
            let hour = (d["hour"] as? Int) ?? 7
            let count = (d["track_count"] as? Int) ?? 25
            guard let sched = try? await MixScheduler.createOntdekkingsmix(
                database: database, title: d["title"] as? String, weekday: wd, hour: hour, trackCount: count,
                timezone: Self.timezone(d) ?? "Europe/Amsterdam"
            ) else {
                return Self.errorResponse("500 Internal Server Error", ServerText.say("Aanmaken is niet gelukt.", "Could not create it."))
            }
            startRun(sched.id)
            return Self.jsonResponse(["accepted": true, "schedule": await scheduleDict(sched)], status: "202 Accepted")
        }

        if method == "POST", path == "/api/today/playlist" {
            let d = Self.parseJSONBody(body)
            let hour = d["hour"] as? Int ?? 6
            guard Self.validTime(frequency: "daily", hour: hour, weekday: 0) else {
                return Self.errorResponse("400 Bad Request", ServerText.say("Dit tijdstip kan niet.", "This is not a valid time."))
            }
            guard let sched = try? await MixScheduler.createDayMix(
                database: database, hour: hour, trackCount: d["track_count"] as? Int ?? 25, timezone: Self.timezone(d) ?? "Europe/Amsterdam"
            ) else {
                return Self.errorResponse("500 Internal Server Error", ServerText.say("Aanmaken is niet gelukt.", "Could not create it."))
            }
            startRun(sched.id)
            return Self.jsonResponse(["accepted": true, "schedule": await scheduleDict(sched)], status: "202 Accepted")
        }

        // Schedules CRUD
        if path == "/api/schedules" {
            if method == "GET" {
                let list = await database.listScheduledMixes()
                let llm = LLMConfigStore.load()
                let dicts = await scheduleDicts(list)
                return Self.jsonResponse([
                    "schedules": dicts,
                    "paid_provider": llm.provider != .ollama,
                    "cost_per_month": zip(list, dicts).filter { $0.0.enabled }.reduce(0.0) { $0 + ($1.1["cost_per_month"] as? Double ?? 0) },
                ])
            }
            if method == "POST" { return await createSchedule(Self.parseJSONBody(body)) }
        }

        if path.hasPrefix("/api/schedules/") {
            let tail = String(path.dropFirst("/api/schedules/".count))
            let comps = tail.split(separator: "/").map(String.init)
            guard let id = comps.first else { return nil }

            if comps.count == 1 {
                if method == "PATCH" {
                    guard var sched = await database.getScheduledMix(id: id) else {
                        return Self.errorResponse("404 Not Found", ServerText.say("Dit schema bestaat niet meer.", "This schedule no longer exists."))
                    }
                    let d = Self.parseJSONBody(body)
                    // Before anything changes: the rename below also reaches Plex and Roon.
                    guard Self.validTime(frequency: d["frequency"] as? String ?? sched.frequency,
                                         hour: d["hour"] as? Int ?? sched.hour,
                                         weekday: d["weekday"] as? Int ?? sched.weekday) else {
                        return Self.errorResponse("400 Bad Request", ServerText.say("Dit tijdstip kan niet.", "This is not a valid time."))
                    }
                    if let t = d["playlist_title"] as? String, !t.isEmpty {
                        if t != sched.playlistTitle {
                            RoonM3U8Exporter.renamePlaylist(old: sched.playlistTitle, new: t)
                            if let pid = sched.playlistID, let plex = await plexClient() {
                                try? await plex.renamePlaylist(playlistID: pid, title: t)
                            }
                            sched.playlistTitle = t
                        }
                    }
                    if let en = d["enabled"] as? Bool { sched.enabled = en; if en { sched.failureCount = 0 } }
                    if let tz = Self.timezone(d) { sched.timezone = tz }
                    if let f = d["frequency"] as? String { sched.frequency = f }
                    if let h = d["hour"] as? Int { sched.hour = h }
                    if let w = d["weekday"] as? Int { sched.weekday = w }
                    // Only the fields that change are sent; the others stay as they were.
                    if let changes = d["request"] as? [String: Any], !changes.isEmpty,
                       let reqData = try? JSONSerialization.data(withJSONObject: Self.requestObject(sched).merging(changes) { _, new in new }),
                       let reqStr = String(data: reqData, encoding: .utf8) {
                        sched.requestJSON = reqStr
                        if let excl = changes["exclude_from_taste"] as? Bool {
                            if excl {
                                _ = try? await database.addTasteExclusion(kind: "schedule", value: sched.id, label: sched.playlistTitle)
                            } else {
                                try? await database.deleteTasteExclusion(id: "schedule::\(sched.id)")
                            }
                        }
                    }
                    sched.nextRunAt = ISO8601DateFormatter().string(
                        from: MixScheduler.nextRunAt(frequency: sched.frequency, hour: sched.hour,
                                                     weekday: sched.weekday, timeZoneIdentifier: sched.timezone)
                    )
                    do { try await database.upsertScheduledMix(sched) } catch {
                        return Self.errorResponse("500 Internal Server Error", error.localizedDescription)
                    }
                    return Self.jsonResponse(await scheduleDict(sched))
                }
                if method == "DELETE" {
                    if let sched = await database.getScheduledMix(id: id) {
                        let delPL = query["delete_playlist"] == "true" || query["delete_playlist"] == "1"
                        if delPL {
                            RoonM3U8Exporter.deletePlaylist(name: sched.playlistTitle)
                            if let pid = sched.playlistID {
                                do {
                                    guard let plex = await plexClient() else { throw PlexClient.PlexError.noToken }
                                    try await plex.deletePlaylist(playlistID: pid)
                                } catch PlexClient.PlexError.http(404) {
                                    // Already gone.
                                } catch {
                                    return Self.errorResponse("502 Bad Gateway", ServerText.say("De playlist kon niet uit Plex worden verwijderd.", "The playlist could not be removed from Plex.") + " \(error.localizedDescription)")
                                }
                            }
                        }
                    }
                    return await Self.deleted { try await database.deleteScheduledMix(id: id) }
                }
            }

            if comps.count == 2 {
                let sub = comps[1]
                if method == "POST", sub == "run" {
                    guard await database.getScheduledMix(id: id) != nil else {
                        return Self.errorResponse("404 Not Found", ServerText.say("Dit schema bestaat niet meer.", "This schedule no longer exists."))
                    }
                    startRun(id)
                    return Self.jsonResponse(["started": true, "schedule_id": id], status: "202 Accepted")
                }
                if method == "GET", sub == "history" {
                    let reports = runLog.read(kind: "feedback", limit: 1000, scheduleID: id)
                    let byRun = Dictionary(reports.compactMap { r in (r["run_id"] as? String).map { ($0, r) } }, uniquingKeysWith: { a, _ in a })
                    let runs = await database.scheduleRuns(scheduleID: id, limit: 40).map { r in
                        [
                            "id": r.id, "run_at": r.ranAt, "ran_at": r.ranAt, "label": r.momentLabel ?? "",
                            "narrative": r.narrative ?? "", "tracks": MixScheduler.trackIDs(of: r).count, "cost": r.cost,
                            "duration_s": r.durationSeconds, "outcome": r.outcome, "error": Self.orNull(r.error),
                            "report": Self.orNull(byRun[r.id].map(Self.reportSummary)),
                        ] as [String: Any]
                    }
                    return Self.jsonResponse(["runs": runs])
                }
                if method == "GET", sub == "tracks" { return await scheduleTracks(id) }
                if method == "POST", sub == "cover" {
                    guard let sched = await database.getScheduledMix(id: id),
                          let pid = sched.playlistID,
                          let plex = await plexClient() else {
                        return Self.errorResponse("400 Bad Request", ServerText.say("Dit schema heeft nog geen Plex-afspeellijst.", "This schedule has no Plex playlist yet."))
                    }
                    let latest = (await database.scheduleRuns(scheduleID: id, limit: 1)).first
                    let base = MixScheduler.baseTitle(sched.playlistTitle)
                    let tracks = await database.unifiedTracks(ids: latest.map(MixScheduler.trackIDs) ?? [])
                    let ok = await MixScheduler.uploadCover(
                        plexClient: plex, playlistID: pid,
                        albumKeys: (latest.map(MixScheduler.trackIDs) ?? []).compactMap { tracks[$0]?.albumKey },
                        title: latest?.momentLabel?.capitalized ?? base, subtitle: latest?.momentLabel == nil ? "" : base)
                    return ok ? Self.jsonResponse(["ok": true]) : Self.errorResponse("502 Bad Gateway", ServerText.say("De hoes kon niet worden gemaakt.", "The cover could not be made."))
                }
            }
        }
        return nil
    }

    static func validTime(frequency: String, hour: Int, weekday: Int) -> Bool {
        ["daily", "weekly", "dayparts"].contains(frequency) && (0...23).contains(hour) && (0...6).contains(weekday)
    }

    private static func timezone(_ d: [String: Any]) -> String? {
        (d["timezone"] as? String).flatMap { TimeZone(identifier: $0) == nil ? nil : $0 }
    }

    private static func requestObject(_ s: ScheduledMixRecord) -> [String: Any] {
        ((try? JSONSerialization.jsonObject(with: Data(s.requestJSON.utf8))) as? [String: Any]) ?? [:]
    }

    /// Whether the first filling of a new playlist still runs, and how it ended.
    private static func creation(of schedules: [ScheduledMixRecord]) -> [String: Any] {
        [
            "running": schedules.contains { $0.runningSince != nil },
            "error": orNull(schedules.first { $0.lastError != nil }?.lastError),
            "title": orNull(schedules.first?.playlistTitle), "finished_at": orNull(schedules.first?.lastRunAt),
        ]
    }

    /// Refreshes a playlist in the background; how it went is on the schedule afterwards.
    private func startRun(_ id: String) {
        let db = database, taste = tasteModel, discovery = discoveryEngine, scheduler = mixScheduler, log = runLog
        let embed = bridge.textEmbed, plexClient = plexClient
        Task.detached {
            let plex = await plexClient()
            _ = try? await scheduler.runSchedule(id: id, database: db, tasteModel: taste, discoveryEngine: discovery,
                                                 plexClient: plex, runLog: log, textEmbed: embed)
        }
    }

    /// A schedule from a request, or from a mix that was just made and saved (`result_id` + `playlist_id`).
    private func createSchedule(_ d: [String: Any]) async -> (String, Data, String) {
        var request = d["request"] as? [String: Any]
        var title = (d["playlist_title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var firstRun: [SmartMixGenerator.GeneratedTrackDTO] = []
        var narrative = ""
        if let rid = d["result_id"] as? String, !rid.isEmpty {
            guard let result = await database.getMixResult(id: rid) else {
                return Self.errorResponse("404 Not Found", ServerText.say("Deze mix is niet meer bewaard.", "This mix is no longer kept."))
            }
            request = request ?? result.requestJSON.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            firstRun = (try? JSONDecoder().decode([SmartMixGenerator.GeneratedTrackDTO].self, from: Data(result.snapshotJSON.utf8))) ?? []
            narrative = result.subtitle ?? ""
            if title.isEmpty { title = result.title }
        }
        let playlistID = d["playlist_id"] as? String
        if let playlistID, d["playlist_title"] == nil, let plex = await plexClient(),
           let known = try? await plex.playlists().first(where: { $0.id == playlistID }) { title = known.title }
        let prompt = d["prompt"] as? String ?? ""
        guard let reqObj = request ?? (prompt.isEmpty ? nil : ["prompt": prompt]) else {
            return Self.errorResponse("400 Bad Request", ServerText.say("Omschrijf wat voor muziek je wilt.", "Describe the music you want."))
        }
        let reqJSON = (try? JSONSerialization.data(withJSONObject: reqObj)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let freq = (d["frequency"] as? String) ?? "daily", hour = (d["hour"] as? Int) ?? 6, wd = (d["weekday"] as? Int) ?? 0
        guard Self.validTime(frequency: freq, hour: hour, weekday: wd) else {
            return Self.errorResponse("400 Bad Request", ServerText.say("Dit tijdstip kan niet.", "This is not a valid time."))
        }
        let tz = Self.timezone(d) ?? TimeZone.current.identifier
        let iso = ISO8601DateFormatter()
        // A playlist has one schedule: planning it again replaces the earlier plan.
        let existing = playlistID == nil ? nil : await database.listScheduledMixes().first { $0.playlistID == playlistID }
        let rec = ScheduledMixRecord(
            id: existing?.id ?? UUID().uuidString, playlistID: playlistID, playlistTitle: title.isEmpty ? "Geplande mix" : title,
            frequency: freq, hour: hour, weekday: wd, timezone: tz, requestJSON: reqJSON,
            enabled: (d["enabled"] as? Bool) ?? true,
            nextRunAt: iso.string(from: MixScheduler.nextRunAt(frequency: freq, hour: hour, weekday: wd, timeZoneIdentifier: tz)),
            lastRunAt: firstRun.isEmpty ? nil : iso.string(from: Date()), runningSince: nil, failureCount: 0, lastError: nil,
            costPerRun: 0, createdAt: iso.string(from: Date())
        )
        do { try await database.upsertScheduledMix(rec) } catch {
            return Self.errorResponse("500 Internal Server Error", error.localizedDescription)
        }
        if !firstRun.isEmpty {
            // The mix that is in the playlist now, so its page can tell why each track was chosen.
            let ids = (try? JSONEncoder().encode(firstRun.map(\.ratingKey))) ?? Data("[]".utf8)
            let reasons = Dictionary(firstRun.compactMap { t in t.reason.map { (t.ratingKey, $0) } }, uniquingKeysWith: { a, _ in a })
            try? await database.insertScheduleRun(ScheduleRunRecord(
                id: UUID().uuidString, scheduleID: rec.id, ranAt: iso.string(from: Date()), momentLabel: nil, narrative: narrative,
                trackIDsJSON: String(decoding: ids, as: UTF8.self),
                reasonsJSON: (try? JSONEncoder().encode(reasons)).map { String(decoding: $0, as: UTF8.self) },
                featuresJSON: nil, cost: 0, durationSeconds: 0, outcome: "ok", error: nil))
        }
        return Self.jsonResponse(await scheduleDict(rec))
    }

    /// The tracks of the newest run: why each was chosen, how it sounds and what the listener did with it.
    private func scheduleTracks(_ id: String) async -> (String, Data, String) {
        guard let sched = await database.getScheduledMix(id: id) else {
            return Self.errorResponse("404 Not Found", ServerText.say("Dit schema bestaat niet meer.", "This schedule no longer exists."))
        }
        let request = try? JSONDecoder().decode(SmartMixGenerator.GenerateRequest.self, from: Data(sched.requestJSON.utf8))
        guard let latest = (await database.scheduleRuns(scheduleID: id, limit: 1)).first else {
            return Self.jsonResponse(["tracks": [], "arc": SmartMixGenerator.resolveArc(request?.energyArc, daypart: nil)])
        }
        let ids = MixScheduler.trackIDs(of: latest)
        let reasons = latest.reasonsJSON.flatMap { try? JSONDecoder().decode([String: String].self, from: Data($0.utf8)) } ?? [:]
        let byID = await database.unifiedTracks(ids: ids)
        let views = await listenerView(of: Array(byID.values))
        let banned = await database.bannedTrackIDs(for: id)
        let report = await MixScheduler.listeningReport(
            trackIDs: ids, since: MixScheduler.parseDate(latest.ranAt) ?? Date(), database: database)
        let heard = Set(report.heard), skipped = Set(report.skipped)
        let tracks = ids.compactMap { tid -> [String: Any]? in
            guard let t = byID[tid] else { return nil }
            var d = Self.trackDict(t).merging(views[tid] ?? [:]) { a, _ in a }
            // Runs taken over from MediaSage name their reasons by Plex number.
            d["reason"] = reasons[tid] ?? TrackKey.plexRatingKey(tid).flatMap { reasons[$0] } ?? ""
            d["heard"] = heard.contains(tid)
            d["skipped"] = skipped.contains(tid)
            d["banned"] = banned.contains(tid)
            return d
        }
        let part = latest.momentLabel?.lowercased()
        let daypart = ["ochtend", "middag", "avond", "nacht"].first { part?.hasSuffix($0) ?? false }
        return Self.jsonResponse([
            "run_id": latest.id, "moment_label": Self.orNull(latest.momentLabel), "narrative": Self.orNull(latest.narrative),
            "arc": SmartMixGenerator.resolveArc(request?.energyArc, daypart: daypart ?? request?.momentDaypart), "tracks": tracks,
        ])
    }

    func scheduleDicts(_ list: [ScheduledMixRecord]) async -> [[String: Any]] {
        let totals = await database.scheduleRunTotals()
        return list.map { Self.scheduleDict($0, totals: totals[$0.id]) }
    }

    func scheduleDict(_ s: ScheduledMixRecord) async -> [String: Any] {
        await scheduleDicts([s])[0]
    }

    static func scheduleDict(_ s: ScheduledMixRecord, totals: (cost: Double, lastTracks: Int)?) -> [String: Any] {
        let reqObj = requestObject(s)
        let monthlyFactor: Double = s.frequency == "dayparts" ? (4 * 365.0 / 12.0) : (s.frequency == "weekly" ? (52.0 / 12.0) : (365.0 / 12.0))
        let paused = !s.enabled && s.failureCount >= MixScheduler.maxFailures
        let status: Any = s.lastRunAt == nil ? NSNull() : (s.failureCount > 0 ? "error" : "ok")
        return [
            "id": s.id,
            "playlist_id": orNull(s.playlistID),
            "playlist_title": s.playlistTitle,
            "frequency": s.frequency,
            "hour": s.hour,
            "weekday": s.weekday,
            "timezone": s.timezone,
            "request": reqObj,
            "prompt": reqObj["prompt"] as? String ?? "",
            "enabled": s.enabled,
            "next_run_at": orNull(s.nextRunAt),
            "last_run_at": orNull(s.lastRunAt),
            "is_running": s.runningSince != nil,
            "failure_count": s.failureCount,
            "failures": s.failureCount,
            "last_status": status,
            "last_error": orNull(s.lastError),
            "paused_reason": paused ? "Gepauzeerd na \(s.failureCount) mislukte keren achter elkaar." : NSNull() as Any,
            "last_track_count": totals?.lastTracks ?? 0,
            "total_cost": totals?.cost ?? 0,
            "cost_per_run": s.costPerRun,
            "cost_per_month": s.costPerRun * monthlyFactor,
        ]
    }
}
