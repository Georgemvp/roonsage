#if canImport(Accelerate)
import Accelerate
#endif
import AudioAnalysis
import Foundation

extension UnifiedAPIRouter {

    func handleSonicAndDJRoutes(method: String, path: String, query: [String: String], body: Data) async -> (String, Data, String)? {
        // Sonic text search via AnalyzerBridge (CLAP text encoder)
        if method == "POST", path == "/api/sonic/search" {
            let d = Self.parseJSONBody(body)
            let q = (d["query"] as? String ?? d["q"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let limit = min(100, max(1, (d["limit"] as? Int) ?? 25))
            guard !q.isEmpty else { return Self.errorResponse("400 Bad Request", "query required") }
            guard let embed = bridge.textEmbed, let qVec = embed(q), !qVec.isEmpty else {
                return Self.errorResponse("503 Service Unavailable", ServerText.say("Zoeken op klank heeft eerst een eenmalige download nodig. Zet het aan bij Instellingen.", "Sound search needs a one-time download first. Turn it on in Settings."))
            }
            let skipHoliday = HolidayFilter.isEnabled && !HolidayFilter.isInSeason() && !HolidayFilter.promptAsksForHoliday(q)
            return await Self.rankByVector(qVec, limit: limit, skipHoliday: skipHoliday, database: database)
        }

        // Luister mee (audio clip search) via AnalyzerBridge
        if method == "POST", path == "/api/sonic/listen" {
            let d = Self.parseJSONBody(body)
            guard let b64 = d["audio_base64"] as? String,
                  let clip = Data(base64Encoded: b64),
                  let embed = bridge.audioEmbed,
                  let qVec = embed(clip, (d["ext"] as? String) ?? "m4a"), !qVec.isEmpty else {
                return Self.errorResponse("400 Bad Request", ServerText.say("Luisteren kan nog niet: het klankmodel is nog niet gedownload, of de opname is leeg.", "Listening is not possible yet: the sound model has not been downloaded, or the recording is empty."))
            }
            let limit = min(50, max(1, (d["limit"] as? Int) ?? 15))
            return await Self.rankByVector(qVec, limit: limit, database: database)
        }

        // Song Alchemy (vector arithmetic: sum(plus) - sum(minus))
        if method == "POST", path == "/api/sonic/alchemy" {
            let d = Self.parseJSONBody(body)
            let plusIDs = ((d["plus"] as? [String]) ?? []).map(TrackKey.internalID)
            let minusIDs = ((d["minus"] as? [String]) ?? []).map(TrackKey.internalID)
            let limit = min(100, max(1, (d["limit"] as? Int) ?? 25))
            guard let matrix = await database.embeddingsMatrix() else {
                return Self.errorResponse("503 Service Unavailable", ServerText.say("Je muziek is nog niet op klank geanalyseerd. Dat gebeurt op de achtergrond.", "Your music has not been analysed for sound yet. This happens in the background."))
            }
            let idx = matrix.indexByKey()
            guard plusIDs.contains(where: { idx[$0] != nil }) else {
                return Self.errorResponse("400 Bad Request", ServerText.say("Kies minstens één nummer dat al op klank is geanalyseerd.", "Choose at least one track that has been analysed."))
            }
            var acc = [Float](repeating: 0, count: matrix.dim)
            for id in plusIDs {
                if let r = idx[id] {
                    let v = matrix.vector(at: r)
                    for i in 0..<matrix.dim { acc[i] += v[i] }
                }
            }
            for id in minusIDs {
                if let r = idx[id] {
                    let v = matrix.vector(at: r)
                    for i in 0..<matrix.dim { acc[i] -= v[i] * 0.6 }
                }
            }
            return await Self.rankByVector(acc, limit: limit, excluding: Set(plusIDs + minusIDs), database: database, preloadedMatrix: matrix)
        }

        // 2D Music Map (PCA projection of sampled CLAP vectors, colored by Camelot key)
        if method == "GET", path == "/api/sonic/music-map" {
            let maxPoints = min(1500, max(50, Int(query["limit"] ?? "600") ?? 600))
            guard let matrix = await database.embeddingsMatrix() else {
                return Self.jsonResponse(["points": []])
            }
            let step = max(1, matrix.count / maxPoints)
            var sampledIDs: [String] = []
            var sampledFlat: [Float] = []
            let hasPlex = matrix.keys.contains(where: TrackKey.isPlex)
            for r in stride(from: 0, to: matrix.count, by: step) where !hasPlex || TrackKey.isPlex(matrix.keys[r]) {
                sampledIDs.append(matrix.keys[r])
                sampledFlat.append(contentsOf: matrix.vector(at: r))
                if sampledIDs.count >= maxPoints { break }
            }
            let byID = await database.unifiedTracks(ids: sampledIDs)
            let pts = PCAProjector.project(flat: sampledFlat, n: sampledIDs.count, dim: matrix.dim)
            let out: [[String: Any]] = zip(sampledIDs, pts).map { tid, pt in
                let m = byID[tid]
                return [
                    "rating_key": tid, "x": (pt.x * 1000).rounded() / 1000, "y": (pt.y * 1000).rounded() / 1000,
                    "title": m?.title ?? "", "artist": m?.artist ?? "", "camelot": m?.camelot ?? "",
                    "bpm": Self.orNull(m?.bpm), "energy": Self.orNull(m?.energy), "image_key": Self.orNull(m?.imageKey ?? m?.albumKey),
                ]
            }
            return Self.jsonResponse(["points": out])
        }

        // DJ Set builder (harmonic Camelot + BPM flow)
        if method == "POST", path == "/api/dj/set" {
            let d = Self.parseJSONBody(body)
            let seedID = (d["seed_key"] as? String).map(TrackKey.internalID)
            let targetCount = min(60, max(5, (d["track_count"] as? Int) ?? 20))
            // The start may be any track, a live one too; what follows it are regular recordings.
            // With `track_keys` (an area drawn on the map) the set is made of those songs only, live ones too.
            let pool = (d["track_keys"] as? [String]).map { Set($0.map(TrackKey.internalID)) }
            // Only the tracks that are needed: the drawn area and the start, or else those with a known tempo and key.
            let known: [UnifiedTrackMeta]
            if let pool {
                known = await database.unifiedTracks(ids: Array(pool.union(seedID.map { [$0] } ?? []))).values
                    .filter { $0.bpm != nil && $0.camelot != nil }.sorted { $0.id < $1.id }
            } else {
                known = await database.unifiedTrackRowsWithTempoAndKey()
            }
            let rows = MixSelection.playable(known).filter {
                (pool != nil || !$0.isLive) && !TrackIdentity.looksLikeOuttake(title: $0.title) && pool?.contains($0.id) != false
            }
            guard !rows.isEmpty else { return Self.jsonResponse(["tracks": []]) }
            let seed = seedID.flatMap { sid in known.first { $0.id == sid } }
            if seedID != nil, seed == nil {
                return Self.errorResponse("400 Bad Request", ServerText.say("Van dit nummer zijn tempo en toonsoort nog niet bekend.", "The tempo and key of this track are not known yet."))
            }
            let start = seed ?? rows.randomElement()!
            // Mixing well is not enough: the next track also has to sound like it belongs, and be somebody else's.
            let matrix = await database.embeddingsMatrix()
            let near = matrix.map { SoundAffinity.bonuses(near: [start.id], matrix: $0, allowed: Set(rows.map(\.id))) } ?? [:]
            var artists: Set<String> = [TrackIdentity.normalisedPrimaryArtist(start.artist)]
            func song(_ t: UnifiedTrackMeta) -> String { VarietyEngine.songKey(artist: t.artist, title: t.title) }
            let songs = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, song($0)) })
            var used: Set<String> = [song(start)]
            var set = [start]
            while set.count < targetCount {
                let last = set.last!
                let compat = Camelot.compatible(last.camelot ?? "")
                let bpm0 = last.bpm ?? 120
                func cost(_ t: UnifiedTrackMeta) -> Double {
                    let keyPen = compat.contains(t.camelot ?? "") ? 0.0 : 4.0
                    // A song that fades out hides a jump in tempo; one that stops dead does not.
                    let tempo = abs((t.bpm ?? bpm0) - bpm0) / (last.ending == "fade" ? 15.0 : 10.0)
                    return keyPen + tempo - (near[t.id] ?? 0)
                }
                let free = rows.lazy.filter { !used.contains(songs[$0.id] ?? $0.id) }.map { (cost($0), $0) }.sorted { $0.0 < $1.0 }
                guard let chosen = (free.first { !artists.contains(TrackIdentity.normalisedPrimaryArtist($0.1.artist)) } ?? free.first)?.1
                else { break }
                artists.insert(TrackIdentity.normalisedPrimaryArtist(chosen.artist))
                used.insert(song(chosen))
                set.append(chosen)
            }
            return Self.jsonResponse(["tracks": set.map(Self.trackDict)])
        }

        // Live DJ harmonic next tracks (SQL-level Camelot/BPM lookup)
        if method == "GET", path == "/api/dj/live" {
            let key = TrackKey.internalID(query["key"] ?? "")
            let (seed, picks) = await database.liveDJSuggestions(seedKey: key, limit: 20)
            guard let seed else {
                return Self.jsonResponse(["seed": NSNull(), "suggestions": []])
            }
            return Self.jsonResponse([
                "seed": Self.trackDict(seed), "suggestions": picks.map { Self.trackDict($0).merging(MixFit(from: seed, to: $0).dict) { a, _ in a } },
            ])
        }

        // MediaSage fetched the analyses over HTTP; here they are in the same database.
        if method == "POST", path == "/api/audio/import" {
            await cache.forget()
            return Self.jsonResponse(["started": false, "ok": true, "detail": ServerText.say("Analyses staan al in dezelfde bibliotheek.", "The analyses are already in the same library.")])
        }

        // Analyzer status, diagnostics, progress, unreadable, pause/resume, calibration & Plex mood sync
        if method == "GET", path == "/api/analyzer/status" {
            let health = bridge.analyzerHealth?() ?? ["status": "unavailable"]
            let cal = await database.loadCalibrationState()
            return Self.jsonResponse(["analyzer": health, "calibration": cal])
        }
        if method == "GET", path == "/api/analyzer/progress" {
            guard let progress = bridge.analyzerProgress?() else {
                return Self.jsonResponse(["available": false])
            }
            return Self.jsonResponse(progress)
        }
        if method == "GET", path == "/api/analyzer/unreadable" {
            guard let files = bridge.analyzerUnreadable?() else {
                return Self.jsonResponse(["available": false, "count": 0, "files": [Any]()])
            }
            return Self.jsonResponse(["available": true, "count": files.count, "files": files])
        }
        if method == "POST", path == "/api/analyzer/pause" || path == "/api/analyzer/resume" {
            let shouldPause = path == "/api/analyzer/pause"
            guard let setter = bridge.setAnalyzerPaused else {
                return Self.errorResponse("503 Service Unavailable", ServerText.say("De analyse is nu niet bereikbaar. Probeer het zo nog eens.", "The analysis is not reachable right now. Try again in a moment."))
            }
            let paused = await setter(shouldPause)
            await PlaybackEventHub.shared.publish(event: "analyzer", payload: ["paused": paused])
            return Self.jsonResponse(["ok": true, "paused": paused])
        }
        if method == "GET", path == "/api/analyzer/diagnostics" {
            guard let data = bridge.analyzerDiagnostics?() else {
                return Self.jsonResponse(["status": "unavailable"])
            }
            return ("200 OK", data, "application/json")
        }
        if method == "POST", path == "/api/analyzer/calibrate" {
            guard let run = bridge.runCalibration else {
                return Self.errorResponse("503 Service Unavailable", ServerText.say("Kalibreren kan nu niet. Probeer het later nog eens.", "Calibrating is not possible right now. Try again later."))
            }
            let report = await run()
            if let v = report["version"] as? String {
                try? await database.saveCalibrationState(
                    version: v,
                    energyCVAUC: report["energyCVAUC"] as? Double,
                    valenceCVAUC: report["valenceCVAUC"] as? Double,
                    labelledCount: (report["energyLabelled"] as? Int) ?? 0
                )
            }
            return Self.jsonResponse(report)
        }
        if method == "POST", path == "/api/moods/sync" {
            guard let plex = await plexClient(),
                  let section = try? await plex.musicSection() else {
                return Self.errorResponse("503 Service Unavailable", ServerText.say("Plex is niet verbonden. Controleer de verbinding bij Instellingen.", "Plex is not connected. Check the connection in Settings."))
            }
            var pairs: [(trackID: String, mood: String)] = []
            let tags: [PlexClient.MoodTag]
            do {
                tags = try await plex.moodTags(inSection: section.key)
                for tag in tags {
                    let keys = try await plex.trackRatingKeys(inSection: section.key, moodID: tag.id)
                    for k in keys { pairs.append((TrackKey.plexPrefix + k, tag.title)) }
                }
                // Half an answer must not replace the tags that are there.
                guard !pairs.isEmpty else { throw PlexClient.PlexError.malformedResponse("geen stemmingen") }
                try await database.replacePlexMoods(pairs)
            } catch { return Self.errorResponse("502 Bad Gateway", error.localizedDescription) }
            return Self.jsonResponse(["ok": true, "moods": tags.count, "links": pairs.count])
        }

        return nil
    }

    private static func rankByVector(
        _ queryVec: [Float],
        limit: Int,
        excluding: Set<String> = [],
        skipHoliday: Bool = false,
        database: DatabaseManager,
        preloadedMatrix: EmbeddingMatrix? = nil
    ) async -> (String, Data, String) {
        let matrixOpt: EmbeddingMatrix?
        if let preloadedMatrix { matrixOpt = preloadedMatrix } else { matrixOpt = await database.embeddingsMatrix() }
        guard let matrix = matrixOpt, queryVec.count == matrix.dim else {
            return jsonResponse(["tracks": []])
        }
        var q = queryVec
        var sq: Float = 0
        vDSP_svesq(q, 1, &sq, vDSP_Length(q.count))
        var inv = 1.0 / max(sq.squareRoot(), 1e-9)
        vDSP_vsmul(q, 1, &inv, &q, 1, vDSP_Length(q.count))

        // Zero-copy cosine scoring: multiply rawFlat directly and divide each row dot by its L2 norm.
        var scores = [Float](repeating: 0, count: matrix.count)
        vDSP_mmul(matrix.rawFlat, 1, q, 1, &scores, 1, vDSP_Length(matrix.count), 1, vDSP_Length(matrix.dim))
        matrix.rawFlat.withUnsafeBufferPointer { flat in
            guard let base = flat.baseAddress else { return }
            let dim = matrix.dim
            for r in 0..<matrix.count {
                var rSq: Float = 0
                vDSP_svesq(base + r * dim, 1, &rSq, vDSP_Length(dim))
                scores[r] /= max(rSq.squareRoot(), 1e-9)
            }
        }

        // One row per song, the copy Plex can play.
        let hasPlex = matrix.keys.contains(where: TrackKey.isPlex)
        var seen: Set<String> = []
        let ranked = (0..<matrix.count)
            .filter { !excluding.contains(matrix.keys[$0]) && (!hasPlex || TrackKey.isPlex(matrix.keys[$0])) }
            .sorted { scores[$0] > scores[$1] }
        var hits: [Int] = []
        for r in ranked where hits.count < limit * 2 {
            if seen.insert(matrix.matchKeys[r]).inserted { hits.append(r) }
        }
        let byID = await database.unifiedTracks(ids: hits.map { matrix.keys[$0] })
        let genres = skipHoliday ? await database.trackGenresMap() : [:]
        // The match key still tells "Bad" from "Bad - Live"; for a list to play they are one song.
        let songs = Set(VarietyEngine.distinctSongs(hits.compactMap { byID[matrix.keys[$0]] }).map(\.id))
        let rows = hits.compactMap { r -> [String: Any]? in
            guard let t = byID[matrix.keys[r]], songs.contains(t.id) else { return nil }
            if skipHoliday && HolidayFilter.looksLikeHoliday(title: t.title, album: t.album, genres: Array(genres[t.id] ?? [])) { return nil }
            return trackDict(t).merging(["score": (Double(scores[r]) * 1000).rounded() / 1000]) { a, _ in a }
        }
        return jsonResponse(["tracks": Array(rows.prefix(limit))])
    }
}
