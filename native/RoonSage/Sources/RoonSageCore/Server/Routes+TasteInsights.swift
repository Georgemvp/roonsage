import AudioAnalysis
import Foundation

extension UnifiedAPIRouter {

    func handleTasteInsightsRoutes(method: String, path: String, query: [String: String], body: Data) async -> (String, Data, String)? {
        // Logs
        if method == "GET", path.hasPrefix("/api/logs/") {
            let kind = String(path.dropFirst("/api/logs/".count))
            guard ["runs", "refreshes", "feedback", "votes", "roon", "plays"].contains(kind) else {
                return Self.errorResponse("404 Not Found", "Unknown log")
            }
            let limit = min(1000, max(1, Int(query["limit"] ?? "50") ?? 50))
            let records = runLog.read(kind: kind, limit: limit, scheduleID: query["schedule_id"], runID: query["run_id"])
            return Self.jsonResponse(["records": records])
        }

        // Taste profile (MacStatus + Webapp + iOS compatible)
        if method == "GET", path == "/api/taste/profile" {
            let profile = await profile()
            let hist = await history()
            let outcomes = RunInsightsEngine.groupOutcomes(store: runLog)
            let targetShares = ListenerBalance.sampleShares(ownMix: hist.ownMix, outcomes: outcomes, seed: 7)
            let tasteStatus = await tasteModel.status(database: database)
            // In typed pieces: as one literal it is too slow to type-check on the build machine.
            let own: [String: Double] = hist.ownMix.mapValues { ($0 * 100).rounded() / 100 }
            let target: [String: Double] = targetShares.mapValues { ($0 * 100).rounded() / 100 }
            var results: [String: [String: Int]] = [:]
            for g in ListenerBalance.groups {
                results[g] = ["heard": outcomes[g]?.heard ?? 0, "skipped": outcomes[g]?.skipped ?? 0]
            }
            let about: [String: Any] = [
                "lately": profile.lately, "favourites": profile.favourites, "finds": profile.finds,
                "genres": profile.genres, "years": profile.years, "skipped": profile.skipped,
            ]
            let answer: [String: Any] = [
                "own": own, "target": target, "results": results, "model": tasteStatus,
                "albums": profile.albums, "profile": about,
            ]
            return Self.jsonResponse(answer)
        }

        // Per-track taste & group (MacStatus compatible)
        if method == "GET", path == "/api/tracks/taste" {
            let wanted = Self.keys(query)
            let byID = await database.unifiedTracks(ids: wanted.map(TrackKey.internalID))
            let views = await listenerView(of: Array(byID.values))
            // Answered under the key that was asked for: MacStatus knows Plex numbers, the app library ids.
            return Self.jsonResponse(["tracks": Dictionary(wanted.map { k in
                (k, views[TrackKey.internalID(k)] ?? ["favourite": false])
            }, uniquingKeysWith: { a, _ in a })])
        }

        // Per-track sound summary (MacStatus compatible)
        if method == "GET", path == "/api/tracks/sound" {
            let wanted = Self.keys(query)
            let byID = await database.unifiedTracks(ids: wanted.map(TrackKey.internalID))
            var out: [String: [String: Any]] = [:]
            for k in wanted {
                guard let t = byID[TrackKey.internalID(k)] else { continue }
                let sureBPM = (t.bpmConfidence ?? 0) >= 0.5 ? t.bpm.map { Int($0.rounded()) } : nil
                out[k] = ["bpm": Self.orNull(sureBPM), "camelot": Self.orNull(t.camelot),
                          "energy": Self.orNull(t.energy.map(Self.round2))]
            }
            return Self.jsonResponse(["tracks": out])
        }

        // Insights
        if method == "GET", path == "/api/insights" {
            let days = min(365, max(1, Int(query["days"] ?? "30") ?? 30))
            let rep = RunInsightsEngine.analyse(store: runLog, days: days)
            return Self.jsonResponse(rep)
        }

        // Listening endpoints
        if method == "GET", path == "/api/listening/ideas" {
            let ideas = await ideas()
            let profile = await profile()
            return Self.jsonResponse([
                "moment": ideas.moment, "lately": ideas.lately, "missed": ideas.missed,
                "favourites": profile.favourites, "finds": profile.finds, "genres": profile.genres,
            ])
        }
        if method == "GET", path == "/api/listening/recent" {
            return Self.jsonResponse(await recentListens(days: 30, count: min(100, Int(query["limit"] ?? "24") ?? 24)))
        }
        if method == "GET", path == "/api/listening/week" {
            return Self.jsonResponse(await weekSummary(days: min(31, max(1, Int(query["days"] ?? "7") ?? 7))))
        }
        if method == "GET", path == "/api/listening" {
            var playlists: [String: Any] = [:]
            let feedback = runLog.read(kind: "feedback", limit: 300)
            for s in await database.listScheduledMixes() {
                guard let run = (await database.scheduleRuns(scheduleID: s.id, limit: 1)).first,
                      let since = MixScheduler.parseDate(run.ranAt) else { continue }
                let ids = MixScheduler.trackIDs(of: run)
                let tracks = await database.unifiedTracks(ids: ids)
                var current = await MixScheduler.listeningReport(trackIDs: ids, since: since, database: database).summary
                current["energy"] = ids.compactMap { tracks[$0]?.energy.map(Self.round2) }
                let previous = feedback.first { ($0["schedule_id"] as? String) == s.id }
                playlists[s.id] = ["current": current, "previous": Self.orNull(previous.map(Self.reportSummary))]
            }
            return Self.jsonResponse(["status": await listeningStatus(), "playlists": playlists])
        }

        return nil
    }

    static func keys(_ query: [String: String]) -> [String] {
        Array((query["keys"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.prefix(200))
    }

    /// A feedback log line without its key lists.
    static func reportSummary(_ line: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        for k in ["total", "heard", "skipped", "uncertain", "in_order", "source", "last_heard"] { out[k] = orNull(line[k]) }
        return out
    }

    func listeningStatus() async -> [String: Any] {
        let hist = await history()
        let user = (UserDefaults.standard.string(forKey: "listenbrainz_user") ?? "").trimmingCharacters(in: .whitespaces)
        let db = database
        let week = await cache.value("week-count", seconds: 300) {
            await db.combinedListenHistory(since: Date().timeIntervalSince1970 - 7 * 86_400).count
        }
        let roon = await database.roonPlaySummary(days: 7)
        let iso = ISO8601DateFormatter()
        return [
            "enabled": !user.isEmpty || hist.listens > 0,
            "user": user,
            "listens": hist.listens,
            "matched": hist.matched,
            "last_7_days": week,
            "newest": Self.orNull(hist.newest.map { iso.string(from: Date(timeIntervalSince1970: $0)) }),
            "synced_at": Self.orNull(UserDefaults.standard.string(forKey: "listenbrainz_listens_synced_at")),
            "error": Self.orNull(UserDefaults.standard.string(forKey: "listenbrainz_listens_error")),
            "history_complete": true,
            "recommendations": await database.listenBrainzRecState(),
            "roon_plays": ["last_7_days": roon.byOutcome, "total": roon.total, "newest": Self.orNull(roon.newest)] as [String: Any],
        ]
    }

    struct Ideas: Sendable { var moment: [String] = [], lately: [String] = [], missed: [String] = [] }

    /// Artists to start a mix from: played at this moment of the week, played lately, and loved but not heard for
    /// months. Each appears once, in the first list that has it.
    func ideas(now: Date = Date()) async -> Ideas {
        let db = database
        return await cache.value("ideas", seconds: 1800, stale: 21_600) {
            let moment = Dayparts.at(now), end = now.timeIntervalSince1970
            var atMoment: [String: Int] = [:], lately: [String: Int] = [:], before: [String: Int] = [:]
            var last: [String: Double] = [:], names: [String: String] = [:]
            for l in await db.combinedListenHistory() where !l.artist.isEmpty {
                let a = TrackIdentity.normalisedPrimaryArtist(l.artist)
                guard !a.isEmpty, a != "various artists" else { continue }
                if names[a].map({ l.artist.count < $0.count }) ?? true { names[a] = l.artist }
                last[a] = l.timestamp
                if l.timestamp > end - 14 * 86_400 { lately[a, default: 0] += 1 }
                if l.timestamp <= end - 120 * 86_400 {
                    before[a, default: 0] += 1
                } else {
                    let m = Dayparts.at(Date(timeIntervalSince1970: l.timestamp))
                    if m.weekday == moment.weekday, m.daypart == moment.daypart { atMoment[a, default: 0] += 1 }
                }
            }
            var seen: Set<String> = []
            func top(_ counts: [String: Int], least: Int, _ ok: (String) -> Bool = { _ in true }) -> [String] {
                let picked = counts.filter { $0.value >= least && !seen.contains($0.key) && ok($0.key) }
                    .sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(8).map(\.key)
                seen.formUnion(picked)
                return picked.compactMap { names[$0] }
            }
            var out = Ideas()
            out.moment = top(atMoment, least: 3)
            out.lately = top(lately, least: 3)
            out.missed = top(before, least: 8) { (last[$0] ?? 0) <= end - 120 * 86_400 }
            return out
        }
    }

    func recentListens(days: Int, count: Int) async -> [String: Any] {
        let heard = await database.combinedListenHistory(since: Date().timeIntervalSince1970 - Double(days) * 86_400)
        let albums = await database.unifiedTracks(ids: Array(Set(heard.compactMap(\.trackID))))
        var artists: [String: (name: String, plays: Int, album: String?)] = [:]
        for l in heard {
            let a = TrackIdentity.normalisedPrimaryArtist(l.artist)
            var e = artists[a] ?? (l.artist, 0, nil)
            e.plays += 1
            e.album = l.trackID.flatMap { albums[$0]?.albumKey } ?? e.album
            artists[a] = e
        }
        var seen: Set<String> = [], recent: [[String: Any]] = []
        for l in heard.reversed() where recent.count < count {
            guard seen.insert(ListenerBalance.songKey(artist: l.artist, title: l.title)).inserted else { continue }
            recent.append(["at": l.timestamp, "artist": l.artist, "title": l.title, "rating_key": Self.orNull(l.trackID),
                           "album_key": Self.orNull(l.trackID.flatMap { albums[$0]?.albumKey })])
        }
        return ["days": days, "listens": heard.count, "recent": recent,
                "artists": artists.values.sorted { $0.plays > $1.plays }.prefix(12).map {
                    ["artist": $0.name, "plays": $0.plays, "album_key": Self.orNull($0.album)] as [String: Any]
                }]
    }

    /// What happened with the mixes in the last days.
    func weekSummary(days: Int) async -> [String: Any] {
        let since = Date().addingTimeInterval(-Double(days) * 86_400)
        let listens = await database.combinedListenHistory(since: since.timeIntervalSince1970)
        let skips = await database.roonPlayEvents(since: Int(since.timeIntervalSince1970)).filter { $0.outcome == .skipped }
            .compactMap(\.trackID).map(TrackKey.internalID)
        var all: Set<String> = [], playlists: [[String: Any]] = []
        for s in await database.listScheduledMixes() {
            let runs = await database.scheduleRuns(scheduleID: s.id, limit: 40)
            let recent = runs.enumerated().filter { i, r in i == 0 || (MixScheduler.parseDate(r.ranAt) ?? .distantPast) >= since }
            let ids = Set(recent.flatMap { MixScheduler.trackIDs(of: $0.element) })
            all.formUnion(ids)
            playlists.append(["id": s.id, "name": s.playlistTitle,
                              "heard": Set(listens.compactMap(\.trackID)).intersection(ids).count,
                              "skipped": skips.filter(ids.contains).count])
        }
        let fromMixes = listens.filter { $0.trackID.map(all.contains) ?? false }
        var moments: [String: Int] = [:]
        for l in fromMixes {
            let m = Dayparts.at(Date(timeIntervalSince1970: l.timestamp))
            moments[Dayparts.labelNL(weekday: m.weekday, daypart: m.daypart), default: 0] += 1
        }
        let summary = await database.roonPlaySummary(days: days)
        let finding = ((RunInsightsEngine.analyse(store: runLog, days: 30)["findings"] as? [[String: Any]])?.first)?["text"]
        return [
            "days": days, "listens": listens.count, "from_mixes": fromMixes.count,
            "playlists": playlists.sorted { ($0["heard"] as? Int ?? 0) > ($1["heard"] as? Int ?? 0) },
            "best_moment": Self.orNull(moments.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key),
            "by_outcome": summary.byOutcome, "total": summary.total, "finding": Self.orNull(finding),
        ]
    }
}
