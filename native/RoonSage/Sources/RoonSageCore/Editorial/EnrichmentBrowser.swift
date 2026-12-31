import AudioAnalysis
import Foundation
import GRDB

// What was fetched for each artist, album and song: the list behind the Enrichment page and everything kept for one of them.

enum EnrichmentKind: String, Sendable, CaseIterable {
    case artist, album, song

    /// In the order the page shows them.
    var sources: [String] {
        switch self {
        case .artist: ["musicbrainz", "wikipedia", "deezer", "audiodb", "lastfm"]
        case .album: ["musicbrainz", "wikipedia", "discogs", "audiodb"]
        case .song: ["genius", "wikipedia", "lyrics"]
        }
    }

    var wikiType: String { "dj_\(rawValue)" }
}

enum EnrichmentState: Int, Sendable, Comparable {
    /// Never looked up.
    case missing
    /// Looked up, but the source knew nothing.
    case empty
    case found

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    var name: String {
        switch self {
        case .missing: "missing"
        case .empty: "empty"
        case .found: "found"
        }
    }

    init?(name: String) {
        guard let hit = [Self.missing, .empty, .found].first(where: { $0.name == name }) else { return nil }
        self = hit
    }
}

struct EnrichmentItem: Sendable {
    let key: String
    var title: String
    var artist: String
    var album = ""
    var artKey: String?
    /// The key Wikipedia texts are kept under; it keeps accents, `key` does not.
    var wikiKey: String?
    /// One per source, in the order of `EnrichmentKind.sources`.
    var states: [EnrichmentState]
    var fetchedAt = ""

    /// Found anywhere, else looked up anywhere, else never looked up.
    var state: EnrichmentState { states.max() ?? .missing }

    mutating func record(_ source: Int, _ state: EnrichmentState, at: String?) {
        states[source] = max(states[source], state)
        if let at, at > fetchedAt { fetchedAt = at }
    }
}

extension DatabaseManager {
    /// The whole library plus what was fetched for music outside it, ordered by artist and title.
    func enrichmentItems(_ kind: EnrichmentKind) async -> [EnrichmentItem] {
        var items = await libraryEnrichmentItems(kind)
        let wikiSource = kind.sources.firstIndex(of: "wikipedia") ?? 0

        for row in await storedEnrichmentStates(kind) {
            var item = items[row.key] ?? EnrichmentItem(
                key: row.key, title: row.title, artist: row.artist, states: kind.sources.map { _ in .missing })
            for (source, state) in row.states { item.record(source, state, at: nil) }
            item.record(wikiSource, .missing, at: row.fetchedAt)
            items[row.key] = item
        }
        for row in await storedWikipediaStates(kind) {
            let parts = kind == .artist ? [row.key] : row.key.split(separator: "|", maxSplits: 1).map(String.init)
            guard kind == .artist || parts.count == 2 else { continue }
            let key = parts.map(TrackIdentity.normalise).joined(separator: "|")
            var item = items[key] ?? EnrichmentItem(
                key: key, title: parts[parts.count - 1].capitalized, artist: parts[0].capitalized,
                states: kind.sources.map { _ in .missing })
            if item.wikiKey == nil || row.state > item.states[wikiSource] { item.wikiKey = row.key }
            item.record(wikiSource, row.state, at: row.fetchedAt)
            items[key] = item
        }
        if kind == .song, let lyrics = kind.sources.firstIndex(of: "lyrics") {
            let themes = Dictionary(await storedLyricStates().map { ($0.key, $0) }, uniquingKeysWith: { $1 })
            for (key, item) in items {
                let cut = TrackIdentity.primaryArtist(item.artist) == item.artist
                    ? key : TrackIdentity.matchKey(artist: item.artist, album: nil, title: item.title).replacingOccurrences(of: "\u{1f}", with: "|")
                if let row = themes[cut] { items[key]?.record(lyrics, row.state, at: row.fetchedAt) }
            }
        }
        return items.values.sorted { $0.key < $1.key }
    }

    private func libraryEnrichmentItems(_ kind: EnrichmentKind) async -> [String: EnrichmentItem] {
        let states = kind.sources.map { _ in EnrichmentState.missing }
        // The most used spelling of a name comes first and wins.
        let sql = switch kind {
        case .artist: "SELECT artist, NULL AS title, NULL AS album, MAX(album_key) AS art, NULL AS mk FROM tracks GROUP BY artist ORDER BY COUNT(*) DESC"
        case .album: "SELECT artist, album AS title, album, MAX(album_key) AS art, NULL AS mk FROM tracks GROUP BY artist, album ORDER BY COUNT(*) DESC"
        case .song: "SELECT artist, title, album, album_key AS art, match_key AS mk FROM tracks GROUP BY COALESCE(match_key, id)"
        }
        return (try? await pool.read { db in
            var out: [String: EnrichmentItem] = [:]
            let rows = try Row.fetchCursor(db, sql: sql)
            while let r = try rows.next() {
                let artist = TrackIdentity.actName(r["artist"])
                guard !artist.isEmpty, artist.lowercased() != "various artists" else { continue }
                let title: String = kind == .artist ? artist : TrackIdentity.cleanTitle(r["title"]).trimmingCharacters(in: .whitespaces)
                guard !title.isEmpty else { continue }
                let key = Self.enrichmentKey(kind, artist: artist, title: title, matchKey: r["mk"])
                guard out[key] == nil else { continue }
                out[key] = EnrichmentItem(key: key, title: title, artist: artist, album: kind == .artist ? "" : r["album"] ?? "",
                                          artKey: r["art"], states: states)
            }
            return out
        }) ?? [:]
    }

    /// The key the enrichment tables use. A song's `match_key` is the same thing with another separator, and is already made,
    /// except for acts it cuts short ("AC/DC").
    static func enrichmentKey(_ kind: EnrichmentKind, artist: String, title: String, matchKey: String? = nil) -> String {
        if let matchKey, matchKey.contains("\u{1f}"), TrackIdentity.primaryArtist(artist) == artist { return matchKey.replacingOccurrences(of: "\u{1f}", with: "|") }
        let artistKey = TrackIdentity.normalise(TrackIdentity.actName(artist))
        return kind == .artist ? artistKey : "\(artistKey)|\(TrackIdentity.normalise(TrackIdentity.cleanTitle(title)))"
    }

    private struct StoredStates: Sendable {
        let key, artist, title: String
        let states: [Int: EnrichmentState]
        let fetchedAt: String
    }

    /// When a source has something, in SQL. Empty lists are stored as NULL.
    private static func foundSQL(_ kind: EnrichmentKind, _ source: String) -> (found: String, fetchedAt: String)? {
        switch (kind, source) {
        case (.artist, "musicbrainz"), (.album, "musicbrainz"):
            ("COALESCE(\(kind == .artist ? "mbid" : "mb_rg_mbid"), '') <> ''", "mb_fetched_at")
        case (.artist, "deezer"): ("COALESCE(deezer_fans, deezer_similar_json) IS NOT NULL", "deezer_fetched_at")
        case (.artist, "audiodb"):
            ("COALESCE(audiodb_style, audiodb_mood, audiodb_label, audiodb_bio_nl, audiodb_bio_en) IS NOT NULL", "audiodb_fetched_at")
        case (.artist, "lastfm"): ("COALESCE(lastfm_listeners, lastfm_bio, similar_json) IS NOT NULL", "lastfm_fetched_at")
        case (.album, "discogs"): ("discogs_release_id IS NOT NULL", "discogs_fetched_at")
        case (.album, "audiodb"):
            ("COALESCE(audiodb_style, audiodb_mood, audiodb_label, audiodb_description) IS NOT NULL", "audiodb_fetched_at")
        case (.song, "genius"): ("genius_song_id IS NOT NULL", "genius_fetched_at")
        default: nil
        }
    }

    private func storedEnrichmentStates(_ kind: EnrichmentKind) async -> [StoredStates] {
        let sources = kind.sources.enumerated().compactMap { i, name in Self.foundSQL(kind, name).map { (i, $0) } }
        let columns = sources.map { i, sql in
            "CASE WHEN \(sql.found) THEN 2 WHEN \(sql.fetchedAt) IS NOT NULL THEN 1 ELSE 0 END AS s\(i), \(sql.fetchedAt) AS t\(i)"
        }.joined(separator: ", ")
        let title = switch kind {
        case .artist: "artist_name"
        case .album: "album_title"
        case .song: "song_title"
        }
        let sql = "SELECT \(kind.rawValue)_key AS k, artist_name, \(title) AS title, \(columns) FROM \(kind.rawValue)_enrichment"
        return await readEnrichment { db in
            try Row.fetchAll(db, sql: sql).map { r in
                var states: [Int: EnrichmentState] = [:], last = ""
                for (i, _) in sources {
                    states[i] = EnrichmentState(rawValue: r["s\(i)"]) ?? .missing
                    if let at = r["t\(i)"] as String?, at > last { last = at }
                }
                return StoredStates(key: r["k"], artist: r["artist_name"], title: r["title"], states: states, fetchedAt: last)
            }
        } ?? []
    }

    private struct TextState: Sendable {
        let key: String
        let state: EnrichmentState
        let fetchedAt: String
    }

    private func storedWikipediaStates(_ kind: EnrichmentKind) async -> [TextState] {
        await readEnrichment { db in
            try Row.fetchAll(db, sql: """
                SELECT entity_key, COALESCE(body, '') <> '' AS has, fetched_at FROM editorial_cache WHERE entity_type = ?
                """, arguments: [kind.wikiType]).map {
                TextState(key: $0["entity_key"], state: $0["has"] ? .found : .empty, fetchedAt: $0["fetched_at"])
            }
        } ?? []
    }

    /// Themes are kept with the library, never in a separate enrichment database.
    private func storedLyricStates() async -> [TextState] {
        (try? await pool.read { db in
            try Row.fetchAll(db, sql: "SELECT match_key, themes_json <> '[]' AS has, analyzed_at FROM track_lyric_themes").map {
                TextState(key: ($0["match_key"] as String).replacingOccurrences(of: "\u{1f}", with: "|"),
                          state: $0["has"] ? .found : .empty, fetchedAt: $0["analyzed_at"])
            }
        }) ?? []
    }
}

// MARK: - One artist, album or song

/// One stored value. The page has a name for each `id`; the value stays as the source gave it.
struct EnrichmentField: Sendable {
    enum Value: Sendable {
        case text(String)
        case number(Int)
        case list([String])
        /// A story, with the Dutch translation when there is one.
        case story(String, dutch: String?)
    }

    let id: String
    let value: Value

    var dict: [String: Any] {
        switch value {
        case let .text(s): ["id": id, "type": "text", "value": s]
        case let .number(n): ["id": id, "type": "number", "value": n]
        case let .list(l): ["id": id, "type": "list", "value": l]
        case let .story(s, dutch): ["id": id, "type": "story", "value": s, "dutch": dutch.map { $0 as Any } ?? NSNull()]
        }
    }
}

struct EnrichmentSourceDetail: Sendable {
    let id: String
    var state = EnrichmentState.missing
    var fetchedAt: String?
    var url: String?
    var fields: [EnrichmentField] = []

    mutating func add(_ id: String, _ text: String?) {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
        fields.append(EnrichmentField(id: id, value: .text(text)))
    }
    mutating func add(_ id: String, _ number: Int?) {
        if let number { fields.append(EnrichmentField(id: id, value: .number(number))) }
    }
    mutating func add(_ id: String, _ list: [String]) {
        if !list.isEmpty { fields.append(EnrichmentField(id: id, value: .list(list))) }
    }
    mutating func settle(found: Bool, at: String?) {
        fetchedAt = at
        state = found ? .found : at == nil ? .missing : .empty
    }
}

extension DatabaseManager {
    /// Everything kept for one artist, album or song, per source.
    func enrichmentDetail(_ kind: EnrichmentKind, artist: String, title: String, wikiKey: String?, dutch: Bool) async -> [EnrichmentSourceDetail] {
        let primary = TrackIdentity.actName(artist)
        let clean = TrackIdentity.cleanTitle(title).trimmingCharacters(in: .whitespaces)
        let key = Self.enrichmentKey(kind, artist: primary, title: clean)
        let ownWikiKey = kind == .artist ? primary.lowercased() : "\(primary.lowercased())|\(clean.lowercased())"
        var out: [EnrichmentSourceDetail]
        switch kind {
        case .artist: out = await artistSources(await artistEnrichment(artistKey: key), dutch: dutch)
        case .album: out = await albumSources(await albumEnrichment(albumKey: key), dutch: dutch)
        case .song: out = await songSources(await songEnrichment(songKey: key), artist: primary, title: clean, dutch: dutch)
        }
        out.append(await wikipediaSource(kind, keys: [wikiKey, ownWikiKey].compactMap { $0 }, dutch: dutch))
        let order = kind.sources
        return out.sorted { (order.firstIndex(of: $0.id) ?? order.count) < (order.firstIndex(of: $1.id) ?? order.count) }
    }

    private func artistSources(_ e: ArtistEnrichment?, dutch: Bool) async -> [EnrichmentSourceDetail] {
        var mb = EnrichmentSourceDetail(id: "musicbrainz")
        let mbid = e?.mbid ?? ""
        mb.settle(found: !mbid.isEmpty, at: e?.mbFetchedAt)
        if !mbid.isEmpty { mb.url = "https://musicbrainz.org/artist/\(mbid)" }
        mb.add("type", e?.artistType)
        mb.add("country", e?.country.map { EnrichedFactBundle.translatePlace($0, dutch: dutch) })
        mb.add("area", e?.area.map { EnrichedFactBundle.translatePlace($0, dutch: dutch) })
        mb.add("begin_year", e?.beginYear)
        mb.add("end_year", e?.endYear)
        mb.add("disambiguation", e?.disambiguation)
        mb.add("studio_albums", e?.studioAlbumCount)
        mb.add("members", e?.members ?? [])

        var deezer = EnrichmentSourceDetail(id: "deezer")
        deezer.settle(found: e?.deezerFans != nil || e?.deezerSimilar.isEmpty == false, at: e?.deezerFetchedAt)
        deezer.add("fans", e?.deezerFans)
        deezer.add("similar", e?.deezerSimilar ?? [])

        var audiodb = EnrichmentSourceDetail(id: "audiodb")
        audiodb.add("style", e?.audiodbStyle)
        audiodb.add("mood", e?.audiodbMood)
        audiodb.add("label", e?.audiodbLabel)
        if let bio = e?.audiodbBioNL, !bio.isEmpty {
            audiodb.fields.append(EnrichmentField(id: "bio_nl", value: .story(bio, dutch: nil)))
        }
        await addStory("bio_en", e?.audiodbBioEN, to: &audiodb)
        audiodb.settle(found: !audiodb.fields.isEmpty, at: e?.audiodbFetchedAt)

        var lastfm = EnrichmentSourceDetail(id: "lastfm")
        lastfm.add("listeners", e?.lastfmListeners)
        await addStory("bio", e?.lastfmBio, to: &lastfm)
        lastfm.add("similar", e?.similar ?? [])
        lastfm.settle(found: !lastfm.fields.isEmpty, at: e?.lastfmFetchedAt)
        return [mb, deezer, audiodb, lastfm]
    }

    private func albumSources(_ e: AlbumEnrichment?, dutch: Bool) async -> [EnrichmentSourceDetail] {
        var mb = EnrichmentSourceDetail(id: "musicbrainz")
        let mbid = e?.mbReleaseGroupMBID ?? ""
        mb.settle(found: !mbid.isEmpty, at: e?.mbFetchedAt)
        if !mbid.isEmpty { mb.url = "https://musicbrainz.org/release-group/\(mbid)" }
        mb.add("first_release", e?.firstReleaseDate)
        mb.add("studio_number", e?.studioAlbumNumber)
        mb.add("studio_albums", e?.studioAlbumTotal)

        var discogs = EnrichmentSourceDetail(id: "discogs")
        discogs.settle(found: e?.discogsReleaseID != nil, at: e?.discogsFetchedAt)
        if let id = e?.discogsReleaseID { discogs.url = "https://www.discogs.com/release/\(id)" }
        discogs.add("label", e?.discogsLabel)
        discogs.add("country", e?.discogsCountry.map { EnrichedFactBundle.translatePlace($0, dutch: dutch) })
        discogs.add("styles", e?.discogsStyles ?? [])
        discogs.add("credits", e?.discogsCredits ?? [])
        await addStory("notes", e?.discogsNotes, cleaned: DiscogsClient.cleanNotes(e?.discogsNotes), to: &discogs)

        var audiodb = EnrichmentSourceDetail(id: "audiodb")
        audiodb.add("style", e?.audiodbStyle)
        audiodb.add("mood", e?.audiodbMood)
        audiodb.add("label", e?.audiodbLabel)
        await addStory("description", e?.audiodbDescription, to: &audiodb)
        audiodb.settle(found: !audiodb.fields.isEmpty, at: e?.audiodbFetchedAt)
        return [mb, discogs, audiodb]
    }

    private func songSources(_ e: SongEnrichment?, artist: String, title: String, dutch: Bool) async -> [EnrichmentSourceDetail] {
        var genius = EnrichmentSourceDetail(id: "genius")
        genius.settle(found: e?.geniusSongID != nil, at: e?.geniusFetchedAt)
        if let id = e?.geniusSongID { genius.url = "https://genius.com/songs/\(id)" }
        await addStory("description", e?.geniusDescription, cleaned: GeniusClient.sanitizeDescription(e?.geniusDescription), to: &genius)
        genius.add("release_date", e?.geniusReleaseDate)
        genius.add("recorded_at", e?.geniusRecordingLocation)
        genius.add("writers", e?.geniusWriters ?? [])
        genius.add("producers", e?.geniusProducers ?? [])
        genius.add("relations", e?.geniusRelations ?? [])

        let matchKey = TrackIdentity.matchKey(artist: artist, album: nil, title: title)
        var lyrics = EnrichmentSourceDetail(id: "lyrics")
        let theme = await trackLyricTheme(matchKey: matchKey)
        lyrics.settle(found: theme?.themes.isEmpty == false, at: theme?.analyzedAt)
        lyrics.add("themes", theme?.themes ?? [])
        lyrics.add("mood", theme?.mood)
        lyrics.add("summary", dutch ? theme?.summaryNL ?? theme?.summaryEN : theme?.summaryEN ?? theme?.summaryNL)

        // Not sources with a switch of their own, but fetched for this song all the same.
        let tags = (try? await pool.read { db in
            (mb: try String.fetchAll(db, sql: "SELECT genre FROM track_mb_genres WHERE match_key = ? ORDER BY genre", arguments: [matchKey]),
             deezer: try String.fetchAll(db, sql: "SELECT genre FROM track_deezer_genres WHERE match_key = ? ORDER BY genre", arguments: [matchKey]),
             year: try Int.fetchOne(db, sql: "SELECT year FROM track_original_year WHERE match_key = ?", arguments: [matchKey]))
        }) ?? (mb: [], deezer: [], year: nil)
        var genres = EnrichmentSourceDetail(id: "genres")
        genres.add("genres_musicbrainz", tags.mb)
        genres.add("genres_deezer", tags.deezer)
        genres.add("original_year", tags.year)
        genres.settle(found: !genres.fields.isEmpty, at: nil)
        return [genius, lyrics] + (genres.fields.isEmpty ? [] : [genres])
    }

    private func wikipediaSource(_ kind: EnrichmentKind, keys: [String], dutch: Bool) async -> EnrichmentSourceDetail {
        var wiki = EnrichmentSourceDetail(id: "wikipedia")
        for key in keys where wiki.state != .found {
            let rows: [(lang: String, body: String, at: String)] = await readEnrichment { db in
                try Row.fetchAll(db, sql: """
                    SELECT kind, COALESCE(body, '') AS body, fetched_at FROM editorial_cache WHERE entity_type = ? AND entity_key = ?
                    """, arguments: [kind.wikiType, key]).map { (lang: $0["kind"], body: $0["body"], at: $0["fetched_at"]) }
            } ?? []
            let own = dutch ? "nl" : "en"
            let texts = rows.filter { !$0.body.isEmpty }
            guard let hit = texts.first(where: { $0.lang == own }) ?? texts.first ?? rows.first else { continue }
            wiki.settle(found: !hit.body.isEmpty, at: hit.at)
            await addStory("summary", hit.body, to: &wiki)
        }
        return wiki
    }

    /// `cleaned` is the form the rest of the app shows and translates; without one the text stays as it came.
    private func addStory(_ id: String, _ raw: String?, cleaned: String? = nil, to source: inout EnrichmentSourceDetail) async {
        guard let text = (cleaned ?? raw)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
        var translation: String?
        if case let .fresh(hit) = await cachedEnrichmentEditorial(
            entityType: "dj_tr_nl", entityKey: EditorialTranslator.cacheKey(for: text), kind: "nl", maxAgeDays: 0) {
            translation = hit?.body
        }
        source.fields.append(EnrichmentField(id: id, value: .story(text, dutch: translation)))
    }
}
