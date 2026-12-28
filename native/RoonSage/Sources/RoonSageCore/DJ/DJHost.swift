import Foundation
import GRDB

/// Says one line about the song that plays. Everything in it comes from this library: when the song first came out, how
/// often it was heard, how much of the artist is here and how it follows the song before it. The idea of a host between
/// the songs comes from SUB/WAVE (github.com/perminder-klair/subwave, MIT).
public actor DJHost {

    public enum Style: String, Sendable, CaseIterable {
        /// The facts themselves, without AI.
        case facts
        case warm, expert, night
    }

    /// What is known, each as a sentence that can stand on its own. The most telling comes first.
    struct Facts: Sendable, Equatable {
        var sentences: [String] = []
        /// Names that may appear in a line besides what the sentences hold.
        var names: [String] = []
    }

    public struct Line: Sendable, Equatable {
        public let text: String
        public let ai: Bool
    }

    typealias Ask = @Sendable (_ system: String, _ user: String) async -> String?
    private let ask: Ask
    private var lines: [String: Line] = [:]
    private var asking: [String: Task<Line?, Never>] = [:]

    init(ask: @escaping Ask = DJHost.askLLM) { self.ask = ask }

    static let askLLM: Ask = { system, user in
        let config = LLMConfigStore.load()
        guard config.provider == .ollama || !config.apiKey.isEmpty else { return nil }
        return try? await LLMClient.shared.complete(system: system, user: user, config: config, temperature: 0.8, maxTokens: 1200, purpose: .host)
    }

    func line(for track: UnifiedTrackMeta, after previous: UnifiedTrackMeta?, style: Style, dutch: Bool,
              database: DatabaseManager, now: Date = Date()) async -> Line? {
        let day = Int(now.timeIntervalSince1970 / 86_400)
        let key = [track.id, previous?.id ?? "", style.rawValue, dutch ? "nl" : "en", String(day)].joined(separator: "|")
        if let known = lines[key] { return known }
        if let running = asking[key] { return await running.value }
        let ask = self.ask
        let task = Task<Line?, Never> {
            let heard = await database.timesHeard(track, before: now.addingTimeInterval(-3600))
            let owned = await database.trackCount(artist: track.artist)
            let facts = Self.facts(track, after: previous, plays: heard.count, last: heard.last, ownedByArtist: owned, dutch: dutch, now: now)
            guard !facts.sentences.isEmpty else { return nil }
            if style != .facts {
                let prompt = Self.prompt(facts, track: track, style: style, dutch: dutch)
                if let said = await ask(prompt.system, prompt.user).map(Self.tidy), Self.isTrue(said, to: facts) {
                    return Line(text: said, ai: true)
                }
            }
            return Line(text: facts.sentences.prefix(2).joined(separator: " "), ai: false)
        }
        asking[key] = task
        let line = await task.value
        asking[key] = nil
        if lines.count > 500 { lines.removeAll() }
        lines[key] = line
        return line
    }

    // MARK: - Facts

    static func facts(_ t: UnifiedTrackMeta, after previous: UnifiedTrackMeta?, plays: Int, last: Date?, ownedByArtist: Int,
                      dutch nl: Bool, now: Date) -> Facts {
        var strong: [String] = [], plain: [String] = []
        let calendar = Calendar.current
        // On a collection the year may be that of the collection, and then the line would be wrong.
        if let year = t.year, !OriginalYears.isCollection(t.album), !OriginalYears.looksReissued(t.album), (1902...calendar.component(.year, from: now)).contains(year) {
            let age = calendar.component(.year, from: now) - year
            if age >= 10, age % 5 == 0 {
                strong.append(nl ? "Deze muziek uit \(year) bestaat dit jaar \(age) jaar." : "This music from \(year) turns \(age) this year.")
            } else {
                plain.append(nl ? "Deze muziek komt uit \(year)." : "This music is from \(year).")
            }
        }
        if plays == 0 {
            strong.append(nl ? "Voor zover RoonSage weet, hoor je dit voor het eerst." : "As far as RoonSage knows, you are hearing this for the first time.")
        } else if let last {
            let days = max(0, Int(now.timeIntervalSince(last) / 86_400))
            let ago = Self.ago(days: days, dutch: nl)
            let times = nl ? (plays == 1 ? "één keer" : "\(plays) keer") : (plays == 1 ? "once" : "\(plays) times")
            let sentence = nl ? "Je hoorde dit al \(times), voor het laatst \(ago)." : "You have heard this \(times) before, last \(ago)."
            if days >= 180 || plays >= 20 { strong.append(sentence) } else { plain.append(sentence) }
        }
        if ownedByArtist >= 2, !t.artist.isEmpty {
            plain.append(nl ? "In je bibliotheek staan \(ownedByArtist) nummers van \(t.artist)." : "Your library holds \(ownedByArtist) songs by \(t.artist).")
        }
        if let previous, previous.id != t.id {
            let fit = MixFit(from: previous, to: t)
            if let change = fit.tempoChange.map({ Int($0.rounded()) }), let key = fit.key {
                let same = key == "same"
                if abs(change) <= 2, key != "far" {
                    plain.append(nl ? "Het houdt het tempo van het vorige nummer vast\(same ? ", in dezelfde toonsoort" : "")."
                        : "It keeps the tempo of the song before\(same ? ", in the same key" : "").")
                } else if abs(change) >= 15 {
                    plain.append(nl ? "Het tempo gaat \(abs(change)) slagen per minuut \(change > 0 ? "omhoog" : "omlaag")."
                        : "The tempo goes \(change > 0 ? "up" : "down") by \(abs(change)) beats per minute.")
                }
            }
        }
        return Facts(sentences: strong + plain, names: [t.title, t.artist, t.album, previous?.title ?? "", previous?.artist ?? "", "RoonSage"])
    }

    static func ago(days: Int, dutch nl: Bool) -> String {
        switch days {
        case 0: nl ? "vandaag" : "today"
        case 1: nl ? "gisteren" : "yesterday"
        case 2..<14: nl ? "\(days) dagen geleden" : "\(days) days ago"
        case 14..<60: nl ? "\(days / 7) weken geleden" : "\(days / 7) weeks ago"
        case 60..<730: nl ? "\(days / 30) maanden geleden" : "\(days / 30) months ago"
        default: nl ? "\(days / 365) jaar geleden" : "\(days / 365) years ago"
        }
    }

    // MARK: - Words

    static func prompt(_ facts: Facts, track: UnifiedTrackMeta, style: Style, dutch: Bool) -> (system: String, user: String) {
        let voice = switch style {
        case .facts: ""
        case .warm: "Warm and personal, like a friend who picked this song for the listener."
        case .expert: "Dry and precise, like a record collector who never shows off."
        case .night: "Quiet and slow, like a presenter on late-night radio."
        }
        return ("""
            You are a radio host who says one short line at the start of a song. Voice: \(voice)
            Write in \(dutch ? "Dutch, and address the listener with \"je\"" : "English"). One sentence, at most 30 words. No greeting, no emoji, no quotation marks.
            Use only the facts you get. Never add anything you know about the song, the artist, its lyrics, its sound or its history.
            Write every number in digits, exactly as given. Leave out facts that do not help the line.
            """,
            "Song: \(track.title)\nArtist: \(track.artist)\nFacts:\n" + facts.sentences.map { "- \($0)" }.joined(separator: "\n"))
    }

    static func tidy(_ s: String) -> String {
        s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"“”„")))
    }

    /// Whether a line stays with the facts, as far as that can be checked: every number and every name in it has to be there.
    static func isTrue(_ line: String, to facts: Facts) -> Bool {
        guard (15...260).contains(line.count) else { return false }
        let source = (facts.sentences + facts.names).joined(separator: " ")
        func numbers(_ s: String) -> Set<String> { Set(s.split { !$0.isNumber }.map(String.init)) }
        guard numbers(line).isSubset(of: numbers(source)) else { return false }
        func words(_ s: String) -> [String] { s.split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let known = Set(words(source).map { $0.lowercased() })
        for sentence in line.split(whereSeparator: { ".!?:".contains($0) }) {
            // The first word has a capital anyway; "I" is no name.
            for word in words(String(sentence)).dropFirst() where word.first?.isUppercase == true && word.count > 1 {
                if !known.contains(word.lowercased()) { return false }
            }
        }
        return true
    }
}

extension DatabaseManager {
    /// How often a song was heard and when last, not counting what plays now.
    func timesHeard(_ t: UnifiedTrackMeta, before: Date) async -> (count: Int, last: Date?) {
        (try? await pool.read { db in
            let iso = ISO8601DateFormatter()
            let r = try Row.fetchOne(db, sql: """
                SELECT COUNT(*) AS n, MAX(played_at) AS last FROM listening_history
                WHERE artist = ? COLLATE NOCASE AND title = ? COLLATE NOCASE AND played_at < ?
                """, arguments: [t.artist, t.title, iso.string(from: before)])
            return (r?["n"] ?? 0, (r?["last"] as String?).flatMap { iso.date(from: $0) })
        }) ?? (0, nil)
    }

    func trackCount(artist: String) async -> Int {
        guard !artist.isEmpty else { return 0 }
        return (try? await pool.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(DISTINCT match_key) FROM tracks WHERE artist = ?", arguments: [artist]) ?? 0
        }) ?? 0
    }
}
