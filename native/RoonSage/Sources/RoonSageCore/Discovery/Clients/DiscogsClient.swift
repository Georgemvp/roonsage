import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
// MARK: - Discogs client for the discovery pipeline (F7 — Discogs Labels producer)
//
// A focused, RoonSageCore-local Discogs client for DiscogsLabelsProducer. Auth is
// a single personal access token (Settings → Externe diensten → Discogs) — the
// simple token-header scheme Discogs documents for a single self-hosted user,
// not the full OAuth1 dance meant for multi-user third-party apps. Mirrors
// MusicBrainzDiscoveryClient's shape: rate-limit pacing (Discogs allows 60/min
// authenticated; paced conservatively well under that), descriptive User-Agent,
// retry-once on throttle, and a per-run cache so a daily batch's repeated
// lookups don't re-hit the service.
public actor DiscogsClient {
    public static let shared = DiscogsClient()

    private let base = "https://api.discogs.com"
    private let userAgent: String
    private let minInterval: TimeInterval
    private var nextSlot: Date = .distantPast

    // Per-run caches: seed artist name → its primary label (nil = none found),
    // and label id → its release list — so two seed artists sharing a label (or
    // re-visits within one run) don't re-fetch.
    private var primaryLabelCache: [String: DiscogsLabel?] = [:]
    private var labelReleasesCache: [Int: [DiscogsRelease]] = [:]

    public init(userAgent: String = "RoonSage/2.0 ( https://github.com/georgemvp/roonsage )",
                minInterval: TimeInterval = 1.1) {
        self.userAgent = userAgent
        self.minInterval = max(0, minInterval)
    }

    /// Drop the per-run caches (called at the start of each pipeline run).
    public func resetCache() { primaryLabelCache = [:]; labelReleasesCache = [:] }

    // MARK: - Models

    public struct DiscogsLabel: Sendable {
        public var id: Int
        public var name: String
    }

    public struct DiscogsRelease: Sendable {
        public var artist: String
        public var title: String
        public var year: Int?
    }

    public struct DiscogsAlbumInfo: Sendable, Equatable {
        public var releaseID: Int
        public var label: String?
        public var country: String?
        public var year: Int?
        public var styles: [String] = []
        public var credits: [String] = []
        public var notes: String?
    }

    public enum DiscogsLookupResult: Sendable, Equatable {
        case found(DiscogsAlbumInfo)
        case notFound
        case unavailable(String?)
    }

    // MARK: - Album metadata & credits

    /// Looks up release info (primary label, country, styles, key credits, liner notes) for an album.
    /// Prefers the Discogs master's `main_release`, falling back to a direct release search.
    public func albumInfo(artist: String, album: String, token: String) async -> DiscogsAlbumInfo? {
        if case let .found(info) = await lookupAlbumInfo(artist: artist, album: album, token: token) {
            return info
        }
        return nil
    }

    /// Distinguishes confirmed misses (`.notFound`) from transient/auth failures (`.unavailable`) so background
    /// enrichment advances past albums that are not on Discogs without losing retryable errors.
    public func lookupAlbumInfo(artist: String, album: String, token: String) async -> DiscogsLookupResult {
        let a = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = album.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty, !b.isEmpty, !token.isEmpty else { return .unavailable(nil) }

        var releaseID: Int?
        var sawSearchResponse = false

        if let groupSearchURL = url("/database/search", query: ["artist": a, "release_title": b, "type": "master", "per_page": "3"]) {
            switch await getJSONOutcome(groupSearchURL, token: token) {
            case let .ok(json):
                sawSearchResponse = true
                if let results = json["results"] as? [[String: Any]],
                   let groupID = results.first?["id"] as? Int,
                   let groupURL = url("/masters/\(groupID)", query: [:]),
                   case let .ok(groupJSON) = await getJSONOutcome(groupURL, token: token),
                   let mainID = groupJSON["main_release"] as? Int, mainID > 0 {
                    releaseID = mainID
                }
            case let .failed(code):
                if code == 401 || code == 403 { return .unavailable("Discogs HTTP \(code)") }
                if code != 404 { return .unavailable("Discogs HTTP \(code)") }
                sawSearchResponse = true
            }
        }
        if releaseID == nil,
           let relURL = url("/database/search", query: ["artist": a, "release_title": b, "type": "release", "per_page": "3"]) {
            switch await getJSONOutcome(relURL, token: token) {
            case let .ok(json):
                sawSearchResponse = true
                if let results = json["results"] as? [[String: Any]],
                   let foundID = results.first?["id"] as? Int {
                    releaseID = foundID
                }
            case let .failed(code):
                if code == 401 || code == 403 { return .unavailable("Discogs HTTP \(code)") }
                if code != 404 { return .unavailable("Discogs HTTP \(code)") }
                sawSearchResponse = true
            }
        }
        guard let releaseID else {
            return sawSearchResponse ? .notFound : .unavailable("Discogs request failed")
        }
        guard let detailURL = url("/releases/\(releaseID)", query: [:]) else {
            return .unavailable("Invalid Discogs URL")
        }
        let detail: [String: Any]
        switch await getJSONOutcome(detailURL, token: token) {
        case let .ok(json): detail = json
        case let .failed(code):
            return code == 404 ? .notFound : .unavailable("Discogs HTTP \(code)")
        }

        let labels = detail["labels"] as? [[String: Any]] ?? []
        let rawLabel = (labels.first { ($0["entity_type"] as? String) == "1" } ?? labels.first)?["name"] as? String
        let primaryLabel = Self.realLabel(rawLabel)
        let country = (detail["country"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let year = (detail["year"] as? Int).flatMap { $0 > 1900 ? $0 : nil }
        let styles = Array(((detail["styles"] as? [String]) ?? []).filter { !$0.isEmpty }.prefix(5))

        let allowedRoles = ["producer", "co-producer", "mixed by", "recorded by", "engineer", "written-by"]
        var credits: [String] = []
        var seenCredits = Set<String>()
        for entry in (detail["extraartists"] as? [[String: Any]]) ?? [] {
            guard let rawName = entry["name"] as? String, !rawName.isEmpty,
                  let role = entry["role"] as? String, !role.isEmpty else { continue }
            let lowerRole = role.lowercased()
            guard allowedRoles.contains(where: { lowerRole.contains($0) }) else { continue }
            let name = Self.stripDisambiguationSuffix(rawName)
            let line = "\(role): \(name)"
            if seenCredits.insert(line.lowercased()).inserted {
                credits.append(line)
                if credits.count >= 5 { break }
            }
        }

        let notes = Self.cleanNotes(detail["notes"] as? String)
        return .found(DiscogsAlbumInfo(
            releaseID: releaseID,
            label: primaryLabel?.isEmpty == false ? primaryLabel : nil,
            country: country,
            year: year,
            styles: styles,
            credits: credits,
            notes: notes
        ))
    }

    /// Removes Discogs numeric disambiguation suffixes like `"Andrea Wright (2)"` -> `"Andrea Wright"`.
    /// A label name worth showing. "Not On Label" is how Discogs writes that there is none, and so is "[no label]" at
    /// MusicBrainz; both also occur with the artist behind it ("Not On Label (TYuS Self-released)").
    public nonisolated static func realLabel(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let name = stripDisambiguationSuffix(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = name.lowercased()
        if name.isEmpty || lower.hasPrefix("not on label") || ["[no label]", "no label", "none", "unknown", "[unknown]"].contains(lower) {
            return nil
        }
        return name
    }

    public nonisolated static func stripDisambiguationSuffix(_ name: String) -> String {
        name.replacingOccurrences(of: #"\s+\(\d+\)$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public nonisolated static func cleanNotes(_ raw: String?, maxChars: Int = 1200) -> String? {
        guard let raw else { return nil }
        let boilerplate = [
            "barcode", "matrix", "runout", "lacquer cut", "rights society", "pressing plant",
            "made in ", "printed in ", "manufactured by", "distributed by", "marketed by",
            "phonographic copyright", "all rights reserved", "trademarks and logos",
            "cat#", "catalog number", "catalogue number", "jewel case", "digipak", "digisleeve",
            "gatefold", "inner sleeve", "box set (of", "sticker (about", "sticker reads",
            "sticker says", "front sticker", "spine and center", "duration a side", "duration b side",
            "durations do not appear", "issued with picture inner", "matte cover",
            "labels of this release", "rear sleeve", "back cover", "hype sticker", "obi strip",
            "180g", "180 gram", "colored vinyl", "coloured vinyl", "international services gmbh",
        ]
        let legalOrCorp = [
            "sony music entertainment", "universal music", "warner music", "emi records ltd",
            "polygram", "bmg rights", "gmbh",
        ]
        let copyrightPrefixes = ["℗", "©", "(p)", "(c)"]
        let copyrightKeepers = ["recorded", "mixed", "mastered", "produced", "sample", "studio", "written", "dedicated"]

        var kept: [String] = []
        for rawLine in raw.components(separatedBy: .newlines) {
            let trimmedLine = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedLine.isEmpty else { continue }
            let segments = Self.splitSentences(trimmedLine)
            var keptSegments: [String] = []
            for (idx, rawSeg) in segments.enumerated() {
                var seg = rawSeg.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !seg.isEmpty else { continue }
                seg = seg.replacingOccurrences(of: #"\s+\d{8,}\.?$"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !seg.isEmpty else { continue }
                let lower = seg.lowercased()
                if boilerplate.contains(where: { lower.contains($0) }) { continue }
                if (copyrightPrefixes.contains(where: { lower.hasPrefix($0) })
                    || legalOrCorp.contains(where: { lower.contains($0) }))
                    && !copyrightKeepers.contains(where: { lower.contains($0) }) {
                    continue
                }
                if seg.count < 20, seg.contains(where: { $0.isNumber }),
                   !copyrightKeepers.contains(where: { lower.contains($0) }) {
                    continue
                }
                let restored = (idx < segments.count - 1 && !seg.hasSuffix(".") && !seg.hasSuffix("!") && !seg.hasSuffix("?"))
                    ? "\(seg)."
                    : seg
                keptSegments.append(restored)
            }
            if !keptSegments.isEmpty {
                kept.append(keptSegments.joined(separator: " "))
            }
        }

        let joined = kept.joined(separator: " ")
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .joined(separator: " ")
        guard joined.count >= 35, joined.split(separator: " ").count >= 6 else { return nil }
        guard joined.count > maxChars else { return joined }
        let limit = joined.index(joined.startIndex, offsetBy: maxChars)
        let prefix = joined[..<limit]
        for marker in [". ", "! ", "? "] {
            if let range = prefix.range(of: marker, options: .backwards) {
                let candidate = String(prefix[..<range.lowerBound]) + marker.trimmingCharacters(in: .whitespaces)
                if candidate.count >= 80 { return candidate }
            }
        }
        if let space = prefix.lastIndex(of: " ") {
            return String(prefix[..<space]) + "…"
        }
        return String(prefix) + "…"
    }

    private nonisolated static let sentenceAbbreviations: Set<String> = [
        "feat", "ft", "ltd", "inc", "corp", "co", "st", "mr", "mrs", "ms", "dr",
        "jr", "sr", "vol", "no", "nos", "op", "cat", "b.v", "s.r.l", "u.s",
        "u.s.a", "u.k", "p.r.c", "gmbh", "incl", "approx", "est", "bros", "dept",
    ]

    /// Splits a line into sentences on `". "` without breaking after common abbreviations or single-letter initials.
    private nonisolated static func splitSentences(_ line: String) -> [String] {
        var result: [String] = []
        var segmentStart = line.startIndex
        var cursor = line.startIndex
        while let dotSpace = line.range(of: ". ", range: cursor..<line.endIndex) {
            let before = line[segmentStart..<dotSpace.lowerBound]
            let lastToken = before
                .split(whereSeparator: { $0.isWhitespace })
                .last
                .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "([\"'“”‘’")) }
                .map { $0.lowercased() } ?? ""
            let isAbbrev = sentenceAbbreviations.contains(lastToken)
                || (lastToken.count == 1 && lastToken.allSatisfy(\.isLetter))
            if isAbbrev {
                cursor = dotSpace.upperBound
                continue
            }
            result.append(String(before))
            segmentStart = dotSpace.upperBound
            cursor = dotSpace.upperBound
        }
        if segmentStart < line.endIndex {
            result.append(String(line[segmentStart...]))
        }
        return result
    }

    // MARK: - Primary label for a seed artist

    /// The primary label behind ONE release by `artist`, found via a release
    /// search. "Primary" = Discogs `entity_type == "1"` (a true Label, not a
    /// Series/pressing-plant/studio credit also listed on the release) and
    /// first among those — Discogs convention lists the primary label first.
    /// Cached by artist name. Nil when the artist isn't found on Discogs, has no
    /// release, or the release lists no true label.
    public func primaryLabel(forArtist artist: String, token: String) async -> DiscogsLabel? {
        let key = artist.lowercased().trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return nil }
        if let cached = primaryLabelCache[key] { return cached }
        let label = await fetchPrimaryLabel(artist: artist, token: token)
        primaryLabelCache[key] = label
        return label
    }

    private func fetchPrimaryLabel(artist: String, token: String) async -> DiscogsLabel? {
        guard let searchURL = url("/database/search", query: ["q": artist, "type": "release", "per_page": "1"]),
              let searchJSON = await getJSON(searchURL, token: token),
              let results = searchJSON["results"] as? [[String: Any]],
              let releaseID = results.first?["id"] as? Int else { return nil }

        guard let releaseURL = url("/releases/\(releaseID)", query: [:]),
              let releaseJSON = await getJSON(releaseURL, token: token),
              let labels = releaseJSON["labels"] as? [[String: Any]] else { return nil }

        for l in labels {
            guard (l["entity_type"] as? String) == "1",
                  let id = l["id"] as? Int, let name = l["name"] as? String else { continue }
            return DiscogsLabel(id: id, name: name)
        }
        return nil
    }

    // MARK: - A label's releases (the actual discovery surface)

    /// Up to `limit` releases from `label`, in the order Discogs returns them.
    /// Cached by label id.
    public func releases(forLabel label: DiscogsLabel, limit: Int, token: String) async -> [DiscogsRelease] {
        if let cached = labelReleasesCache[label.id] { return Array(cached.prefix(limit)) }
        guard let url = url("/labels/\(label.id)/releases", query: ["per_page": "\(limit)"]),
              let json = await getJSON(url, token: token),
              let arr = json["releases"] as? [[String: Any]] else {
            labelReleasesCache[label.id] = []
            return []
        }
        let out = arr.compactMap { r -> DiscogsRelease? in
            guard let artist = r["artist"] as? String, let title = r["title"] as? String else { return nil }
            return DiscogsRelease(artist: artist, title: title, year: r["year"] as? Int)
        }
        labelReleasesCache[label.id] = out
        return Array(out.prefix(limit))
    }

    // MARK: - HTTP (mirrors MusicBrainzDiscoveryClient's shape)

    private enum FetchOutcome {
        case ok([String: Any])
        case failed(Int)
    }

    private func getJSON(_ url: URL, token: String) async -> [String: Any]? {
        if case let .ok(json) = await getJSONOutcome(url, token: token) { return json }
        return nil
    }

    private func getJSONOutcome(_ url: URL, token: String) async -> FetchOutcome {
        for attempt in 0..<2 {
            await awaitSlot()
            var req = URLRequest(url: url, timeoutInterval: 30)
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("Discogs token=\(token)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            guard let (data, resp) = try? await URLSession.shared.data(for: req) else { return .failed(0) }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200 {
                if let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] { return .ok(json) }
                return .failed(0)
            }
            // 429 = Discogs's rate-limit-exceeded; 503 = transient — both worth one retry.
            if code == 429 || code == 503, attempt == 0 { try? await Task.sleep(nanoseconds: 2_000_000_000); continue }
            return .failed(code)
        }
        return .failed(0)
    }

    private func awaitSlot() async {
        let now = Date()
        let slot = max(now, nextSlot)
        nextSlot = slot.addingTimeInterval(minInterval)
        let wait = slot.timeIntervalSince(now)
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
    }

    private func url(_ path: String, query: [String: String]) -> URL? {
        var comp = URLComponents(string: base + path)
        comp?.queryItems = query.isEmpty ? nil : query.map { URLQueryItem(name: $0.key, value: $0.value) }
        return comp?.url
    }
}
