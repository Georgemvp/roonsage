import AudioAnalysis
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
/// Daily ListenBrainz CF recommendations + Weekly Exploration fetcher (port of `mediasage-roon/backend/lb_recs.py`).
public actor ListenBrainzRecs {

    public static let refreshInterval: TimeInterval = 24 * 3600
    public static let cfCount = 1000
    public static let cfBonus = 0.85
    public static let exploreBonus = 1.1
    private static let apiBase = "https://api.listenbrainz.org/1"
    private static let metadataBatchSize = 25

    public struct RefreshResult: Sendable, Codable {
        public let success: Bool
        public let skipped: Bool
        public let cfMatched: Int
        public let exploreMatched: Int
        public let error: String?
    }

    private var inFlight = false
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func refresh(username: String, database: DatabaseManager, force: Bool = false) async -> RefreshResult {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty else {
            return RefreshResult(success: false, skipped: false, cfMatched: 0, exploreMatched: 0,
                                 error: "ListenBrainz username is not set")
        }
        guard !inFlight else {
            return RefreshResult(success: true, skipped: true, cfMatched: 0, exploreMatched: 0, error: nil)
        }
        inFlight = true
        defer { inFlight = false }

        if !force {
            let st = await database.listenBrainzRecState()
            // A pass that failed did not refresh anything, so it doesn't count: the retry an hour later must run.
            if !(st["error"] is String), let last = st["fetched_at"] as? Double,
               Date().timeIntervalSince1970 - last < Self.refreshInterval {
                return RefreshResult(success: true, skipped: true,
                                     cfMatched: st["cf_matched"] as? Int ?? 0,
                                     exploreMatched: st["explore_matched"] as? Int ?? 0,
                                     error: nil)
            }
        }

        do {
            let encodedUser = user.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? user
            let cfJSON = try await fetchJSON(path: "/cf/recommendation/user/\(encodedUser)/recording",
                                             query: [URLQueryItem(name: "count", value: "\(Self.cfCount)")])
            let payload = cfJSON["payload"] as? [String: Any]
            let cfRaw: [(mbid: String, score: Double)] = ((payload?["mbids"] as? [[String: Any]]) ?? []).compactMap { item in
                guard let mbid = item["recording_mbid"] as? String, !mbid.isEmpty else { return nil }
                let s = (item["score"] as? Double) ?? (item["score"] as? Int).map(Double.init) ?? 0
                return (mbid, s)
            }

            let names = await fetchRecordingNames(mbids: cfRaw.map(\.mbid))

            // Latest Weekly Exploration playlist
            var exploreTitle: String?
            var exploreTracks: [(mbid: String?, artist: String, title: String)] = []
            let madeJSON = try await fetchJSON(path: "/user/\(encodedUser)/playlists/createdfor",
                                               query: [URLQueryItem(name: "count", value: "25")])
            for item in (madeJSON["playlists"] as? [[String: Any]]) ?? [] {
                guard let pl = item["playlist"] as? [String: Any],
                      let ext = pl["extension"] as? [String: Any],
                      let jspf = ext["https://musicbrainz.org/doc/jspf#playlist"] as? [String: Any],
                      let addMeta = jspf["additional_metadata"] as? [String: Any],
                      let algoMeta = addMeta["algorithm_metadata"] as? [String: Any],
                      (algoMeta["source_patch"] as? String) == "weekly-exploration" else { continue }
                exploreTitle = pl["title"] as? String
                if let ident = pl["identifier"] as? String,
                   let plID = ident.split(separator: "/").last.map(String.init) {
                    let full = try await fetchJSON(path: "/playlist/\(plID)", query: [])
                    let fullPL = full["playlist"] as? [String: Any]
                    for tr in (fullPL?["track"] as? [[String: Any]]) ?? [] {
                        let mbid: String?
                        if let arr = tr["identifier"] as? [String], let first = arr.first {
                            mbid = first.split(separator: "/").last.map(String.init)
                        } else if let str = tr["identifier"] as? String {
                            mbid = str.split(separator: "/").last.map(String.init)
                        } else {
                            mbid = nil
                        }
                        exploreTracks.append((mbid, tr["creator"] as? String ?? "", tr["title"] as? String ?? ""))
                    }
                }
                break
            }

            // Build lookup maps from library
            let lib = await database.unifiedTrackRows()
            var byMBID: [String: String] = [:]
            var byKey: [String: String] = [:]
            for t in lib {
                if let mbid = t.mbid, !mbid.isEmpty, byMBID[mbid] == nil { byMBID[mbid] = t.id }
                let mk = TrackIdentity.matchKey(artist: t.artist, album: nil, title: t.title)
                if !mk.isEmpty, byKey[mk] == nil { byKey[mk] = t.id }
            }

            func resolve(mbid: String?, artist: String, title: String) -> String? {
                if let mbid, let id = byMBID[mbid] { return id }
                guard !title.isEmpty else { return nil }
                let mk = TrackIdentity.matchKey(artist: artist, album: nil, title: title)
                return byKey[mk]
            }

            let topScore = max(cfRaw.map(\.score).max() ?? 1.0, 1e-6)
            var dedup: [String: (trackID: String, source: String, score: Double)] = [:]
            for rec in cfRaw {
                let info = names[rec.mbid] ?? ("", "")
                if let tid = resolve(mbid: rec.mbid, artist: info.0, title: info.1) {
                    let normScore = rec.score / topScore
                    let key = "\(tid)|cf"
                    if normScore > (dedup[key]?.score ?? -1) {
                        dedup[key] = (tid, "cf", normScore)
                    }
                }
            }
            for tr in exploreTracks {
                if let tid = resolve(mbid: tr.mbid, artist: tr.artist, title: tr.title) {
                    dedup["\(tid)|explore"] = (tid, "explore", 1.0)
                }
            }
            let rows = Array(dedup.values)
            let cfMatched = rows.filter { $0.source == "cf" }.count
            let exMatched = rows.filter { $0.source == "explore" }.count
            try await database.replaceListenBrainzRecs(
                rows, cfTotal: cfRaw.count, cfMatched: cfMatched,
                exploreTitle: exploreTitle, exploreTotal: exploreTracks.count, exploreMatched: exMatched
            )
            return RefreshResult(success: true, skipped: false, cfMatched: cfMatched, exploreMatched: exMatched, error: nil)
        } catch {
            // Keep what we had: one bad answer must not cost a day of recommendations.
            try? await database.recordListenBrainzRecError(error.localizedDescription)
            return RefreshResult(success: false, skipped: false, cfMatched: 0, exploreMatched: 0,
                                 error: error.localizedDescription)
        }
    }

    private func fetchRecordingNames(mbids: [String]) async -> [String: (String, String)] {
        var out: [String: (String, String)] = [:]
        var idx = 0
        while idx < mbids.count {
            let chunk = Array(mbids[idx..<min(idx + Self.metadataBatchSize, mbids.count)])
            idx += Self.metadataBatchSize
            if let data = try? await fetchJSON(
                path: "/metadata/recording/",
                query: [
                    URLQueryItem(name: "recording_mbids", value: chunk.joined(separator: ",")),
                    URLQueryItem(name: "inc", value: "artist"),
                ]
            ) {
                for (mbid, val) in data {
                    guard let meta = val as? [String: Any],
                          let rec = meta["recording"] as? [String: Any],
                          let title = rec["name"] as? String, !title.isEmpty else { continue }
                    let artist = (meta["artist"] as? [String: Any])?["name"] as? String ?? ""
                    out[mbid] = (artist, title)
                }
            }
        }
        return out
    }

    private func fetchJSON(path: String, query: [URLQueryItem]) async throws -> [String: Any] {
        guard var comps = URLComponents(string: Self.apiBase + path) else { return [:] }
        if !query.isEmpty { comps.queryItems = query }
        guard let url = comps.url else { return [:] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        req.setValue("RoonSage/Unified", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 204 { return [:] }
        guard (200..<300).contains(code) else {
            throw ListenBrainzRecsError.httpStatus(code, path: path)
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}

public enum ListenBrainzRecsError: LocalizedError, Equatable, Sendable {
    case httpStatus(Int, path: String)

    public var errorDescription: String? {
        switch self {
        case let .httpStatus(code, _):
            switch code {
            case 429:
                return "ListenBrainz rate limit reached (HTTP 429). Will retry automatically."
            case 401, 403:
                return "ListenBrainz rejected the request (HTTP \(code)). Check your token."
            case 404:
                return "ListenBrainz user or playlist not found (HTTP 404)."
            case 502, 503, 504:
                return "ListenBrainz is temporarily unavailable (HTTP \(code)). Keeping previous picks."
            default:
                return "ListenBrainz request failed (HTTP \(code))."
            }
        }
    }
}
