import AudioAnalysis
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
// MARK: - Lyrics models

public struct LyricLine: Sendable, Equatable, Codable {
    public var time: Double     // seconds from track start
    public var text: String
    public init(time: Double, text: String) { self.time = time; self.text = text }
}

public struct Lyrics: Sendable, Equatable, Codable {
    public var plain: String?
    /// Timestamped lines when synced (LRC) lyrics exist — enables karaoke mode.
    public var synced: [LyricLine]?
    public var isInstrumental: Bool

    public init(plain: String? = nil, synced: [LyricLine]? = nil, isInstrumental: Bool = false) {
        self.plain = plain
        self.synced = synced
        self.isInstrumental = isInstrumental
    }

    public var hasContent: Bool {
        isInstrumental || (plain?.isEmpty == false) || (synced?.isEmpty == false)
    }
}

// MARK: - Lyrics service (LRCLIB)

/// Fetches lyrics for the now-playing track from LRCLIB — a free, no-auth,
/// community lyrics database that returns BOTH plain and synced (LRC) lyrics.
/// Kept client-side (like album art) so it needs no analyzer/server change; a
/// future increment can also read embedded lyrics tags in the analyzer for a
/// fully-offline path. Results are cached in-actor for the session.
public actor LyricsService {
    public static let shared = LyricsService()

    private let base = "https://lrclib.net/api"
    private let userAgent = "RoonSage (https://github.com/georgemvp/roonsage)"
    private var cache: [String: Lyrics?] = [:]

    public init() {}

    public func lyrics(title: String, artist: String?, album: String?, durationSec: Int?) async -> Lyrics? {
        let key = "\(artist ?? "")|\(album ?? "")|\(title)".lowercased()
        if let cached = cache[key] { return cached }
        var result = await fetchGet(title: title, artist: artist, album: album, durationSec: durationSec)
        if result == nil || result?.hasContent == false {
            result = await fetchSearch(title: title, artist: artist)
        }
        cache[key] = result
        return result
    }

    // MARK: HTTP

    /// Exact match: `/api/get` needs artist + track (+ optional album + duration;
    /// LRCLIB matches duration within a couple of seconds).
    private func fetchGet(title: String, artist: String?, album: String?, durationSec: Int?) async -> Lyrics? {
        guard let artist, !artist.isEmpty else { return nil }
        var items = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist),
        ]
        if let album, !album.isEmpty { items.append(URLQueryItem(name: "album_name", value: album)) }
        if let durationSec, durationSec > 0 { items.append(URLQueryItem(name: "duration", value: "\(durationSec)")) }
        guard let obj = await getJSON(path: "/get", query: items) else { return nil }
        return Self.parse(obj)
    }

    /// Fallback fuzzy search: take the first hit that actually carries lyrics.
    private func fetchSearch(title: String, artist: String?) async -> Lyrics? {
        var items = [URLQueryItem(name: "track_name", value: title)]
        if let artist, !artist.isEmpty { items.append(URLQueryItem(name: "artist_name", value: artist)) }
        guard let arr = await getJSONArray(path: "/search", query: items) else { return nil }
        for obj in arr {
            if let lyrics = Self.parse(obj), lyrics.hasContent { return lyrics }
        }
        return nil
    }

    private func request(path: String, query: [URLQueryItem]) -> URLRequest? {
        var comp = URLComponents(string: base + path)
        comp?.queryItems = query
        guard let url = comp?.url else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return req
    }

    private func getJSON(path: String, query: [URLQueryItem]) async -> [String: Any]? {
        let allowed = await ProviderGate.shared.awaitSlot(for: "lrclib")
        guard allowed, let req = request(path: path, query: query) else { return nil }
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else {
            await ProviderGate.shared.recordFailure(for: "lrclib", error: "network")
            return nil
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            await ProviderGate.shared.recordFailure(for: "lrclib", error: "HTTP \(code)")
            return nil
        }
        await ProviderGate.shared.recordSuccess(for: "lrclib")
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private func getJSONArray(path: String, query: [URLQueryItem]) async -> [[String: Any]]? {
        let allowed = await ProviderGate.shared.awaitSlot(for: "lrclib")
        guard allowed, let req = request(path: path, query: query) else { return nil }
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else {
            await ProviderGate.shared.recordFailure(for: "lrclib", error: "network")
            return nil
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            await ProviderGate.shared.recordFailure(for: "lrclib", error: "HTTP \(code)")
            return nil
        }
        await ProviderGate.shared.recordSuccess(for: "lrclib")
        return (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
    }

    // MARK: Parsing (pure)

    /// Map an LRCLIB record to a `Lyrics`. Returns nil when the record carries no
    /// usable content and isn't flagged instrumental.
    static func parse(_ obj: [String: Any]) -> Lyrics? {
        let instrumental = (obj["instrumental"] as? Bool) ?? false
        let plain = (obj["plainLyrics"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let syncedRaw = obj["syncedLyrics"] as? String
        let synced = syncedRaw.map(parseLRC).flatMap { $0.isEmpty ? nil : $0 }
        let lyrics = Lyrics(plain: plain, synced: synced, isInstrumental: instrumental)
        return lyrics.hasContent ? lyrics : nil
    }

    /// Parse an LRC string into timestamped lines.
    ///
    /// The parsing itself lives in `AudioAnalysis.LRCParser`, because the
    /// analyser reads `.lrc` sidecars off the music volume and cannot import
    /// this module. This is the mapping boundary between that module's `Line`
    /// and the wire type clients decode.
    static func parseLRC(_ raw: String) -> [LyricLine] {
        LRCParser.parse(raw).map { LyricLine(time: $0.time, text: $0.text) }
    }

    /// Parse a `mm:ss`, `mm:ss.xx` or `mm:ss.xxx` timestamp to seconds; nil for
    /// non-time tags (ID metadata).
    static func parseStamp(_ tag: String) -> Double? { LRCParser.parseStamp(tag) }
}
