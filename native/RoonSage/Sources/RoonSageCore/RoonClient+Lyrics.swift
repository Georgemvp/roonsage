import AudioAnalysis
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@MainActor
extension RoonClient {

    // MARK: - Client-facing (remote-aware)

    /// Lyrics for a track. Thin clients ask the server (which caches into its DB and
    /// fetches from LRCLIB on a miss); the server build resolves locally. Returns nil
    /// when no lyrics exist.
    public func lyrics(title: String, artist: String?, album: String?, durationSec: Int?) async -> Lyrics? {
        if isRemote {
            guard let base = remoteBaseURL else { return nil }
            var comp = URLComponents(string: "\(base)/lyrics")
            var items = [URLQueryItem(name: "title", value: title)]
            if let artist { items.append(URLQueryItem(name: "artist", value: artist)) }
            if let album { items.append(URLQueryItem(name: "album", value: album)) }
            if let durationSec { items.append(URLQueryItem(name: "duration", value: "\(durationSec)")) }
            comp?.queryItems = items
            guard let url = comp?.url else { return nil }
            var req = URLRequest(url: url, timeoutInterval: 14)
            authorizeShareRequest(&req)
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return try? JSONDecoder().decode(Lyrics.self, from: data)
        }
        return await resolveLyrics(title: title, artist: artist, album: album, durationSec: durationSec)
    }

    /// Gap C: zoek bibliotheektracks op songtekst. Thin clients vragen de
    /// server (waar de lyrics-DB compleet is via de backfill); de server-build
    /// zoekt direct lokaal.
    public func searchLyrics(_ query: String, limit: Int = 60) async -> [DatabaseManager.LyricsSearchHit] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        if isRemote {
            guard let base = remoteBaseURL else { return [] }
            var comp = URLComponents(string: "\(base)/lyrics/search")
            comp?.queryItems = [URLQueryItem(name: "q", value: q),
                                URLQueryItem(name: "limit", value: "\(limit)")]
            guard let url = comp?.url else { return [] }
            var req = URLRequest(url: url, timeoutInterval: 14)
            authorizeShareRequest(&req)
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            return (try? JSONDecoder().decode([DatabaseManager.LyricsSearchHit].self, from: data)) ?? []
        }
        guard let db = database else { return [] }
        return (try? await db.searchLyrics(query: q, limit: limit)) ?? []
    }

    /// `/lyrics/search` endpoint body: JSON-array van hits (leeg bij niets).
    public func lyricsSearchData(query: String, limit: Int) async -> Data {
        guard let db = database,
              let hits = try? await db.searchLyrics(query: query, limit: limit),
              let data = try? JSONEncoder().encode(hits) else { return Data("[]".utf8) }
        return data
    }

    // MARK: - Server-side coordinator (check DB → fetch → store)

    /// Resolve lyrics on the server-of-record: serve the cached row if present
    /// (including a cached "none"), otherwise fetch from LRCLIB, store, and return.
    func resolveLyrics(title: String, artist: String?, album: String?, durationSec: Int?) async -> Lyrics? {
        let key = TrackIdentity.matchKey(artist: artist, album: album, title: title)
        if !key.isEmpty, let db = database,
           let existing = await Task.detached(operation: { db.storedLyrics(matchKey: key) }).value {
            return existing.hasContent ? existing : nil   // row exists → don't refetch
        }

        // The analyser before LRCLIB. It reads `.lrc` sidecars and embedded
        // SYLT/USLT frames straight off the music volume, so for a well-tagged
        // library the words are already on this machine — no round trip to a
        // free third-party service, and it is the only source for a track
        // LRCLIB has never heard of. Nothing there simply falls through.
        var source = "lrclib"
        var fetched = key.isEmpty ? nil : await analyzerLyrics(matchKey: key)
        if fetched?.hasContent == true {
            source = "analyzer"
        } else {
            fetched = await LyricsService.shared.lyrics(
                title: title, artist: artist, album: album, durationSec: durationSec)
        }

        if !key.isEmpty, let db = database {
            let stored = fetched
            let storedSource = source
            _ = await Task.detached(operation: {
                try? db.upsertLyrics(matchKey: key, lyrics: stored, source: storedSource)
            }).value
        }
        return (fetched?.hasContent ?? false) ? fetched : nil
    }

    /// `GET /lyrics?matchKey=…` on the analyzer (:5766).
    ///
    /// Best-effort by design: an analyzer that predates the endpoint answers
    /// 404, an unreachable one times out, and both mean "ask LRCLIB instead"
    /// rather than "this track has no lyrics" — so neither is cached as a
    /// negative here. Only what the caller stores is cached, and it stores the
    /// LRCLIB outcome in that case.
    private func analyzerLyrics(matchKey: String) async -> Lyrics? {
        let base = analyzerURL.trimmingCharacters(in: .whitespaces)
        guard !base.isEmpty,
              var comp = URLComponents(string: "\(base)/lyrics") else { return nil }
        comp.queryItems = [URLQueryItem(name: "matchKey", value: matchKey)]
        guard let url = comp.url else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 8)
        authorizeShareRequest(&req)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        // The endpoint answers the literal `null` for a track with no words,
        // which decodes to nil rather than throwing.
        return try? JSONDecoder().decode(Lyrics?.self, from: data)
    }

    /// `/lyrics` endpoint body: the resolved `Lyrics`, or the literal `null`.
    public func lyricsData(title: String, artist: String?, album: String?, durationSec: Int?) async -> Data {
        let l = await resolveLyrics(title: title, artist: artist, album: album, durationSec: durationSec)
        if let l, let data = try? JSONEncoder().encode(l) { return data }
        return Data("null".utf8)
    }

    // MARK: - Background backfill (server build only)

    /// Trickle lyrics for the whole library into the DB, gently (one request at a
    /// time, ~1 s apart — courteous to the free LRCLIB service). Idempotent +
    /// resumable: only tracks with no `track_lyrics` row are fetched, so it stops
    /// when coverage is complete and a relaunch continues where it left off.
    public func startLyricsBackfill() {
        guard controlMode == .direct, !lyricsBackfillStarted else { return }
        lyricsBackfillStarted = true
        Task { await runLyricsBackfill() }
    }

    private func runLyricsBackfill() async {
        guard let db = database else { return }
        Log.info("lyrics backfill: starting", category: .network)
        var filled = 0
        while !Task.isCancelled {
            let targets = await Task.detached(operation: { db.tracksMissingLyrics(limit: 40) }).value
            if targets.isEmpty { break }
            for t in targets {
                if Task.isCancelled { break }
                let fetched = await LyricsService.shared.lyrics(
                    title: t.title, artist: t.artist, album: t.album, durationSec: t.durationSec)
                _ = await Task.detached(operation: {
                    try? db.upsertLyrics(matchKey: t.matchKey, lyrics: fetched, source: "lrclib")
                }).value
                if fetched?.hasContent == true { filled += 1 }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        let counts = await Task.detached(operation: { db.lyricsCounts() }).value
        Log.info("lyrics backfill: done — \(counts.withLyrics)/\(counts.total) tracks have lyrics (+\(filled) this run)",
                 category: .network)
    }
}
