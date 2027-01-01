#if canImport(Accelerate)
import Accelerate
#endif
import AudioAnalysis
import Foundation

// MARK: - Errors

/// Why a mix could not be made. Always shown to the listener: a mix that quietly falls back to
/// arbitrary tracks looks like a bad curator instead of a broken connection.
public enum MixError: LocalizedError, Equatable {
    case aiNotConfigured
    case aiFailed(String)
    case noUsablePicks(received: Int, matched: Int)
    case emptyPool
    /// The library has no tracks at all yet (Roon not connected, or the first sync is still running).
    case emptyLibrary
    case noDiscoveryCorner
    case plexUnavailable(String)
    case nothingPlayableInPlex
    case noPlaylistDestination

    public var errorDescription: String? {
        let dutch = ServerText.dutch
        switch self {
        case .aiNotConfigured:
            return dutch
                ? "Er is geen AI ingesteld. Kies een aanbieder en vul de sleutel in bij Instellingen."
                : "No AI provider configured. Choose a provider and enter your API key in Settings."
        case .aiFailed(let why):
            return dutch
                ? "De AI kon geen mix maken. \(why)"
                : "The AI could not build a mix. \(why)"
        case .noUsablePicks(let received, let matched):
            if dutch {
                return received == 0
                    ? "De AI koos geen nummers. Probeer het nog eens of omschrijf je mix anders."
                    : "Van de \(received) nummers die de AI noemde, staan er maar \(matched) in je bibliotheek. Probeer het nog eens."
            }
            return received == 0
                ? "The AI did not pick any tracks. Try again or rephrase your prompt."
                : "Only \(matched) of the \(received) tracks picked by the AI matched your library. Try again."
        case .emptyPool:
            return dutch
                ? "Geen nummers gevonden die aan je keuzes voldoen. Maak je keuzes wat ruimer."
                : "No tracks matched your filters. Try broadening your request."
        case .emptyLibrary:
            return dutch
                ? "Je bibliotheek is nog leeg. Verbind eerst Roon (of Plex) en wacht even tot je muziek binnen is."
                : "Your library is still empty. Connect Roon (or Plex) first and give it a moment to bring in your music."
        case .noDiscoveryCorner:
            return dutch
                ? "Er is nu geen onderbelichte klankhoek met genoeg nummers. Analyseer meer nummers of probeer het later."
                : "No underplayed sonic corner with enough tracks yet. Analyze more tracks or try again later."
        case .plexUnavailable(let why):
            return dutch
                ? "De playlist in Plex is niet bijgewerkt. \(why)"
                : "Could not update the Plex playlist. \(why)"
        case .nothingPlayableInPlex:
            return dutch
                ? "Geen van de gekozen nummers staat in Plex."
                : "None of the selected tracks are in Plex."
        case .noPlaylistDestination:
            return dutch
                ? "Geen bestemming ingesteld. Kies een Roon-playlistmap bij Instellingen of koppel Plex."
                : "No playlist destination configured. Set a Roon playlist folder in Settings or connect Plex."
        }
    }
}

// MARK: - Track ids on the wire

/// Library rows are keyed `plex::123`; Plex itself, MediaSage's old API and MacStatus say `123`.
public enum TrackKey {
    public static let plexPrefix = "plex::"

    public static func isPlex(_ id: String) -> Bool { id.hasPrefix(plexPrefix) }

    /// The library id for either form. Anything that isn't a bare Plex number is left alone.
    public static func internalID(_ key: String) -> String {
        !key.isEmpty && key.allSatisfy(\.isNumber) ? plexPrefix + key : key
    }

    /// The Plex rating key, or nil when the row doesn't come from Plex.
    public static func plexRatingKey(_ id: String) -> String? {
        let raw = isPlex(id) ? String(id.dropFirst(plexPrefix.count)) : id
        return !raw.isEmpty && raw.allSatisfy(\.isNumber) ? raw : nil
    }
}

/// Explicit user choice between Roon-only (local folder + M3U8 playlists) and Plex + Roon.
public enum LibraryMode: String, Sendable, CaseIterable {
    case roonOnly = "roon"
    case plexAndRoon = "plex_roon"

    public static let defaultsKey = "library_mode"

    /// Non-nil only when the user explicitly saved a choice in UserDefaults.
    public static var explicit: LibraryMode? {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(LibraryMode.init(rawValue:))
    }

    /// Respects an explicit choice; otherwise existing Plex setups stay `plex_roon`
    /// and fresh installs default to `roon`.
    public static var current: LibraryMode {
        get {
            if let explicit { return explicit }
            let hasPlex = UserDefaults.standard.bool(forKey: "plex_sync_enabled")
                || !(UserDefaults.standard.string(forKey: "plex_base_url") ?? "")
                    .trimmingCharacters(in: .whitespaces).isEmpty
            return hasPlex ? .plexAndRoon : .roonOnly
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
        }
    }

    public var usesPlex: Bool { self == .plexAndRoon }
}

// MARK: - Understanding the request

/// What a request means in terms the library can be searched with.
public struct MixBrief: Sendable, Equatable {
    /// English descriptions of the sound; the CLAP text encoder was trained on English captions.
    public var sound: [String] = []
    public var moods: [String] = []
    public var artists: [String] = []
    public var genres: [String] = []
    /// What the lyrics should be about, in the words of the lyrics task.
    public var themes: [String] = []

    public var isEmpty: Bool { sound.isEmpty && moods.isEmpty && artists.isEmpty && genres.isEmpty && themes.isEmpty }

    static func systemPrompt(moods: [String], genres: [String], themes: [String] = []) -> String {
        let themeRule = themes.isEmpty ? "" : """

            - themes: under the key "themes", up to 4 subjects the lyrics should be about, only when the request or the moment \
            suggests them, exactly as written in: \(themes.joined(separator: ", "))
            """
        return """
        You translate a playlist request into search terms for a music library. Return strict JSON:
        {"sound": [...], "moods": [...], "artists": [...], "genres": [...]}
        - sound: 3 short English descriptions of how the tracks should sound (instruments, tempo, vocals, feel), \
        as if captioning a recording. No artist names.
        - moods: 4 to 8 tags that describe it best, exactly as written in: \(moods.joined(separator: ", "))
        - artists: up to 60 artists whose work fits, well-known and lesser-known.
        - genres: only when the request clearly points at them, exactly as written in: \(genres.joined(separator: ", "))\(themeRule)
        Never pick tags that contradict the request.
        """
    }

    static func parse(_ text: String, moods: [String], genres: [String], themes: [String] = []) -> MixBrief {
        guard let obj = MixSelection.jsonObject(in: text) else { return MixBrief() }
        func strings(_ key: String) -> [String] {
            ((obj[key] as? [Any]) ?? []).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        func known(_ values: [String], in vocabulary: [String]) -> [String] {
            let names = Dictionary(vocabulary.map { ($0.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
            var seen: Set<String> = []
            return values.compactMap { names[$0.lowercased()] }.filter { seen.insert($0).inserted }
        }
        return MixBrief(
            sound: Array(strings("sound").prefix(4)),
            moods: Array(known(strings("moods"), in: moods).prefix(8)),
            artists: Array(strings("artists").prefix(100)),
            genres: Array(known(strings("genres"), in: genres).prefix(12)),
            themes: Array(known(strings("themes"), in: themes).prefix(4))
        )
    }
}

// MARK: - Sound preselection

public enum SoundAffinity {

    /// Tracks below this place in the ranking get nothing: past the top 15% "sounds like it" means little.
    static let cutoff = 0.85
    public static let weight = 3.0

    /// Bonus (0...`weight`) per track for how close it sounds to the described music. Only the order
    /// counts: text and audio vectors live far apart, so the absolute similarity says nothing.
    /// Multiple descriptions use multi-anchor scoring (`0.7 * maxSim + 0.3 * meanSim`) so distinct
    /// facets of a request are each rewarded instead of only tracks sitting at the midpoint.
    public static func bonuses(queries: [[Float]], matrix: EmbeddingMatrix, allowed: Set<String>) -> [String: Double] {
        let usable = queries.filter { $0.count == matrix.dim }
        guard !usable.isEmpty, !matrix.keys.isEmpty else { return [:] }
        let unitQueries: [[Float]] = usable.compactMap { q in
            let n = norm(q)
            guard n > 1e-9 else { return nil }
            return q.map { $0 / n }
        }
        guard !unitQueries.isEmpty else { return [:] }
        if unitQueries.count == 1 {
            return rank(query: unitQueries[0], matrix: matrix, allowed: allowed)
        }
        let dim = matrix.dim
        var allDots: [[Float]] = []
        allDots.reserveCapacity(unitQueries.count)
        for q in unitQueries {
            var dots = [Float](repeating: 0, count: matrix.count)
            vDSP_mmul(matrix.rawFlat, 1, q, 1, &dots, 1, vDSP_Length(matrix.count), 1, vDSP_Length(dim))
            allDots.append(dots)
        }
        var scored: [(id: String, sim: Float)] = []
        scored.reserveCapacity(allowed.count)
        let invCount = 1.0 / Float(unitQueries.count)
        matrix.rawFlat.withUnsafeBufferPointer { flat in
            guard let base = flat.baseAddress else { return }
            for row in 0..<matrix.count where allowed.contains(matrix.keys[row]) {
                var squares: Float = 0
                vDSP_svesq(base + row * dim, 1, &squares, vDSP_Length(dim))
                let invNorm = 1.0 / max(squares.squareRoot(), 1e-9)
                var maxSim = -Float.greatestFiniteMagnitude
                var sumSim: Float = 0
                for dots in allDots {
                    let sim = dots[row] * invNorm
                    if sim > maxSim { maxSim = sim }
                    sumSim += sim
                }
                scored.append((matrix.keys[row], 0.7 * maxSim + 0.3 * (sumSim * invCount)))
            }
        }
        return scoreRanks(scored)
    }

    /// The same, measured from the middle of a set of tracks.
    public static func bonuses(near ids: [String], matrix: EmbeddingMatrix, allowed: Set<String>) -> [String: Double] {
        let index = matrix.indexByKey()
        var centre = [Float](repeating: 0, count: matrix.dim)
        var found = 0
        for id in ids {
            guard let row = index[id] else { continue }
            let v = matrix.vector(at: row)
            let n = max(norm(v), 1e-9)
            for i in 0..<matrix.dim { centre[i] += v[i] / n }
            found += 1
        }
        return found == 0 ? [:] : rank(query: centre, matrix: matrix, allowed: allowed)
    }

    private static func rank(query: [Float], matrix: EmbeddingMatrix, allowed: Set<String>) -> [String: Double] {
        let dim = matrix.dim
        var dots = [Float](repeating: 0, count: matrix.count)
        vDSP_mmul(matrix.rawFlat, 1, query, 1, &dots, 1, vDSP_Length(matrix.count), 1, vDSP_Length(dim))
        var scored: [(id: String, sim: Float)] = []
        scored.reserveCapacity(allowed.count)
        matrix.rawFlat.withUnsafeBufferPointer { flat in
            guard let base = flat.baseAddress else { return }
            for row in 0..<matrix.count where allowed.contains(matrix.keys[row]) {
                var squares: Float = 0
                vDSP_svesq(base + row * dim, 1, &squares, vDSP_Length(dim))
                scored.append((matrix.keys[row], dots[row] / max(squares.squareRoot(), 1e-9)))
            }
        }
        return scoreRanks(scored)
    }

    private static func scoreRanks(_ rawScored: [(id: String, sim: Float)]) -> [String: Double] {
        guard rawScored.count > 1 else { return [:] }
        let scored = rawScored.sorted { $0.sim < $1.sim }
        var out: [String: Double] = [:]
        for (place, item) in scored.enumerated() {
            let rank = Double(place) / Double(scored.count - 1)
            if rank >= cutoff { out[item.id] = weight * (0.25 + 0.75 * (rank - cutoff) / (1 - cutoff)) }
        }
        return out
    }

    private static func norm(_ v: [Float]) -> Float {
        var squares: Float = 0
        vDSP_svesq(v, 1, &squares, vDSP_Length(v.count))
        return squares.squareRoot()
    }
}

// MARK: - From the AI's answer to a playlist

public enum MixSelection {

    public struct Pick: Sendable, Equatable {
        public var number: Int?
        public var artist: String?
        public var title: String?
        public var reason: String?

        public init(number: Int? = nil, artist: String? = nil, title: String? = nil, reason: String? = nil) {
            self.number = number; self.artist = artist; self.title = title; self.reason = reason
        }
    }

    public struct Outcome: Sendable {
        public var tracks: [UnifiedTrackMeta] = []
        public var reasons: [String: String] = [:]
        public var unmatched = 0
        /// Distinct candidates the AI pointed at, whether or not there was room for them.
        public var matched = 0
        /// Third and later tracks by one artist: only used when nothing else is left.
        var leftOver: [LeftOver] = []
    }

    struct LeftOver: Sendable { var track: UnifiedTrackMeta; var reason: String? }

    /// At most this many tracks by an artist the request doesn't name.
    static let sameArtistMax = 2

    /// Up to this many tracks by an artist the request names ("in de stijl van Dire Straits").
    public static let namedArtistMax = 4

    static func jsonObject(in raw: String) -> [String: Any]? {
        guard let start = raw.firstIndex(of: "{"), let end = raw.lastIndex(of: "}"), start < end else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(raw[start...end].utf8)) as? [String: Any]
    }

    public static func parsePicks(_ raw: String) -> [Pick] {
        guard let obj = jsonObject(in: raw), let list = obj["picks"] as? [[String: Any]] else { return [] }
        return list.map { d in
            let n = d["n"] ?? d["index"]
            return Pick(
                number: (n as? Int) ?? (n as? String).flatMap { Int($0) },
                artist: d["artist"] as? String, title: d["title"] as? String, reason: d["reason"] as? String
            )
        }
    }

    /// The candidate a pick means. Models sometimes slip a line in a long list, so a number only
    /// counts when the artist beside it agrees; otherwise artist and title decide.
    static func resolve(_ pick: Pick, in candidates: [UnifiedTrackMeta]) -> UnifiedTrackMeta? {
        let artist = pick.artist.map { TrackIdentity.normalisedPrimaryArtist($0) }
        if let n = pick.number, candidates.indices.contains(n - 1) {
            let track = candidates[n - 1]
            if artist == nil || artist == TrackIdentity.normalisedPrimaryArtist(track.artist) { return track }
        }
        guard let artist, let title = pick.title else { return nil }
        var best: (track: UnifiedTrackMeta, score: Double)?
        for t in candidates where TrackIdentity.normalisedPrimaryArtist(t.artist) == artist {
            let s = FuzzyMatch.score(title, t.title)
            if s >= 0.6, s > (best?.score ?? 0) { best = (t, s) }
        }
        return best?.track
    }

    /// Turns the AI's picks (best first, more than needed) into the playlist.
    ///
    /// The AI's order and the listener's taste count together. A group (heard / known artist / new
    /// artist) that is full waits until the others had their turn.
    public static func choose(
        picks: [Pick], candidates: [UnifiedTrackMeta], count: Int,
        keep: [UnifiedTrackMeta] = [], tasteRanks: [String: Double] = [:],
        groups: [String: String] = [:], quota: [String: Int]? = nil,
        namedArtists: Set<String> = [], onePerArtist: Bool = true
    ) -> Outcome {
        var out = Outcome()
        var usedIDs: Set<String> = []
        var usedSongs: Set<String> = []
        var perArtist: [String: Int] = [:]

        func add(_ t: UnifiedTrackMeta) {
            usedIDs.insert(t.id)
            usedSongs.insert(VarietyEngine.songKey(artist: t.artist, title: t.title))
            for a in TrackIdentity.creditedArtists(t.artist) { perArtist[a, default: 0] += 1 }
            out.tracks.append(t)
        }
        func isDuplicate(_ t: UnifiedTrackMeta) -> Bool {
            usedIDs.contains(t.id) || usedSongs.contains(VarietyEngine.songKey(artist: t.artist, title: t.title))
        }
        func hasRoom(_ t: UnifiedTrackMeta) -> Bool {
            guard onePerArtist else { return true }
            return TrackIdentity.creditedArtists(t.artist).allSatisfy { a in
                (perArtist[a] ?? 0) < (namedArtists.contains(a) ? namedArtistMax : 1)
            }
        }

        for t in keep.prefix(count) { add(t) }

        var found: [(value: Double, track: UnifiedTrackMeta, reason: String?)] = []
        var seen: Set<String> = []
        for (i, pick) in picks.enumerated() {
            guard let t = resolve(pick, in: candidates) else { out.unmatched += 1; continue }
            guard seen.insert(t.id).inserted else { continue }
            let place = 1 - Double(i) / Double(max(1, picks.count))
            found.append((place + 0.5 * min(tasteRanks[t.id] ?? 0.5, 0.8) / 0.8, t, pick.reason))
        }
        out.matched = found.count
        found.sort { $0.value > $1.value }

        var first = found
        if var room = quota {
            var later: [(value: Double, track: UnifiedTrackMeta, reason: String?)] = []
            first = []
            for item in found {
                if let g = groups[item.track.id], let left = room[g] {
                    if left <= 0 { later.append(item); continue }
                    room[g] = left - 1
                }
                first.append(item)
            }
            first += later
        }

        var spares: [(value: Double, track: UnifiedTrackMeta, reason: String?)] = []
        for item in first {
            if out.tracks.count >= count { break }
            if isDuplicate(item.track) { continue }
            guard hasRoom(item.track) else { spares.append(item); continue }
            add(item.track)
            if let r = item.reason, !r.isEmpty { out.reasons[item.track.id] = r }
        }
        // A second track by the same artist the AI did choose beats one it never looked at.
        for item in spares where !isDuplicate(item.track) {
            guard out.tracks.count < count,
                  TrackIdentity.creditedArtists(item.track.artist).allSatisfy({ perArtist[$0, default: 0] < sameArtistMax }) else {
                out.leftOver.append(.init(track: item.track, reason: item.reason))
                continue
            }
            add(item.track)
            if let r = item.reason, !r.isEmpty { out.reasons[item.track.id] = r }
        }
        return out
    }

    /// Keeps `perArtist` tracks of each artist, best first, so that a few well-filled artists don't crowd the others
    /// out of the list the AI sees. Where that keeps fewer than `needed`, the best of the others fill it up.
    static func spread(_ ranked: [UnifiedTrackMeta], perArtist: Int, needed: Int, except named: Set<String>) -> [UnifiedTrackMeta] {
        var count: [String: Int] = [:]
        var kept: [UnifiedTrackMeta] = [], others: [UnifiedTrackMeta] = []
        for t in ranked {
            let artist = TrackIdentity.normalisedPrimaryArtist(t.artist)
            count[artist, default: 0] += 1
            if named.contains(artist) || count[artist]! <= perArtist { kept.append(t) } else { others.append(t) }
        }
        return kept + others.prefix(max(0, needed - kept.count))
    }

    /// Makes sure that `share` of the candidates is by artists the listener doesn't know: their taste score is
    /// lower by nature, so without this the AI hardly gets to see them.
    static func withNew(_ candidates: [UnifiedTrackMeta], ranked: [UnifiedTrackMeta], share: Double, isNew: (UnifiedTrackMeta) -> Bool) -> [UnifiedTrackMeta] {
        let have = Set(candidates.map(\.id))
        var missing = Int(Double(candidates.count) * share) - candidates.lazy.filter(isNew).count
        guard missing > 0 else { return candidates }
        var extra: [UnifiedTrackMeta] = []
        for t in ranked where missing > 0 && !have.contains(t.id) && isNew(t) { extra.append(t); missing -= 1 }
        // They take the places of the lowest ranked tracks by known artists.
        var drop = extra.count
        var kept: [UnifiedTrackMeta] = []
        for t in candidates.reversed() {
            if drop > 0, !isNew(t) { drop -= 1 } else { kept.append(t) }
        }
        return kept.reversed() + extra
    }

    /// Fills the last few places with the candidates that sound most like what was chosen.
    public static func fill(
        _ outcome: inout Outcome, from candidates: [UnifiedTrackMeta], count: Int,
        scores: [String: Double], reason: String
    ) -> Int {
        guard outcome.tracks.count < count else { return 0 }
        var ids = Set(outcome.tracks.map(\.id))
        var songs = Set(outcome.tracks.map { VarietyEngine.songKey(artist: $0.artist, title: $0.title) })
        var artists = Set(outcome.tracks.flatMap { TrackIdentity.creditedArtists($0.artist) })
        var added = 0
        for t in candidates.sorted(by: { (scores[$0.id] ?? 0) > (scores[$1.id] ?? 0) }) {
            if outcome.tracks.count >= count { break }
            let credited = TrackIdentity.creditedArtists(t.artist)
            guard !ids.contains(t.id),
                  artists.isDisjoint(with: credited),
                  !songs.contains(VarietyEngine.songKey(artist: t.artist, title: t.title)) else { continue }
            ids.insert(t.id)
            artists.formUnion(credited)
            songs.insert(VarietyEngine.songKey(artist: t.artist, title: t.title))
            outcome.tracks.append(t)
            outcome.reasons[t.id] = reason
            added += 1
        }
        for item in outcome.leftOver where outcome.tracks.count < count {
            guard ids.insert(item.track.id).inserted,
                  songs.insert(VarietyEngine.songKey(artist: item.track.artist, title: item.track.title)).inserted else { continue }
            outcome.tracks.append(item.track)
            if let r = item.reason, !r.isEmpty { outcome.reasons[item.track.id] = r }
        }
        return added
    }

    /// The rows a playlist can hold. With a Plex library that is Plex's own rows: the same recording also
    /// exists as an analyser or Roon row, and those have no rating key to put in a Plex playlist.
    public static func playable(_ rows: [UnifiedTrackMeta]) -> [UnifiedTrackMeta] {
        if LibraryMode.explicit == .roonOnly {
            let nonPlex = rows.filter { !TrackKey.isPlex($0.id) }
            return nonPlex.isEmpty ? rows : nonPlex
        }
        let plex = rows.filter { TrackKey.isPlex($0.id) }
        return plex.isEmpty ? rows : plex
    }

    /// Whether a request is about demos, takes and rarities itself.
    static func asksForOuttakes(_ prompt: String) -> Bool {
        prompt.range(of: #"\b(demo|out-?take|alternat|sess(ie|ion)|rarit|zeldza|onuitgebracht|unreleased|karaoke|backing)"#,
                     options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Whether a request asks for remixes, club versions or dancefloor edits.
    static func asksForRemixes(_ prompt: String) -> Bool {
        prompt.range(of: #"\b(re-?mix|club|dj|dance|dans|disco|house|techno|elektron|electronic|rave|feest|party|extended|dub)\b"#,
                     options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Default tightened candidate count sent to the AI (~6x fewer tokens, 2–4x faster mixes).
    public static let defaultSmartCandidates = 320

    /// How many candidate lines fit the model's context, with room left for the answer.
    static func candidateLimit(config: LLMConfig) -> Int {
        let context = config.provider == .ollama
            ? 8_192
            : ModelCatalog.entries.first { $0.model == config.effectiveModel }?.context ?? 128_000
        return max(60, (context - min(12_000, context * 2 / 5)) / 45)
    }

    /// Uses a tighter 320-track diverse shortlist by default; honors explicit caller overrides (`!= 2000`).
    public static func smartCandidateLimit(config: LLMConfig, requested: Int?) -> Int {
        let cap = candidateLimit(config: config)
        if let req = requested, req != SmartMixGenerator.maxCandidates {
            return min(cap, max(100, min(SmartMixGenerator.maxCandidates, req)))
        }
        return min(cap, defaultSmartCandidates)
    }
}
