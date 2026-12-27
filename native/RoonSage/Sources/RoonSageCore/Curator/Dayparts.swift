import Foundation

/// Context-aware dayparts for Dutch week rhythms ("Dagdeelmix").
/// Port of `mediasage-roon/backend/dayparts.py`.
public enum Dayparts {

    public struct Definition: Sendable, Codable {
        public let name: String
        public let startHour: Int
        public let endHour: Int
        public let englishLabel: String
    }

    public static let defaultTitle = "Dagdeelmix"
    public static let runHours = [5, 11, 17, 23]

    public static let definitions: [String: Definition] = [
        "ochtend": Definition(name: "ochtend", startHour: 6, endHour: 12, englishLabel: "morning"),
        "middag": Definition(name: "middag", startHour: 12, endHour: 18, englishLabel: "afternoon"),
        "avond": Definition(name: "avond", startHour: 18, endHour: 24, englishLabel: "evening"),
        "nacht": Definition(name: "nacht", startHour: 0, endHour: 6, englishLabel: "night"),
    ]

    public static let dayNamesNL = ["maandag", "dinsdag", "woensdag", "donderdag", "vrijdag", "zaterdag", "zondag"]
    public static let dayNamesEN = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

    private static let vibes: [String: String] = [
        "monday|ochtend": "Monday morning: easing into the week, coffee, gentle but motivating",
        "weekday|ochtend": "a weekday morning: waking up, breakfast and commute, getting going, positive energy",
        "weekday|middag": "a weekday afternoon: working and focusing, steady unobtrusive energy, beating the afternoon dip",
        "weekday|avond": "a weekday evening: home from work, cooking and dinner, unwinding",
        "weekday|nacht": "a weeknight late: winding down before sleep, quiet and soft",
        "friday|middag": "Friday afternoon: the week is almost over, lighter and more upbeat",
        "friday|avond": "Friday evening: the weekend starts, drinks and dinner with friends, festive and upbeat",
        "friday|nacht": "Friday night late: after the drinks, late-night grooves, still a bit of a party",
        "saturday|ochtend": "Saturday morning: sleeping in, slow coffee, the newspaper, lazy and sunny",
        "saturday|middag": "Saturday afternoon: errands, the market, chores with good music, outdoors, upbeat but relaxed",
        "saturday|avond": "Saturday evening: going out or friends over, the most energetic evening of the week",
        "saturday|nacht": "Saturday night late: dancing on or the after-party wind-down, nocturnal",
        "sunday|ochtend": "Sunday morning: calm and unhurried, brunch, acoustic and soulful",
        "sunday|middag": "Sunday afternoon: mellow, a walk, reading on the couch, lounge",
        "sunday|avond": "Sunday evening: winding down the weekend, reflective, getting ready for Monday",
        "sunday|nacht": "Sunday night: quiet and introspective, soft and sleepy",
    ]

    /// Converts Foundation weekday (1 = Sun ... 7 = Sat) to ISO 0 = Mon ... 6 = Sun.
    public static func mondayZeroWeekday(_ date: Date, timeZone: TimeZone = .current) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let wd = cal.component(.weekday, from: date)
        return (wd + 5) % 7
    }

    public static func kind(weekday: Int) -> String {
        switch weekday {
        case 0: return "monday"
        case 4: return "friday"
        case 5: return "saturday"
        case 6: return "sunday"
        default: return "weekday"
        }
    }

    public static func vibe(weekday: Int, daypart: String) -> String {
        vibes["\(kind(weekday: weekday))|\(daypart)"] ?? vibes["weekday|\(daypart)"] ?? ""
    }

    public static func labelNL(weekday: Int, daypart: String) -> String {
        let clamped = ((weekday % 7) + 7) % 7
        return "\(dayNamesNL[clamped])\(daypart)"
    }

    public static func labelEN(weekday: Int, daypart: String) -> String {
        let clamped = ((weekday % 7) + 7) % 7
        let dp = definitions[daypart]?.englishLabel ?? daypart
        return "\(dayNamesEN[clamped]) \(dp)"
    }

    public static func context(weekday: Int?, daypart: String?) -> String {
        guard let weekday, let daypart, let def = definitions[daypart] else { return "" }
        let clamped = ((weekday % 7) + 7) % 7
        let start = String(format: "%02d:00", def.startHour)
        let end = String(format: "%02d:00", def.endHour)
        return "This playlist is for \(dayNamesEN[clamped]) \(def.englishLabel) (\(start)-\(end)): " +
               "\(vibe(weekday: clamped, daypart: daypart)). Choose music that fits that moment as well as the request."
    }

    /// `(weekday, daypart)` for a timestamp. Night hours (`00:00–05:59`) belong to the evening before.
    public static func at(
        _ date: Date,
        timeZone: TimeZone = .current
    ) -> (weekday: Int, daypart: String) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let hour = cal.component(.hour, from: date)
        var wd = mondayZeroWeekday(date, timeZone: timeZone)
        let dp: String
        if hour < 6 {
            dp = "nacht"
            wd = (wd + 6) % 7
        } else if hour < 12 {
            dp = "ochtend"
        } else if hour < 18 {
            dp = "middag"
        } else {
            dp = "avond"
        }
        return (wd, dp)
    }

    /// Coming daypart (the one starting within the next 90 minutes, else the current one).
    public static func coming(
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> (weekday: Int, daypart: String) {
        at(now.addingTimeInterval(90 * 60), timeZone: timeZone)
    }

    public static func promptFor(taste: String = "") -> String {
        let base = "Muziek die past bij het dagdeel: de dag, het tijdstip, het seizoen en het weer."
        let trimmed = taste.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? base : "\(base) \(trimmed)"
    }

    public static func nextDate(
        matchingWeekday weekday: Int,
        from today: Date = Date(),
        timeZone: TimeZone = .current
    ) -> Date {
        let currentWD = mondayZeroWeekday(today, timeZone: timeZone)
        let delta = ((weekday - currentWD) % 7 + 7) % 7
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal.date(byAdding: .day, value: delta, to: today) ?? today
    }
}
