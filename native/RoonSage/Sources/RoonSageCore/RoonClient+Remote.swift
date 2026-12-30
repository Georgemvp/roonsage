import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Observation

/// How a RoonClient talks to Roon.
public enum RoonControlMode: Sendable {
    /// Direct Roon WebSocket — the always-on server build.
    case direct
    /// Via the RoonSage server over HTTP — the Mac/iOS client apps. No Roon
    /// extension is registered on this device; playback is proxied.
    case server
}

// MARK: - Wire DTOs (server ⇄ client, over /playback and /command on port 5767)

/// Live playback state the server hands to client apps.
public struct PlaybackSnapshot: Codable, Sendable {
    public var zones: [Zone]
    public var queueItems: [RoonClient.QueueItem]
    public var roonConnected: Bool
    public var coreName: String?
    public var coreHost: String?
    public var corePort: Int
    public var trackCount: Int
    /// Opaque "library changed" marker (track count + last-sync time). Clients
    /// re-pull the library when it differs from what they last imported.
    public var libraryRevision: String?
}

/// A control command a client sends to the server. Flat (not an enum with
/// associated values) so it round-trips as plain JSON. `action` selects the
/// RoonClient method; the rest are optional params.
public struct RemoteCommand: Codable, Sendable {
    public var action: String
    public var zoneID: String?
    public var outputID: String?
    public var value: Int?
    public var delta: Int?
    public var muted: Bool?
    public var seconds: Double?
    public var enabled: Bool?
    public var mode: String?
    public var fromZoneID: String?
    public var toZoneID: String?
    public var queueItemID: Int?
    public var next: Bool?
    public var tracks: [TrackRecord]?

    public init(_ action: String) { self.action = action }
}

/// Body of a refused `/command`.
struct CommandFailure: Codable, Sendable {
    var ok = false
    var error: String
}

@MainActor
extension RoonClient {

    // MARK: - Server side (the analyzer/server build, .direct mode)

    /// `zones` with the live per-second seek laid over it. Everything that hands a
    /// position to a client has to read this one: `zones` itself keeps the value of
    /// the last track change or play/pause.
    var zonesWithLiveSeek: [Zone] { Self.overlaying(zones, liveSeek: liveSeek) }

    static func overlaying(_ zones: [Zone], liveSeek: [String: Double]) -> [Zone] {
        zones.map { zone -> Zone in
            guard let live = liveSeek[zone.id], zone.nowPlaying != nil else { return zone }
            var z = zone
            z.seekPosition = live
            return z
        }
    }

    /// Snapshot of the server's live Roon state for a client poll. When `zoneID`
    /// is given, (idempotently) subscribes to that zone's queue so the client
    /// sees the right queue.
    public func playbackSnapshot(forZone zoneID: String?) -> PlaybackSnapshot {
        if let zoneID, !zoneID.isEmpty, queueZoneID != zoneID {
            startQueue(zoneID: zoneID)
        }
        var coreName: String?
        if case let .connected(name) = connectionState { coreName = name }
        let lastSync = (try? database?.syncStateValue(forKey: "last_sync"))
        // featuresRevision is a CACHED in-memory string (set by the analyzer app
        // when it starts serving) — NOT a per-poll DB query, which previously
        // stalled this MainActor path. It changes when analyses change, so
        // remotes auto-re-pull features/embeddings even if the Roon library
        // itself didn't change.
        // Overlay the live per-second seek (kept out of the observable `zones`)
        // so remote clients see an accurate, advancing position instead of the
        // last structural value frozen until the next track change.
        return PlaybackSnapshot(
            zones: zonesWithLiveSeek,
            queueItems: queueItems,
            roonConnected: connectionState.isConnected,
            coreName: coreName,
            coreHost: coreHost,
            corePort: Int(corePort),
            trackCount: trackCount,
            libraryRevision: "\(trackCount)|\(lastSync ?? "")|\(featuresRevision)"
        )
    }

    /// Encoded `/playback` body for the share server (keeps RoonClient.shared
    /// access on the MainActor).
    public func snapshotData(forZone zone: String?) -> Data {
        (try? JSONEncoder().encode(playbackSnapshot(forZone: zone))) ?? Data("{}".utf8)
    }

    /// What became of a `/command`. The client undoes its optimistic update and shows the reason on `failed`.
    public enum RemoteCommandOutcome: Equatable, Sendable {
        case done
        case malformed
        case failed(String)
    }

    /// Decode + run a `/command` body.
    public func runRemoteCommandData(_ data: Data) async -> RemoteCommandOutcome {
        guard let cmd = try? JSONDecoder().decode(RemoteCommand.self, from: data) else { return .malformed }
        return await applyRemoteCommand(cmd)
    }

    /// Execute a proxied command on the real Roon connection (server side).
    @discardableResult
    public func applyRemoteCommand(_ c: RemoteCommand) async -> RemoteCommandOutcome {
        Log.info("remote-command '\(c.action)' zone=\(c.zoneID ?? "-") tracks=\(c.tracks?.count ?? 0) (mode=\(controlMode), transport=\(transportService != nil), browse=\(browseService != nil))", category: .network)
        let sink = ActionErrorSink()
        let known = await Self.$actionErrorSink.withValue(sink) { await dispatch(c) }
        guard known else { return .malformed }
        return sink.message.map(RemoteCommandOutcome.failed) ?? .done
    }

    /// False when the action is unknown or misses a parameter.
    private func dispatch(_ c: RemoteCommand) async -> Bool {
        switch c.action {
        case "playPause", "next", "previous", "curate", "queue", "playFromHere", "seek", "setShuffle", "setRepeat":
            guard let zone = c.zoneID else { return false }
            return await dispatch(c, zone: zone)
        case "setVolume":
            guard let output = c.outputID, let value = c.value else { return false }
            await setVolume(outputID: output, value: value)
        case "adjustVolume":
            guard let output = c.outputID, let delta = c.delta else { return false }
            await adjustVolume(outputID: output, delta: delta)
        case "toggleMute":
            guard let output = c.outputID, let muted = c.muted else { return false }
            await toggleMute(outputID: output, muted: muted)
        case "transferZone":
            guard let from = c.fromZoneID, let to = c.toZoneID else { return false }
            await transferZone(fromZoneID: from, toZoneID: to)
        default:
            return false
        }
        return true
    }

    private func dispatch(_ c: RemoteCommand, zone: String) async -> Bool {
        switch c.action {
        case "playPause": await playPause(zoneID: zone)
        case "next": await next(zoneID: zone)
        case "previous": await previous(zoneID: zone)
        case "seek":
            guard let seconds = c.seconds else { return false }
            await seek(zoneID: zone, seconds: seconds)
        case "setShuffle":
            guard let enabled = c.enabled else { return false }
            await setShuffle(zoneID: zone, enabled: enabled)
        case "setRepeat":
            guard let mode = c.mode else { return false }
            await setRepeat(zoneID: zone, mode: mode)
        case "playFromHere":
            guard let item = c.queueItemID else { return false }
            await playFromHere(zoneID: zone, queueItemID: item)
        // The answer waits until the first track plays, so a client hears it when nothing starts. The rest of the
        // queue takes a second or so per track and goes on in the background.
        case "curate":
            guard let tracks = c.tracks else { return false }
            await startTracks(tracks, zoneID: zone)
        // Adding has no single moment at which it worked; only a missing connection is known right away.
        case "queue":
            guard let tracks = c.tracks else { return false }
            guard browseService != nil else { await queueTracks(tracks, next: c.next ?? false, zoneID: zone); return true }
            Task { await self.queueTracks(tracks, next: c.next ?? false, zoneID: zone) }
        default: return false
        }
        return true
    }

    // MARK: - Client side (the Mac/iOS apps, .server mode)

    /// Switch this process to server (proxy) mode. Call once at launch before
    /// connecting. The client never registers a Roon extension.
    public static func useServerMode() {
        // Set the DB filename BEFORE the `shared` access below (which triggers
        // its lazy init and opens the database) so the client uses its own file
        // and never shares the server's library.db on the same machine.
        databaseFileOverride = "client-library.db"
        shared.controlMode = .server
        // A thin client must not run (or advertise) a share server: the macOS
        // autostart happens during init while the mode still looks `.direct`, so
        // stop it now that we know this is a client. Otherwise the client would
        // find its own Bonjour advertisement and "connect" to localhost.
        shared.setLibrarySharing(enabled: false)
    }

    /// "Connect" in server mode: find the RoonSage server and start polling its
    /// playback state. Safe to call repeatedly.
    func startServerMode(forceReconnectStream: Bool = false) async {
        guard isRemote else { return }
        if forceReconnectStream {
            remoteEventTask?.cancel()
            remoteEventTask = nil
            remotePollTask?.cancel()
            remotePollTask = nil
        }
        // A client must never target loopback — that's its own (legacy) share
        // server, not the real one. Drop a remembered localhost so we re-discover
        // the actual server; also self-heals a bad value persisted by an earlier
        // build that discovered itself.
        if let base = remoteBaseURL, let h = URL(string: base)?.host, Self.isLoopback(h) {
            remoteBaseURL = nil
        }
        // Re-discover when we have no server yet OR the remembered one has gone
        // quiet — a server that moved to a new DHCP address is found again via
        // Bonjour without the user re-typing anything. (Split out so the `await`
        // isn't inside a `||` autoclosure, which the compiler rejects.)
        let needsDiscovery: Bool
        if let base = remoteBaseURL {
            needsDiscovery = !(await shareServerReachable(base))
        } else {
            needsDiscovery = true
        }
        if needsDiscovery {
            connectionState = .discovering
            if let found = await discoverShareServer() {
                remoteBaseURL = found
            } else if remoteBaseURL == nil,
                      let saved = UserDefaults.standard.string(forKey: "library_import_url"),
                      let h = URL(string: saved)?.host, !Self.isLoopback(h) {
                remoteBaseURL = saved
            }
        }
        guard let live = remoteBaseURL else {
            // In de standalone Plex-modus is er GEEN server, en dat is geen fout.
            // Deze melding stond bij een Plex-only toestel permanent boven de
            // bibliotheek — de app zeurde om iets wat expliciet optioneel is
            // (user, 2026-08-23: "hij blijft zeuren om RoonSage server").
            connectionState = plexStandalone
                ? .disconnected
                : .failed("Geen RoonSage-server gevonden op het netwerk.")
            return
        }
        // Remember the live address so the connect screen and next launch
        // reconnect straight to it (never a loopback address). Outside the
        // discovery branch on purpose: a manually typed address that was
        // directly reachable used to skip persistence entirely.
        if let host = URL(string: live)?.host, !Self.isLoopback(host) {
            persistHost(host, port: LibraryShareServer.defaultPort)
            UserDefaults.standard.set(live, forKey: "library_import_url")
            Self.rememberServerHosts([host])
        }
        startRemotePolling()
        startRemoteEventStream()
        await pollPlaybackOnce()
    }

    public func restartRemoteEventStream() {
        guard isRemote else { return }
        remoteEventTask?.cancel()
        remoteEventTask = nil
        startRemoteEventStream()
    }

    /// Quick liveness probe of a share-server base URL (`/health` → 200). Used to
    /// decide whether the remembered server is still there before trusting it.
    private func shareServerReachable(_ base: String) async -> Bool {
        guard let url = URL(string: "\(base)/health") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 3
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return false }
        // Piggyback: /health advertises every address the server answers on
        // (LAN + ZeroTier). Harvest them on each successful check so the phone
        // already knows the ZeroTier address before it ever leaves the house.
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let advertised = obj["hosts"] as? [String], !advertised.isEmpty {
            Self.rememberServerHosts(advertised)
        }
        return true
    }

    /// Poll cadence while no event stream is delivering. Unchanged from before.
    private static let remotePollInterval: UInt64 = 1_500_000_000
    /// Poll cadence while the stream IS delivering — a slow safety net, not the
    /// primary path, so a stream that dies silently is still noticed.
    private static let remotePollFallbackInterval: UInt64 = 15_000_000_000
    /// How stale the last event may be before we stop trusting the stream.
    private static let eventStreamFreshness: TimeInterval = 30

    var eventStreamIsLive: Bool {
        guard let last = lastPlaybackEventAt else { return false }
        return Date().timeIntervalSince(last) < Self.eventStreamFreshness
    }

    private func startRemotePolling() {
        guard remotePollTask == nil else { return }
        remotePollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                await self?.pollPlaybackOnce()
                // Back right off while the stream is healthy: it already delivers
                // every change within ~1.5 s, so polling on top of it is pure
                // duplicate traffic. The slow tick stays as a safety net for a
                // stream that dies without closing (NAT timeout, sleeping phone).
                let live = self?.eventStreamIsLive ?? false
                try? await Task.sleep(nanoseconds: live ? Self.remotePollFallbackInterval
                                                        : Self.remotePollInterval)
            }
        }
    }

    /// Subscribe to `GET /events` and apply snapshots as they arrive. Falls back
    /// silently: if the server is too old to serve the route, or the stream dies,
    /// the poll above simply keeps running at its original cadence.
    private func startRemoteEventStream() {
        guard remoteEventTask == nil else { return }
        remoteEventTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.consumeEventStream()
                guard !Task.isCancelled else { return }
                // Reconnect, but never hot-loop against a server that refuses.
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    private func consumeEventStream() async {
        guard isRemote, let base = remoteBaseURL else { return }
        var comps = URLComponents(string: "\(base)/events")
        if let z = selectedZoneID { comps?.queryItems = [URLQueryItem(name: "zone", value: z)] }
        guard let url = comps?.url else { return }
        var req = URLRequest(url: url)
        // The stream is meant to stay open; the server's keepalive comment every
        // 30 s is what proves it is alive, so the timeout only needs to outlast that.
        req.timeoutInterval = 120
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        authorizeShareRequest(&req)

        #if os(Linux)
        // URLSession.bytes(for:) is unavailable in swift-corelibs-foundation.
        // Headless Linux servers poll/serve instead of opening client SSE streams.
        lastPlaybackEventAt = nil
        return
        #else
        let serverHost = URL(string: base)?.host
        do {
            let (stream, resp) = try await URLSession.shared.bytes(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return }
            Log.info("eventstream verbonden met \(base)", category: .network)
            for try await line in stream.lines {
                if Task.isCancelled { return }
                // Keepalive comments start with ':' and carry no payload; they
                // still count as proof of life.
                if line.hasPrefix(":") { lastPlaybackEventAt = Date(); continue }
                guard line.hasPrefix("data: ") else { continue }
                let json = Data(line.dropFirst("data: ".count).utf8)
                guard let snap = try? JSONDecoder().decode(PlaybackSnapshot.self, from: json) else { continue }
                lastPlaybackEventAt = Date()
                remotePollFailures = 0
                applyPlaybackSnapshot(snap, base: base, serverHost: serverHost)
            }
        } catch {
            // A dropped stream is ordinary (sleep, network switch, server restart).
            // The poll keeps the UI correct meanwhile; the loop above reconnects.
            Log.debug("eventstream onderbroken: \(error.localizedDescription)", category: .network)
        }
        lastPlaybackEventAt = nil
        #endif
    }

    func stopServerMode() {
        remotePollTask?.cancel()
        remotePollTask = nil
        remoteEventTask?.cancel()
        remoteEventTask = nil
        lastPlaybackEventAt = nil
    }

    /// Attach this device's token + friendly name so the server accepts the
    /// request (master token, or an approved device token). On a fresh client
    /// `ensureDeviceToken()` mints a random token so it shows up as "pending" on
    /// the server for one-tap approval — no manual token entry needed.
    func authorizeShareRequest(_ req: inout URLRequest) {
        // On the server-of-record `ensureDeviceToken()` returns the master token
        // (already set) and the request is loopback/token-exempt anyway; on a
        // client it returns the paired or freshly-minted device token.
        req.setValue(LibraryShareServer.ensureDeviceToken(), forHTTPHeaderField: LibraryShareServer.tokenHeader)
        req.setValue(LibraryShareServer.thisDeviceName, forHTTPHeaderField: LibraryShareServer.deviceHeader)
    }

    /// Fetch /playback once and map it onto the observable state the UI binds to.
    func pollPlaybackOnce() async {
        guard isRemote, let base = remoteBaseURL else { return }
        var comps = URLComponents(string: "\(base)/playback")
        if let z = selectedZoneID { comps?.queryItems = [URLQueryItem(name: "zone", value: z)] }
        guard let url = comps?.url else { return }
        var req = URLRequest(url: url)
        // Tolerant: a heavy generate (Ollama on the server) or a long curate
        // queue-load can stall /playback well past a few seconds.
        req.timeoutInterval = 12
        authorizeShareRequest(&req)
        let serverHost = URL(string: base)?.host
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let snap = try? JSONDecoder().decode(PlaybackSnapshot.self, from: data) else {
            // Transient blip — keep last-known zones and only fall back to the
            // connect screen after several misses in a row.
            remotePollFailures += 1
            if remotePollFailures >= 5 {
                connectionState = .disconnected
                // Five misses in a row and we've never had a session this run:
                // we are away from the server, not mid-blip. Slide into offline
                // mode so a phone with a synced library and downloads opens on
                // its music instead of parking on the connect screen.
                //
                // `connectionState.didSet` does this for `.failed`, but this path
                // sets `.disconnected` — which is why the app sat on the connect
                // screen with 15 downloaded tracks behind it, the one case the
                // whole download tier exists for. The `hasLiveSession` guard
                // keeps a genuine blip at home (where we did connect) on the
                // reconnect path.
                if !hasLiveSession, hasLocalLibrary, !offlineMode { enterOfflineMode() }
                // A network switch (wifi → 4G/5G) leaves the old address dead
                // while the server is still reachable on another one (ZeroTier).
                // Re-discover across all known addresses instead of polling the
                // dead IP forever; every-5th-failure so we don't browse per poll.
                if remotePollFailures % 5 == 0, !isRediscovering {
                    isRediscovering = true
                    Task { [weak self] in
                        await self?.startServerMode()
                        self?.isRediscovering = false
                    }
                }
            }
            return
        }

        applyPlaybackSnapshot(snap, base: base, serverHost: serverHost)
    }

    /// Which host a thin client should fetch album art from (`imageURL` builds
    /// `http://<coreHost>:<corePort>/api/image/…` and returns nil without one, so
    /// getting this wrong means no artwork anywhere).
    ///
    /// - The server reports the Core host as *it* sees it. Loopback, or any
    ///   address the server itself answers on, is useless to a client — substitute
    ///   the address this connection actually runs over, so art loads off-LAN too.
    /// - **A nil report is not "no Core".** The server can be `.connected` with no
    ///   host after a stale socket's close raced its registration (fixed on the
    ///   server side too). Falling back to the server host is right for this
    ///   topology: the Core runs on the machine serving us. Without this a fresh
    ///   install never gets a host at all — which is how every screen lost its
    ///   artwork on 2026-08-08.
    /// - Never downgrade a host we already have to nil: a momentary blip should
    ///   not blank the art that is already on screen.
    nonisolated static func resolvedCoreHost(reported: String?, serverHost: String?,
                                             roonConnected: Bool, current: String?,
                                             knownHosts: [String]) -> String? {
        guard let reported, !reported.isEmpty else {
            guard roonConnected else { return current }
            return serverHost ?? current
        }
        let isServerItself = isLoopback(reported) || knownHosts.contains(reported)
        return (isServerItself ? serverHost : reported) ?? reported
    }

    /// Map a `PlaybackSnapshot` onto the observable state the UI binds to. Shared
    /// by the `/playback` poll and the `/events` stream, so both paths produce
    /// exactly the same result — the stream is a transport change, not a
    /// behaviour change.
    /// Which zone list a snapshot should leave on screen.
    ///
    /// A server whose Roon link is momentarily down reports zero zones. Taking
    /// that literally blanks the picker, disables every play button and empties
    /// Now Playing for the two seconds of a reconnect — the same "never
    /// downgrade to nothing on a blip" rule `resolvedCoreHost` already applies
    /// to the artwork host. An EMPTY list from a *connected* server is real
    /// (every zone actually gone) and is passed through.
    nonisolated static func zonesAfterSnapshot(incoming: [Zone], current: [Zone],
                                               roonConnected: Bool) -> [Zone] {
        if !roonConnected, incoming.isEmpty { return current }
        return incoming
    }

    func applyPlaybackSnapshot(_ snap: PlaybackSnapshot, base: String, serverHost: String?) {
        let freshZones = Self.zonesAfterSnapshot(incoming: snap.zones, current: zones,
                                                 roonConnected: snap.roonConnected)
        zonesAreStale = !snap.roonConnected && !freshZones.isEmpty
        zones = freshZones
        zoneMap = Dictionary(uniqueKeysWithValues: freshZones.map { ($0.id, $0) })
        queueItems = snap.queueItems
        // The server reports the Core host as it sees it; when the Core runs on
        // the server itself that's loopback — or its LAN address, which is one
        // of the server's own advertised addresses and equally unreachable from
        // 4G/5G. In both cases use the address this connection actually runs
        // over, so album art (Core /api/image) loads off-LAN too.
        coreHost = Self.resolvedCoreHost(reported: snap.coreHost,
                                         serverHost: serverHost,
                                         roonConnected: snap.roonConnected,
                                         current: coreHost,
                                         knownHosts: Self.knownServerHosts())
        corePort = UInt16(snap.corePort)
        trackCount = snap.trackCount

        if snap.roonConnected {
            remotePollFailures = 0
            connectionState = .connected(coreName: snap.coreName ?? "RoonSage Server")
        } else {
            // Server reachable but its Roon link is momentarily down — tolerate a
            // few before showing "connecting" so the UI doesn't flicker.
            remotePollFailures += 1
            if remotePollFailures >= 5 {
                connectionState = .connecting(host: serverHost ?? "server")
            }
        }

        // Auto-refresh: pull the library once in the background when the server's
        // copy changed, when we've never imported here (stored revision nil), or
        // after a client update (app version changed — picks up import-format
        // fixes like genres/features without a manual sync). Keyed so it runs
        // once per change, not per poll.
        let storedRev = UserDefaults.standard.string(forKey: "imported_library_revision")
        let storedVer = UserDefaults.standard.string(forKey: "imported_app_version")
        if let rev = snap.libraryRevision,
           rev != storedRev || Self.appVersion != storedVer,
           !isSyncing, !isImportingFromServer {
            isImportingFromServer = true
            Task { [weak self] in await self?.refreshLibraryFromServer(base: base, revision: rev) }
        }
    }

    static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    /// Features endpoint: the configured analyzer URL, or — when the server
    /// didn't report one (it IS the analyzer and never set `analyzer_url`) — the
    /// server's own host on the analyzer's default port (5766). Persists the
    /// derived value so later syncs have it.
    func featuresURL(serverBase: String) -> String {
        let a = analyzerURL
        // Remote client: share server (5767) and analyzer (5766) are the same
        // machine, so follow the host of the LIVE connection. The stored
        // analyzer URL usually carries the LAN address, which is unreachable on
        // 4G/5G while the connection itself runs over the ZeroTier address —
        // features sync and local playback (/audio) must move along with it.
        // Not persisted to `analyzerURL`, so the setting doesn't flip-flop
        // between networks.
        if isRemote, let host = URL(string: serverBase)?.host {
            let port = URL(string: a)?.port ?? 5766
            return "http://\(host):\(port)"
        }
        if !a.isEmpty { return a }
        if let host = URL(string: serverBase)?.host {
            let derived = "http://\(host):5766"
            analyzerURL = derived
            return derived
        }
        return a
    }

    /// Background library (+features) re-import triggered by a revision change.
    func refreshLibraryFromServer(base: String, revision: String) async {
        defer { isImportingFromServer = false }
        // Refresh settings first so the analyzer URL (and Roon host) stay correct
        // — the server now advertises its analyzer endpoint, so features pull
        // from the right port without guessing.
        _ = await importSettings(fromMac: base)
        guard await importLibrary(fromMac: base) != nil else { return }
        let aURL = featuresURL(serverBase: base)
        if !aURL.isEmpty { _ = await syncAudioFeatures(from: aURL) }
        UserDefaults.standard.set(revision, forKey: "imported_library_revision")
        UserDefaults.standard.set(Self.appVersion, forKey: "imported_app_version")
    }

    /// One-shot fetch of the server's current library revision (used to record a
    /// baseline after a manual sync so auto-refresh doesn't re-import).
    func fetchLibraryRevision(base: String) async -> String? {
        guard let url = URL(string: "\(base)/playback") else { return nil }
        var req = URLRequest(url: url); req.timeoutInterval = 5
        authorizeShareRequest(&req)
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let snap = try? JSONDecoder().decode(PlaybackSnapshot.self, from: data) else { return nil }
        return snap.libraryRevision
    }

    /// Send a proxied command to the server, then immediately re-poll so the UI
    /// reflects the result without waiting for the next tick.
    ///
    /// Returns whether the server accepted it, so an optimistic UI update can be
    /// rolled back when it didn't (see `TransportIntent`). Discardable: most
    /// callers still only care about the toast.
    @discardableResult
    func remote(_ command: RemoteCommand) async -> Bool {
        guard let base = remoteBaseURL, let url = URL(string: "\(base)/command") else {
            lastActionError = ActionError(message: CoreStrings.s(
                "core.error.noServer", "Geen verbinding met de RoonSage-server."))
            return false
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONEncoder().encode(command)
        authorizeShareRequest(&req)
        // Queue-loading commands can take far longer server-side than the rest
        // (an old server that still blocks the response would otherwise time out
        // mid-load); a truly-down server still fails fast via connection refusal.
        req.timeoutInterval = (command.action == "curate" || command.action == "queue") ? 180 : 8
        let answer = try? await URLSession.shared.data(for: req)
        if (answer?.1 as? HTTPURLResponse)?.statusCode == 200 {
            await pollPlaybackOnce()
            return true
        }
        // The server reached Roon but Roon refused: say what it said, not that the server is gone.
        if let body = answer?.0, let failure = try? JSONDecoder().decode(CommandFailure.self, from: body) {
            lastActionError = ActionError(message: failure.error)
            return false
        }
        lastActionError = ActionError(message: CoreStrings.s(
            "core.error.commandFailed", "Commando mislukt — is de RoonSage-server bereikbaar?"))
        return false
    }
}
