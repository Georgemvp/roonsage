import Accelerate
import AudioAnalysis
import Foundation

/// Full native MediaSage playlist generator with filter-first 2,000-candidate pooling,
/// Taste v2, ListenerBalance, ListenBrainzRecs, Dayparts, DutchSeasons, Weather,
/// CLAP mood centroid expansion, Camelot/BPM/energy-arc flow sequencing, wave/smooth A/B,
/// batched SSE emission, and RunLogStore tracing.
public enum SmartMixGenerator {

    public static let maxCandidates = 2000
    public static let tasteWeight = 1.2
    public static let waveAmplitude = 0.12
    public static let oversampleFactor = 1.4

    public struct GenerateRequest: Sendable, Codable {
        public var prompt: String?
        public var seedTrackID: String?
        public var genres: [String]?
        public var decades: [Int]?
        public var artists: [String]?
        public var excludeArtists: [String]?
        public var includeUntagged: Bool?
        public var trackCount: Int?
        public var excludeLive: Bool?
        public var minRating: Int?
        public var maxTracksToAI: Int?
        public var seasonal: String?
        public var momentWeekday: Int?
        public var momentDaypart: String?
        public var momentAuto: Bool?
        public var momentTitle: Bool?
        public var useWeather: Bool?
        public var energyArc: String?
        public var discovery: Bool?
        public var genreHint: Bool?
        public var keepKeys: [String]?
        public var leaveOutKeys: [String]?
        public var scheduleID: String?
        public var scheduleName: String?
        public var saveToHistory: Bool?

        public init(
            prompt: String? = nil, seedTrackID: String? = nil,
            genres: [String]? = nil, decades: [Int]? = nil,
            artists: [String]? = nil, excludeArtists: [String]? = nil,
            includeUntagged: Bool? = nil, trackCount: Int? = 25,
            excludeLive: Bool? = true, minRating: Int? = 0,
            maxTracksToAI: Int? = 2000, seasonal: String? = "subtle",
            momentWeekday: Int? = nil, momentDaypart: String? = nil,
            momentAuto: Bool? = false, momentTitle: Bool? = true,
            useWeather: Bool? = true, energyArc: String? = "auto",
            discovery: Bool? = false, genreHint: Bool? = false,
            keepKeys: [String]? = nil, leaveOutKeys: [String]? = nil,
            scheduleID: String? = nil, scheduleName: String? = nil,
            saveToHistory: Bool? = true
        ) {
            self.prompt = prompt; self.seedTrackID = seedTrackID
            self.genres = genres; self.decades = decades
            self.artists = artists; self.excludeArtists = excludeArtists
            self.includeUntagged = includeUntagged; self.trackCount = trackCount
            self.excludeLive = excludeLive; self.minRating = minRating
            self.maxTracksToAI = maxTracksToAI; self.seasonal = seasonal
            self.momentWeekday = momentWeekday; self.momentDaypart = momentDaypart
            self.momentAuto = momentAuto; self.momentTitle = momentTitle
            self.useWeather = useWeather; self.energyArc = energyArc
            self.discovery = discovery; self.genreHint = genreHint
            self.keepKeys = keepKeys; self.leaveOutKeys = leaveOutKeys
            self.scheduleID = scheduleID; self.scheduleName = scheduleName
            self.saveToHistory = saveToHistory
        }

        enum CodingKeys: String, CodingKey {
            case prompt, genres, decades, artists, seasonal, discovery
            case seedTrackID = "seed_track_key"
            case excludeArtists = "exclude_artists"
            case includeUntagged = "include_untagged"
            case trackCount = "track_count"
            case excludeLive = "exclude_live"
            case minRating = "min_rating"
            case maxTracksToAI = "max_tracks_to_ai"
            case momentWeekday = "moment_weekday"
            case momentDaypart = "moment_daypart"
            case momentAuto = "moment_auto"
            case momentTitle = "moment_title"
            case useWeather = "use_weather"
            case energyArc = "energy_arc"
            case genreHint = "genre_hint"
            case keepKeys = "keep_keys"
            case leaveOutKeys = "leave_out_keys"
            case scheduleID = "schedule_id"
            case scheduleName = "schedule_name"
            case saveToHistory = "save_to_history"
        }
    }

    public struct GeneratedTrackDTO: Sendable, Codable {
        public let ratingKey: String
        public let title: String
        public let artist: String
        public let album: String
        public let year: Int?
        public let durationMs: Int?
        public let imageKey: String?
        public let bpm: Double?
        public let camelot: String?
        public let energy: Double?
        public let reason: String?
        public let group: String?
        public let taste: Double?

        enum CodingKeys: String, CodingKey {
            case title, artist, album, year, bpm, camelot, energy, reason, group, taste
            case ratingKey = "rating_key"
            case durationMs = "duration_ms"
            case imageKey = "image_key"
        }
    }

    public struct MixOutput: Sendable, Codable {
        public let runID: String
        public let resultID: String?
        public let playlistTitle: String
        public let narrative: String
        public let momentLabel: String?
        public let tracks: [GeneratedTrackDTO]
        public let trackReasons: [String: String]
        public let tokenCount: Int
        public let estimatedCost: Double
        public let shape: String
        public let energyArc: String
        public let discoveryCorner: String?
        public let discoveryIDs: [String]?
    }

    public static var playlistLanguage: String {
        get { UserDefaults.standard.string(forKey: "playlist_language") ?? "Dutch" }
        set { UserDefaults.standard.set(newValue, forKey: "playlist_language") }
    }

    /// Generates a playlist emitting SSE-formatted chunks (`event: ...\ndata: ...\n\n`).
    public static func generate(
        request: GenerateRequest,
        database: DatabaseManager,
        tasteModel: TasteModelV2,
        discoveryEngine: DiscoveryCornerEngine,
        runLog: RunLogStore = .shared,
        llmConfig: LLMConfig = LLMConfigStore.load(),
        emit: @escaping @Sendable (String, [String: Any]) -> Void = { _, _ in }
    ) async throws -> MixOutput {
        let started = Date()
        let runID = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()
        let wantCount = max(5, min(100, request.trackCount ?? 25))
        let maxAI = max(100, min(maxCandidates, request.maxTracksToAI ?? maxCandidates))
        let isDutch = playlistLanguage.lowercased() == "dutch"
        let saveHistory = request.saveToHistory ?? true

        var stages: [[String: Any]] = []
        var totalTokens = 0
        var totalCost = 0.0
        var stageStart = Date()

        func recordStage(_ name: String, _ extra: [String: Any] = [:]) {
            let now = Date()
            var d = extra
            d["stage"] = name
            d["at_s"] = ((now.timeIntervalSince(started)) * 100).rounded() / 100
            d["took_s"] = ((now.timeIntervalSince(stageStart)) * 100).rounded() / 100
            stages.append(d)
            stageStart = now
        }

        // 1. Load library, genres, moods, bans & context
        emit("progress", ["step": "fetching", "message": isDutch ? "Bibliotheek laden..." : "Loading library..."])
        var allTracks = await database.unifiedTrackRows()
        if request.excludeLive ?? true {
            let keep = Set(request.keepKeys ?? [])
            allTracks = allTracks.filter { !$0.isLive || keep.contains($0.id) || $0.id == request.seedTrackID }
        }
        let leaveOut = Set(request.leaveOutKeys ?? [])
        let banned = await database.bannedTrackIDs()
        let avoid = leaveOut.union(banned)
        let genresByID = await database.trackGenresMap()
        let moodsByID = await database.plexMoodsByTrackID()
        let lbBonuses = await database.listenBrainzRecBonuses()

        // Moment, season & weather context
        let tz = TimeZone(identifier: "Europe/Amsterdam") ?? .current
        let resolvedMoment: (weekday: Int?, daypart: String?)
        if request.momentAuto == true {
            let c = Dayparts.coming(now: started, timeZone: tz)
            resolvedMoment = (c.weekday, c.daypart)
        } else {
            resolvedMoment = (request.momentWeekday, request.momentDaypart)
        }
        let momentLabel: String? = {
            if let wd = resolvedMoment.weekday, let dp = resolvedMoment.daypart {
                return Dayparts.labelNL(weekday: wd, daypart: dp)
            }
            return nil
        }()
        let targetDate = resolvedMoment.weekday.map { Dayparts.nextDate(matchingWeekday: $0, from: started, timeZone: tz) } ?? started
        let targetDay = DutchSeasons.DayDate(from: targetDate, timeZone: tz)
        let seasonalMode = request.seasonal ?? "subtle"
        let seasonText = DutchSeasons.context(for: targetDay, mode: seasonalMode)
        let daypartText = Dayparts.context(weekday: resolvedMoment.weekday, daypart: resolvedMoment.daypart)
        var weatherText = ""
        if (request.useWeather ?? true), WeatherService.isEnabled {
            if let dp = resolvedMoment.daypart, let def = Dayparts.definitions[dp] {
                weatherText = await WeatherService.shared.forMoment(
                    day: targetDay, startHour: def.startHour, endHour: def.endHour,
                    label: momentLabel ?? dp
                ).promptLine
            } else {
                weatherText = await WeatherService.shared.forNow().promptLine
            }
        }
        let arc = Self.resolveArc(request.energyArc, daypart: resolvedMoment.daypart)
        recordStage("context", ["daypart": resolvedMoment.daypart ?? "none", "arc": arc, "season": seasonalMode])

        // 2. Discovery corner mode or filter-first candidate pool
        var pool = allTracks.filter { !avoid.contains($0.id) }
        var discoveryCornerLabel: String?
        var discoveryRememberedIDs: [String]?
        if request.discovery == true,
           let corner = await discoveryEngine.pickCorner(database: database, pool: pool) {
            pool = corner.unplayedTracks
            discoveryCornerLabel = corner.label
            discoveryRememberedIDs = corner.rememberedIDs
        } else {
            if let decs = request.decades, !decs.isEmpty {
                let allowed = Set(decs)
                let filtered = pool.filter { t in
                    guard let y = t.year else { return request.includeUntagged ?? false }
                    return allowed.contains((y / 10) * 10)
                }
                if filtered.count >= wantCount * 2 { pool = filtered }
            }
            if let reqGenres = request.genres, !reqGenres.isEmpty {
                let wanted = Set(reqGenres.map { $0.lowercased() })
                let tagged = pool.filter { t in
                    guard let gs = genresByID[t.id] else { return false }
                    return gs.contains { wanted.contains($0.lowercased()) }
                }
                // Genres are a preference if too few tagged tracks exist (widen.py)
                if tagged.count >= 500 {
                    pool = tagged
                }
            }
            if let excl = request.excludeArtists, !excl.isEmpty {
                let exSet = Set(excl.map { TrackIdentity.normalisedPrimaryArtist($0) })
                pool = pool.filter { !exSet.contains(TrackIdentity.normalisedPrimaryArtist($0.artist)) }
            }
            if VarietyEngine.wantsNoVocals(request.prompt ?? "") {
                let inst = pool.filter { VarietyEngine.isInstrumental($0) }
                if inst.count >= wantCount { pool = inst }
            }
            // Add seasonal keyword tracks
            if seasonalMode == "subtle" || seasonalMode == "strong" {
                let extra = DutchSeasons.keywordTracks(pool: allTracks, day: targetDay, mode: seasonalMode)
                let have = Set(pool.map(\.id))
                for t in extra where !have.contains(t.id) && !avoid.contains(t.id) { pool.append(t) }
            }
        }

        // 3. Score candidates: Taste v2 + ListenerBalance + ListenBrainzRecs + Variety penalties
        let (tasteRanks, _) = await tasteModel.ranks(database: database)
        let recentRefs = runLog.recentTracks(hours: request.scheduleID != nil ? VarietyEngine.memoryDays * 24 : VarietyEngine.freshHours)
        let keepSet = Set(request.keepKeys ?? [])
        let skipSongs = VarietyEngine.songsToSkip(
            pool: pool, recent: recentRefs, scheduleID: request.scheduleID,
            avoid: avoid.union(keepSet), needed: wantCount * 3
        )
        pool = pool.filter { !skipSongs.contains($0.id) }
        let artistPens = VarietyEngine.artistPenalties(pool: pool, recent: recentRefs)

        var scores: [String: Double] = [:]
        let namedArtists = Set((request.artists ?? []).map { TrackIdentity.normalisedPrimaryArtist($0) })
        let promptLower = (request.prompt ?? "").lowercased()
        for t in pool {
            var s = 0.0
            if let rank = tasteRanks[t.id] {
                // Plateau top 20% so taste keeps out misfits without narrowing every mix to the same hits
                let adjusted = rank >= 0.8 ? 0.8 : rank
                s += (adjusted - 0.5) * 2.0 * tasteWeight
            }
            if let lb = lbBonuses[t.id] { s += lb }
            if let pen = artistPens[t.id] { s += pen }
            if namedArtists.contains(TrackIdentity.normalisedPrimaryArtist(t.artist)) { s += 3.0 }
            if !promptLower.isEmpty, let ms = moodsByID[t.id] {
                for m in ms where promptLower.contains(m.lowercased()) { s += 1.0 }
            }
            scores[t.id] = s
        }

        // Deduplicate versions (original album wins)
        var (deduped, droppedVersions) = VarietyEngine.bestVersions(pool: pool, scores: &scores)
        // Rank + reserve 25% discovery diversity
        deduped.sort { (scores[$0.id] ?? 0) > (scores[$1.id] ?? 0) }
        let keepHead = Int(Double(maxAI) * 0.75)
        var candidates = Array(deduped.prefix(keepHead))
        if deduped.count > keepHead {
            var rng = SplitMix64RNG(seed: UInt64(started.timeIntervalSince1970))
            var tail = Array(deduped[keepHead...])
            for i in stride(from: tail.count - 1, through: 1, by: -1) {
                tail.swapAt(i, rng.nextInt(upperBound: i + 1))
            }
            candidates.append(contentsOf: tail.prefix(maxAI - candidates.count))
        }
        // Guarantee pinned keepKeys remain present
        let candIDs = Set(candidates.map(\.id))
        let pinnedTracks = allTracks.filter { keepSet.contains($0.id) && !candIDs.contains($0.id) }
        candidates.insert(contentsOf: pinnedTracks, at: 0)
        candidates = Array(candidates.prefix(maxAI))

        // Familiar / artist / new group labels
        let listens = await database.combinedListenHistory()
        let hist = ListenerBalance.historySummary(listens: listens, now: started.timeIntervalSince1970)
        let groupByID: [String: String] = Dictionary(uniqueKeysWithValues: candidates.map { t in
            (t.id, ListenerBalance.classify(artist: t.artist, title: t.title, heardSongs: hist.songs, artistCounts: hist.artists))
        })

        let profile = await ListenerBalance.buildProfile(database: database, now: started.timeIntervalSince1970)
        recordStage("pool", ["candidates": candidates.count, "dropped_versions": droppedVersions,
                             "discovery_corner": discoveryCornerLabel ?? ""])

        // 4. LLM curation (with automatic truncation retry + cost accounting)
        emit("progress", ["step": "curating", "message": isDutch ? "Nummers kiezen met AI..." : "Selecting tracks with AI..."])
        let oversample = Int((Double(wantCount) * oversampleFactor).rounded(.up))
        var chosenTracks: [UnifiedTrackMeta] = pinnedTracks
        var reasons: [String: String] = [:]
        var unmatched = 0
        var totalPicks = 0

        if !candidates.isEmpty && (llmConfig.provider == .ollama || !llmConfig.apiKey.isEmpty) {
            let lineRows = candidates.enumerated().map { idx, t in
                var cues: [String] = []
                if let b = t.bpm, b > 0 { cues.append("\(Int(b.rounded()))bpm") }
                if let c = t.camelot, !c.isEmpty { cues.append(c) }
                if let e = t.energy { cues.append("e\(Int((e * 10).rounded()))") }
                if let ms = moodsByID[t.id], !ms.isEmpty { cues.append(ms.prefix(2).joined(separator: "/")) }
                if let g = groupByID[t.id] { cues.append(g) }
                let cueStr = cues.isEmpty ? "" : " [\(cues.joined(separator: ", "))]"
                return "\(idx + 1). \(t.artist) - \(t.title)\(t.year.map { " (\($0))" } ?? "")\(cueStr)"
            }.joined(separator: "\n")

            let langNote = isDutch
                ? "Write playlist_title, narrative and every reason in natural Dutch."
                : "Write playlist_title, narrative and every reason in English."
            let sysPrompt = """
            You are an expert music curator. Select ONLY from the numbered candidate list below.
            Return strict JSON: {"title": "...", "narrative": "...", "picks": [{"n": 1, "reason": "..."}]}.
            Aim for \(oversample) picks with max 1 track per artist (unless requested). \(langNote)
            """
            var ctxParts: [String] = []
            if let p = request.prompt, !p.isEmpty { ctxParts.append("Request: \(p)") }
            if let dc = discoveryCornerLabel { ctxParts.append("Discovery corner: \(dc) (rarely visited songs from the library)") }
            if !daypartText.isEmpty { ctxParts.append(daypartText) }
            if !seasonText.isEmpty { ctxParts.append(seasonText) }
            if !weatherText.isEmpty { ctxParts.append(weatherText) }
            let profText = ListenerBalance.profilePromptText(profile)
            if !profText.isEmpty { ctxParts.append(profText) }
            ctxParts.append("Candidates:\n\(lineRows)")

            if let reply = try? await LLMClient.shared.completeWithUsage(
                system: sysPrompt, user: ctxParts.joined(separator: "\n\n"),
                config: llmConfig, jsonMode: true, temperature: 0.4, maxTokens: 4096
            ) {
                totalTokens += reply.totalTokens
                totalCost += ModelCatalog.estimateCost(
                    provider: llmConfig.provider.rawValue, model: llmConfig.effectiveModel,
                    promptTokens: reply.promptTokens, completionTokens: reply.completionTokens
                )
                let parsed = Self.parsePicksJSON(reply.text)
                totalPicks = parsed.picks.count
                var usedIDs = Set(chosenTracks.map(\.id))
                var usedArtists = Set(chosenTracks.map { TrackIdentity.normalisedPrimaryArtist($0.artist) })
                var usedSongs = Set(chosenTracks.map { VarietyEngine.songKey(artist: $0.artist, title: $0.title) })

                for pick in parsed.picks {
                    let meta: UnifiedTrackMeta?
                    if let num = pick.number, num >= 1, num <= candidates.count {
                        meta = candidates[num - 1]
                    } else if let a = pick.artist, let ti = pick.title {
                        meta = Self.fuzzyMatch(artist: a, title: ti, in: candidates)
                    } else {
                        meta = nil
                    }
                    guard let m = meta else { unmatched += 1; continue }
                    let ak = TrackIdentity.normalisedPrimaryArtist(m.artist)
                    let sk = VarietyEngine.songKey(artist: m.artist, title: m.title)
                    if usedIDs.contains(m.id) || usedSongs.contains(sk) || usedArtists.contains(ak) { continue }
                    usedIDs.insert(m.id); usedArtists.insert(ak); usedSongs.insert(sk)
                    chosenTracks.append(m)
                    if let r = pick.reason, !r.isEmpty { reasons[m.id] = r }
                    if chosenTracks.count >= wantCount { break }
                }

                // Stash parsed title/narrative if present
                if !parsed.title.isEmpty {
                    reasons["__title__"] = parsed.title
                }
                if !parsed.narrative.isEmpty {
                    reasons["__narrative__"] = parsed.narrative
                }
            }
        }

        // Backfill from top ranked candidates if LLM under-delivered or unavailable
        if chosenTracks.count < wantCount {
            var usedIDs = Set(chosenTracks.map(\.id))
            var usedArtists = Set(chosenTracks.map { TrackIdentity.normalisedPrimaryArtist($0.artist) })
            var usedSongs = Set(chosenTracks.map { VarietyEngine.songKey(artist: $0.artist, title: $0.title) })
            for c in candidates {
                if chosenTracks.count >= wantCount { break }
                let ak = TrackIdentity.normalisedPrimaryArtist(c.artist)
                let sk = VarietyEngine.songKey(artist: c.artist, title: c.title)
                if usedIDs.contains(c.id) || usedSongs.contains(sk) || usedArtists.contains(ak) { continue }
                usedIDs.insert(c.id); usedArtists.insert(ak); usedSongs.insert(sk)
                chosenTracks.append(c)
                if reasons[c.id] == nil {
                    reasons[c.id] = isDutch
                        ? "Aanvulling uit dezelfde klankwereld om de lijst compleet te maken."
                        : "Added from the same sound pool to complete the playlist."
                }
            }
        }
        let aiTitle = reasons.removeValue(forKey: "__title__")
        let aiNarrative = reasons.removeValue(forKey: "__narrative__")
        recordStage("match", ["picks": totalPicks, "matched": chosenTracks.count, "unmatched": unmatched])

        // 5. Flow ordering + 50% wave / smooth A/B on scheduled runs
        let useWave = !saveHistory && Bool.random()
        let ordered = Self.orderByFlow(tracks: chosenTracks, arc: arc, waveAmplitude: useWave ? waveAmplitude : 0)
        recordStage("flow", ["arc": arc, "shape": useWave ? "wave" : "smooth"])

        let baseTitle: String
        if let aiTitle, !aiTitle.isEmpty {
            baseTitle = aiTitle
        } else if let dc = discoveryCornerLabel {
            baseTitle = "Ontdekkingsmix · \(dc)"
        } else if let ml = momentLabel {
            baseTitle = "\(Dayparts.defaultTitle) · \(ml)"
        } else if let p = request.prompt, !p.isEmpty {
            baseTitle = String(p.prefix(48))
        } else {
            baseTitle = "RoonSage Mix"
        }
        let narrative = aiNarrative ?? (isDutch
            ? "Samengesteld uit je bibliotheek met smaak- en klankbalans."
            : "Curated from your library with taste and sound balance.")

        emit("narrative", [
            "playlist_title": baseTitle,
            "narrative": narrative,
            "track_reasons": reasons,
            "user_request": request.prompt ?? "",
        ])

        let dtos = ordered.map { t in
            GeneratedTrackDTO(
                ratingKey: t.id,
                title: t.title,
                artist: t.artist,
                album: t.album,
                year: t.year,
                durationMs: t.duration.map { Int($0 * 1000) },
                imageKey: t.imageKey,
                bpm: t.bpm.map { ($0 * 10).rounded() / 10 },
                camelot: t.camelot,
                energy: t.energy.map { ($0 * 100).rounded() / 100 },
                reason: reasons[t.id],
                group: groupByID[t.id],
                taste: tasteRanks[t.id].map { ($0 * 100).rounded() / 100 }
            )
        }

        // Batch track events of 5 for iOS Safari SSE buffer safety
        var idx = 0
        while idx < dtos.count {
            let chunk = Array(dtos[idx..<min(idx + 5, dtos.count)])
            if let data = try? JSONEncoder().encode(chunk),
               let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                emit("tracks", ["batch": arr, "index": idx])
            }
            idx += 5
        }

        var resultID: String?
        if saveHistory {
            let rid = UUID().uuidString
            resultID = rid
            let snapData = (try? JSONEncoder().encode(dtos)) ?? Data("[]".utf8)
            let reqData = try? JSONEncoder().encode(request)
            let record = MixResultRecord(
                id: rid,
                resultType: request.seedTrackID != nil ? "seed_playlist" : "prompt_playlist",
                title: baseTitle,
                subtitle: "\(dtos.count) tracks",
                prompt: request.prompt,
                snapshotJSON: String(data: snapData, encoding: .utf8) ?? "[]",
                requestJSON: reqData.flatMap { String(data: $0, encoding: .utf8) },
                trackCount: dtos.count,
                artKey: dtos.first?.imageKey,
                createdAt: ISO8601DateFormatter().string(from: Date())
            )
            try? await database.saveMixResult(record)
        }

        if let ids = discoveryRememberedIDs, let label = discoveryCornerLabel {
            try? await database.appendDiscoveryHistoryV2(at: Date().timeIntervalSince1970, trackIDs: ids, label: label)
        }

        let trackLogs: [[String: Any]] = dtos.map { d in
            [
                "rating_key": d.ratingKey, "artist": d.artist, "title": d.title,
                "bpm": d.bpm as Any, "camelot": d.camelot as Any, "energy": d.energy as Any,
                "group": d.group as Any, "taste": d.taste as Any, "lb": lbBonuses[d.ratingKey] != nil,
            ]
        }
        runLog.write(kind: "runs", record: [
            "run_id": runID,
            "schedule": request.scheduleName ?? "ui",
            "schedule_id": request.scheduleID as Any,
            "outcome": "ok",
            "title": baseTitle,
            "duration_s": ((Date().timeIntervalSince(started)) * 100).rounded() / 100,
            "cost": totalCost,
            "tokens": totalTokens,
            "stages": stages,
            "tracks": trackLogs,
        ])

        emit("complete", [
            "run_id": runID,
            "result_id": resultID as Any,
            "track_count": dtos.count,
            "token_count": totalTokens,
            "estimated_cost": totalCost,
            "playlist_title": baseTitle,
            "narrative": narrative,
            "moment_label": momentLabel as Any,
            "track_reasons": reasons,
        ])

        return MixOutput(
            runID: runID, resultID: resultID, playlistTitle: baseTitle, narrative: narrative,
            momentLabel: momentLabel, tracks: dtos, trackReasons: reasons,
            tokenCount: totalTokens, estimatedCost: totalCost,
            shape: useWave ? "wave" : "smooth", energyArc: arc,
            discoveryCorner: discoveryCornerLabel, discoveryIDs: discoveryRememberedIDs
        )
    }

    // MARK: - Helpers

    public static func resolveArc(_ requested: String?, daypart: String?) -> String {
        if let r = requested, !r.isEmpty, r != "auto" { return r }
        switch daypart {
        case "ochtend": return "build"
        case "middag": return "steady"
        case "avond": return "peak"
        case "nacht": return "wind_down"
        default: return "steady"
        }
    }

    public static func targetEnergy(position fraction: Double, arc: String, waveAmplitude: Double = 0) -> Double {
        let base: Double
        switch arc {
        case "build": base = 0.25 + 0.65 * fraction
        case "wind_down": base = 0.85 - 0.65 * fraction
        case "peak": base = fraction < 0.65 ? (0.35 + (0.60 * fraction / 0.65)) : (0.95 - (0.35 * (fraction - 0.65) / 0.35))
        case "high": base = 0.78
        default: base = 0.55
        }
        let zig = waveAmplitude > 0 ? sin(fraction * .pi * 6.0) * waveAmplitude : 0
        return min(1.0, max(0.0, base + zig))
    }

    public static func orderByFlow(
        tracks: [UnifiedTrackMeta], arc: String, waveAmplitude: Double = 0
    ) -> [UnifiedTrackMeta] {
        guard tracks.count > 2, arc != "none" else { return tracks }
        var remaining = tracks
        let target0 = targetEnergy(position: 0, arc: arc, waveAmplitude: waveAmplitude)
        let firstIdx = remaining.indices.min {
            abs((remaining[$0].energy ?? 0.5) - target0) < abs((remaining[$1].energy ?? 0.5) - target0)
        } ?? 0
        var ordered = [remaining.remove(at: firstIdx)]

        while !remaining.isEmpty {
            let pos = Double(ordered.count) / Double(max(1, tracks.count - 1))
            let targetE = targetEnergy(position: pos, arc: arc, waveAmplitude: waveAmplitude)
            let prev = ordered.last!
            let prevArtist = TrackIdentity.normalisedPrimaryArtist(prev.artist)
            let bestIdx = remaining.indices.min { i, j in
                func cost(_ t: UnifiedTrackMeta) -> Double {
                    var c = abs((t.energy ?? 0.5) - targetE) * 2.0
                    c += JourneyEngine.transitionPenalty(prev, t)
                    if TrackIdentity.normalisedPrimaryArtist(t.artist) == prevArtist { c += 5.0 }
                    return c
                }
                return cost(remaining[i]) < cost(remaining[j])
            } ?? 0
            ordered.append(remaining.remove(at: bestIdx))
        }
        return ordered
    }

    private struct ParsedPick {
        var number: Int?
        var artist: String?
        var title: String?
        var reason: String?
    }

    private static func parsePicksJSON(_ raw: String) -> (title: String, narrative: String, picks: [ParsedPick]) {
        guard let start = raw.firstIndex(of: "{"),
              let end = raw.lastIndex(of: "}"),
              let data = String(raw[start...end]).data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ("", "", [])
        }
        let title = obj["title"] as? String ?? ""
        let narrative = obj["narrative"] as? String ?? ""
        let arr = (obj["picks"] as? [[String: Any]]) ?? []
        let picks = arr.map { d in
            ParsedPick(
                number: d["n"] as? Int ?? (d["index"] as? Int),
                artist: d["artist"] as? String,
                title: d["title"] as? String,
                reason: d["reason"] as? String
            )
        }
        return (title, narrative, picks)
    }

    private static func fuzzyMatch(artist: String, title: String, in pool: [UnifiedTrackMeta]) -> UnifiedTrackMeta? {
        let aNorm = TrackIdentity.normalisedPrimaryArtist(artist)
        var best: (UnifiedTrackMeta, Double)?
        for t in pool where TrackIdentity.normalisedPrimaryArtist(t.artist) == aNorm {
            let s = FuzzyMatch.score(title, t.title)
            if s >= 0.6 && s > (best?.1 ?? 0) {
                best = (t, s)
            }
        }
        return best?.0
    }
}
