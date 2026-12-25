import Foundation

/// Scheduled playlist refresher (daily / weekly / dayparts at 05, 11, 17, 23 local).
/// Port of `mediasage-roon/backend/scheduler.py`.
/// Creates/updates Plex playlists, exports atomic Roon M3U8, uploads CoreGraphics covers,
/// records `schedule_runs`, and emits listening feedback reports for replaced runs.
public actor MixScheduler {

    public static let maxFailures = 3
    public static let staleRunSeconds: TimeInterval = 3600
    public static let daypartRunHours = [5, 11, 17, 23]

    private var inFlight: Set<String> = []

    public init() {}

    /// Computes the next UTC run date after `after` for `daily`, `weekly`, or `dayparts`.
    public static func nextRunAt(
        frequency: String,
        hour: Int,
        weekday: Int,
        timeZoneIdentifier: String = "Europe/Amsterdam",
        after: Date = Date()
    ) -> Date {
        let tz = TimeZone(identifier: timeZoneIdentifier) ?? .current
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz

        if frequency == "dayparts" {
            for dayOffset in [0, 1] {
                guard let day = cal.date(byAdding: .day, value: dayOffset, to: after) else { continue }
                var comps = cal.dateComponents([.year, .month, .day], from: day)
                for h in daypartRunHours {
                    comps.hour = h; comps.minute = 0; comps.second = 0
                    if let slot = cal.date(from: comps), slot > after {
                        return slot
                    }
                }
            }
        }

        var comps = cal.dateComponents([.year, .month, .day], from: after)
        comps.hour = max(0, min(23, hour))
        comps.minute = 0
        comps.second = 0
        var slot = cal.date(from: comps) ?? after.addingTimeInterval(3600)

        if frequency == "weekly" {
            let currentWD = Dayparts.mondayZeroWeekday(slot, timeZone: tz)
            let targetWD = ((weekday % 7) + 7) % 7
            let delta = ((targetWD - currentWD) % 7 + 7) % 7
            slot = cal.date(byAdding: .day, value: delta, to: slot) ?? slot
            if slot <= after {
                slot = cal.date(byAdding: .day, value: 7, to: slot) ?? slot
            }
        } else {
            if slot <= after {
                slot = cal.date(byAdding: .day, value: 1, to: slot) ?? slot
            }
        }
        return slot
    }

    public func runDue(
        database: DatabaseManager,
        tasteModel: TasteModelV2,
        discoveryEngine: DiscoveryCornerEngine,
        plexClient: PlexClient?,
        runLog: RunLogStore = .shared,
        now: Date = Date()
    ) async -> Int {
        let iso = ISO8601DateFormatter()
        let schedules = await database.listScheduledMixes()
        var executed = 0
        for s in schedules where s.enabled {
            guard !inFlight.contains(s.id) else { continue }
            guard let nextStr = s.nextRunAt, let nextDate = iso.date(from: nextStr), nextDate <= now else {
                continue
            }
            if let runningStr = s.runningSince, let rDate = iso.date(from: runningStr),
               now.timeIntervalSince(rDate) < Self.staleRunSeconds {
                continue
            }
            _ = try? await runSchedule(
                id: s.id, database: database, tasteModel: tasteModel,
                discoveryEngine: discoveryEngine, plexClient: plexClient, runLog: runLog
            )
            executed += 1
        }
        return executed
    }

    public func runSchedule(
        id: String,
        database: DatabaseManager,
        tasteModel: TasteModelV2,
        discoveryEngine: DiscoveryCornerEngine,
        plexClient: PlexClient?,
        runLog: RunLogStore = .shared
    ) async throws -> SmartMixGenerator.MixOutput? {
        guard !inFlight.contains(id), var sched = await database.getScheduledMix(id: id) else { return nil }
        inFlight.insert(id)
        defer { inFlight.remove(id) }

        let iso = ISO8601DateFormatter()
        let started = Date()
        sched.runningSince = iso.string(from: started)
        try? await database.upsertScheduledMix(sched)

        do {
            // Log feedback report for previous run before replacing it
            await logPreviousRunFeedback(schedule: sched, database: database, runLog: runLog)

            var req = (try? JSONDecoder().decode(SmartMixGenerator.GenerateRequest.self, from: Data(sched.requestJSON.utf8)))
                ?? SmartMixGenerator.GenerateRequest(prompt: sched.playlistTitle)
            req.scheduleID = sched.id
            req.scheduleName = sched.playlistTitle
            req.saveToHistory = false

            let output = try await SmartMixGenerator.generate(
                request: req, database: database, tasteModel: tasteModel,
                discoveryEngine: discoveryEngine, runLog: runLog
            )

            // Update Plex playlist if configured
            let plexKeys = output.tracks.compactMap { t -> String? in
                let raw = t.ratingKey
                return raw.hasPrefix("plex::") ? String(raw.dropFirst(6)) : (raw.allSatisfy(\.isNumber) ? raw : nil)
            }
            if let plexClient, !plexKeys.isEmpty {
                let targetTitle = (req.momentAuto == true && req.momentTitle != false && output.momentLabel != nil)
                    ? "\(sched.playlistTitle) · \(output.momentLabel!)"
                    : sched.playlistTitle
                if let pid = sched.playlistID, !pid.isEmpty {
                    try? await plexClient.updatePlaylist(playlistID: pid, ratingKeys: plexKeys, summary: output.narrative)
                } else if let created = try? await plexClient.createPlaylist(title: targetTitle, ratingKeys: plexKeys, summary: output.narrative) {
                    sched.playlistID = created.id
                }
                if let pid = sched.playlistID {
                    await uploadCover(plexClient: plexClient, playlistID: pid, tracks: output.tracks,
                                      title: output.momentLabel?.capitalized ?? sched.playlistTitle,
                                      subtitle: sched.playlistTitle)
                }
            }

            // Export atomic M3U8 to Roon watched folder
            if RoonM3U8Exporter.isEnabled {
                let allMeta = await database.unifiedTrackRows()
                let pathMap = Dictionary(allMeta.compactMap { m in m.filePath.map { (m.id, $0) } }, uniquingKeysWith: { a, _ in a })
                let m3uTracks = output.tracks.compactMap { t -> RoonM3U8Exporter.TrackItem? in
                    guard let fp = pathMap[t.ratingKey] else { return nil }
                    return RoonM3U8Exporter.TrackItem(
                        filePath: fp, artist: t.artist, title: t.title, durationSeconds: (t.durationMs ?? 0) / 1000
                    )
                }
                _ = RoonM3U8Exporter.writePlaylist(name: sched.playlistTitle, tracks: m3uTracks)
            }

            let dur = Date().timeIntervalSince(started)
            let idsJSON = String(data: (try? JSONEncoder().encode(output.tracks.map(\.ratingKey))) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
            let reasonsJSON = String(data: (try? JSONEncoder().encode(output.trackReasons)) ?? Data("{}".utf8), encoding: .utf8)
            try? await database.insertScheduleRun(ScheduleRunRecord(
                id: output.runID, scheduleID: sched.id, ranAt: iso.string(from: Date()),
                momentLabel: output.momentLabel, narrative: output.narrative,
                trackIDsJSON: idsJSON, reasonsJSON: reasonsJSON, featuresJSON: nil,
                cost: output.estimatedCost, durationSeconds: dur, outcome: "ok", error: nil
            ))

            sched.lastRunAt = iso.string(from: Date())
            sched.runningSince = nil
            sched.failureCount = 0
            sched.lastError = nil
            sched.costPerRun = output.estimatedCost
            sched.nextRunAt = iso.string(from: Self.nextRunAt(
                frequency: sched.frequency, hour: sched.hour, weekday: sched.weekday, timeZoneIdentifier: sched.timezone
            ))
            try? await database.upsertScheduledMix(sched)

            runLog.write(kind: "refreshes", record: [
                "schedule_id": sched.id, "schedule": sched.playlistTitle, "run_id": output.runID,
                "duration_s": (dur * 100).rounded() / 100, "outcome": "ok", "tracks": output.tracks.count,
            ])
            return output
        } catch {
            sched.runningSince = nil
            sched.failureCount += 1
            sched.lastError = error.localizedDescription
            if sched.failureCount >= Self.maxFailures { sched.enabled = false }
            sched.nextRunAt = iso.string(from: Self.nextRunAt(
                frequency: sched.frequency, hour: sched.hour, weekday: sched.weekday, timeZoneIdentifier: sched.timezone
            ))
            try? await database.upsertScheduledMix(sched)
            runLog.write(kind: "refreshes", record: [
                "schedule_id": sched.id, "schedule": sched.playlistTitle, "outcome": "error", "error": error.localizedDescription,
            ])
            throw error
        }
    }

    public static func createDagdeelmix(database: DatabaseManager, taste: String = "", trackCount: Int = 25) async throws -> ScheduledMixRecord {
        let iso = ISO8601DateFormatter()
        let req = SmartMixGenerator.GenerateRequest(
            prompt: Dayparts.promptFor(taste: taste),
            trackCount: trackCount, seasonal: "subtle", momentAuto: true, useWeather: true, energyArc: "auto"
        )
        let reqJSON = String(data: try JSONEncoder().encode(req), encoding: .utf8) ?? "{}"
        let record = ScheduledMixRecord(
            id: "dagdeelmix", playlistID: nil, playlistTitle: Dayparts.defaultTitle,
            frequency: "dayparts", hour: 5, weekday: 0, timezone: "Europe/Amsterdam",
            requestJSON: reqJSON, enabled: true,
            nextRunAt: iso.string(from: nextRunAt(frequency: "dayparts", hour: 5, weekday: 0)),
            lastRunAt: nil, runningSince: nil, failureCount: 0, lastError: nil, costPerRun: 0,
            createdAt: iso.string(from: Date())
        )
        try await database.upsertScheduledMix(record)
        return record
    }

    public static func createOntdekkingsmix(database: DatabaseManager, weekday: Int = 4, hour: Int = 7, trackCount: Int = 25) async throws -> ScheduledMixRecord {
        let iso = ISO8601DateFormatter()
        let req = SmartMixGenerator.GenerateRequest(
            prompt: "Verrassende nummers uit een onderbelichte hoek van je muziekbibliotheek.",
            trackCount: trackCount, seasonal: "off", useWeather: false, energyArc: "steady", discovery: true
        )
        let reqJSON = String(data: try JSONEncoder().encode(req), encoding: .utf8) ?? "{}"
        let record = ScheduledMixRecord(
            id: "ontdekkingsmix", playlistID: nil, playlistTitle: DiscoveryCornerEngine.defaultTitle,
            frequency: "weekly", hour: hour, weekday: weekday, timezone: "Europe/Amsterdam",
            requestJSON: reqJSON, enabled: true,
            nextRunAt: iso.string(from: nextRunAt(frequency: "weekly", hour: hour, weekday: weekday)),
            lastRunAt: nil, runningSince: nil, failureCount: 0, lastError: nil, costPerRun: 0,
            createdAt: iso.string(from: Date())
        )
        try await database.upsertScheduledMix(record)
        return record
    }

    private func logPreviousRunFeedback(schedule: ScheduledMixRecord, database: DatabaseManager, runLog: RunLogStore) async {
        guard let lastRun = (await database.scheduleRuns(scheduleID: schedule.id, limit: 1)).first,
              let ranDate = ISO8601DateFormatter().date(from: lastRun.ranAt) else { return }
        let ids = (try? JSONDecoder().decode([String].self, from: Data(lastRun.trackIDsJSON.utf8))) ?? []
        guard !ids.isEmpty else { return }
        let events = await database.roonPlayEvents(since: Int(ranDate.timeIntervalSince1970))
        let idSet = Set(ids)
        var heard: Set<String> = []
        var skipped: Set<String> = []
        for e in events {
            guard let tid = e.trackID, idSet.contains(tid) else { continue }
            if e.outcome == .skipped { skipped.insert(tid) }
            else if e.outcome == .heard || e.outcome == .completed { heard.insert(tid) }
        }
        if !heard.isEmpty || !skipped.isEmpty {
            runLog.write(kind: "feedback", record: [
                "run_id": lastRun.id, "schedule_id": schedule.id,
                "heard": heard.count, "skipped": skipped.count,
                "heard_keys": Array(heard), "skipped_keys": Array(skipped), "in_order": true,
            ])
        }
    }

    private func uploadCover(
        plexClient: PlexClient, playlistID: String, tracks: [SmartMixGenerator.GeneratedTrackDTO],
        title: String, subtitle: String
    ) async {
        var albumKeys: [String] = []
        for t in tracks {
            if let img = t.imageKey {
                let raw = img.hasPrefix("plex::") ? String(img.dropFirst(6)) : img
                if !raw.isEmpty && !albumKeys.contains(raw) { albumKeys.append(raw) }
            }
            if albumKeys.count >= 4 { break }
        }
        var imgs: [Data] = []
        for ak in albumKeys {
            if let data = try? await plexClient.albumArtData(albumRatingKey: ak, size: 300) {
                imgs.append(data)
            }
        }
        if let png = PlaylistCoverRenderer.render(images: imgs, title: title, subtitle: subtitle) {
            try? await plexClient.uploadPlaylistPoster(playlistID: playlistID, pngData: png)
        }
    }
}
