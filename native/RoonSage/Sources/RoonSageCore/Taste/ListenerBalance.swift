import AudioAnalysis
import Foundation

/// Familiar vs. new track balance & listener profile (port of `mediasage-roon/backend/balance.py`).
///
/// Classifies every track into `heard` (song heard before), `artist` (new song, known artist),
/// or `new` (new artist). Starts from the listener's own 90-day mix (capping `heard` at 40%),
/// then corrects via Thompson sampling from real heard/skipped outcomes in scheduled mixes.
public enum ListenerBalance {

    public static let heard = "heard"
    public static let artist = "artist"
    public static let new = "new"
    public static let groups = [heard, artist, new]

    public static let knownArtistThreshold = 3
    public static let mixDays: Double = 90
    public static let mixMinListens = 100
    public static let defaultShares: [String: Double] = [heard: 0.35, artist: 0.45, new: 0.20]
    public static let heardMax = 0.40
    public static let floorShare = 0.12
    public static let priorWeight = 10.0
    public static let minHeardPerPlaylist = 3
    public static let profileDays: Double = 60
    public static let findPlays = 3

    public struct OutcomeCount: Sendable, Codable, Equatable {
        public var heard: Int
        public var skipped: Int
        public init(heard: Int = 0, skipped: Int = 0) {
            self.heard = heard
            self.skipped = skipped
        }
    }

    public struct ProfileSummary: Sendable, Codable {
        public let lately: [String]
        public let favourites: [String]
        public let finds: [String]
        public let genres: [String]
        public let years: [String]
        public let skipped: [String]
        public let albums: [String: String]
    }

    /// One definition of "the same song" for the whole mix: the one the recently-heard filter and the version
    /// dedupe use. "Bad", "Bad (2012 Remaster)" and "Bad - Live" are one song, so a re-issue of something the
    /// listener knows is "heard", not "new" (it was labelled new before, about 4,400 of 76k library tracks).
    public static func songKey(artist: String, title: String) -> String {
        VarietyEngine.computeSongKey(artist: artist, title: title)
    }

    public static func classify(
        artist: String, title: String,
        heardSongs: Set<String>, artistCounts: [String: Int]
    ) -> String {
        let sk = songKey(artist: artist, title: title)
        if heardSongs.contains(sk) { return heard }
        if TrackIdentity.creditedArtists(artist).contains(where: { (artistCounts[$0] ?? 0) >= knownArtistThreshold }) {
            return Self.artist
        }
        return new
    }

    /// Computes historical sets + own 90-day listening mix.
    public static func historySummary(listens: [CombinedListen], now: Double = Date().timeIntervalSince1970)
    -> (songs: Set<String>, artists: [String: Int], ownMix: [String: Double]) {
        let since = now - mixDays * 86_400
        var songs: Set<String> = []
        var artists: [String: Int] = [:]
        var mixCounts: [String: Int] = [heard: 0, artist: 0, new: 0]
        for l in listens {
            let credited = TrackIdentity.creditedArtists(l.artist)
            let sk = songKey(artist: l.artist, title: l.title)
            if l.timestamp >= since {
                let g: String
                if songs.contains(sk) {
                    g = heard
                } else if credited.contains(where: { (artists[$0] ?? 0) >= knownArtistThreshold }) {
                    g = artist
                } else {
                    g = new
                }
                mixCounts[g, default: 0] += 1
            }
            songs.insert(sk)
            for c in credited { artists[c, default: 0] += 1 }
        }
        let total = mixCounts.values.reduce(0, +)
        let own: [String: Double]
        if total >= mixMinListens {
            own = Dictionary(uniqueKeysWithValues: groups.map { ($0, Double(mixCounts[$0] ?? 0) / Double(total)) })
        } else {
            own = defaultShares
        }
        return (songs, artists, own)
    }

    /// Nudges familiar/new shares along an adventurousness dial (`0.0` = safe, `0.5` = unchanged, `1.0` = deep cuts).
    public static func adjustShares(_ base: [String: Double], adventurousness: Double) -> [String: Double] {
        let a = min(1.0, max(0.0, adventurousness))
        let h0 = base[heard] ?? defaultShares[heard] ?? 0.35
        let ar0 = base[artist] ?? defaultShares[artist] ?? 0.45
        let n0 = base[new] ?? defaultShares[new] ?? 0.20
        let out: [String: Double]
        if a < 0.5 {
            let t = (0.5 - a) * 2.0
            out = [
                heard: h0 * (1 - t) + 0.65 * t,
                artist: ar0 * (1 - t) + 0.25 * t,
                new: n0 * (1 - t) + 0.10 * t,
            ]
        } else if a > 0.5 {
            let t = (a - 0.5) * 2.0
            out = [
                heard: h0 * (1 - t) + 0.10 * t,
                artist: ar0 * (1 - t) + 0.30 * t,
                new: n0 * (1 - t) + 0.60 * t,
            ]
        } else {
            out = [heard: h0, artist: ar0, new: n0]
        }
        let sum = max(1e-9, out.values.reduce(0, +))
        return Dictionary(uniqueKeysWithValues: groups.map { ($0, (out[$0] ?? 0) / sum) })
    }

    /// Draws next playlist's target share per group using Gamma-based Beta Thompson sampling.
    public static func sampleShares(
        ownMix: [String: Double],
        outcomes: [String: OutcomeCount],
        seed: UInt64? = nil
    ) -> [String: Double] {
        var rng = SplitMix64RNG(seed: seed ?? UInt64.random(in: 1...UInt64.max))
        var base = ownMix
        if (base[heard] ?? 0) > heardMax {
            let spare = (base[heard] ?? 0) - heardMax
            let rest = max(1e-9, (base[artist] ?? 0) + (base[new] ?? 0))
            base[heard] = heardMax
            base[artist] = (base[artist] ?? 0) + spare * (base[artist] ?? 0) / rest
            base[new] = (base[new] ?? 0) + spare * (base[new] ?? 0) / rest
        }
        let totalHeard = Double(outcomes.values.reduce(0) { $0 + $1.heard })
        let totalSkipped = Double(outcomes.values.reduce(0) { $0 + $1.skipped })
        let usual = (totalHeard + 8.0) / (totalHeard + totalSkipped + 10.0)

        var raw: [String: Double] = [:]
        for g in groups {
            let o = outcomes[g] ?? OutcomeCount()
            let alpha = Double(o.heard) + priorWeight * usual
            let beta = Double(o.skipped) + priorWeight * (1.0 - usual)
            let drawn = sampleBeta(alpha: alpha, beta: beta, rng: &rng)
            let ratio = min(1.6, max(0.4, drawn / max(usual, 1e-6)))
            raw[g] = (base[g] ?? defaultShares[g] ?? 0.33) * ratio
        }
        let maxHeardRaw = (heardMax / (1.0 - heardMax)) * ((raw[artist] ?? 0) + (raw[new] ?? 0))
        raw[heard] = min(raw[heard] ?? 0, maxHeardRaw)

        let sumRaw = max(1e-9, raw.values.reduce(0, +))
        var clamped = Dictionary(uniqueKeysWithValues: groups.map { ($0, max(floorShare, (raw[$0] ?? 0) / sumRaw)) })
        let over = clamped.values.reduce(0, +) - 1.0
        let room = max(1e-9, clamped.values.reduce(0) { $0 + max(0, $1 - floorShare) })
        for g in groups {
            let v = clamped[g] ?? floorShare
            clamped[g] = max(floorShare, v - over * max(0, v - floorShare) / room)
        }
        return clamped
    }

    /// Whole track quotas summing exactly to `count` (largest remainder method).
    public static func quotas(count: Int, shares: [String: Double]) -> [String: Int] {
        guard count > 0 else { return [heard: 0, artist: 0, new: 0] }
        let exact = groups.map { g in (g, (shares[g] ?? 0) * Double(count)) }
        var out = Dictionary(uniqueKeysWithValues: exact.map { ($0.0, Int(floor($0.1))) })
        let remainder = count - out.values.reduce(0, +)
        let sortedByFrac = exact.sorted { (floor($0.1) - $0.1) < (floor($1.1) - $1.1) }
        for (g, _) in sortedByFrac.prefix(max(0, remainder)) {
            out[g, default: 0] += 1
        }
        return out
    }

    /// Generates listener profile summary (`lately`, `favourites`, `finds`, `genres`, `years`, `skipped`, `albums`).
    ///
    /// A mix has the listen history, the library rows and the genres in memory already and passes them in; without
    /// them each is read here.
    public static func buildProfile(
        database: DatabaseManager,
        now: Double = Date().timeIntervalSince1970,
        listens knownListens: [CombinedListen]? = nil,
        rows knownRows: [UnifiedTrackMeta]? = nil,
        genres knownGenres: [String: Set<String>]? = nil
    ) async -> ProfileSummary {
        let listens: [CombinedListen]
        if let knownListens { listens = knownListens.filter { $0.timestamp <= now } } else {
            listens = await database.combinedListenHistory(since: 0, until: now)
        }
        let meta: [UnifiedTrackMeta]
        if let knownRows { meta = knownRows } else { meta = await database.unifiedTrackRows() }
        let metaByID = Dictionary(meta.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let genresByID: [String: Set<String>]
        if let knownGenres { genresByID = knownGenres } else { genresByID = await database.trackGenresMap() }
        let roonSkips = await database.roonPlayEvents(since: Int(now - 180 * 86_400), until: Int(now))

        var lately: [String: Int] = [:]
        var years2y: [String: Int] = [:]
        var firstSeen: [String: Double] = [:]
        var sinceCount: [String: Int] = [:]
        var displayArtist: [String: String] = [:]
        var songTitle: [String: String] = [:]
        var playTrackCounts: [String: Int] = [:]
        var artistAlbumPlays: [String: [String: Int]] = [:]

        for l in listens {
            guard !l.artist.isEmpty else { continue }
            let a = TrackIdentity.normalisedPrimaryArtist(l.artist)
            let sk = songKey(artist: l.artist, title: l.title)
            if displayArtist[a] == nil || l.artist.count < displayArtist[a]!.count {
                displayArtist[a] = l.artist
            }
            if firstSeen[sk] == nil { firstSeen[sk] = l.timestamp }
            if l.timestamp >= now - 730 * 86_400 {
                years2y[a, default: 0] += 1
                if let tid = l.trackID, let alb = metaByID[tid]?.albumKey {
                    artistAlbumPlays[a, default: [:]][alb, default: 0] += 1
                }
            }
            if l.timestamp >= now - 180 * 86_400, let tid = l.trackID {
                playTrackCounts[tid, default: 0] += 1
            }
            if l.timestamp >= now - profileDays * 86_400 {
                lately[a, default: 0] += 1
                sinceCount[sk, default: 0] += 1
                songTitle[sk] = l.title
            }
        }

        let various = TrackIdentity.normalisedPrimaryArtist("Various Artists")
        let topLatelyKeys = lately.sorted { $0.value > $1.value }
            .filter { $0.value >= 3 && $0.key != various }
            .prefix(8).map(\.key)
        let latelyNames = topLatelyKeys.compactMap { displayArtist[$0] }
        let skipSet = Set(topLatelyKeys).union([various])
        let favNames = years2y.sorted { $0.value > $1.value }
            .filter { $0.value >= 10 && !skipSet.contains($0.key) }
            .prefix(8).compactMap { displayArtist[$0.key] }

        let finds = sinceCount.sorted { $0.value > $1.value }.prefix(200)
            .filter { $0.value >= findPlays && (firstSeen[$0.key] ?? 0) >= now - profileDays * 86_400 }
            .prefix(6)
            .compactMap { item -> String? in
                let parts = item.key.split(separator: "|", maxSplits: 1).map(String.init)
                guard let a = parts.first, let name = displayArtist[a], let title = songTitle[item.key] else { return nil }
                return "\(String(name.prefix(40))) - \(title)"
            }

        // Genres played above average
        let totalTracks = max(1, meta.count)
        var libGenres: [String: Int] = [:]
        for gs in genresByID.values { for g in gs { libGenres[g, default: 0] += 1 } }
        var myGenres: [String: Int] = [:]
        for (tid, cnt) in playTrackCounts {
            for g in genresByID[tid] ?? [] { myGenres[g, default: 0] += cnt }
        }
        let totalMyPlays = Double(max(1, playTrackCounts.values.reduce(0, +)))
        let genres = myGenres.compactMap { (g, c) -> (String, Double)? in
            guard Double(c) >= 0.02 * totalMyPlays else { return nil }
            let lift = log((Double(c) / totalMyPlays) / (Double(libGenres[g] ?? 1) / Double(totalTracks)))
            let gain = Double(c) * lift
            return gain > 0.15 * Double(c) ? (g, gain) : nil
        }.sorted { $0.1 > $1.1 }.prefix(6).map(\.0)

        // Decades
        var decadeCounts: [Int: Int] = [:]
        for (tid, cnt) in playTrackCounts {
            if let y = metaByID[tid]?.year, y >= 1900 {
                decadeCounts[(y / 10) * 10, default: 0] += cnt
            }
        }
        let dTotal = Double(max(1, decadeCounts.values.reduce(0, +)))
        let years = decadeCounts.sorted { $0.key < $1.key }
            .filter { Double($0.value) >= 0.04 * dTotal }
            .map { "\($0.key)s \(Int((100.0 * Double($0.value) / dTotal).rounded()))%" }

        // Skipped artists
        var skArt: [String: Int] = [:]
        var okArt: [String: Int] = [:]
        for e in roonSkips where e.outcome != .stopped {
            guard let a = e.artist, !a.isEmpty else { continue }
            if e.outcome == .skipped { skArt[a, default: 0] += 1 } else { okArt[a, default: 0] += 1 }
        }
        let skipped = skArt.sorted { $0.value > $1.value }
            .filter { $0.value >= 2 && $0.value > (okArt[$0.key] ?? 0) }
            .prefix(5).map(\.key)

        // Albums map for artwork in MacStatus / Webapp / iOS
        var albums: [String: String] = [:]
        for name in Set(latelyNames + favNames) {
            let a = TrackIdentity.normalisedPrimaryArtist(name)
            if let topAlb = artistAlbumPlays[a]?.max(by: { $0.value < $1.value })?.key {
                albums[name] = topAlb
            }
        }

        return ProfileSummary(lately: latelyNames, favourites: favNames, finds: finds,
                              genres: genres, years: years, skipped: skipped, albums: albums)
    }

    public static func profilePromptText(_ p: ProfileSummary) -> String {
        var lines: [String] = []
        if !p.lately.isEmpty { lines.append("- Artists on repeat lately: \(p.lately.joined(separator: ", "))") }
        if !p.favourites.isEmpty { lines.append("- Favourites of the past years: \(p.favourites.joined(separator: ", "))") }
        if !p.finds.isEmpty { lines.append("- Recent finds they kept playing: \(p.finds.joined(separator: ", "))") }
        if !p.genres.isEmpty { lines.append("- Genres they play more than average: \(p.genres.joined(separator: ", "))") }
        if !p.years.isEmpty { lines.append("- What they play, by decade: \(p.years.joined(separator: ", "))") }
        if !p.skipped.isEmpty { lines.append("- Artists they tend to skip: \(p.skipped.joined(separator: ", "))") }
        guard !lines.isEmpty else { return "" }
        return "About this listener, learned from what they really play. The request comes first; use this to choose " +
               "between tracks that fit it equally well. Do not simply pick these artists: look for what someone who " +
               "loves them would love.\n" + lines.joined(separator: "\n")
    }

    // Marsaglia-Tsang Gamma sampler → Beta(alpha, beta)
    private static func sampleGamma(shape: Double, rng: inout SplitMix64RNG) -> Double {
        let a = max(shape, 1e-3)
        if a < 1.0 {
            let u = max(rng.nextDouble(), 1e-12)
            return sampleGamma(shape: a + 1.0, rng: &rng) * pow(u, 1.0 / a)
        }
        let d = a - 1.0 / 3.0
        let c = 1.0 / (9.0 * d).squareRoot()
        for _ in 0..<200 {
            let x = rng.nextGaussian()
            let v = pow(1.0 + c * x, 3.0)
            if v <= 0 { continue }
            let u = rng.nextDouble()
            if u < 1.0 - 0.0331 * pow(x, 4.0) { return d * v }
            if log(max(u, 1e-12)) < 0.5 * x * x + d * (1.0 - v + log(v)) { return d * v }
        }
        return a
    }

    private static func sampleBeta(alpha: Double, beta: Double, rng: inout SplitMix64RNG) -> Double {
        let x = sampleGamma(shape: alpha, rng: &rng)
        let y = sampleGamma(shape: beta, rng: &rng)
        return x / max(x + y, 1e-12)
    }
}
