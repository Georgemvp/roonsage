import AudioAnalysis
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Observation
import RoonProtocol

@MainActor
extension RoonClient {
    // MARK: - Library queries (for UI + MCP)

    /// Heavy library reads run off the main actor (GRDB's `pool.read` blocks the
    /// calling thread); the caller `await`s so the UI stays responsive on large
    /// libraries. Light count queries below stay synchronous.
    public func filterTracks(options: DatabaseManager.FilterOptions) async -> [TrackRecord] {
        guard let db = database else { return [] }
        return (try? await db.filterTracks(options: options)) ?? []
    }

    /// Full-table aggregates (COUNT DISTINCT, GROUP BY) — must not block main.
    public func libraryStats() async -> DatabaseManager.LibraryStats? {
        guard let db = database else { return nil }
        return try? await db.libraryStats()
    }

    /// Full genre vocabulary (most-used first) for mapping a request to filters.
    public func allGenres(limit: Int = 200) async -> [String] {
        guard let db = database else { return [] }
        return (try? await db.allGenres(limit: limit)) ?? []
    }

    public func recentListens(limit: Int = 50) async -> [DatabaseManager.ListenEntry] {
        guard let db = database else { return [] }
        return (try? await db.recentListens(limit: limit)) ?? []
    }

    public func topArtistsListened(limit: Int = 20) async -> [(artist: String, count: Int)] {
        guard let db = database else { return [] }
        return (try? await db.topArtistsListened(limit: limit)) ?? []
    }

    public func totalListens() async -> Int {
        guard let db = database else { return 0 }
        return (try? await db.totalListens()) ?? 0
    }

    /// Combined taste-profile data (total plays + top artists + recent listens).
    /// In thin-client mode the local `client-library.db` has no listening history
    /// (only `tracks`/`track_genres` are synced), so pull it live from the server.
    /// Returns nil on a transient fetch failure so callers keep their last-known
    /// data instead of flashing the empty state.
    public func tasteProfile(topLimit: Int = 50, recentLimit: Int = 100) async -> DatabaseManager.ListenSnapshot? {
        if isRemote {
            guard let base = remoteBaseURL, let url = URL(string: "\(base)/history") else { return nil }
            var req = URLRequest(url: url)
            req.timeoutInterval = 8
            authorizeShareRequest(&req)
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let snap = try? JSONDecoder().decode(DatabaseManager.ListenSnapshot.self, from: data)
            else { return nil }
            return snap
        }
        guard let db = database else { return nil }
        return try? await db.listenSnapshot(topLimit: topLimit, recentLimit: recentLimit)
    }

    /// Taste analysis (time-of-day, genres, decades + like/dislike summary).
    /// Like `tasteProfile`, the thin client's history/feedback live on the
    /// server, so pull it from there; the server build reads its own DB. Returns
    /// nil on a transient failure so the view keeps its last-known data.
    public func tasteAnalysis() async -> DatabaseManager.TasteAnalysis? {
        if isRemote {
            guard let base = remoteBaseURL, let url = URL(string: "\(base)/taste-analysis") else { return nil }
            var req = URLRequest(url: url)
            req.timeoutInterval = 8
            authorizeShareRequest(&req)
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let analysis = try? JSONDecoder().decode(DatabaseManager.TasteAnalysis.self, from: data)
            else { return nil }
            return analysis
        }
        guard let db = database else { return nil }
        return try? await db.tasteAnalysis()
    }

    /// Year-in-review stats for the given year. Like `tasteProfile`, the thin
    /// client's local `listening_history` is empty, so pull it from the server;
    /// the macOS server reads its own DB. Returns nil on a transient failure so
    /// the view keeps its last-known data instead of flashing the empty state.
    public func yearInReview(year: Int) async -> DatabaseManager.YearStats? {
        if isRemote {
            guard let base = remoteBaseURL,
                  let url = URL(string: "\(base)/year-review?year=\(year)") else { return nil }
            var req = URLRequest(url: url)
            req.timeoutInterval = 8
            authorizeShareRequest(&req)
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let stats = try? JSONDecoder().decode(DatabaseManager.YearStats.self, from: data)
            else { return nil }
            return stats
        }
        guard let db = database else { return nil }
        return try? await db.yearInReview(year: year)
    }

    /// "Op deze dag": plays from today's month-day in earlier years. Thin clients
    /// pull it from the server-of-record; the server reads its own DB.
    public func onThisDay() async -> [DatabaseManager.OnThisDayEntry] {
        if isRemote {
            guard let base = remoteBaseURL, let url = URL(string: "\(base)/on-this-day") else { return [] }
            var req = URLRequest(url: url); req.timeoutInterval = 8
            authorizeShareRequest(&req)
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let entries = try? JSONDecoder().decode([DatabaseManager.OnThisDayEntry].self, from: data)
            else { return [] }
            return entries
        }
        guard let db = database else { return [] }
        return (try? await db.onThisDay()) ?? []
    }

    /// "Taste time machine": top artists per year. Same dual-mode fetch.
    public func tasteTimeMachine() async -> [DatabaseManager.TastePeriod] {
        if isRemote {
            guard let base = remoteBaseURL, let url = URL(string: "\(base)/taste-timemachine") else { return [] }
            var req = URLRequest(url: url); req.timeoutInterval = 8
            authorizeShareRequest(&req)
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let periods = try? JSONDecoder().decode([DatabaseManager.TastePeriod].self, from: data)
            else { return [] }
            return periods
        }
        guard let db = database else { return [] }
        return (try? await db.tasteTimeMachine()) ?? []
    }

    /// Artwork URL for a library row's `image_key`.
    ///
    /// Two sources, one call site shape — every artwork view already had an
    /// image key, so none of them had to learn about this. A Roon key resolves
    /// against the Core's image API; a `local::` key belongs to a row the
    /// analyser contributed (Roon never indexed that file, so there IS no Roon
    /// key) and resolves against the analyser's `/artwork`, which reads the
    /// cover out of the file or a sidecar beside it.
    public func imageURL(forKey key: String, size: Int = 200) -> URL? {
        // A Plex row carries both ids (see `DatabaseManager.plexImageKey`) because
        // the two devices that need a cover reach it differently: one is signed in
        // to Plex, the other has an analyser. Prefer Plex — on a standalone device
        // it is the only option, and it also resizes server-side.
        if let (ratingKey, matchKey) = DatabaseManager.parsePlexImageKey(key) {
            if let url = plexArtworkURL(ratingKey: ratingKey, size: size) { return url }
            return localArtworkURL(matchKey: matchKey, size: size)
        }
        if key.hasPrefix(DatabaseManager.localKeyPrefix) {
            return localArtworkURL(
                matchKey: String(key.dropFirst(DatabaseManager.localKeyPrefix.count)), size: size)
        }
        guard let host = coreHost else { return nil }
        return URL(string: "http://\(host):\(corePort)/api/image/\(key)?width=\(size)&height=\(size)&scale=fit")
    }

    /// `<analyser>/artwork?match_key=…&size=…`. The token rides in the query
    /// like it does for `/audio`: an image loader can't attach a custom header
    /// any more than AVPlayer can.
    /// Cover from Plex, resized server-side.
    ///
    /// Goes through Plex's photo transcoder rather than `/library/metadata/<rk>/thumb`
    /// directly: measured on the live server, the raw thumb for one album is
    /// 564 KB while the 200 px transcode is 14,8 KB. A grid of covers pulling the
    /// full-size original would be an easy way to make a fast app feel slow.
    ///
    /// nil when this device has no Plex token, which sends the caller to the
    /// analyser's `/artwork` instead.
    func plexArtworkURL(ratingKey: String, size: Int) -> URL? {
        guard let token = PlexClient.availableToken(),
              var comps = URLComponents(string: plexBaseURL.trimmingCharacters(in: .whitespaces)
                                        + "/photo/:/transcode") else { return nil }
        comps.queryItems = [
            URLQueryItem(name: "url", value: "/library/metadata/\(ratingKey)/thumb"),
            URLQueryItem(name: "width", value: "\(size)"),
            URLQueryItem(name: "height", value: "\(size)"),
            URLQueryItem(name: "minSize", value: "1"),
            URLQueryItem(name: "X-Plex-Token", value: token),
        ]
        return comps.url
    }

    func localArtworkURL(matchKey: String, size: Int) -> URL? {
        let base = localStreamBase()
        guard !base.isEmpty, !matchKey.isEmpty,
              var comps = URLComponents(string: "\(base)/artwork") else { return nil }
        var q = [URLQueryItem(name: "match_key", value: matchKey),
                 URLQueryItem(name: "size", value: "\(size)")]
        if let t = LibraryShareServer.configuredToken, !t.isEmpty {
            q.append(URLQueryItem(name: "token", value: t))
        }
        comps.queryItems = q
        return comps.url
    }

    public func selectZone(_ id: String) {
        selectedZoneID = id
        // Picking a real zone deselects the on-device output, so "play" actions
        // and the Now Playing screen follow the zone again. (Any local playback
        // that's still engaged keeps going until the user stops it.)
        localOutputSelected = false
        // Persist so the choice survives relaunch (see init restore). An explicit
        // pick is the only thing that should make a "play" action target a zone
        // that isn't already playing.
        UserDefaults.standard.set(id, forKey: "selected_zone_id")
    }

    // MARK: - Known server hosts (multi-endpoint memory)

    /// Every address the server was ever reached (or advertised) at — LAN IP
    /// *and* ZeroTier IP side by side. Before this list existed the app pinned
    /// a single URL, and each Bonjour re-discovery at home overwrote the
    /// ZeroTier address with the LAN one — leaving nothing reachable to try on
    /// 4G/5G. Most-recent-first, capped; entries are bare hosts (no scheme/port).
    static let knownServerHostsKey = "known_server_hosts"

    static func knownServerHosts() -> [String] {
        UserDefaults.standard.stringArray(forKey: knownServerHostsKey) ?? []
    }

    static func rememberServerHosts(_ rawHosts: [String]) {
        var list = knownServerHosts()
        for raw in rawHosts {
            let h = normalizeHost(raw)
            guard !h.isEmpty, !isLoopback(h), !h.hasPrefix("169.254.") else { continue }
            list.removeAll { $0 == h }
            list.insert(h, at: 0)
        }
        if list.count > 8 { list = Array(list.prefix(8)) }
        UserDefaults.standard.set(list, forKey: knownServerHostsKey)
    }

    // MARK: - Library sync

    /// Find a Mac that's sharing its library, without typing an address: the
    /// app already knows likely hosts (Roon Core, analyzer, LLM server, last
    /// import) — probe them all on port 5767 concurrently and return the
    /// first base URL whose /health answers. Works over ZeroTier, where
    /// Bonjour/multicast discovery wouldn't.
    public func discoverShareServer() async -> String? {
        var hosts: [String] = []
        func addHost(fromURL s: String?) {
            guard let s else { return }
            let h = RoonClient.normalizeHost(s)
            // A client never imports from itself: skip loopback so we don't pick
            // this device's own (legacy) share server.
            if !h.isEmpty, !RoonClient.isLoopback(h) { hosts.append(h) }
        }
        // Bonjour first: it resolves to the server's *current* IP, so it wins over
        // a stale saved host after a DHCP change. The known hosts below stay as a
        // fallback for networks where multicast/Bonjour is blocked.
        for r in await BonjourDiscovery.discover() { hosts.append(r.host) }
        // All addresses the server was ever seen at (LAN + ZeroTier). This is
        // what makes discovery work on 4G/5G: Bonjour finds nothing there and
        // the LAN address is unroutable, but the remembered ZeroTier address
        // answers — the parallel probe below simply picks whichever responds.
        for h in Self.knownServerHosts() { addHost(fromURL: h) }
        if let h = savedHost { addHost(fromURL: h) }
        addHost(fromURL: analyzerURL)
        addHost(fromURL: LLMConfigStore.load().baseURL)
        addHost(fromURL: UserDefaults.standard.string(forKey: "library_import_url"))
        var seen = Set<String>()
        let candidates = hosts.filter { seen.insert($0).inserted }
        guard !candidates.isEmpty else { return nil }

        return await withTaskGroup(of: (base: String, advertised: [String])?.self) { group in
            for host in candidates {
                group.addTask {
                    let base = "http://\(host):\(LibraryShareServer.defaultPort)"
                    guard let url = URL(string: "\(base)/health") else { return nil }
                    var req = URLRequest(url: url)
                    // 4 s, not 2: the first round-trip over ZeroTier on mobile
                    // data can be relayed and slow. On LAN the server answers in
                    // milliseconds, so the race isn't delayed by this.
                    req.timeoutInterval = 4
                    guard let (data, resp) = try? await URLSession.shared.data(for: req),
                          (resp as? HTTPURLResponse)?.statusCode == 200,
                          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          (obj["tracks"] as? Int ?? 0) > 0 else { return nil }
                    return (base, obj["hosts"] as? [String] ?? [])
                }
            }
            for await result in group {
                if let (base, advertised) = result {
                    group.cancelAll()
                    // Remember the winner and everything it advertises, so the
                    // next network switch has the full candidate set ready.
                    Self.rememberServerHosts(advertised + [base])
                    return base
                }
            }
            return nil
        }
    }

    /// One-tap import: find the sharing Mac (known hosts on port 5767) and
    /// pull its library. Returns (sourceURL, trackCount), or nil when no
    /// server was found or the import failed.
    public func autoImportLibrary() async -> (source: String, count: Int)? {
        guard let base = await discoverShareServer() else { return nil }
        UserDefaults.standard.set(base, forKey: "library_import_url")
        guard let count = await importLibrary(fromMac: base) else { return nil }
        return (base, count)
    }

    /// Import the full library from another device's share server
    /// (`http://<mac>:5767`) instead of walking Roon Browse locally — the
    /// fast path for first setup on iPhone over ZeroTier. Returns the number
    /// of imported tracks, or nil on failure.
    public func importLibrary(fromMac baseURL: String) async -> Int? {
        // A running sync writes the same tables the import replaces.
        guard let db = database, !isSyncing else { return nil }
        // Plex owns the library on this device once it is linked. Importing the
        // server's copy on top would put two writers on the same table — which is
        // exactly how the 68.000 duplicate rows happened once already.
        guard !plexIsLibrarySource else {
            Log.info("Bibliotheek-import overgeslagen: Plex is hier de bron", category: .network)
            return nil
        }
        let trimmed = baseURL.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: "\(trimmed)/library") else { return nil }
        var req = URLRequest(url: url)
        authorizeShareRequest(&req)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        guard let count = await Task.detached(priority: .userInitiated, operation: {
            try? await db.importLibrary(json: data)
        }).value else { return nil }
        refreshTrackCount()
        refreshGenreCount()
        await sonicCache.invalidate()
        radioListCache.invalidate()
        return count
    }

    /// True when a previous sync run was interrupted (app quit or suspended
    /// mid-walk). The next `startSync()` resumes it via album checkpoints
    /// instead of starting over.
    public var hasInterruptedSync: Bool {
        guard !isSyncing, let db = database else { return false }
        return ((try? db.syncStateValue(forKey: "sync_in_progress")) ?? nil) == "1"
    }

    public func startSync() {
        guard !isSyncing, let browse = browseService, let db = database else { return }
        let service = LibrarySyncService(browse: browse, database: db)
        syncService = service
        isSyncing = true
        syncProgress = SyncProgress(phase: "Starten…", albumsCompleted: 0, albumsTotal: 0, tracksFound: 0)

        syncTask = Task {
            defer { isSyncing = false }
            do {
                let count = try await service.sync { [weak self] progress in
                    Task { @MainActor [weak self] in
                        self?.syncProgress = SyncProgress(
                            phase: progress.phase,
                            albumsCompleted: progress.albumsCompleted,
                            albumsTotal: progress.albumsTotal,
                            tracksFound: progress.tracksFound
                        )
                    }
                }
                trackCount = count
                syncProgress = SyncProgress(phase: "Klaar — \(count) tracks", albumsCompleted: 0, albumsTotal: 0, tracksFound: count)
                refreshGenreCount()
                // Track rows (incl. match_key) may have changed → sonic cache is stale.
                await sonicCache.invalidate()
        radioListCache.invalidate()
            } catch {
                syncProgress = SyncProgress(phase: "Fout: \(error.localizedDescription)", albumsCompleted: 0, albumsTotal: 0, tracksFound: 0)
                Log.warning("bibliotheeksync mislukt: \(error)", category: .sync)
            }
        }
    }

    public func cancelSync() {
        syncTask?.cancel()
        let service = syncService
        Task { await service?.cancel() }
        isSyncing = false
    }

    public func startGenreSync() {
        guard !isGenreSyncing, !isSyncing, let browse = browseService, let db = database else { return }
        let service = LibrarySyncService(browse: browse, database: db)
        genreSyncService = service
        isGenreSyncing = true
        genreTask = Task {
            defer { isGenreSyncing = false }
            do {
                try await service.syncGenresOnly { [weak self] phase in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        syncProgress = SyncProgress(phase: phase, albumsCompleted: 0, albumsTotal: 0, tracksFound: trackCount)
                    }
                }
            } catch {
                syncProgress = SyncProgress(phase: "Genre sync fout: \(error.localizedDescription)", albumsCompleted: 0, albumsTotal: 0, tracksFound: trackCount)
            }
            refreshGenreCount()
        }
    }

    public func searchTracks(query: String) async -> [TrackRecord] {
        guard let db = database else { return [] }
        return (try? await db.searchTracks(query: query, limit: 300)) ?? []
    }

    public func searchAlbums(query: String, limit: Int = 100, offset: Int = 0) async -> [DatabaseManager.AlbumResult] {
        guard let db = database else { return [] }
        return (try? await db.searchAlbums(query: query, limit: limit, offset: offset)) ?? []
    }

    public func searchArtists(query: String, limit: Int = 200, offset: Int = 0) async -> [DatabaseManager.ArtistResult] {
        guard let db = database else { return [] }
        return (try? await db.searchArtists(query: query, limit: limit, offset: offset)) ?? []
    }

    /// One query, all three kinds — the single search entry from readiness P7.
    ///
    /// Every section over-fetches and is then re-ranked by `UnifiedSearch`,
    /// because `searchAlbums`/`searchArtists` order alphabetically: capping an
    /// A–Z list at five can drop the exact match. Tracks already come back in
    /// FTS rank order, but they go through the same ranking so that an exact
    /// title beats a track whose *album* merely contains the word.
    public struct SearchResults: Sendable {
        public var artists: [DatabaseManager.ArtistResult] = []
        public var albums: [DatabaseManager.AlbumResult] = []
        public var tracks: [TrackRecord] = []
        public var isEmpty: Bool { artists.isEmpty && albums.isEmpty && tracks.isEmpty }
        /// What the "no results" state should count.
        public var total: Int { artists.count + albums.count + tracks.count }
    }

    public func searchEverything(query: String,
                                 limit: Int = UnifiedSearch.sectionLimit) async -> SearchResults {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let db = database else { return SearchResults() }
        let pool = UnifiedSearch.candidatePool

        // Concurrently: three independent reads on a WAL pool, so serialising
        // them would just add their latencies together for no benefit.
        async let artistsTask = (try? await db.searchArtists(query: trimmed, limit: pool)) ?? []
        async let albumsTask = (try? await db.searchAlbums(query: trimmed, limit: pool)) ?? []
        async let tracksTask = (try? await db.searchTracks(query: trimmed, limit: pool)) ?? []
        let (rawArtists, rawAlbums, rawTracks) = await (artistsTask, albumsTask, tracksTask)

        return SearchResults(
            artists: UnifiedSearch.rank(rawArtists, query: trimmed, limit: limit) { [$0.name] },
            albums: UnifiedSearch.rank(rawAlbums, query: trimmed, limit: limit) { [$0.album, $0.artist] },
            tracks: UnifiedSearch.rank(rawTracks, query: trimmed, limit: limit) {
                [$0.title, $0.artist, $0.album]
            })
    }

    public func albumsByArtist(_ name: String) async -> [DatabaseManager.AlbumResult] {
        guard let db = database else { return [] }
        return (try? await db.albumsByArtist(name)) ?? []
    }

    public func tracksForAlbum(_ albumKey: String) async -> [DatabaseManager.LibraryTrackRow] {
        guard let db = database else { return [] }
        return (try? await db.tracksForAlbum(albumKey)) ?? []
    }

    public func browseTracks(query: String, tag: String?, limit: Int = 300,
                             order: DatabaseManager.BrowseOrder = .artist,
                             offset: Int = 0) async -> [DatabaseManager.LibraryTrackRow] {
        guard let db = database else { return [] }
        return (try? await db.browseTracks(query: query, tag: tag, limit: limit, order: order, offset: offset)) ?? []
    }

    /// Library rows for a pre-ranked match-key list (play-stat sorts) —
    /// result preserves the input ranking.
    public func tracksByMatchKeys(_ orderedKeys: [String]) async -> [DatabaseManager.LibraryTrackRow] {
        guard let db = database else { return [] }
        return (try? await db.tracksByMatchKeys(orderedKeys)) ?? []
    }

    /// Scans + JSON-parses the whole feature table — must not block main.
    public func topTags(limit: Int = 30) async -> [(tag: String, count: Int)] {
        guard let db = database else { return [] }
        return (try? await db.topTags(limit: limit)) ?? []
    }

    /// Play a single library track by id on the active output (first plays now).
    public func playTrack(id: String, title: String, artist: String?, zoneID: String? = nil) async {
        await deliver([TrackRecord(id: id, title: title, artist: artist)], to: zoneID)
    }

    /// Add tracks to the queue without interrupting playback. `next: true` uses
    /// Roon's "Add Next" instead of "Queue" (end of queue).
    public func queueTracks(_ tracks: [TrackRecord], next: Bool = false, zoneID: String) async {
        if isRemote { var c = RemoteCommand("queue"); c.zoneID = zoneID; c.tracks = tracks; c.next = next; await remote(c); return }
        guard let browse = browseService else {
            lastActionError = ActionError(message: CoreStrings.s(
                "core.error.queueNoConnection", "Wachtrij mislukt — geen verbinding met Roon."))
            return
        }
        let tracks = await resolveImportKeys(tracks)
        let action = next ? "add_next" : "queue"
        var failed = 0
        for track in tracks {
            do {
                try await browse.playByBrowse(
                    itemKey: track.id, title: track.title, artist: track.artist,
                    zoneID: zoneID, action: action)
            } catch {
                failed += 1
            }
        }
        if failed > 0 {
            lastActionError = ActionError(
                message: failed == tracks.count
                    ? CoreStrings.f("core.error.queueAllFailed",
                                    "Wachtrij mislukt — geen van de %d tracks kon worden toegevoegd.",
                                    tracks.count)
                    : CoreStrings.f("core.error.queueSomeFailed",
                                    "%d van de %d tracks konden niet in de wachtrij.",
                                    failed, tracks.count))
        }
    }

    // MARK: - LLM request analysis (shared by Generate & Recommend)

    /// The analysed scope of a free-text request: which library genres / mood
    /// tags / decades / keywords it maps to. Shared by Generate, Ask and Recommend.
    public struct RequestFilters: Sendable, Codable {
        public var genres: [String]
        public var decades: [Int]
        public var keywords: String
        public var tags: [String]
        /// CLAP mood keys (`RoonClient.knownMoodKeys`) — a MEASURED gate on the
        /// candidate pool, not a text filter (M2, GENERATE_AUDIT).
        public var moods: [String]
        /// Activity profile keys (workout/onderweg/…) — measured energy/BPM gate.
        public var activities: [String]
        /// Concrete works the request points at through WORLD knowledge — films,
        /// shows, games, musicals ("children's films" → Toy Story, Frozen, …). Matched
        /// OR-wise against title/artist/album. Metadata never says "children's film",
        /// so without this the intent fell away entirely (2026-12-10: "leuke muziek
        /// uit kinderfilms" → keyword `kinderfilm soundtrack` → 0 hits → dropped →
        /// all film music, Titanic and Morricone westerns included).
        public var titles: [String] = []

        public init(genres: [String] = [], decades: [Int] = [], keywords: String = "", tags: [String] = [],
                    moods: [String] = [], activities: [String] = []) {
            self.genres = genres
            self.decades = decades
            self.keywords = keywords
            self.tags = tags
            self.moods = moods
            self.activities = activities
        }

        public var isEmpty: Bool {
            genres.isEmpty && decades.isEmpty && keywords.isEmpty && tags.isEmpty
                && moods.isEmpty && activities.isEmpty && titles.isEmpty
        }

        private enum CodingKeys: String, CodingKey {
            case genres, decades, keywords, tags, moods, activities, titles
        }

        /// `titles` is newer than the rest: an older peer (or a stored value) that
        /// doesn't send it must still decode, so it is read with decodeIfPresent.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            genres = try c.decode([String].self, forKey: .genres)
            decades = try c.decode([Int].self, forKey: .decades)
            keywords = try c.decode(String.self, forKey: .keywords)
            tags = try c.decode([String].self, forKey: .tags)
            moods = try c.decode([String].self, forKey: .moods)
            activities = try c.decode([String].self, forKey: .activities)
            titles = try c.decodeIfPresent([String].self, forKey: .titles) ?? []
        }

        /// Human-readable Dutch scope line for a result header, e.g.
        /// "Uit Jazz · chill · 1970s (240 kandidaten)".
        public func scopeSummary(poolSize: Int) -> String {
            var parts: [String] = []
            if !genres.isEmpty  { parts.append(genres.joined(separator: ", ")) }
            if !tags.isEmpty    { parts.append(tags.joined(separator: ", ")) }
            if !moods.isEmpty   { parts.append(moods.map { RoonClient.moodLabel($0) }.joined(separator: ", ")) }
            if !activities.isEmpty {
                parts.append(activities.map { RoonClient.activityLabel($0) }.joined(separator: ", "))
            }
            if !decades.isEmpty { parts.append(decades.sorted().map { "\($0)s" }.joined(separator: ", ")) }
            if parts.isEmpty, !keywords.isEmpty { parts.append("“\(keywords)”") }
            let scope = parts.isEmpty ? "hele bibliotheek" : parts.joined(separator: " · ")
            return "Uit \(scope) (\(poolSize) kandidaten)"
        }
    }

    /// LLM stage 1 (single source of truth for Generate / Ask / Recommend): map a
    /// free-text request to library genres + mood tags + decades + keywords, each
    /// chosen from what the library actually contains. Uses JSON mode + a low
    /// temperature for faithful, near-deterministic mapping. Degrades gracefully:
    /// substring match when the LLM is unreachable, keywords-only when there's no
    /// genre/tag vocabulary yet.
    public func analyzeForFilters(request: String) async -> RequestFilters {
        let available = await allGenres(limit: 200)
        let availableTags = (await topTags(limit: 60)).map { $0.tag }
        let config = effectiveLLMConfig()

        guard !available.isEmpty || !availableTags.isEmpty else {
            // No vocabulary yet — extract decades + keywords only so the candidate
            // pool isn't a random whole-library shuffle.
            let system = """
            Extract search keywords from a music request. \
            Respond with ONLY a JSON object, no prose: {"decades": [], "keywords": ""} \
            - decades: 0-3 decade start years like 1980 if an era is implied, else []. \
            - keywords: 1-3 short English search terms capturing the mood/genre, or "".
            """
            guard let resp = try? await LLMClient.shared.complete(
                    system: system, user: "Request: \(request)", config: config,
                    jsonMode: true, temperature: 0.2, maxTokens: 256),
                  let obj = Self.firstJSONObject(resp) else {
                return RequestFilters()
            }
            return RequestFilters(decades: Self.parseDecades(obj["decades"]),
                                  keywords: (obj["keywords"] as? String) ?? "")
        }

        // Use the FULL genre vocabulary (not just top-N) so smaller genres stay
        // selectable. Roon's taxonomy is coarse (e.g. one "Jazz"), so the model is
        // told to map sub-styles to their parent; substring matching below is the
        // safety net.
        let genreList = available.prefix(80).joined(separator: ", ")
        let tagLine = availableTags.isEmpty ? ""
            : "\n- tags: 0-5 mood/vibe tags chosen EXACTLY from this list that fit the request: \(availableTags.prefix(50).joined(separator: ", "))"
        // Measured facets (M2): moods/activities gate on ANALYZED audio, so the
        // model may only pick from the fixed vocabularies the analyzer scores.
        let moodLine = "\n- moods: 0-2 mood keys chosen EXACTLY from: \(Self.knownMoodKeys.joined(separator: ", ")) — only when the request clearly implies a mood, else []."
        let activityLine = "\n- activities: 0-1 activity keys chosen EXACTLY from: \(Self.activityProfiles(calibration: nil).map(\.key).joined(separator: ", ")) — only when the request names an activity or situation (working out, driving, studying, relaxing…), else []."
        let system = """
        You map a music playlist request to library filters. \
        Respond with ONLY a JSON object, no prose: \
        {"genres": [], "decades": [], "keywords": "", "titles": [], "tags": [], "moods": [], "activities": []} \
        - genres: 0-6 names copied VERBATIM from the available list that fit the request's mood/style. The list is the COMPLETE vocabulary — never invent names. Map any sub-style in the request to its closest PARENT in the list (e.g. bebop/swing/smooth jazz/hard bop -> "Jazz"; techno/house -> the closest electronic name; baroque/opera -> "Classical"). Empty = no genre constraint. \
        - decades: 0-3 decade start years like 1980 if an era is implied, else []. \
        - keywords: short extra search terms that would LITERALLY appear in a track title, artist or album name (never a description or category like "soundtrack for kids"), or "". \
        - titles: when the request points at a CATEGORY of films, series, games or musicals (e.g. children's films, Pixar, 80s action films, Disney musicals, video games), list 10-30 well-known specific titles in that category, using their ORIGINAL (usually English) title as it appears on soundtrack albums, e.g. ["Toy Story", "Frozen", "The Lion King", "Ratatouille"]; also when it names specific works. Otherwise [].\(tagLine)\(moodLine)\(activityLine)
        Available genres: \(genreList)
        """
        guard let resp = try? await LLMClient.shared.complete(
                system: system, user: "Request: \(request)", config: config,
                jsonMode: true, temperature: 0.2, maxTokens: 700),
              let obj = Self.firstJSONObject(resp) else {
            // LLM unreachable — direct genre-name substring match.
            // "jazzy" contains "jazz" which matches genre "Jazz" without an LLM.
            let requestLower = request.lowercased()
            let matched = available.filter { requestLower.contains($0.lowercased()) }
            return RequestFilters(genres: matched)
        }

        // Expand each model-picked genre to every library genre it overlaps with,
        // so "jazz" also pulls in "Vocal Jazz", "Jazz Fusion", etc. (bidirectional
        // substring) — exact equality alone left these out → empty filter → whole-
        // library fallback that ignored the request.
        let picked = (obj["genres"] as? [Any])?.compactMap { ($0 as? String)?.lowercased() } ?? []
        var genres: [String] = []
        var seen = Set<String>()
        for p in picked where !p.isEmpty {
            for g in available {
                let gl = g.lowercased()
                guard gl.contains(p) || p.contains(gl) else { continue }
                if seen.insert(gl).inserted { genres.append(g) }
            }
        }
        let decades = Self.parseDecades(obj["decades"])
        let keywords = (obj["keywords"] as? String) ?? ""
        let tagSet = Set(availableTags.map { $0.lowercased() })
        var seenTags = Set<String>()
        // Dedup tags too (a model may echo "Chill"/"chill") so FilterChips' ForEach
        // ids stay unique.
        let tags = (obj["tags"] as? [Any])?.compactMap { ($0 as? String)?.lowercased() }
            .filter { tagSet.contains($0) && seenTags.insert($0).inserted } ?? []
        // Moods/activities: validate against the fixed measured vocabularies —
        // an invented key would gate the pool on nothing and empty it.
        let moodVocab = Set(Self.knownMoodKeys)
        var seenMoods = Set<String>()
        let moods = (obj["moods"] as? [Any])?.compactMap { ($0 as? String)?.lowercased() }
            .filter { moodVocab.contains($0) && seenMoods.insert($0).inserted } ?? []
        let activityVocab = Set(Self.activityProfiles(calibration: nil).map(\.key))
        var seenActs = Set<String>()
        let activities = (obj["activities"] as? [Any])?.compactMap { ($0 as? String)?.lowercased() }
            .filter { activityVocab.contains($0) && seenActs.insert($0).inserted } ?? []
        var seenTitles = Set<String>()
        let titles = ((obj["titles"] as? [Any]) ?? []).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.count <= 80 && seenTitles.insert($0.lowercased()).inserted }
        var result = RequestFilters(genres: genres, decades: decades, keywords: keywords, tags: tags,
                                    moods: moods, activities: activities)
        result.titles = Array(titles.prefix(40))
        return result
    }

    static func firstJSONObject(_ text: String) -> [String: Any]? {
        // `complete` already strips reasoning blocks; this is just the brace-
        // matching safety net for models that wrap JSON in prose or code fences.
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8))) as? [String: Any]
    }

    /// Robustly parse a JSON "decades" array into floored decade start-years.
    /// Handles Int (1980), Double (1980.0), and numeric strings ("1980"); floors
    /// to the decade boundary and drops anything outside 1900...2030. `Int(String(
    /// describing: 1980.0))` silently returns nil, dropping eras — this doesn't.
    nonisolated static func parseDecades(_ raw: Any?) -> [Int] {
        guard let arr = raw as? [Any] else { return [] }
        var out: [Int] = []
        for v in arr {
            var year: Int?
            if let i = v as? Int { year = i }
            else if let d = v as? Double { year = Int(d) }
            else if let s = v as? String {
                let t = s.trimmingCharacters(in: .whitespaces)
                year = Int(t) ?? Double(t).map(Int.init)
            }
            guard let y = year, y >= 1900, y <= 2030 else { continue }
            let decade = (y / 10) * 10
            if !out.contains(decade) { out.append(decade) }
        }
        return out
    }

    /// Distinct albums whose tracks match the filters — a candidate pool for
    /// album-level recommendation. Shuffled so the LLM sees a varied sample.
    public func candidateAlbums(filters: RequestFilters, limit: Int = 60) async -> [DatabaseManager.AlbumResult] {
        var opts = DatabaseManager.FilterOptions()
        opts.genres = filters.genres
        opts.decades = filters.decades
        opts.tags = filters.tags
        // Keywords from the LLM are often multi-word mood phrases ("Smooth, Late Night")
        // that the FTS5 AND-query can't match, yielding 0 results and triggering the
        // whole-library fallback. Only apply keywords when no genre/tag constraint.
        opts.keywords = (filters.genres.isEmpty && filters.tags.isEmpty) ? filters.keywords : ""
        opts.excludeLive = true
        opts.limit = 4000
        var tracks = await filterTracks(options: opts)
        if tracks.count < 30, !opts.tags.isEmpty {
            // Tags need synced audio features — relax them first.
            opts.tags = []
            tracks = await filterTracks(options: opts)
        }
        if tracks.count < 30, !opts.genres.isEmpty {
            // Genre filter too narrow — drop genres but keep keywords/decades so
            // the pool stays relevant instead of falling back to the whole library.
            opts.genres = []
            tracks = await filterTracks(options: opts)
        }
        if tracks.count < 30 {
            // Everything too narrow — full library fallback.
            opts.decades = []; opts.keywords = ""
            tracks = await filterTracks(options: opts)
        }

        var counts: [String: Int] = [:]
        for t in tracks { if let k = t.albumKey { counts[k, default: 0] += 1 } }
        var seen = Set<String>()
        var albums: [DatabaseManager.AlbumResult] = []
        for t in tracks {
            guard let k = t.albumKey, !k.isEmpty, !seen.contains(k) else { continue }
            seen.insert(k)
            albums.append(DatabaseManager.AlbumResult(
                albumKey: k, album: t.album ?? "", artist: t.artist, year: t.year, trackCount: counts[k] ?? 0,
                imageKey: t.imageKey
            ))
        }
        albums.shuffle()
        albums = Array(albums.prefix(limit))

        // Attach genres so the step-3 LLM can match by vibe rather than artist
        // name alone. No-op when track_genres is empty.
        if let db = database, !albums.isEmpty {
            let keys = albums.map(\.albumKey)
            let genreMap = (try? await db.genresForAlbumKeys(keys)) ?? [:]
            if !genreMap.isEmpty {
                for i in albums.indices {
                    albums[i].genres = genreMap[albums[i].albumKey] ?? []
                }
            }
        }
        return albums
    }

}
