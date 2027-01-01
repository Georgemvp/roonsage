import AudioAnalysis
import Foundation

/// Deduplication of song versions, cross-playlist memory & artist variety penalties.
/// Port of `mediasage-roon/backend/variety.py`.
public enum VarietyEngine {

    public static let memoryDays: Double = 14
    public static let freshHours: Double = 36
    public static let artistPenaltyPerRun = 1.0
    public static let artistPenaltyMax = 4.0
    public static let artistOlderFactor = 0.6
    public static let longTitleWords = 3
    public static let instrumentalThreshold = 0.55

    private static let originalPattern = try! NSRegularExpression(
        pattern: "\\b(?:album|lp|original|studio) version\\b", options: [.caseInsensitive]
    )
    private static let decorationPattern = try! NSRegularExpression(
        pattern: "[(\\[{]([^)\\]}]*)[)\\]}]|\\s-\\s(.*)$"
    )
    private static let versionPattern = try! NSRegularExpression(
        pattern: "\\b(?:edit(?:ed)?|radio|single version|mono|re-?mix(?:ed)?|mix|demo|instrumental|karaoke|khz|\\d+ ?bit|score|re-?recorded|alternate|alt\\.|take|session|rehearsal|version|acoustic|unplugged|extended|dub|a cappella|reprise)\\b",
        options: [.caseInsensitive]
    )
    private static let remasterPattern = try! NSRegularExpression(
        pattern: "\\bre-?master", options: [.caseInsensitive]
    )
    private static let compilationPattern = try! NSRegularExpression(
        pattern: "^best\\b|\\b(?:greatest hits|best of|the very best|collection|essential|anthology|hits|gold|ultimate|singles|introduction to|definitive|platinum|number ones|no\\. 1s|love songs|ballads|soundtrack|compilation)\\b",
        options: [.caseInsensitive]
    )

    public struct RecentTrackRef: Sendable {
        public let trackID: String
        public let artist: String
        public let title: String
        public let runID: String
        public let scheduleID: String?
        public let hoursAgo: Double

        public init(trackID: String, artist: String, title: String, runID: String, scheduleID: String?, hoursAgo: Double) {
            self.trackID = trackID; self.artist = artist; self.title = title
            self.runID = runID; self.scheduleID = scheduleID; self.hoursAgo = hoursAgo
        }
    }

    public static func songKey(artist: String, title: String) -> String {
        computeSongKey(artist: artist, title: title)
    }

    /// The uncached definition; `TrackFacts` remembers its answer per library track.
    static func computeSongKey(artist: String, title: String) -> String {
        let range = NSRange(title.startIndex..<title.endIndex, in: title)
        let stripped = decorationPattern.stringByReplacingMatches(in: title, range: range, withTemplate: " ")
        let normTitle = TrackIdentity.normalise(stripped)
        let finalTitle = normTitle.isEmpty ? TrackIdentity.normalise(title) : normTitle
        return "\(TrackIdentity.normalisedPrimaryArtist(artist))|\(finalTitle)"
    }

    /// The same list with every song once: "Bad", "Bad (2012 Remaster)" and "Bad - Live" are one song. The first stays.
    public static func distinctSongs(_ tracks: [UnifiedTrackMeta]) -> [UnifiedTrackMeta] {
        var seen: Set<String> = []
        return tracks.filter { seen.insert(songKey(artist: $0.artist, title: $0.title)).inserted }
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)) != nil
    }

    private static func decoration(_ title: String) -> String {
        let range = NSRange(title.startIndex..<title.endIndex, in: title)
        let parts = decorationPattern.matches(in: title, range: range).compactMap { m -> String? in
            for grp in [1, 2] {
                let r = m.range(at: grp)
                if r.location != NSNotFound, let sr = Range(r, in: title) {
                    return String(title[sr])
                }
            }
            return nil
        }
        return parts.joined(separator: " ")
    }

    /// Lower cost = closer to the original album version.
    public static func versionCost(_ track: UnifiedTrackMeta) -> Double {
        let rawDeco = decoration(track.title)
        let deco = originalPattern.stringByReplacingMatches(
            in: rawDeco, range: NSRange(rawDeco.startIndex..<rawDeco.endIndex, in: rawDeco), withTemplate: ""
        )
        var cost = 0.0
        if matches(versionPattern, deco) {
            cost += 2.0
        } else if matches(remasterPattern, deco) {
            cost += 0.3
        }
        let albumIsComp = matches(compilationPattern, track.album)
        if albumIsComp {
            cost += 1.0
        } else if matches(versionPattern, track.album) {
            cost += 0.5
        }
        return cost + Double(track.year ?? 3000) / 10_000.0
    }

    /// Keeps one version per song (original album wins), inheriting max score and earliest year.
    public static func bestVersions(
        pool: [UnifiedTrackMeta], scores: inout [String: Double]
    ) -> (kept: [UnifiedTrackMeta], dropped: Int) {
        var groups: [String: [UnifiedTrackMeta]] = [:]
        var order: [String] = []
        for t in pool {
            let sk = TrackFacts.shared.songKey(t)
            if groups[sk] == nil { order.append(sk) }
            groups[sk, default: []].append(t)
        }
        var kept: [UnifiedTrackMeta] = []
        kept.reserveCapacity(groups.count)
        for sk in order {
            guard let versions = groups[sk], !versions.isEmpty else { continue }
            if versions.count == 1 {
                kept.append(versions[0])
                continue
            }
            var best = versions.min { versionCost($0) < versionCost($1) }!
            let topScore = versions.compactMap { scores[$0.id] }.max()
            if let topScore { scores[best.id] = topScore }
            if let minYear = versions.compactMap(\.year).min() { best.year = minYear }
            kept.append(best)
        }
        return (kept, pool.count - kept.count)
    }

    public static func songsToSkip(
        pool: [UnifiedTrackMeta],
        recent: [RecentTrackRef],
        scheduleID: String?,
        avoid: Set<String>,
        needed: Int,
        freshHours: Double = VarietyEngine.freshHours
    ) -> Set<String> {
        let today = recent.filter { $0.hoursAgo <= freshHours }
        let own = recent.filter { $0.scheduleID == scheduleID }
        var steps: [[RecentTrackRef]] = []
        if scheduleID != nil { steps.append(recent) }
        steps.append(today + own)
        steps.append(today)

        for list in steps {
            let skip = recentSongTrackIDs(pool: pool, recent: list).subtracting(avoid)
            if pool.count - avoid.count - skip.count >= needed {
                return skip
            }
        }
        return []
    }

    public static func recentSongTrackIDs(pool: [UnifiedTrackMeta], recent: [RecentTrackRef]) -> Set<String> {
        var songs: Set<String> = []
        var longTitles: Set<String> = []
        for r in recent {
            songs.insert(songKey(artist: r.artist, title: r.title))
            let stripped = r.title.replacingOccurrences(of: "[(\\[{].*?[)\\]}]", with: "", options: .regularExpression)
            if stripped.split(whereSeparator: \.isWhitespace).count >= longTitleWords {
                longTitles.insert(TrackIdentity.normalise(r.title))
            }
        }
        var out: Set<String> = []
        for t in pool {
            let sk = TrackFacts.shared.songKey(t)
            if songs.contains(sk) || longTitles.contains(TrackIdentity.normalise(t.title)) {
                out.insert(t.id)
            }
        }
        return out
    }

    /// All credited artists that appeared in runs within `withinHours`.
    public static func recentArtists(from recent: [RecentTrackRef], withinHours: Double = 24) -> Set<String> {
        var out: Set<String> = []
        for r in recent where r.hoursAgo <= withinHours {
            out.formUnion(TrackIdentity.creditedArtists(r.artist))
        }
        return out
    }

    public static func artistPenalties(
        pool: [UnifiedTrackMeta],
        recent: [RecentTrackRef],
        freshHours: Double = VarietyEngine.freshHours
    ) -> [String: Double] {
        var earliestPerRun: [String: Double] = [:]
        for r in recent {
            for a in TrackIdentity.creditedArtists(r.artist) {
                let key = "\(r.runID)|\(a)"
                earliestPerRun[key] = min(earliestPerRun[key] ?? .greatestFiniteMagnitude, r.hoursAgo)
            }
        }
        var perArtist: [String: Double] = [:]
        for (key, hrs) in earliestPerRun {
            if let sep = key.firstIndex(of: "|") {
                let a = String(key[key.index(after: sep)...])
                perArtist[a, default: 0] += (hrs <= freshHours) ? 1.0 : artistOlderFactor
            }
        }
        var out: [String: Double] = [:]
        for t in pool {
            let n = TrackFacts.shared.credited(t).compactMap { perArtist[$0] }.max() ?? 0
            if n > 0 {
                out[t.id] = -min(artistPenaltyMax, artistPenaltyPerRun * n)
            }
        }
        return out
    }

    public static func isInstrumental(_ track: UnifiedTrackMeta) -> Bool {
        if let val = track.attribute("instrumentalness"), val >= instrumentalThreshold {
            return true
        }
        return false
    }

    public static func wantsNoVocals(_ prompt: String) -> Bool {
        let lower = prompt.lowercased()
        return lower.contains("zonder zang") || lower.contains("instrumentaal")
            || lower.contains("instrumental") || lower.contains("no vocals")
    }
}
