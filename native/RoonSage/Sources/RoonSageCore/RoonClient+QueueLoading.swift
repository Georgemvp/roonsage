import Foundation

/// Filling a zone's queue. Roon takes about a second per track, so a load of a whole album keeps running long after the
/// first song plays. Every load therefore has a number: starting something else in the same zone makes the older load
/// stop, instead of pouring its remaining tracks into the new queue.
@MainActor
extension RoonClient {

    struct QueueLoad: Equatable, Sendable {
        let zoneID: String
        let number: Int
    }

    enum QueueStart {
        /// The first playable track plays; `rest` still has to be queued.
        case started(rest: [TrackRecord], failed: Int)
        /// Something newer was started in this zone meanwhile.
        case superseded
        /// Not one track could be started.
        case none
    }

    typealias PlayTrack = @Sendable (_ track: TrackRecord, _ action: String) async throws -> Void

    /// Claims the zone for a new queue; every older load in it stops.
    func beginQueueLoad(zoneID: String) -> QueueLoad {
        let number = (queueLoadNumbers[zoneID] ?? 0) + 1
        queueLoadNumbers[zoneID] = number
        return QueueLoad(zoneID: zoneID, number: number)
    }

    func isCurrent(_ load: QueueLoad) -> Bool { (queueLoadNumbers[load.zoneID] ?? 0) == load.number }

    // MARK: - The loading itself (the Roon call is passed in, so tests need no Roon)

    /// Starts the first track Roon accepts; tracks before it that Roon cannot find are counted as failed.
    func startFirst(_ tracks: [TrackRecord], load: QueueLoad, play: PlayTrack) async -> QueueStart {
        var failed = 0
        for (index, track) in tracks.enumerated() {
            guard isCurrent(load) else { return .superseded }
            do {
                try await play(track, "play_now")
                return .started(rest: Array(tracks.dropFirst(index + 1)), failed: failed)
            } catch {
                failed += 1
                Log.warning("play FAILED: '\(track.title)' key=\(track.id.prefix(40)): \(error)", category: .roon)
            }
        }
        return isCurrent(load) ? .none : .superseded
    }

    /// Adds tracks one by one. Returns how many failed, or nil when a newer load took over.
    func addInOrder(_ tracks: [TrackRecord], action: String, load: QueueLoad, play: PlayTrack) async -> Int? {
        var failed = 0
        for track in tracks {
            guard isCurrent(load) else {
                Log.info("queue load stopped: something newer plays in zone \(load.zoneID)", category: .roon)
                return nil
            }
            do { try await play(track, action) } catch {
                failed += 1
                Log.warning("queue FAILED: '\(track.title)' key=\(track.id.prefix(40)): \(error)", category: .roon)
            }
        }
        return failed
    }

    // MARK: - Against Roon

    private static func player(_ browse: BrowseService, zoneID: String) -> PlayTrack {
        { track, action in
            try await browse.playByBrowse(itemKey: track.id, title: track.title, artist: track.artist,
                                          zoneID: zoneID, action: action)
        }
    }

    func startFirst(_ tracks: [TrackRecord], load: QueueLoad, browse: BrowseService) async -> QueueStart {
        await startFirst(await resolveImportKeys(tracks), load: load, play: Self.player(browse, zoneID: load.zoneID))
    }

    /// Queues what is left in the background and reports the tracks Roon refused.
    @discardableResult
    func queueRest(_ rest: [TrackRecord], failed: Int, of total: Int, load: QueueLoad,
                   browse: BrowseService) -> Task<Void, Never> {
        Task {
            guard let more = await addInOrder(rest, action: "queue", load: load,
                                              play: Self.player(browse, zoneID: load.zoneID)) else { return }
            reportQueueFailures(failed + more, of: total)
        }
    }

    /// Plays `tracks`: returns once the first one plays (or none could). The task is the rest of the queue.
    @discardableResult
    func startTracks(_ tracks: [TrackRecord], zoneID: String) async -> Task<Void, Never>? {
        guard let browse = browseService else {
            lastActionError = ActionError(message: CoreStrings.s(
                "core.error.playNoConnection", "Afspelen mislukt — geen verbinding met Roon."))
            return nil
        }
        guard !tracks.isEmpty else { return nil }
        Log.info("startTracks: \(tracks.count) tracks → zone \(zoneID)", category: .roon)
        let load = beginQueueLoad(zoneID: zoneID)
        switch await startFirst(tracks, load: load, browse: browse) {
        case .superseded:
            return nil
        case .none:
            lastActionError = ActionError(message: CoreStrings.f(
                "core.error.playAllFailed", "Afspelen mislukt — geen van de %d tracks kon starten.", tracks.count))
            return nil
        case .started(let rest, let failed):
            return queueRest(rest, failed: failed, of: tracks.count, load: load, browse: browse)
        }
    }

    /// Adds to the queue that plays now; stops when that queue is replaced.
    func appendTracks(_ tracks: [TrackRecord], next: Bool, zoneID: String) async {
        guard let browse = browseService else {
            lastActionError = ActionError(message: CoreStrings.s(
                "core.error.queueNoConnection", "Wachtrij mislukt — geen verbinding met Roon."))
            return
        }
        let load = QueueLoad(zoneID: zoneID, number: queueLoadNumbers[zoneID] ?? 0)
        guard let failed = await addInOrder(await resolveImportKeys(tracks), action: next ? "add_next" : "queue",
                                            load: load, play: Self.player(browse, zoneID: zoneID)) else { return }
        reportQueueFailures(failed, of: tracks.count)
    }

    private func reportQueueFailures(_ failed: Int, of total: Int) {
        guard failed > 0 else { return }
        lastActionError = ActionError(
            message: failed == total
                ? CoreStrings.f("core.error.queueAllFailed",
                                "Wachtrij mislukt — geen van de %d tracks kon worden toegevoegd.", total)
                : CoreStrings.f("core.error.queueSomeFailed",
                                "%d van de %d tracks konden niet in de wachtrij.", failed, total))
    }
}
