import AudioAnalysis
import Foundation

/// The pure facts of a track that the mix needs again and again: its song key, the credited artists and the
/// outtake, remix and holiday flags. They depend on nothing but the text of the track, yet computing them for a
/// whole library cost 5-6 s of regex work per mix (measured on 76k tracks). One shared copy is kept; an entry is
/// only used when the title and artist it was made for are still the ones asked about, so a changed track can never
/// get a stale answer and no explicit invalidation is needed. The answers are the same as calling the functions
/// directly (tested), so results never change, only the time they take.
final class TrackFacts: @unchecked Sendable {
    static let shared = TrackFacts()

    struct Facts {
        let title: String
        let artist: String
        let songKey: String
        let credited: [String]
        let outtake: Bool
        let remix: Bool
    }

    private struct Holiday { let title: String; let album: String?; let genres: Int; let flag: Bool }

    private let lock = NSLock()
    private var facts: [String: Facts] = [:]
    private var holidays: [String: Holiday] = [:]
    /// A library this big is not a home library; the copy is dropped instead of growing without limit.
    private let limit = 400_000

    func facts(for t: UnifiedTrackMeta) -> Facts {
        lock.lock()
        if let hit = facts[t.id], hit.title == t.title, hit.artist == t.artist {
            lock.unlock()
            return hit
        }
        lock.unlock()
        // Computed outside the lock: two threads may both compute, they get the same answer.
        let made = Facts(
            title: t.title, artist: t.artist,
            songKey: VarietyEngine.computeSongKey(artist: t.artist, title: t.title),
            credited: TrackIdentity.creditedArtists(t.artist),
            outtake: TrackIdentity.looksLikeOuttake(title: t.title),
            remix: TrackIdentity.looksLikeRemix(title: t.title))
        lock.lock()
        if facts.count >= limit { facts.removeAll(keepingCapacity: false) }
        facts[t.id] = made
        lock.unlock()
        return made
    }

    func songKey(_ t: UnifiedTrackMeta) -> String { facts(for: t).songKey }
    func credited(_ t: UnifiedTrackMeta) -> [String] { facts(for: t).credited }

    func looksLikeHoliday(_ t: UnifiedTrackMeta, genres: Set<String>?) -> Bool {
        let g = genres?.hashValue ?? 0
        lock.lock()
        if let hit = holidays[t.id], hit.title == t.title, hit.album == t.album, hit.genres == g {
            lock.unlock()
            return hit.flag
        }
        lock.unlock()
        let flag = HolidayFilter.looksLikeHoliday(title: t.title, album: t.album, genres: Array(genres ?? []))
        lock.lock()
        if holidays.count >= limit { holidays.removeAll(keepingCapacity: false) }
        holidays[t.id] = Holiday(title: t.title, album: t.album, genres: g, flag: flag)
        lock.unlock()
        return flag
    }

    /// Forget everything (tests, and a library that was replaced).
    func reset() {
        lock.lock()
        facts.removeAll(); holidays.removeAll()
        lock.unlock()
    }
}
