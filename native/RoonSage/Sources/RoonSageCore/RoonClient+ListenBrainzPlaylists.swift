import Foundation

#if os(macOS)
/// Daily import of the user's ListenBrainz playlists into the server's playlist
/// library. Runs only on the always-on server build; the synced playlists then
/// reach every client (incl. the iOS remote's Playlists tab) over GET /playlists.
extension RoonClient {

    /// Source-scoped prefix for the `external_id` of imported playlists, so the
    /// reconcile only ever touches ListenBrainz imports.
    nonisolated static let lbPlaylistSource = "listenbrainz:"

    /// Name prefix for the Qobuz copies, so they're recognisable and reconciled
    /// in place (find-or-create by exact name) instead of duplicating each day.
    static let lbQobuzNamePrefix = "ListenBrainz · "

    func startListenBrainzPlaylistSync(initialDelay: UInt64 = 15_000_000_000) {
        guard lbPlaylistSyncTask == nil else { return }
        lbPlaylistSyncTask = Task { [weak self] in
            if initialDelay > 0 { try? await Task.sleep(nanoseconds: initialDelay) }
            while !Task.isCancelled {
                await self?.runListenBrainzPlaylistSync()
                // Daily cadence; cancelled cleanly when the user turns the toggle off.
                try? await Task.sleep(nanoseconds: UInt64(24 * 3600) * 1_000_000_000)
            }
        }
    }

    func stopListenBrainzPlaylistSync() {
        lbPlaylistSyncTask?.cancel()
        lbPlaylistSyncTask = nil
    }

    /// Pull every ListenBrainz playlist (the user's own + "created for you") and
    /// reconcile them into the playlist library. Idempotent: re-running replaces
    /// the imported set rather than duplicating it. `forceReplace` bypasses the
    /// Qobuz shrink guard for a deliberate one-time correction — never pass true
    /// from the routine daily path.
    func runListenBrainzPlaylistSync(forceReplace: Bool = false) async {
        guard lbPlaylistSyncEnabled else { return }
        guard let db = database else { return }
        guard let token = KeychainStore.load(key: "listenbrainz_token"), !token.isEmpty else {
            lbPlaylistSyncStatus = "Geen ListenBrainz-token ingesteld."
            return
        }

        lbPlaylistSyncStatus = "Bezig met synchroniseren…"
        let lb = ListenBrainzClient.shared

        guard let username = await lb.resolveUsername(token: token) else {
            lbPlaylistSyncStatus = "ListenBrainz-token ongeldig."
            return
        }

        let refs = await lb.userPlaylists(username: username, token: token)
        var imported: [DatabaseManager.ExternalPlaylist] = []
        for ref in refs {
            let tracks = await lb.playlistTracks(mbid: ref.mbid, token: token)
            guard !tracks.isEmpty else { continue }
            let records = tracks.map {
                TrackRecord(id: "", title: $0.title, artist: $0.artist, album: $0.album)
            }
            imported.append(.init(
                externalID: Self.lbPlaylistSource + ref.mbid,
                name: ref.title,
                tracks: records
            ))
        }

        // A failed/rate-limited LB request (or per-playlist track fetch) also
        // yields empty results, indistinguishable from "no playlists". If nothing
        // came back, treat it as a transient outage and keep the last good copies
        // instead of pruning every imported playlist to nothing.
        guard !imported.isEmpty else {
            lbPlaylistSyncStatus = "ListenBrainz gaf niets terug — vorige playlists behouden."
            return
        }

        // Collapse the rolling weekly families to one playlist each (newest week),
        // so the app + Qobuz don't accumulate one copy per week.
        let collapsed = Self.collapseRecurringPlaylists(imported)

        do {
            try await db.syncExternalPlaylists(sourcePrefix: Self.lbPlaylistSource, playlists: collapsed)
            lbPlaylistSyncStatus = "\(collapsed.count) playlist(s) gesynchroniseerd."
        } catch {
            lbPlaylistSyncStatus = "Synchronisatie mislukt."
            Log.warning("ListenBrainz playlist sync failed: \(error)", category: .network)
            return
        }

        if !Self.disableQobuzServerSync, lbQobuzSyncEnabled {
            let n = await mirrorExternalPlaylistsToQobuz(collapsed, namePrefix: Self.lbQobuzNamePrefix, forceReplace: forceReplace)
            lbPlaylistSyncStatus += n < 0 ? " (Qobuz niet ingesteld.)" : " \(n) naar Qobuz."
        }
    }

    /// The recurring ListenBrainz playlist families whose "created for you" feed
    /// returns a NEW dated edition every week (own title + mbid). Mirrored verbatim
    /// they pile up one app/Qobuz playlist per week.
    nonisolated static let lbRecurringFamilies = ["Weekly Jams", "Weekly Exploration"]

    /// Collapse each recurring weekly family to a SINGLE rolling playlist — the
    /// newest week's tracks under a stable name + synthetic `external_id`, so it
    /// updates in place (Discover-Weekly style) instead of accumulating. One-off
    /// playlists (yearly "Top Discoveries …", "Top Missed Recordings …") pass
    /// through untouched. Newest edition wins by the ISO date in "…, week of
    /// YYYY-MM-DD" (lexicographic, undated sorts first).
    nonisolated static func collapseRecurringPlaylists(
        _ playlists: [DatabaseManager.ExternalPlaylist]
    ) -> [DatabaseManager.ExternalPlaylist] {
        func family(of title: String) -> String? {
            lbRecurringFamilies.first { title.hasPrefix($0 + " for ") || title == $0 }
        }
        func weekDate(_ title: String) -> String {
            guard let r = title.range(of: #"week of (\d{4}-\d{2}-\d{2})"#, options: .regularExpression)
            else { return "" }
            return String(title[r].dropFirst("week of ".count))
        }
        var newest: [String: DatabaseManager.ExternalPlaylist] = [:]
        var newestDate: [String: String] = [:]
        var passthrough: [DatabaseManager.ExternalPlaylist] = []
        for pl in playlists {
            guard let fam = family(of: pl.name) else { passthrough.append(pl); continue }
            let d = weekDate(pl.name)
            if newest[fam] == nil || d >= (newestDate[fam] ?? "") {
                newestDate[fam] = d
                let synthID = lbPlaylistSource + "recurring:" + fam.lowercased().replacingOccurrences(of: " ", with: "-")
                newest[fam] = DatabaseManager.ExternalPlaylist(externalID: synthID, name: fam, tracks: pl.tracks)
            }
        }
        // Stable order: one-offs first (as given), then the families in fixed order.
        return passthrough + lbRecurringFamilies.compactMap { newest[$0] }
    }

    /// Mirror imported external playlists to Qobuz, one playlist each, under
    /// `namePrefix` (e.g. "ListenBrainz · "). `syncPlaylist` finds-or-creates by
    /// exact name and replaces contents, so daily runs update in place rather than
    /// duplicating; orphans (playlists gone upstream) are removed. Returns the
    /// number synced, or -1 when Qobuz isn't configured. Shared by the Last.fm
    /// playlist sync. `forceReplace` bypasses the shrink guard — see
    /// `QobuzClient.syncPlaylist`; only ever pass true for a deliberate one-time
    /// correction, never from the routine daily path.
    func mirrorExternalPlaylistsToQobuz(
        _ playlists: [DatabaseManager.ExternalPlaylist], namePrefix: String, forceReplace: Bool = false
    ) async -> Int {
        // Never reconcile to nothing on an empty import (a transient hiccup
        // shouldn't wipe the Qobuz copies).
        guard !playlists.isEmpty else { return 0 }
        guard let email = KeychainStore.load(key: "qobuz_email"), !email.isEmpty,
              let password = KeychainStore.load(key: "qobuz_password"), !password.isEmpty else {
            return -1
        }

        var synced = 0
        var kept = Set<String>()
        for pl in playlists {
            let name = namePrefix + pl.name
            kept.insert(name)
            let tracks = pl.tracks.map { (title: $0.title, artist: $0.artist, album: $0.album) }
            let result = await QobuzClient.shared.syncPlaylist(
                name: name,
                description: "Gesynchroniseerd door RoonSage",
                tracks: tracks,
                email: email, password: password,
                forceReplace: forceReplace
            )
            if result != nil { synced += 1 }
        }

        // Reconcile: drop Qobuz copies of playlists that no longer exist upstream.
        _ = await QobuzClient.shared.deleteRadioOrphans(
            keep: kept, namePrefix: namePrefix, email: email, password: password
        )
        return synced
    }
}
#endif
