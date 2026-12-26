import Foundation

// MARK: - Artist-Relationships producer
//
// MusicBrainz's collaboration graph: band members, side-projects and direct
// collaborators of artists you already like. A different discovery ANGLE than
// sonic similarity — the connection is documented fact, not taste-inferred — so
// candidates carry a flat, moderate similarity rather than a graded score.

public struct ArtistRelationshipsProducer: DiscoveryProducer {
    public let id = "artist-relationships"

    /// Relation types that denote an actual musical link between two artists (not
    /// e.g. "engineer", "producer", "artist and repertoire" — administrative/
    /// production credits that don't imply "you might like this artist too").
    private static let musicalRelations: Set<String> = ["member of band", "collaboration"]

    private let maxSeeds = 10
    private let similarity = 0.55

    public init() {}

    public func isEnabled(_ context: ProducerContext) -> Bool { true }

    public func discover(seeds: DiscoverySeeds, context: ProducerContext) async -> [Candidate] {
        let disliked = Set(seeds.dislikedArtists.map { $0.lowercased() })
        let seedList = seeds.expansionSeeds(maxSeeds)
        guard !seedList.isEmpty else { return [] }

        var byMbid: [String: Candidate] = [:]
        for seed in seedList {
            guard let match = await context.musicBrainz.resolveArtist(name: seed) else { continue }
            let related = await context.musicBrainz.relatedArtists(artistMbid: match.mbid)
            for r in related where Self.musicalRelations.contains(r.relation) {
                let key = r.name.lowercased().trimmingCharacters(in: .whitespaces)
                guard !key.isEmpty, !seeds.libraryArtists.contains(key), !disliked.contains(key),
                      byMbid[r.mbid] == nil,
                      !seeds.wasShown(kind: .artist, artist: r.name, artistMbid: r.mbid) else { continue }
                let relation = r.relation == "collaboration" ? DiscoveryReason.Relation.workedWith
                    : r.forward ? DiscoveryReason.Relation.bandOf : DiscoveryReason.Relation.memberOf
                byMbid[r.mbid] = Candidate(kind: .artist, artist: r.name, similarity: similarity,
                                           producer: id, artistMbid: r.mbid, seeds: [seed], relation: relation)
            }
        }
        return DeezerRelatedProducer.best(byMbid.values, limit: context.perProducerLimit)
    }
}
