import Foundation

// MARK: - Deezer Related producer
//
// Deezer's "fans also like" fan graph as an OUTWARD discovery source — a second,
// independent collaborative signal alongside Last.fm's `getSimilar` and LB's
// radio graph (different audience → different neighbours, so it widens reach
// rather than echoing them). Reuses the existing keyless `RelatedArtistsClient`
// (which already name-confirms the seed so a common prefix can't inherit an
// unrelated star's graph) — that client also powers in-library radio sequencing;
// here we keep only the related artists you DON'T already own. Keyless public
// API, so no credentials to gate on; still switch-off-able via the per-producer
// tuning toggle. Every candidate is MB-validated in Resolve like any other.

public struct DeezerRelatedProducer: DiscoveryProducer {
    public let id = "deezer-related"
    /// Seed artists to expand from — each costs two Deezer calls (search + related),
    /// paced by the client; a handful keeps a run well under Deezer's ceiling.
    private let seedArtistCount = 8
    private let relatedPerSeed = 25

    public init() {}

    public func isEnabled(_ context: ProducerContext) -> Bool { true }

    public func discover(seeds: DiscoverySeeds, context: ProducerContext) async -> [Candidate] {
        let disliked = Set(seeds.dislikedArtists.map { $0.lowercased() })

        let seedList = seeds.expansionSeeds(seedArtistCount)
        guard !seedList.isEmpty else { return [] }

        var known = seeds.libraryArtists
        known.formUnion(seeds.topArtists.map { $0.lowercased() })
        known.formUnion(seeds.likedArtists.map { $0.lowercased() })

        var byName: [String: Candidate] = [:]
        for seed in seedList {
            guard let related = await RelatedArtistsClient.shared.relatedArtists(for: seed, limit: relatedPerSeed),
                  !related.isEmpty else { continue }
            for (i, name) in related.enumerated() {
                let key = name.lowercased().trimmingCharacters(in: .whitespaces)
                guard !key.isEmpty, !known.contains(key), !disliked.contains(key),
                      !seeds.wasShown(kind: .artist, artist: name) else { continue }
                // Deezer returns affinity order; decay the leading picks harder-pulling
                // (0.9) down to ~0.4 at the tail.
                let score = max(0.4, 0.9 - Double(i) * 0.02)
                if var c = byName[key] {
                    // Fans of two of your artists point here: stronger than either alone.
                    c.similarity = min(1, max(c.similarity ?? 0, score) + 0.05)
                    c.seeds.append(seed)
                    byName[key] = c
                } else {
                    byName[key] = Candidate(kind: .artist, artist: name, similarity: score, producer: id, seeds: [seed])
                }
            }
        }
        return Self.best(byName.values, limit: context.perProducerLimit)
    }

    /// Strongest first, ties by name so that a run can be repeated.
    static func best(_ candidates: some Sequence<Candidate>, limit: Int) -> [Candidate] {
        Array(candidates.sorted {
            ($0.similarity ?? 0) != ($1.similarity ?? 0) ? ($0.similarity ?? 0) > ($1.similarity ?? 0) : $0.artist < $1.artist
        }.prefix(limit))
    }
}
