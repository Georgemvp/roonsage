import Foundation

// MARK: - Gap-Fill producer
//
// Studio albums you're missing from artists you already play (top-played, as a
// proxy for "artists you track" — RoonSage has no separate follow-list concept
// beyond the discovery watchlist). Diffs MusicBrainz's studio discography against
// the owned-album set; every miss gets `gapPriority = 1.0` (a full album modifier
// nudge — see DiscoveryScoring.applyAlbumModifier).

public struct GapFillProducer: DiscoveryProducer {
    public let id = "gap-fill"

    /// Cap on artists checked per run — each needs an MB resolve + a discography
    /// fetch, both rate-limited (digarr's DEFAULT_MAX_ARTISTS_PER_RUN = 25).
    private let maxArtists = 20
    private let maxPerArtist = 2

    public init() {}

    public func isEnabled(_ context: ProducerContext) -> Bool { true }

    public func discover(seeds: DiscoverySeeds, context: ProducerContext) async -> [Candidate] {
        guard !seeds.topArtists.isEmpty else { return [] }
        var out: [Candidate] = []
        for artist in seeds.expansionSeeds(maxArtists) {
            guard let match = await context.musicBrainz.resolveArtist(name: artist) else { continue }
            let albums = await context.musicBrainz.studioAlbums(artistMbid: match.mbid)
            guard !albums.isEmpty else { continue }
            // The name you know them by as well: "Yusuf / Cat Stevens" at MusicBrainz is "Cat Stevens" in the library.
            let missing = albums.filter { rg in
                !AlbumEdition.owns(seeds.libraryAlbumKeys, artist: match.name, album: rg.title)
                    && !AlbumEdition.owns(seeds.libraryAlbumKeys, artist: artist, album: rg.title)
                    && !seeds.wasShown(kind: .album, artist: match.name, album: rg.title, releaseGroupMbid: rg.mbid)
            }
            guard !missing.isEmpty else { continue }
            let loved = await Self.lovedOrder(missing, artist: match.name, artistMbid: match.mbid, context: context)
            for rg in Self.mostLoved(missing, order: loved).prefix(maxPerArtist) {
                out.append(Candidate(kind: .album, artist: match.name, album: rg.title, year: rg.year,
                                     similarity: 0.6, producer: id, artistMbid: match.mbid,
                                     releaseGroupMbid: rg.mbid, gapPriority: 1.0, seeds: [artist]))
            }
        }
        return Array(out.prefix(context.perProducerLimit))
    }

    /// Which of these albums people love most, as release-group ids: by plays at ListenBrainz when there is a token, else by
    /// fans at Deezer.
    static func lovedOrder(_ albums: [MusicBrainzDiscoveryClient.MBReleaseGroup], artist: String, artistMbid: String,
                           context: ProducerContext) async -> [String] {
        guard albums.count > 1 else { return albums.map(\.mbid) }
        let played = await ListenBrainzClient.shared.topReleaseGroups(artistMbid: artistMbid,
                                                                      token: context.listenBrainz?.token ?? "")
        if !played.isEmpty { return played }
        return order(albums, byTitles: await RelatedArtistsClient.shared.albumTitlesByFans(artist: artist))
    }

    static func order(_ albums: [MusicBrainzDiscoveryClient.MBReleaseGroup], byTitles titles: [String]) -> [String] {
        titles.compactMap { t in albums.first { AlbumEdition.same($0.title, t) }?.mbid }
    }

    /// The album most people play first. It used to be the newest, which for an artist with a long career is seldom the
    /// one you miss. Albums ListenBrainz has no plays for follow, newest first.
    static func mostLoved(_ albums: [MusicBrainzDiscoveryClient.MBReleaseGroup],
                          order: [String]) -> [MusicBrainzDiscoveryClient.MBReleaseGroup] {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return albums.enumerated().sorted { a, b in
            let x = rank[a.element.mbid] ?? Int.max, y = rank[b.element.mbid] ?? Int.max
            return x != y ? x < y : a.offset < b.offset
        }.map(\.element)
    }
}
