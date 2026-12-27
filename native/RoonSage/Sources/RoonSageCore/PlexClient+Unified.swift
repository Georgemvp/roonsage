import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
// MARK: - Plex CRUD, moods, ratings, artwork & playback clients (Unified backend)

extension PlexClient {

    public struct MoodTag: Sendable, Equatable {
        public let id: String
        public let title: String
        public init(id: String, title: String) {
            self.id = id
            self.title = title
        }
    }

    public struct PlaylistSummary: Sendable, Codable, Equatable {
        public let id: String
        public let title: String
        public let summary: String?
        public let leafCount: Int
        public let durationMs: Int?
        public let thumb: String?
        public let updatedAt: Int?

        public init(
            id: String,
            title: String,
            summary: String? = nil,
            leafCount: Int = 0,
            durationMs: Int? = nil,
            thumb: String? = nil,
            updatedAt: Int? = nil
        ) {
            self.id = id
            self.title = title
            self.summary = summary
            self.leafCount = leafCount
            self.durationMs = durationMs
            self.thumb = thumb
            self.updatedAt = updatedAt
        }
    }

    public struct PlaylistResult: Sendable, Codable, Equatable {
        public let id: String
        public let title: String
        public let trackCount: Int
    }

    public struct ClientDevice: Sendable, Codable, Equatable {
        public let id: String
        public let name: String
        public let product: String?
        public let platform: String?
        public let address: String?
        public let port: Int?
    }

    // MARK: - Identity

    /// Returns this Plex server's `machineIdentifier` (`GET /identity`).
    public func machineIdentifier() async throws -> String {
        let (data, _) = try await requestData(method: "GET", path: "/identity", query: [], acceptJSON: true)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let mc = json["MediaContainer"] as? [String: Any],
              let id = Self.stringValue(mc["machineIdentifier"]) else {
            throw PlexError.malformedResponse("/identity: missing machineIdentifier")
        }
        return id
    }

    // MARK: - Moods

    /// Returns mood tags indexed by Plex sonic analysis for a music section.
    public func moodTags(inSection section: String) async throws -> [MoodTag] {
        let json = try await requestJSON(method: "GET", path: "/library/sections/\(section)/mood",
                                         query: [URLQueryItem(name: "type", value: "10")])
        guard let mc = json["MediaContainer"] as? [String: Any],
              let dirs = mc["Directory"] as? [[String: Any]] else {
            return []
        }
        return dirs.compactMap { d in
            guard let id = Self.stringValue(d["key"]),
                  let title = Self.stringValue(d["title"]) else { return nil }
            return MoodTag(id: id, title: title)
        }
    }

    /// Returns all track `ratingKey`s carrying a given Plex mood tag ID.
    public func trackRatingKeys(inSection section: String, moodID: String) async throws -> [String] {
        let json = try await requestJSON(method: "GET", path: "/library/sections/\(section)/all",
                                         query: [
                                             URLQueryItem(name: "type", value: "10"),
                                             URLQueryItem(name: "mood", value: moodID),
                                             URLQueryItem(name: "includeCollections", value: "0")
                                         ])
        guard let mc = json["MediaContainer"] as? [String: Any],
              let items = mc["Metadata"] as? [[String: Any]] else {
            return []
        }
        return items.compactMap { Self.stringValue($0["ratingKey"]) }
    }

    // MARK: - Playlists CRUD

    public func playlists() async throws -> [PlaylistSummary] {
        let json = try await requestJSON(method: "GET", path: "/playlists",
                                         query: [URLQueryItem(name: "playlistType", value: "audio")])
        guard let mc = json["MediaContainer"] as? [String: Any],
              let items = mc["Metadata"] as? [[String: Any]] else {
            return []
        }
        return items.compactMap { d in
            guard let id = Self.stringValue(d["ratingKey"]),
                  let title = Self.stringValue(d["title"]) else { return nil }
            return PlaylistSummary(
                id: id,
                title: title,
                summary: Self.stringValue(d["summary"]),
                leafCount: Self.intValue(d["leafCount"]) ?? 0,
                durationMs: Self.intValue(d["duration"]),
                thumb: Self.stringValue(d["thumb"]) ?? Self.stringValue(d["composite"]),
                updatedAt: Self.intValue(d["updatedAt"])
            )
        }
    }

    public func playlistTrackKeys(playlistID: String) async throws -> [String] {
        let json = try await requestJSON(method: "GET", path: "/playlists/\(playlistID)/items", query: [])
        guard let mc = json["MediaContainer"] as? [String: Any],
              let items = mc["Metadata"] as? [[String: Any]] else {
            return []
        }
        return items.compactMap { Self.stringValue($0["ratingKey"]) }
    }

    /// Creates a new audio playlist in Plex with the given ordered track `ratingKey`s.
    public func createPlaylist(
        title: String,
        ratingKeys: [String],
        summary: String? = nil
    ) async throws -> PlaylistResult {
        guard !ratingKeys.isEmpty else {
            throw PlexError.malformedResponse("Cannot create empty playlist")
        }
        let machineID = try await machineIdentifier()
        let keyList = ratingKeys.joined(separator: ",")
        let uri = "server://\(machineID)/com.plexapp.plugins.library/library/metadata/\(keyList)"
        let json = try await requestJSON(
            method: "POST",
            path: "/playlists",
            query: [
                URLQueryItem(name: "type", value: "audio"),
                URLQueryItem(name: "title", value: title),
                URLQueryItem(name: "smart", value: "0"),
                URLQueryItem(name: "uri", value: uri)
            ]
        )
        guard let mc = json["MediaContainer"] as? [String: Any],
              let created = (mc["Metadata"] as? [[String: Any]])?.first,
              let id = Self.stringValue(created["ratingKey"]) else {
            throw PlexError.malformedResponse("POST /playlists returned no ratingKey")
        }
        if let summary, !summary.isEmpty {
            _ = try? await requestData(
                method: "PUT",
                path: "/playlists/\(id)",
                query: [URLQueryItem(name: "summary", value: summary)],
                acceptJSON: true
            )
        }
        return PlaylistResult(id: id, title: title, trackCount: ratingKeys.count)
    }

    /// Replaces the items of a Plex playlist, preserving shared items where possible and keeping the requested order.
    public func updatePlaylist(
        playlistID: String,
        ratingKeys: [String],
        summary: String? = nil
    ) async throws {
        let existingJSON = try await requestJSON(method: "GET", path: "/playlists/\(playlistID)/items", query: [])
        let existingItems = ((existingJSON["MediaContainer"] as? [String: Any])?["Metadata"] as? [[String: Any]]) ?? []
        let wantedSet = Set(ratingKeys)
        var existingByKey: [String: String] = [:]
        var toRemove: [String] = []
        for item in existingItems {
            guard let rk = Self.stringValue(item["ratingKey"]),
                  let itemID = Self.stringValue(item["playlistItemID"]) else { continue }
            if wantedSet.contains(rk), existingByKey[rk] == nil {
                existingByKey[rk] = itemID
            } else {
                toRemove.append(itemID)
            }
        }
        let missingKeys = ratingKeys.filter { existingByKey[$0] == nil }
        if !missingKeys.isEmpty {
            let machineID = try await machineIdentifier()
            let uri = "server://\(machineID)/com.plexapp.plugins.library/library/metadata/\(missingKeys.joined(separator: ","))"
            _ = try await requestData(method: "PUT", path: "/playlists/\(playlistID)/items",
                                      query: [URLQueryItem(name: "uri", value: uri)], acceptJSON: true)
        }
        // Re-fetch to move items into the exact requested order.
        let freshJSON = try await requestJSON(method: "GET", path: "/playlists/\(playlistID)/items", query: [])
        let freshItems = ((freshJSON["MediaContainer"] as? [String: Any])?["Metadata"] as? [[String: Any]]) ?? []
        var freshIDs: [String: String] = [:]
        for item in freshItems {
            if let rk = Self.stringValue(item["ratingKey"]),
               let itemID = Self.stringValue(item["playlistItemID"]),
               freshIDs[rk] == nil {
                freshIDs[rk] = itemID
            }
        }
        // Plex skips keys it does not know without an error, so count what really landed.
        let landed = ratingKeys.filter { freshIDs[$0] != nil }.count
        guard landed * 10 >= Set(ratingKeys).count * 9 else {
            throw PlexError.malformedResponse("maar \(landed) van de \(ratingKeys.count) nummers staan in de playlist")
        }
        // Only now drop the old ones: a failure above leaves the previous playlist playable.
        for itemID in toRemove {
            _ = try await requestData(method: "DELETE", path: "/playlists/\(playlistID)/items/\(itemID)",
                                      query: [], acceptJSON: false)
        }
        var previousItemID: String?
        for rk in ratingKeys {
            guard let itemID = freshIDs[rk] else { continue }
            var query: [URLQueryItem] = []
            if let after = previousItemID {
                query.append(URLQueryItem(name: "after", value: after))
            }
            _ = try? await requestData(method: "PUT",
                                       path: "/playlists/\(playlistID)/items/\(itemID)/move",
                                       query: query,
                                       acceptJSON: false)
            previousItemID = itemID
        }
        if let summary {
            _ = try? await requestData(
                method: "PUT",
                path: "/playlists/\(playlistID)",
                query: [URLQueryItem(name: "summary", value: summary)],
                acceptJSON: true
            )
        }
    }

    public func renamePlaylist(playlistID: String, title: String) async throws {
        _ = try await requestData(
            method: "PUT",
            path: "/playlists/\(playlistID)",
            query: [URLQueryItem(name: "title", value: title)],
            acceptJSON: true
        )
    }

    public func deletePlaylist(playlistID: String) async throws {
        _ = try await requestData(method: "DELETE", path: "/playlists/\(playlistID)", query: [], acceptJSON: false)
    }

    @discardableResult
    public func removeFromPlaylist(playlistID: String, ratingKey: String) async throws -> Bool {
        let json = try await requestJSON(method: "GET", path: "/playlists/\(playlistID)/items", query: [])
        let items = ((json["MediaContainer"] as? [String: Any])?["Metadata"] as? [[String: Any]]) ?? []
        var removed = false
        for item in items where Self.stringValue(item["ratingKey"]) == ratingKey {
            if let itemID = Self.stringValue(item["playlistItemID"]) {
                _ = try await requestData(method: "DELETE", path: "/playlists/\(playlistID)/items/\(itemID)",
                                          query: [], acceptJSON: false)
                removed = true
            }
        }
        return removed
    }

    // MARK: - Ratings, Artwork & Posters

    /// Sets track rating on a 0–10 scale (`nil` resets/clears rating).
    public func rateTrack(ratingKey: String, rating: Double?) async throws {
        let value = rating.map { String($0) } ?? "-1"
        _ = try await requestData(
            method: "PUT",
            path: "/:/rate",
            query: [
                URLQueryItem(name: "key", value: ratingKey),
                URLQueryItem(name: "identifier", value: "com.plexapp.plugins.library"),
                URLQueryItem(name: "rating", value: value)
            ],
            acceptJSON: false
        )
    }

    public func uploadPlaylistPoster(playlistID: String, pngData: Data) async throws {
        _ = try await requestData(
            method: "POST",
            path: "/library/metadata/\(playlistID)/posters",
            query: [],
            body: pngData,
            contentType: "image/png",
            acceptJSON: false
        )
    }

    public func albumArtData(albumRatingKey: String, size: Int = 300) async throws -> Data? {
        let s = max(64, min(1200, size))
        let thumbPath = "/library/metadata/\(albumRatingKey)/thumb"
        do {
            let (data, _) = try await requestData(
                method: "GET",
                path: "/photo/:/transcode",
                query: [
                    URLQueryItem(name: "width", value: "\(s)"),
                    URLQueryItem(name: "height", value: "\(s)"),
                    URLQueryItem(name: "minSize", value: "1"),
                    URLQueryItem(name: "upscale", value: "1"),
                    URLQueryItem(name: "url", value: thumbPath)
                ],
                acceptJSON: false
            )
            return data.isEmpty ? nil : data
        } catch {
            return nil
        }
    }

    // MARK: - Playable Clients & Play Queue

    public func playableClients() async throws -> [ClientDevice] {
        let json = try await requestJSON(method: "GET", path: "/clients", query: [])
        guard let mc = json["MediaContainer"] as? [String: Any],
              let servers = mc["Server"] as? [[String: Any]] else {
            return []
        }
        return servers.compactMap { s in
            guard let id = Self.stringValue(s["machineIdentifier"]),
                  let name = Self.stringValue(s["name"]) else { return nil }
            return ClientDevice(
                id: id,
                name: name,
                product: Self.stringValue(s["product"]),
                platform: Self.stringValue(s["platform"]),
                address: Self.stringValue(s["address"]),
                port: Self.intValue(s["port"])
            )
        }
    }

    public func playQueue(clientID: String, ratingKeys: [String], shuffle: Bool = false) async throws -> String? {
        guard !ratingKeys.isEmpty else { return nil }
        let machineID = try await machineIdentifier()
        let uri = "server://\(machineID)/com.plexapp.plugins.library/library/metadata/\(ratingKeys.joined(separator: ","))"
        let json = try await requestJSON(
            method: "POST",
            path: "/playQueues",
            query: [
                URLQueryItem(name: "type", value: "audio"),
                URLQueryItem(name: "continuous", value: "0"),
                URLQueryItem(name: "shuffle", value: shuffle ? "1" : "0"),
                URLQueryItem(name: "uri", value: uri)
            ]
        )
        guard let mc = json["MediaContainer"] as? [String: Any],
              let queueID = Self.stringValue(mc["playQueueID"]) else {
            return nil
        }
        let clients = try await playableClients()
        if let target = clients.first(where: { $0.id == clientID }),
           let addr = target.address, let port = target.port {
            var comps = URLComponents()
            comps.scheme = "http"
            comps.host = addr
            comps.port = port
            comps.path = "/player/playback/playMedia"
            comps.queryItems = [
                URLQueryItem(name: "type", value: "music"),
                URLQueryItem(name: "containerKey", value: "/playQueues/\(queueID)"),
                URLQueryItem(name: "machineIdentifier", value: machineID),
                URLQueryItem(name: "protocol", value: baseURL.scheme ?? "http"),
                URLQueryItem(name: "address", value: baseURL.host ?? "127.0.0.1"),
                URLQueryItem(name: "port", value: "\(baseURL.port ?? 32400)"),
                URLQueryItem(name: "token", value: token)
            ]
            if let url = comps.url {
                var req = URLRequest(url: url)
                req.timeoutInterval = 15
                req.setValue(clientID, forHTTPHeaderField: "X-Plex-Target-Client-Identifier")
                _ = try? await session.data(for: req)
            }
        }
        return queueID
    }

    // MARK: - Internal HTTP helpers

    private func requestJSON(
        method: String,
        path: String,
        query: [URLQueryItem]
    ) async throws -> [String: Any] {
        let (data, _) = try await requestData(method: method, path: path, query: query, acceptJSON: true)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PlexError.malformedResponse("\(method) \(path): not a JSON object")
        }
        return json
    }

    private func requestData(
        method: String,
        path: String,
        query: [URLQueryItem],
        body: Data? = nil,
        contentType: String? = nil,
        acceptJSON: Bool
    ) async throws -> (Data, Int) {
        guard var comps = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw PlexError.badURL(path)
        }
        if !query.isEmpty { comps.queryItems = query }
        guard let url = comps.url else { throw PlexError.badURL(path) }

        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 30
        if acceptJSON { req.setValue("application/json", forHTTPHeaderField: "Accept") }
        if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        req.setValue(token, forHTTPHeaderField: "X-Plex-Token")
        req.httpBody = body

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw PlexError.transport(error.localizedDescription)
        }
        guard let code = (response as? HTTPURLResponse)?.statusCode else {
            throw PlexError.malformedResponse("no HTTP response for \(method) \(path)")
        }
        guard (200..<300).contains(code) else { throw PlexError.http(code) }
        return (data, code)
    }
}
