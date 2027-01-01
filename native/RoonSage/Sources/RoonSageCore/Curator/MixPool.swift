import AudioAnalysis
import Foundation

/// The filters that decide which tracks a mix can draw from. The mix and the "N tracks match" counter of the
/// filter page both use these, so the number on the page is the number the mix works with.
enum MixPool {

    /// What is left of the library before the listener's own choices narrow it: playable rows, no live tracks,
    /// outtakes, remixes or out-of-season holiday songs (unless the request asks for them or keeps the track).
    static func eligible(
        rows: [UnifiedTrackMeta], request: SmartMixGenerator.GenerateRequest, keepSet: Set<String>, seedID: String?,
        genres: [String: Set<String>], now: Date
    ) -> [UnifiedTrackMeta] {
        let prompt = (request.prompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var library = MixSelection.playable(rows)
        if request.excludeLive ?? true {
            library = library.filter { !$0.isLive || keepSet.contains($0.id) || $0.id == seedID }
        }
        if !MixSelection.asksForOuttakes(request.prompt ?? "") {
            library = library.filter { keepSet.contains($0.id) || $0.id == seedID || !TrackIdentity.looksLikeOuttake(title: $0.title) }
        }
        if !MixSelection.asksForRemixes(prompt) {
            library = library.filter { keepSet.contains($0.id) || $0.id == seedID || !TrackIdentity.looksLikeRemix(title: $0.title) }
        }
        if holidaysAreOut(prompt: prompt, now: now) {
            library = library.filter { t in
                keepSet.contains(t.id) || t.id == seedID
                    || !HolidayFilter.looksLikeHoliday(title: t.title, album: t.album, genres: Array(genres[t.id] ?? []))
            }
        }
        return library
    }

    static func holidaysAreOut(prompt: String, now: Date) -> Bool {
        HolidayFilter.isEnabled && !HolidayFilter.isInSeason(date: now) && !HolidayFilter.promptAsksForHoliday(prompt)
    }

    /// Whether `narrowed` needs the genre tags of the tracks.
    static func needsGenres(request: SmartMixGenerator.GenerateRequest, now: Date) -> Bool {
        !(request.genres ?? []).isEmpty
            || holidaysAreOut(prompt: (request.prompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines), now: now)
    }

    /// Drops what the listener left out (and a song that is left out under another id), except what is kept.
    static func withoutAvoided(_ library: [UnifiedTrackMeta], avoid: Set<String>, keepSet: Set<String>, seedID: String?) -> [UnifiedTrackMeta] {
        let keepSongs = Set(library.lazy.filter { keepSet.contains($0.id) || $0.id == seedID }.map {
            VarietyEngine.songKey(artist: $0.artist, title: $0.title)
        })
        let avoidSongs = Set(library.lazy.filter { avoid.contains($0.id) }.map {
            VarietyEngine.songKey(artist: $0.artist, title: $0.title)
        }).subtracting(keepSongs)
        return library.filter {
            keepSet.contains($0.id) || $0.id == seedID
                || (!avoid.contains($0.id) && !avoidSongs.contains(VarietyEngine.songKey(artist: $0.artist, title: $0.title)))
        }
    }

    /// The choices of the request: decades, named artists, genres, left-out artists, instrumental.
    /// Genres only narrow the pool when enough tracks carry them (tags are patchy); `genresApplied` says whether they did.
    static func narrowed(
        _ start: [UnifiedTrackMeta], request: SmartMixGenerator.GenerateRequest, wantCount: Int, genres: [String: Set<String>]
    ) -> (pool: [UnifiedTrackMeta], genresApplied: Bool) {
        var pool = start
        let prompt = (request.prompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var genresApplied = false
        if let decs = request.decades, !decs.isEmpty {
            let allowed = Set(decs)
            pool = pool.filter { t in
                guard let y = t.year else { return request.includeUntagged ?? false }
                return allowed.contains((y / 10) * 10)
            }
        }
        let namedArtists = Set((request.artists ?? []).map { TrackIdentity.normalisedPrimaryArtist($0) })
        if !namedArtists.isEmpty {
            pool = pool.filter { namedArtists.contains(TrackIdentity.normalisedPrimaryArtist($0.artist)) }
        }
        let wantedGenres = Set((request.genres ?? []).map { $0.lowercased() })
        if !wantedGenres.isEmpty {
            let tagged = pool.filter { hasGenre($0, wantedGenres, genres) }
            if tagged.count >= (request.genreHint == true ? 500 : wantCount) {
                pool = tagged
                genresApplied = true
            }
        }
        if let excl = request.excludeArtists, !excl.isEmpty {
            let exSet = Set(excl.map { TrackIdentity.normalisedPrimaryArtist($0) })
            pool = pool.filter { !exSet.contains(TrackIdentity.normalisedPrimaryArtist($0.artist)) }
        }
        if VarietyEngine.wantsNoVocals(prompt) {
            let inst = pool.filter { VarietyEngine.isInstrumental($0) }
            if inst.count >= wantCount { pool = inst }
        }
        return (pool, genresApplied)
    }

    static func hasGenre(_ t: UnifiedTrackMeta, _ wanted: Set<String>, _ genres: [String: Set<String>]) -> Bool {
        genres[t.id]?.contains { wanted.contains($0.lowercased()) } ?? false
    }

    /// What `/api/filter/preview` answers: how many tracks a mix with this request would work with.
    struct Preview: Sendable, Equatable {
        var count: Int
        var total: Int
        /// Nil when no genre was asked for; false when too few tracks carry it and the mix ignores it.
        var genresApplied: Bool?
    }

    static func preview(request: SmartMixGenerator.GenerateRequest, database: DatabaseManager, now: Date = Date()) async -> Preview {
        let prompt = (request.prompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // Only the words of a name and the year are needed; the full rows (with their sound data) only for "instrumental".
        let rows = VarietyEngine.wantsNoVocals(prompt) ? await database.unifiedTrackRows() : await database.previewTrackRows()
        let genres = needsGenres(request: request, now: now) ? await database.trackGenresMap() : [:]
        let banned = Set(await database.bannedTrackIDs(for: request.scheduleID).map(TrackKey.internalID))
        let keepSet = Set((request.keepKeys ?? []).map(TrackKey.internalID))
        let seedID = request.seedTrackID.map(TrackKey.internalID)
        let avoid = Set((request.leaveOutKeys ?? []).map(TrackKey.internalID)).union(banned).subtracting(keepSet)
        let library = eligible(rows: rows, request: request, keepSet: keepSet, seedID: seedID, genres: genres, now: now)
        let pool = withoutAvoided(library, avoid: avoid, keepSet: keepSet, seedID: seedID)
        let wantCount = max(5, min(100, request.trackCount ?? 25))
        let result = narrowed(pool, request: request, wantCount: wantCount, genres: genres)
        let wanted = !(request.genres ?? []).isEmpty
        return Preview(count: result.pool.count, total: MixSelection.playable(rows).count,
                       genresApplied: wanted ? result.genresApplied : nil)
    }
}
