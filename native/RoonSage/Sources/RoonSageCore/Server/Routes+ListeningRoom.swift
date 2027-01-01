import AudioAnalysis
import Foundation

/// What the listening pages need: lyrics, the host's line, the map of the library and how songs follow each other.
extension UnifiedAPIRouter {

    func handleListeningRoomRoutes(method: String, path: String, query: [String: String], body: Data) async -> (String, Data, String)? {
        if method == "GET", path == "/api/lyrics" {
            guard let title = query["title"], !title.isEmpty else { return Self.errorResponse("400 Bad Request", "title required") }
            let data = await RoonClient.shared.lyricsData(
                title: title, artist: query["artist"], album: query["album"], durationSec: query["duration"].flatMap(Int.init))
            return ("200 OK", data, "application/json")
        }

        if method == "GET", path == "/api/dj/host" {
            let keys = [query["key"], query["previous"], query["next"], query["after_next"]].map { TrackKey.internalID($0 ?? "") }
            let byID = await database.unifiedTracks(ids: keys.filter { !$0.isEmpty })

            func resolveTrack(keyID: String, titleKey: String, artistKey: String, albumKey: String) async -> UnifiedTrackMeta? {
                if !keyID.isEmpty, let hit = byID[keyID] { return hit }
                let rawTitle = (query[titleKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawTitle.isEmpty else { return nil }
                let rawArtist = (query[artistKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let rawAlbum = (query[albumKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if let hit = await database.libraryTrack(artist: rawArtist.isEmpty ? nil : rawArtist, title: rawTitle) {
                    return hit
                }
                let syntheticID = "live::\(TrackIdentity.normalise(rawArtist))|\(TrackIdentity.normalise(rawTitle))"
                return UnifiedTrackMeta(id: syntheticID, title: rawTitle, artist: rawArtist, album: rawAlbum)
            }

            guard let resolved = await resolveTrack(keyID: keys[0], titleKey: "title", artistKey: "artist", albumKey: "album") else {
                return Self.jsonResponse(["text": NSNull(), "ai": false, "resolved_style": NSNull(), "transition": NSNull(), "cards": []])
            }
            let prevTrack = await resolveTrack(keyID: keys[1], titleKey: "previous_title", artistKey: "previous_artist", albumKey: "previous_album")
            let nextTrack = await resolveTrack(keyID: keys[2], titleKey: "next_title", artistKey: "next_artist", albumKey: "next_album")
            let style = query["style"].flatMap(DJHost.Style.init) ?? .facts
            let zoneID = (query["zone"] ?? "default").trimmingCharacters(in: .whitespacesAndNewlines)
            let refresh = query["refresh"] == "1" || query["refresh"] == "true"
            let dutch: Bool
            if let rawLang = query["lang"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !rawLang.isEmpty {
                dutch = (rawLang == "nl")
            } else {
                dutch = (SmartMixGenerator.isDutch)
            }
            let line = await host.line(
                for: resolved,
                after: prevTrack,
                before: nextTrack,
                style: style,
                dutch: dutch,
                database: database,
                zoneID: zoneID.isEmpty ? "default" : zoneID,
                refresh: refresh
            )
            // Look ahead: make the line of the upcoming track now, so it answers at once when that track plays.
            // The line is kept under the track, the one before it and the one after it, so the page has to say which
            // track follows the next one (`after_next…`); without it nothing is prefetched, because a line made for
            // other neighbours would never be asked for.
            if let nextTrack, style != .facts,
               let afterNext = await resolveTrack(keyID: keys[3], titleKey: "after_next_title", artistKey: "after_next_artist", albumKey: "after_next_album") {
                let hostActor = host
                let db = database
                let safeZone = zoneID.isEmpty ? "default" : zoneID
                Task.detached(priority: .utility) {
                    await hostActor.prefetch(
                        for: nextTrack, after: resolved, before: afterNext,
                        style: style, dutch: dutch, database: db, zoneID: safeZone
                    )
                }
            }
            let cards: [[String: Any]] = line?.cards.map { c in
                [
                    "tag": c.tag,
                    "kind": c.kind,
                    "source": Self.orNull(c.source),
                    "text": c.text,
                    "full_text": Self.orNull(c.fullText ?? c.text),
                    "url": Self.orNull(c.url),
                    "artists": c.artists,
                    "ai": c.ai,
                ]
            } ?? []
            return Self.jsonResponse([
                "text": Self.orNull(line?.text),
                "ai": line?.ai ?? false,
                "resolved_style": Self.orNull(line?.resolvedStyle?.rawValue),
                "transition": Self.orNull(line?.transitionSummary),
                "cards": cards,
            ])
        }

        if method == "GET", path == "/api/enrichment/status" {
            let snap = await LibraryEnricherStatus.shared.snapshot()
            let db = database
            // The settings page asks every five seconds; counting the whole library takes up to two.
            let overview = await cache.value("enrichment-overview", seconds: 10, stale: 600) { await db.enrichmentOverview() }
            let themeCounts = await db.lyricThemeCounts()
            let storage = database.enrichmentStorageInfo()
            let cfg = EnrichmentConfig.load()
            let task = await TaskScheduler.shared.info().first { $0.name == "library-enrichment" }
            let iso = DatabaseManager.isoFormatter
            let recent: [[String: Any]] = snap.recentLog.map { entry in
                ["target": entry.target, "sources": entry.sources, "at": entry.at]
            }
            return Self.jsonResponse([
                "running": snap.running || (task?.isRunning ?? false),
                "mode": cfg.mode.rawValue,
                "scope": cfg.scope.rawValue,
                "ttl_days": cfg.ttlDays,
                "current_target": Self.orNull(snap.currentTarget),
                "last_completed": Self.orNull(snap.lastCompleted),
                "last_run_at": Self.orNull(snap.lastRunAt.map { iso.string(from: $0) }),
                "session_completed": snap.sessionCompleted,
                "last_error": Self.orNull(snap.lastError),
                "recent_log": recent,
                "artists_enriched": overview.artistsEnriched,
                "artists_total": overview.artistsTotal,
                "albums_enriched": overview.albumsEnriched,
                "albums_total": overview.albumsTotal,
                "songs_enriched": overview.songsEnriched,
                "songs_total": overview.songsTotal,
                "mb_artists": overview.mbArtists,
                "mb_albums": overview.mbAlbums,
                "discogs_albums": overview.discogsAlbums,
                "lastfm_artists": overview.lastfmArtists,
                "deezer_artists": overview.deezerArtists,
                "audiodb_artists": overview.audiodbArtists,
                "audiodb_albums": overview.audiodbAlbums,
                "genius_songs": overview.geniusSongs,
                "wiki_entries": overview.wikiEntries,
                "translations_nl": overview.translationsNL,
                "apple_intelligence_available": EditorialTranslator.isAppleIntelligenceAvailable,
                "lyric_themes_enriched": themeCounts.enriched,
                "lyric_themes_total": themeCounts.total,
                "data_bytes": overview.dataBytes,
                "storage_path": storage.resolvedPath,
                "storage_configured": storage.configuredPath,
                "db_bytes": storage.bytes,
                "task_running": task?.isRunning ?? false,
                "task_run_count": task?.runCount ?? 0,
                "task_last_status": Self.orNull(task?.lastStatus),
                "task_last_execution": Self.orNull(task?.lastExecution.map { iso.string(from: $0) }),
                "task_next_execution": Self.orNull(task?.nextExecution.map { iso.string(from: $0) }),
            ])
        }

        if method == "POST", path == "/api/enrichment/run" {
            let db = self.database
            let startedByScheduler = EnrichmentConfig.load().mode == .background
                ? await TaskScheduler.shared.runNow("library-enrichment")
                : false
            if !startedByScheduler {
                Task { _ = await LibraryEnricher.enrichBatch(database: db, limit: 25, force: true) }
            }
            return Self.jsonResponse(["ok": true, "running": true])
        }

        if method == "GET", path == "/api/sonic/galaxy" {
            // Making the map takes minutes on a large library, so the page gets what there is and asks again later.
            let cache = self.cache
            let building = await soundMap.startIfStale(database) { await cache.forget("galaxy") }
            let data = await galaxyColumns()
            // The columns are large and kept as text; only the state differs per request.
            guard data.count > 2, data.last == UInt8(ascii: "}") else { return Self.jsonResponse(["count": 0, "building": building]) }
            return ("200 OK", data.dropLast() + Data(",\"building\":\(building)}".utf8), "application/json")
        }

        if method == "POST", path == "/api/sonic/tracks" || path == "/api/dj/fit" {
            let ids = ((Self.parseJSONBody(body)["track_keys"] as? [String]) ?? []).prefix(500).map(TrackKey.internalID)
            guard !ids.isEmpty else { return Self.errorResponse("400 Bad Request", "track_keys required") }
            let byID = await database.unifiedTracks(ids: ids)
            if path == "/api/sonic/tracks" { return Self.jsonResponse(["tracks": ids.compactMap { byID[$0] }.map(Self.trackDict)]) }
            // One entry per join, so entry 0 is between the first two songs.
            return Self.jsonResponse(["fits": zip(ids, ids.dropFirst()).map { a, b -> Any in
                guard let from = byID[a], let to = byID[b] else { return NSNull() }
                let fit = MixFit(from: from, to: to)
                return fit.dict.merging(["ending": Self.orNull(fit.ending)]) { a, _ in a }
            }])
        }
        return nil
    }

    /// All stars as text; seconds of work on a large library, so it is also made ahead of the first visitor.
    @discardableResult
    func galaxyColumns() async -> Data {
        let database = self.database
        return await cache.value("galaxy", seconds: 900, stale: 86_400) {
            (try? JSONSerialization.data(withJSONObject: await database.soundMapColumns())) ?? Data("{}".utf8)
        }
    }
}
