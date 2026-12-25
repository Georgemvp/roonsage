import AudioAnalysis
import Foundation

/// Exact per-zone Roon play & skip tracker (port of `mediasage-roon/backend/roon_plays.py`).
///
/// ListenBrainz only hears scrobbled tracks and must infer skips from gaps. Observing Roon
/// zone state directly yields exact played duration and distinguishes `completed`, `heard`,
/// `skipped` (replaced while playing before half its length / 4 min), and `stopped`.
public actor RoonPlayTracker {

    public enum PlayOutcome: String, Sendable, Codable, Equatable {
        case completed
        case heard
        case skipped
        case stopped
    }

    public struct PlayEvent: Sendable, Codable, Equatable {
        public let startedAt: Int
        public let zone: String
        public let artist: String?
        public let title: String?
        public let album: String?
        public let lengthSeconds: Double?
        public let playedSeconds: Double
        public let outcome: PlayOutcome
        public var trackID: String?

        public init(
            startedAt: Int,
            zone: String,
            artist: String?,
            title: String?,
            album: String?,
            lengthSeconds: Double?,
            playedSeconds: Double,
            outcome: PlayOutcome,
            trackID: String? = nil
        ) {
            self.startedAt = startedAt
            self.zone = zone
            self.artist = artist
            self.title = title
            self.album = album
            self.lengthSeconds = lengthSeconds
            self.playedSeconds = playedSeconds
            self.outcome = outcome
            self.trackID = trackID
        }
    }

    private struct ActiveZone {
        let ident: String
        let title: String
        let artist: String?
        let album: String?
        let length: Double?
        let startedAt: Double
        var zoneName: String
        var maxSeek: Double
        let joinedSeek: Double
        var accumPlayed: Double
        var lastSeen: Double
        var playing: Bool
        var wasPlayingBeforeChange: Bool
        var heard: Bool
    }

    public static let heardShare: Double = 0.5
    public static let heardMaxSeconds: Double = 240.0
    public static let completedShare: Double = 0.9
    public static let idleFlushSeconds: Double = 600.0

    private var zones: [String: ActiveZone] = [:]
    private var database: DatabaseManager?
    private var onRecorded: (@Sendable (PlayEvent) -> Void)?

    public init(database: DatabaseManager? = nil, onRecorded: (@Sendable (PlayEvent) -> Void)? = nil) {
        self.database = database
        self.onRecorded = onRecorded
    }

    public func attach(database: DatabaseManager?, onRecorded: (@Sendable (PlayEvent) -> Void)? = nil) {
        self.database = database
        if let onRecorded { self.onRecorded = onRecorded }
    }

    /// Exact port of `roon_plays.classify`.
    public static func classify(
        playedSeconds: Double,
        lengthSeconds: Double?,
        wasPlaying: Bool
    ) -> PlayOutcome {
        if let len = lengthSeconds, len > 0, playedSeconds >= completedShare * len {
            return .completed
        }
        let threshold = min(heardMaxSeconds, (lengthSeconds ?? heardMaxSeconds) * heardShare)
        if playedSeconds >= threshold {
            return .heard
        }
        return wasPlaying ? .skipped : .stopped
    }

    /// Guards against counting a 1-second scrub to 95% as a completed listen.
    static func effectivePlayedSeconds(maxSeek: Double, accumPlayed: Double, joinedSeek: Double) -> Double {
        if accumPlayed <= 0, joinedSeek <= 0 {
            return max(0, maxSeek)
        }
        if accumPlayed > 0, maxSeek > accumPlayed + joinedSeek + 15.0 {
            return max(0, accumPlayed + joinedSeek)
        }
        return max(0, maxSeek)
    }

    /// Feeds one Roon zone update. Returns the finalized `PlayEvent` when a previous track finished.
    @discardableResult
    public func observe(
        zoneID: String,
        zoneName: String,
        title: String?,
        artist: String?,
        album: String?,
        lengthSeconds: Double?,
        seekPosition: Double?,
        state: String,
        now: Double = Date().timeIntervalSince1970
    ) async -> PlayEvent? {
        let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let ident = "\(cleanTitle)|\(artist ?? "")|\(album ?? "")|\(lengthSeconds ?? -1)"
        let playing = (state == "playing")
        let loading = (state == "loading")

        var finished: ActiveZone?
        var cur = zones[zoneID]
        if let existing = cur, existing.ident != ident {
            if existing.heard { finished = existing }
            cur = nil
        }

        if cleanTitle.isEmpty {
            if let existing = cur, existing.heard, finished == nil {
                finished = existing
            }
            zones.removeValue(forKey: zoneID)
        } else {
            let seek = seekPosition ?? 0
            if var active = cur {
                let dt = max(0, now - active.lastSeen)
                if active.playing, dt <= Self.idleFlushSeconds {
                    active.accumPlayed += dt
                }
                active.lastSeen = now
                active.zoneName = zoneName
                if playing {
                    active.wasPlayingBeforeChange = true
                } else if !loading {
                    active.wasPlayingBeforeChange = false
                }
                if let seekPosition, seekPosition <= now - active.startedAt + 5 {
                    active.maxSeek = max(active.maxSeek, seekPosition)
                }
                active.playing = playing
                active.heard = active.heard || playing
                zones[zoneID] = active
            } else {
                let joined = max(0, seek)
                zones[zoneID] = ActiveZone(
                    ident: ident,
                    title: cleanTitle,
                    artist: artist,
                    album: album,
                    length: lengthSeconds,
                    startedAt: now - joined,
                    zoneName: zoneName,
                    maxSeek: 0,
                    joinedSeek: joined,
                    accumPlayed: 0,
                    lastSeen: now,
                    playing: playing,
                    wasPlayingBeforeChange: playing,
                    heard: playing
                )
            }
        }

        guard let done = finished else { return nil }
        return await record(done)
    }

    /// Flushes paused/stopped zones idle for `>= idleFlushSeconds` (or all when `idleOnly == false`).
    @discardableResult
    public func flush(now: Double = Date().timeIntervalSince1970, idleOnly: Bool = true) async -> [PlayEvent] {
        var toFlush: [ActiveZone] = []
        for (zid, active) in zones {
            if idleOnly, active.playing || (now - active.lastSeen) < Self.idleFlushSeconds {
                continue
            }
            zones.removeValue(forKey: zid)
            if active.heard { toFlush.append(active) }
        }
        var recorded: [PlayEvent] = []
        for done in toFlush {
            if let evt = await record(done) {
                recorded.append(evt)
            }
        }
        return recorded
    }

    public var watchedZoneCount: Int { zones.count }

    private func record(_ done: ActiveZone) async -> PlayEvent? {
        let played = Self.effectivePlayedSeconds(
            maxSeek: done.maxSeek, accumPlayed: done.accumPlayed, joinedSeek: done.joinedSeek
        )
        let outcome = Self.classify(
            playedSeconds: played,
            lengthSeconds: done.length,
            wasPlaying: done.playing || done.wasPlayingBeforeChange
        )
        var trackID: String?
        if let db = database {
            let mk = TrackIdentity.matchKey(artist: done.artist, album: done.album, title: done.title)
            trackID = await db.resolveTrackID(matchKey: mk, artist: done.artist, title: done.title)
        }
        let evt = PlayEvent(
            startedAt: Int(done.startedAt),
            zone: done.zoneName,
            artist: done.artist,
            title: done.title,
            album: done.album,
            lengthSeconds: done.length,
            playedSeconds: (played * 10.0).rounded() / 10.0,
            outcome: outcome,
            trackID: trackID
        )
        try? await database?.insertRoonPlayEvent(evt)
        onRecorded?(evt)
        return evt
    }
}
