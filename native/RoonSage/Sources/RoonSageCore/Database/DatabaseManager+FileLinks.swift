import Foundation
import GRDB

/// Plex names a track after the album artist, the analyser after the artist in the file ("Frankie Valli" against
/// "The Shadows" on a compilation). The keys then differ and a song that was analysed looks as if it was not: 5,243 of
/// 76,325 Plex tracks on 2026-12-28. The path of the file is the same on both sides, so that decides.
extension DatabaseManager {

    /// Gives Plex tracks without an analysis the key of the analysed file they are. `keysForPaths` answers with the
    /// analyser's match key per path (NFC). Returns the number of tracks that found their analysis.
    @discardableResult
    public func linkTracksByFile(_ keysForPaths: @Sendable ([String]) -> [String: String]) async throws -> Int {
        let open = try await pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT t.id, t.file_path FROM tracks t
                WHERE t.source = ? AND t.file_path IS NOT NULL
                  AND NOT EXISTS (SELECT 1 FROM track_audio_features f WHERE f.match_key = t.match_key)
                """, arguments: [Self.plexSource]).map { (id: $0["id"] as String, path: $0["file_path"] as String) }
        }
        guard !open.isEmpty else { return 0 }
        let keys = keysForPaths(open.map(\.path))
        guard !keys.isEmpty else { return 0 }
        return try await pool.write { db in
            let link = try db.makeStatement(sql: """
                INSERT INTO track_file_links (track_id, file_path, match_key) VALUES (?, ?, ?)
                ON CONFLICT(track_id) DO UPDATE SET file_path = excluded.file_path, match_key = excluded.match_key
                """)
            for t in open {
                guard let key = keys[t.path], !key.isEmpty else { continue }
                try link.execute(arguments: [t.id, t.path, key])
            }
            try db.execute(sql: "DELETE FROM track_file_links WHERE track_id NOT IN (SELECT id FROM tracks)")
            return try Self.applyFileLinks(db)
        }
    }

    /// Puts the remembered keys on tracks that have no analysis under their own key. A link counts only for the file it
    /// was made for. Returns the number of tracks changed.
    @discardableResult
    static func applyFileLinks(_ db: Database) throws -> Int {
        try db.execute(sql: """
            UPDATE tracks SET match_key = (SELECT l.match_key FROM track_file_links l WHERE l.track_id = tracks.id)
            WHERE id IN (
                SELECT t.id FROM track_file_links l
                JOIN tracks t ON t.id = l.track_id AND t.file_path = l.file_path
                WHERE EXISTS (SELECT 1 FROM track_audio_features f WHERE f.match_key = l.match_key)
                  AND NOT EXISTS (SELECT 1 FROM track_audio_features f WHERE f.match_key = t.match_key)
            )
            """)
        return db.changesCount
    }
}
