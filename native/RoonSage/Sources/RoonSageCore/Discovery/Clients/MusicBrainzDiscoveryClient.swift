import AudioAnalysis
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
// MARK: - MusicBrainz client for the discovery pipeline
//
// A focused, RoonSageCore-local MusicBrainz client for the Resolve stage and the
// release-radar / gap-fill / artist-relationship producers. It is SEPARATE from
// `AnalyzerCore/MusicBrainzClient` (which is genre-taxonomy only and lives in a
// module RoonSageCore can't import) — but shares its rate limit through
// `ProviderGate`: in the analyzer app both run in one process, and MusicBrainz
// counts requests per IP address. Runs only
// on the always-on server build. Results are cached in-actor so a daily batch's
// repeated artist lookups don't re-hit the service.
public actor MusicBrainzDiscoveryClient {
    public static let shared = MusicBrainzDiscoveryClient()

    private let base = "https://musicbrainz.org/ws/2"
    private let userAgent: String

    // Per-run caches (artist MBID by normalized name; studio RGs by artist MBID;
    // Cover Art Archive front image by release-group MBID).
    private var artistCache: [String: MBArtistMatch?] = [:]
    private var studioCache: [String: [MBReleaseGroup]] = [:]
    private var coverCache: [String: URL?] = [:]

    public init(userAgent: String = "RoonSage/2.0 ( https://github.com/georgemvp/roonsage )") {
        self.userAgent = userAgent
    }

    /// Drop the per-run caches (called at the start of each pipeline run so a fresh
    /// run can pick up MB changes, while a single run stays cheap).
    public func resetCache() { artistCache = [:]; studioCache = [:]; coverCache = [:]; patientUntil = nil }

    // MARK: - Models

    public struct MBArtistMatch: Sendable {
        public var name: String
        public var mbid: String
        public var disambiguation: String?
        /// Folksonomy tags from the search hit, lowercased and ordered by vote count
        /// (most-agreed first). A mix of genres ("rock", "blues rock") and noise
        /// ("british", "1980s", "seen live") — the pipeline filters these against the
        /// MB genre taxonomy so only real genres reach scoring/display.
        public var tags: [String] = []
    }

    public struct MBReleaseGroup: Sendable, Codable {
        public var mbid: String
        public var title: String
        public var primaryType: String?
        public var firstReleaseDate: String?   // "YYYY[-MM[-DD]]"
        public var year: Int? {
            guard let d = firstReleaseDate, let y = Int(d.prefix(4)) else { return nil }
            return y
        }
    }

    public struct MBRelatedArtist: Sendable {
        public var name: String
        public var mbid: String
        public var relation: String            // e.g. "member of band", "collaboration"
        /// Read from the artist you asked for: for "member of band", true when that artist is the member.
        public var forward: Bool
    }

    public struct MBArtistProfile: Sendable, Equatable {
        public var mbid: String
        public var name: String
        public var type: String?               // "Group", "Person", etc.
        public var country: String?
        public var area: String?
        public var beginYear: Int?
        public var endYear: Int?
        public var disambiguation: String?
        public var members: [String] = []
    }

    /// True when MusicBrainz is currently in a ProviderGate cooldown window.
    public func isPaused() async -> Bool {
        ((await ProviderGate.shared.status(for: "musicbrainz").disabledUntil) ?? .distantPast) > Date()
    }

    /// Detailed artist metadata (origin, lifespan, type, band members) cached persistently.
    /// When `allowWait` is false, returns nil immediately if MusicBrainz is in a cooldown window.
    public func artistProfile(name: String, allowWait: Bool = true) async -> MBArtistProfile? {
        if !allowWait, await isPaused() { return nil }
        guard let match = await resolveArtist(name: name) else { return nil }
        if !allowWait, await isPaused() { return nil }
        guard let url = url("/artist/\(match.mbid)", query: ["inc": "artist-rels"]),
              let json = await cachedJSON(url, key: "mb.profile.\(match.mbid)", ttl: TTL.artist) else {
            return nil
        }
        let type = json["type"] as? String
        let country = (json["country"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let beginArea = (json["begin-area"] as? [String: Any])?["name"] as? String
        let areaName = (json["area"] as? [String: Any])?["name"] as? String
        let area = (beginArea?.isEmpty == false ? beginArea : areaName)
        let lifeSpan = json["life-span"] as? [String: Any]
        let beginYear = (lifeSpan?["begin"] as? String).flatMap { Int($0.prefix(4)) }
        let endYear = (lifeSpan?["end"] as? String).flatMap { Int($0.prefix(4)) }
        let disambiguation = (json["disambiguation"] as? String).flatMap { $0.isEmpty ? nil : $0 }

        var members: [String] = []
        var seen = Set<String>()
        if let rels = json["relations"] as? [[String: Any]] {
            let wantDirection = (type == "Person") ? "forward" : "backward"
            for rel in rels {
                guard (rel["type"] as? String) == "member of band",
                      (rel["direction"] as? String) == wantDirection,
                      let artist = rel["artist"] as? [String: Any],
                      let memberName = artist["name"] as? String,
                      !memberName.isEmpty,
                      seen.insert(memberName.lowercased()).inserted else { continue }
                members.append(memberName)
                if members.count >= 6 { break }
            }
        }

        return MBArtistProfile(
            mbid: match.mbid,
            name: (json["name"] as? String) ?? match.name,
            type: type,
            country: country,
            area: area,
            beginYear: beginYear,
            endYear: endYear,
            disambiguation: disambiguation,
            members: members
        )
    }

    // MARK: - Artist resolution (validation + dedup + hallucination kill)

    /// Resolve a free-text artist name to its canonical MB name + MBID. Accepts the
    /// top hit only when its normalized name matches the query or its MB score is
    /// high — so a garbage/hallucinated name resolves to nil and is dropped by the
    /// resolver. Cached by normalized name.
    public func resolveArtist(name: String) async -> MBArtistMatch? {
        let key = TrackIdentity.normalise(name)
        guard !key.isEmpty else { return nil }
        if let cached = artistCache[key] { return cached }

        guard let url = url("/artist", query: ["query": "artist:\(lucene(name))", "limit": "5"]),
              let json = await cachedJSON(url, key: "mb.artist.\(key)", ttl: TTL.artist) else {
            return nil     // no answer: not remembered, see `hasAnswer`
        }
        let match: MBArtistMatch?
        if let artists = json["artists"] as? [[String: Any]], !artists.isEmpty {
            let wantNorm = key
            var best: MBArtistMatch?
            for a in artists {
                guard let id = a["id"] as? String, let nm = a["name"] as? String else { continue }
                let score = a["score"] as? Int ?? 0
                let exact = TrackIdentity.normalise(nm) == wantNorm
                if exact {
                    best = MBArtistMatch(name: nm, mbid: id, disambiguation: a["disambiguation"] as? String,
                                         tags: Self.parseTags(a))
                    break
                }
                if best == nil, score >= 90 {
                    best = MBArtistMatch(name: nm, mbid: id, disambiguation: a["disambiguation"] as? String,
                                         tags: Self.parseTags(a))
                }
            }
            match = best
        } else {
            match = nil
        }
        artistCache[key] = match
        return match
    }

    /// Whether MusicBrainz said anything about this name. "Doesn't exist" drops a candidate, "too busy" must not.
    public func hasAnswer(name: String) -> Bool { artistCache[TrackIdentity.normalise(name)] != nil }

    /// Extract an artist search hit's `tags` array into lowercased names ordered by
    /// vote count (highest first), dropping unvoted/zero-count noise. Best-effort:
    /// an artist with no tags simply yields `[]`.
    private static func parseTags(_ artist: [String: Any]) -> [String] {
        guard let raw = artist["tags"] as? [[String: Any]] else { return [] }
        return raw
            // `votes`, not `count`: MusicBrainz reports how many people applied
            // the tag, which is a score — naming it `count` read as a collection
            // size to every reader, the linter included.
            .compactMap { t -> (name: String, votes: Int)? in
                guard let name = (t["name"] as? String)?.lowercased().trimmingCharacters(in: .whitespaces),
                      !name.isEmpty else { return nil }
                return (name, t["count"] as? Int ?? 0)
            }
            .filter { $0.votes > 0 }
            .sorted { $0.votes != $1.votes ? $0.votes > $1.votes : $0.name < $1.name }
            .map(\.name)
    }

    // MARK: - Studio release-groups (gap-fill + release-radar)

    /// An artist's studio albums, newest first: primary-type Album with NO secondary
    /// types (excludes compilations, live, soundtrack, remix, DJ-mix). Cached by MBID.
    public func studioAlbums(artistMbid: String) async -> [MBReleaseGroup] {
        guard !artistMbid.isEmpty else { return [] }
        if let cached = studioCache[artistMbid] { return cached }
        let cacheKey = "mb.studio.\(artistMbid)"
        if let data = await DiscoveryHTTPCache.shared.data(forKey: cacheKey, ttl: TTL.studio),
           let decoded = try? JSONDecoder().decode([MBReleaseGroup].self, from: data) {
            studioCache[artistMbid] = decoded
            return decoded
        }

        var out: [MBReleaseGroup] = []
        var offset = 0
        let pageSize = 100
        while true {
            guard let url = url("/release-group", query: [
                "artist": artistMbid, "type": "album",
                "limit": "\(pageSize)", "offset": "\(offset)",
            ]), let json = await getJSON(url),
               let arr = json["release-groups"] as? [[String: Any]] else { break }
            for rg in arr {
                guard let id = rg["id"] as? String, let title = rg["title"] as? String else { continue }
                let secondary = (rg["secondary-types"] as? [String]) ?? []
                guard secondary.isEmpty else { continue }   // studio only
                out.append(MBReleaseGroup(
                    mbid: id, title: title,
                    primaryType: rg["primary-type"] as? String,
                    firstReleaseDate: rg["first-release-date"] as? String))
            }
            let total = json["release-group-count"] as? Int ?? 0
            offset += arr.count
            if arr.isEmpty || arr.count < pageSize || (total > 0 && offset >= total) { break }
        }
        out.sort { ($0.firstReleaseDate ?? "") > ($1.firstReleaseDate ?? "") }
        studioCache[artistMbid] = out
        // Bank a NON-EMPTY discography only. The pagination loop `break`s on a failed
        // page fetch, so an empty result is as likely a transient MB error as a
        // genuinely album-less artist — persisting that would suppress the artist
        // from gap-fill/release-radar for the whole TTL. Same rule the Cover Art
        // Archive path above already follows (positives only).
        if !out.isEmpty, let data = try? JSONEncoder().encode(out) {
            await DiscoveryHTTPCache.shared.store(data, forKey: cacheKey)
        }
        return out
    }

    /// The year an album first came out, over all its editions.
    public func firstReleaseYear(artist: String, album: String) async -> OriginalYears.Answer {
        let title = AlbumEdition.baseTitle(album, artist: artist)
        guard let url = url("/release-group", query: ["query": "releasegroup:\(lucene(title)) AND artist:\(lucene(artist))", "limit": "10"]),
              let json = await getJSON(url), let groups = json["release-groups"] as? [[String: Any]] else { return .noAnswer }
        return OriginalYears.year(in: groups, artist: artist, album: album).map { .found($0) } ?? .notFound
    }

    /// Strips edition qualifiers and trailing regional brackets like `[US]`, `[UK]`, `[Europe]`, or `(JP)`.
    public nonisolated static func stripRegionalEdition(_ album: String, artist: String) -> String {
        var s = AlbumEdition.baseTitle(album, artist: artist).trimmingCharacters(in: .whitespacesAndNewlines)
        let regionPattern = #"\s*[(\[]\s*(?:us|usa|uk|eu|eur|europe|jp|jpn|japan|international|worldwide|de|fr|nl|au|ca|ww|explicit|clean)\s*[)\]]\s*$"#
        while let r = s.range(of: regionPattern, options: [.regularExpression, .caseInsensitive]) {
            let trimmed = String(s[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { break }
            s = trimmed
        }
        return s
    }

    /// Canonical normalized album key stripping edition and regional qualifiers.
    public nonisolated static func normalizedAlbumKey(_ album: String, artist: String) -> String {
        TrackIdentity.normalise(stripRegionalEdition(album, artist: artist))
    }

    /// Fallback release-group lookup for albums missed by the studio-only discography list
    /// (live albums, soundtracks, EPs, and edition variants).
    public func lookupReleaseGroup(artist: String, album: String) async -> MBReleaseGroup? {
        let cleanedTitle = Self.stripRegionalEdition(album, artist: artist)
        let cleanedArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetNorm = TrackIdentity.normalise(cleanedTitle)
        let artistNorm = TrackIdentity.normalise(cleanedArtist)
        let primaryNorm = TrackIdentity.normalise(TrackIdentity.primaryArtist(cleanedArtist))
        guard !cleanedTitle.isEmpty, !cleanedArtist.isEmpty, !targetNorm.isEmpty, !artistNorm.isEmpty else { return nil }
        guard let url = url("/release-group", query: [
            "query": "releasegroup:\(lucene(cleanedTitle)) AND artist:\(lucene(cleanedArtist))",
            "limit": "10",
        ]), let json = await getJSON(url),
              let groups = json["release-groups"] as? [[String: Any]] else { return nil }

        struct Candidate {
            let group: MBReleaseGroup
            let score: Int
            let isCompilation: Bool
            let dateKey: String
        }
        var best: Candidate?
        for rg in groups {
            guard let id = rg["id"] as? String, !id.isEmpty,
                  let rgTitle = rg["title"] as? String, !rgTitle.isEmpty else { continue }

            let credits = (rg["artist-credit"] as? [[String: Any]]) ?? []
            let artistMatches = credits.isEmpty || credits.contains { entry in
                let rawName = (entry["name"] as? String)
                    ?? ((entry["artist"] as? [String: Any])?["name"] as? String)
                    ?? ""
                let n = TrackIdentity.normalise(rawName)
                guard !n.isEmpty else { return false }
                return n == artistNorm || n == primaryNorm
                    || n.contains(primaryNorm) || primaryNorm.contains(n)
            }
            guard artistMatches else { continue }

            let rgNorm = Self.normalizedAlbumKey(rgTitle, artist: cleanedArtist)
            guard !rgNorm.isEmpty else { continue }
            let matchScore: Int
            if rgNorm == targetNorm {
                matchScore = 3
            } else if targetNorm.count >= 4, rgNorm.hasPrefix(targetNorm) || targetNorm.hasPrefix(rgNorm) {
                matchScore = 2
            } else if targetNorm.count >= 5, rgNorm.contains(targetNorm) || targetNorm.contains(rgNorm) {
                matchScore = 1
            } else {
                continue
            }

            let secondary = (rg["secondary-types"] as? [String]) ?? []
            let isComp = secondary.contains { $0.caseInsensitiveCompare("Compilation") == .orderedSame }
            let firstDate = (rg["first-release-date"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let candidate = Candidate(
                group: MBReleaseGroup(
                    mbid: id,
                    title: rgTitle,
                    primaryType: rg["primary-type"] as? String,
                    firstReleaseDate: firstDate
                ),
                score: matchScore,
                isCompilation: isComp,
                dateKey: firstDate ?? "9999"
            )
            if let current = best {
                let better: Bool
                if candidate.score != current.score {
                    better = candidate.score > current.score
                } else if candidate.isCompilation != current.isCompilation {
                    better = !candidate.isCompilation
                } else {
                    better = candidate.dateKey < current.dateKey
                }
                if better { best = candidate }
            } else {
                best = candidate
            }
        }
        return best?.group
    }

    // MARK: - Cover art (Cover Art Archive)

    /// The front cover for a release-group from the Cover Art Archive — the REAL
    /// album art, used to give gap-fill / release-radar albums a correct hero even
    /// when they don't resolve on Qobuz (avoids the misleading same-artist stand-in
    /// cover the pipeline would otherwise fall back to). Returns a 500px thumbnail
    /// URL when art exists, else nil (no art on file). Cached by MBID.
    ///
    /// CAA is a SEPARATE host from the MB webservice and is not subject to the MB
    /// 1req/1.1s rule, so this bypasses `awaitSlot` — but reuses the descriptive
    /// User-Agent CAA also asks for.
    public func coverArt(releaseGroupMbid: String) async -> URL? {
        guard !releaseGroupMbid.isEmpty else { return nil }
        if let cached = coverCache[releaseGroupMbid] { return cached }

        var result: URL?
        let cacheKey = "mb.cover.\(releaseGroupMbid)"
        // Serve the CAA manifest from the persistent cache when possible (art is
        // immutable once present); only positive (200) responses are stored, so a
        // still-artless release-group is re-checked next run rather than cached "no".
        var json: [String: Any]?
        if let data = await DiscoveryHTTPCache.shared.data(forKey: cacheKey, ttl: TTL.cover) {
            json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        } else if let url = URL(string: "https://coverartarchive.org/release-group/\(releaseGroupMbid)") {
            var req = URLRequest(url: url, timeoutInterval: 20)
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200 {
                await DiscoveryHTTPCache.shared.store(data, forKey: cacheKey)
                json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            }
        }
        if let images = json?["images"] as? [[String: Any]], !images.isEmpty {
            // Prefer the flagged front image; fall back to the first available.
            let pick = images.first(where: { ($0["front"] as? Bool) == true }) ?? images.first
            let thumbs = pick?["thumbnails"] as? [String: Any]
            let candidate = (thumbs?["500"] as? String)
                ?? (thumbs?["large"] as? String)
                ?? (pick?["image"] as? String)
            // The archive still names some of its own files with http, which iOS and any https page refuse to load.
            if let s = candidate { result = URL(string: s.hasPrefix("http://") ? "https://" + s.dropFirst(7) : s) }
        }
        coverCache[releaseGroupMbid] = result
        return result
    }

    // MARK: - Related artists (collaboration graph)

    /// Artists related to `artistMbid` via band-membership / collaboration relations.
    public func relatedArtists(artistMbid: String) async -> [MBRelatedArtist] {
        guard !artistMbid.isEmpty,
              let url = url("/artist/\(artistMbid)", query: ["inc": "artist-rels"]),
              let json = await cachedJSON(url, key: "mb.related.\(artistMbid)", ttl: TTL.related),
              let rels = json["relations"] as? [[String: Any]] else { return [] }
        var out: [MBRelatedArtist] = []
        var seen = Set<String>()
        for rel in rels {
            guard let type = rel["type"] as? String,
                  let a = rel["artist"] as? [String: Any],
                  let id = a["id"] as? String, let nm = a["name"] as? String,
                  seen.insert(id).inserted else { continue }
            out.append(MBRelatedArtist(name: nm, mbid: id, relation: type, forward: rel["direction"] as? String != "backward"))
        }
        return out
    }

    // MARK: - HTTP (mirrors AnalyzerCore/MusicBrainzClient)

    /// Cross-run TTLs for the immutable-ish lookups.
    private enum TTL {
        static let artist: TimeInterval = 30 * 24 * 3600
        static let related: TimeInterval = 30 * 24 * 3600
        static let cover: TimeInterval = 30 * 24 * 3600
        /// Studio release-groups get a SHORT window instead of the 30-day one,
        /// because the release-radar must still see a new album the day it lands.
        /// 6h is chosen so a DAILY scheduled run (~24h apart) always misses and
        /// refetches — radar freshness is therefore unchanged — while the runs that
        /// currently re-pay the full cost for nothing stop doing so: `resetCache()`
        /// wipes the in-actor memo at the start of every run, so a manual "Ververs"
        /// 10 minutes later, or a restart, re-paginated every artist's discography
        /// at 1.1s per page. This is the single most expensive MB call in the
        /// pipeline (5 call sites, paginated 100/page).
        static let studio: TimeInterval = 6 * 3600
    }

    /// How long one run keeps waiting for a MusicBrainz that paused after errors.
    private static let patience: TimeInterval = 240
    private var patientUntil: Date?

    /// A place in the queue. A pause is sat out: giving up on it lost every name that was still to be looked up, and a
    /// round ended with a handful of tips.
    private func slot() async -> Bool {
        while !(await ProviderGate.shared.awaitSlot(for: "musicbrainz")) {
            let until = patientUntil ?? Date().addingTimeInterval(Self.patience)
            patientUntil = until
            let open = await ProviderGate.shared.status(for: "musicbrainz").disabledUntil ?? Date()
            guard open < until, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .seconds(max(open.timeIntervalSinceNow, 0) + 0.2))
        }
        return true
    }

    /// Rate-limited raw fetch (200 → body). Sits out a 503 (`BusyRetry`).
    private func getData(_ url: URL) async -> Data? {
        for attempt in 0..<BusyRetry.attempts {
            guard await slot() else { return nil }
            var req = URLRequest(url: url, timeoutInterval: 30)
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            guard let (data, resp) = try? await URLSession.shared.data(for: req) else {
                await ProviderGate.shared.recordFailure(for: "musicbrainz", error: "network")
                return nil
            }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            // 400/404: MusicBrainz answered, this request just has no result.
            if [200, 400, 404].contains(code) {
                await ProviderGate.shared.recordSuccess(for: "musicbrainz")
                return code == 200 ? data : nil
            }
            if code == 503, attempt < BusyRetry.attempts - 1, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(BusyRetry.delay(attempt: attempt, response: resp as? HTTPURLResponse)))
                continue
            }
            await ProviderGate.shared.recordFailure(for: "musicbrainz", error: "HTTP \(code)")
            return nil
        }
        return nil
    }

    private func getJSON(_ url: URL) async -> [String: Any]? {
        guard let data = await getData(url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// `getJSON` fronted by the persistent cross-run cache. On a hit within `ttl`
    /// no network call (and no rate-limit slot) is spent at all.
    private func cachedJSON(_ url: URL, key: String, ttl: TimeInterval) async -> [String: Any]? {
        if let data = await DiscoveryHTTPCache.shared.data(forKey: key, ttl: ttl),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            return obj
        }
        guard let data = await getData(url) else { return nil }
        await DiscoveryHTTPCache.shared.store(data, forKey: key)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private func url(_ path: String, query: [String: String]) -> URL? {
        var comp = URLComponents(string: base + path)
        var items = [URLQueryItem(name: "fmt", value: "json")]
        items.append(contentsOf: query.map { URLQueryItem(name: $0.key, value: $0.value) })
        comp?.queryItems = items
        return comp?.url
    }

    private func lucene(_ s: String) -> String {
        var out = ""
        for ch in s {
            if "+-&|!(){}[]^\"~*?:\\/".contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return "\"\(out)\""
    }
}
