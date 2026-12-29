import Foundation

/// Keeps seasonal holiday/Christmas music out of mixes and sonic search outside the configured season
/// (default Nov 15 – Jan 6), unless the user explicitly asks for holiday music.
public enum HolidayFilter: Sendable {
    public static let enabledKey = "holiday_filter_enabled"
    public static let startKey = "holiday_start_mmdd"
    public static let endKey = "holiday_end_mmdd"

    public static var isEnabled: Bool {
        get {
            guard UserDefaults.standard.object(forKey: enabledKey) != nil else { return true }
            return UserDefaults.standard.bool(forKey: enabledKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    public static var startMMDD: String {
        get {
            let v = UserDefaults.standard.string(forKey: startKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return Self.parseMMDD(v) != nil ? v : "11-15"
        }
        set {
            if Self.parseMMDD(newValue) != nil { UserDefaults.standard.set(newValue, forKey: startKey) }
        }
    }

    public static var endMMDD: String {
        get {
            let v = UserDefaults.standard.string(forKey: endKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return Self.parseMMDD(v) != nil ? v : "01-06"
        }
        set {
            if Self.parseMMDD(newValue) != nil { UserDefaults.standard.set(newValue, forKey: endKey) }
        }
    }

    public static func parseMMDD(_ str: String) -> Int? {
        let parts = str.split(separator: "-")
        guard parts.count == 2, let m = Int(parts[0]), let d = Int(parts[1]),
              (1...12).contains(m), (1...31).contains(d) else { return nil }
        return m * 100 + d
    }

    public static func isInSeason(
        date: Date = Date(),
        start: String? = nil,
        end: String? = nil,
        timeZone: TimeZone = .current
    ) -> Bool {
        let s = parseMMDD(start ?? startMMDD) ?? 1115
        let e = parseMMDD(end ?? endMMDD) ?? 106
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let comp = cal.dateComponents([.month, .day], from: date)
        let cur = (comp.month ?? 1) * 100 + (comp.day ?? 1)
        if s <= e {
            return cur >= s && cur <= e
        }
        // Wrap-around window (e.g. Nov 15 -> Jan 6)
        return cur >= s || cur <= e
    }

    private static let promptWords = [
        "christmas", "kerst", "xmas", "x-mas", "holiday", "feestdagen", "sinterklaas",
        "jingle", "carol", "noel", "noël", "winter wonderland", "advent", "santa",
    ]

    public static func promptAsksForHoliday(_ prompt: String?) -> Bool {
        guard let p = prompt?.lowercased(), !p.isEmpty else { return false }
        return promptWords.contains { p.contains($0) }
    }

    private static let holidayGenres: Set<String> = [
        "christmas", "holiday", "holidays", "kerst", "kerstmuziek", "xmas", "seasonal", "carols",
    ]

    private static let titleKeywords = [
        "christmas", "kerstmis", "kerstfeest", "kerstlied", "kerstboom",
        "jingle bells", "silent night", "stille nacht", "santa claus",
        "rudolph", "feliz navidad", "xmas", "we wish you a merry",
        "frosty the snowman", "white christmas", "all i want for christmas",
        "last christmas", "o holy night", "deck the halls", "sleigh ride",
        "silver bells", "winter wonderland", "happy xmas", "o dennenboom",
    ]

    public static func looksLikeHoliday(title: String, album: String?, genres: [String]) -> Bool {
        if genres.contains(where: { g in
            let low = g.lowercased()
            return holidayGenres.contains(low) || low.contains("christmas") || low.contains("kerst")
        }) {
            return true
        }
        let hay = "\(title) \(album ?? "")".lowercased()
        return titleKeywords.contains { hay.contains($0) }
    }
}
