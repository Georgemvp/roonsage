import AudioAnalysis
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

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
            let numbers = await numbers()
            let genres = await database.topGenres(limit: 400)
            let moods = await database.allMoodNames()
            return Self.jsonResponse([
                "total_tracks": numbers.plexTracks,
                "genres": genres.map { ["genre": $0.genre, "name": $0.genre, "count": $0.count] as [String: Any] },
                "decades": numbers.decades.map { ["name": $0.name, "count": $0.count] as [String: Any] },
                "moods": moods.prefix(40).map { ["mood": $0.mood, "count": $0.count] as [String: Any] },
            ])
        }

        if method == "GET", path == "/api/library/status" {
            let numbers = await numbers()
            let (syncing, problem) = await MainActor.run {
                (RoonClient.shared.isSyncing || RoonClient.shared.plexSyncRunning, RoonClient.shared.plexLastSyncMessage)
            }
            let last = ["plex_synced_at", "last_sync"].compactMap { (try? database.syncStateValue(forKey: $0))}.first
            return Self.jsonResponse([
                "track_count": numbers.plexTracks, "is_syncing": syncing,
                "synced_at": Self.orNull(last),
                "plex_connected": await plexConnected(), "needs_resync": false, "interrupted": false, "error": Self.orNull(problem),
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
            let limit = min(200, max(1, Int(query["limit"] ?? "40") ?? 40))
            let theme = (query["theme"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var found: [UnifiedTrackMeta]
            if !theme.isEmpty {
                let themeIDs = await database.searchTrackIDsByLyricTheme(theme, limit: limit)
                let byID = await database.unifiedTracks(ids: themeIDs)
                found = themeIDs.compactMap { byID[$0] }
            } else {
                let q = query["q"] ?? ""
                found = await database.searchUnifiedTracks(q, limit: limit)
                if found.count < limit, q.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3 {
                    let themeIDs = await database.searchTrackIDsByLyricTheme(q, limit: limit - found.count)
                    if !themeIDs.isEmpty {
                        let seenIDs = Set(found.map(\.id))
                        let extraIDs = themeIDs.filter { !seenIDs.contains($0) }
                        if !extraIDs.isEmpty {
                            let byID = await database.unifiedTracks(ids: extraIDs)
                            for id in extraIDs {
                                if let track = byID[id] { found.append(track) }
                            }
                        }
                    }
                }
            }
            return Self.jsonResponse(found.map { t in
                Self.trackDict(t).merging(["art_url": "/api/art/\(t.albumKey ?? t.id)"]) { a, _ in a }
            })
        }

        if method == "POST", path == "/api/library/sync" {
            await MainActor.run {
                let c = RoonClient.shared
                // The server reads Plex's own key on this Mac, so "linked" (a sign-in on a phone) is not the question here.
                if LibraryMode.current.usesPlex && (c.plexSyncEnabled || c.plexLinked) { Task { await c.runPlexSync() } } else { c.startSync() }
            }
            return Self.jsonResponse(["started": true])
        }

        // Browser audio preview (local file path from library DB or AnalyzerBridge; Range handled in LibraryShareServer.send)
        if method == "GET", path.hasPrefix("/api/audio/") {
            let rawID = String(path.dropFirst("/api/audio/".count)).removingPercentEncoding ?? ""
            guard !rawID.isEmpty, !rawID.contains(".."), !rawID.contains("\0") else {
                return Self.errorResponse("400 Bad Request", "Invalid track ID")
            }
            guard let filePath = await audioPath(rawID: rawID) else {
                return Self.errorResponse("404 Not Found", "Audio file not found")
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: filePath, isDirectory: &isDir), !isDir.boolValue,
                  let data = try? Data(contentsOf: URL(fileURLWithPath: filePath), options: .mappedIfSafe) else {
                return Self.errorResponse("404 Not Found", "Audio file unreadable")
            }
            return ("200 OK", data, Self.audioMimeType(for: filePath))
        }

        // Artwork proxy (avoids exposing Plex token to browser; supports Roon Core images and local embedded/sidecar art)
        if method == "GET", path.hasPrefix("/api/art/") {
            let rawID = String(path.dropFirst("/api/art/".count)).removingPercentEncoding ?? ""
            let size = max(64, min(Int(query["size"] ?? "300") ?? 300, 1200))
            if rawID.hasPrefix("roon-img::") {
                let roonKey = String(rawID.dropFirst("roon-img::".count))
                guard Self.isSafeRoonImageKey(roonKey),
                      let art = await Self.fetchRoonArtwork(imageKey: roonKey, size: size) else {
                    return ("404 Not Found", Data(), "text/plain")
                }
                return ("200 OK", art.data, art.contentType)
            }
            // A track's own picture is often empty; its album has the cover.
            let id = TrackKey.internalID(rawID)
            let track = await database.unifiedTracks(ids: [id])[id]
            let album = track?.albumKey
            if let key = TrackKey.plexRatingKey(album ?? id), let plex = await plexClient(),
               let data = try? await plex.albumArtData(albumRatingKey: key, size: size) {
                return ("200 OK", data, "image/jpeg")
            }
            let artKey = track?.matchKey.flatMap { $0.isEmpty ? nil : $0 } ?? rawID
            if !artKey.isEmpty, let art = bridge.artworkData?(artKey, size) {
                return ("200 OK", art.data, art.contentType)
            }
            if let rk = track?.imageKey, Self.isSafeRoonImageKey(rk),
               let art = await Self.fetchRoonArtwork(imageKey: rk, size: size) {
                return ("200 OK", art.data, art.contentType)
            }
            return ("404 Not Found", Data(), "text/plain")
        }

        if let res = await handlePlayerRoutes(method: method, path: path, body: body) { return res }
        return await handleRoonRoutes(method: method, path: path, query: query, body: body)
    }

    // MARK: - Playing in the browser itself

    /// The file behind a track id. A moved file is found again through the analyzer.
    func audioPath(rawID: String) async -> String? {
        let id = TrackKey.internalID(rawID)
        return audioPath(track: await database.unifiedTracks(ids: [id])[id], rawID: rawID)
    }

    private func audioPath(track: UnifiedTrackMeta?, rawID: String) -> String? {
        let known = [track?.filePath, track?.matchKey.flatMap { bridge.audioFilePath?($0) }, bridge.audioFilePath?(rawID)]
            .compactMap { $0 }.filter { !$0.isEmpty }
        return known.first { FileManager.default.fileExists(atPath: $0) } ?? known.first
    }

    /// `/api/player/queue` turns what was chosen into tracks a browser can play; a Qobuz track without a file is only
    /// counted. `/api/player/listen` records a play once the browser says that it was long enough.
    private func handlePlayerRoutes(method: String, path: String, body: Data) async -> (String, Data, String)? {
        guard method == "POST", path == "/api/player/queue" || path == "/api/player/listen" else { return nil }
        let d = Self.parseJSONBody(body)

        if path == "/api/player/listen" {
            let id = TrackKey.internalID(d["rating_key"] as? String ?? "")
            guard let track = await database.unifiedTracks(ids: [id])[id] else {
                return Self.errorResponse("404 Not Found", "Unknown track")
            }
            let now = Int(Date().timeIntervalSince1970)
            let startedAt = min(now, max(now - 86_400, (d["started_at"] as? NSNumber)?.intValue ?? now))
            await ScrobbleCoordinator.finishedInBrowser(track, startedAt: startedAt, database: database)
            return Self.jsonResponse(["ok": true])
        }

        var tracks: [UnifiedTrackMeta] = []
        if let sid = d["schedule_id"] as? String {
            let runs = await database.scheduleRuns(scheduleID: sid)
            let ids = runs.lazy.compactMap { run -> [String]? in
                let ids = try? JSONDecoder().decode([String].self, from: Data((run.trackIDsJSON ?? "").utf8))
                return ids?.isEmpty == false ? ids : nil
            }.first ?? []
            tracks = await tracksInOrder(ids)
        } else if let keys = d["track_keys"] as? [String], !keys.isEmpty {
            tracks = await tracksInOrder(keys)
        } else if let scene = d["scene"] as? String {
            tracks = await sceneMix(scene)
        } else {
            tracks = await albumOrTrack(d)
        }
        guard !tracks.isEmpty else { return Self.errorResponse("404 Not Found", ServerText.say("Kies wat er moet spelen.", "Choose what to play.")) }
        let playable = tracks.filter { t in
            audioPath(track: t, rawID: t.id).map { FileManager.default.fileExists(atPath: $0) } ?? false
        }
        return Self.jsonResponse(["tracks": playable.map(Self.trackDict), "missing": tracks.count - playable.count])
    }

    /// What was asked for, every song once.
    private func tracksInOrder(_ keys: [String]) async -> [UnifiedTrackMeta] {
        let ids = keys.map(TrackKey.internalID)
        let byID = await database.unifiedTracks(ids: ids)
        return VarietyEngine.distinctSongs(ids.compactMap { byID[$0] })
    }

    /// `{artist, album}` is a whole album, `{artist, title}` one track.
    private func albumOrTrack(_ d: [String: Any]) async -> [UnifiedTrackMeta] {
        let artist = d["artist"] as? String ?? "", title = d["title"] as? String ?? ""
        guard title.isEmpty else { return [await database.libraryTrack(artist: artist, title: title)].compactMap { $0 } }
        // The same album can be there from Plex and from Roon: one copy of each song is enough.
        var seen: Set<String> = []
        return await database.albumTracks(artist: artist, album: d["album"] as? String ?? "")
            .filter { seen.insert(TrackIdentity.normalise($0.title)).inserted }
    }

    private static func isSafeRoonImageKey(_ key: String) -> Bool {
        guard !key.isEmpty else { return false }
        return key.unicodeScalars.allSatisfy { s in
            (s.value >= 48 && s.value <= 57)   // 0-9
                || (s.value >= 65 && s.value <= 90) // A-Z
                || (s.value >= 97 && s.value <= 122) // a-z
                || s == "-" || s == "_"
        }
    }

    private static func fetchRoonArtwork(imageKey: String, size: Int) async -> (data: Data, contentType: String)? {
        guard let url = await MainActor.run(body: { RoonClient.shared.imageURL(forKey: imageKey, size: size) }) else {
            return nil
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              http.statusCode == 200,
              !data.isEmpty else {
            return nil
        }
        let mime = (http.mimeType?.hasPrefix("image/") == true ? http.mimeType : nil) ?? "image/jpeg"
        return (data, mime)
    }

    // MARK: - Roon

    private static func roonFailure(_ error: Error) -> (String, Data, String) {
        let status = switch error {
        case RoonControlError.notConnected: "503 Service Unavailable"
        case RoonControlError.unknownZone, RoonControlError.unknownPlaylist, RoonControlError.notInLibrary: "404 Not Found"
        case RoonControlError.unknownAction, RoonControlError.noVolume: "400 Bad Request"
        default: "409 Conflict"
        }
        return errorResponse(status, error.localizedDescription)
    }

    private static func volumeDict(_ zone: Zone) -> Any {
        guard let out = zone.outputs.first(where: { $0.volume != nil }), let v = out.volume else { return NSNull() }
        let steps = v.type == "incremental"
        return ["output_id": out.id, "type": v.type ?? "number", "min": v.min, "max": v.max,
                "value": steps ? NSNull() : v.value as Any, "step": v.step, "is_muted": v.isMuted] as [String: Any]
    }

    private func handleRoonRoutes(method: String, path: String, query: [String: String], body: Data) async -> (String, Data, String)? {
        guard path == "/api/roon" || path.hasPrefix("/api/roon/") else { return nil }

        if method == "GET", path == "/api/roon" || path == "/api/roon/now" {
            let (zones, connState, queueZone, queueItems) = await MainActor.run {
                let c = RoonClient.shared
                return (c.zonesWithLiveSeek, c.connectionState, c.queueZoneID, c.queueItems)
            }
            if path == "/api/roon" {
                let connected = connState.isConnected
                let stateKey: String
                let coreName: Any
                let connectingHost: Any
                let stateError: Any
                let hint: Any
                switch connState {
                case .connected(let name):
                    stateKey = "connected"
                    coreName = name
                    connectingHost = NSNull()
                    stateError = NSNull()
                    hint = NSNull()
                case .awaitingAuthorization:
                    stateKey = "awaiting_authorization"
                    coreName = NSNull()
                    connectingHost = NSNull()
                    stateError = NSNull()
                    hint = ServerText.say(
                        "Roon Core gevonden! Open Roon → Instellingen → Extensies en klik op Inschakelen bij RoonSage Server.",
                        "Roon Core found! Open Roon → Settings → Extensions and click Enable next to RoonSage Server."
                    )
                case .discovering:
                    stateKey = "discovering"
                    coreName = NSNull()
                    connectingHost = NSNull()
                    stateError = NSNull()
                    hint = ServerText.say("Zoeken naar Roon Core op je netwerk…", "Searching for Roon Core on your network…")
                case .connecting(let host):
                    stateKey = "connecting"
                    coreName = NSNull()
                    connectingHost = host
                    stateError = NSNull()
                    hint = ServerText.say("Verbinden met Roon Core…", "Connecting to Roon Core…")
                case .failed(let msg):
                    stateKey = "failed"
                    coreName = NSNull()
                    connectingHost = NSNull()
                    stateError = msg
                    hint = ServerText.say(
                        "Kan Roon Core niet bereiken. Controleer of Roon draait op hetzelfde netwerk.",
                        "Cannot reach Roon Core. Make sure Roon is running on the same network."
                    )
                case .disconnected:
                    stateKey = "disconnected"
                    coreName = NSNull()
                    connectingHost = NSNull()
                    stateError = NSNull()
                    hint = ServerText.say("Geen verbinding met Roon.", "Not connected to Roon.")
                }
                return Self.jsonResponse([
                    "enabled": true,
                    "status": connected ? "connected" : "disconnected",
                    "connection_state": stateKey,
                    "core_name": coreName,
                    "connecting_host": connectingHost,
                    "error": stateError,
                    "hint": hint,
                    "zones": zones.sorted { $0.displayName.lowercased() < $1.displayName.lowercased() }.map { z in
                        [
                            "id": z.id, "zone_id": z.id, "name": z.displayName, "display_name": z.displayName,
                            "state": z.state.rawValue, "volume": Self.volumeDict(z),
                            "now_playing": z.nowPlaying.map { np in
                                [np.artist, np.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " - ")
                            } ?? "",
                        ] as [String: Any]
                    },
                ])
            }
            var rows: [[String: Any]] = []
            for z in zones.sorted(by: { ($0.state == .playing ? 0 : 1, $0.displayName) < ($1.state == .playing ? 0 : 1, $1.displayName) }) {
                guard let np = z.nowPlaying, !np.title.isEmpty else { continue }
                let track = await database.libraryTrack(artist: np.artist, title: np.title)
                let roonArtKey: String? = np.imageKey.flatMap { $0.isEmpty ? nil : "roon-img::\($0)" }
                // The next track, and the one after it (the DJ needs it to prepare the next story, see /api/dj/host).
                var coming: [Any] = [NSNull(), NSNull()]
                for i in 1...2 where queueZone == z.id && queueItems.count > i {
                    let nextItem = queueItems[i]
                    let parts = (nextItem.subtitle ?? "")
                        .components(separatedBy: " • ")
                        .flatMap { $0.components(separatedBy: " - ") }
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    let nextArtist = parts.first
                    let nextAlbum = parts.count > 1 ? parts[1] : nil
                    let nextTrack = await database.libraryTrack(artist: nextArtist, title: nextItem.title)
                    let nextArtKey = nextTrack?.albumKey ?? nextItem.imageKey.flatMap { $0.isEmpty ? nil : "roon-img::\($0)" }
                    coming[i - 1] = [
                        "title": nextItem.title,
                        "artist": nextArtist ?? "",
                        "album": nextAlbum ?? "",
                        "rating_key": Self.orNull(nextTrack?.id),
                        "art_key": Self.orNull(nextArtKey),
                    ] as [String: Any]
                }
                rows.append([
                    "zone_id": z.id, "zone": z.displayName, "display_name": z.displayName, "state": z.state.rawValue,
                    "title": np.title, "artist": np.artist ?? "", "album": np.album ?? "",
                    "length": Self.orNull(np.length), "position": Self.orNull(z.seekPosition.map { Int($0) }),
                    "rating_key": Self.orNull(track?.id), "album_key": Self.orNull(track?.albumKey),
                    "image_key": Self.orNull(np.imageKey),
                    "art_key": Self.orNull(track?.albumKey ?? roonArtKey),
                    "volume": Self.volumeDict(z),
                    "up_next": coming[0],
                    "after_next": coming[1],
                ])
            }
            return Self.jsonResponse(["zones": rows])
        }

        if method == "GET", path == "/api/roon/playlist" {
            do {
                let titles = try await RoonClient.shared.roonPlaylistTitles(query["title"] ?? "")
                return Self.jsonResponse(["found": titles != nil, "titles": titles ?? []])
            } catch { return Self.roonFailure(error) }
        }

        if method == "POST", path == "/api/roon/reconnect" {
            let d = Self.parseJSONBody(body)
            // Without an address: look for the Core again. With one: connect to that address (multicast discovery does
            // not cross Docker's bridge network or Tailscale, so the page must be able to name the Core itself).
            if let raw = d["host"] as? String, !raw.trimmingCharacters(in: .whitespaces).isEmpty {
                // Pointing the server at another machine is management, not something for a guest on the wifi.
                guard CallerStanding.mayReadPrivateSettings else {
                    return Self.errorResponse("403 Forbidden", ServerText.say(
                        "Alleen de eigenaar kan een Roon-adres instellen. Koppel dit apparaat eerst.",
                        "Only the owner can set a Roon address. Pair this device first."))
                }
                let host = RoonClient.normalizeHost(raw)
                let port = (d["port"] as? Int) ?? 9330
                guard Self.isPlausibleHost(host), (1...65535).contains(port),
                      URLSafety.validateOutboundURL("http://\(host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host):\(port)",
                                                    allowPrivateLAN: true) != nil else {
                    return Self.errorResponse("400 Bad Request", ServerText.say(
                        "Dat is geen geldig adres. Vul het IP-adres van de computer met Roon in, bijvoorbeeld 192.168.1.20.",
                        "That is not a valid address. Enter the IP address of the computer that runs Roon, for example 192.168.1.20."))
                }
                Task { await RoonClient.shared.connect(host: host, port: UInt16(port)) }
                return Self.jsonResponse(["ok": true, "host": host, "port": port])
            }
            Task { await RoonClient.shared.discoverAndConnect() }
            return Self.jsonResponse(["ok": true])
        }

        guard method == "POST" else { return nil }
        let d = Self.parseJSONBody(body)
        guard let zoneID = d["zone_id"] as? String, !zoneID.isEmpty else {
            return Self.errorResponse("400 Bad Request", ServerText.say("Kies een Roon-zone.", "Choose a Roon zone."))
        }
        var log: [String: Any] = ["zone_id": zoneID, "command": String(path.dropFirst("/api/roon/".count))]
        do {
            var answer: [String: Any] = ["ok": true]
            switch path {
            case "/api/roon/play":
                var title = d["title"] as? String ?? ""
                if let sid = d["schedule_id"] as? String, let sched = await database.getScheduledMix(id: sid) {
                    title = sched.playlistTitle
                }
                let shuffle = d["shuffle"] as? Bool ?? false
                let keys = (d["track_keys"] as? [String]) ?? []
                log["title"] = title
                if let scene = d["scene"] as? String {
                    let tracks = await sceneMix(scene)
                    guard !tracks.isEmpty else { throw RoonControlError.notInLibrary(title) }
                    try await RoonClient.shared.playInZone(tracks.map(Self.roonRecord), zoneID: zoneID)
                } else if !keys.isEmpty {
                    // A mix that isn't saved: hand the tracks over one by one.
                    var tracks = await tracksInOrder(keys)
                    if shuffle { tracks.shuffle() }
                    try await RoonClient.shared.playInZone(tracks.map(Self.roonRecord), zoneID: zoneID)
                } else {
                    guard !title.isEmpty else { return Self.errorResponse("400 Bad Request", ServerText.say("Kies wat er moet spelen.", "Choose what to play.")) }
                    try await RoonClient.shared.playRoonPlaylist(title, zoneID: zoneID, shuffle: shuffle)
                }
                answer["playing"] = title
            case "/api/roon/control":
                let action = d["action"] as? String ?? ""
                log["action"] = action
                try await RoonClient.shared.controlZone(zoneID, action: action)
                answer["action"] = action
            case "/api/roon/seek":
                let how = d["how"] as? String ?? "absolute"
                guard let rawSeconds = (d["seconds"] as? NSNumber)?.doubleValue, rawSeconds.isFinite else {
                    return Self.errorResponse("400 Bad Request", ServerText.say("Ongeldige positie.", "Not a valid position."))
                }
                log["how"] = how
                log["seconds"] = rawSeconds
                try await RoonClient.shared.seekZone(zoneID, how: how, seconds: rawSeconds)
                answer["seconds"] = rawSeconds
            case "/api/roon/volume":
                let how = d["how"] as? String ?? "absolute"
                let value = Int(((d["value"] as? NSNumber)?.doubleValue ?? 0).rounded())
                log["how"] = how
                log["value"] = value
                try await RoonClient.shared.changeZoneVolume(zoneID, how: how, value: value)
            case "/api/roon/play-album":
                let artist = d["artist"] as? String ?? "", album = d["album"] as? String ?? "", title = d["title"] as? String ?? ""
                let name = "\(artist) - \(title.isEmpty ? album : title)"
                log["title"] = name
                let tracks = await albumOrTrack(d)
                guard !tracks.isEmpty else { throw RoonControlError.notInLibrary(name) }
                try await RoonClient.shared.playInZone(tracks.map(Self.roonRecord), zoneID: zoneID)
                answer["playing"] = name
            default:
                return nil
            }
            runLog.write(kind: "roon", record: log.merging(["ok": true]) { a, _ in a })
            return Self.jsonResponse(answer)
        } catch {
            runLog.write(kind: "roon", record: log.merging(["ok": false, "error": error.localizedDescription]) { a, _ in a })
            return Self.roonFailure(error)
        }
    }

    /// Roon has its own ids, so a library row is looked up there by artist and title.
    static func roonRecord(_ t: UnifiedTrackMeta) -> TrackRecord {
        TrackRecord(id: BrowseService.qobuzSearchKey(artist: t.artist, title: t.title), title: t.title, artist: t.artist, album: t.album)
    }
}

extension UnifiedAPIRouter {
    /// A name or address that can be typed into a host field: letters, digits, dots, hyphens and (for IPv6) colons.
    static func isPlausibleHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253 else { return false }
        return host.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == ":" || $0 == "_") }
    }
}
