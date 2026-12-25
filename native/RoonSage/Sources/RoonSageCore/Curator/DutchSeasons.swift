import AudioAnalysis
import Foundation

/// Dutch seasonal calendar & occasion context (port of `mediasage-roon/backend/seasons.py`).
public enum DutchSeasons {

    public struct DayDate: Comparable, Sendable, Equatable {
        public let year: Int
        public let month: Int
        public let day: Int

        public init(year: Int, month: Int, day: Int) {
            self.year = year; self.month = month; self.day = day
        }

        public init(from date: Date, timeZone: TimeZone = TimeZone(identifier: "Europe/Amsterdam") ?? .current) {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = timeZone
            let comps = cal.dateComponents([.year, .month, .day], from: date)
            self.year = comps.year ?? 2026
            self.month = comps.month ?? 1
            self.day = comps.day ?? 1
        }

        public var asDate: Date {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(secondsFromGMT: 0)!
            return cal.date(from: DateComponents(year: year, month: month, day: day)) ?? Date()
        }

        public func addingDays(_ days: Int) -> DayDate {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(secondsFromGMT: 0)!
            let d = cal.date(byAdding: .day, value: days, to: asDate) ?? asDate
            return DayDate(from: d, timeZone: TimeZone(secondsFromGMT: 0)!)
        }

        public func daysUntil(_ other: DayDate) -> Int {
            let secs = other.asDate.timeIntervalSince(asDate)
            return Int((secs / 86_400.0).rounded())
        }

        public var isoString: String {
            String(format: "%04d-%02d-%02d", year, month, day)
        }

        public static func < (lhs: DayDate, rhs: DayDate) -> Bool {
            (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
        }
    }

    public struct Moment: Sendable, Equatable {
        public let name: String
        public let start: DayDate
        public let end: DayDate
        public let day: DayDate?
        public let keywords: [String]
        public let vibe: String

        public func describe(relativeTo today: DayDate) -> String {
            guard let day else { return name }
            let delta = today.daysUntil(day)
            if delta > 1 { return "\(name) (in \(delta) days)" }
            if delta == 1 { return "\(name) (tomorrow)" }
            if delta == 0 { return "\(name) (today)" }
            return "\(name) (just past)"
        }
    }

    public static let christmasWords = [
        "christmas", "xmas", "kerst", "noel", "noël", "santa", "sleigh", "jingle", "mistletoe",
        "holly", "holiday", "silent night", "white christmas", "navidad", "weihnacht",
    ]
    public static let winterWords = ["winter", "snow", "december", "frost", "fireplace", "sneeuw"]

    /// Anonymous Gregorian algorithm for Easter Sunday.
    public static func easter(year: Int) -> DayDate {
        let a = year % 19
        let b = year / 100
        let c = year % 100
        let d = b / 4
        let e = b % 4
        let f = (b + 8) / 25
        let g = (b - f + 1) / 3
        let h = (19 * a + b - d - g + 15) % 30
        let i = c / 4
        let k = c % 4
        let m = (32 + 2 * e + 2 * i - h - k) % 7
        let n = (a + 11 * h + 22 * m) / 451
        let month = (h + m - 7 * n + 114) / 31
        let day = (h + m - 7 * n + 114) % 31 + 1
        return DayDate(year: year, month: month, day: day)
    }

    public static func moments(year: Int) -> [Moment] {
        var out: [Moment] = []
        for y in [year - 1, year, year + 1] {
            let sint = DayDate(year: y, month: 12, day: 5)
            out.append(Moment(name: "Sinterklaas (Dutch St Nicholas' eve)",
                              start: DayDate(year: y, month: 11, day: 15), end: sint, day: sint,
                              keywords: ["sinterklaas", "sint nicolaas"], vibe: "playful, family, cosy"))
            let xmas = DayDate(year: y, month: 12, day: 25)
            out.append(Moment(name: "Christmas",
                              start: DayDate(year: y, month: 12, day: 1),
                              end: DayDate(year: y, month: 12, day: 26), day: xmas,
                              keywords: christmasWords, vibe: "festive, warm, nostalgic, candlelit"))
            let nye = DayDate(year: y, month: 12, day: 31)
            out.append(Moment(name: "New Year's Eve",
                              start: DayDate(year: y, month: 12, day: 27),
                              end: DayDate(year: y + 1, month: 1, day: 1), day: nye,
                              keywords: ["new year", "auld lang syne", "oud en nieuw", "happy new"],
                              vibe: "looking back, celebrating, the countdown"))
            out.append(Moment(name: "the start of a new year",
                              start: DayDate(year: y, month: 1, day: 2),
                              end: DayDate(year: y, month: 1, day: 31), day: nil,
                              keywords: ["new year", "january"],
                              vibe: "fresh start, hopeful, clear-headed, a bit of January blues"))
            let val = DayDate(year: y, month: 2, day: 14)
            out.append(Moment(name: "Valentine's Day",
                              start: DayDate(year: y, month: 2, day: 8), end: val, day: val,
                              keywords: ["valentine"], vibe: "romantic"))
            let e = easter(year: y)
            let carnival = e.addingDays(-49)
            out.append(Moment(name: "carnival (Dutch south)",
                              start: carnival.addingDays(-1), end: carnival.addingDays(2), day: carnival,
                              keywords: ["carnaval", "carnival"], vibe: "party, brass, sing-along"))
            out.append(Moment(name: "Easter",
                              start: e.addingDays(-3), end: e.addingDays(1), day: e,
                              keywords: ["easter", "pasen", "resurrection"], vibe: "spring, light, renewal"))
            // King's Day moves to Saturday April 26 if April 27 falls on Sunday
            let april27 = DayDate(year: y, month: 4, day: 27)
            let wd = Dayparts.mondayZeroWeekday(april27.asDate, timeZone: TimeZone(secondsFromGMT: 0)!)
            let kings = (wd == 6) ? DayDate(year: y, month: 4, day: 26) : april27
            out.append(Moment(name: "King's Day (Dutch national party, orange)",
                              start: kings.addingDays(-1), end: kings, day: kings,
                              keywords: ["oranje", "orange"], vibe: "outdoor party, Dutch sing-along"))
            let lib = DayDate(year: y, month: 5, day: 5)
            out.append(Moment(name: "Liberation Day (Netherlands)",
                              start: lib, end: lib, day: lib,
                              keywords: ["freedom", "vrijheid", "liberation"], vibe: "freedom, festival"))
            out.append(Moment(name: "the summer holidays",
                              start: DayDate(year: y, month: 7, day: 10),
                              end: DayDate(year: y, month: 8, day: 31), day: nil,
                              keywords: ["summer", "zomer", "beach"], vibe: "carefree, sunny, travel"))
            let hall = DayDate(year: y, month: 10, day: 31)
            out.append(Moment(name: "Halloween",
                              start: DayDate(year: y, month: 10, day: 25), end: hall, day: hall,
                              keywords: ["halloween", "ghost", "witch", "spooky"], vibe: "playfully dark"))
        }
        return out
    }

    public static func season(for day: DayDate) -> (en: String, nl: String, feel: String) {
        switch day.month {
        case 12, 1, 2: return ("winter", "winter", "dark early evenings, cold, indoor and cosy")
        case 3, 4, 5: return ("spring", "lente", "lighter days, blossoming, fresh")
        case 6, 7, 8: return ("summer", "zomer", "long light evenings, warm, outdoors")
        default: return ("autumn", "herfst", "rain and wind, falling leaves, getting darker, mellow")
        }
    }

    public static func currentMoments(for day: DayDate) -> [Moment] {
        moments(year: day.year)
            .filter { $0.start <= day && day <= $0.end }
            .sorted { abs(day.daysUntil($0.day ?? day)) < abs(day.daysUntil($1.day ?? day)) }
    }

    public static func context(for day: DayDate, mode: String) -> String {
        guard mode == "subtle" || mode == "strong" else { return "" }
        let s = season(for: day)
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "EEEE d MMMM yyyy"
        var lines = ["Date: \(df.string(from: day.asDate)): \(s.en) in the Netherlands (\(s.feel))."]
        let now = currentMoments(for: day)
        if !now.isEmpty {
            lines.append("Around now: " + now.map { "\($0.describe(relativeTo: day)) - \($0.vibe)" }.joined(separator: "; ") + ".")
        }
        if mode == "subtle" {
            lines.append("Let the time of year colour the selection subtly where it fits the request. Do not turn it into a holiday playlist: at most two or three clearly seasonal tracks, and only if they suit the request.")
        } else {
            lines.append("Lean into the time of year: seasonal and holiday tracks from the library are welcome (up to about a third of the playlist) as long as they suit the mood of the request.")
        }
        return lines.joined(separator: " ")
    }

    public static func describeNL(for day: DayDate = DayDate(from: Date())) -> [String: Any] {
        [
            "datum": day.isoString,
            "seizoen": season(for: day).nl,
            "momenten": currentMoments(for: day).map { $0.describe(relativeTo: day) },
        ]
    }

    public static func keywords(for day: DayDate) -> [String] {
        var words: [String] = []
        for m in currentMoments(for: day) { words.append(contentsOf: m.keywords) }
        if season(for: day).en == "winter" { words.append(contentsOf: winterWords) }
        var seen: Set<String> = []
        return words.map { $0.lowercased() }.filter { seen.insert($0).inserted }
    }

    public static func keywordTracks(
        pool: [UnifiedTrackMeta], day: DayDate, mode: String, seed: UInt64? = nil
    ) -> [UnifiedTrackMeta] {
        let limit = mode == "strong" ? 200 : (mode == "subtle" ? 40 : 0)
        let kws = keywords(for: day)
        guard limit > 0, !kws.isEmpty else { return [] }
        let escaped = kws.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        guard let regex = try? NSRegularExpression(pattern: "\\b(?:\(escaped))\\b", options: [.caseInsensitive]) else {
            return []
        }
        var hits = pool.filter { t in
            let text = "\(t.title) \(t.album)"
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            return regex.firstMatch(in: text, range: range) != nil
        }
        guard hits.count > limit else { return hits }
        var rng = SplitMix64RNG(seed: seed ?? UInt64.random(in: 1...UInt64.max))
        for i in stride(from: hits.count - 1, through: 1, by: -1) {
            let j = rng.nextInt(upperBound: i + 1)
            hits.swapAt(i, j)
        }
        return Array(hits.prefix(limit))
    }
}
