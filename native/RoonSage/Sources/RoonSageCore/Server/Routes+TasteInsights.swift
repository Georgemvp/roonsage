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
            let profile = await ListenerBalance.buildProfile(database: database)
            let listens = await database.combinedListenHistory()
            let hist = ListenerBalance.historySummary(listens: listens)
            let targetShares = ListenerBalance.sampleShares(ownMix: hist.ownMix, outcomes: [:], seed: 7)
            let tasteStatus = await tasteModel.status(database: database)
            return Self.jsonResponse([
                "own": hist.ownMix.mapValues { ($0 * 100).rounded() / 100 },
                "target": targetShares.mapValues { ($0 * 100).rounded() / 100 },
                "results": [
                    "heard": ["heard": 0, "skipped": 0],
                    "artist": ["heard": 0, "skipped": 0],
                    "new": ["heard": 0, "skipped": 0],
                ],
                "model": tasteStatus,
                "albums": profile.albums,
                "profile": [
                    "lately": profile.lately,
                    "favourites": profile.favourites,
                    "finds": profile.finds,
                    "genres": profile.genres,
                    "years": profile.years,
                    "skipped": profile.skipped,
                ] as [String: Any],
            ])
        }

        // Per-track taste & group (MacStatus compatible)
        if method == "GET", path == "/api/tracks/taste" {
            let wanted = (query["keys"] ?? "").split(separator: ",").map(String.init).prefix(200)
            let all = await database.unifiedTrackRows()
            let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let listens = await database.combinedListenHistory()
            let hist = ListenerBalance.historySummary(listens: listens)
            let (ranks, _) = await tasteModel.ranks(database: database)
            let votes = await database.mixVotes()
            var latestVote: [String: String] = [:]
            for v in votes where latestVote[v.trackID] == nil { latestVote[v.trackID] = v.vote }

            var out: [String: [String: Any]] = [:]
            for k in wanted {
                let meta = byID[k] ?? byID["plex::\(k)"]
                var entry: [String: Any] = ["favourite": latestVote[k] == "up"]
                if let m = meta {
                    entry["group"] = ListenerBalance.classify(artist: m.artist, title: m.title,
                                                              heardSongs: hist.songs, artistCounts: hist.artists)
                    if let r = ranks[m.id] { entry["taste"] = (r * 100).rounded() / 100 }
                }
                out[k] = entry
            }
            return Self.jsonResponse(["tracks": out])
        }

        // Per-track sound summary (MacStatus compatible)
        if method == "GET", path == "/api/tracks/sound" {
            let wanted = Set((query["keys"] ?? "").split(separator: ",").map(String.init).prefix(200))
            let all = await database.unifiedTrackRows()
            var out: [String: [String: Any]] = [:]
            for t in all where wanted.contains(t.id) || wanted.contains(t.id.replacingOccurrences(of: "plex::", with: "")) {
                let sureBPM = (t.bpmConfidence ?? 0) >= 0.5 ? t.bpm.map { Int($0.rounded()) } : nil
                out[t.id] = [
                    "bpm": sureBPM as Any,
                    "camelot": t.camelot as Any,
                    "energy": t.energy.map { ($0 * 100).rounded() / 100 } as Any,
                ]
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
            let profile = await ListenerBalance.buildProfile(database: database)
            return Self.jsonResponse([
                "lately": profile.lately,
                "favourites": profile.favourites,
                "finds": profile.finds,
                "genres": profile.genres,
            ])
        }
        if method == "GET", path == "/api/listening/recent" {
            let recent = await database.combinedListenHistory(since: Date().timeIntervalSince1970 - 30 * 86_400)
            let last50 = Array(recent.suffix(50).reversed())
            return Self.jsonResponse(["recent": last50.map {
                ["at": $0.timestamp, "track_id": $0.trackID as Any, "artist": $0.artist, "title": $0.title] as [String: Any]
            }])
        }
        if method == "GET", path == "/api/listening/week" {
            let days = min(31, max(1, Int(query["days"] ?? "7") ?? 7))
            let summary = await database.roonPlaySummary(days: days)
            let rep = RunInsightsEngine.analyse(store: runLog, days: 30)
            let firstFinding = ((rep["findings"] as? [[String: Any]])?.first)?["text"] as? String
            return Self.jsonResponse([
                "days": days,
                "by_outcome": summary.byOutcome,
                "total": summary.total,
                "finding": firstFinding as Any,
            ])
        }
        if method == "GET", path == "/api/listening" {
            let summary = await database.roonPlaySummary(days: 30)
            let recs = await database.listenBrainzRecState()
            return Self.jsonResponse([
                "status": ["roon": summary.byOutcome, "recommendations": recs] as [String: Any],
                "playlists": [:] as [String: Any],
            ])
        }

        return nil
    }
}
