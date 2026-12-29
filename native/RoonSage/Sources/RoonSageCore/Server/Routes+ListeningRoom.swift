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
            let ids = [query["key"], query["previous"]].map { TrackKey.internalID($0 ?? "") }
            let byID = await database.unifiedTracks(ids: ids.filter { !$0.isEmpty })
            guard let track = byID[ids[0]] else { return Self.jsonResponse(["text": NSNull(), "ai": false]) }
            let style = query["style"].flatMap(DJHost.Style.init) ?? .facts
            let line = await host.line(for: track, after: byID[ids[1]], style: style, dutch: query["lang"] == "nl", database: database)
            return Self.jsonResponse(["text": Self.orNull(line?.text), "ai": line?.ai ?? false])
        }

        if method == "POST", path == "/api/enrichment/run" {
            let db = self.database
            Task { _ = await LibraryEnricher.enrichBatch(database: db, limit: 25, force: true) }
            return Self.jsonResponse(["ok": true])
        }

        if method == "GET", path == "/api/sonic/galaxy" {
            // Making the map takes minutes on a large library, so the page gets what there is and asks again later.
            let database = self.database, cache = self.cache
            let building = await soundMap.startIfStale(database) { await cache.forget("galaxy") }
            let data = await cache.value("galaxy", seconds: 900, stale: 86_400) {
                (try? JSONSerialization.data(withJSONObject: await database.soundMapColumns())) ?? Data("{}".utf8)
            }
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
}
