import AudioAnalysis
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

    /// Runs whose tracks a refresh stays away from, so a playlist keeps bringing other music.
    static let runsToAvoid = ["dayparts": 28, "daily": 7, "weekly": 2]

    /// "Dagdeelmix · Zaterdagavond" → "Dagdeelmix".
    public static func baseTitle(_ title: String) -> String {
        let base = title.replacingOccurrences(
            of: #"\s·\s\S+(?:ochtend|middag|avond|nacht)$"#, with: "", options: [.regularExpression, .caseInsensitive]
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        return base.isEmpty ? title : base
    }

    /// "Dagdeelmix · Zaterdagavond" + "zondagochtend" → "Dagdeelmix · Zondagochtend"; the base name is kept.
    public static func momentTitle(_ title: String, label: String?) -> String {
        guard let label, !label.isEmpty else { return baseTitle(title) }
        return "\(baseTitle(title)) · \(label.prefix(1).uppercased() + label.dropFirst())"
    }

    public func runDue(
        database: DatabaseManager,
        tasteModel: TasteModelV2,
        discoveryEngine: DiscoveryCornerEngine,
        plexClient: PlexClient?,
        runLog: RunLogStore = .shared,
        textEmbed: (@Sendable (String) -> [Float]?)? = nil,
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
                discoveryEngine: discoveryEngine, plexClient: plexClient, runLog: runLog, textEmbed: textEmbed,
                onTime: true
            )
            executed += 1
        }
        return executed
    }

    /// Makes the mix again and puts it in Plex and in Roon's folder. The old playlist stays as it is until the
    /// new one is complete; whatever goes wrong is stored on the schedule and thrown.
    public func runSchedule(
        id: String,
        database: DatabaseManager,
        tasteModel: TasteModelV2,
        discoveryEngine: DiscoveryCornerEngine,
        plexClient: PlexClient?,
        runLog: RunLogStore = .shared,
        textEmbed: (@Sendable (String) -> [Float]?)? = nil,
        llmConfig: LLMConfig = LLMConfigStore.load(),
        askAI: SmartMixGenerator.AskAI? = nil,
        onTime: Bool = false
    ) async throws -> SmartMixGenerator.MixOutput? {
        guard !inFlight.contains(id), var sched = await database.getScheduledMix(id: id) else { return nil }
        inFlight.insert(id)
        defer { inFlight.remove(id) }

        let iso = ISO8601DateFormatter()
        let started = Date()
        sched.runningSince = iso.string(from: started)
        try? await database.upsertScheduledMix(sched)
        var spent = 0.0

        do {
            // Before asking the AI: without Plex OR a Roon M3U8 folder, the answer could not be saved anywhere.
            var previous: [String] = []
            if let plexClient {
                do {
                    if let pid = sched.playlistID, !pid.isEmpty {
                        previous = try await plexClient.playlistTrackKeys(playlistID: pid).map(TrackKey.internalID)
                    } else {
                        _ = try await plexClient.machineIdentifier()
                    }
                } catch PlexClient.PlexError.http(404) {
                    // Thrown away in Plex: this run makes a new one.
                    sched.playlistID = nil
                } catch {
                    throw MixError.plexUnavailable(error.localizedDescription)
                }
            } else if !RoonM3U8Exporter.isEnabled {
                throw MixError.noPlaylistDestination
            }

            // Log feedback report for previous run before replacing it
            await logPreviousRunFeedback(schedule: sched, database: database, runLog: runLog)

            var req = (try? JSONDecoder().decode(SmartMixGenerator.GenerateRequest.self, from: Data(sched.requestJSON.utf8)))
                ?? SmartMixGenerator.GenerateRequest(prompt: Self.baseTitle(sched.playlistTitle))
            req.scheduleID = sched.id
            req.scheduleName = sched.playlistTitle
            req.saveToHistory = false
            let earlier = await database.scheduleRuns(scheduleID: sched.id, limit: Self.runsToAvoid[sched.frequency] ?? 2)
                .flatMap { Self.trackIDs(of: $0) }
            req.leaveOutKeys = Array(Set((req.leaveOutKeys ?? []) + previous + earlier))

            let output = try await SmartMixGenerator.generate(
                request: req, database: database, tasteModel: tasteModel, discoveryEngine: discoveryEngine,
                runLog: runLog, llmConfig: llmConfig, textEmbed: textEmbed, askAI: askAI
            )
            spent = output.estimatedCost

            let oldTitle = sched.playlistTitle
            let title = req.momentAuto == true && req.momentTitle != false && output.momentLabel != nil
                ? Self.momentTitle(oldTitle, label: output.momentLabel) : oldTitle
            let summary = [output.momentLabel, output.narrative].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")

            var roonError: String?
            if let plexClient {
                let plexKeys = output.tracks.compactMap { TrackKey.plexRatingKey($0.ratingKey) }
                guard !plexKeys.isEmpty else { throw MixError.nothingPlayableInPlex }
                do {
                    if let pid = sched.playlistID, !pid.isEmpty {
                        try await plexClient.updatePlaylist(playlistID: pid, ratingKeys: plexKeys, summary: summary)
                        if title != oldTitle { try await plexClient.renamePlaylist(playlistID: pid, title: title) }
                    } else {
                        sched.playlistID = try await plexClient.createPlaylist(
                            title: title, ratingKeys: plexKeys, summary: summary).id
                    }
                } catch {
                    throw MixError.plexUnavailable(error.localizedDescription)
                }
                sched.playlistTitle = title

                if let pid = sched.playlistID {
                    let base = Self.baseTitle(title)
                    let label = output.momentLabel.map { $0.prefix(1).uppercased() + $0.dropFirst() }
                    await Self.uploadCover(plexClient: plexClient, playlistID: pid, albumKeys: output.tracks.compactMap(\.imageKey),
                                      title: label ?? base, subtitle: label == nil ? "" : base)
                }

                // Export atomic M3U8 to Roon watched folder
                if RoonM3U8Exporter.isEnabled {
                    if title != oldTitle { RoonM3U8Exporter.renamePlaylist(old: oldTitle, new: title) }
                    let written = await RoonM3U8Exporter.write(name: title, trackIDs: output.tracks.map(\.ratingKey), database: database)
                    if !written.written { roonError = "Plex is bijgewerkt, maar het bestand voor Roon lukte niet: \(written.error ?? "onbekende fout")" }
                }
            } else {
                // Roon-only mode: write the M3U8 playlist as the primary output.
                if title != oldTitle { RoonM3U8Exporter.renamePlaylist(old: oldTitle, new: title) }
                let written = await RoonM3U8Exporter.write(name: title, trackIDs: output.tracks.map(\.ratingKey), database: database)
                guard written.written else {
                    throw MixError.noPlaylistDestination
                }
                sched.playlistTitle = title
            }

            let dur = Date().timeIntervalSince(started)
            let idsJSON = String(data: (try? JSONEncoder().encode(output.tracks.map(\.ratingKey))) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
            let reasonsJSON = String(data: (try? JSONEncoder().encode(output.trackReasons)) ?? Data("{}".utf8), encoding: .utf8)
            try await database.insertScheduleRun(ScheduleRunRecord(
                id: output.runID, scheduleID: sched.id, ranAt: iso.string(from: Date()),
                momentLabel: output.momentLabel, narrative: output.narrative,
                trackIDsJSON: idsJSON, reasonsJSON: reasonsJSON, featuresJSON: nil,
                cost: output.estimatedCost, durationSeconds: dur, outcome: "ok", error: roonError
            ))
            let playlistID = sched.playlistID
            await finish(id: sched.id, database: database) { s in
                s.playlistID = playlistID
                // Renamed by the listener while this ran? Then that name stays.
                if s.playlistTitle == oldTitle { s.playlistTitle = title }
                s.failureCount = 0
                s.lastError = roonError
                s.costPerRun = output.estimatedCost
            }
            runLog.write(kind: "refreshes", record: [
                "schedule_id": sched.id, "schedule": title, "run_id": output.runID, "cost": output.estimatedCost,
                "duration_s": (dur * 100).rounded() / 100, "outcome": "ok", "tracks": output.tracks.count,
                "error": roonError as Any? ?? NSNull(),
            ])
            // Only when its hour has come: refreshing a mix by hand must not start the music.
            if onTime { await playOnTime(sched, output: output, database: database, runLog: runLog) }
            return output
        } catch {
            let message = error.localizedDescription
            let outage = Self.isOutage(error)
            await finish(id: sched.id, database: database) { s in
                s.failureCount += 1
                s.lastError = message
                // A provider or Plex that is down for a while is no reason to stop the schedule for good.
                if s.failureCount >= Self.maxFailures, !outage { s.enabled = false }
            }
            runLog.write(kind: "refreshes", record: [
                "schedule_id": sched.id, "schedule": sched.playlistTitle, "outcome": "error", "error": message,
                "cost": spent, "duration_s": Date().timeIntervalSince(started).rounded(),
            ])
            throw error
        }
    }

    /// Trouble that is not the schedule's fault: Plex or the AI provider cannot be reached, or the network is down.
    /// Such a failure is counted and shown, but a schedule is only switched off for the others.
    static func isOutage(_ error: Error) -> Bool {
        if error is LLMError || error is URLError { return true }
        if let mix = error as? MixError {
            switch mix {
            case .plexUnavailable, .aiFailed, .aiNotConfigured, .emptyLibrary: return true
            default: return false
            }
        }
        return false
    }

    /// The Roon zone a schedule starts in by itself (`play_zone` in its request: a name or an id), nil when it only refreshes.
    static func playZone(of s: ScheduledMixRecord) -> String? {
        let request = (try? JSONSerialization.jsonObject(with: Data(s.requestJSON.utf8))) as? [String: Any]
        return (request?["play_zone"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Starts the mix in its zone, unless something plays there already. A name is kept next to the id because Roon
    /// gives a zone another id when its speakers are grouped.
    private func playOnTime(_ s: ScheduledMixRecord, output: SmartMixGenerator.MixOutput, database: DatabaseManager,
                            runLog: RunLogStore) async {
        guard let wanted = Self.playZone(of: s) else { return }
        let zone = await MainActor.run { RoonClient.shared.zones.first { $0.id == wanted || $0.displayName == wanted } }
        var log: [String: Any] = ["schedule_id": s.id, "schedule": s.playlistTitle, "zone": wanted, "command": "programme"]
        if let zone, zone.state != .playing {
            let byID = await database.unifiedTracks(ids: output.tracks.map(\.ratingKey))
            let tracks = output.tracks.compactMap { byID[$0.ratingKey] }.map(UnifiedAPIRouter.roonRecord)
            do { try await RoonClient.shared.playInZone(tracks, zoneID: zone.id); log["ok"] = true } catch {
                log["ok"] = false; log["error"] = error.localizedDescription
            }
        } else {
            log["ok"] = false
            log["error"] = zone == nil ? "Zone niet gevonden." : "In deze zone speelde al muziek."
        }
        runLog.write(kind: "roon", record: log)
    }

    /// Writes the outcome onto the schedule as it is now: a run takes a minute or two, and what the listener
    /// changed meanwhile (switched off, another hour) must survive.
    private func finish(id: String, database: DatabaseManager, _ change: (inout ScheduledMixRecord) -> Void) async {
        guard var s = await database.getScheduledMix(id: id) else { return }
        change(&s)
        let iso = ISO8601DateFormatter()
        s.runningSince = nil
        s.lastRunAt = iso.string(from: Date())
        s.nextRunAt = iso.string(from: Self.nextRunAt(
            frequency: s.frequency, hour: s.hour, weekday: s.weekday, timeZoneIdentifier: s.timezone))
        try? await database.upsertScheduledMix(s)
    }

    static func trackIDs(of run: ScheduleRunRecord) -> [String] {
        ((try? JSONDecoder().decode([String].self, from: Data(run.trackIDsJSON.utf8))) ?? []).map(TrackKey.internalID)
    }

    private static func request(of s: ScheduledMixRecord) -> SmartMixGenerator.GenerateRequest? {
        try? JSONDecoder().decode(SmartMixGenerator.GenerateRequest.self, from: Data(s.requestJSON.utf8))
    }

    public static func isDagdeelmix(_ s: ScheduledMixRecord) -> Bool { s.frequency == "dayparts" }
    public static func isOntdekkingsmix(_ s: ScheduledMixRecord) -> Bool {
        s.id == "ontdekkingsmix" || request(of: s)?.discovery == true
    }
    static func isDayMix(_ s: ScheduledMixRecord) -> Bool { request(of: s)?.dayMix == true }

    /// The existing schedule of this kind with the new settings, or a new one. Asking twice must not leave two
    /// playlists that both refresh (and both cost money).
    private static func upsert(
        existing: ScheduledMixRecord?, id: String, title: String?, defaultTitle: String, frequency: String,
        hour: Int, weekday: Int, timezone: String, request: SmartMixGenerator.GenerateRequest, database: DatabaseManager
    ) async throws -> ScheduledMixRecord {
        let iso = ISO8601DateFormatter()
        let wanted = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var record = existing ?? ScheduledMixRecord(
            id: id, playlistID: nil, playlistTitle: wanted.isEmpty ? defaultTitle : wanted,
            frequency: frequency, hour: hour, weekday: weekday, timezone: timezone,
            requestJSON: "{}", enabled: true, nextRunAt: nil, lastRunAt: nil, runningSince: nil,
            failureCount: 0, lastError: nil, costPerRun: 0, createdAt: iso.string(from: Date())
        )
        record.frequency = frequency
        record.hour = hour
        record.weekday = weekday
        record.timezone = timezone
        record.enabled = true
        record.failureCount = 0
        record.requestJSON = String(data: try JSONEncoder().encode(request), encoding: .utf8) ?? "{}"
        record.nextRunAt = iso.string(from: nextRunAt(
            frequency: frequency, hour: hour, weekday: weekday, timeZoneIdentifier: timezone))
        try await database.upsertScheduledMix(record)
        return record
    }

    public static func createDagdeelmix(
        database: DatabaseManager, title: String? = nil, taste: String = "", trackCount: Int = 25,
        seasonal: String = "subtle", timezone: String = "Europe/Amsterdam"
    ) async throws -> ScheduledMixRecord {
        try await upsert(
            existing: await database.listScheduledMixes().first(where: isDagdeelmix), id: "dagdeelmix",
            title: title, defaultTitle: Dayparts.defaultTitle, frequency: "dayparts", hour: 5, weekday: 0, timezone: timezone,
            request: .init(prompt: Dayparts.promptFor(taste: taste), trackCount: trackCount, seasonal: seasonal,
                           momentAuto: true, useWeather: true, energyArc: "auto"),
            database: database
        )
    }

    public static func createOntdekkingsmix(
        database: DatabaseManager, title: String? = nil, weekday: Int = 4, hour: Int = 7, trackCount: Int = 25,
        timezone: String = "Europe/Amsterdam"
    ) async throws -> ScheduledMixRecord {
        try await upsert(
            existing: await database.listScheduledMixes().first(where: isOntdekkingsmix), id: "ontdekkingsmix",
            title: title, defaultTitle: DiscoveryCornerEngine.defaultTitle, frequency: "weekly", hour: hour,
            weekday: weekday, timezone: timezone,
            request: .init(prompt: "Verrassende nummers uit een onderbelichte hoek van je muziekbibliotheek.",
                           trackCount: trackCount, seasonal: "off", useWeather: false, energyArc: "steady", discovery: true),
            database: database
        )
    }

    /// Every morning a playlist about today: see `DayMix`.
    static func createDayMix(
        database: DatabaseManager, hour: Int = 6, trackCount: Int = 25, timezone: String = "Europe/Amsterdam"
    ) async throws -> ScheduledMixRecord {
        var request = SmartMixGenerator.GenerateRequest(
            prompt: "Muziek die iets met vandaag te maken heeft.", trackCount: trackCount, seasonal: "subtle", useWeather: true, energyArc: "steady")
        request.dayMix = true
        return try await upsert(
            existing: await database.listScheduledMixes().first(where: isDayMix), id: "dagmix",
            title: nil, defaultTitle: DayMix.defaultTitle, frequency: "daily", hour: hour, weekday: 0, timezone: timezone,
            request: request, database: database
        )
    }

    /// How a playlist (its tracks in order) was listened to in a period.
    public struct ListeningReport: Sendable {
        public var total = 0
        public var heard: [String] = []
        public var skipped: [String] = []
        public var inOrder = false

        public var dict: [String: Any] {
            ["total": total, "heard": heard.count, "skipped": skipped.count, "uncertain": 0, "in_order": inOrder,
             "source": "roon", "heard_keys": heard, "skipped_keys": skipped]
        }

        /// Without the lists of tracks.
        public var summary: [String: Any] { dict.filter { !$0.key.hasSuffix("_keys") } }
    }

    public static func listeningReport(
        trackIDs: [String], since: Date, until: Date = .distantFuture, database: DatabaseManager
    ) async -> ListeningReport {
        var report = ListeningReport()
        report.total = trackIDs.count
        guard !trackIDs.isEmpty else { return report }
        let position = Dictionary(trackIDs.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        // A play can be stored under another copy of the song, so compare by song.
        let keys = await database.matchKeysByTrackID(trackIDs)
        let byMatch = Dictionary(keys.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
        func own(_ id: String?, artist: String?, album: String?, title: String?) -> String? {
            if let id, position[TrackKey.internalID(id)] != nil { return TrackKey.internalID(id) }
            return byMatch[TrackIdentity.matchKey(artist: artist, album: album, title: title ?? "")]
                ?? byMatch[TrackIdentity.matchKey(artist: artist, album: nil, title: title ?? "")]
        }
        let from = since.timeIntervalSince1970
        let to = until == .distantFuture ? Date().timeIntervalSince1970 : until.timeIntervalSince1970
        var heardAt: [String: Double] = [:]
        var skipped: Set<String> = []
        for e in await database.roonPlayEvents(since: Int(from), until: Int(to)) {
            guard let id = own(e.trackID, artist: e.artist, album: e.album, title: e.title) else { continue }
            if e.outcome == .heard || e.outcome == .completed {
                if heardAt[id] == nil { heardAt[id] = Double(e.startedAt) }
            } else if e.outcome == .skipped {
                skipped.insert(id)
            }
        }
        for l in await database.combinedListenHistory(since: from, until: to) {
            guard let id = own(l.trackID, artist: l.artist, album: nil, title: l.title),
                  heardAt[id] == nil, !skipped.contains(id) else { continue }
            heardAt[id] = l.timestamp
        }
        report.heard = trackIDs.filter { heardAt[$0] != nil }
        report.skipped = trackIDs.filter { skipped.contains($0) && heardAt[$0] == nil }
        let byTime = report.heard.sorted { heardAt[$0]! < heardAt[$1]! }
        if byTime.count >= 3 {
            let rising = zip(byTime, byTime.dropFirst()).filter { position[$1]! > position[$0]! }.count
            report.inOrder = Double(rising) >= 0.7 * Double(byTime.count - 1)
        }
        return report
    }

    private func logPreviousRunFeedback(schedule: ScheduledMixRecord, database: DatabaseManager, runLog: RunLogStore) async {
        guard let lastRun = (await database.scheduleRuns(scheduleID: schedule.id, limit: 1)).first,
              let ranDate = Self.parseDate(lastRun.ranAt) else { return }
        let report = await Self.listeningReport(trackIDs: Self.trackIDs(of: lastRun), since: ranDate, database: database)
        guard !report.heard.isEmpty || !report.skipped.isEmpty else { return }
        runLog.write(kind: "feedback", record: report.dict.merging([
            "run_id": lastRun.id, "schedule_id": schedule.id, "schedule": schedule.playlistTitle, "since": lastRun.ranAt,
        ]) { a, _ in a })
    }

    /// Dates of runs taken over from MediaSage carry fractions of a second.
    static func parseDate(_ text: String) -> Date? {
        if let d = ISO8601DateFormatter().date(from: text) { return d }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: text)
    }

    /// The Plex albums behind the tracks, each once and in order. A track's image key carries more than the album
    /// ("plex::174035|artist…"), so only the part before the bar counts.
    static func coverAlbums(_ keys: [String]) -> [String] {
        var seen: Set<String> = []
        return keys.compactMap { TrackKey.plexRatingKey(String($0.prefix { $0 != "|" })) }.filter { seen.insert($0).inserted }
    }

    /// A cover from the playlist's own albums, with its name on it.
    @discardableResult
    static func uploadCover(
        plexClient: PlexClient, playlistID: String, albumKeys: [String], title: String, subtitle: String
    ) async -> Bool {
        var images: [Data] = []
        for key in coverAlbums(albumKeys) where images.count < 4 {
            if let data = try? await plexClient.albumArtData(albumRatingKey: key, size: 300) { images.append(data) }
        }
        // Without a single picture the cover would be a black square; Plex's own collage is better than that.
        guard !images.isEmpty else {
            Log.warning("No album art for the cover of '\(title)'; Plex keeps the one it has", category: .network)
            return false
        }
        guard let png = PlaylistCoverRenderer.render(images: images, title: title, subtitle: subtitle) else { return false }
        return (try? await plexClient.uploadPlaylistPoster(playlistID: playlistID, pngData: png)) != nil
    }
}
