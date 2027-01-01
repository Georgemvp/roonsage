import Foundation

/// Fan-out of playback state to connected clients over one long-lived stream,
/// replacing per-client polling.
///
/// Before this, every remote client asked `GET /playback` every 1.5 s
/// (`RoonClient+Remote.startRemotePolling`) and the server closed the connection
/// after each answer — so one phone cost 40 full snapshots and 40 TCP handshakes
/// a minute, whether or not anything had changed, and a second device doubled it.
///
/// The hub inverts that: **one** internal ticker per distinct zone, and clients
/// only receive bytes when the snapshot actually differs. Idle listening costs a
/// keepalive comment every 30 s instead of 2400 snapshots an hour.
///
/// Honest about what this is: the ticker still *polls* `RoonClient` internally,
/// because the Roon extension API gives no change callback we could subscribe to
/// (see `docs/guardrails/PROJECT.md#roon-api-constraints`). What it removes is the
/// per-client network cost, which is the part that was actually expensive — and
/// it removes it regardless of how many clients connect.
///
/// Subscribers get snapshot-then-deltas: the current state on connect, changes
/// afterwards. A client that reconnects is therefore never left staring at an
/// empty screen waiting for the next change.
public actor PlaybackEventHub {

    public static let shared = PlaybackEventHub()

    /// How often the ticker asks RoonClient for a fresh snapshot. Matches the old
    /// per-client poll cadence, so responsiveness is unchanged — the difference is
    /// that this runs once for everyone instead of once per client.
    static let tickInterval: TimeInterval = 1.5

    /// Idle streams get a comment line this often so proxies, NAT tables and
    /// ZeroTier don't silently drop a connection that looks dead.
    static let keepaliveInterval: TimeInterval = 30

    private struct Subscriber {
        let zoneKey: String                       // "" = no specific zone
        /// Wants to know when something changes, not the full snapshot (whose position moves every tick).
        let nowOnly: Bool
        let write: @Sendable (Data) -> Void
    }

    private var subscribers: [UUID: Subscriber] = [:]
    private var ticker: Task<Void, Never>?
    /// Last body digest per zone, so we push changes rather than repeats.
    private var lastDigest: [String: String] = [:]
    private var lastRoonNowDigest: String?
    private var lastKeepalive = Date.distantPast

    public init() {}

    public var subscriberCount: Int { subscribers.count }

    /// Broadcast an arbitrary named event (`mix`, `discovery`, `analyzer`, etc.) to all connected streams.
    public func publish(event: String, payload: [String: Any]) {
        guard !subscribers.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: payload, options: []) else { return }
        let frame = Self.frame(event: event, data: data)
        for sub in subscribers.values { sub.write(frame) }
    }

    /// Register a stream. `write` receives fully-framed SSE bytes. Returns the id
    /// to pass to `unsubscribe` when the connection dies.
    public func subscribe(zone: String?, nowOnly: Bool = false, write: @escaping @Sendable (Data) -> Void) -> UUID {
        let id = UUID()
        let key = zone ?? ""
        subscribers[id] = Subscriber(zoneKey: key, nowOnly: nowOnly, write: write)
        // Snapshot-then-deltas: hand the newcomer the current state immediately.
        // Also drop this zone's remembered digest so the next tick re-evaluates
        // from scratch rather than assuming the newcomer has seen it.
        lastDigest[key] = nil
        lastRoonNowDigest = nil
        startTickerIfNeeded()
        return id
    }

    public func unsubscribe(_ id: UUID) {
        subscribers[id] = nil
        if subscribers.isEmpty {
            ticker?.cancel()
            ticker = nil
            lastDigest.removeAll()
            lastRoonNowDigest = nil
        }
    }

    /// SSE frame: `event: <name>` + one `data:` line + a blank line.
    static func frame(event: String, data: Data) -> Data {
        var out = Data("event: \(event)\ndata: ".utf8)
        out.append(data)
        out.append(Data("\n\n".utf8))
        return out
    }

    static let keepaliveFrame = Data(": keepalive\n\n".utf8)

    private func startTickerIfNeeded() {
        guard ticker == nil, !subscribers.isEmpty else { return }
        ticker = Task { [weak self] in await self?.tick() }
    }

    /// Immediately checks for changed playback / `roon_now` state and pushes it to subscribers.
    /// Driven by `RoonClient.applyZoneUpdate` / `applyQueue` so changes arrive in milliseconds.
    public func notifyChange() async {
        guard !subscribers.isEmpty else { return }
        await flush()
    }

    private func flush() async {
        let zones = Set(subscribers.values.filter { !$0.nowOnly }.map(\.zoneKey))

        for key in zones {
            let data = await RoonClient.shared.snapshotData(forZone: key.isEmpty ? nil : key)
            let digest = HTTPPayload.etag(for: data)
            guard lastDigest[key] != digest else { continue }
            lastDigest[key] = digest
            let payload = Self.frame(event: "playback", data: data)
            for sub in subscribers.values where sub.zoneKey == key && !sub.nowOnly {
                sub.write(payload)
            }
        }

        // Broadcast unified `roon_now` event to global subscribers whenever any zone changes state/track/volume.
        if subscribers.values.contains(where: { $0.zoneKey.isEmpty }) {
            let nowRows = await Self.currentRoonNowPayload()
            if let nowData = try? JSONSerialization.data(withJSONObject: nowRows, options: [.sortedKeys]) {
                let digest = Self.roonNowDigest(nowRows)
                if lastRoonNowDigest != digest {
                    lastRoonNowDigest = digest
                    let frame = Self.frame(event: "roon_now", data: nowData)
                    for sub in subscribers.values where sub.zoneKey.isEmpty {
                        sub.write(frame)
                    }
                }
            }
        }
    }

    private func tick() async {
        while !Task.isCancelled {
            if subscribers.isEmpty { ticker = nil; return }
            await flush()

            if Date().timeIntervalSince(lastKeepalive) >= Self.keepaliveInterval {
                lastKeepalive = Date()
                for sub in subscribers.values { sub.write(Self.keepaliveFrame) }
            }

            try? await Task.sleep(nanoseconds: UInt64(Self.tickInterval * 1_000_000_000))
        }
    }

    /// What makes a `roon_now` worth sending: everything except the position, which
    /// moves every second while clients count along themselves.
    static func roonNowDigest(_ payload: [String: Any]) -> String {
        let rows = (payload["zones"] as? [[String: Any]] ?? []).map { $0.filter { $0.key != "position" } }
        let data = (try? JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys])) ?? Data()
        return HTTPPayload.etag(for: data)
    }

    private static func currentRoonNowPayload() async -> [String: Any] {
        let zones = await MainActor.run { RoonClient.shared.zonesWithLiveSeek }
        let sorted = zones.sorted { ($0.state == .playing ? 0 : 1, $0.displayName) < ($1.state == .playing ? 0 : 1, $1.displayName) }
        var rows: [[String: Any]] = []
        for z in sorted {
            guard let np = z.nowPlaying, !np.title.isEmpty else { continue }
            var volume: Any = NSNull()
            if let out = z.outputs.first(where: { $0.volume != nil }), let v = out.volume {
                let steps = v.type == "incremental"
                volume = [
                    "output_id": out.id, "type": v.type ?? "number", "min": v.min, "max": v.max,
                    "value": steps ? NSNull() : v.value as Any, "step": v.step, "is_muted": v.isMuted,
                ] as [String: Any]
            }
            rows.append([
                "zone_id": z.id, "zone": z.displayName, "display_name": z.displayName, "state": z.state.rawValue,
                "title": np.title, "artist": np.artist ?? "", "album": np.album ?? "",
                "length": np.length ?? NSNull(), "position": z.seekPosition.map { Int($0) } ?? NSNull(),
                "volume": volume,
            ])
        }
        return ["zones": rows]
    }
}
