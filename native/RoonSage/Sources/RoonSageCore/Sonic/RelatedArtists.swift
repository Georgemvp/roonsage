import AudioAnalysis
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
/// Deezer "fans also like" — the global *collaborative* signal the content-based
/// radios lacked: CLAP hears that two tracks sound alike, this knows that people
/// who play the seed artist also play these others. Keyless public API (like the
/// popularity enricher), two requests per seed artist, cached ~30 days in
/// `related_artists`, fetched only on the server-of-record.
public actor RelatedArtistsClient {
    public static let shared = RelatedArtistsClient()

    private let base = "https://api.deezer.com"

    public init() {}

    /// The related artist names for `artist` (Deezer's order = affinity order),
    /// or nil on any lookup failure (so the caller can distinguish "Deezer had
    /// nothing" — an empty array — from "couldn't ask", and only negative-cache
    /// the former).
    public func relatedArtists(for artist: String, limit: Int = 25) async -> [String]? {
        let want = artist.trimmingCharacters(in: .whitespaces)
        guard !want.isEmpty else { return [] }

        // 1. Resolve the artist id — accept only a name-confirmed hit, so a
        //    common prefix can't inherit an unrelated star's fan graph.
        guard let searchURL = url("/search/artist", query: ["q": want, "limit": "5"]),
              let search = await getJSON(searchURL),
              let hits = search["data"] as? [[String: Any]] else { return nil }
        let wantForm = TrackIdentity.normalise(TrackIdentity.primaryArtist(want))
        guard !wantForm.isEmpty else { return [] }
        var artistID: Int?
        for h in hits {
            let name = TrackIdentity.normalise(TrackIdentity.primaryArtist(h["name"] as? String))
            if name == wantForm { artistID = h["id"] as? Int; break }
        }
        guard let id = artistID else { return [] }   // genuinely unknown → negative-cacheable

        // 2. The fan graph.
        guard let relURL = url("/artist/\(id)/related", query: ["limit": String(limit)]),
              let rel = await getJSON(relURL),
              let data = rel["data"] as? [[String: Any]] else { return nil }
        return data.compactMap { $0["name"] as? String }
    }

    /// A 30-second fragment to listen to: from `album` when Deezer has it, else the artist's best-known track.
    public struct Fragment: Sendable, Codable, Equatable {
        public var url: URL
        public var title: String
        public var album: String?
    }

    /// Deezer signs these addresses for about a quarter of an hour, so ask again instead of keeping one.
    public func fragment(artist: String, album: String?) async -> Fragment? {
        let name = artist.replacingOccurrences(of: "\"", with: "")
        if let album, !album.isEmpty {
            // Without a subtitle: "Tales of Mystery and Imagination: Edgar Allan Poe" has it in brackets at Deezer.
            let base = AlbumEdition.baseTitle(album).replacingOccurrences(of: "\"", with: "")
            let main = String(base.prefix { $0 != ":" }).trimmingCharacters(in: .whitespaces)
            let title = main.count >= 6 ? main : base
            if let u = url("/search/track", query: ["q": "artist:\"\(name)\" album:\"\(title)\"", "limit": "25"]),
               let rows = (await getJSON(u))?["data"] as? [[String: Any]],
               let hit = Self.bestFragment(rows, artist: artist, album: album) { return hit }
        }
        // The track search misses whole catalogues ("Badfinger" gives nothing), the artist's own page does not.
        guard let id = await artistID(artist) else { return nil }
        if let album, !album.isEmpty,
           let u = url("/artist/\(id)/albums", query: ["limit": "100"]),
           let albums = (await getJSON(u))?["data"] as? [[String: Any]],
           let hit = albums.first(where: { Self.sameForListening($0["title"] as? String ?? "", album) }),
           let albumID = hit["id"] as? Int,
           let tracksURL = url("/album/\(albumID)/tracks", query: ["limit": "50"]),
           let tracks = (await getJSON(tracksURL))?["data"] as? [[String: Any]] {
            let rows = tracks.map { $0.merging(["album": hit]) { old, _ in old } }
            if let fragment = Self.bestFragment(rows, artist: artist, album: album) { return fragment }
        }
        guard let u = url("/artist/\(id)/top", query: ["limit": "10"]),
              let rows = (await getJSON(u))?["data"] as? [[String: Any]] else { return nil }
        return Self.bestFragment(rows, artist: artist, album: nil)
    }

    /// The albums of an artist, the ones with most fans first. Every edition has its own fans, so a title can come twice.
    public func albumTitlesByFans(artist: String) async -> [String] {
        await albums(artist).filter { $0["record_type"] as? String == "album" }
            .sorted { ($0["fans"] as? Int ?? 0) > ($1["fans"] as? Int ?? 0) }
            .compactMap { $0["title"] as? String }
    }

    /// Deezer's cover of this very album, for when the Cover Art Archive has none.
    public func albumCover(artist: String, album: String) async -> URL? {
        let hit = await albums(artist).first { AlbumEdition.same($0["title"] as? String ?? "", album) }
        return (hit?["cover_big"] as? String).flatMap(URL.init(string:))
    }

    private func albums(_ artist: String) async -> [[String: Any]] {
        guard let id = await artistID(artist), let u = url("/artist/\(id)/albums", query: ["limit": "100"]) else { return [] }
        return (await getJSON(u))?["data"] as? [[String: Any]] ?? []
    }

    /// Deezer's id of an artist, only for a hit with the same whole name.
    private func artistID(_ artist: String) async -> Int? {
        let want = AlbumEdition.artistKey(artist)
        guard !want.isEmpty, let u = url("/search/artist", query: ["q": artist, "limit": "5"]),
              let hits = (await getJSON(u))?["data"] as? [[String: Any]] else { return nil }
        return hits.first { AlbumEdition.artistKey($0["name"] as? String ?? "") == want }?["id"] as? Int
    }

    static func sameForListening(_ a: String, _ b: String) -> Bool { AlbumEdition.same(a, b) || startsAlike(a, b) }

    /// The most popular track with a fragment, by this artist and (when given) on this album in any edition.
    static func bestFragment(_ rows: [[String: Any]], artist: String, album: String?) -> Fragment? {
        let want = AlbumEdition.artistKey(artist)
        var best: (rank: Int, hit: Fragment)?
        for row in rows {
            guard let name = (row["artist"] as? [String: Any])?["name"] as? String,
                  !want.isEmpty, want == AlbumEdition.artistKey(name),
                  let title = row["title"] as? String,
                  let s = row["preview"] as? String, !s.isEmpty, let u = URL(string: s) else { continue }
            let on = (row["album"] as? [String: Any])?["title"] as? String
            if let album, !sameForListening(on ?? "", album) { continue }
            let rank = row["rank"] as? Int ?? 0
            if best == nil || rank > best!.rank { best = (rank, Fragment(url: u, title: title, album: on)) }
        }
        return best?.hit
    }

    /// One title is the other plus a subtitle. Good enough to pick a fragment, not to call an album owned.
    static func startsAlike(_ a: String, _ b: String) -> Bool {
        func words(_ s: String) -> [String] {
            s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
                .split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        let (x, y) = (words(a), words(b))
        let n = min(x.count, y.count)
        return n >= 3 && x.prefix(n) == y.prefix(n)
    }

    // MARK: HTTP (shares Deezer's rate limit with DeezerClient through ProviderGate)

    private func getJSON(_ url: URL) async -> [String: Any]? {
        guard await ProviderGate.shared.awaitSlot(for: "deezer") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            await ProviderGate.shared.recordFailure(for: "deezer", error: "no answer")
            return nil
        }
        await ProviderGate.shared.recordSuccess(for: "deezer")
        if json["error"] != nil { return nil }
        return json
    }

    private func url(_ path: String, query: [String: String]) -> URL? {
        var comp = URLComponents(string: base + path)
        comp?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        return comp?.url
    }
}

extension RoonClient {

    /// The lowercased related-artist set for one seed artist — DB-cache first,
    /// a live Deezer fetch (persisted) on miss/staleness. Only the always-on
    /// server fetches; a thin client returns [] (its radios come pre-built from
    /// the server anyway). Failures return [] without poisoning the cache.
    func relatedArtistKeys(for artist: String) async -> Set<String> {
        Set((await relatedArtistWeights(for: artist)).keys)
    }

    /// Rank-WEIGHTED fan-graph for a seed artist: the Deezer list is affinity-
    /// ordered, so a leading artist (Clapton for Knopfler) should pull harder than
    /// #20. Weight = 1.0 at the top decaying to ~0.4 at the tail. Adds a bounded
    /// TRANSITIVE hop (related-of-related) at half weight — cache-only, so it never
    /// fires extra Deezer calls in the build hot path; it just broadens reach for
    /// artists whose neighbours were already fetched. Keys lowercased.
    func relatedArtistWeights(for artist: String) async -> [String: Double] {
        guard !isRemote, let db = database, !artist.isEmpty else { return [:] }

        // First hop (fetch-on-miss). `try?` flattens the double optional: a DB
        // error reads as a cache miss and refetches.
        let firstHop: [String]
        if let cached = try? await db.relatedArtists(for: artist) {
            firstHop = cached
        } else if let fetched = await RelatedArtistsClient.shared.relatedArtists(for: artist) {
            try? await db.upsertRelatedArtists(artistKey: artist, related: fetched)
            if !fetched.isEmpty {
                Log.info("Verwante artiesten (Deezer) voor '\(artist)': \(fetched.count) gecachet", category: .network)
            }
            firstHop = fetched.map { $0.lowercased() }
        } else {
            return [:]   // network trouble: don't negative-cache, retry next build
        }
        guard !firstHop.isEmpty else { return [:] }

        func rankWeight(_ i: Int, _ n: Int) -> Double {
            guard n > 1 else { return 1 }
            return 1 - 0.6 * Double(i) / Double(n - 1)
        }
        var weights: [String: Double] = [:]
        for (i, name) in firstHop.enumerated() { weights[name] = rankWeight(i, firstHop.count) }

        // Transitive hop at half weight, cache-only (no fetch). Keep the strongest
        // path to any artist (max, not sum) so a hub can't dominate the pool.
        for (i, hop) in firstHop.prefix(8).enumerated() {
            guard let second = try? await db.relatedArtists(for: hop) else { continue }
            let hopW = rankWeight(i, firstHop.count) * 0.5
            for (j, name) in second.enumerated() where name != artist.lowercased() {
                let w = hopW * rankWeight(j, second.count)
                if w > (weights[name] ?? 0) { weights[name] = w }
            }
        }
        return weights
    }

    /// The rank-weighted fan-graph for a running station: the seed artist for
    /// artist radios, the seed *track's* artist for song radios (its display name
    /// is the track title), none for the bucket categories (no single seed artist).
    func relatedSeedArtists(radioID: String, artist: String) async -> [String: Double] {
        if radioID.hasPrefix("artist:") { return await relatedArtistWeights(for: artist) }
        guard radioID.hasPrefix("track:") else { return [:] }
        let mk = String(radioID.dropFirst("track:".count))
        let lib = await radioLibrary()
        guard let seed = lib.first(where: { $0.matchKey == mk || $0.id == mk }),
              let a = seed.artist, !a.isEmpty else { return [:] }
        return await relatedArtistWeights(for: a)
    }
}
