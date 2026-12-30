import AudioAnalysis
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Deezer public artist facts (100% free, no API key required)

public actor DeezerFactsClient {
    public static let shared = DeezerFactsClient()

    public struct ArtistInfo: Sendable, Equatable {
        public let fans: Int?
        public let similar: [String]
    }

    public enum LookupResult: Sendable, Equatable {
        case found(ArtistInfo)
        case notFound
        case unavailable
    }

    private let minInterval: TimeInterval = 0.25
    private var nextSlot: Date = .distantPast

    public func artistInfo(name: String) async -> LookupResult {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let normTarget = TrackIdentity.normalise(trimmed)
        guard !normTarget.isEmpty,
              let searchURL = buildURL("https://api.deezer.com/search/artist", query: ["q": trimmed, "limit": "5"]) else {
            return .unavailable
        }
        guard let searchJSON = await fetchJSON(searchURL) else { return .unavailable }
        guard let items = searchJSON["data"] as? [[String: Any]], !items.isEmpty else { return .notFound }

        let matched = items.first { item in
            guard let nm = item["name"] as? String else { return false }
            return TrackIdentity.normalise(nm) == normTarget
        } ?? items.first { item in
            guard let nm = item["name"] as? String else { return false }
            let n = TrackIdentity.normalise(nm)
            return n.hasPrefix(normTarget) || normTarget.hasPrefix(n)
        }
        guard let hit = matched, let artistID = hit["id"] as? Int else { return .notFound }

        let fans = hit["nb_fan"] as? Int
        var similar: [String] = []
        if let relURL = buildURL("https://api.deezer.com/artist/\(artistID)/related", query: ["limit": "10"]),
           let relJSON = await fetchJSON(relURL),
           let relItems = relJSON["data"] as? [[String: Any]] {
            similar = relItems.compactMap { ($0["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        }
        return .found(ArtistInfo(fans: fans, similar: Array(similar.prefix(10))))
    }

    private func fetchJSON(_ url: URL) async -> [String: Any]? {
        await awaitSlot()
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue("RoonSage/2.0 ( https://github.com/georgemvp/roonsage )", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if json["error"] != nil { return nil }
        return json
    }

    private func awaitSlot() async {
        let now = Date()
        let slot = max(now, nextSlot)
        nextSlot = slot.addingTimeInterval(minInterval)
        let wait = slot.timeIntervalSince(now)
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
    }

    private func buildURL(_ base: String, query: [String: String]) -> URL? {
        var comps = URLComponents(string: base)
        comps?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        return comps?.url
    }
}

// MARK: - TheAudioDB client (free with built-in public key "123", or optional personal key)

public actor AudioDBClient {
    public static let shared = AudioDBClient()
    public static let publicAPIKey = "123"

    public struct ArtistInfo: Sendable, Equatable {
        public let style: String?
        public let mood: String?
        public let label: String?
        public let bioNL: String?
        public let bioEN: String?
    }

    public struct AlbumInfo: Sendable, Equatable {
        public let style: String?
        public let mood: String?
        public let label: String?
        public let description: String?
    }

    public enum ArtistResult: Sendable, Equatable {
        case found(ArtistInfo)
        case notFound
        case unavailable
    }

    public enum AlbumResult: Sendable, Equatable {
        case found(AlbumInfo)
        case notFound
        case unavailable
    }

    // Free public key allows 30 req/min; pace conservatively at 2.1s.
    private let minInterval: TimeInterval = 2.1
    private var nextSlot: Date = .distantPast

    public func artistInfo(name: String, apiKey: String? = nil) async -> ArtistResult {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .notFound }
        let key = effectiveKey(apiKey)
        guard let url = buildURL("https://www.theaudiodb.com/api/v1/json/\(key)/search.php", query: ["s": trimmed]) else {
            return .unavailable
        }
        guard let json = await fetchJSON(url) else { return .unavailable }
        guard let list = json["artists"] as? [[String: Any]], let first = list.first else { return .notFound }
        let bioNL = Self.cleanText(first["strBiographyNL"] as? String, maxChars: 1400)
        let bioEN = Self.cleanText((first["strBiographyEN"] as? String) ?? (first["strBiography"] as? String), maxChars: 1400)
        return .found(ArtistInfo(
            style: Self.cleanField(first["strStyle"] as? String),
            mood: Self.cleanField(first["strMood"] as? String),
            label: Self.cleanField(first["strLabel"] as? String),
            bioNL: bioNL,
            bioEN: bioEN
        ))
    }

    public func albumInfo(artist: String, album: String, apiKey: String? = nil) async -> AlbumResult {
        let a = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = album.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty, !b.isEmpty else { return .notFound }
        let key = effectiveKey(apiKey)
        guard let url = buildURL("https://www.theaudiodb.com/api/v1/json/\(key)/searchalbum.php", query: ["s": a, "a": b]) else {
            return .unavailable
        }
        guard let json = await fetchJSON(url) else { return .unavailable }
        guard let list = json["album"] as? [[String: Any]], let first = list.first else { return .notFound }
        let desc = Self.cleanText(
            (first["strDescriptionNL"] as? String)
                ?? (first["strDescriptionEN"] as? String)
                ?? (first["strDescription"] as? String),
            maxChars: 1400
        )
        return .found(AlbumInfo(
            style: Self.cleanField(first["strStyle"] as? String),
            mood: Self.cleanField(first["strMood"] as? String),
            label: Self.cleanField(first["strLabel"] as? String),
            description: desc
        ))
    }

    private func effectiveKey(_ override: String?) -> String {
        let trimmed = (override ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Self.publicAPIKey : trimmed
    }

    private func fetchJSON(_ url: URL) async -> [String: Any]? {
        await awaitSlot()
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue("RoonSage/2.0 ( https://github.com/georgemvp/roonsage )", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              !data.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json
    }

    private func awaitSlot() async {
        let now = Date()
        let slot = max(now, nextSlot)
        nextSlot = slot.addingTimeInterval(minInterval)
        let wait = slot.timeIntervalSince(now)
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
    }

    private func buildURL(_ base: String, query: [String: String]) -> URL? {
        var comps = URLComponents(string: base)
        comps?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        return comps?.url
    }

    private nonisolated static func cleanField(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s != "...", s.lowercased() != "none", s.lowercased() != "null" else { return nil }
        return s
    }

    private nonisolated static func cleanText(_ raw: String?, maxChars: Int) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 40 else { return nil }
        return DJHost.trimExtract(trimmed, maxChars: maxChars)
    }
}

// MARK: - Genius API client (optional free developer access token)

public actor GeniusClient {
    public static let shared = GeniusClient()

    public struct SongInfo: Sendable, Equatable {
        public let songID: Int
        public let description: String?
        public let releaseDate: String?
        public let recordingLocation: String?
        public let producers: [String]
        public let writers: [String]
        public let relations: [String]
    }

    public enum LookupResult: Sendable, Equatable {
        case found(SongInfo)
        case notFound
        case unavailable(String?)
    }

    private let minInterval: TimeInterval = 0.5
    private var nextSlot: Date = .distantPast

    public func lookupSong(artist: String, title: String, token: String) async -> LookupResult {
        let a = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty, !t.isEmpty, !token.isEmpty else { return .unavailable(nil) }

        guard let searchURL = buildURL("https://api.genius.com/search", query: ["q": "\(a) \(t)"]) else {
            return .unavailable("Invalid Genius URL")
        }
        let searchResp: [String: Any]
        switch await fetchJSONOutcome(searchURL, token: token) {
        case let .ok(json): searchResp = json
        case let .failed(code): return .unavailable(code > 0 ? "Genius HTTP \(code)" : "Genius request failed")
        }

        let hits = ((searchResp["response"] as? [String: Any])?["hits"] as? [[String: Any]]) ?? []
        let normArtist = TrackIdentity.normalise(a)
        let normTitle = TrackIdentity.normalise(t)
        let matched = hits.compactMap { $0["result"] as? [String: Any] }.first { res in
            guard let pa = (res["primary_artist"] as? [String: Any])?["name"] as? String,
                  let st = res["title"] as? String else { return false }
            let na = TrackIdentity.normalise(pa)
            let nt = TrackIdentity.normalise(st)
            let artistOK = na == normArtist || na.contains(normArtist) || normArtist.contains(na)
            let titleOK = nt == normTitle || nt.contains(normTitle) || normTitle.contains(nt)
            return artistOK && titleOK
        }
        guard let songID = matched?["id"] as? Int else { return .notFound }

        guard let songURL = buildURL("https://api.genius.com/songs/\(songID)", query: ["text_format": "plain"]) else {
            return .unavailable("Invalid Genius song URL")
        }
        let detailResp: [String: Any]
        switch await fetchJSONOutcome(songURL, token: token) {
        case let .ok(json): detailResp = json
        case let .failed(code): return code == 404 ? .notFound : .unavailable("Genius HTTP \(code)")
        }
        guard let song = (detailResp["response"] as? [String: Any])?["song"] as? [String: Any] else {
            return .notFound
        }

        let rawDesc = ((song["description"] as? [String: Any])?["plain"] as? String)
        let description = Self.sanitizeDescription(rawDesc, maxChars: 1400)
        let releaseDate = (song["release_date_for_display"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let recLoc = (song["recording_location"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let producers = Array(((song["producer_artists"] as? [[String: Any]]) ?? [])
            .compactMap { ($0["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } }
            .prefix(4))
        let writers = Array(((song["writer_artists"] as? [[String: Any]]) ?? [])
            .compactMap { ($0["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } }
            .prefix(4))

        var relations: [String] = []
        let relLabels: [String: String] = [
            "samples": "Samples",
            "sampled_in": "Sampled in",
            "covered_by": "Covered by",
            "covers": "Cover of",
            "interpolates": "Interpolates",
            "interpolated_by": "Interpolated in",
        ]
        for rel in (song["song_relationships"] as? [[String: Any]]) ?? [] {
            guard let kind = rel["relationship_type"] as? String,
                  let label = relLabels[kind],
                  let songs = rel["songs"] as? [[String: Any]], !songs.isEmpty else { continue }
            let names = songs.compactMap { s -> String? in
                guard let full = s["full_title"] as? String, !full.isEmpty else { return nil }
                return full.replacingOccurrences(of: "\u{00a0}", with: " ")
            }.prefix(3)
            if !names.isEmpty {
                relations.append("\(label): \(names.joined(separator: ", "))")
                if relations.count >= 4 { break }
            }
        }

        return .found(SongInfo(
            songID: songID,
            description: description,
            releaseDate: releaseDate,
            recordingLocation: recLoc,
            producers: producers,
            writers: writers,
            relations: relations
        ))
    }

    public nonisolated static func sanitizeDescription(_ raw: String?, maxChars: Int = 1400) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "?" else { return nil }
        let stripped = trimmed.replacingOccurrences(
            of: #"https?://\S+|www\.\S+"#,
            with: " ",
            options: [.regularExpression, .caseInsensitive]
        )
        let cleaned = stripped
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .joined(separator: " ")
        guard cleaned.count >= 35,
              cleaned.split(separator: " ").count >= 5,
              cleaned.contains(where: \.isLetter) else { return nil }
        return DJHost.trimExtract(cleaned, maxChars: maxChars)
    }

    private enum FetchOutcome {
        case ok([String: Any])
        case failed(Int)
    }

    private func fetchJSONOutcome(_ url: URL, token: String) async -> FetchOutcome {
        await awaitSlot()
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.setValue("RoonSage/2.0 ( https://github.com/georgemvp/roonsage )", forHTTPHeaderField: "User-Agent")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else { return .failed(0) }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failed(code)
        }
        return .ok(json)
    }

    private func awaitSlot() async {
        let now = Date()
        let slot = max(now, nextSlot)
        nextSlot = slot.addingTimeInterval(minInterval)
        let wait = slot.timeIntervalSince(now)
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
    }

    private func buildURL(_ base: String, query: [String: String]) -> URL? {
        var comps = URLComponents(string: base)
        comps?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        return comps?.url
    }
}
