import Foundation

/// What went wrong with a Roon button, in words for the listener.
public enum RoonControlError: LocalizedError {
    case notConnected
    case unknownZone
    case noVolume
    case unknownAction(String)
    case unknownPlaylist(String)
    case notInLibrary(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .notConnected: ServerText.say("Geen verbinding met Roon.", "Not connected to Roon.")
        case .unknownZone: ServerText.say("Deze Roon-zone is er niet (meer).", "This Roon zone is not there (any more).")
        case .noVolume: ServerText.say("Het volume van deze zone is niet te regelen.", "The volume of this zone can't be set.")
        case .unknownAction(let what): ServerText.say("Onbekende opdracht: \(what).", "Unknown command: \(what).")
        case .unknownPlaylist(let name):
            ServerText.say("Roon kent de playlist '\(name)' nog niet. Een nieuwe playlist staat er na ongeveer een halve minuut.",
                           "Roon does not know the playlist '\(name)' yet. A new playlist shows up after about half a minute.")
        case .notInLibrary(let what): ServerText.say("'\(what)' staat niet in je bibliotheek.", "'\(what)' is not in your library.")
        case .failed(let why): ServerText.say("Roon voerde de opdracht niet uit: \(why)", "Roon did not carry out the command: \(why)")
        }
    }
}

/// Roon commands for the `/api/roon/*` routes. Unlike the app's own buttons these throw, so the web page, the
/// iPhone and MacStatus hear it when nothing happened.
@MainActor
extension RoonClient {

    private func zone(_ id: String) throws -> Zone {
        guard connectionState.isConnected else { throw RoonControlError.notConnected }
        guard let zone = zones.first(where: { $0.id == id }) else { throw RoonControlError.unknownZone }
        return zone
    }

    private func send(_ op: (TransportService) async throws -> Void) async throws {
        guard let service = transportService else { throw RoonControlError.notConnected }
        do { try await op(service) } catch { throw RoonControlError.failed(error.localizedDescription) }
    }

    public func controlZone(_ zoneID: String, action: String) async throws {
        _ = try zone(zoneID)
        guard let control = TransportService.Control(rawValue: action.lowercased().replacingOccurrences(of: "_", with: "")) else {
            throw RoonControlError.unknownAction(action)
        }
        try await send { try await $0.control(control, zoneID: zoneID) }
    }

    /// Seek the zone to an absolute or relative position in seconds.
    public func seekZone(_ zoneID: String, how: String = "absolute", seconds: Double) async throws {
        _ = try zone(zoneID)
        guard how == "absolute" || how == "relative" else {
            throw RoonControlError.unknownAction(how)
        }
        let target = how == "absolute" ? max(0, seconds) : seconds
        try await send { try await $0.seek(zoneID: zoneID, how: how, seconds: target) }
    }

    /// `how`: absolute, relative, mute or unmute. Applies to every output of the zone that has a volume.
    public func changeZoneVolume(_ zoneID: String, how: String, value: Int) async throws {
        let outputs = try zone(zoneID).outputs.filter { $0.volume != nil }
        guard !outputs.isEmpty else { throw RoonControlError.noVolume }
        for output in outputs {
            switch how {
            case "mute", "unmute":
                try await send { try await $0.mute(outputID: output.id, muted: how == "mute") }
            case "absolute", "relative":
                var target = value
                if how == "absolute", let v = output.volume, v.max > v.min { target = min(max(value, v.min), v.max) }
                try await send { try await $0.changeVolume(outputID: output.id, how: how, value: target) }
            default:
                throw RoonControlError.unknownAction(how)
            }
        }
    }

    private static func roonNames(_ title: String) -> Set<String> { [title, RoonM3U8Exporter.safeFilename(title)] }

    public func playRoonPlaylist(_ title: String, zoneID: String, shuffle: Bool) async throws {
        _ = try zone(zoneID)
        guard let browse = browseService else { throw RoonControlError.notConnected }
        _ = beginQueueLoad(zoneID: zoneID)
        // Roon may still be reading a file that was written a moment ago.
        for attempt in 0..<3 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(1500)) }
            do {
                if try await browse.playPlaylist(names: Self.roonNames(title), zoneID: zoneID, shuffle: shuffle) { return }
            } catch { throw RoonControlError.failed(error.localizedDescription) }
        }
        throw RoonControlError.unknownPlaylist(title)
    }

    /// Titles Roon has in a playlist, nil when it doesn't know the playlist.
    public func roonPlaylistTitles(_ title: String) async throws -> [String]? {
        guard connectionState.isConnected, let browse = browseService else { throw RoonControlError.notConnected }
        return try await browse.playlistTitles(names: Self.roonNames(title))
    }

    /// Starts the first track and queues the rest in the background; that takes a second or so per track.
    public func playInZone(_ tracks: [TrackRecord], zoneID: String) async throws {
        _ = try zone(zoneID)
        guard let browse = browseService else { throw RoonControlError.notConnected }
        guard let first = tracks.first else { return }
        let load = beginQueueLoad(zoneID: zoneID)
        let start = await startFirst(tracks, load: load, browse: browse)
        switch start {
        case .none: throw RoonControlError.failed(ServerText.say("'\(first.title)' is niet gevonden in Roon.", "'\(first.title)' was not found in Roon."))
        case .superseded: return
        case .started(let rest, let failed): queueRest(rest, failed: failed, of: tracks.count, load: load, browse: browse)
        }
    }
}
