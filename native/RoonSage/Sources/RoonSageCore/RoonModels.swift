import Foundation

// MARK: - Zone

public struct Zone: Identifiable, Equatable, Sendable, Codable {
    public let id: String
    public var displayName: String
    public var state: PlaybackState
    public var outputs: [Output]
    public var nowPlaying: NowPlaying?
    public var seekPosition: Double?    // seconds
    /// Tracks still queued after the current one, when Roon reports it. Optional:
    /// an older snapshot (or a frame without it) reads as nil, and the Guest-DJ
    /// autoplay simply doesn't fire rather than guessing the queue is empty.
    public var queueItemsRemaining: Int?
    // Playback settings from Roon's `zone.settings`. Optional so a snapshot from
    // an older server (which never encoded them) still decodes cleanly — a nil
    // simply reads as "unknown" and the toggle shows its neutral state.
    public var shuffle: Bool?
    public var loopMode: String?        // Roon: "disabled" | "loop" | "loop_one"

    public init(from dict: [String: Any]) {
        id = dict["zone_id"] as? String ?? ""
        displayName = dict["display_name"] as? String ?? "Unknown Zone"
        let stateStr = dict["state"] as? String ?? ""
        state = PlaybackState(rawValue: stateStr) ?? .stopped
        outputs = (dict["outputs"] as? [[String: Any]] ?? []).map(Output.init)
        if let np = dict["now_playing"] as? [String: Any] {
            nowPlaying = NowPlaying(from: np)
        }
        if let seek = dict["now_playing"] as? [String: Any],
           let pos = seek["seek_position"] as? Double {
            seekPosition = pos
        }
        queueItemsRemaining = dict["queue_items_remaining"] as? Int
        if let settings = dict["settings"] as? [String: Any] {
            shuffle = settings["shuffle"] as? Bool
            loopMode = settings["loop"] as? String
        }
    }
}

public enum PlaybackState: String, Sendable, Codable {
    case playing, paused, loading, stopped
    public var icon: String {
        switch self {
        case .playing: "play.fill"
        case .paused: "pause.fill"
        case .loading: "ellipsis"
        case .stopped: "stop.fill"
        }
    }
}

// MARK: - Output

public struct Output: Identifiable, Equatable, Sendable, Codable {
    public let id: String
    public let zoneID: String
    public var displayName: String
    public var volume: VolumeInfo?

    public init(from dict: [String: Any]) {
        id = dict["output_id"] as? String ?? ""
        zoneID = dict["zone_id"] as? String ?? ""
        displayName = dict["display_name"] as? String ?? "Unknown Output"
        if let vol = dict["volume"] as? [String: Any] {
            volume = VolumeInfo(from: vol)
        }
    }
}

// MARK: - VolumeInfo

public struct VolumeInfo: Equatable, Sendable, Codable {
    public var value: Int
    public var min: Int
    public var max: Int
    public var step: Int
    public var isMuted: Bool
    /// "number", "db" or "incremental" (only up and down, no position). Optional: older servers don't send it.
    public var type: String?

    public init(from dict: [String: Any]) {
        type = dict["type"] as? String
        value = dict["value"] as? Int ?? 0
        min = dict["min"] as? Int ?? 0
        max = dict["max"] as? Int ?? 100
        step = dict["step"] as? Int ?? 1
        isMuted = dict["is_muted"] as? Bool ?? false
    }
}

// MARK: - NowPlaying

public struct NowPlaying: Equatable, Sendable, Codable {
    public var title: String
    public var artist: String?
    public var album: String?
    public var imageKey: String?
    public var length: Int?

    public init(from dict: [String: Any]) {
        let oneline = dict["one_line"] as? [String: Any]
        let twoline = dict["two_line"] as? [String: Any]
        let threeline = dict["three_line"] as? [String: Any]
        title = threeline?["line1"] as? String
            ?? twoline?["line1"] as? String
            ?? oneline?["line1"] as? String
            ?? ""
        artist = threeline?["line2"] as? String ?? twoline?["line2"] as? String
        album = threeline?["line3"] as? String
        imageKey = dict["image_key"] as? String
        length = dict["length"] as? Int
    }
}
