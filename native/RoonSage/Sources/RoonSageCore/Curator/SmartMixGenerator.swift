#if canImport(Accelerate)
import Accelerate
#endif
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
    static let clapMoodNames = ["danceable", "aggressive", "happy", "party", "relaxed", "sad"]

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
        public var adventurousness: Double?
        public var genreHint: Bool?
        public var keepKeys: [String]?
        public var leaveOutKeys: [String]?
        public var scheduleID: String?
        public var scheduleName: String?
        public var saveToHistory: Bool?
        /// Everything in the mix has to do with today (see `DayMix`).
        public var dayMix: Bool?
        /// A trial run: nothing is saved and later mixes don't steer around its tracks.
        public var test: Bool?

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
            discovery: Bool? = false, adventurousness: Double? = nil, genreHint: Bool? = false,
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
            self.discovery = discovery; self.adventurousness = adventurousness; self.genreHint = genreHint
            self.keepKeys = keepKeys; self.leaveOutKeys = leaveOutKeys
            self.scheduleID = scheduleID; self.scheduleName = scheduleName
            self.saveToHistory = saveToHistory
        }

        enum CodingKeys: String, CodingKey {
            case prompt, genres, decades, artists, seasonal, discovery, adventurousness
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
            case dayMix = "day_mix"
            case test
        }

        /// Reads what it can. Requests also come from MediaSage's database and MacStatus, where decades are
        /// "1980s"; one unexpected field must not throw the whole request away.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func get<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? {
                (try? c.decodeIfPresent(type, forKey: key))
            }
            self.init(
                prompt: get(String.self, .prompt), seedTrackID: get(String.self, .seedTrackID),
                genres: get([String].self, .genres),
                decades: get([Int].self, .decades)
                    ?? get([String].self, .decades)?.compactMap { Int($0.prefix(4)) },
                artists: get([String].self, .artists), excludeArtists: get([String].self, .excludeArtists),
                includeUntagged: get(Bool.self, .includeUntagged), trackCount: get(Int.self, .trackCount),
                excludeLive: get(Bool.self, .excludeLive), minRating: get(Int.self, .minRating),
                maxTracksToAI: get(Int.self, .maxTracksToAI), seasonal: get(String.self, .seasonal),
                momentWeekday: get(Int.self, .momentWeekday), momentDaypart: get(String.self, .momentDaypart),
                momentAuto: get(Bool.self, .momentAuto), momentTitle: get(Bool.self, .momentTitle),
                useWeather: get(Bool.self, .useWeather), energyArc: get(String.self, .energyArc),
                discovery: get(Bool.self, .discovery), adventurousness: get(Double.self, .adventurousness),
                genreHint: get(Bool.self, .genreHint),
                keepKeys: get([String].self, .keepKeys), leaveOutKeys: get([String].self, .leaveOutKeys),
                scheduleID: get(String.self, .scheduleID), scheduleName: get(String.self, .scheduleName),
                saveToHistory: get(Bool.self, .saveToHistory)
            )
            dayMix = get(Bool.self, .dayMix)
            test = get(Bool.self, .test)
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
        /// False when the AI did not choose the tracks: the mix was made from the library by taste and sound.
        public let ai: Bool
        /// Why the AI was not used, in the language of the playlist; nil when it was.
        public let note: String?
    }

    /// Why a mix was made without the AI.
    enum WithoutAI: Sendable, Equatable {
        case featureOff, noKey, overBudget, failed(String), unusable

        func note(dutch: Bool) -> String {
            switch self {
            case .featureOff:
                return dutch ? "Zonder AI gemaakt: AI staat uit voor mixes. De nummers zijn gekozen op smaak en klank uit je bibliotheek."
                    : "Made without AI: AI is switched off for mixes. The tracks were chosen by taste and sound from your library."
            case .noKey:
                return dutch ? "Zonder AI gemaakt: er is geen AI ingesteld. De nummers zijn gekozen op smaak en klank uit je bibliotheek."
                    : "Made without AI: no AI is set up. The tracks were chosen by taste and sound from your library."
            case .overBudget:
                return dutch ? "Zonder AI gemaakt: het AI-budget van deze maand is op. De nummers zijn gekozen op smaak en klank uit je bibliotheek."
                    : "Made without AI: this month's AI budget is used up. The tracks were chosen by taste and sound from your library."
            case .failed(let why):
                return dutch ? "Zonder AI gemaakt: de AI gaf geen antwoord (\(why)). De nummers zijn gekozen op smaak en klank uit je bibliotheek."
                    : "Made without AI: the AI did not answer (\(why)). The tracks were chosen by taste and sound from your library."
            case .unusable:
                return dutch ? "Zonder AI gemaakt: het antwoord van de AI was niet bruikbaar. De nummers zijn gekozen op smaak en klank uit je bibliotheek."
                    : "Made without AI: the answer of the AI could not be used. The tracks were chosen by taste and sound from your library."
            }
        }
    }

    /// The stored value is "dutch" or "Dutch", depending on whether the setting was ever saved.
    public static var isDutch: Bool { playlistLanguage.lowercased() == "dutch" }

    public static var playlistLanguage: String {
        get {
            UserDefaults.standard.string(forKey: "playlist_language")
                ?? ((Locale.preferredLanguages.first?.lowercased().hasPrefix("nl") == true) ? "Dutch" : "English")
        }
        set { UserDefaults.standard.set(newValue, forKey: "playlist_language") }
    }

    /// One AI request: system prompt, user prompt, output cap → answer. Injected by tests.
    public typealias AskAI = @Sendable (_ system: String, _ user: String, _ maxTokens: Int) async throws -> LLMClient.CompletionWithUsage

    /// Generates a playlist emitting SSE-formatted chunks (`event: ...\ndata: ...\n\n`).
    ///
    /// Throws a `MixError` when no honest mix can be made; the failure is written to the run log too.
    public static func generate(
        request: GenerateRequest,
        database: DatabaseManager,
        tasteModel: TasteModelV2,
        discoveryEngine: DiscoveryCornerEngine,
        runLog: RunLogStore = .shared,
        llmConfig: LLMConfig = LLMConfigStore.load(),
        textEmbed: (@Sendable (String) -> [Float]?)? = nil,
        askAI: AskAI? = nil,
        monthlyLimit: Double = LLMBudget.monthlyLimit,
        emit: @escaping @Sendable (String, [String: Any]) -> Void = { _, _ in }
    ) async throws -> MixOutput {
        let runID = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()
        let started = Date()
        let trace = MixTrace(started: started)
        do {
            let purpose: LLMUsage.Purpose = request.scheduleID == nil ? .mix : .scheduled
            let effectiveConfig = LLMConfigStore.resolve(for: purpose, base: llmConfig) ?? llmConfig
            // Without the AI (no key, switched off, budget used up) the mix still comes, from the library.
            var withoutAI: WithoutAI?
            if askAI == nil, !LLMConfigStore.isEnabled(for: purpose) {
                withoutAI = .featureOff
            } else if askAI == nil, !effectiveConfig.isConfigured {
                withoutAI = .noKey
            } else if LLMBudget.isExhausted(limit: monthlyLimit, runLog: runLog, now: started) {
                withoutAI = .overBudget
            }
            let ask: AskAI? = withoutAI != nil ? nil : (askAI ?? { system, user, maxTokens in
                try await LLMClient.shared.completeWithUsage(
                    system: system, user: user, config: effectiveConfig, jsonMode: true,
                    temperature: 0.4, maxTokens: maxTokens, timeout: 300,
                    purpose: purpose
                )
            })
            return try await build(
                request: request, database: database, tasteModel: tasteModel, discoveryEngine: discoveryEngine,
                runLog: runLog, llmConfig: effectiveConfig, textEmbed: textEmbed,
                askAI: ask, withoutAI: withoutAI,
                runID: runID, started: started, trace: trace, emit: emit
            )
        } catch {
            runLog.write(kind: "runs", record: [
                "run_id": runID, "schedule": request.scheduleName ?? "ui",
                "schedule_id": request.scheduleID as Any? ?? NSNull(),
                "outcome": "error", "error": error.localizedDescription, "test": request.test ?? false,
                "duration_s": rounded(Date().timeIntervalSince(started)),
                "cost": trace.cost, "tokens": trace.tokens, "stages": trace.stages, "tracks": [Any](),
            ])
            throw error
        }
    }

    private static func rounded(_ value: Double) -> Double { (value * 100).rounded() / 100 }

    /// What happened during one run: timings, tokens and cost, also when it fails halfway.
    private final class MixTrace: @unchecked Sendable {
        private let started: Date
        private var stageStart: Date
        private(set) var stages: [[String: Any]] = []
        private(set) var tokens = 0
        private(set) var cost = 0.0

        init(started: Date) { self.started = started; self.stageStart = started }

        func stage(_ name: String, _ extra: [String: Any] = [:]) {
            let now = Date()
            var d = extra
            d["stage"] = name
            d["at_s"] = SmartMixGenerator.rounded(now.timeIntervalSince(started))
            d["took_s"] = SmartMixGenerator.rounded(now.timeIntervalSince(stageStart))
            stages.append(d)
            stageStart = now
        }

        func spent(_ reply: LLMClient.CompletionWithUsage, config: LLMConfig) {
            tokens += reply.totalTokens
            cost += ModelCatalog.estimateCost(
                config: config, promptTokens: reply.promptTokens, completionTokens: reply.completionTokens,
                cachedTokens: reply.cachedTokens)
        }
    }

    /// How long a skipped track stays out of new mixes.
    static let skipMemoryDays = 3.0

    private static func build(
        request: GenerateRequest, database: DatabaseManager, tasteModel: TasteModelV2,
        discoveryEngine: DiscoveryCornerEngine, runLog: RunLogStore, llmConfig: LLMConfig,
        textEmbed: (@Sendable (String) -> [Float]?)?, askAI: AskAI?, withoutAI: WithoutAI?,
        runID: String, started: Date, trace: MixTrace,
        emit: @escaping @Sendable (String, [String: Any]) -> Void
    ) async throws -> MixOutput {
        let wantCount = max(5, min(100, request.trackCount ?? 25))
        let maxAI = MixSelection.smartCandidateLimit(config: llmConfig, requested: request.maxTracksToAI)
        let isDutch = Self.isDutch
        let isTest = request.test ?? false
        let isScheduled = request.scheduleID != nil
        let saveHistory = (request.saveToHistory ?? true) && !isTest
        let prompt = (request.prompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        // Nothing to choose from at all is not the listener's filters: say so, with what to do. Checked before anything
        // is started, so an empty library never costs an AI call.
        if ((try? await database.trackCount()) ?? 0) == 0 { throw MixError.emptyLibrary }

        // 1. Load library, genres, moods, bans, enrichment & listen history concurrently
        emit("progress", ["step": "fetching", "message": isDutch ? "Bibliotheek laden..." : "Loading library..."])
        async let allRowsTask = database.unifiedTrackRows()
        async let bannedRawTask = database.bannedTrackIDs(for: request.scheduleID)
        async let genresByIDTask = database.trackGenresMap()
        async let moodsByIDTask = database.plexMoodsByTrackID()
        async let lbBonusesRawTask = database.listenBrainzRecBonuses()
        let knowTask = Task { await database.mixKnowledge() }
        let matrixTask = Task { await database.embeddingsMatrix() }
        async let listensTask = database.combinedListenHistory()
        // Moment, season & weather context
        let tz = TimeZone.current
        let resolvedMoment: (weekday: Int?, daypart: String?)
        if request.momentAuto == true {
            let c = Dayparts.coming(now: started, timeZone: tz)
            resolvedMoment = (c.weekday, c.daypart)
        } else {
            resolvedMoment = (request.momentWeekday, request.momentDaypart)
        }
        var momentLabel: String? = {
            if let wd = resolvedMoment.weekday, let dp = resolvedMoment.daypart {
                return isDutch ? Dayparts.labelNL(weekday: wd, daypart: dp) : Dayparts.labelEN(weekday: wd, daypart: dp)
            }
            return nil
        }()
        let targetDate = resolvedMoment.weekday.map { Dayparts.nextDate(matchingWeekday: $0, from: started, timeZone: tz) } ?? started
        let targetDay = DutchSeasons.DayDate(from: targetDate, timeZone: tz)
        let seasonalMode = request.seasonal == "auto" ? "subtle" : (request.seasonal ?? "subtle")
        let seasonText = DutchSeasons.context(for: targetDay, mode: seasonalMode)
        let daypartText = Dayparts.context(weekday: resolvedMoment.weekday, daypart: resolvedMoment.daypart)
        // The weather does not depend on the library: ask for it now, while the library loads.
        let weatherLabel = momentLabel
        let weatherTask = Task { () -> (text: String, rainy: Bool) in
            guard request.useWeather ?? true, WeatherService.isEnabled else { return ("", false) }
            if let dp = resolvedMoment.daypart, let def = Dayparts.definitions[dp] {
                let w = await WeatherService.shared.forMoment(
                    day: targetDay, startHour: def.startHour, endHour: def.endHour, label: weatherLabel ?? dp)
                return (w.promptLine, false)
            }
            let now = await WeatherService.shared.forNow()
            return (now.promptLine, (now.summary?.rainMm ?? 0) >= 1)
        }
        // So does the question about the request: it needs the prompt, the moment and the weather, plus two
        // small lists. It runs next to the library load instead of after it.
        let briefTask = Task { () -> (reply: LLMClient.CompletionWithUsage?, error: String?, moods: [String], genres: [String], context: String) in
            let weatherText = await weatherTask.value.text
            let context = [prompt, daypartText, weatherText, seasonText].filter { !$0.isEmpty }.joined(separator: "\n")
            let plexMoodNames = await database.allMoodNames().map(\.mood)
            let moodNames = plexMoodNames.isEmpty ? Self.clapMoodNames : plexMoodNames
            let genreNames = await database.topGenres(limit: 80).map(\.genre)
            guard let askAI, request.discovery != true, !context.isEmpty else { return (nil, nil, moodNames, genreNames, context) }
            let themeNames = await knowTask.value.themeNames
            do {
                let reply = try await askAI(MixBrief.systemPrompt(moods: moodNames, genres: genreNames, themes: themeNames), "Request: \(context)", 1500)
                return (reply, nil, moodNames, genreNames, context)
            } catch {
                return (nil, error.localizedDescription, moodNames, genreNames, context)
            }
        }

        // These four are not child tasks: whatever way this function ends, or when the mix is cancelled, they stop too.
        defer { weatherTask.cancel(); matrixTask.cancel(); briefTask.cancel(); knowTask.cancel() }

        let allRows = await allRowsTask
        let playable = MixSelection.playable(allRows)
        guard !playable.isEmpty else {
            throw MixError.emptyLibrary
        }
        // A listen, vote or recommendation may sit on another row of the same recording.
        var playableByMatch: [String: String] = [:]
        for t in playable { if let mk = t.matchKey, playableByMatch[mk] == nil { playableByMatch[mk] = t.id } }
        let playableIDs = Set(playable.map(\.id))
        var aliases: [String: String] = [:]
        for t in allRows where !playableIDs.contains(t.id) {
            if let mk = t.matchKey, let id = playableByMatch[mk] { aliases[t.id] = id }
        }
        func canonical(_ key: String) -> String {
            let id = TrackKey.internalID(key)
            return aliases[id] ?? id
        }

        let keepSet = Set((request.keepKeys ?? []).map(canonical))
        let seedID = request.seedTrackID.map(canonical)
        let banned = Set((await bannedRawTask).map(canonical))
        let avoid = Set((request.leaveOutKeys ?? []).map(canonical)).union(banned).subtracting(keepSet)
        let genresByID = await genresByIDTask
        // The same filters as the "N tracks match" counter on the filter page (see MixPool).
        let library = MixPool.eligible(
            rows: playable, request: request, keepSet: keepSet, seedID: seedID, genres: genresByID, now: started)
        let moodsByID = await moodsByIDTask
        var lbBonuses: [String: Double] = [:]
        for (id, bonus) in await lbBonusesRawTask {
            lbBonuses[canonical(id)] = max(bonus, lbBonuses[canonical(id)] ?? 0)
        }

        let weather = await Self.value(of: weatherTask)
        let weatherText = weather.text
        let rainy = weather.rainy
        let arc = Self.resolveArc(request.energyArc, daypart: resolvedMoment.daypart)
        trace.stage("context", ["daypart": resolvedMoment.daypart ?? "none", "arc": arc, "season": seasonalMode])

        // 2. What does the request ask for? One short question; without an answer the plain text still steers.
        // It was started together with the library load; here its answer is collected.
        var brief = MixBrief()
        let know = await Self.value(of: knowTask)
        let themeNames = know.themeNames
        let briefAnswer = await Self.value(of: briefTask)
        let context = briefAnswer.context
        if askAI != nil, request.discovery != true, !briefAnswer.context.isEmpty {
            emit("progress", ["step": "fetching", "message": isDutch ? "Je wens begrijpen..." : "Understanding your request..."])
            if let reply = briefAnswer.reply {
                trace.spent(reply, config: llmConfig)
                brief = MixBrief.parse(reply.text, moods: briefAnswer.moods, genres: briefAnswer.genres, themes: themeNames)
            } else if let error = briefAnswer.error {
                trace.stage("brief", ["error": error])
            }
        }
        let matrix = await Self.value(of: matrixTask)
        trace.stage("brief", ["sound": brief.sound, "moods": brief.moods,
                              "artists_named": brief.artists.count, "genres": brief.genres, "themes": brief.themes])

        // 3. Discovery corner, or everything that fits the chosen filters
        emit("progress", ["step": "searching", "message": isDutch ? "Passende nummers zoeken..." : "Searching your library..."])
        var pool = MixPool.withoutAvoided(library, avoid: avoid, keepSet: keepSet, seedID: seedID)
        let namedArtists = Set((request.artists ?? []).map { TrackIdentity.normalisedPrimaryArtist($0) })
        let artistsAreFilter = !namedArtists.isEmpty
        let wantedGenres = Set((request.genres ?? []).map { $0.lowercased() })
        func hasGenre(_ t: UnifiedTrackMeta, _ wanted: Set<String>) -> Bool { MixPool.hasGenre(t, wanted, genresByID) }
        var genresAreFilter = false
        var discoveryCornerLabel: String?
        var discoveryRememberedIDs: [String]?
        // The listen history is read once for the whole mix: the discovery corner, recent plays, daypart and the profile share it.
        let listens = await listensTask
        if request.discovery == true {
            guard let corner = await discoveryEngine.pickCorner(database: database, pool: pool, listens: listens) else {
                throw MixError.noDiscoveryCorner
            }
            pool = corner.unplayedTracks
            discoveryCornerLabel = corner.label
            discoveryRememberedIDs = corner.rememberedIDs
        } else {
            let narrowed = MixPool.narrowed(pool, request: request, wantCount: wantCount, genres: genresByID)
            pool = narrowed.pool
            genresAreFilter = narrowed.genresApplied
        }

        let albumByID = know.albums(of: pool)
        var dayHook: DayMix.Hook?
        if request.dayMix == true {
            var recent: Set<String> = []
            if let id = request.scheduleID { recent = Set(await database.scheduleRuns(scheduleID: id, limit: 5).compactMap(\.momentLabel)) }
            dayHook = DayMix.hook(day: targetDay, pool: pool, know: know, albums: albumByID, rainy: rainy,
                                  count: wantCount, dutch: isDutch, recent: recent)
            if let dayHook { (pool, momentLabel) = (dayHook.tracks, dayHook.label) }
            trace.stage("day", ["hook": dayHook?.label ?? "", "tracks": pool.count])
        }

        // 4. Score: fit with the request first, then taste, recommendations and variety
        let hist = ListenerBalance.historySummary(listens: listens, now: started.timeIntervalSince1970)
        let (tasteRanks, _) = await tasteModel.ranks(database: database)
        let activeHour = resolvedMoment.daypart.flatMap { Dayparts.definitions[$0]?.startHour }
        let daypartScores = TasteModelV2.daypartLift(
            listens: listens, hour: activeHour ?? Calendar.current.component(.hour, from: started),
            now: started.timeIntervalSince1970, canonical: canonical,
            weekend: Calendar.current.isDateInWeekend(targetDate))
        let recentRefs = runLog.recentTracks(hours: isScheduled ? VarietyEngine.memoryDays * 24 : VarietyEngine.freshHours)
        let skipSongs = VarietyEngine.songsToSkip(
            pool: pool, recent: recentRefs, scheduleID: request.scheduleID,
            avoid: avoid.union(keepSet), needed: wantCount * 8
        )
        if !artistsAreFilter { pool = pool.filter { !skipSongs.contains($0.id) } }
        // Played in the last two weeks: leave it out while enough others remain (by id or song key).
        let recentListens = listens.filter { $0.timestamp >= started.timeIntervalSince1970 - 14 * 86_400 }
        let recentlyHeard = Set(recentListens.compactMap(\.trackID).map(canonical))
        let recentlyHeardSongs = Set(recentListens.map { VarietyEngine.songKey(artist: $0.artist, title: $0.title) })
        let fresh = pool.filter {
            keepSet.contains($0.id) || $0.id == seedID
                || (!recentlyHeard.contains($0.id) && !recentlyHeardSongs.contains(TrackFacts.shared.songKey($0)))
        }
        if fresh.count >= wantCount * 8 { pool = fresh }
        // Skipped in the last three days: out of a new mix, again only while enough others remain.
        if !artistsAreFilter {
            let skipped = await database.recentlySkipped(days: Self.skipMemoryDays, now: started)
            if !skipped.ids.isEmpty || !skipped.matchKeys.isEmpty {
                let skippedIDs = Set(skipped.ids.map(canonical))
                let unskipped = pool.filter {
                    keepSet.contains($0.id) || $0.id == seedID
                        || (!skippedIDs.contains($0.id) && !($0.matchKey.map(skipped.matchKeys.contains) ?? false))
                }
                trace.stage("skips", ["recently_skipped": pool.count - unskipped.count])
                if unskipped.count >= wantCount * 8 { pool = unskipped }
            }
        }
        if isScheduled, !artistsAreFilter {
            let cooldownArtists = VarietyEngine.recentArtists(from: recentRefs, withinHours: 24)
            if !cooldownArtists.isEmpty {
                let cooled = pool.filter {
                    keepSet.contains($0.id) || $0.id == seedID
                        || cooldownArtists.isDisjoint(with: TrackFacts.shared.credited($0))
                }
                if cooled.count >= wantCount * 8 { pool = cooled }
            }
        }
        let artistPens = VarietyEngine.artistPenalties(pool: pool, recent: recentRefs)

        var sound: [String: Double] = [:]
        if let matrix, request.discovery != true {
            let ids = Set(pool.map(\.id))
            if let seedID {
                sound = SoundAffinity.bonuses(near: [seedID], matrix: matrix, allowed: ids)
            } else if let textEmbed {
                let texts = brief.sound.isEmpty ? (prompt.isEmpty ? [] : [prompt]) : brief.sound
                sound = SoundAffinity.bonuses(queries: texts.compactMap { textEmbed($0) }, matrix: matrix, allowed: ids)
            }
        }
        let fittingArtists = Set(brief.artists.map { TrackIdentity.normalisedPrimaryArtist($0) }).union(namedArtists)
        let briefGenres = Set(brief.genres.map { $0.lowercased() })
        let wantedMoods = Set(brief.moods)
        let moodCal = Self.buildMoodCalibration(from: library)
        let clapTargets = Self.clapMoodTargets(for: wantedMoods)

        // Artists that sound like the one the request names. The answer to the brief has to name it too, or "yes" and "air" count.
        let requestWords = " \(TrackIdentity.normalise(prompt)) "
        var examples = Set(brief.artists.map(MixKnowledge.artistKey)).filter { $0.count >= 3 && requestWords.contains(" \($0) ") }
        if let seed = seedID.flatMap({ id in library.first { $0.id == id } }) { examples.insert(MixKnowledge.artistKey(seed.artist)) }
        let soundalikes = Set(examples.flatMap { know.similar[$0] ?? [] })
        let briefThemes = Set(brief.themes)
        func hasStyle(_ t: UnifiedTrackMeta, _ wanted: Set<String>) -> Bool {
            albumByID[t.id].map { !$0.styles.isDisjoint(with: wanted) } ?? false
        }

        var scores: [String: Double] = [:]
        for t in pool {
            var s = sound[t.id] ?? 0
            if !soundalikes.isEmpty, soundalikes.contains(MixKnowledge.artistKey(t.artist)) { s += 1.2 }
            if !briefThemes.isEmpty, let own = t.matchKey.flatMap({ know.themes[$0] }) {
                s += min(2, Double(own.intersection(briefThemes).count)) * 0.7
            }
            if fittingArtists.contains(TrackIdentity.normalisedPrimaryArtist(t.artist)) { s += 2.0 }
            if !wantedGenres.isEmpty, !genresAreFilter, hasGenre(t, wantedGenres) || hasStyle(t, wantedGenres) { s += 2.0 }
            if !briefGenres.isEmpty, hasGenre(t, briefGenres) || hasStyle(t, briefGenres) { s += 1.0 }
            if let ms = moodsByID[t.id], !ms.isEmpty {
                if !wantedMoods.isEmpty {
                    s += min(3, Double(ms.intersection(wantedMoods).count)) * 0.6
                }
            } else if !clapTargets.moods.isEmpty {
                let fm = t.floatMoods
                var matches = 0
                for m in clapTargets.moods {
                    let hit = moodCal.map { cal in
                        fm[m].map { cal.calibratedScore(m, $0) >= 0.5 } ?? false
                    } ?? ((fm[m] ?? 0) >= 0.35)
                    if hit { matches += 1 }
                }
                if matches > 0 { s += min(2.0, Double(matches)) * 0.6 }
            }
            if clapTargets.valenceSign != 0, let val = t.attributes["valence"] {
                s += Double(clapTargets.valenceSign) * (val - 0.5) * 0.8
            }
            if let rank = tasteRanks[t.id] {
                // Plateau top 20% so taste keeps out misfits without narrowing every mix to the same hits
                s += (min(rank, 0.8) - 0.5) * 2.0 * tasteWeight
            }
            if let dp = daypartScores[t.id] { s += 0.35 * dp }
            if let lb = lbBonuses[t.id] { s += lb }
            if let pen = artistPens[t.id] { s += pen }
            scores[t.id] = s
        }

        // Deduplicate versions (original album wins)
        var (deduped, droppedVersions) = VarietyEngine.bestVersions(pool: pool, scores: &scores)
        var rng = SplitMix64RNG(seed: UInt64(started.timeIntervalSince1970))
        let jitter = Dictionary(deduped.map { ($0.id, rng.nextDouble() * 0.45) }, uniquingKeysWith: { a, _ in a })
        func order(_ id: String) -> Double { (scores[id] ?? 0) + (jitter[id] ?? 0) }
        deduped.sort { order($0.id) > order($1.id) }
        // Artists the request itself names ("in de stijl van Dire Straits") may appear more than once.
        let promptWords = " \(TrackIdentity.normalise(prompt)) "
        let namedInPrompt = Set(deduped.map { TrackIdentity.normalisedPrimaryArtist($0.artist) })
            .filter { $0.count >= 3 && promptWords.contains(" \($0) ") }.union(namedArtists)
        if !artistsAreFilter {
            // The full number of candidates stays: a long list is what keeps the mixes varied. A discovery corner is
            // small, so there the artists come first.
            let small = request.discovery == true || dayHook != nil
            deduped = MixSelection.spread(deduped, perArtist: small ? 3 : 5, needed: small ? wantCount * 4 : maxAI, except: namedInPrompt)
        }
        func group(_ t: UnifiedTrackMeta) -> String {
            ListenerBalance.classify(artist: t.artist, title: t.title, heardSongs: hist.songs, artistCounts: hist.artists)
        }

        // Mostly the best scoring tracks, plus a quarter from the band just below for surprise.
        let keepHead = Int(Double(maxAI) * 0.75)
        var candidates = Array(deduped.prefix(keepHead))
        if deduped.count > keepHead {
            var tail = Array(deduped[keepHead..<min(deduped.count, maxAI * 3)])
            for i in stride(from: tail.count - 1, through: 1, by: -1) {
                tail.swapAt(i, rng.nextInt(upperBound: i + 1))
            }
            candidates.append(contentsOf: tail.prefix(maxAI - candidates.count))
        }
        // Tracks that carry the moment in their title ("Driving Home for Christmas")
        if request.discovery != true, seasonalMode == "subtle" || seasonalMode == "strong" {
            let have = Set(candidates.map(\.id))
            let extra = DutchSeasons.keywordTracks(pool: deduped, day: targetDay, mode: seasonalMode)
                .filter { !have.contains($0.id) && !avoid.contains($0.id) }
            candidates = Array(candidates.prefix(max(wantCount * 2, maxAI - extra.count))) + extra
        }
        if isScheduled, !artistsAreFilter {
            candidates = MixSelection.withNew(candidates, ranked: deduped, share: 0.3) { group($0) == ListenerBalance.new }
        }
        let pinnedTracks = library.filter { keepSet.contains($0.id) }
        candidates.removeAll { keepSet.contains($0.id) || $0.id == seedID }
        guard !candidates.isEmpty else { throw MixError.emptyPool }
        // Shuffled, so the AI doesn't read the order as a ranking.
        for i in stride(from: candidates.count - 1, through: 1, by: -1) {
            candidates.swapAt(i, rng.nextInt(upperBound: i + 1))
        }

        let groupByID = Dictionary((candidates + pinnedTracks).map { ($0.id, group($0)) }, uniquingKeysWith: { a, _ in a })
        let profile = await ListenerBalance.buildProfile(
            database: database, now: started.timeIntervalSince1970, listens: listens, rows: allRows, genres: genresByID)
        trace.stage("pool", ["pool": pool.count, "candidates": candidates.count, "dropped_versions": droppedVersions,
                             "groups": Dictionary(grouping: groupByID.values, by: { $0 }).mapValues(\.count),
                             "sound_matched": candidates.filter { sound[$0.id] != nil }.count,
                             "discovery_corner": discoveryCornerLabel ?? ""])

        // 5. The AI chooses
        emit("progress", ["step": "ai_working", "message": isDutch
            ? (askAI == nil ? "Nummers kiezen op smaak en klank..." : "Nummers kiezen met AI...")
            : (askAI == nil ? "Choosing tracks by taste and sound..." : "Selecting tracks with AI...")])
        var quota: [String: Int]?
        if request.discovery != true, !artistsAreFilter, isScheduled || request.adventurousness != nil {
            var shares = ListenerBalance.sampleShares(
                ownMix: hist.ownMix, outcomes: RunInsightsEngine.groupOutcomes(store: runLog))
            if let adv = request.adventurousness {
                shares = ListenerBalance.adjustShares(shares, adventurousness: adv)
            }
            quota = ListenerBalance.quotas(count: wantCount, shares: shares)
        }
        let toPick = wantCount - min(pinnedTracks.count, wantCount - 1)
        let oversample = max(toPick + 3, Int((Double(toPick) * oversampleFactor).rounded(.up)))
        var parts: [String] = []
        if !prompt.isEmpty { parts.append("Request: \(prompt)") }
        if let seed = seedID.flatMap({ id in library.first { $0.id == id } }) {
            parts.append("Seed track (do not include it): \(seed.artist) - \(seed.title). Pick tracks that go with it.")
        }
        if let dc = discoveryCornerLabel {
            parts.append("This is a discovery mix: every candidate comes from one corner of the library (\(dc)) the listener "
                + "rarely plays. Pick the most rewarding tracks, with a few accessible ones as a way in.")
        }
        if let dayHook {
            parts.append("This is the mix of the day: \(dayHook.about). Where it fits, let the reason say what the track has to do with today.")
        }
        if artistsAreFilter { parts.append("Only tracks by: \((request.artists ?? []).joined(separator: ", ")).") }
        for text in [daypartText, seasonText, weatherText, ListenerBalance.profilePromptText(profile)] where !text.isEmpty {
            parts.append(text)
        }
        if arc != "none" {
            parts.append("Energy shape of the playlist: \(arc.replacingOccurrences(of: "_", with: " ")). Pick tracks whose energy covers it.")
        }
        if VarietyEngine.wantsNoVocals(prompt) { parts.append("Only instrumental tracks: no vocals or singing.") }
        if let quota {
            parts.append("Aim for about \(quota[ListenerBalance.heard] ?? 0) heard, \(quota[ListenerBalance.artist] ?? 0) artist "
                + "and \(quota[ListenerBalance.new] ?? 0) new tracks: count the notes in [brackets]. Every part has to be there, "
                + "the new ones too.")
        }
        if !pinnedTracks.isEmpty {
            parts.append("The listener keeps these tracks. Do not pick them again; choose what sits well next to them:\n"
                + pinnedTracks.map { "- \($0.artist) - \($0.title)" }.joined(separator: "\n"))
        }
        let notes = Dictionary(candidates.compactMap { t -> (String, String)? in
            if let note = dayHook?.notes[t.id] { return (t.id, note) }
            guard let about = t.matchKey.flatMap({ know.themes[$0] }) else { return nil }
            return (t.id, "about \(about.sorted().prefix(3).joined(separator: "/"))")
        }, uniquingKeysWith: { a, _ in a })
        parts.append("Candidates:\n" + candidateLines(candidates, moods: moodsByID, groups: groupByID, moodCalibration: moodCal, notes: notes))
        let system = curatorPrompt(picks: oversample, onePerArtist: !artistsAreFilter, dutch: isDutch)
        let user = parts.joined(separator: "\n\n")

        // Thinking grows with the number of picks; other models only need room for the answer.
        let room = ModelCatalog.reasoningEffort(model: llmConfig.effectiveModel) == nil ? 8192 : min(max(8192, oversample * 600), 40_000)

        var best = MixSelection.Outcome()
        var received = 0
        var failure: String?
        if let askAI {
            for attempt in 1...2 {
                let reply: LLMClient.CompletionWithUsage
                do {
                    reply = try await askAI(system, user, room)
                } catch {
                    failure = error.localizedDescription
                    break
                }
                trace.spent(reply, config: llmConfig)
                let picks = MixSelection.parsePicks(reply.text)
                received = max(received, picks.count)
                let outcome = MixSelection.choose(
                    picks: picks, candidates: candidates, count: wantCount, keep: pinnedTracks,
                    tasteRanks: tasteRanks, groups: groupByID, quota: quota,
                    namedArtists: namedInPrompt, onePerArtist: !artistsAreFilter
                )
                if outcome.tracks.count > best.tracks.count || attempt == 1 { best = outcome }
                // Enough to call it the AI's mix; a handful of gaps is filled below and counted.
                if best.tracks.count * 5 >= wantCount * 3 { break }
                trace.stage("retry", ["picks": picks.count, "matched": outcome.matched])
            }
        }
        var missingAI = withoutAI
        if askAI != nil, best.tracks.count * 2 < min(wantCount, candidates.count) {
            missingAI = failure.map { .failed($0) } ?? .unusable
        }
        if let missingAI {
            // No AI, or nothing usable from it: the library's own ranking (taste, sound, mood, variety) chooses.
            let ranked = candidates.sorted { order($0.id) > order($1.id) }
            let reason = isDutch ? "Gekozen op smaak en klank." : "Selected by taste and sound."
            best = MixSelection.choose(
                picks: ranked.indices.map { MixSelection.Pick(number: $0 + 1, reason: reason) },
                candidates: ranked, count: wantCount, keep: pinnedTracks,
                tasteRanks: tasteRanks, groups: groupByID, quota: quota,
                namedArtists: namedInPrompt, onePerArtist: !artistsAreFilter
            )
            guard !best.tracks.isEmpty else { throw MixError.emptyPool }
            trace.stage("without_ai", ["why": "\(missingAI)", "tracks": best.tracks.count])
        }
        let aiUsed = missingAI == nil
        let aiNote = missingAI?.note(dutch: isDutch)

        // 6. Fill gaps with what sounds most like the chosen tracks
        emit("progress", ["step": "matching", "message": isDutch ? "Nummers op volgorde zetten..." : "Ordering tracks..."])
        var backfilled = 0
        if best.tracks.count < wantCount {
            var near = scores
            if let matrix {
                let extra = SoundAffinity.bonuses(near: best.tracks.map(\.id), matrix: matrix, allowed: Set(candidates.map(\.id)))
                for (id, bonus) in extra { near[id, default: 0] += bonus }
            }
            backfilled = MixSelection.fill(
                &best, from: candidates, count: wantCount, scores: near,
                reason: isDutch ? "Aanvulling die qua klank bij de rest past." : "Added because it sounds like the rest."
            )
        }
        let reasons = best.reasons
        trace.stage("match", ["picks": received, "matched": best.matched, "unmatched": best.unmatched, "backfilled": backfilled])

        // 7. Flow ordering + 50% wave / smooth A/B on scheduled runs
        let useWave = isScheduled && Bool.random()
        var flowVectors: [String: [Float]] = [:]
        if let matrix {
            let idxByKey = matrix.indexByKey()
            flowVectors.reserveCapacity(best.tracks.count)
            for t in best.tracks {
                if let row = idxByKey[t.id] {
                    flowVectors[t.id] = matrix.vector(at: row)
                }
            }
        }
        let ordered = Self.orderByFlow(
            tracks: best.tracks, arc: arc, waveAmplitude: useWave ? waveAmplitude : 0, embeddings: flowVectors
        )
        var flowMeta: [String: Any] = ["arc": arc, "shape": useWave ? "wave" : "smooth"]
        if ordered.count > 1, !flowVectors.isEmpty {
            let unitFlow = flowVectors.compactMapValues(Self.unitVector)
            var simSum = 0.0
            var simPairs = 0
            for pair in zip(ordered, ordered.dropFirst()) {
                if let dist = Self.sonicDistance(unitFlow[pair.0.id], unitFlow[pair.1.id]) {
                    simSum += 1.0 - dist
                    simPairs += 1
                }
            }
            if simPairs > 0 {
                flowMeta["sonic_avg_sim"] = ((simSum / Double(simPairs)) * 1000).rounded() / 1000
            }
        }
        trace.stage("flow", flowMeta)

        // 8. Title and story, written about the tracks that are really in it
        emit("progress", ["step": "narrative", "message": isDutch ? "Het verhaal schrijven..." : "Writing the story..."])
        var baseTitle = ""
        var narrative = ""
        if let askAI, aiUsed {
            do {
                let list = ordered.map { t in
                    "\(t.artist) - '\(t.title)'" + (know.fact(t, album: albumByID[t.id]).map { " (\($0))" } ?? "")
                }.joined(separator: "\n")
                let about = discoveryCornerLabel.map { "A discovery mix from a rarely visited corner: \($0)" } ?? ([dayHook.map { "The mix of the day: \($0.about)." }, context].compactMap { $0 }.joined(separator: "\n"))
                let reply = try await askAI(narrativePrompt(dutch: isDutch), "Request: \(about)\n\nTracks, in order:\n\(list)", 1500)
                trace.spent(reply, config: llmConfig)
                let obj = MixSelection.jsonObject(in: reply.text)
                baseTitle = (obj?["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                narrative = MixKnowledge.withoutInventedYears(
                    (obj?["narrative"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines), given: "\(about)\n\(list)")
            } catch {
                // The mix itself is fine; only its text is missing.
                trace.stage("narrative", ["error": error.localizedDescription])
            }
        }
        if baseTitle.isEmpty {
            if let dc = discoveryCornerLabel {
                baseTitle = "Ontdekkingsmix · \(dc)"
            } else if let ml = momentLabel {
                baseTitle = "\(Dayparts.defaultTitle) · \(ml)"
            } else {
                baseTitle = prompt.isEmpty ? "RoonSage Mix" : String(prompt.prefix(48))
            }
        }
        trace.stage("narrative", ["title": baseTitle])

        emit("narrative", [
            "playlist_title": baseTitle,
            // Without the AI there is no story: the note says why, and the page shows it where the story would be.
            "narrative": narrative.isEmpty ? (aiNote ?? "") : narrative,
            "track_reasons": reasons,
            "user_request": prompt,
            "ai": aiUsed,
            "note": aiNote as Any? ?? NSNull(),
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
                energy: t.energy.map(rounded),
                reason: reasons[t.id],
                group: groupByID[t.id],
                taste: tasteRanks[t.id].map(rounded)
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
            var reqData = try? JSONEncoder().encode(request)
            // A saved library mix must still say that it is one when it is opened again.
            if let aiNote, let data = reqData, var stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                stored["without_ai"] = aiNote
                reqData = try? JSONSerialization.data(withJSONObject: stored)
            }
            let record = MixResultRecord(
                id: rid,
                resultType: request.seedTrackID != nil ? "seed_playlist" : "prompt_playlist",
                title: baseTitle,
                subtitle: isDutch ? "\(dtos.count) nummers" : "\(dtos.count) tracks",
                prompt: request.prompt,
                snapshotJSON: String(data: snapData, encoding: .utf8) ?? "[]",
                requestJSON: reqData.flatMap { String(data: $0, encoding: .utf8) },
                trackCount: dtos.count,
                artKey: dtos.first?.imageKey,
                createdAt: ISO8601DateFormatter().string(from: Date())
            )
            try? await database.saveMixResult(record)
        }

        // Only a real refresh moves the rotation on; trying a discovery mix out must not use up a corner.
        if isScheduled, !isTest, let ids = discoveryRememberedIDs, let label = discoveryCornerLabel {
            try? await database.appendDiscoveryHistoryV2(at: Date().timeIntervalSince1970, trackIDs: ids, label: label)
        }

        let trackLogs: [[String: Any]] = dtos.map { d in
            [
                "rating_key": d.ratingKey, "artist": d.artist, "title": d.title,
                "bpm": d.bpm as Any? ?? NSNull(), "camelot": d.camelot as Any? ?? NSNull(),
                "energy": d.energy as Any? ?? NSNull(), "group": d.group as Any? ?? NSNull(),
                "taste": d.taste as Any? ?? NSNull(), "lb": lbBonuses[d.ratingKey] != nil,
            ]
        }
        let loggedSchedule: String = {
            guard let name = request.scheduleName, !name.isEmpty else { return "ui" }
            if request.momentAuto == true, request.momentTitle != false, let ml = momentLabel {
                return MixScheduler.momentTitle(name, label: ml)
            }
            return name
        }()
        runLog.write(kind: "runs", record: [
            "run_id": runID,
            "schedule": loggedSchedule,
            "schedule_id": request.scheduleID as Any? ?? NSNull(),
            "outcome": "ok",
            "test": isTest,
            "title": baseTitle,
            "ai": aiUsed,
            "ai_note": aiNote as Any? ?? NSNull(),
            "duration_s": rounded(Date().timeIntervalSince(started)),
            "cost": trace.cost,
            "tokens": trace.tokens,
            "stages": trace.stages,
            "tracks": trackLogs,
        ])

        emit("complete", [
            "run_id": runID,
            "result_id": resultID as Any? ?? NSNull(),
            "track_count": dtos.count,
            "backfilled": backfilled,
            "token_count": trace.tokens,
            "estimated_cost": trace.cost,
            "playlist_title": baseTitle,
            "narrative": narrative,
            "moment_label": momentLabel as Any? ?? NSNull(),
            "track_reasons": reasons,
            "ai": aiUsed,
            "note": aiNote as Any? ?? NSNull(),
        ])
        await PlaybackEventHub.shared.publish(event: "mix", payload: [
            "kind": isScheduled ? "schedule" : "mix",
            "schedule_id": request.scheduleID as Any? ?? NSNull(),
            "title": baseTitle,
            "outcome": "ok",
        ])

        return MixOutput(
            runID: runID, resultID: resultID, playlistTitle: baseTitle, narrative: narrative,
            momentLabel: momentLabel, tracks: dtos, trackReasons: reasons,
            tokenCount: trace.tokens, estimatedCost: trace.cost,
            shape: useWave ? "wave" : "smooth", energyArc: arc,
            discoveryCorner: discoveryCornerLabel, discoveryIDs: discoveryRememberedIDs,
            ai: aiUsed, note: aiNote
        )
    }

    // MARK: - Prompts

    /// Samples up to `maxSample` tracks deterministically to calibrate raw CLAP mood cosines against the library.
    static func buildMoodCalibration(from library: [UnifiedTrackMeta], maxSample: Int = 4000) -> MoodCalibration? {
        let indices = library.indices.filter {
            if let raw = library[$0].moodsJSON, !raw.isEmpty { return true }
            return false
        }
        guard indices.count >= 8, maxSample > 0 else { return nil }
        let step = max(1, indices.count / maxSample)
        var sampled: [[String: Float]] = []
        sampled.reserveCapacity(min(indices.count, maxSample + 1))
        for pos in Swift.stride(from: 0, to: indices.count, by: step) {
            let fm = library[indices[pos]].floatMoods
            if !fm.isEmpty { sampled.append(fm) }
        }
        guard sampled.count >= 8 else { return nil }
        return MoodCalibration(moodDictionaries: sampled)
    }

    /// Maps Plex/CLAP mood tags onto the 6 CLAP mood axes plus a coarse valence direction (`+1` bright, `-1` dark, `0` neutral).
    static func clapMoodTargets(for wantedMoods: Set<String>) -> (moods: Set<String>, valenceSign: Int) {
        guard !wantedMoods.isEmpty else { return ([], 0) }
        let lower = Set(wantedMoods.map { $0.lowercased() })
        let axisMap: [(axis: String, terms: Set<String>)] = [
            ("relaxed", ["relaxed", "calm/peaceful", "calm", "soothing", "gentle", "soft/quiet", "laid-back/mellow",
                         "mellow", "delicate", "meditative", "ethereal", "dreamy", "intimate", "ambient", "atmospheric",
                         "nocturnal", "warm", "smooth", "tender", "reflective", "peaceful", "restrained", "sparse", "languid"]),
            ("sad", ["sad", "melancholy", "gloomy", "dark", "brooding", "bleak", "somber", "plaintive", "poignant",
                     "bittersweet", "wistful", "yearning", "nostalgic", "sentimental", "tense/anxious", "ominous",
                     "weary", "lonely", "heartbreaking"]),
            ("happy", ["happy", "cheerful", "sunny", "joyous", "playful", "upbeat", "bright", "fun", "carefree",
                       "amiable/good-natured", "uplifting", "summery", "feel-good", "sweet", "whimsical"]),
            ("aggressive", ["aggressive", "intense", "fiery", "angry", "hostile", "fierce", "belligerent", "volatile",
                            "visceral", "explosive", "harsh", "heavy", "rowdy", "raucous", "rebellious", "brash",
                            "manic", "urgent"]),
            ("danceable", ["danceable", "groovy", "funky", "pulsing", "kinetic", "driving", "rhythmic", "club", "bouncy"]),
            ("party", ["party", "celebratory", "festive", "exuberant", "euphoric", "rollicking", "boisterous",
                       "lively", "rousing", "exciting", "thrilling", "fun"]),
        ]
        var targetMoods: Set<String> = []
        for (axis, terms) in axisMap where !lower.isDisjoint(with: terms) {
            targetMoods.insert(axis)
        }
        let bright: Set<String> = [
            "happy", "cheerful", "sunny", "joyous", "playful", "upbeat", "bright", "fun",
            "exuberant", "carefree", "celebratory", "summery", "uplifting", "feel-good", "party",
        ]
        let dark: Set<String> = [
            "sad", "melancholy", "gloomy", "dark", "brooding", "bleak", "somber",
            "plaintive", "poignant", "tense/anxious", "ominous", "bittersweet", "wistful", "heartbreaking",
        ]
        let wantsBright = !lower.isDisjoint(with: bright)
        let wantsDark = !lower.isDisjoint(with: dark)
        let valenceSign = (wantsBright && !wantsDark) ? 1 : ((wantsDark && !wantsBright) ? -1 : 0)
        return (targetMoods, valenceSign)
    }

    /// One numbered line per candidate. The explicit `String` matters: without it Swift picks GRDB's `SQL`
    /// for the interpolation in this module and the AI receives a debug dump instead of the songs.
    static func candidateLines(
        _ candidates: [UnifiedTrackMeta], moods: [String: Set<String>] = [:], groups: [String: String] = [:],
        moodCalibration: MoodCalibration? = nil, notes: [String: String] = [:]
    ) -> String {
        let lines: [String] = candidates.enumerated().map { idx, t -> String in
            var cues: [String] = []
            if let b = t.bpm, b > 0 { cues.append("\(Int(b.rounded()))bpm") }
            if let e = t.energy { cues.append("e\(Int((e * 10).rounded()))") }
            let attrs = t.attributes
            if let v = attrs["valence"] {
                cues.append("v\(Int((min(1, max(0, v)) * 10).rounded()))")
            }
            if let ac = attrs["acousticness"] {
                if ac >= 0.72 { cues.append("acoustic") } else if ac <= 0.15 { cues.append("electronic") }
            }
            if let inst = attrs["instrumentalness"], inst >= 0.65 {
                cues.append("instrumental")
            }
            if let ms = moods[t.id], !ms.isEmpty {
                cues.append(ms.sorted().prefix(3).joined(separator: "/"))
            } else {
                let fm = t.floatMoods
                if !fm.isEmpty {
                    let cm = moodCalibration?.topMoods(fm, limit: 2, zFloor: 0.6)
                        ?? MoodCalibration.uncalibratedTopMoods(fm, limit: 2, floor: 0.35)
                    if !cm.isEmpty { cues.append(cm.joined(separator: "/")) }
                }
            }
            if let note = notes[t.id] { cues.append(note) }
            if let g = groups[t.id] { cues.append(g) }
            let cueText = cues.isEmpty ? "" : " [\(cues.joined(separator: ", "))]"
            let year = t.year.map { " (\($0))" } ?? ""
            return "\(idx + 1). \(t.artist) - \(t.title)\(year)\(cueText)"
        }
        return lines.joined(separator: "\n")
    }

    static func languageRule(dutch: Bool) -> String {
        dutch
            ? "natural, correctly spelled Dutch: no invented words and no words from other languages mixed in. "
                + "Song titles and artist names stay as they are"
            : "English"
    }

    static func curatorPrompt(picks: Int, onePerArtist: Bool, dutch: Bool) -> String {
        """
        You are a music curator making a playlist from a listener's own library.
        Select ONLY from the numbered candidate list: a track that is not on it is not in the library.
        Notes in [brackets] are measured from the audio: tempo, energy (e0 calm - e10 intense), valence (v0 dark/melancholic - v10 bright/joyful), acoustic/electronic/instrumental character, moods, what the lyrics are about (in Dutch) or when the album came out, and whether \
        the listener has heard the song before (heard), knows the artist but not the song (artist), or neither (new). \
        Trust them over what you assume from a title.
        The request comes first. Every pick has to fit it; leave out what doesn't, however well known.
        Return strict JSON: {"picks": [{"n": 1, "artist": "...", "title": "...", "reason": "..."}]}, best first, \
        where n is the number in the list.
        Give \(picks) picks\(onePerArtist ? ", at most one per artist unless the request names that artist" : "").
        The order is decided later: a reason (one sentence) describes the track itself, its sound or story, never its place.
        Write every reason in \(languageRule(dutch: dutch)).
        """
    }

    static func narrativePrompt(dutch: Bool) -> String {
        """
        You write the liner note for a playlist. Return strict JSON: {"title": "...", "narrative": "..."}.
        title: 2 to 5 evocative words, no date. narrative: 3 sentences, under 400 characters, about the mood, \
        naming 3 or 4 of the listed songs in single quotes. Only mention songs from the list.
        What stands in (brackets) behind a song is checked. Work one or two of those facts in when they tell something; \
        never add dates, names or other facts of your own.
        Write both in \(languageRule(dutch: dutch)).
        """
    }

    // MARK: - Helpers

    /// The value of a task that is not a child task; cancelling the caller cancels it as well.
    private static func value<T: Sendable>(of task: Task<T, Never>) async -> T {
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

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
        let zig = waveAmplitude > 0 ? sin(fraction * .pi * 6.0) * sin(fraction * .pi) * waveAmplitude : 0
        return min(1.0, max(0.0, base + zig))
    }

    static func arcPenalty(energy: Double, target: Double) -> Double {
        let d = abs(energy - target)
        return d * 2.0 + d * d * 4.0
    }

    static func unitVector(_ v: [Float]) -> [Float]? {
        guard !v.isEmpty else { return nil }
        var sumSq: Float = 0
        vDSP_svesq(v, 1, &sumSq, vDSP_Length(v.count))
        let n = sumSq.squareRoot()
        guard n > 1e-9 else { return nil }
        let inv = 1.0 / n
        return v.map { $0 * inv }
    }

    static func sonicDistance(_ a: [Float]?, _ b: [Float]?) -> Double? {
        guard let a, let b, !a.isEmpty, a.count == b.count else { return nil }
        var dot: Float = 0
        vDSP_dotpr(a, 1, b, 1, &dot, vDSP_Length(a.count))
        return min(1.0, max(0.0, 1.0 - Double(dot)))
    }

    public static func orderByFlow(
        tracks: [UnifiedTrackMeta], arc: String, waveAmplitude: Double = 0,
        embeddings: [String: [Float]] = [:]
    ) -> [UnifiedTrackMeta] {
        guard tracks.count > 2, arc != "none" else { return tracks }
        let unitByID = embeddings.compactMapValues(Self.unitVector)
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
            let prevArtists = Set(TrackIdentity.creditedArtists(prev.artist))
            let prevVec = unitByID[prev.id]
            let bestIdx = remaining.indices.min { i, j in
                func cost(_ t: UnifiedTrackMeta) -> Double {
                    var c = Self.arcPenalty(energy: t.energy ?? 0.5, target: targetE)
                    c += JourneyEngine.transitionPenalty(prev, t)
                    if let d = Self.sonicDistance(prevVec, unitByID[t.id]) {
                        c += d * sonicWeight
                    }
                    if !prevArtists.isDisjoint(with: TrackIdentity.creditedArtists(t.artist)) { c += 5.0 }
                    return c
                }
                return cost(remaining[i]) < cost(remaining[j])
            } ?? 0
            ordered.append(remaining.remove(at: bestIdx))
        }
        return smoothed(ordered, embeddings: unitByID) { targetEnergy(position: $0, arc: arc, waveAmplitude: waveAmplitude) }
    }

    /// Picking the best next song each time leaves the misfits for the end. This swaps two songs, or turns a stretch
    /// around, as long as the whole gets better: energy near its target, songs that run into each other, and no
    /// artist twice in a row.
    static func smoothed(
        _ tracks: [UnifiedTrackMeta], embeddings: [String: [Float]] = [:],
        target: (Double) -> Double
    ) -> [UnifiedTrackMeta] {
        let n = tracks.count
        guard n > 2 else { return tracks }
        let unitByID = embeddings.compactMapValues(Self.unitVector)
        let unitVecs = tracks.map { unitByID[$0.id] }
        let targets = (0..<n).map { target(Double($0) / Double(n - 1)) }
        let artistSets = tracks.map { Set(TrackIdentity.creditedArtists($0.artist)) }
        let place = tracks.map { t in targets.map { Self.arcPenalty(energy: t.energy ?? 0.5, target: $0) } }
        let link = tracks.indices.map { i in
            tracks.indices.map { j -> Double in
                guard i != j else { return 0 }
                return JourneyEngine.transitionPenalty(tracks[i], tracks[j])
                    + (1 - (MixFit(from: tracks[i], to: tracks[j]).score ?? 0.5)) * fitWeight
                    + (sonicDistance(unitVecs[i], unitVecs[j]) ?? 0) * sonicWeight
                    + (!artistSets[i].isDisjoint(with: artistSets[j]) ? 5.0 : 0)
            }
        }
        var order = Array(0..<n)
        func cost(_ o: [Int]) -> Double {
            var sum = 0.0
            for at in 0..<n { sum += place[o[at]][at] + (at > 0 ? link[o[at - 1]][o[at]] : 0) }
            return sum
        }
        var best = cost(order)
        for _ in 0..<12 {
            var improved = false
            for i in 0..<(n - 1) {
                for j in (i + 1)..<n {
                    var swapped = order
                    swapped.swapAt(i, j)
                    var turned = order
                    turned[i...j].reverse()
                    for tried in [swapped, turned] {
                        let c = cost(tried)
                        if c < best - 1e-9 { (best, order, improved) = (c, tried, true) }
                    }
                }
            }
            if !improved { break }
        }
        return order.map { tracks[$0] }
    }

    /// What a jump between two songs weighs against energy: as much as one song sitting 0.3 off its target.
    private static let fitWeight = 0.6
    private static let sonicWeight = 0.8
}
