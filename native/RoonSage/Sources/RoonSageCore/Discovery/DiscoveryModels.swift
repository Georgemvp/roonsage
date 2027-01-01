import Foundation

// MARK: - Discovery engine — shared models
//
// The outward-facing recommendation engine (a native adaptation of digarr's
// 7-stage pipeline: Collect → Discover → Resolve → Score → Filter → Store).
// Unlike the inward-facing `DiscoveryView` (which surfaces what you already own),
// this finds artists/albums you DON'T have yet and resolves them to Qobuz so
// they're actually playable/saveable. These value types are the wire/DB contract;
// the pipeline stages live in Producer/DiscoveryScoring/DiscoveryFilter/
// DiscoveryResolver/DiscoveryPipeline.

/// Recommendation granularity. digarr's headline feature is album-level.
public enum RecommendationKind: String, Codable, Sendable, CaseIterable {
    case artist, album
}

/// One producer's contribution to a recommendation — kept in `sources_json` so
/// the feed can show "3 sources agreed" and the score is explainable.
public struct SourceRef: Codable, Sendable, Hashable {
    public var producer: String        // stable id, e.g. "similar-artist-web"
    public var similarity: Double?     // producer-local 0…1
    public var aiConfidence: Double?   // AI producer only
    public var url: String?
    public var seeds: [String]?        // the artists of yours that led here, for the reason on the card
    public var relation: String?       // artist-relationships only: `DiscoveryReason.Relation`
    public init(producer: String, similarity: Double? = nil, aiConfidence: Double? = nil, url: String? = nil,
                seeds: [String]? = nil, relation: String? = nil) {
        self.producer = producer; self.similarity = similarity
        self.aiConfidence = aiConfidence; self.url = url
        self.seeds = seeds; self.relation = relation
    }
}

/// The two questions the feed answers. They compete for different things, so each gets its own share of a batch.
public enum RecommendationSection: String, Codable, Sendable {
    case new        // an artist you don't have, with an album to start with
    case missing    // an album you don't have, by an artist you do have
}

/// The composite score broken into its parts (persisted in `score_json`) so the
/// UI / a future analytics view can show WHY something scored as it did.
public struct ScoreComponents: Codable, Sendable {
    public var consensus: Double = 0
    public var similarity: Double = 0
    public var genreOverlap: Double = 0
    public var aiConfidence: Double = 0
    public var feedbackBoost: Double = 0
    public var popularity: Double = 0
    public var albumModifier: Double = 0
    /// CLAP cosine of a 30-second fragment against your taste; nil when there was no fragment or no model.
    public var sonicFit: Double?
    public init() {}
}

/// The weighted-composite weights (digarr's `default` preset, verbatim). They sum
/// to 1.0; `popularity` is reserved at 0 until a streaming producer supplies it.
public struct ScoringWeights: Sendable {
    public var consensus: Double = 0.30
    public var similarity: Double = 0.25
    public var genreOverlap: Double = 0.20
    public var aiConfidence: Double = 0.15
    public var feedbackBoost: Double = 0.10
    public var popularity: Double = 0.0
    public init() {}
    public static let `default` = ScoringWeights()

    /// The "veilig ↔ avontuurlijk" dial (F11): one 0…1 knob, lerped between two
    /// hand-tuned anchor presets that each already sum to 1.0 (so every
    /// interpolation does too — `popularity` stays reserved at 0 throughout).
    /// `t=0` ("veilig") trusts what many sources + your own genre fit agree on;
    /// `t=1` ("avontuurlijk") leans into similarity's novel-but-related picks and
    /// the AI producer's reach, and lets consensus/genre-fit matter less.
    /// `t=default's 0.35` reproduces `.default` closely by construction (both
    /// anchors were chosen to bracket it), so day-one behaviour barely shifts.
    public static func tuned(adventurousness: Double) -> ScoringWeights {
        let t = min(max(adventurousness, 0), 1)
        func lerp(_ a: Double, _ b: Double) -> Double { a + (b - a) * t }
        var w = ScoringWeights()
        w.consensus     = lerp(0.40, 0.15)
        w.similarity    = lerp(0.20, 0.30)
        w.genreOverlap  = lerp(0.30, 0.10)
        w.aiConfidence  = lerp(0.05, 0.30)
        w.feedbackBoost = lerp(0.05, 0.15)
        w.popularity    = 0
        return w
    }
}

/// One recommendation as served to clients (`GET /discovery/recommendations`) and
/// rendered in the feed. All new fields are `Optional`-tolerant so a newer client
/// tolerates an older server and vice-versa.
public struct RecommendationItemDTO: Codable, Sendable, Identifiable {
    public var id: Int64
    public var kind: RecommendationKind
    public var artist: String
    public var artistMbid: String?
    public var album: String?
    public var releaseGroupMbid: String?
    public var year: Int?
    public var qobuzAlbumID: String?
    public var imageURL: String?
    public var score: Double
    public var components: ScoreComponents?
    public var sources: [SourceRef]
    public var genres: [String]
    public var explanation: String?
    public var status: String          // pending|accepted|rejected
    public var createdAt: String
    public var section: RecommendationSection?   // nil: from a server before 3.1.0
    /// For albums: whether it can be played from here (it resolved to a Qobuz album). False means "suggested, but not
    /// in your library and not on Qobuz": the page shows it as a wishlist idea, not as something to play.
    /// Nil for artists and for a server from before this field existed.
    public var available: Bool?
    /// "qobuz" or "wishlist_only" for albums; nil otherwise. The page turns the code into its own words.
    public var availability: String?

    public init(id: Int64, kind: RecommendationKind, artist: String, artistMbid: String? = nil,
                album: String? = nil, releaseGroupMbid: String? = nil, year: Int? = nil,
                qobuzAlbumID: String? = nil, imageURL: String? = nil, score: Double = 0,
                components: ScoreComponents? = nil, sources: [SourceRef] = [], genres: [String] = [],
                explanation: String? = nil, status: String = "pending", createdAt: String,
                section: RecommendationSection? = nil) {
        self.id = id; self.kind = kind; self.artist = artist; self.artistMbid = artistMbid
        self.album = album; self.releaseGroupMbid = releaseGroupMbid; self.year = year
        self.qobuzAlbumID = qobuzAlbumID; self.imageURL = imageURL; self.score = score
        self.components = components; self.sources = sources; self.genres = genres
        self.explanation = explanation; self.status = status; self.createdAt = createdAt
        self.section = section
        if kind == .album {
            let playable = qobuzAlbumID?.isEmpty == false
            self.available = playable
            self.availability = playable ? "qobuz" : "wishlist_only"
        }
    }

    /// Whether Accept can actually act on this (must resolve to a Qobuz album).
    public var isActionable: Bool { kind == .artist || (qobuzAlbumID?.isEmpty == false) }
}

/// Status of the newest batch, for `GET /discovery/run-status`.
public struct DiscoveryRunStatus: Codable, Sendable {
    public var status: String          // running|complete|failed|idle
    public var itemCount: Int
    public var createdAt: String?
    public init(status: String, itemCount: Int, createdAt: String?) {
        self.status = status; self.itemCount = itemCount; self.createdAt = createdAt
    }
}

/// Aggregate stats for the "Ontdek-inzichten" dashboard (`GET /discovery/stats`).
/// Headline counts come from the persistent accept (watchlist) + reject tables so
/// they survive batch-pruning; the producer/genre breakdowns are over the retained
/// batches ("recent"), which is all the item-level history that's kept.
public struct DiscoveryStatsDTO: Codable, Sendable {
    public var accepted: Int           // lifetime saved (followed) artists
    public var rejected: Int           // lifetime skipped recommendations
    public var pending: Int            // size of the current (newest) feed
    public var approvalRate: Double    // accepted / (accepted + rejected), 0 when none
    public var producers: [ProducerStat]
    public var topGenres: [GenreStat]
    public var generatedAt: String

    /// Per-producer effectiveness over the retained batches.
    public struct ProducerStat: Codable, Sendable, Identifiable {
        public var producer: String    // stable id, e.g. "ai-picks"
        public var contributions: Int  // recs this producer surfaced (retained)
        public var accepted: Int
        public var rejected: Int
        public var acceptRate: Double? // nil until there's ≥1 decision on its recs
        public var id: String { producer }
        public init(producer: String, contributions: Int, accepted: Int, rejected: Int, acceptRate: Double?) {
            self.producer = producer; self.contributions = contributions
            self.accepted = accepted; self.rejected = rejected; self.acceptRate = acceptRate
        }
    }

    /// A genre and how often it appears among your saved (else current) recs.
    public struct GenreStat: Codable, Sendable, Identifiable {
        public var genre: String
        public var count: Int
        public var id: String { genre }
        public init(genre: String, count: Int) { self.genre = genre; self.count = count }
    }

    public init(accepted: Int, rejected: Int, pending: Int, approvalRate: Double,
                producers: [ProducerStat], topGenres: [GenreStat], generatedAt: String) {
        self.accepted = accepted; self.rejected = rejected; self.pending = pending
        self.approvalRate = approvalRate; self.producers = producers
        self.topGenres = topGenres; self.generatedAt = generatedAt
    }
}

/// The most recent weekly digest (F12b) — persisted server-side (`RoonClient.
/// discoveryLastDigest`) and served over `GET /discovery/digest-status`. Each
/// client compares `week` against its OWN locally-acknowledged week to decide
/// whether to fire a local "N new discoveries" notification, so a Mac + iPhone
/// both notify independently without a shared "seen" flag.
public struct DiscoveryDigestStatus: Codable, Sendable {
    public var week: String?          // ISO week key, e.g. "2026-W27"; nil = none built yet
    public var count: Int             // albums saved into that week's playlist
    public var playlistName: String?
    public var builtAt: String?
    public init(week: String?, count: Int, playlistName: String?, builtAt: String?) {
        self.week = week; self.count = count; self.playlistName = playlistName; self.builtAt = builtAt
    }
}

// MARK: - Dedup key

public enum DiscoveryKey {
    /// The stable identity used for grouping producers, DB dedup, and the reject
    /// memory. Album keys prefer the release-group MBID; artist keys prefer the
    /// artist MBID; both fall back to normalized names so a candidate with no MBID
    /// yet still dedupes consistently.
    public static func dedupKey(kind: RecommendationKind, artist: String, album: String?,
                                artistMbid: String?, releaseGroupMbid: String?) -> String {
        let a = artist.lowercased().trimmingCharacters(in: .whitespaces)
        switch kind {
        case .album:
            // A release-group MBID is canonical on its own — different spellings of
            // the same album collapse. Fall back to artist+title when unresolved.
            if let rg = releaseGroupMbid, !rg.isEmpty { return "album|\(rg)" }
            let alb = (album ?? "").lowercased().trimmingCharacters(in: .whitespaces)
            return "album|\(a)|\(alb)"
        case .artist:
            if let mb = artistMbid, !mb.isEmpty { return "artist|\(mb)" }
            return "artist|\(a)"
        }
    }

    /// The key by id and the key by name. A producer often has only the name, so a memory that knows one of the two would
    /// miss the same tip in its other form.
    static func allKeys(kind: RecommendationKind, artist: String, album: String?,
                        artistMbid: String?, releaseGroupMbid: String?) -> Set<String> {
        [dedupKey(kind: kind, artist: artist, album: album, artistMbid: artistMbid, releaseGroupMbid: releaseGroupMbid),
         dedupKey(kind: kind, artist: artist, album: album, artistMbid: nil, releaseGroupMbid: nil)]
    }
}
