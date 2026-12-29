import AudioAnalysis
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private let sharedClientDJHost = DJHost(fetchContext: DJHost.liveContext)

@MainActor
extension RoonClient {
    /// Fetches DJ Host story and categorized cards for the active track.
    /// Uses the server-of-record `/api/dj/host` endpoint in remote mode, or runs `DJHost` directly against the local database.
    public func djHostLine(
        title: String,
        artist: String?,
        album: String?,
        previousTitle: String? = nil,
        previousArtist: String? = nil,
        previousAlbum: String? = nil,
        nextTitle: String? = nil,
        nextArtist: String? = nil,
        nextAlbum: String? = nil,
        style: DJHost.Style = .facts,
        dutch: Bool = false,
        zoneID: String = "default",
        refresh: Bool = false
    ) async -> DJHost.Line? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return nil }
        let safeArtist = (artist ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let safeAlbum = (album ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        if isRemote, let base = remoteBaseURL {
            return await fetchRemoteDJHostLine(
                base: base,
                title: trimmedTitle,
                artist: safeArtist,
                album: safeAlbum,
                previousTitle: previousTitle,
                previousArtist: previousArtist,
                previousAlbum: previousAlbum,
                nextTitle: nextTitle,
                nextArtist: nextArtist,
                nextAlbum: nextAlbum,
                style: style,
                dutch: dutch,
                zoneID: zoneID,
                refresh: refresh
            )
        }

        guard let db = database else { return nil }
        let resolved = await resolveLocalDJTrack(db: db, title: trimmedTitle, artist: safeArtist, album: safeAlbum)
        var prev: UnifiedTrackMeta?
        if let pt = previousTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !pt.isEmpty {
            prev = await resolveLocalDJTrack(db: db, title: pt, artist: previousArtist ?? "", album: previousAlbum ?? "")
        }
        var next: UnifiedTrackMeta?
        if let nt = nextTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !nt.isEmpty {
            next = await resolveLocalDJTrack(db: db, title: nt, artist: nextArtist ?? "", album: nextAlbum ?? "")
        }
        return await sharedClientDJHost.line(
            for: resolved,
            after: prev,
            before: next,
            style: style,
            dutch: dutch,
            database: db,
            zoneID: zoneID.isEmpty ? "default" : zoneID,
            refresh: refresh
        )
    }

    private func resolveLocalDJTrack(db: DatabaseManager, title: String, artist: String, album: String) async -> UnifiedTrackMeta {
        if let hit = await db.libraryTrack(artist: artist.isEmpty ? nil : artist, title: title) {
            return hit
        }
        let syntheticID = "live::\(TrackIdentity.normalise(artist))|\(TrackIdentity.normalise(title))"
        return UnifiedTrackMeta(id: syntheticID, title: title, artist: artist, album: album)
    }

    private func fetchRemoteDJHostLine(
        base: String,
        title: String,
        artist: String,
        album: String,
        previousTitle: String?,
        previousArtist: String?,
        previousAlbum: String?,
        nextTitle: String?,
        nextArtist: String?,
        nextAlbum: String?,
        style: DJHost.Style,
        dutch: Bool,
        zoneID: String,
        refresh: Bool
    ) async -> DJHost.Line? {
        guard var comps = URLComponents(string: "\(base)/api/dj/host") else { return nil }
        var items: [URLQueryItem] = [
            URLQueryItem(name: "title", value: title),
            URLQueryItem(name: "artist", value: artist),
            URLQueryItem(name: "album", value: album),
            URLQueryItem(name: "style", value: style.rawValue),
            URLQueryItem(name: "lang", value: dutch ? "nl" : "en"),
            URLQueryItem(name: "zone", value: zoneID.isEmpty ? "default" : zoneID),
        ]
        if let pt = previousTitle, !pt.isEmpty { items.append(URLQueryItem(name: "previous_title", value: pt)) }
        if let pa = previousArtist, !pa.isEmpty { items.append(URLQueryItem(name: "previous_artist", value: pa)) }
        if let pb = previousAlbum, !pb.isEmpty { items.append(URLQueryItem(name: "previous_album", value: pb)) }
        if let nt = nextTitle, !nt.isEmpty { items.append(URLQueryItem(name: "next_title", value: nt)) }
        if let na = nextArtist, !na.isEmpty { items.append(URLQueryItem(name: "next_artist", value: na)) }
        if let nb = nextAlbum, !nb.isEmpty { items.append(URLQueryItem(name: "next_album", value: nb)) }
        if refresh { items.append(URLQueryItem(name: "refresh", value: "1")) }
        comps.queryItems = items
        guard let url = comps.url else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 25)
        authorizeShareRequest(&req)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        let rawCards = (json["cards"] as? [[String: Any]]) ?? []
        let cards: [DJHost.Card] = rawCards.compactMap { dict in
            guard let text = dict["text"] as? String, !text.isEmpty else { return nil }
            return DJHost.Card(
                tag: (dict["tag"] as? String) ?? "",
                source: dict["source"] as? String,
                text: text,
                ai: (dict["ai"] as? Bool) ?? false,
                kind: (dict["kind"] as? String) ?? "fact",
                url: dict["url"] as? String,
                fullText: dict["full_text"] as? String,
                artists: (dict["artists"] as? [String]) ?? []
            )
        }
        let text = (json["text"] as? String) ?? cards.first?.text
        guard let finalText = text, !finalText.isEmpty else { return nil }
        let ai = (json["ai"] as? Bool) ?? false
        let resolvedStyle = (json["resolved_style"] as? String).flatMap(DJHost.Style.init)
        let transition = json["transition"] as? String
        return DJHost.Line(
            text: finalText,
            ai: ai,
            cards: cards,
            resolvedStyle: resolvedStyle,
            transitionSummary: transition
        )
    }
}
