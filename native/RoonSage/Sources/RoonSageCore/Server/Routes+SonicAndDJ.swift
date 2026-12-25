import Accelerate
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
                return Self.errorResponse("503 Service Unavailable", "CLAP text encoder unavailable")
            }
            return await Self.rankByVector(qVec, limit: limit, database: database)
        }

        // Luister mee (audio clip search) via AnalyzerBridge
        if method == "POST", path == "/api/sonic/listen" {
            let d = Self.parseJSONBody(body)
            guard let b64 = d["audio_base64"] as? String,
                  let clip = Data(base64Encoded: b64),
                  let embed = bridge.audioEmbed,
                  let qVec = embed(clip, (d["ext"] as? String) ?? "m4a"), !qVec.isEmpty else {
                return Self.errorResponse("400 Bad Request", "valid audio_base64 and CLAP engine required")
            }
            let limit = min(50, max(1, (d["limit"] as? Int) ?? 15))
            return await Self.rankByVector(qVec, limit: limit, database: database)
        }

        // Song Alchemy (vector arithmetic: sum(plus) - sum(minus))
        if method == "POST", path == "/api/sonic/alchemy" {
            let d = Self.parseJSONBody(body)
            let plusIDs = (d["plus"] as? [String]) ?? []
            let minusIDs = (d["minus"] as? [String]) ?? []
            let limit = min(100, max(1, (d["limit"] as? Int) ?? 25))
            guard let matrix = await database.embeddingsMatrix() else {
                return Self.errorResponse("503 Service Unavailable", "No embeddings available")
            }
            let idx = matrix.indexByKey()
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
            return await Self.rankByVector(acc, limit: limit, excluding: Set(plusIDs + minusIDs), database: database)
        }

        // 2D Music Map (PCA projection of sampled CLAP vectors, colored by Camelot key)
        if method == "GET", path == "/api/sonic/music-map" {
            let maxPoints = min(1500, max(50, Int(query["limit"] ?? "600") ?? 600))
            guard let matrix = await database.embeddingsMatrix() else {
                return Self.jsonResponse(["points": []])
            }
            let meta = await database.unifiedTrackRows()
            let byID = Dictionary(meta.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let step = max(1, matrix.count / maxPoints)
            var sampledIDs: [String] = []
            var sampledFlat: [Float] = []
            for r in stride(from: 0, to: matrix.count, by: step) {
                sampledIDs.append(matrix.keys[r])
                sampledFlat.append(contentsOf: matrix.vector(at: r))
                if sampledIDs.count >= maxPoints { break }
            }
            let pts = PCAProjector.project(flat: sampledFlat, n: sampledIDs.count, dim: matrix.dim)
            let out: [[String: Any]] = zip(sampledIDs, pts).map { tid, pt in
                let m = byID[tid]
                return [
                    "rating_key": tid, "x": (pt.x * 1000).rounded() / 1000, "y": (pt.y * 1000).rounded() / 1000,
                    "title": m?.title ?? "", "artist": m?.artist ?? "", "camelot": m?.camelot ?? "",
                    "bpm": m?.bpm as Any, "energy": m?.energy as Any,
                ]
            }
            return Self.jsonResponse(["points": out])
        }

        // DJ Set builder (harmonic Camelot + BPM flow)
        if method == "POST", path == "/api/dj/set" {
            let d = Self.parseJSONBody(body)
            let seedID = d["seed_key"] as? String
            let targetCount = min(60, max(5, (d["track_count"] as? Int) ?? 20))
            let rows = await database.unifiedTrackRows().filter { $0.bpm != nil && $0.camelot != nil }
            guard !rows.isEmpty else { return Self.jsonResponse(["tracks": []]) }
            let start = seedID.flatMap { sid in rows.first { $0.id == sid } } ?? rows[0]
            var used: Set<String> = [start.id]
            var set = [start]
            while set.count < targetCount {
                let last = set.last!
                let compat = Camelot.compatible(last.camelot ?? "")
                let bpm0 = last.bpm ?? 120
                let next = rows.filter { !used.contains($0.id) }.min { a, b in
                    func cost(_ t: UnifiedTrackMeta) -> Double {
                        let keyPen = compat.contains(t.camelot ?? "") ? 0.0 : 4.0
                        let bpmDiff = abs((t.bpm ?? bpm0) - bpm0)
                        return keyPen + bpmDiff / 10.0
                    }
                    return cost(a) < cost(b)
                }
                guard let chosen = next else { break }
                used.insert(chosen.id)
                set.append(chosen)
            }
            return Self.jsonResponse(["tracks": set.map { t in
                [
                    "rating_key": t.id, "title": t.title, "artist": t.artist, "album": t.album,
                    "bpm": t.bpm as Any, "camelot": t.camelot as Any, "energy": t.energy as Any,
                    "image_key": t.imageKey as Any,
                ] as [String: Any]
            }])
        }

        // Live DJ harmonic next tracks
        if method == "GET", path == "/api/dj/live" {
            let key = query["key"] ?? ""
            let all = await database.unifiedTrackRows()
            guard let seed = all.first(where: { $0.id == key }) else {
                return Self.jsonResponse(["seed": NSNull(), "suggestions": []])
            }
            let compat = Camelot.compatible(seed.camelot ?? "")
            let bpm0 = seed.bpm ?? 120
            let picks = all.filter { $0.id != seed.id && $0.bpm != nil && $0.camelot != nil && compat.contains($0.camelot ?? "") }
                .sorted { abs(($0.bpm ?? bpm0) - bpm0) < abs(($1.bpm ?? bpm0) - bpm0) }
                .prefix(20)
            return Self.jsonResponse([
                "seed": ["rating_key": seed.id, "title": seed.title, "artist": seed.artist, "bpm": seed.bpm as Any, "camelot": seed.camelot as Any],
                "suggestions": picks.map { t in
                    ["rating_key": t.id, "title": t.title, "artist": t.artist, "bpm": t.bpm as Any, "camelot": t.camelot as Any, "energy": t.energy as Any] as [String: Any]
                },
            ])
        }

        // Analyzer status, diagnostics, calibration & Plex mood sync
        if method == "GET", path == "/api/analyzer/status" {
            let health = bridge.analyzerHealth?() ?? ["status": "unavailable"]
            let cal = await database.loadCalibrationState()
            return Self.jsonResponse(["analyzer": health, "calibration": cal])
        }
        if method == "GET", path == "/api/analyzer/diagnostics" {
            guard let data = bridge.analyzerDiagnostics?() else {
                return Self.jsonResponse(["status": "unavailable"])
            }
            return ("200 OK", data, "application/json")
        }
        if method == "POST", path == "/api/analyzer/calibrate" {
            guard let run = bridge.runCalibration else {
                return Self.errorResponse("503 Service Unavailable", "In-process calibration unavailable")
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
            guard let plex = await Self.currentPlexClient(),
                  let section = try? await plex.musicSection() else {
                return Self.errorResponse("503 Service Unavailable", "Plex not available")
            }
            let tags = (try? await plex.moodTags(inSection: section.key)) ?? []
            var pairs: [(trackID: String, mood: String)] = []
            for tag in tags {
                let keys = (try? await plex.trackRatingKeys(inSection: section.key, moodID: tag.id)) ?? []
                for k in keys { pairs.append(("plex::\(k)", tag.title)) }
            }
            try? await database.replacePlexMoods(pairs)
            return Self.jsonResponse(["ok": true, "moods": tags.count, "links": pairs.count])
        }

        return nil
    }

    private static func rankByVector(
        _ queryVec: [Float],
        limit: Int,
        excluding: Set<String> = [],
        database: DatabaseManager
    ) async -> (String, Data, String) {
        guard let matrix = await database.embeddingsMatrix(), queryVec.count == matrix.dim else {
            return jsonResponse(["tracks": []])
        }
        var normFlat = matrix.rawFlat
        ReducedEmbeddingSpace.l2NormalizeRows(&normFlat, rows: matrix.count, dim: matrix.dim)
        var q = queryVec
        var sq: Float = 0
        vDSP_svesq(q, 1, &sq, vDSP_Length(q.count))
        var inv = 1.0 / max(sq.squareRoot(), 1e-9)
        vDSP_vsmul(q, 1, &inv, &q, 1, vDSP_Length(q.count))

        var scores = [Float](repeating: 0, count: matrix.count)
        vDSP_mmul(normFlat, 1, q, 1, &scores, 1, vDSP_Length(matrix.count), 1, vDSP_Length(matrix.dim))

        let topIdx = (0..<matrix.count)
            .filter { !excluding.contains(matrix.keys[$0]) }
            .sorted { scores[$0] > scores[$1] }
            .prefix(limit)

        let meta = await database.unifiedTrackRows()
        let byID = Dictionary(meta.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let items: [[String: Any]] = topIdx.compactMap { r in
            let tid = matrix.keys[r]
            guard let t = byID[tid] else { return nil }
            return [
                "rating_key": t.id, "title": t.title, "artist": t.artist, "album": t.album,
                "score": ((Double(scores[r]) * 1000).rounded() / 1000),
                "bpm": t.bpm as Any, "camelot": t.camelot as Any, "energy": t.energy as Any,
                "image_key": t.imageKey as Any,
            ]
        }
        return jsonResponse(["tracks": items])
    }
}
