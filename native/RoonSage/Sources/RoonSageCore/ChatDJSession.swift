import Foundation
import Observation

/// Chat DJ — a conversational agent that runs Roon for you: "zet iets rustigs op
/// in de woonkamer, volume 30". The model works through tool calls: it finds
/// tracks in the local library (the same request analyzer + sonic rerank as
/// Ask), then plays, queues, skips or sets the volume on a zone.
///
/// Library-first: the model can only play tracks a tool returned. Every found
/// track gets a session-wide number (#12) and `play_tracks` accepts nothing
/// else, so an invented title has no way to reach a zone.
///
/// History is kept per session and trimmed to the last few user turns. A turn
/// that fails is rolled back whole, so the history never ends on an unanswered
/// tool result — Mistral rejects a user message straight after a tool message.
@MainActor
@Observable
public final class ChatDJSession {

    public struct Line: Identifiable, Equatable, Sendable {
        public enum Speaker: Sendable, Equatable { case user, dj, action, error }
        public let id = UUID()
        public let speaker: Speaker
        public let text: String
    }

    public private(set) var transcript: [Line] = []
    public private(set) var isWorking = false

    private let client: RoonClient
    @ObservationIgnored private var history: [LLMChatMessage] = []
    @ObservationIgnored private var candidates: [Int: TrackRecord] = [:]
    @ObservationIgnored private var nextNumber = 1

    /// Tool rounds per user turn before giving up.
    static let maxRounds = 6
    /// User turns of context sent to the model.
    static let keptUserTurns = 8
    /// Tracks listed per find call — enough choice, few tokens.
    static let resultLimit = 25

    public init(client: RoonClient) { self.client = client }

    /// Forget the conversation (not the zones or the library).
    public func reset() {
        guard !isWorking else { return }
        transcript = []; history = []; candidates = [:]; nextNumber = 1
    }

    public func send(_ text: String) async {
        let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }

        transcript.append(Line(speaker: .user, text: request))
        history = Self.trimmed(history, keepingUserTurns: Self.keptUserTurns - 1)
        let checkpoint = history.count
        history.append(.user(request))
        let base = LLMConfigStore.resolve(for: .chat) ?? LLMConfigStore.load()
        let config = client.effectiveLLMConfig(base)

        do {
            for _ in 0..<Self.maxRounds {
                let reply = try await LLMClient.shared.chat(
                    messages: [LLMChatMessage.system(systemPrompt())] + history, tools: Self.tools, config: config)
                history.append(LLMChatMessage(role: .assistant, content: reply.text, toolCalls: reply.toolCalls))
                if reply.toolCalls.isEmpty {
                    transcript.append(Line(speaker: .dj, text: reply.text))
                    return
                }
                if !reply.text.isEmpty { transcript.append(Line(speaker: .dj, text: reply.text)) }
                for call in reply.toolCalls {
                    let outcome = await run(call)
                    if let note = outcome.note { transcript.append(Line(speaker: .action, text: note)) }
                    history.append(.tool(outcome.result, callID: call.id))
                }
            }
            history.removeSubrange(checkpoint...)
            transcript.append(Line(speaker: .error, text: CoreStrings.s(
                "core.chatDJ.tooManySteps", "Dat lukte niet in een paar stappen — probeer het korter of specifieker.")))
        } catch {
            history.removeSubrange(checkpoint...)
            let message = (error as? LLMError)?.errorDescription ?? error.localizedDescription
            transcript.append(Line(speaker: .error, text: message))
        }
    }

    // MARK: Prompt

    private func systemPrompt() -> String {
        let selected: String
        if client.localOutputSelected {
            selected = "this device (local playback)"
        } else if let z = client.selectedZone {
            selected = "\"\(z.displayName)\" (zone_id \(z.id))"
        } else {
            selected = "none"
        }
        return """
        You are the RoonSage chat DJ. You control the user's Roon music system with tools.
        Rules:
        - Only play tracks a tool returned; they carry a number like #12. Never invent tracks or numbers. \
        If nothing fits, say so.
        - To play music: first find tracks (find_by_mood for a vibe, genre, era or activity; search_library \
        for named artists, albums or titles), then call play_tracks with the numbers you chose.
        - For a mood request pick about 15-25 varied tracks unless the user asks for a number.
        - If the user names a room, call list_zones and pass its zone_id. Without a named room, leave zone_id \
        out to use the selected output. If no output is selected, ask which room.
        - Volume uses the output's own scale (often 0-100).
        - Reply in Dutch, in 1-3 short sentences, and say what you did.
        Selected output: \(selected).
        """
    }

    // MARK: Tools

    static let tools: [LLMTool] = [
        LLMTool(name: "list_zones",
                description: "List the Roon zones: zone_id, name, playback state, now playing and volume."),
        LLMTool(name: "find_by_mood",
                description: "Find library tracks matching a free-text request (mood, genre, era, activity, tempo). "
                    + "Returns numbered tracks.",
                params: [.init("request", .string, "The request in the user's words.", required: true),
                         .init("limit", .integer, "Maximum tracks to return (default 25).")]),
        LLMTool(name: "search_library",
                description: "Search library tracks by artist, album or title. Returns numbered tracks.",
                params: [.init("query", .string, "Artist, album or title text.", required: true)]),
        LLMTool(name: "play_tracks",
                description: "Play or queue tracks by their #numbers from find_by_mood or search_library.",
                params: [.init("track_numbers", .integerArray, "Track numbers in play order.", required: true),
                         .init("zone_id", .string, "Target zone; omit for the selected output."),
                         .init("mode", .string, "now replaces what plays; next plays after the current track; "
                                + "queue appends.", allowed: ["now", "next", "queue"])]),
        LLMTool(name: "control",
                description: "Transport control on a Roon zone.",
                params: [.init("action", .string, "What to do.", required: true,
                               allowed: ["play_pause", "next", "previous"]),
                         .init("zone_id", .string, "Target zone; omit for the selected zone.")]),
        LLMTool(name: "set_volume",
                description: "Set (value) or change (change, e.g. -5) the volume of every output in a zone.",
                params: [.init("zone_id", .string, "Target zone; omit for the selected zone."),
                         .init("value", .integer, "Absolute volume."),
                         .init("change", .integer, "Relative step, negative is quieter.")])
    ]

    /// Runs one tool call. `result` goes back to the model (English, terse);
    /// `note` is the Dutch line the user sees in the transcript.
    private func run(_ call: LLMToolCall) async -> (result: String, note: String?) {
        let args = call.arguments
        switch call.name {
        case "list_zones":
            return (zoneList(), nil)

        case "find_by_mood":
            let request = (args["request"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard !request.isEmpty else { return ("Error: request is empty.", nil) }
            let limit = min(max(Self.intList(args["limit"]).first ?? Self.resultLimit, 1), 50)
            let found = await findTracks(for: request, limit: limit)
            return (numbered(found), CoreStrings.f("core.chatDJ.noteFound", "“%@”: %d nummers gevonden",
                                                   request, found.count))

        case "search_library":
            let query = (args["query"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard !query.isEmpty else { return ("Error: query is empty.", nil) }
            let found = Array(await client.searchTracks(query: query).prefix(Self.resultLimit))
            return (numbered(found), CoreStrings.f("core.chatDJ.noteFound", "“%@”: %d nummers gevonden",
                                                   query, found.count))

        case "play_tracks":
            return await playTracks(args)

        case "control":
            guard let zone = zone(for: args["zone_id"] as? String) else { return (noZoneError(args), nil) }
            switch (args["action"] as? String) ?? "" {
            case "play_pause":
                await client.playPause(zoneID: zone.id)
                return ("Toggled play/pause on \(zone.displayName).",
                        CoreStrings.f("core.chatDJ.notePlayPause", "Afspelen/pauzeren op %@", zone.displayName))
            case "next":
                await client.next(zoneID: zone.id)
                return ("Skipped to the next track on \(zone.displayName).",
                        CoreStrings.f("core.chatDJ.noteNext", "Volgende nummer op %@", zone.displayName))
            case "previous":
                await client.previous(zoneID: zone.id)
                return ("Went to the previous track on \(zone.displayName).",
                        CoreStrings.f("core.chatDJ.notePrevious", "Vorige nummer op %@", zone.displayName))
            default:
                return ("Error: action must be play_pause, next or previous.", nil)
            }

        case "set_volume":
            guard let zone = zone(for: args["zone_id"] as? String) else { return (noZoneError(args), nil) }
            let value = Self.intList(args["value"]).first
            let change = Self.intList(args["change"]).first
            let outputs = zone.outputs.filter { $0.volume != nil }
            guard !outputs.isEmpty else { return ("Error: \(zone.displayName) has no adjustable volume.", nil) }
            guard value != nil || change != nil else { return ("Error: give value or change.", nil) }
            var levels: [Int] = []
            for output in outputs {
                guard let vol = output.volume else { continue }
                let target = min(max(value ?? (vol.value + (change ?? 0)), vol.min), vol.max)
                if value != nil {
                    await client.setVolume(outputID: output.id, value: target)
                } else {
                    await client.adjustVolume(outputID: output.id, delta: target - vol.value)
                }
                levels.append(target)
            }
            let level = levels.first ?? 0
            return ("Volume of \(zone.displayName) set to \(level).",
                    CoreStrings.f("core.chatDJ.noteVolume", "Volume op %@ naar %d", zone.displayName, level))

        default:
            return ("Error: unknown tool \(call.name).", nil)
        }
    }

    private func playTracks(_ args: [String: Any]) async -> (result: String, note: String?) {
        let numbers = Self.intList(args["track_numbers"])
        let tracks = numbers.compactMap { candidates[$0] }
        guard !tracks.isEmpty else {
            return ("Error: none of those numbers are known. Find tracks first and use their #numbers.", nil)
        }
        let zoneRef = (args["zone_id"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        let target = zone(for: zoneRef)
        if target == nil, !zoneRef.isEmpty || !client.localOutputSelected {
            return (noZoneError(args), nil)
        }
        let mode = args["mode"] as? String ?? "now"
        let before = client.lastActionError?.id
        if mode == "now" {
            await client.deliver(tracks, to: target?.id)
        } else {
            await client.deliverToQueue(tracks, to: target?.id, next: mode == "next")
        }
        if let err = client.lastActionError, err.id != before {
            return ("Error: \(err.message)", err.message)
        }
        let place = target?.displayName ?? CoreStrings.s("core.chatDJ.thisDevice", "Dit apparaat")
        let skipped = numbers.count - tracks.count
        let result = "Sent \(tracks.count) tracks to \(place) (mode \(mode))"
            + (skipped > 0 ? "; \(skipped) unknown numbers skipped." : ".")
        let note = mode == "now"
            ? CoreStrings.f("core.chatDJ.notePlayed", "%d nummers spelen op %@", tracks.count, place)
            : CoreStrings.f("core.chatDJ.noteQueued", "%d nummers in de wachtrij op %@", tracks.count, place)
        return (result, note)
    }

    // MARK: Helpers

    /// The Ask pipeline: request → library filters → candidate pool → sonic
    /// rerank (random pick without embeddings).
    private func findTracks(for request: String, limit: Int) async -> [TrackRecord] {
        let f = await client.analyzeForFilters(request: request)
        var opts = DatabaseManager.FilterOptions()
        opts.genres = f.genres
        opts.decades = f.decades
        opts.keywords = f.keywords
        opts.tags = f.tags
        opts.excludeLive = true
        opts.limit = 600
        var pool = await client.filterTracks(options: opts)
        if pool.count < 20, !opts.tags.isEmpty {
            opts.tags = []
            pool = await client.filterTracks(options: opts)
        }
        let disliked = Set((await client.feedbackArtistHints()).disliked.map { $0.lowercased() })
        if !disliked.isEmpty {
            let kept = pool.filter { !disliked.contains(($0.artist ?? "").lowercased()) }
            if kept.count >= 40 { pool = kept }
        }
        if let ranked = await client.sonicRerank(request, pool, limit: limit) { return ranked }
        pool.shuffle()
        return Array(pool.prefix(limit))
    }

    /// Number tracks for the model and remember them for `play_tracks`.
    private func numbered(_ tracks: [TrackRecord]) -> String {
        guard !tracks.isEmpty else { return "No tracks found." }
        var lines = ["Found \(tracks.count) tracks:"]
        for t in tracks {
            let n = nextNumber
            nextNumber += 1
            candidates[n] = t
            lines.append("#\(n) " + Self.describe(t))
        }
        return lines.joined(separator: "\n")
    }

    private func zoneList() -> String {
        var lines: [String] = []
        if client.localOutputSelected { lines.append("This device (local playback) is the selected output.") }
        for z in client.zones {
            var s = "zone_id: \(z.id) | name: \(z.displayName) | state: \(z.state.rawValue)"
            if z.id == client.selectedZone?.id { s += " | selected" }
            if let np = z.nowPlaying {
                s += " | now: \(np.title)" + (np.artist.map { " — \($0)" } ?? "")
            }
            if let vol = z.outputs.first?.volume {
                s += " | volume: \(vol.value) (\(vol.min)-\(vol.max))\(vol.isMuted ? " muted" : "")"
            }
            lines.append(s)
        }
        return lines.isEmpty ? "No Roon zones are available." : lines.joined(separator: "\n")
    }

    /// A zone by id or (case-insensitive) name. Empty means "the selected
    /// output": nil when that is this device, matching `playToActiveOutput`,
    /// where the local output wins over a remembered Roon zone.
    private func zone(for ref: String?) -> Zone? {
        let ref = ref?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !ref.isEmpty else { return client.localOutputSelected ? nil : client.selectedZone }
        if let z = client.zones.first(where: { $0.id == ref }) { return z }
        return client.zones.first { $0.displayName.caseInsensitiveCompare(ref) == .orderedSame }
            ?? client.zones.first { $0.displayName.localizedCaseInsensitiveContains(ref) }
    }

    private func noZoneError(_ args: [String: Any]) -> String {
        if let ref = args["zone_id"] as? String, !ref.isEmpty {
            return "Error: no zone matches '\(ref)'. Call list_zones for valid zone_ids."
        }
        if client.localOutputSelected {
            return "Error: the selected output is this device; transport and volume work on Roon zones only. "
                + "Pass a zone_id from list_zones."
        }
        return "Error: no zone is selected. Ask the user which room, or call list_zones."
    }

    nonisolated static func describe(_ t: TrackRecord) -> String {
        var s = t.title
        if let a = t.artist { s += " — \(a)" }
        if let al = t.album { s += " [\(al)]" }
        if let y = t.year { s += " (\(y))" }
        return s
    }

    /// Integers from a JSON value: a number, a list of numbers, or numeric
    /// strings like "#12" (models are not always strict about types).
    nonisolated static func intList(_ value: Any?) -> [Int] {
        let items: [Any]
        if let list = value as? [Any] { items = list } else if let value { items = [value] } else { return [] }
        return items.compactMap { item in
            if let n = item as? Int { return n }
            if let d = item as? Double { return Int(d) }
            if let s = item as? String { return Int(s.trimmingCharacters(in: CharacterSet(charactersIn: "# "))) }
            return nil
        }
    }

    /// Drop the oldest turns so at most `n` user turns remain. Cuts only at a
    /// user message, so an assistant tool call never loses its results.
    nonisolated static func trimmed(_ history: [LLMChatMessage], keepingUserTurns n: Int) -> [LLMChatMessage] {
        let userIndices = history.indices.filter { history[$0].role == .user }
        guard n >= 0, userIndices.count > n else { return history }
        if n == 0 { return [] }
        return Array(history[userIndices[userIndices.count - n]...])
    }
}
