import Foundation

// MARK: - "Waarom deze tip" (pure — unit-tested in DiscoveryReasonTests)
//
// Built from what the run knows: which of your artists led here, how often you played them, and whether it sounds like
// what you play. It used to be a sentence an AI made up from the name and the genres; when its answer was cut off (22 of
// 60 on 2026-12-26) the card said "Aanbevolen op basis van je luistergeschiedenis", which is no reason at all.

public enum DiscoveryReason {

    /// Plays per lowercased artist: the last 30 days, and ever.
    public struct Listening: Sendable {
        public var month: [String: Int]
        public var total: [String: Int]
        public init(month: [String: Int] = [:], total: [String: Int] = [:]) { self.month = month; self.total = total }
    }

    /// How two artists are linked, in MusicBrainz's words as `ArtistRelationshipsProducer` passes them on.
    public enum Relation {
        public static let bandOf = "band-of", memberOf = "member-of", workedWith = "worked-with"
    }

    /// From this many plays in a month it is worth saying.
    private static let often = 3

    public static func text(kind: RecommendationKind, artist: String, sources: [SourceRef],
                            soundsFamiliar: Bool, listening: Listening) -> String {
        var out = main(kind: kind, artist: artist, sources: sources, listening: listening)
        let count = Set(sources.map(\.producer)).count
        if count > 1 { out += " \(numeral(count)) bronnen kwamen hierop uit." }
        if soundsFamiliar { out += " Klinkt als wat je vaak draait." }
        return out
    }

    private static func main(kind: RecommendationKind, artist: String, sources: [SourceRef], listening: Listening) -> String {
        let by = Dictionary(sources.map { ($0.producer, $0) }, uniquingKeysWith: { a, _ in a })
        if by["release-radar"] != nil { return "Nieuw van \(artist), die je volgt." }
        if by["listenbrainz-exploration"] != nil, kind == .album {
            return "Pas uitgekomen" + (plays(artist, listening).map { ". \($0) \(artist)." } ?? " van \(artist).")
        }
        if by["gap-fill"] != nil || by["qobuz-catalog"] != nil {
            return plays(artist, listening).map { "\($0) \(artist), maar dit album heb je nog niet." }
                ?? "Je hebt muziek van \(artist), maar dit album nog niet."
        }
        if let s = by["artist-relationships"], let seed = s.seeds?.first {
            let who = named(seed, listening)
            switch s.relation {
            case Relation.bandOf: return "Band van \(who)."
            case Relation.memberOf: return "Lid van \(who)."
            default: return "Werkte samen met \(who)."
            }
        }
        // Several fan graphs can name several of your artists; the one you play most says most.
        let fans = ["deezer-related", "similar-artist-web", "listenbrainz-radio"].compactMap { by[$0]?.seeds }.flatMap { $0 }
        if let who = phrase(fans, listening) { return "Verwant aan \(who)." }
        if let s = by["ai-picks"] {
            return phrase(s.seeds ?? [], listening).map { "Tip van de AI, in de buurt van \($0)." } ?? "Tip van de AI op basis van wat je draait."
        }
        if let s = by["discogs-labels"], let who = phrase(s.seeds ?? [], listening) { return "Zelfde platenlabel als \(who)." }
        if by["listenbrainz-exploration"] != nil || by["listenbrainz-radio"] != nil { return "Luisteraars met jouw smaak draaien dit." }
        if by["charts"] != nil { return "Staat nu hoog in de hitlijsten." }
        return "Past bij wat je draait."
    }

    /// At most two names, the most played first; only the first gets its count.
    private static func phrase(_ seeds: [String], _ l: Listening) -> String? {
        var seen = Set<String>()
        let unique = seeds.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        let ranked = unique.enumerated().sorted { a, b in
            let x = weight(a.element, l), y = weight(b.element, l)
            return x != y ? x > y : a.offset < b.offset
        }.map(\.element)
        guard let first = ranked.first else { return nil }
        guard ranked.count > 1 else { return named(first, l) }
        return "\(ranked[1]) en \(named(first, l))"
    }

    private static func weight(_ artist: String, _ l: Listening) -> Int {
        let k = artist.lowercased()
        let month = l.month[k] ?? 0
        return (month >= often ? month * 1000 : 0) + (l.total[k] ?? 0)
    }

    private static func named(_ artist: String, _ l: Listening) -> String {
        let k = artist.lowercased()
        if let n = l.month[k], n >= often { return "\(artist), die je deze maand \(n) keer draaide" }
        if let n = l.total[k], n >= 10 { return "\(artist), die je al \(n) keer draaide" }
        return artist
    }

    private static func plays(_ artist: String, _ l: Listening) -> String? {
        let k = artist.lowercased()
        if let n = l.month[k], n >= often { return "Je draaide deze maand \(n) keer" }
        if let n = l.total[k], n >= 10 { return "Je draaide al \(n) keer" }
        return nil
    }

    private static func numeral(_ n: Int) -> String {
        [2: "Twee", 3: "Drie", 4: "Vier", 5: "Vijf", 6: "Zes"][n] ?? "\(n)"
    }
}
