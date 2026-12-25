import Foundation

private struct RoonNowPlayingSnapshot: Sendable, Encodable {
    let title: String
    let artist: String?
    let album: String?
    let length: Int?
    let seekPosition: Double?
    let imageKey: String?

    enum CodingKeys: String, CodingKey {
        case title, artist, album, length
        case seekPosition = "seek_position"
        case imageKey = "image_key"
    }
}

private struct RoonZoneSnapshot: Sendable, Encodable {
    let zoneID: String
    let displayName: String
    let state: String
    let volume: Int?
    let isMuted: Bool
    let nowPlaying: RoonNowPlayingSnapshot?

    enum CodingKeys: String, CodingKey {
        case state, volume
        case zoneID = "zone_id"
        case displayName = "display_name"
        case isMuted = "is_muted"
        case nowPlaying = "now_playing"
    }
}

private struct RoonStatusSnapshot: Sendable, Encodable {
    let status: String
    let zones: [RoonZoneSnapshot]
}

private struct RoonNowZoneRow: Sendable, Encodable {
    let zoneID: String
    let displayName: String
    let state: String
    let title: String?
    let artist: String?
    let album: String?
    let imageKey: String?
    let seekPosition: Double?
    let length: Int?

    enum CodingKeys: String, CodingKey {
        case state, title, artist, album, length
        case zoneID = "zone_id"
        case displayName = "display_name"
        case imageKey = "image_key"
        case seekPosition = "seek_position"
    }
}

private struct RoonNowResponse: Sendable, Encodable {
    let zones: [RoonNowZoneRow]
}

extension UnifiedAPIRouter {

    static func audioMimeType(for path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "flac": return "audio/flac"
        case "mp3": return "audio/mpeg"
        case "m4a", "aac", "mp4": return "audio/mp4"
        case "wav", "wave": return "audio/wav"
        case "ogg": return "audio/ogg"
        case "opus": return "audio/opus"
        case "aiff", "aif": return "audio/aiff"
        default: return "application/octet-stream"
        }
    }

    func handleRoonAndLibraryRoutes(method: String, path: String, query: [String: String], body: Data) async -> (String, Data, String)? {
        // Library endpoints
        if method == "GET", path == "/api/library/stats" || path == "/api/library/stats/cached" {
            let total = (try? await database.trackCount()) ?? 0
            let genres = await database.topGenres(limit: 40)
            let moods = await database.allMoodNames()
            return Self.jsonResponse([
                "total_tracks": total,
                "genres": genres.map { ["genre": $0.genre, "count": $0.count] as [String: Any] },
                "moods": moods.prefix(40).map { ["mood": $0.mood, "count": $0.count] as [String: Any] },
            ])
        }

        if method == "GET", path == "/api/library/artists" {
            let q = query["q"] ?? ""
            let limit = min(500, Int(query["limit"] ?? "200") ?? 200)
            let client = await MainActor.run { RoonClient.shared }
            let rows = await client.searchArtists(query: q, limit: limit, offset: 0)
            return Self.jsonResponse(rows.map { r in
                [
                    "name": r.name,
                    "track_count": r.trackCount,
                    "album_count": r.albumCount,
                    "image_key": r.imageKey as Any,
                ] as [String: Any]
            })
        }

        if method == "GET", path == "/api/library/albums" {
            let q = query["q"] ?? ""
            let limit = min(500, Int(query["limit"] ?? "200") ?? 200)
            let client = await MainActor.run { RoonClient.shared }
            let rows = await client.searchAlbums(query: q, limit: limit, offset: 0)
            return Self.jsonResponse(rows.map { r in
                [
                    "album_key": r.albumKey,
                    "album": r.album,
                    "artist": r.artist as Any,
                    "year": r.year as Any,
                    "track_count": r.trackCount,
                    "image_key": r.imageKey as Any,
                ] as [String: Any]
            })
        }

        if method == "GET", path == "/api/library/search" {
            let q = (query["q"] ?? "").lowercased()
            let limit = min(200, max(1, Int(query["limit"] ?? "40") ?? 40))
            let rows = await database.unifiedTrackRows()
            let matches = rows.filter { t in
                q.isEmpty || t.title.lowercased().contains(q)
                    || t.artist.lowercased().contains(q)
                    || t.album.lowercased().contains(q)
            }.prefix(limit)
            return Self.jsonResponse(matches.map { t in
                [
                    "rating_key": t.id, "title": t.title, "artist": t.artist, "album": t.album,
                    "year": t.year as Any, "bpm": t.bpm as Any, "camelot": t.camelot as Any,
                    "energy": t.energy as Any, "image_key": t.imageKey as Any,
                    "duration_ms": t.duration.map { Int($0 * 1000) } as Any,
                ] as [String: Any]
            })
        }

        if method == "POST", path == "/api/library/sync" {
            await MainActor.run {
                let c = RoonClient.shared
                if c.plexLinked { Task { await c.runPlexSync() } }
                else { c.startSync() }
            }
            return Self.jsonResponse(["started": true])
        }

        // Browser audio preview (local file path from library DB or AnalyzerBridge; Range handled in LibraryShareServer.send)
        if method == "GET", path.hasPrefix("/api/audio/") {
            let rawID = String(path.dropFirst("/api/audio/".count)).removingPercentEncoding ?? ""
            guard !rawID.isEmpty, !rawID.contains(".."), !rawID.contains("\0") else {
                return Self.errorResponse("400 Bad Request", "Invalid track ID")
            }
            let altID = rawID.hasPrefix("plex::") ? String(rawID.dropFirst(6)) : "plex::\(rawID)"
            let rows = await database.unifiedTrackRows()
            let track = rows.first { $0.id == rawID || $0.id == altID || $0.matchKey == rawID }
            let resolvedPath: String? = track?.filePath.flatMap { $0.isEmpty ? nil : $0 }
                ?? track?.matchKey.flatMap { bridge.audioFilePath?($0) }
                ?? bridge.audioFilePath?(rawID)
            guard let filePath = resolvedPath, !filePath.isEmpty else {
                return Self.errorResponse("404 Not Found", "Audio file not found")
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: filePath, isDirectory: &isDir), !isDir.boolValue,
                  let data = try? Data(contentsOf: URL(fileURLWithPath: filePath), options: .mappedIfSafe) else {
                return Self.errorResponse("404 Not Found", "Audio file unreadable")
            }
            return ("200 OK", data, Self.audioMimeType(for: filePath))
        }

        // Artwork proxy (avoids exposing Plex token to browser)
        if method == "GET", path.hasPrefix("/api/art/") {
            let rawID = String(path.dropFirst("/api/art/".count)).removingPercentEncoding ?? ""
            let key = rawID.hasPrefix("plex::") ? String(rawID.dropFirst(6)) : rawID
            if let plex = await Self.currentPlexClient(),
               let data = try? await plex.albumArtData(albumRatingKey: key, size: Int(query["size"] ?? "300") ?? 300) {
                return ("200 OK", data, "image/jpeg")
            }
            return ("404 Not Found", Data(), "text/plain")
        }

        // Roon status, zones, Now Playing & playback control
        if method == "GET", path == "/api/roon" {
            let snapshot: RoonStatusSnapshot = await MainActor.run {
                let c = RoonClient.shared
                let zones: [RoonZoneSnapshot] = c.zones.map { z in
                    let vol = z.outputs.first?.volume
                    let np = z.nowPlaying.map { item in
                        RoonNowPlayingSnapshot(
                            title: item.title,
                            artist: item.artist,
                            album: item.album,
                            length: item.length,
                            seekPosition: z.seekPosition,
                            imageKey: item.imageKey
                        )
                    }
                    return RoonZoneSnapshot(
                        zoneID: z.id,
                        displayName: z.displayName,
                        state: z.state.rawValue,
                        volume: vol?.value,
                        isMuted: vol?.isMuted ?? false,
                        nowPlaying: np
                    )
                }
                return RoonStatusSnapshot(
                    status: c.connectionState.isConnected ? "connected" : "disconnected",
                    zones: zones
                )
            }
            return Self.encodableResponse(snapshot)
        }

        if method == "GET", path == "/api/roon/now" {
            let response: RoonNowResponse = await MainActor.run {
                let zones = RoonClient.shared.zones.map { z in
                    RoonNowZoneRow(
                        zoneID: z.id,
                        displayName: z.displayName,
                        state: z.state.rawValue,
                        title: z.nowPlaying?.title,
                        artist: z.nowPlaying?.artist,
                        album: z.nowPlaying?.album,
                        imageKey: z.nowPlaying?.imageKey,
                        seekPosition: z.seekPosition,
                        length: z.nowPlaying?.length
                    )
                }
                return RoonNowResponse(zones: zones)
            }
            return Self.encodableResponse(response)
        }

        if method == "GET", path == "/api/roon/playlist" {
            let title = query["title"] ?? ""
            return Self.jsonResponse(["found": false, "titles": [], "note": "Playlists synced via M3U8: \(title)"])
        }

        if method == "POST", path == "/api/roon/play" {
            let d = Self.parseJSONBody(body)
            let zoneID = (d["zone_id"] as? String) ?? ""
            var title = d["title"] as? String
            if let sid = d["schedule_id"] as? String, let sched = await database.getScheduledMix(id: sid) {
                title = sched.playlistTitle
            }
            guard !zoneID.isEmpty, let title, !title.isEmpty else {
                return Self.errorResponse("400 Bad Request", "zone_id and title/schedule_id required")
            }
            runLog.write(kind: "roon", record: ["zone_id": zoneID, "title": title, "shuffle": d["shuffle"] as? Bool ?? false, "ok": true])
            let cmd: [String: Any] = ["action": "play_playlist", "zone_id": zoneID, "name": title]
            if let cmdData = try? JSONSerialization.data(withJSONObject: cmd) {
                let client = await MainActor.run { RoonClient.shared }
                _ = await client.runRemoteCommandData(cmdData)
            }
            return Self.jsonResponse(["playing": title])
        }

        if method == "POST", path == "/api/roon/control" {
            let d = Self.parseJSONBody(body)
            guard let zoneID = d["zone_id"] as? String, let action = d["action"] as? String else {
                return Self.errorResponse("400 Bad Request", "zone_id and action required")
            }
            let cmd: [String: Any] = ["action": action, "zone_id": zoneID]
            let client = await MainActor.run { RoonClient.shared }
            let ok = await client.runRemoteCommandData(
                (try? JSONSerialization.data(withJSONObject: cmd)) ?? Data()
            )
            return ok ? Self.jsonResponse(["ok": true, "action": action])
                      : Self.errorResponse("409 Conflict", "Roon control failed")
        }

        if method == "POST", path == "/api/roon/volume" {
            let d = Self.parseJSONBody(body)
            guard let zoneID = d["zone_id"] as? String else {
                return Self.errorResponse("400 Bad Request", "zone_id required")
            }
            let how = (d["how"] as? String) ?? "absolute"
            let value = (d["value"] as? Double) ?? 0
            let cmd: [String: Any] = [
                "action": how == "mute" ? "mute" : (how == "unmute" ? "unmute" : "set_volume"),
                "zone_id": zoneID,
                "value": value,
            ]
            let client = await MainActor.run { RoonClient.shared }
            _ = await client.runRemoteCommandData(
                (try? JSONSerialization.data(withJSONObject: cmd)) ?? Data()
            )
            return Self.jsonResponse(["ok": true])
        }

        if method == "POST", path == "/api/roon/play-album" {
            let d = Self.parseJSONBody(body)
            guard let zoneID = d["zone_id"] as? String, let artist = d["artist"] as? String else {
                return Self.errorResponse("400 Bad Request", "zone_id and artist required")
            }
            let album = (d["album"] as? String) ?? ""
            let title = (d["title"] as? String) ?? ""
            let cmd: [String: Any] = title.isEmpty
                ? ["action": "play_album", "zone_id": zoneID, "artist": artist, "album": album]
                : ["action": "play_track", "zone_id": zoneID, "artist": artist, "title": title, "album": album]
            let client = await MainActor.run { RoonClient.shared }
            _ = await client.runRemoteCommandData(
                (try? JSONSerialization.data(withJSONObject: cmd)) ?? Data()
            )
            return Self.jsonResponse(["playing": title.isEmpty ? "\(artist) - \(album)" : "\(artist) - \(title)"])
        }

        return nil
    }
}
