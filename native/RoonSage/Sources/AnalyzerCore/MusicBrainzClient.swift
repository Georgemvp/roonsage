import AudioAnalysis
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
/// MusicBrainz web-service client used by the analyzer to enrich tracks with a
/// rich, hierarchical genre vocabulary (far beyond Roon's ~20 top-level genres).
///
/// Runs ONLY in the analyzer/server process — never on a thin client — so the
/// rate-limited, long-running lookups stay off the apps. Results flow to the
/// apps through the analyzer's `/features` + `/genres` HTTP endpoints, exactly
/// like audio features.
///
/// Two hard MusicBrainz rules are baked in:
///   • a descriptive `User-Agent` is REQUIRED — generic agents get HTTP 403,
///   • anonymous callers get ~1 request/second — exceeding it returns 503.
/// Every request goes through the shared `ProviderGate`, together with the other
/// MusicBrainz client in the app (`MusicBrainzDiscoveryClient`): the limit counts
/// per IP address, not per client.
///
/// The genre lookups throw `LookupUnavailable` when the service gave no answer.
/// An empty result means MusicBrainz answered and has no genres.
public actor MusicBrainzClient {
    public static let shared = MusicBrainzClient()

    private let base = "https://musicbrainz.org/ws/2"
    static let service = "musicbrainz"
    private let userAgent: String
    private let session: URLSession
    nonisolated let gate: ProviderGate
    private let pause: @Sendable (TimeInterval) async -> Void

    public init(userAgent: String = "RoonSage/2.0 ( https://github.com/georgemvp/roonsage )",
                session: URLSession = .shared, gate: ProviderGate = .shared,
                pause: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        self.userAgent = userAgent
        self.session = session
        self.gate = gate
        self.pause = pause
    }

    // MARK: - Genres for an album / track

    /// Controlled-vocabulary genres for an album, most-voted first. Resolves the
    /// best release candidate by search, then reads genres off its release-group
    /// (cleaner/more stable than a specific pressing), falling back to the
    /// release and then its free-text tags. Empty when nothing matches.
    public func genresForAlbum(artist: String, album: String, minVotes: Int = 1, limit: Int = 6) async throws -> [String] {
        let a = artist.trimmingCharacters(in: .whitespaces)
        let al = album.trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty, !al.isEmpty else { return [] }
        let query = "release:\(lucene(al)) AND artist:\(lucene(a))"
        guard let url = url("/release", query: ["query": query, "limit": "3"]),
              let json = try await getJSON(url),
              let releases = json["releases"] as? [[String: Any]], !releases.isEmpty else { return [] }
        let best = releases[0]
        if let rg = best["release-group"] as? [String: Any], let rgID = rg["id"] as? String,
           let g = try await genresForEntity("release-group", id: rgID, minVotes: minVotes, limit: limit), !g.isEmpty {
            return g
        }
        if let relID = best["id"] as? String,
           let g = try await genresForEntity("release", id: relID, minVotes: minVotes, limit: limit), !g.isEmpty {
            return g
        }
        return []
    }

    /// Controlled-vocabulary genres for a single recording (artist + title) —
    /// the fallback used when an album lookup misses (compilations, singles).
    public func genresForTrack(artist: String, title: String, minVotes: Int = 1, limit: Int = 6) async throws -> [String] {
        let a = artist.trimmingCharacters(in: .whitespaces)
        let t = title.trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty, !t.isEmpty else { return [] }
        let query = "recording:\(lucene(t)) AND artist:\(lucene(a))"
        guard let url = url("/recording", query: ["query": query, "limit": "3"]),
              let json = try await getJSON(url),
              let recs = json["recordings"] as? [[String: Any]], let first = recs.first,
              let recID = first["id"] as? String else { return [] }
        return try await genresForEntity("recording", id: recID, minVotes: minVotes, limit: limit) ?? []
    }

    /// Controlled-vocabulary genres (or free-text tags) for an ARTIST — the last
    /// fallback when both the album and recording lookups came back empty. MB's
    /// artist-level genre/tag coverage is far denser than its per-release coverage,
    /// so this recovers genres for a large share of the otherwise-blank backlog. The
    /// genres are the artist's overall style, a reasonable proxy for any of their
    /// tracks. Resolves the artist by exact-ish name match, then reads its genres.
    public func genresForArtist(artist: String, minVotes: Int = 1, limit: Int = 6) async throws -> [String] {
        let a = artist.trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty else { return [] }
        guard let url = url("/artist", query: ["query": "artist:\(lucene(a))", "limit": "3"]),
              let json = try await getJSON(url),
              let artists = json["artists"] as? [[String: Any]] else { return [] }
        // Prefer an exact normalized-name hit; else a high-scoring top result — same
        // discipline as the discovery resolver, to avoid attaching a namesake's genres.
        let wantNorm = TrackIdentity.normalise(a)
        var chosenID: String?
        for cand in artists {
            guard let id = cand["id"] as? String, let nm = cand["name"] as? String else { continue }
            if TrackIdentity.normalise(nm) == wantNorm { chosenID = id; break }
            if chosenID == nil, (cand["score"] as? Int ?? 0) >= 90 { chosenID = id }
        }
        guard let artistID = chosenID else { return [] }
        return try await genresForEntity("artist", id: artistID, minVotes: minVotes, limit: limit) ?? []
    }

    /// Genres on a specific MB entity (`release-group` / `release` / `recording`),
    /// sorted by descending vote count and thresholded at `minVotes`. Falls back
    /// to the entity's free-text `tags` when it carries no controlled genres.
    private func genresForEntity(_ type: String, id: String, minVotes: Int, limit: Int) async throws -> [String]? {
        guard let url = url("/\(type)/\(id)", query: ["inc": "genres+tags"]),
              let json = try await getJSON(url) else { return nil }
        if let genres = json["genres"] as? [[String: Any]], !genres.isEmpty {
            let names = sortedNames(genres, minVotes: minVotes, limit: limit)
            if !names.isEmpty { return names }
        }
        if let tags = json["tags"] as? [[String: Any]] {
            return sortedNames(tags, minVotes: max(minVotes, 1), limit: limit)
        }
        return []
    }

    // MARK: - Genre taxonomy (hierarchy)

    public struct GenreNode: Sendable {
        public let name: String
        public let mbid: String
    }

    /// Outcome of a full-vocabulary fetch. `complete` is true only when pagination
    /// reached MusicBrainz's advertised end with at least one genre in hand; a
    /// transient failure mid-pagination (or an empty/parse-failed first page)
    /// returns the pages gathered so far with `complete == false`, so the caller
    /// knows NOT to treat the partial set as the whole vocabulary.
    public struct GenreVocabulary: Sendable {
        public let nodes: [GenreNode]
        public let complete: Bool
    }

    /// The full MusicBrainz genre vocabulary (~2000 entries), name + MBID. One
    /// pass, paginated. Forms the flat backbone of the taxonomy before parent
    /// relations are resolved. Any failed/malformed page aborts with
    /// `complete == false`: a partial result must not masquerade as the complete
    /// vocabulary, or genres on the not-yet-fetched pages get stamped as false
    /// roots and the hierarchy stays permanently broken.
    public func allGenres(pageSize: Int = 100) async -> GenreVocabulary {
        var out: [GenreNode] = []
        var offset = 0
        while true {
            guard let url = url("/genre/all", query: ["limit": "\(pageSize)", "offset": "\(offset)"]),
                  let json = try? await getJSON(url),
                  let arr = json["genres"] as? [[String: Any]] else {
                return GenreVocabulary(nodes: out, complete: false)   // fetch/parse failed mid-way
            }
            for g in arr {
                if let name = (g["name"] as? String)?.lowercased(), let id = g["id"] as? String {
                    out.append(GenreNode(name: name, mbid: id))
                }
            }
            let total = json["genre-count"] as? Int ?? 0
            offset += arr.count
            // Reached the end cleanly: an empty/short page, or the advertised total.
            // Treat a totally empty result as INCOMPLETE (MB always has ~2000 genres,
            // so empty means something failed) — it'll be retried on the next run.
            if arr.isEmpty || arr.count < pageSize || (total > 0 && offset >= total) {
                return GenreVocabulary(nodes: out, complete: !out.isEmpty)
            }
        }
    }

    /// Parent genre names for a genre MBID, via its `subgenre of` relations
    /// (direction `backward` points at the parent). Returns [] when the genre is
    /// a root, and nil when the service exposes no genre relations at all — the
    /// caller treats nil as "hierarchy unavailable" and keeps a flat vocabulary.
    public func parentGenres(mbid: String) async -> [String]? {
        guard let url = url("/genre/\(mbid)", query: ["inc": "genre-rels"]),
              let json = try? await getJSON(url) else { return nil }
        guard let rels = json["relations"] as? [[String: Any]] else { return nil }
        var parents: [String] = []
        for rel in rels {
            guard (rel["type"] as? String) == "subgenre of" else { continue }
            // backward = this genre is a subgenre of the related one (the parent).
            if (rel["direction"] as? String) == "backward",
               let g = rel["genre"] as? [String: Any], let name = (g["name"] as? String)?.lowercased() {
                parents.append(name)
            }
        }
        return parents
    }

    // MARK: - HTTP

    /// Reserve the next rate-limit slot, sleep until it, then fetch + decode JSON.
    /// Sits out a 503 (`BusyRetry`). nil only when MusicBrainz itself says there
    /// is nothing (400/404/410); anything else without a usable body throws.
    private func getJSON(_ url: URL) async throws -> [String: Any]? {
        for attempt in 0..<BusyRetry.attempts {
            guard await gate.awaitSlot(for: Self.service) else { throw unavailable("paused after errors") }
            var req = URLRequest(url: url, timeoutInterval: 30)
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            guard let (data, resp) = try? await session.data(for: req) else {
                await gate.recordFailure(for: Self.service, error: "network")
                throw unavailable("network")
            }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            // A 200 without JSON is a login page of the network, not MusicBrainz.
            if code == 200, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                await gate.recordSuccess(for: Self.service)
                return json
            }
            if [400, 404, 410].contains(code) {
                await gate.recordSuccess(for: Self.service)
                return nil
            }
            if code == 503, attempt < BusyRetry.attempts - 1, !Task.isCancelled {
                await pause(BusyRetry.delay(attempt: attempt, response: resp as? HTTPURLResponse))
                continue
            }
            await gate.recordFailure(for: Self.service, error: "HTTP \(code)")
            throw unavailable("HTTP \(code)")
        }
        throw unavailable("HTTP 503")
    }

    private func unavailable(_ reason: String) -> LookupUnavailable {
        LookupUnavailable(service: Self.service, reason: reason)
    }

    private func url(_ path: String, query: [String: String]) -> URL? {
        var comp = URLComponents(string: base + path)
        var items = [URLQueryItem(name: "fmt", value: "json")]
        items.append(contentsOf: query.map { URLQueryItem(name: $0.key, value: $0.value) })
        comp?.queryItems = items
        return comp?.url
    }

    /// Escape Lucene metacharacters and wrap a phrase in quotes for an exact-ish
    /// field match in the MB search query DSL.
    private func lucene(_ s: String) -> String {
        var out = ""
        for ch in s {
            if "+-&|!(){}[]^\"~*?:\\/".contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return "\"\(out)\""
    }

    /// Pull `name` strings from a MB genres/tags array, dropping entries below
    /// `minVotes`, sorted by descending `count`, capped at `limit`, deduped.
    private func sortedNames(_ arr: [[String: Any]], minVotes: Int, limit: Int) -> [String] {
        let scored = arr.compactMap { e -> (String, Int)? in
            guard let name = (e["name"] as? String)?.lowercased(), !name.isEmpty else { return nil }
            let votes = e["count"] as? Int ?? 0
            return votes >= minVotes ? (name, votes) : nil
        }.sorted { $0.1 > $1.1 }
        var seen = Set<String>()
        var out: [String] = []
        for (name, _) in scored where seen.insert(name).inserted {
            out.append(name)
            if out.count >= limit { break }
        }
        return out
    }
}
