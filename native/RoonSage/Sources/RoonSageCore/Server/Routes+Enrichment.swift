import AudioAnalysis
import Foundation

/// The Enrichment page: what was fetched for each artist, album and song, and fetching it for one of them.
extension UnifiedAPIRouter {

    func handleEnrichmentRoutes(method: String, path: String, query: [String: String], body: Data) async -> (String, Data, String)? {
        if method == "GET", path == "/api/enrichment/items" {
            guard let kind = EnrichmentKind(rawValue: query["kind"] ?? "artist") else {
                return Self.errorResponse("400 Bad Request", "kind must be artist, album or song")
            }
            return Self.jsonResponse(Self.enrichmentPage(await enrichmentItems(kind), kind: kind, query: query))
        }
        if method == "GET", path == "/api/enrichment/item" {
            guard let wanted = EnrichmentTarget(query) else { return Self.errorResponse("400 Bad Request", EnrichmentTarget.needed) }
            return Self.jsonResponse(await enrichmentItem(wanted, dutch: Self.resolveDutch(query)))
        }
        if method == "POST", path == "/api/enrichment/item" {
            let fields = Self.parseJSONBody(body).compactMapValues { $0 as? String }
            guard let wanted = EnrichmentTarget(fields) else { return Self.errorResponse("400 Bad Request", EnrichmentTarget.needed) }
            let config = EnrichmentConfig.load()
            guard config.mode != .off else {
                return Self.errorResponse("409 Conflict", ServerText.say("Verrijking staat uit. Zet het aan bij Instellingen.",
                                                                         "Enrichment is off. Turn it on in Settings."))
            }
            let dutch = Self.resolveDutch(fields)
            await fetchEnrichment(wanted, config: config, dutch: dutch)
            await cache.forget("enrichment-items.\(wanted.kind.rawValue)")
            return Self.jsonResponse(await enrichmentItem(wanted, dutch: dutch))
        }
        return nil
    }

    private struct EnrichmentTarget {
        static let needed = "kind, artist and (for an album or song) title required"
        let kind: EnrichmentKind
        let artist, title: String
        let wikiKey: String?

        init?(_ fields: [String: String]) {
            let trimmed = fields.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard let kind = EnrichmentKind(rawValue: trimmed["kind"] ?? ""), let artist = trimmed["artist"], !artist.isEmpty else { return nil }
            let title = kind == .artist ? artist : trimmed["title"] ?? ""
            guard !title.isEmpty else { return nil }
            (self.kind, self.artist, self.title, self.wikiKey) = (kind, artist, title, trimmed["wiki_key"].flatMap { $0.isEmpty ? nil : $0 })
        }

        /// Compilations are never looked up: their title says nothing about the artist.
        var skipped: Bool { kind == .album && OriginalYears.isCollection(title) }
    }

    /// Going through the whole library takes about a second, so it is kept between two looks at the page.
    private func enrichmentItems(_ kind: EnrichmentKind) async -> [EnrichmentItem] {
        let db = database
        return await cache.value("enrichment-items.\(kind.rawValue)", seconds: 120, stale: 900) { await db.enrichmentItems(kind) }
    }

    static func enrichmentPage(_ all: [EnrichmentItem], kind: EnrichmentKind, query: [String: String]) -> [String: Any] {
        let limit = min(max(query["limit"].flatMap(Int.init) ?? 60, 1), 200)
        let offset = max(query["offset"].flatMap(Int.init) ?? 0, 0)
        let typed = (query["q"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let words = TrackIdentity.normalise(typed).split(separator: " ")
        let searched = typed.isEmpty ? all : words.isEmpty ? [] : all.filter { item in words.allSatisfy { item.key.contains($0) } }

        let source = kind.sources.firstIndex(of: query["source"] ?? "")
        let stateOf = { (item: EnrichmentItem) in source.map { item.states[$0] } ?? item.state }
        var counts = [0, 0, 0], perSource = [Int](repeating: 0, count: kind.sources.count)
        for item in searched {
            counts[stateOf(item).rawValue] += 1
            for (i, state) in item.states.enumerated() where state == .found { perSource[i] += 1 }
        }

        var hits = searched
        if let wanted = EnrichmentState(name: query["state"] ?? "") { hits = hits.filter { stateOf($0) == wanted } }
        if query["sort"] != "name" {
            // Never looked up has no date, and keeps its order behind the rest.
            hits = hits.filter { !$0.fetchedAt.isEmpty }.sorted { ($1.fetchedAt, $0.key) < ($0.fetchedAt, $1.key) }
                + hits.filter { $0.fetchedAt.isEmpty }
        }
        if !words.isEmpty {
            // What starts with the search comes before what only has it somewhere.
            let start = words.joined(separator: " ")
            let first = { (item: EnrichmentItem) in (item.key.split(separator: "|").last ?? "").hasPrefix(start) }
            hits = hits.filter(first) + hits.filter { !first($0) }
        }
        return [
            "kind": kind.rawValue,
            "sources": zip(kind.sources, perSource).map { ["id": $0, "found": $1] as [String: Any] },
            "counts": ["all": searched.count, "found": counts[2], "empty": counts[1], "missing": counts[0]],
            "total": hits.count,
            "items": hits.dropFirst(offset).prefix(limit).map { item in
                [
                    "title": item.title, "artist": item.artist, "album": item.album,
                    "art_key": orNull(item.artKey), "wiki_key": orNull(item.wikiKey),
                    "state": item.state.name, "fetched_at": orNull(item.fetchedAt.isEmpty ? nil : item.fetchedAt),
                    "sources": Dictionary(uniqueKeysWithValues: zip(kind.sources, item.states.map(\.name))),
                ] as [String: Any]
            },
        ]
    }

    private func enrichmentItem(_ wanted: EnrichmentTarget, dutch: Bool) async -> [String: Any] {
        let config = EnrichmentConfig.load()
        let details = await database.enrichmentDetail(
            wanted.kind, artist: wanted.artist, title: wanted.title, wikiKey: wanted.wikiKey, dutch: dutch)
        let sources = details.map { d in
            [
                "id": d.id, "state": d.state.name, "fetched_at": Self.orNull(d.fetchedAt), "url": Self.orNull(d.url),
                "blocked": Self.orNull(wanted.skipped ? "collection" : Self.enrichmentBlock(d.id, config)),
                "fields": d.fields.map(\.dict),
            ] as [String: Any]
        }
        // Themes come from the lyrics task, not from here.
        let canFetch = !wanted.skipped && details.contains {
            $0.state == .missing && $0.id != "lyrics" && Self.enrichmentBlock($0.id, config) == nil
        }
        return [
            "kind": wanted.kind.rawValue, "artist": TrackIdentity.primaryArtist(wanted.artist), "title": wanted.title,
            "can_fetch": canFetch, "sources": sources,
        ]
    }

    /// Why a source is not asked: switched off, or without the key it needs.
    static func enrichmentBlock(_ source: String, _ config: EnrichmentConfig) -> String? {
        let (enabled, hasKey) = switch source {
        case "musicbrainz": (config.musicBrainzEnabled, true)
        case "wikipedia": (config.wikipediaEnabled, true)
        case "deezer": (config.deezerEnabled, true)
        case "audiodb": (config.audioDBEnabled, true)
        case "lastfm": (config.lastfmEnabled, EnrichmentConfig.hasLastfmApiKey)
        case "discogs": (config.discogsEnabled, EnrichmentConfig.hasDiscogsToken)
        case "genius": (config.geniusEnabled, EnrichmentConfig.hasGeniusToken)
        default: (true, true)
        }
        if source == "lyrics" || source == "genres" { return nil }
        if config.mode == .off || !enabled { return "off" }
        return hasKey ? nil : "key"
    }

    /// Asks only the sources that were not asked before (or whose answer is too old).
    private func fetchEnrichment(_ wanted: EnrichmentTarget, config: EnrichmentConfig, dutch: Bool) async {
        guard !wanted.skipped else { return }
        let album = wanted.kind == .album ? wanted.title : "", song = wanted.kind == .song ? wanted.title : ""
        let track = UnifiedTrackMeta(id: "", title: song, artist: wanted.artist, album: album)
        _ = await LibraryEnricher.enrichWithSources(track: track, dutch: dutch, database: database, config: config, interactive: false)
        guard config.wikipediaEnabled else { return }
        if wanted.kind == .song {
            _ = await DJHost.warmSongWikipedia(artist: wanted.artist, title: song, dutch: dutch, database: database, maxAgeDays: config.ttlDays)
        } else {
            _ = await DJHost.warmWikipedia(artist: wanted.artist, album: album, dutch: dutch, database: database, maxAgeDays: config.ttlDays)
        }
    }
}
