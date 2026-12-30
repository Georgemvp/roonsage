import AudioAnalysis
import Foundation

/// Checks the numbers in an AI-written year story against the listening stats it was written from.
///
/// The model gets every figure right and still says something untrue by pairing them wrongly: "Pop/Rock dominated with
/// 3736 plays and 4706 tracks" put the tracks of the whole year behind one genre. So a sentence that names a genre,
/// artist or song may only carry that name's own play count, and a sentence that names none only the totals.
enum YearStoryGuard {

    static func apply(_ story: YearStory, input: YearStoryInput, dutch: Bool) -> YearStory {
        let names = Names(input)
        let paragraphs = story.paragraphs.compactMap { names.keepTrueSentences($0) }
        return YearStory(
            persona: names.keepTrueSentences(story.persona) ?? (dutch ? "Muziekliefhebber" : "Music lover"),
            headline: names.keepTrueSentences(story.headline) ?? plainHeadline(input, dutch: dutch),
            paragraphs: paragraphs.isEmpty ? [plainParagraph(input, dutch: dutch)] : paragraphs,
            highlight: names.keepTrueSentences(story.highlight) ?? plainHighlight(input, dutch: dutch),
            // With no paragraph of the model left, the text is ours.
            source: paragraphs.isEmpty ? "RoonSage" : story.source
        )
    }

    // MARK: - What we say when the model's own line was wrong

    private static func plainHeadline(_ input: YearStoryInput, dutch: Bool) -> String {
        guard let artist = input.topArtists.first?.name else { return dutch ? "Jouw \(input.year) in muziek" : "Your \(input.year) in music" }
        return dutch ? "\(input.year) draaide om \(artist)" : "\(input.year) was all about \(artist)"
    }

    private static func plainParagraph(_ input: YearStoryInput, dutch: Bool) -> String {
        let total = dutch
            ? "Je luisterde \(input.totalPlays) keer naar een nummer, van \(input.distinctArtists) artiesten."
            : "You played \(input.totalPlays) songs by \(input.distinctArtists) artists."
        guard let top = input.topArtists.first else { return total }
        return total + (dutch ? " \(top.name) hoorde je het vaakst: \(top.plays) keer." : " You heard \(top.name) most: \(top.plays) times.")
    }

    private static func plainHighlight(_ input: YearStoryInput, dutch: Bool) -> String {
        dutch ? "Je langste reeks: \(input.longestStreak) dagen achter elkaar muziek." : "Your longest streak: \(input.longestStreak) days of music in a row."
    }

    // MARK: - The check

    private struct Names {
        /// Every name from the stats, longest first, with the counts that belong to it.
        private let known: [(name: String, counts: Set<Int>)]
        private let totals: Set<Int>
        private let always: Set<Int>
        /// Names are swapped for characters from Unicode's private area while checking, so digits ("99 Luftballons") and
        /// full stops ("Dr. Dre") inside a name count for nothing.
        private static let firstMark: UInt32 = 0xE000

        init(_ input: YearStoryInput) {
            var counts: [String: Set<Int>] = [:]
            func add(_ name: String, _ plays: Int) {
                let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if clean.count > 1 { counts[clean, default: []].insert(plays) }
            }
            for item in input.topGenres { add(item.name, item.plays) }
            for item in input.topArtists {
                add(item.name, item.plays)
                add(TrackIdentity.primaryArtist(item.name), item.plays)
            }
            for item in input.topTracks {
                add(item.title, item.plays)
                add(item.artist, item.plays)
                add(TrackIdentity.primaryArtist(item.artist), item.plays)
            }
            known = counts.map { (name: $0.key, counts: $0.value) }
                .sorted { ($0.name.count, $0.name) > ($1.name.count, $1.name) }
            var all: Set<Int> = [input.totalPlays, input.hours, input.distinctArtists, input.distinctTracks,
                                 input.longestStreak, input.peakHour, 0]
            if let day = input.biggestDay {
                all.insert(day.count)
                all.formUnion(day.date.split(separator: "-").compactMap { Int($0) })
            }
            totals = all
            always = [input.year, 1]
        }

        /// The text without the sentences whose numbers belong to something else; nil when nothing is left.
        func keepTrueSentences(_ text: String) -> String? {
            var masked = text
            for (index, entry) in known.enumerated() {
                guard let mark = Unicode.Scalar(Self.firstMark + UInt32(index)) else { continue }
                let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: entry.name) + "(?![\\p{L}\\p{N}])"
                masked = masked.replacingOccurrences(of: pattern, with: String(Character(mark)),
                                                     options: [.regularExpression, .caseInsensitive])
            }
            let kept = Self.sentences(masked).filter(isTrue)
            guard !kept.isEmpty else { return nil }
            // The name as the stats spell it goes back in.
            return kept.joined(separator: " ").unicodeScalars.reduce(into: "") { out, scalar in
                if let entry = entry(for: scalar) { out += entry.name } else { out.unicodeScalars.append(scalar) }
            }
        }

        private func entry(for scalar: Unicode.Scalar) -> (name: String, counts: Set<Int>)? {
            guard scalar.value >= Self.firstMark, scalar.value < Self.firstMark + UInt32(known.count) else { return nil }
            return known[Int(scalar.value - Self.firstMark)]
        }

        private func isTrue(_ sentence: String) -> Bool {
            let named = sentence.unicodeScalars.compactMap(entry(for:))
            let allowed = named.isEmpty ? totals : named.reduce(into: Set<Int>()) { $0.formUnion($1.counts) }
            return Self.numbers(sentence).allSatisfy { allowed.contains($0) || always.contains($0) }
        }

        private static func sentences(_ text: String) -> [String] {
            text.replacingOccurrences(of: "(?<=[.!?])\\s+(?=[\\p{Lu}\\x{E000}-\\x{F8FF}])", with: "\n", options: .regularExpression)
                .split(separator: "\n").map(String.init)
        }

        /// "8.465" and "8,465" are one number; "10:00" is two.
        private static func numbers(_ text: String) -> [Int] {
            var out: [Int] = []
            var rest = text[...]
            while let range = rest.range(of: "[0-9]+([.,][0-9]{3})*", options: .regularExpression) {
                out.append(Int(rest[range].filter(\.isNumber)) ?? -1)
                rest = rest[range.upperBound...]
            }
            return out
        }
    }
}
