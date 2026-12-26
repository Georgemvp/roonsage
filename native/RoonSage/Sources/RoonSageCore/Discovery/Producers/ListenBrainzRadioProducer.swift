import Foundation

// MARK: - ListenBrainz-Radio producer
//
// ListenBrainz's OWN similarity graph (independent of Last.fm) via two real
// endpoints: Artist Radio (`/1/lb-radio/artist/{mbid}`, seeded on top/liked
// artists) and Similar-Users (`/1/user/{username}/similar-users` → their top
// artists — the LB social graph, a different angle than artist-to-artist
// similarity). NOT implemented: Tag Radio — it returns recordings, not artists,
// requiring a per-recording MusicBrainz lookup (a second rate-limited resolve
// pass); scoped out for now, see native/ROADMAP.md.

public struct ListenBrainzRadioProducer: DiscoveryProducer {
    public let id = "listenbrainz-radio"

    /// Cap on seed artists for Artist Radio — each needs an MB resolve (if not
    /// already an MBID) THEN an LB radio call, both rate-limited/sequential.
    private let maxArtistSeeds = 6
    private let maxSimilarUsers = 3
    private let maxPerSimilarUser = 10

    public init() {}

    public func isEnabled(_ context: ProducerContext) -> Bool { context.listenBrainz != nil }

    /// Map the F11 dial onto LB Radio's three-way mode: veilig → easy (closest,
    /// most popular similar artists), avontuurlijk → hard (deeper into the
    /// similarity graph, obscurer). Was hardcoded `.medium` before F-follow-up.
    static func radioMode(_ adventurousness: Double) -> ListenBrainzClient.RadioMode {
        switch adventurousness {
        case ..<0.34: return .easy
        case ..<0.67: return .medium
        default:      return .hard
        }
    }

    public func discover(seeds: DiscoverySeeds, context: ProducerContext) async -> [Candidate] {
        guard let creds = context.listenBrainz else { return [] }
        let disliked = Set(seeds.dislikedArtists.map { $0.lowercased() })
        let mode = Self.radioMode(context.adventurousness)
        var byMbid: [String: Candidate] = [:]

        // Artist Radio.
        let seedList = seeds.expansionSeeds(maxArtistSeeds)
        for seed in seedList {
            guard let match = await context.musicBrainz.resolveArtist(name: seed) else { continue }
            let radio = await ListenBrainzClient.shared.artistRadio(mbid: match.mbid, mode: mode, token: creds.token ?? "")
            for r in radio {
                let key = r.name.lowercased().trimmingCharacters(in: .whitespaces)
                guard !key.isEmpty, !seeds.libraryArtists.contains(key), !disliked.contains(key),
                      !seeds.wasShown(kind: .artist, artist: r.name, artistMbid: r.mbid) else { continue }
                let existing = byMbid[r.mbid]
                byMbid[r.mbid] = Candidate(kind: .artist, artist: r.name, similarity: max(existing?.similarity ?? 0, r.score),
                                           producer: id, artistMbid: r.mbid, seeds: (existing?.seeds ?? []) + [seed])
            }
        }

        // Similar-Users: the LB social graph — a few similar listeners' top artists.
        do {
            let token = creds.token ?? ""
            let users = await ListenBrainzClient.shared.similarUsers(username: creds.username, token: token)
            for u in users.prefix(maxSimilarUsers) {
                let top = await ListenBrainzClient.shared.topArtists(username: u.username, range: "month", token: token)
                for a in top.prefix(maxPerSimilarUser) {
                    let key = a.name.lowercased().trimmingCharacters(in: .whitespaces)
                    guard !key.isEmpty, !seeds.libraryArtists.contains(key), !disliked.contains(key),
                          !seeds.wasShown(kind: .artist, artist: a.name, artistMbid: a.mbid) else { continue }
                    // Keyed by name (mbid often absent from user-stats) so it still
                    // dedupes against itself across similar users; a real mbid, when
                    // present, is preferred as the key for a tighter dedupe.
                    let dedupeKey = a.mbid ?? "name:\(key)"
                    guard byMbid[dedupeKey] == nil else { continue }
                    let score = max(0.3, u.similarity * 0.8)
                    byMbid[dedupeKey] = Candidate(kind: .artist, artist: a.name, similarity: score, producer: id, artistMbid: a.mbid)
                }
            }
        }

        return DeezerRelatedProducer.best(byMbid.values, limit: context.perProducerLimit)
    }
}
