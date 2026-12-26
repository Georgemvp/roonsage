import AudioAnalysis
import Foundation

// MARK: - The same album in another edition (pure — unit-tested in AlbumEditionTests)
//
// MusicBrainz names an album once ("Gaudi"); a library has whatever the shop or the ripper wrote ("Gaudi (Expanded
// Edition)", "Tales Of Mystery And Imagination - Edgar Allan Poe (1987 Remix)", "Everyday Life (Explicit)"). Compared
// letter by letter those are other albums, so albums you own came back as "missing from your collection".

public enum AlbumEdition {

    /// Words that name an edition of an album.
    private static let edition = regex(
        #"\b(deluxe|expanded|remaster(ed)?|anniversary|edition|reissue|explicit|clean|mono|stereo|bonus|special|legacy"#
            + #"|limited|digipak|soundtrack|motion picture|original (mix|version|score|recording)|score|flac|mp3|aac|\d+ ?bit"#
            + #"|khz|dsd\d*|vinyl|cd ?\d+|dis[ck] ?\d+|hi ?res|studio ?masters|version|ep|\d{4} (re)?mix)\b"#)
    /// Words that make it another recording, whatever stands next to them.
    private static let otherRecording = regex(
        #"\b(live|acoustic|demos?|instrumentals?|taylor|karaoke|unplugged|remixe[sd]|sessions?|orchestral|covers?|tribute)\b"#)
    /// The same behind a dash or colon, where a subtitle is more likely: every word has to belong to the edition.
    private static let looseEdition = regex(
        #"^((the|super|digital(ly)?|original|stereo|mono|\d+(st|nd|rd|th)?|anniversary|special|limited|expanded|deluxe|bonus) )*"#
            + #"(edition|version|remaster(ed)?|deluxe|expanded|reissue|ep|flac)( \d{4})?$"#)
    private static let trailingBracket = regex(#"\s*[(\[]([^()\[\]]*)[)\]]\s*$"#)
    private static let trailingDash = regex(#"\s*(?:\s[-–—]|:)\s+([^-–—:]+)$"#)
    private static let releaseCode = regex(#"^(?=.*\d)[a-z0-9]{10,}$"#)
    private static let year = regex(#"^\d{4}$"#)

    /// The title without the edition it is.
    public static func baseTitle(_ title: String, artist: String? = nil) -> String {
        var s = title.trimmingCharacters(in: .whitespaces)
        if let artist, !artist.isEmpty {
            // "Pink Floyd - 1975 Wish You Were Here": how rippers name their folders.
            var stripped = false
            while let r = s.range(of: "\(artist) - ", options: [.caseInsensitive, .anchored]), r.upperBound < s.endIndex {
                s.removeSubrange(r)
                stripped = true
            }
            if stripped, let r = s.range(of: #"^\d{4}\s+(?=\S)"#, options: .regularExpression) { s.removeSubrange(r) }
        }
        while true {
            if let (range, inner) = match(trailingBracket, s),
               matches(year, inner) || matches(releaseCode, inner) || (matches(edition, inner) && !matches(otherRecording, inner)) {
                s = String(s[..<range.lowerBound])
            } else if let (range, inner) = match(trailingDash, s), matches(looseEdition, inner) {
                s = String(s[..<range.lowerBound])
            } else { break }
        }
        // An album that is only called "Deluxe" keeps its name.
        return TrackIdentity.normalise(s).isEmpty ? title : s
    }

    /// "artist|title" as compared, without the edition. Two, because "Hootie & the Blowfish" is one name and "Simon &
    /// Garfunkel, Someone" is not: once with the whole artist and once with only the first name in the credit.
    public static func keys(artist: String, album: String) -> Set<String> {
        let title = withoutThe(TrackIdentity.normalise(baseTitle(album, artist: artist).replacingOccurrences(of: "&", with: " and ")))
        guard !title.isEmpty else { return [] }
        let names = Set([artistKey(artist), withoutThe(TrackIdentity.normalisedPrimaryArtist(artist))].filter { !$0.isEmpty })
        return Set(names.map { "\($0)|\(title)" })
    }

    /// The spelling one artist is compared by: "The Beatles" and "Beatles", "Hootie & the Blowfish" and "Hootie and the
    /// Blowfish". The whole name, so that "Mike & the Mechanics" is not "Mike".
    public static func artistKey(_ artist: String) -> String {
        withoutThe(TrackIdentity.normalise(artist.replacingOccurrences(of: "&", with: " and ")))
    }

    /// Whether `album` is in `owned`, in any edition. `owned` holds the keys of `keys(artist:album:)`, or plain
    /// lowercased "artist|album".
    public static func owns(_ owned: Set<String>, artist: String, album: String) -> Bool {
        let plain = "\(artist.lowercased().trimmingCharacters(in: .whitespaces))|\(album.lowercased().trimmingCharacters(in: .whitespaces))"
        return owned.contains(plain) || !owned.isDisjoint(with: keys(artist: artist, album: album))
    }

    /// Whether two titles of one artist are the same album.
    public static func same(_ a: String, _ b: String) -> Bool {
        let x = keys(artist: "x", album: a)
        return !x.isEmpty && x == keys(artist: "x", album: b)
    }

    // MARK: Helpers

    private static func withoutThe(_ s: String) -> String { s.hasPrefix("the ") ? String(s.dropFirst(4)) : s }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static func matches(_ r: NSRegularExpression, _ s: String) -> Bool {
        let folded = s.folding(options: .diacriticInsensitive, locale: nil).replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespaces)
        return r.firstMatch(in: folded, range: NSRange(folded.startIndex..., in: folded)) != nil
    }

    private static func match(_ r: NSRegularExpression, _ s: String) -> (Range<String.Index>, String)? {
        guard let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let all = Range(m.range, in: s), let inner = Range(m.range(at: 1), in: s) else { return nil }
        return (all, String(s[inner]))
    }
}
