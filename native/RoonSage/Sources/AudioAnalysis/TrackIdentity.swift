import Foundation

/// Content-based track identity, shared by the analyzer and the app so audio
/// features computed from on-disk files match Roon-sourced library tracks.
///
/// `matchKey` deliberately excludes duration (the app has no track duration)
/// AND album (editions/box-sets diverge between Roon metadata and file tags),
/// matching on a normalised artist|title pair with Roon's track-number prefix
/// and "(feat. …)" credits stripped. Both sides run this same Swift normaliser.
public enum TrackIdentity {

    /// Lowercase, fold diacritics to ASCII, collapse non-alphanumerics to spaces. Text without any ASCII letter or
    /// digit keeps its own letters.
    public static func normalise(_ text: String?) -> String {
        guard let text, !text.isEmpty else { return "" }
        let folded = text.folding(options: [.diacriticInsensitive, .widthInsensitive],
                                  locale: Locale(identifier: "en_US")).lowercased()
        var out = ""
        out.reserveCapacity(folded.count)
        var lastWasSpace = false
        for ch in folded.unicodeScalars {
            if (ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") {
                out.unicodeScalars.append(ch)
                lastWasSpace = false
            } else if !lastWasSpace {
                out.append(" ")
                lastWasSpace = true
            }
        }
        let latin = out.trimmingCharacters(in: .whitespaces)
        guard latin.isEmpty else { return latin }
        // Nothing left: another script (久石譲, מאיר). Every such title of an artist shared one empty key, so only one of
        // them was ever analysed. Only this case changes; keys that already had a letter or digit stay as they are.
        return folded.split { !($0.isLetter || $0.isNumber) }.joined(separator: " ")
    }

    /// Strip a leading Roon track/disc-number prefix that the album browse
    /// prepends but on-disk file tags don't: "1. ", "13. " and disc-track
    /// "3-10 ", "1-21 ". Only digit-dot or digit-hyphen-digit forms — never a
    /// bare leading number, so "7 Years" / "99 Luftballons" survive.
    public static func stripTrackPrefix(_ title: String) -> String {
        title.replacingOccurrences(
            of: #"^\s*(\d+-\d+|\d+\.)\s*"#, with: "", options: .regularExpression)
    }

    /// Reduce a possibly-multi-artist string to its first credited artist so the
    /// app's Roon-sourced artist ("Calvin Harris") matches the on-disk file tag
    /// ("Calvin Harris feat. Rihanna" / "Calvin Harris, Rihanna"). Cuts at a
    /// non-parenthesised feat marker, then at the first join separator. Run on
    /// BOTH sides (app sync + analyzer export) so the keys agree.
    /// Note: aggressive on purpose ("AC/DC" → "AC", "Simon & Garfunkel" → "Simon")
    /// — harmless because it's applied identically on both sides; the only cost
    /// is a rare collision between two distinct artists sharing a first token.
    /// Never show the result or look it up anywhere: that is what `actName` is for.
    public static func primaryArtist(_ artist: String?) -> String {
        guard var s = artist, !s.isEmpty else { return "" }
        if let r = s.range(of: #"\s+(feat\.?|ft\.?|featuring)\s+.*$"#,
                           options: [.regularExpression, .caseInsensitive]) {
            s.removeSubrange(r)
        }
        for sep in [",", ";", "/", "&"] {
            if let i = s.range(of: sep) { s = String(s[s.startIndex..<i.lowerBound]) }
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// The first credited act by its real name: "AC/DC" and "Simon & Garfunkel" stay whole, "Jay-Z & Kanye West" is still
    /// "Jay-Z". For showing a name and for looking it up; stored match keys keep using `primaryArtist`.
    public static func actName(_ artist: String?) -> String {
        let cut = primaryArtist(artist)
        guard let artist, cut != artist else { return cut }
        let whole = artist.replacingOccurrences(of: #"\s+(feat\.?|ft\.?|featuring)\s+.*$"#, with: "",
                                                options: [.regularExpression, .caseInsensitive])
        // The longest name first: "Crosby, Stills, Nash & Young" also starts with another band.
        var end = whole.endIndex
        while true {
            let name = whole[..<end].trimmingCharacters(in: .whitespaces)
            if name.count <= cut.count { return cut }
            if actsWithSeparator.contains(normalise(name.replacingOccurrences(of: "&", with: " and "))) { return name }
            guard let next = whole[..<end].lastIndex(where: { ",;/&".contains($0) }) else { return cut }
            end = next
        }
    }

    /// Acts whose own name has a `,`, `/` or `&` in it, and that are someone else once the name is cut. Normalised, with
    /// "&" as "and". A backing band is left out when its leader is known alone ("Tom Petty & The Heartbreakers").
    private static let actsWithSeparator: Set<String> = [
        "ac dc", "above and beyond", "adam and the ants", "angus and julia stone", "ashford and simpson",
        "au ra", "axwell ingrosso", "belle and sebastian", "blood sweat and tears", "brooks and dunn", "camo and krooked",
        "captain and tennille", "chaka demus and pliers", "chas and dave", "chase and status", "city and colour",
        "coheed and cambria", "crosby stills and nash", "crosby stills nash and young", "cuby and the blizzards",
        "dan and shay", "daryl hall and john oates", "dense and pika", "derek and the dominos", "diva and maestro",
        "dole and kom", "earth and fire", "earth wind and fire", "echo and the bunnymen", "eli and fur",
        "elijah and the ebonites", "emerson lake and palmer", "florence and the machine", "front and siluet",
        "gerry and the pacemakers", "gg 06", "hall and oates", "hootie and the blowfish", "huey lewis and the news",
        "ike and tina turner", "iron and wine", "jan and dean", "katrina and the waves", "kool and the gang",
        "kraak and smaak", "kruder and dorfmeister", "loggins and messina", "lipps inc", "macklemore and ryan lewis",
        "marina and the diamonds", "martha and the vandellas", "martha reeves and the vandellas", "medeski martin and wood",
        "mike and the mechanics", "mumford and sons", "nico and vinz", "of monsters and men", "peaches and herb",
        "peter paul and mary", "peter bjorn and john", "phats and small", "polo and pan", "royal and the serpent",
        "sam and dave", "seals and crofts", "she and him", "simon and garfunkel", "sly and robbie",
        "sly and the family stone", "sonny and cher", "st paul and the broken bones", "suzan and freek",
        "the mamas and the papas", "tyler the creator", "veldhuis and kemper", "years and years", "yusuf cat stevens",
        "zager and evans",
    ]

    /// Strip "(feat. …)" / "[ft. …]" / "(featuring …)" credits, which Roon hides
    /// but file tags keep. Deliberately keeps version parens like (Live)/(Remix)/
    /// (Radio Edit) — those are DIFFERENT recordings and must not be merged.
    static func stripFeat(_ title: String) -> String {
        title.replacingOccurrences(
            of: #"\s*[\(\[]\s*(feat|ft|featuring)\.?\s[^)\]]*[\)\]]"#,
            with: "", options: [.regularExpression, .caseInsensitive])
    }

    /// Strip remaster / edition / bonus-disc suffixes that diverge between
    /// Roon metadata and file tags (the year is often different or absent).
    /// Strips: "(2018 Remaster)", "(Remastered 2011)", "(Deluxe Edition)",
    /// "(Super Deluxe)", "(Anniversary Edition)", "(Bonus Track)", etc.
    /// Leaves version-meaningful parens alone: (Live), (Remix), (Radio Edit).
    static func stripRemaster(_ title: String) -> String {
        let pattern = #"\s*[\(\[]\s*(\d{4}\s+remaster(ed)?|remaster(ed)?\s+\d{4}|remaster(ed)?|deluxe(\s+edition)?|super\s+deluxe|anniversary(\s+edition)?|special(\s+edition)?|expanded(\s+edition)?|bonus\s+track|single\s+version|album\s+version)\s*[\)\]]"#
        return title.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
    }

    /// Stable, duration-free match key for joining analyzer ↔ app tracks.
    ///
    /// Matches on **artist|title only**. `album` is accepted for call-site
    /// compatibility but intentionally ignored (editions/box-sets diverge). The
    /// title is stripped of Roon's track-number prefix, feat credits, and
    /// remaster/edition annotations so both sides agree.
    /// Normalised primary artist (lowercased, diacritics folded, multi-artist split).
    public static func normalisedPrimaryArtist(_ artist: String?) -> String {
        normalise(primaryArtist(artist))
    }

    /// Every normalised artist credited on a track, splitting collaborations (`feat.`, `&`, `+`, `and`, `,`, `;`, `/`, `×`)
    /// while keeping backing-band names (`& His ...`, `and the ...`, `+ The ...`) intact.
    public static func creditedArtists(_ artist: String?) -> [String] {
        guard let raw = artist, !raw.isEmpty else { return [] }
        let sep = "\u{1f}"
        let coarse = raw.replacingOccurrences(
            of: #"\s+(?:feat\.?|ft\.?|featuring|with|_)\s+|[;/,×]"#,
            with: sep,
            options: [.regularExpression, .caseInsensitive]
        )
        var rawParts: [String] = []
        for chunk in coarse.components(separatedBy: sep) {
            let trimmed = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            rawParts.append(contentsOf: splitCollabConnectors(trimmed))
        }
        var out: [String] = []
        var seen: Set<String> = []
        func appendIfValid(_ name: String) {
            let norm = normalise(name)
            guard norm.count >= 2, norm != "various artists", seen.insert(norm).inserted else { return }
            out.append(norm)
        }
        for part in rawParts { appendIfValid(part) }
        let primaryNorm = normalisedPrimaryArtist(raw)
        if primaryNorm != normalise(raw) {
            appendIfValid(primaryNorm)
        }
        return out
    }

    private static let collabConnector = pattern(#"\s*(?:&|\+)\s*|\s+and\s+"#)
    private static let backingBandPrefix = pattern(#"^(?:the|his|her|their)\s+"#)

    private static func splitCollabConnectors(_ text: String) -> [String] {
        let matches = collabConnector.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard !matches.isEmpty else { return [text] }
        var parts: [String] = []
        var segmentStart = text.startIndex
        for m in matches {
            guard let range = Range(m.range, in: text) else { continue }
            let after = String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            let isBackingBand = backingBandPrefix.firstMatch(in: after, range: NSRange(after.startIndex..., in: after)) != nil
            if isBackingBand { continue }
            let before = String(text[segmentStart..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            if !before.isEmpty { parts.append(before) }
            segmentStart = range.upperBound
        }
        let tail = String(text[segmentStart...]).trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { parts.append(tail) }
        return parts.isEmpty ? [text] : parts
    }

    public static func matchKey(artist: String?, album: String?, title: String?) -> String {
        "\(normalise(primaryArtist(artist)))\u{1f}\(normalise(cleanTitle(title)))"
    }

    /// Title with Roon's track-number prefix, feat. credits and remaster/edition
    /// annotations stripped — the canonical title form shared by `matchKey` and
    /// the fuzzy fallback so both compare like-for-like.
    public static func cleanTitle(_ title: String?) -> String {
        stripRemaster(stripFeat(stripTrackPrefix(title ?? "")))
    }

    /// Live-recording heuristic on title + album context, shared by every source
    /// that writes `tracks.is_live` (the Roon walk reads Roon's subtitle, the
    /// local ingest reads the file's album tag). One definition, so a track can't
    /// be live on one route and studio on the other — `excludeLive` filters the
    /// stations, DJ sets and Sonic DNA on exactly this flag.
    public static func looksLive(title: String?, context: String?) -> Bool {
        matches(liveTitle, title) || matches(liveAlbum, context)
    }

    /// Demos, numbered takes, rough mixes and broadcast sessions: in the library because of a box set, not what
    /// somebody means when they ask for a song. Only looks behind a bracket or dash, so a song may be called "Demo".
    public static func looksLikeOuttake(title: String?) -> Bool { matches(outtake, title) }

    /// Club edits, remixes, dubs and extended versions: only matches behind a bracket or dash, just like `looksLikeOuttake`.
    public static func looksLikeRemix(title: String?) -> Bool { matches(remix, title) }

    // As words, never as letters: "Stayin' Alive", "Olivia" and every piano concerto are studio recordings.
    private static let liveTitle = pattern(
        #"[(\[\-–—:;/,][^(\[]*\blive\b|\blive (?:at|in|from|on|aus|uit) (?!the edge|my|your|a |this|me)"#
            + #"|\b(?:unplugged|in concert|en concert|concert version|live version|live session)\b"#)
    private static let liveAlbum = pattern(
        #"[(\[\-–—:;/,.][^(\[]*\blive\b|^live\b(?! and let)|\blive (?:at|in|from|on|aus|uit)\b|\blive(?:!|\s*[(\[]|\s*$| \d{4})"#
            + #"|\b(?:unplugged|in concert|en concert|the concert|concert at|concert for|bootleg)\b"#)
    private static let outtake = pattern(
        #"[(\[\-–—:;/,][^)\]]*\b(?:demos?|out-?takes?|takes? \d+|(?:alternate|alternative|early|first|original|master|session) take"#
            + #"|(?:alternate|alternative|early) (?:version|mix)|(?:rough|monitor) mix|work(?:ing)? tape|songwriting diary|rehearsals?"#
            + #"|backing track|karaoke|false starts?|unfinished|run-?through|home recording|studio chat|isolated"#
            + #"|(?:bbc|radio|top gear)[^)\]]* sessions?|radio session)\b"#)
    private static let remix = pattern(
        #"[(\[\-–—:;/,][^)\]]*\b(?:re-?mix(?:ed)?|club mix|extended(?: mix| version)?|dub(?: mix| version)?"#
            + #"|diskomiks|disco mix|radio mix|dance mix|house mix|vip mix|mashup|megamix)\b"#)

    private static func pattern(_ p: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: .caseInsensitive)
    }

    private static func matches(_ re: NSRegularExpression, _ text: String?) -> Bool {
        guard let text, !text.isEmpty else { return false }
        return re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}
