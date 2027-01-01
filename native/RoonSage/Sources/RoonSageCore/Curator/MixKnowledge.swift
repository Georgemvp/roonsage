import AudioAnalysis
import Foundation
import GRDB

/// What the enrichment knows that helps choosing songs: when an album came out, what a song is about, who sounds alike.
/// It only ever adds: most songs have no themes or facts, so nothing here may keep a song out of an ordinary mix.
struct MixKnowledge: Sendable {
    struct Album: Sendable {
        /// "1975-01-20"; often only a year.
        var released: String?
        var studioNumber: Int?
        /// Lowercased Discogs styles.
        var styles: Set<String> = []
    }
    struct Song: Sendable {
        var recordedAt: String?
        var relations: [String] = []
    }

    /// By normalised name.
    var countries: [String: String] = [:]
    var similar: [String: [String]] = [:]
    /// By `artist|album` and `artist|title`, as the enrichment stores them.
    var albums: [String: Album] = [:]
    var songs: [String: Song] = [:]
    /// By `match_key`, without the themes nearly every song has.
    var themes: [String: Set<String>] = [:]

    /// Themes enough artists sing about to choose from, most used first.
    var themeNames: [String] {
        var artists: [String: Set<Substring>] = [:]
        for (key, names) in themes {
            for name in names { artists[name, default: []].insert(key.prefix { $0 != "\u{1f}" }) }
        }
        return artists.filter { $0.value.count >= 15 }.sorted { ($1.value.count, $0.key) < ($0.value.count, $1.key) }.prefix(60).map(\.key)
    }

    /// "Longing" is in three of every four lyrics. A theme that common says nothing about a song.
    static func telling(_ raw: [String: Set<String>]) -> [String: Set<String>] {
        var counts: [String: Int] = [:]
        for names in raw.values { for name in names { counts[name, default: 0] += 1 } }
        let common = raw.count < 40 ? [] : Set(counts.filter { $0.value * 100 > raw.count * 30 }.keys)
        return raw.mapValues { $0.subtracting(common) }.filter { !$0.value.isEmpty }
    }

    static func artistKey(_ artist: String) -> String { TrackIdentity.normalise(TrackIdentity.actName(artist)) }

    /// The stored album behind each track. The library has a few thousand albums and many more tracks, so each name is
    /// worked out once.
    func albums(of tracks: [UnifiedTrackMeta]) -> [String: Album] {
        guard !albums.isEmpty else { return [:] }
        var known: [String: Album?] = [:], out: [String: Album] = [:]
        for t in tracks where !t.album.isEmpty {
            let name = "\(t.artist)\u{1f}\(t.album)"
            if known[name] == nil {
                known[name] = .some(OriginalYears.isCollection(t.album) ? nil
                    : albums[DatabaseManager.enrichmentKey(.album, artist: t.artist, title: t.album)])
            }
            if let album = known[name] ?? nil { out[t.id] = album }
        }
        return out
    }

    /// One checked line about a song for the liner note, nil when nothing is known.
    func fact(_ t: UnifiedTrackMeta, album: Album?) -> String? {
        var bits: [String] = []
        if let album, let day = album.released.flatMap(DutchSeasons.DayDate.init(iso:)) {
            let which = album.studioNumber.map { $0 == 1 ? ", their first studio album" : ", their studio album number \($0)" } ?? ""
            bits.append("album '\(TrackIdentity.cleanTitle(t.album))' came out on \(day.spoken)\(which)")
        }
        if let song = songs[DatabaseManager.enrichmentKey(.song, artist: t.artist, title: t.title)] {
            if let place = song.recordedAt { bits.append("recorded at \(place)") }
            if let link = song.relations.first(where: { $0.hasPrefix("Samples:") || $0.hasPrefix("Interpolates:") }) {
                bits.append(String(link.prefix(120)))
            }
        }
        return bits.isEmpty ? nil : bits.joined(separator: "; ")
    }

    /// Drops the sentences that name a year nobody gave.
    static func withoutInventedYears(_ text: String, given: String) -> String {
        let year = #/\b(?:1[89]|20)\d\d\b/#
        let known = Set(given.matches(of: year).map { String($0.output) })
        guard text.matches(of: year).contains(where: { !known.contains(String($0.output)) }) else { return text }
        // Foundation cannot walk through sentences on Linux.
        let sentence = #/.+?(?:[.!?]+['"”’)]*(?:\s+|$)|$)/#.dotMatchesNewlines()
        let kept = text.matches(of: sentence).map { String($0.output) }.filter {
            $0.matches(of: year).allSatisfy { known.contains(String($0.output)) }
        }
        return kept.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension DutchSeasons.DayDate {
    /// Only a full date: "1975" or "1975-01" has no day to celebrate.
    init?(iso: String) {
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        guard iso.count == 10, parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        self.init(year: parts[0], month: parts[1], day: parts[2])
    }

    /// "20 January 1975"
    var spoken: String {
        let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
        return "\(day) \(months[month - 1]) \(year)"
    }
}

private actor MixKnowledgeCache {
    static let shared = MixKnowledgeCache()
    private var entries: [String: (expiresAt: Date, value: MixKnowledge)] = [:]

    func get(key: String, now: Date = Date()) -> MixKnowledge? {
        guard let e = entries[key], e.expiresAt > now else { return nil }
        return e.value
    }

    func set(key: String, value: MixKnowledge, ttl: TimeInterval = 120) {
        if entries.count > 16 { entries.removeAll() }
        entries[key] = (Date().addingTimeInterval(ttl), value)
    }
}

extension DatabaseManager {
    /// Only from the sources that are switched on. Cached per database instance for 120s so back-to-back mixes skip rebuilding the graph.
    func mixKnowledge(config: EnrichmentConfig = .load()) async -> MixKnowledge {
        let cacheKey = "\(pool.path)|\(config.cacheTag)"
        if let cached = await MixKnowledgeCache.shared.get(key: cacheKey) {
            return cached
        }
        var know = MixKnowledge()
        func list(_ json: String?) -> [String] {
            json.flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? []
        }
        let themes = (try? await pool.read { db in
            try Row.fetchAll(db, sql: "SELECT match_key, themes_json FROM track_lyric_themes WHERE themes_json <> '[]'")
                .map { (key: $0["match_key"] as String, json: $0["themes_json"] as String?) }
        }) ?? []
        know.themes = MixKnowledge.telling(Dictionary(themes.map { row in
            (row.key, Set(list(row.json).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { $0.count > 1 }))
        }, uniquingKeysWith: { a, _ in a }))
        guard config.mode != .off else {
            await MixKnowledgeCache.shared.set(key: cacheKey, value: know)
            return know
        }

        let artists = await readEnrichment { db in
            try Row.fetchAll(db, sql: "SELECT artist_key, country, deezer_similar_json FROM artist_enrichment")
                .map { (key: $0["artist_key"] as String, country: $0["country"] as String?, similar: $0["deezer_similar_json"] as String?) }
        } ?? []
        for a in artists {
            if config.musicBrainzEnabled { know.countries[a.key] = a.country }
            if config.deezerEnabled { know.similar[a.key] = list(a.similar).map(MixKnowledge.artistKey) }
        }
        let albums = await readEnrichment { db in
            try Row.fetchAll(db, sql: "SELECT album_key, first_release_date, studio_album_number, discogs_styles_json FROM album_enrichment")
                .map { (key: $0["album_key"] as String, date: $0["first_release_date"] as String?,
                        number: $0["studio_album_number"] as Int?, styles: $0["discogs_styles_json"] as String?) }
        } ?? []
        for a in albums {
            var album = MixKnowledge.Album()
            if config.musicBrainzEnabled { (album.released, album.studioNumber) = (a.date, a.number) }
            if config.discogsEnabled { album.styles = Set(list(a.styles).map { $0.lowercased() }) }
            know.albums[a.key] = album
        }
        if config.geniusEnabled {
            let songs = await readEnrichment { db in
                try Row.fetchAll(db, sql: """
                    SELECT song_key, genius_recording_location, genius_relations_json FROM song_enrichment
                    WHERE COALESCE(genius_recording_location, genius_relations_json) IS NOT NULL
                    """).map { (key: $0["song_key"] as String, place: $0["genius_recording_location"] as String?, links: $0["genius_relations_json"] as String?) }
            } ?? []
            for s in songs { know.songs[s.key] = .init(recordedAt: s.place, relations: list(s.links)) }
        }
        await MixKnowledgeCache.shared.set(key: cacheKey, value: know)
        return know
    }
}

// MARK: - Smart-AI Mixes

/// The daily playlist "Smart-AI Mixes". Finds something in the library that belongs to today: albums that came out in this week, the music of a country that
/// celebrates, or songs about what fits the day and the weather.
enum DayMix {
    static let defaultTitle = "Smart-AI Mixes"

    struct Hook: Sendable {
        /// Shown to the listener.
        let label: String
        /// Told to the AI, in English.
        let about: String
        let tracks: [UnifiedTrackMeta]
        /// What makes a track fit, by id: "out 20 January 1975".
        var notes: [String: String] = [:]
    }

    /// National days, by "MM-DD".
    private static let countryDays: [String: (code: String, nl: String, en: String)] = [
        "03-17": ("IE", "Ierland", "Ireland"), "05-17": ("NO", "Noorwegen", "Norway"), "06-02": ("IT", "Italië", "Italy"),
        "06-06": ("SE", "Zweden", "Sweden"), "07-01": ("CA", "Canada", "Canada"),
        "07-04": ("US", "de Verenigde Staten", "the United States"), "07-14": ("FR", "Frankrijk", "France"),
        "07-21": ("BE", "België", "Belgium"), "10-03": ("DE", "Duitsland", "Germany"),
    ]

    /// Themes that go with a day of the calendar, by the first words of its name in `DutchSeasons`.
    private static let momentThemes: [(moment: String, themes: [String])] = [
        ("New Year's Eve", ["herinnering", "feest", "tijd"]), ("the start of a new year", ["hoop", "nieuw begin", "toekomst"]),
        ("Valentine's", ["liefde", "passie"]), ("carnival", ["feest", "dans"]), ("Easter", ["licht", "hoop"]),
        ("Liberation Day", ["vrijheid", "vrede"]), ("the summer holidays", ["vrijheid", "avontuur", "reis"]),
        ("Halloween", ["duisternis", "mysterie", "angst"]), ("Christmas", ["thuis", "warmte", "licht"]),
    ]

    /// The themes come in Dutch from the lyrics task.
    private static let english = [
        "herinnering": "memories", "feest": "celebration", "tijd": "time", "hoop": "hope", "nieuw begin": "new beginnings",
        "toekomst": "the future", "liefde": "love", "passie": "passion", "dans": "dancing", "licht": "light", "vrijheid": "freedom",
        "vrede": "peace", "avontuur": "adventure", "reis": "travel", "duisternis": "darkness", "mysterie": "mystery", "angst": "fear",
        "thuis": "home", "warmte": "warmth", "troost": "comfort", "nachtleven": "nightlife", "rust": "rest", "stilte": "silence",
        "kracht": "strength", "moed": "courage", "energie": "energy", "vriendschap": "friendship", "verbinding": "connection",
        "droom": "dreams", "ontsnapping": "escape",
    ]

    /// What the day is good for, most fitting first. Long periods like the summer take turns with the day of the week.
    static func themeSets(day: DutchSeasons.DayDate, rainy: Bool) -> [[String]] {
        var today: [[String]] = [], general: [[String]] = []
        for moment in DutchSeasons.currentMoments(for: day) {
            guard let hit = momentThemes.first(where: { moment.name.hasPrefix($0.moment) }) else { continue }
            if let its = moment.day, abs(day.daysUntil(its)) <= 1 { today.append(hit.themes) } else { general.append(hit.themes) }
        }
        if rainy { general.append(["troost", "thuis", "warmte"]) }
        switch Dayparts.mondayZeroWeekday(day.asDate, timeZone: TimeZone(secondsFromGMT: 0) ?? .current) {
        case 0: general.append(["kracht", "moed", "energie"])
        case 4, 5: general.append(["nachtleven", "dans", "feest"])
        case 6: general.append(["rust", "thuis", "herinnering", "stilte"])
        default: general += [["vriendschap", "verbinding"], ["droom", "ontsnapping"], ["vrijheid", "avontuur"]]
        }
        let turn = dayNumber(day) / 2 % general.count
        return today + general[turn...] + general[..<turn]
    }

    private static func dayNumber(_ day: DutchSeasons.DayDate) -> Int {
        DutchSeasons.DayDate(year: 2001, month: 1, day: 1).daysUntil(day)
    }

    /// `recent` has the labels of the last days: a theme among them waits until nothing else is left.
    /// nil when nothing about today gives enough songs by enough artists; then it becomes an ordinary mix.
    static func hook(
        day: DutchSeasons.DayDate, pool: [UnifiedTrackMeta], know: MixKnowledge, albums: [String: MixKnowledge.Album],
        rainy: Bool, count: Int, dutch: Bool, recent: Set<String> = []
    ) -> Hook? {
        func enough(_ tracks: [UnifiedTrackMeta]) -> Bool {
            tracks.count >= count * 2 && Set(tracks.map { TrackIdentity.normalisedPrimaryArtist($0.artist) }).count >= count
        }
        let kings = DutchSeasons.currentMoments(for: day).contains { $0.name.hasPrefix("King's Day") && $0.day == day }
        if let land = kings ? ("NL", "Nederland", "the Netherlands") : countryDays[String(format: "%02d-%02d", day.month, day.day)] {
            var isFrom: [String: Bool] = [:]
            let tracks = pool.filter { t in
                if let hit = isFrom[t.artist] { return hit }
                let hit = know.countries[MixKnowledge.artistKey(t.artist)] == land.0
                isFrom[t.artist] = hit
                return hit
            }
            if enough(tracks) {
                return Hook(label: dutch ? "Uit \(land.1)" : "From \(land.2)",
                            about: "it is the national day of \(land.2), and every artist comes from there", tracks: tracks)
            }
        }
        let byDate = { anniversary(day: day, pool: pool, albums: albums, dutch: dutch, enough: enough) }
        let byTheme = { theme(day: day, pool: pool, know: know, rainy: rainy, dutch: dutch, recent: recent, enough: enough) }
        // They take turns, so two days in a row never feel the same.
        return dayNumber(day).isMultiple(of: 2) ? byDate() ?? byTheme() : byTheme() ?? byDate()
    }

    private static func anniversary(
        day: DutchSeasons.DayDate, pool: [UnifiedTrackMeta], albums: [String: MixKnowledge.Album], dutch: Bool,
        enough: ([UnifiedTrackMeta]) -> Bool
    ) -> Hook? {
        var found: [(track: UnifiedTrackMeta, out: DutchSeasons.DayDate)] = []
        for t in pool {
            guard let out = albums[t.id]?.released.flatMap(DutchSeasons.DayDate.init(iso:)), out.year < day.year,
                  // Often stands for "some time that year".
                  (out.month, out.day) != (1, 1), daysApart(out, day) <= 3 else { continue }
            found.append((t, out))
        }
        guard enough(found.map(\.track)) else { return nil }
        let notes = found.map { t, out in
            (t.id, "album out \(out.spoken), \(day.year - out.year) years ago\((out.month, out.day) == (day.month, day.day) ? " today" : "")")
        }
        return Hook(label: dutch ? "Uitgekomen in deze week" : "Released this week",
                    about: "every track is from an album that came out in this week of the year. Favour albums that came out on this very "
                        + "day or that have a round anniversary",
                    tracks: found.map(\.track), notes: Dictionary(notes, uniquingKeysWith: { a, _ in a }))
    }

    /// Days between two dates in the calendar, whatever the year.
    static func daysApart(_ a: DutchSeasons.DayDate, _ b: DutchSeasons.DayDate) -> Int {
        (-1...1).map { abs(b.daysUntil(DutchSeasons.DayDate(year: b.year + $0, month: a.month, day: a.day))) }.min() ?? 366
    }

    private static func theme(
        day: DutchSeasons.DayDate, pool: [UnifiedTrackMeta], know: MixKnowledge, rainy: Bool, dutch: Bool, recent: Set<String>,
        enough: ([UnifiedTrackMeta]) -> Bool
    ) -> Hook? {
        func label(_ names: [String]) -> String {
            (dutch ? "Over " : "About ") + names.prefix(2).map { dutch ? $0 : english[$0] ?? $0 }.joined(separator: dutch ? " en " : " and ")
        }
        let sets = themeSets(day: day, rainy: rainy)
        for names in sets.filter({ !recent.contains(label($0)) }) + sets.filter({ recent.contains(label($0)) }) {
            let wanted = Set(names)
            let tracks = pool.filter { t in t.matchKey.flatMap { know.themes[$0] }.map { !$0.isDisjoint(with: wanted) } ?? false }
            guard enough(tracks) else { continue }
            return Hook(label: label(names),
                        about: "every track is about " + names.map { english[$0] ?? $0 }.joined(separator: " or ") + ", which suits the day",
                        tracks: tracks)
        }
        return nil
    }
}
