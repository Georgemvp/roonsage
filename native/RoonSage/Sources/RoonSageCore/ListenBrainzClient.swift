import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
/// Submits listens to ListenBrainz. Token is stored in Keychain.
public actor ListenBrainzClient {

    public static let shared = ListenBrainzClient()

    private let endpoint = URL(string: "https://api.listenbrainz.org/1/submit-listens")!
    private let apiBase = "https://api.listenbrainz.org"

    /// `listenedAt` is the play START time (Unix seconds). The gated commit
    /// fires minutes into the track, so without it ListenBrainz would record
    /// the submit time instead — drifting every listen by up to the gate
    /// length and disagreeing with the Last.fm scrobble (which uses the start).
    public func submit(title: String, artist: String?, album: String?,
                       listenedAt: Int? = nil, token: String) async {
        guard !token.isEmpty else { return }

        var trackMeta: [String: Any] = ["track_name": title]
        if let a = artist { trackMeta["artist_name"] = a }
        if let al = album { trackMeta["additional_info"] = ["release_name": al] }

        let body: [String: Any] = [
            "listen_type": "single",
            "payload": [[
                "listened_at": listenedAt ?? Int(Date().timeIntervalSince1970),
                "track_metadata": trackMeta
            ]]
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = data

        // Inspect the result: submitting listens is this client's primary job, so a
        // bad token / 429 / 5xx must be logged, not silently dropped.
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if !(200...299).contains(status) {
                Log.warning("ListenBrainz submit: HTTP \(status) for ‘\(title)’ — listen not recorded", category: .network)
            }
        } catch {
            Log.warning("ListenBrainz submit error for ‘\(title)’: \(error.localizedDescription)", category: .network)
        }
    }

    // MARK: - Playlists

    /// A reference to a ListenBrainz playlist (metadata only — tracks are fetched
    /// separately via `playlistTracks(mbid:token:)`).
    public struct PlaylistRef: Sendable {
        public let mbid: String
        public let title: String
    }

    /// A single track inside a ListenBrainz playlist.
    public struct PlaylistTrack: Sendable {
        public let title: String
        public let artist: String?
        public let album: String?
    }

    /// Resolve the username that owns `token` via GET /1/validate-token.
    /// Returns nil when the token is empty/invalid.
    public func resolveUsername(token: String) async -> String? {
        guard !token.isEmpty, let data = await get("/1/validate-token", token: token) else { return nil }
        struct Response: Decodable { let valid: Bool?; let user_name: String? }
        guard let r = try? JSONDecoder().decode(Response.self, from: data),
              r.valid == true, let name = r.user_name, !name.isEmpty else { return nil }
        return name
    }

    /// All playlists visible to the user: the ones they created plus (optionally)
    /// the LB-generated "created for you" playlists (Weekly Jams, Daily Jams, …).
    /// De-duplicated by MBID.
    public func userPlaylists(username: String, token: String,
                              includeCreatedFor: Bool = true) async -> [PlaylistRef] {
        let user = username.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? username
        // LB defaults to 25 per page; ask for the max (100) so we don't silently
        // drop playlists for users with a large collection.
        var refs = await fetchPlaylistList("/1/user/\(user)/playlists?count=100", token: token)
        if includeCreatedFor {
            refs += await fetchPlaylistList("/1/user/\(user)/playlists/createdfor?count=100", token: token)
        }
        var seen = Set<String>()
        return refs.filter { !$0.mbid.isEmpty && seen.insert($0.mbid).inserted }
    }

    /// Fetch the tracks of one playlist via GET /1/playlist/{mbid}. Tracks without
    /// a title are dropped.
    public func playlistTracks(mbid: String, token: String) async -> [PlaylistTrack] {
        let id = mbid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? mbid
        guard let data = await get("/1/playlist/\(id)", token: token) else { return [] }
        guard let resp = try? JSONDecoder().decode(JSPFFull.self, from: data) else { return [] }
        return (resp.playlist.track ?? []).compactMap { t in
            guard let title = t.title, !title.isEmpty else { return nil }
            let artist = t.creator?.isEmpty == false ? t.creator : nil
            let album = t.album?.isEmpty == false ? t.album : nil
            return PlaylistTrack(title: title, artist: artist, album: album)
        }
    }

    // MARK: - Radio / discovery (discovery engine)

    public enum RadioMode: String, Sendable { case easy, medium, hard }

    /// A similar artist surfaced by LB Radio, position-decay scored (first ≈ 0.97,
    /// floors at 0.3 by position 24 — LB's radio endpoint gives no numeric score).
    public struct RadioArtist: Sendable { public let name: String; public let mbid: String; public let score: Double }

    /// `GET /1/lb-radio/artist/{mbid}` — ListenBrainz's own similar-artist radio,
    /// independent of Last.fm's graph. Response is keyed by (arbitrary) recording
    /// group; every value is a list of recordings from ONE similar artist, so we
    /// flatten + dedupe by that artist's mbid, excluding the seed itself.
    public func artistRadio(mbid: String, mode: RadioMode = .medium, token: String) async -> [RadioArtist] {
        guard !mbid.isEmpty else { return [] }
        let path = "/1/lb-radio/artist/\(mbid)?mode=\(mode.rawValue)&max_similar_artists=25&max_recordings_per_artist=2&pop_begin=0&pop_end=100"
        guard let data = await get(path, token: token),
              let res = try? JSONDecoder().decode([String: [RadioRecording]].self, from: data) else { return [] }
        var seen = Set<String>()
        var out: [RadioArtist] = []
        var position = 0
        for recordings in res.values {
            for r in recordings {
                guard r.similar_artist_mbid != mbid, seen.insert(r.similar_artist_mbid).inserted else { continue }
                position += 1
                out.append(RadioArtist(name: r.similar_artist_name, mbid: r.similar_artist_mbid,
                                       score: max(0.3, 1 - Double(position) * 0.03)))
            }
        }
        return out
    }

    private struct RadioRecording: Decodable {
        let similar_artist_mbid: String
        let similar_artist_name: String
    }

    public struct SimilarUser: Sendable { public let username: String; public let similarity: Double }

    /// `GET /1/user/{username}/similar-users` — the LB social graph: users whose
    /// listening overlaps yours, most similar first.
    public func similarUsers(username: String, token: String) async -> [SimilarUser] {
        let user = username.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? username
        guard let data = await get("/1/user/\(user)/similar-users", token: token) else { return [] }
        struct Response: Decodable { struct U: Decodable { let user_name: String; let similarity: Double }; let payload: [U]? }
        guard let r = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        return (r.payload ?? []).map { SimilarUser(username: $0.user_name, similarity: $0.similarity) }
            .sorted { $0.similarity > $1.similarity }
    }

    public struct LBTopArtist: Sendable { public let name: String; public let mbid: String?; public let playCount: Int }

    /// `GET /1/stats/user/{username}/artists?range=` — any user's top artists (used
    /// both to seed User Radio and to read a similar user's taste). 404/empty when
    /// LB hasn't computed stats for that user yet.
    public func topArtists(username: String, range: String = "month", token: String) async -> [LBTopArtist] {
        let user = username.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? username
        guard let data = await get("/1/stats/user/\(user)/artists?range=\(range)", token: token) else { return [] }
        struct Response: Decodable {
            struct A: Decodable { let artist_name: String; let artist_mbid: String?; let listen_count: Int }
            struct Payload: Decodable { let artists: [A]? }
            let payload: Payload?
        }
        guard let r = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        return (r.payload?.artists ?? []).map {
            LBTopArtist(name: $0.artist_name, mbid: ($0.artist_mbid?.isEmpty == false) ? $0.artist_mbid : nil, playCount: $0.listen_count)
        }
    }

    /// A new/upcoming release from an artist the user listens to.
    public struct FreshRelease: Sendable {
        public let artist: String
        public let album: String
        public let releaseGroupMbid: String?
        public let artistMbid: String?
        public let releaseDate: String?   // "YYYY-MM-DD" (may be in the future)
        public let primaryType: String?   // "Album", "Single", "EP", …
        public let secondaryType: String? // "Compilation", "Live", "Remix", …; nil for a studio album
        public let confidence: Int        // LB's listen-derived relevance score
    }

    /// `GET /1/user/{user}/fresh_releases?days=N` — LB's personalized new-release
    /// feed: releases from artists the user actually listens to (broader than the
    /// watchlist-only Release-Radar, which only covers followed artists). Response
    /// nests the list under `payload.releases`; sorted most-confident first here,
    /// capped at `maxCount`. Only the `days` query param is used (the one verified
    /// against the live endpoint) — everything else is filtered caller-side.
    public func freshReleases(username: String, token: String, days: Int = 60, maxCount: Int = 80) async -> [FreshRelease] {
        let user = username.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? username
        guard let data = await get("/1/user/\(user)/fresh_releases?days=\(days)", token: token) else { return [] }
        struct R: Decodable {
            let artist_credit_name: String?
            let artist_mbids: [String]?
            let release_name: String?
            let release_group_mbid: String?
            let release_group_primary_type: String?
            let release_group_secondary_type: String?
            let release_date: String?
            let confidence: Int?
        }
        struct Payload: Decodable { let releases: [R]? }
        struct Response: Decodable { let payload: Payload? }
        guard let r = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        let out: [FreshRelease] = (r.payload?.releases ?? []).compactMap { rel in
            guard let artist = rel.artist_credit_name, !artist.isEmpty,
                  let album = rel.release_name, !album.isEmpty else { return nil }
            return FreshRelease(artist: artist, album: album,
                                releaseGroupMbid: rel.release_group_mbid,
                                artistMbid: rel.artist_mbids?.first,
                                releaseDate: rel.release_date,
                                primaryType: rel.release_group_primary_type,
                                secondaryType: rel.release_group_secondary_type,
                                confidence: rel.confidence ?? 0)
        }
        return Array(out.sorted { $0.confidence > $1.confidence }.prefix(maxCount))
    }

    /// `GET /1/popularity/top-release-groups-for-artist/{mbid}`: an artist's albums as release-group ids, most played by all
    /// ListenBrainz users first. Kept for 30 days; [] when it can't be asked. ListenBrainz wants a token for this one.
    public func topReleaseGroups(artistMbid: String, token: String) async -> [String] {
        guard !artistMbid.isEmpty else { return [] }
        let key = "lb.toprg.\(artistMbid)"
        struct R: Decodable { let release_group_mbid: String? }
        if let data = await DiscoveryHTTPCache.shared.data(forKey: key, ttl: 30 * 24 * 3600),
           let ids = try? JSONDecoder().decode([String].self, from: data) { return ids }
        guard !token.isEmpty,
              let data = await get("/1/popularity/top-release-groups-for-artist/\(artistMbid)", token: token),
              let rows = try? JSONDecoder().decode([R].self, from: data) else { return [] }
        let ids = rows.compactMap(\.release_group_mbid)
        if !ids.isEmpty, let data = try? JSONEncoder().encode(ids) { await DiscoveryHTTPCache.shared.store(data, forKey: key) }
        return ids
    }

    // MARK: - Loved tracks (feedback score 1) — for the loves → likes import

    public struct LovedTrack: Sendable {
        public let title: String
        public let artist: String
    }

    /// All tracks the user "loved" on ListenBrainz, with metadata so they can
    /// be matched to library tracks by title + artist (we don't store per-track
    /// MBIDs). Paginated; capped at `maxCount`.
    public func lovedTracks(username: String, token: String, maxCount: Int = 2000) async -> [LovedTrack] {
        struct Meta: Decodable { let track_name: String?; let artist_name: String? }
        struct Item: Decodable { let score: Int?; let track_metadata: Meta? }
        struct Page: Decodable { let feedback: [Item]?; let total_count: Int? }
        var out: [LovedTrack] = []
        var offset = 0
        let pageSize = 100
        while out.count < maxCount {
            guard let data = await get(
                "/1/feedback/user/\(username)/get-feedback?score=1&metadata=true&count=\(pageSize)&offset=\(offset)",
                token: token) else {
                // A mid-pagination read failure returns a PARTIAL set — make that
                // visible rather than presenting it as the complete loved list.
                if offset > 0 { Log.warning("ListenBrainz lovedTracks: page read failed at offset \(offset) — returning \(out.count) (partial)", category: .network) }
                break
            }
            guard let page = try? JSONDecoder().decode(Page.self, from: data),
                  let items = page.feedback, !items.isEmpty else { break }
            for i in items {
                guard let m = i.track_metadata, let t = m.track_name, let a = m.artist_name,
                      !t.isEmpty, !a.isEmpty else { continue }
                out.append(LovedTrack(title: t, artist: a))
            }
            offset += items.count
            if let total = page.total_count, offset >= total { break }
        }
        return out
    }

    // MARK: - Internal

    private func fetchPlaylistList(_ path: String, token: String) async -> [PlaylistRef] {
        guard let data = await get(path, token: token) else { return [] }
        guard let resp = try? JSONDecoder().decode(JSPFList.self, from: data) else { return [] }
        return (resp.playlists ?? []).compactMap { wrapper in
            let mbid = Self.mbid(from: wrapper.playlist.identifier?.value ?? "")
            guard !mbid.isEmpty else { return nil }
            return PlaylistRef(mbid: mbid, title: wrapper.playlist.title ?? "ListenBrainz-playlist")
        }
    }

    private func get(_ path: String, token: String) async -> Data? {
        guard let url = URL(string: apiBase + path) else { return nil }
        var req = URLRequest(url: url)
        // What somebody plays is public at ListenBrainz: reading works without a token, only writing needs one.
        if !token.isEmpty { req.setValue("Token \(token)", forHTTPHeaderField: "Authorization") }
        req.timeoutInterval = 20
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    /// Extract the playlist MBID from a JSPF identifier URL
    /// (e.g. "https://listenbrainz.org/playlist/<mbid>" → "<mbid>").
    private static func mbid(from identifier: String) -> String {
        identifier.split(separator: "/").last.map(String.init) ?? ""
    }

    // MARK: - JSPF decoding (only the fields we need; `extension` maps are ignored)

    /// JSPF `identifier` is a URI string at the playlist level but an array at the
    /// track level — accept either so decoding never throws on a shape mismatch.
    private struct FlexibleIdentifier: Decodable {
        let value: String
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let s = try? c.decode(String.self) { value = s }
            else if let a = try? c.decode([String].self) { value = a.first ?? "" }
            else { value = "" }
        }
    }

    private struct JSPFList: Decodable {
        struct Wrapper: Decodable { let playlist: Meta }
        struct Meta: Decodable {
            let title: String?
            let identifier: FlexibleIdentifier?
        }
        let playlists: [Wrapper]?
    }

    private struct JSPFFull: Decodable {
        struct Body: Decodable { let track: [Track]? }
        struct Track: Decodable {
            let title: String?
            let creator: String?
            let album: String?
        }
        let playlist: Body
    }
}
