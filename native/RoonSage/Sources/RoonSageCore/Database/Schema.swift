import AudioAnalysis
import GRDB

enum Schema {
    static func migrate(_ db: DatabaseWriter) throws {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1_initial") { db in
            try db.create(table: "tracks", ifNotExists: true) { t in
                t.primaryKey("id", .text)
                t.column("title", .text).notNull()
                t.column("artist", .text)
                t.column("album", .text)
                t.column("album_key", .text)
                t.column("year", .integer)
                t.column("is_live", .boolean).notNull().defaults(to: false)
            }

            try db.create(table: "track_genres", ifNotExists: true) { t in
                t.column("track_id", .text).notNull().references("tracks", onDelete: .cascade)
                t.column("genre", .text).notNull()
                t.primaryKey(["track_id", "genre"])
            }

            try db.create(table: "sync_state", ifNotExists: true) { t in
                t.primaryKey("key", .text)
                t.column("value", .text)
            }

            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_tracks_artist    ON tracks(artist)")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_tracks_album_key ON tracks(album_key)")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_tracks_title     ON tracks(title)")
        }

        migrator.registerMigration("v2_listening_history") { db in
            try db.create(table: "listening_history", ifNotExists: true) { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("title", .text).notNull()
                t.column("artist", .text)
                t.column("album", .text)
                t.column("zone_id", .text)
                t.column("zone_name", .text)
                t.column("played_at", .text).notNull()
            }
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_listen_played_at ON listening_history(played_at DESC)")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_listen_artist     ON listening_history(artist)")
        }

        migrator.registerMigration("v3_playlists") { db in
            try db.create(table: "playlists", ifNotExists: true) { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull()
                t.column("created_at", .text).notNull()
            }
            // Track metadata is denormalised so saved playlists survive a resync,
            // where Roon item_keys (tracks.id) change. track_id is a best-effort
            // hint; playback re-resolves by title+artist against the current cache.
            try db.create(table: "playlist_tracks", ifNotExists: true) { t in
                t.column("playlist_id", .integer).notNull()
                    .references("playlists", onDelete: .cascade)
                t.column("position", .integer).notNull()
                t.column("track_id", .text)
                t.column("title", .text).notNull()
                t.column("artist", .text)
                t.column("album", .text)
                t.column("album_key", .text)
                t.column("year", .integer)
                t.column("is_live", .boolean).notNull().defaults(to: false)
            }
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_playlist_tracks_pl ON playlist_tracks(playlist_id, position)")
        }

        migrator.registerMigration("v4_audio_features") { db in
            // Content match key on tracks → join to externally-analyzed features
            // (survives resyncs; populated during sync).
            try db.alter(table: "tracks") { t in
                t.add(column: "match_key", .text)
            }
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_tracks_match_key ON tracks(match_key)")

            // Audio features synced from the native analyzer, keyed by match_key.
            try db.create(table: "track_audio_features", ifNotExists: true) { t in
                t.primaryKey("match_key", .text)
                t.column("bpm", .double)
                t.column("camelot", .text)
                t.column("key_root", .text)
                t.column("key_mode", .text)
                t.column("energy", .double)
                t.column("duration", .double)
                t.column("tags", .text)      // JSON array
                t.column("synced_at", .text)
            }
        }

        migrator.registerMigration("v5_track_image_key") { db in
            try db.alter(table: "tracks") { t in
                t.add(column: "image_key", .text)   // Roon album-art key, set during sync
            }
        }

        // TrackIdentity.matchKey changed from artist|album|title to artist|title
        // (with Roon track-number prefix + feat. stripping).  Any match_key values
        // stored in the old format won't join against the analyzer's new-format
        // keys — clear them so the next library sync repopulates them correctly.
        migrator.registerMigration("v6_reset_matchkey_format") { db in
            try db.execute(sql: "UPDATE tracks SET match_key = NULL")
        }

        // TrackIdentity gains remaster/edition stripping + LibrarySyncService uses
        // track-level artist for compilations.  Reset so the next sync regenerates
        // match_keys with improved hit rate.
        migrator.registerMigration("v7_reset_matchkey_remaster_and_compilation") { db in
            try db.execute(sql: "UPDATE tracks SET match_key = NULL")
        }

        // LibrarySyncService now strips Roon's disc-track number prefix from stored
        // titles ("1-4 Don't Look Back…" → "Don't Look Back…"). NULL match_keys so
        // the next auto-resync re-stores all titles in the clean format.
        migrator.registerMigration("v8_strip_title_prefix") { db in
            try db.execute(sql: "UPDATE tracks SET match_key = NULL")
        }

        // TrackIdentity.matchKey now reduces the artist to its first credited
        // artist (primaryArtist: cuts feat./ft./featuring + the first , ; / &)
        // so Roon's "A" matches file tags' "A feat. B" / "A & B". NULL match_keys
        // so the next auto-resync regenerates them under the new scheme. The
        // analyzer re-keys its export automatically (FeatureStore.exportJSON
        // recomputes via TrackIdentity), so app + analyzer must ship together.
        migrator.registerMigration("v9_primary_artist_matchkey") { db in
            try db.execute(sql: "UPDATE tracks SET match_key = NULL")
        }

        // Resumable sync: per-album checkpoints instead of a destructive
        // clearTracks() upfront. `album_fp` is a stable album fingerprint
        // (title|subtitle — Roon item_keys are session-scoped and can't key
        // anything persistent); `sync_album_checkpoints` records which albums
        // a sync generation has completed so an interrupted sync resumes
        // instead of restarting.
        migrator.registerMigration("v10_resumable_sync") { db in
            try db.alter(table: "tracks") { t in
                t.add(column: "album_fp", .text)
            }
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_tracks_album_fp ON tracks(album_fp)")
            try db.create(table: "sync_album_checkpoints", ifNotExists: true) { t in
                t.primaryKey("fingerprint", .text)
                t.column("generation", .integer).notNull()
            }
        }

        // The sync stored Roon's navigation rows ("Play Album" — one per album,
        // 9.5k phantom tracks on a 9.5k-album library) because it only checked
        // for an item_key. The sync now filters them (no subtitle = navigation);
        // this cleans libraries that synced before the fix. No match_key reset:
        // an auto-resync here would block the iPhone's import-from-Mac flow.
        migrator.registerMigration("v11_drop_navigation_rows") { db in
            try db.execute(sql: "DELETE FROM tracks WHERE title = 'Play Album' OR title = 'Queue Album' OR title = 'Shuffle Album'")
        }

        // Free-text search used leading-wildcard LIKE ('%q%'), which defeats
        // every index → a full table scan per keystroke on large libraries.
        // External-content FTS5 over title/artist/album turns that into an
        // index lookup. Triggers keep it in sync; all tracks writes are plain
        // INSERT / upsert / DELETE (no INSERT OR REPLACE), so the trigger
        // trio covers every mutation path.
        migrator.registerMigration("v12_fts_search") { db in
            try db.execute(sql: """
                CREATE VIRTUAL TABLE IF NOT EXISTS tracks_fts USING fts5(
                    title, artist, album,
                    content='tracks', content_rowid='rowid',
                    tokenize="unicode61 remove_diacritics 2"
                )
            """)
            try db.execute(sql: """
                CREATE TRIGGER IF NOT EXISTS tracks_fts_ai AFTER INSERT ON tracks BEGIN
                    INSERT INTO tracks_fts(rowid, title, artist, album)
                    VALUES (new.rowid, new.title, new.artist, new.album);
                END
            """)
            try db.execute(sql: """
                CREATE TRIGGER IF NOT EXISTS tracks_fts_ad AFTER DELETE ON tracks BEGIN
                    INSERT INTO tracks_fts(tracks_fts, rowid, title, artist, album)
                    VALUES ('delete', old.rowid, old.title, old.artist, old.album);
                END
            """)
            try db.execute(sql: """
                CREATE TRIGGER IF NOT EXISTS tracks_fts_au AFTER UPDATE ON tracks BEGIN
                    INSERT INTO tracks_fts(tracks_fts, rowid, title, artist, album)
                    VALUES ('delete', old.rowid, old.title, old.artist, old.album);
                    INSERT INTO tracks_fts(rowid, title, artist, album)
                    VALUES (new.rowid, new.title, new.artist, new.album);
                END
            """)
            try db.execute(sql: """
                INSERT INTO tracks_fts(rowid, title, artist, album)
                SELECT rowid, title, artist, album FROM tracks
            """)
        }

        migrator.registerMigration("v13_recommendation_history") { db in
            try db.create(table: "recommendation_history", ifNotExists: true) { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("prompt", .text).notNull()
                t.column("created_at", .text).notNull()
            }
            // Albums are denormalised so history survives library resyncs.
            try db.create(table: "recommendation_albums", ifNotExists: true) { t in
                t.column("history_id", .integer).notNull()
                    .references("recommendation_history", onDelete: .cascade)
                t.column("position", .integer).notNull()
                t.column("album_key", .text).notNull()
                t.column("album", .text).notNull()
                t.column("artist", .text)
                t.column("year", .integer)
                t.column("image_key", .text)
                t.primaryKey(["history_id", "position"])
            }
        }

        migrator.registerMigration("v14_listen_source") { db in
            // Onderscheid lokaal gelogde Roon-listens van geïmporteerde Last.fm-
            // scrobbles, zodat we de import idempotent kunnen herbouwen.
            try db.execute(sql: "ALTER TABLE listening_history ADD COLUMN source TEXT NOT NULL DEFAULT 'roon'")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_listen_source ON listening_history(source)")
        }

        migrator.registerMigration("v15_clap_embeddings") { db in
            // CLAP sonic embedding pulled from the analyzer (Track E5). embedding
            // is a packed Float32 BLOB; map_x/map_y hold the PCA-2D projection.
            try db.execute(sql: "ALTER TABLE track_audio_features ADD COLUMN embedding BLOB")
            try db.execute(sql: "ALTER TABLE track_audio_features ADD COLUMN moods TEXT")
            try db.execute(sql: "ALTER TABLE track_audio_features ADD COLUMN map_x REAL")
            try db.execute(sql: "ALTER TABLE track_audio_features ADD COLUMN map_y REAL")
        }

        // Explicit like/dislike feedback on tracks, so radios, the Sonic
        // Fingerprint and album recommendations learn the user's taste beyond
        // implicit play counts. Keyed by content `match_key` (TrackIdentity) so a
        // thumb survives library resyncs and joins the analyzed library — one row
        // per track, latest verdict wins (re-tap toggles/clears it). Lives on the
        // server-of-record; thin clients pull it over /feedback.
        migrator.registerMigration("v16_track_feedback") { db in
            try db.create(table: "track_feedback", ifNotExists: true) { t in
                t.primaryKey("match_key", .text)
                t.column("title", .text)
                t.column("artist", .text)
                t.column("kind", .text).notNull()   // "like" | "dislike"
                t.column("updated_at", .text).notNull()
            }
        }

        // One-time cleanup of double-counted scrobbles: Roon scrobbles its own
        // plays to Last.fm, so older incremental syncs imported a "lastfm" row
        // alongside the "roon" row we already logged locally (a few minutes
        // apart). Drop the Last.fm copy when a same-track non-lastfm listen sits
        // within a 10-minute window. (Future syncs avoid this via
        // appendDedupedScrobbles.)
        migrator.registerMigration("v17_dedupe_lastfm_vs_roon") { db in
            try db.execute(sql: """
                DELETE FROM listening_history
                WHERE source = 'lastfm'
                  AND EXISTS (
                    SELECT 1 FROM listening_history r
                    WHERE r.source <> 'lastfm'
                      AND LOWER(r.artist) = LOWER(listening_history.artist)
                      AND LOWER(r.title)  = LOWER(listening_history.title)
                      AND ABS(CAST(strftime('%s', r.played_at) AS INTEGER)
                            - CAST(strftime('%s', listening_history.played_at) AS INTEGER)) <= 600
                  )
            """)
        }

        // The taste-analysis genre/decade queries join listening_history to tracks
        // on LOWER(title)+LOWER(artist) — history has no stable track key, only
        // strings. Without a matching expression index that join is a full cross
        // scan (tens of thousands of genres × tens of thousands of listens) that
        // grows with history and eventually blows past the client's request
        // timeout (→ "Analyse nog niet beschikbaar"). An expression index on the
        // exact LOWER(title),LOWER(artist) pair turns it into an index search
        // (~250× faster on a 42k-listen / 76k-track library: >25s → ~0.1s).
        migrator.registerMigration("v18_listen_join_index") { db in
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_tracks_lower_title_artist ON tracks(LOWER(title), LOWER(artist))")
        }

        // BPM detection confidence from the analyzer's TempoAnalyzer (already stored
        // analyzer-side; just wasn't propagated). Lets the flow sequencer trust an
        // uncertain tempo less. Backfills on the next feature sync — no re-analysis.
        migrator.registerMigration("v19_bpm_confidence") { db in
            try db.execute(sql: "ALTER TABLE track_audio_features ADD COLUMN bpm_confidence REAL")
        }

        // CLAP zero-shot attribute axes (valence/danceability/acousticness/
        // instrumentalness) as a JSON map, kept separate from `moods` so it never
        // pollutes the Music Map / mood buckets. Populates on the next feature sync
        // once the analyzer has computed them (analysis or the embedding backfill).
        migrator.registerMigration("v20_attributes") { db in
            try db.execute(sql: "ALTER TABLE track_audio_features ADD COLUMN attributes TEXT")
        }

        // External-source playlists (e.g. ListenBrainz). `external_id` carries a
        // stable, source-scoped key ("listenbrainz:<playlist_mbid>") so the daily
        // import can upsert in place instead of piling up a fresh copy each run.
        // NULL for user-curated playlists — SQLite treats NULLs as distinct, so a
        // UNIQUE index still allows any number of them.
        migrator.registerMigration("v21_playlist_external_id") { db in
            try db.alter(table: "playlists") { t in
                t.add(column: "external_id", .text)
            }
            try db.execute(sql: "CREATE UNIQUE INDEX IF NOT EXISTS idx_playlists_external_id ON playlists(external_id)")
        }

        // MusicBrainz genre enrichment, synced from the analyzer alongside audio
        // features. Two tables, both keyed so they survive a Roon resync (which
        // clears `tracks`/`track_genres`):
        //   • track_mb_genres — genres per content `match_key` (like
        //     track_audio_features), so MB genres aren't wiped when the Roon
        //     genre pass rewrites track_genres.
        //   • genre_taxonomy — the parent←subgenre hierarchy, so a filter on a
        //     parent genre ("Rock") can expand to its subgenres ("Blues Rock").
        migrator.registerMigration("v22_musicbrainz_genres") { db in
            try db.create(table: "track_mb_genres", ifNotExists: true) { t in
                t.column("match_key", .text).notNull()
                t.column("genre", .text).notNull()
                t.primaryKey(["match_key", "genre"])
            }
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_mb_genres_genre ON track_mb_genres(genre)")

            try db.create(table: "genre_taxonomy", ifNotExists: true) { t in
                t.primaryKey("genre", .text)
                t.column("parent", .text)   // NULL/empty = root genre
                t.column("mbid", .text)
            }
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_genre_taxonomy_parent ON genre_taxonomy(parent)")
        }

        // Discovery engine (outward-facing recommendations — see Discovery/). A
        // pipeline run stores a *batch* of scored artist/album recommendations that
        // must resolve to Qobuz to be actionable. All additive (no match_key reset),
        // so this does NOT force a Roon resync. Lives on the server-of-record; thin
        // clients pull the feed over /discovery/recommendations and POST accept/reject.
        migrator.registerMigration("v23_discovery_batches") { db in
            try db.create(table: "recommendation_batches", ifNotExists: true) { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("created_at", .text).notNull()
                t.column("status", .text).notNull().defaults(to: "complete")  // running|complete|failed
                t.column("trigger", .text).notNull().defaults(to: "scheduled") // scheduled|manual
                t.column("item_count", .integer).notNull().defaults(to: 0)
                t.column("taste_sig", .text)   // taste-vector signature at run time (skip-if-unchanged)
            }

            try db.create(table: "recommendation_items", ifNotExists: true) { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("batch_id", .integer).notNull()
                    .references("recommendation_batches", onDelete: .cascade)
                t.column("kind", .text).notNull()          // artist|album
                t.column("artist", .text).notNull()
                t.column("artist_mbid", .text)
                t.column("album", .text)                    // NULL for kind=artist
                t.column("release_group_mbid", .text)        // album dedup key
                t.column("year", .integer)
                t.column("qobuz_album_id", .text)            // Qobuz resolution (album-kind); NULL if unmatched
                t.column("image_url", .text)
                t.column("score", .double).notNull().defaults(to: 0)
                t.column("score_json", .text).notNull().defaults(to: "{}")
                t.column("sources_json", .text).notNull().defaults(to: "[]")
                t.column("genres_json", .text).notNull().defaults(to: "[]")
                t.column("explanation", .text)           // AI card, cached
                t.column("explanation_sig", .text)
                t.column("status", .text).notNull().defaults(to: "pending")  // pending|accepted|rejected
                t.column("rejected_at", .text)
                t.column("dedup_key", .text).notNull()
                t.column("created_at", .text).notNull()
            }
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_recitems_batch  ON recommendation_items(batch_id)")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_recitems_status ON recommendation_items(status)")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_recitems_dedup  ON recommendation_items(dedup_key)")
        }

        // Artists the user follows for Release-Radar (a producer that surfaces their
        // NEW releases). Populated when an album/artist recommendation is accepted,
        // or manually. `last_seen_rg` records the newest release-group already
        // surfaced so the radar only emits genuinely new ones.
        migrator.registerMigration("v24_artist_watchlist") { db in
            try db.create(table: "artist_watchlist", ifNotExists: true) { t in
                t.primaryKey("artist", .text)          // lowercased canonical name
                t.column("artist_mbid", .text)
                t.column("display_name", .text).notNull()
                t.column("added_at", .text).notNull()
                t.column("source", .text).notNull().defaults(to: "accept")  // accept|manual
                t.column("last_seen_rg", .text)
            }
        }

        // Persistent reject memory + cooldown, decoupled from the ephemeral items
        // table (which is pruned as old batches age out). A rejection must outlive
        // the batch it came from so the Filter keeps honouring the cooldown / block.
        migrator.registerMigration("v25_discovery_rejections") { db in
            try db.create(table: "discovery_rejections", ifNotExists: true) { t in
                t.primaryKey("dedup_key", .text)       // same form as recommendation_items.dedup_key
                t.column("kind", .text).notNull()    // artist|album
                t.column("artist", .text).notNull()
                t.column("album", .text)
                t.column("rejected_at", .text).notNull()
                t.column("permanent", .integer).notNull().defaults(to: 0)  // 1 = never show this again
            }
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_rejections_kind ON discovery_rejections(kind)")
        }

        // Deezer global popularity (`rank`), synced from the analyzer's /features
        // export. Steers the smart-radio adventurousness dial toward hits (low
        // dial) or deep cuts (high dial). NULL until the analyzer looks a track up.
        migrator.registerMigration("v26_track_popularity") { db in
            try db.execute(sql: "ALTER TABLE track_audio_features ADD COLUMN popularity INTEGER")
        }

        // "Ontdek Wekelijks" — the library-first weekly discovery playlist. One row
        // per ISO week (idempotent): a stable seed set, an AI title/description, and
        // the fully DENORMALIZED tracklist (title/artist/album per track, plus a
        // `not_in_library` flag for Qobuz/ListenBrainz enrichment picks). Denormalized
        // so the playlist survives a Roon resync (which wipes `tracks`) and stays
        // replayable by re-resolving title+artist — same contract as saved playlists.
        // Lives on the server-of-record; thin clients pull it over /discover-weekly.
        migrator.registerMigration("v27_discover_weekly") { db in
            try db.create(table: "discover_weekly", ifNotExists: true) { t in
                t.primaryKey("week_key", .text)              // ISO week, e.g. "2026-W27"
                t.column("generated_at", .text).notNull()    // ISO8601 build timestamp
                t.column("title", .text).notNull()
                t.column("description", .text).notNull()
                t.column("image_key", .text)
                t.column("seed_match_keys", .text).notNull().defaults(to: "[]")  // JSON [String]
                t.column("tracks", .text).notNull().defaults(to: "[]")     // JSON [DiscoverWeeklyTrack]
            }
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_discover_weekly_generated ON discover_weekly(generated_at DESC)")
        }

        // F3: perceptual loudness (K-weighted LUFS, BS.1770), synced from the
        // analyzer's /features export. A separate factor in the DJ-set sequencer
        // (alongside BPM/Camelot/energy) to smooth level jumps between tracks. NULL
        // until the analyzer computes it; the DJ builder falls back when absent.
        migrator.registerMigration("v28_track_loudness") { db in
            try db.execute(sql: "ALTER TABLE track_audio_features ADD COLUMN loudness REAL")
        }

        // Lyrics, fetched from LRCLIB on the server-of-record and served to thin
        // clients over /lyrics. Keyed by match_key (like features) so it survives a
        // Roon resync. `synced` holds JSON-encoded [LyricLine] (karaoke); `found`
        // caches a negative lookup so the backfill doesn't retry a track forever.
        migrator.registerMigration("v29_track_lyrics") { db in
            try db.create(table: "track_lyrics", ifNotExists: true) { t in
                t.primaryKey("match_key", .text)
                t.column("plain", .text)                     // plain lyrics, nullable
                t.column("synced", .text)                     // JSON [LyricLine], nullable
                t.column("instrumental", .integer).notNull().defaults(to: 0)
                t.column("found", .integer).notNull().defaults(to: 0)  // 1 = a lookup matched
                t.column("source", .text)                     // e.g. "lrclib"
                t.column("fetched_at", .text).notNull()
            }
        }

        // When each track first appeared in this library cache — powers the
        // "Recent toegevoegd" sort (LMS-style browse modes). Every sync path
        // (per-album resync, full import, direct upsert) deletes + reinserts
        // `tracks` rows, so the date lives in a side table keyed by content
        // match_key (the track_mb_genres pattern) and is maintained by an
        // INSERT trigger — it survives wipes with zero changes to sync code.
        // Existing tracks get their first_seen at the first post-migration
        // (re)sync — a one-time "everything added today" artifact; genuinely
        // new albums bubble to the top from then on.
        migrator.registerMigration("v30_track_first_seen") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS track_first_seen (
                    match_key  TEXT PRIMARY KEY,
                    first_seen TEXT NOT NULL
                )
                """)
            try db.execute(sql: """
                CREATE TRIGGER IF NOT EXISTS trg_tracks_first_seen
                AFTER INSERT ON tracks
                WHEN NEW.match_key IS NOT NULL
                BEGIN
                    INSERT OR IGNORE INTO track_first_seen (match_key, first_seen)
                    VALUES (NEW.match_key, strftime('%Y-%m-%dT%H:%M:%SZ', 'now'));
                END
                """)
        }

        // Cached artist biographies (Last.fm artist.getinfo) for the artist
        // page — keyed by lowercased artist name, refreshed after 30 days.
        migrator.registerMigration("v31_artist_bio") { db in
            try db.create(table: "artist_bio", ifNotExists: true) { t in
                t.primaryKey("artist_key", .text)
                t.column("bio", .text)            // nil = negative cache (no bio found)
                t.column("fetched_at", .text).notNull()
            }
        }

        // Starred albums/artists (LMS-style favorites), server-of-record like
        // track_feedback. `key` is content-derived (artist: lowercased name;
        // album: "album|artist" lowercased) so it survives resyncs.
        migrator.registerMigration("v32_favorites") { db in
            try db.create(table: "favorites", ifNotExists: true) { t in
                t.column("kind", .text).notNull()   // "artist" | "album"
                t.column("key", .text).notNull()
                t.column("title", .text)             // display: album/artist name
                t.column("artist", .text)             // album favorites: the artist
                t.column("created_at", .text).notNull()
                t.primaryKey(["kind", "key"])
            }
        }

        // "Bewaar voor later" (muffon-style bookmarks) — a lightweight
        // listen-later list, distinct from favorites (love it) and feedback
        // (like/dislike). Spans tracks/albums/artists; content-derived `key`
        // survives resyncs (track: "title|artist"; album: "album|artist";
        // artist: name — all lowercased). Server-of-record like favorites.
        migrator.registerMigration("v33_bookmarks") { db in
            try db.create(table: "bookmarks", ifNotExists: true) { t in
                t.column("kind", .text).notNull()   // "track" | "album" | "artist"
                t.column("key", .text).notNull()
                t.column("title", .text)             // display: track/album/artist name
                t.column("artist", .text)             // track/album: the artist
                t.column("album", .text)             // track: the album (re-resolve hint)
                t.column("created_at", .text).notNull()
                t.primaryKey(["kind", "key"])
            }
        }

        // Global "listeners of X also play Y" signal (Deezer related artists) —
        // the collaborative-filtering leg the content-based radios lacked. Keyed
        // by lowercased seed-artist name; a sentinel row (related = '') marks a
        // negative lookup so the fetcher doesn't retry a Deezer-unknown artist
        // every build. Refreshed after ~30 days. Server-of-record fetches;
        // clients don't need it (radios build on the server).
        migrator.registerMigration("v34_related_artists") { db in
            try db.create(table: "related_artists", ifNotExists: true) { t in
                t.column("artist_key", .text).notNull()   // lowercased seed artist
                t.column("related", .text).notNull()   // lowercased related name ('' = negative cache)
                t.column("rank", .integer).notNull().defaults(to: 0)
                t.column("fetched_at", .text).notNull()
                t.primaryKey(["artist_key", "related"])
            }
        }

        // Implicit negative feedback: how often a track was SKIPPED early (played
        // < ~25s then replaced). A single skip is noise; a track skipped several
        // times is a real "not for me" the radios should heed — folded into the
        // radio dislike down-sampling at a threshold, WITHOUT surfacing as an
        // explicit thumbs-down in the feedback UI. Keyed by content match_key so
        // it survives a Roon resync (the track_feedback pattern).
        migrator.registerMigration("v35_track_skips") { db in
            try db.create(table: "track_skips", ifNotExists: true) { t in
                t.primaryKey("match_key", .text)
                t.column("skip_count", .integer).notNull().defaults(to: 0)
                t.column("last_skipped", .text).notNull()
            }
        }

        // User-composed sonic radios (RadioConfig) — a named bundle of seed facets
        // (artists/tracks/genres/moods/activities/decades) the user assembles, edits
        // and toggles. Server-of-record like playlists/favorites so every client
        // shows the same set; the analyzer materialises the enabled ones to Qobuz.
        // Facet lists are JSON-text columns (GRDB stores arrays as JSON).
        migrator.registerMigration("v36_radio_configs") { db in
            try db.create(table: "radio_configs", ifNotExists: true) { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("enabled", .boolean).notNull().defaults(to: true)
                t.column("sync_to_qobuz", .boolean).notNull().defaults(to: true)
                t.column("artists", .text).notNull().defaults(to: "[]")
                t.column("track_keys", .text).notNull().defaults(to: "[]")
                t.column("genres", .text).notNull().defaults(to: "[]")
                t.column("moods", .text).notNull().defaults(to: "[]")
                t.column("activities", .text).notNull().defaults(to: "[]")
                t.column("decades", .text).notNull().defaults(to: "[]")
                t.column("adventurousness", .double).notNull().defaults(to: 0.35)
                t.column("target_count", .integer).notNull().defaults(to: 25)
                t.column("qobuz_playlist_id", .text)
                t.column("updated_at", .text).notNull()
            }
        }

        // Hard cross-source identity from the offline MusicMoveArr dataset import
        // (analyzer `import-dataset`), synced via /features. `isrc` joins the
        // library to Qobuz/Deezer/Tidal catalogs without string matching;
        // `recording_mbid` is the canonical MusicBrainz recording. NULL until the
        // analyzer's sidecar import matches a track.
        migrator.registerMigration("v37_track_identity") { db in
            try db.execute(sql: "ALTER TABLE track_audio_features ADD COLUMN isrc TEXT")
            try db.execute(sql: "ALTER TABLE track_audio_features ADD COLUMN recording_mbid TEXT")
        }

        // Deezer dump's TrackBPM — a SECONDARY tempo reference (not the source of
        // truth). Used only to octave-correct a low-confidence native BPM in the
        // DJ candidate path (TempoReconciler); never introduces tracks. NULL until
        // the dataset import matches a track.
        migrator.registerMigration("v38_track_deezer_bpm") { db in
            try db.execute(sql: "ALTER TABLE track_audio_features ADD COLUMN deezer_bpm REAL")
        }

        // Dataset quick-win metadata (same offline import, same sidecar): `album_upc`
        // hard-identifies the ALBUM the way isrc does the track; `label` + `release_date`
        // are more precise than Roon's subtitle-parsed year; `explicit` is a flag Roon
        // never exposes. NULL until the analyzer's sidecar import matches a track.
        migrator.registerMigration("v39_track_dataset_metadata") { db in
            try db.execute(sql: "ALTER TABLE track_audio_features ADD COLUMN album_upc TEXT")
            try db.execute(sql: "ALTER TABLE track_audio_features ADD COLUMN label TEXT")
            try db.execute(sql: "ALTER TABLE track_audio_features ADD COLUMN release_date TEXT")
            try db.execute(sql: "ALTER TABLE track_audio_features ADD COLUMN explicit INTEGER")
        }

        // Deezer genre backfill (DeezerGenreEnricher), synced from the analyzer
        // alongside MusicBrainz genres. Same shape as track_mb_genres (own table,
        // keyed by content match_key, so a Roon resync that clears track_genres
        // never wipes it) — a second signal that feeds libraryGenreSet(), since
        // MB's per-release genre coverage is sparse and a genre-less library side
        // silently zeroes out discovery's genreOverlap score for candidates that
        // would otherwise match.
        migrator.registerMigration("v40_deezer_genres") { db in
            try db.create(table: "track_deezer_genres", ifNotExists: true) { t in
                t.column("match_key", .text).notNull()
                t.column("genre", .text).notNull()
                t.primaryKey(["match_key", "genre"])
            }
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_deezer_genres_genre ON track_deezer_genres(genre)")
        }

        // Gap C (AudioMuse-audit): full-text-zoeken door songteksten. External-
        // content FTS5 over track_lyrics.plain, zelfde patroon als v12 tracks_fts.
        // track_lyrics wordt uitsluitend gemuteerd via INSERT … ON CONFLICT DO
        // UPDATE en DELETE (geen INSERT OR REPLACE), dus de trigger-trio dekt
        // elk schrijfpad.
        migrator.registerMigration("v41_lyrics_fts") { db in
            try db.execute(sql: """
                CREATE VIRTUAL TABLE IF NOT EXISTS lyrics_fts USING fts5(
                    plain,
                    content='track_lyrics', content_rowid='rowid',
                    tokenize="unicode61 remove_diacritics 2"
                )
            """)
            try db.execute(sql: """
                CREATE TRIGGER IF NOT EXISTS lyrics_fts_ai AFTER INSERT ON track_lyrics BEGIN
                    INSERT INTO lyrics_fts(rowid, plain) VALUES (new.rowid, new.plain);
                END
            """)
            try db.execute(sql: """
                CREATE TRIGGER IF NOT EXISTS lyrics_fts_ad AFTER DELETE ON track_lyrics BEGIN
                    INSERT INTO lyrics_fts(lyrics_fts, rowid, plain)
                    VALUES ('delete', old.rowid, old.plain);
                END
            """)
            try db.execute(sql: """
                CREATE TRIGGER IF NOT EXISTS lyrics_fts_au AFTER UPDATE ON track_lyrics BEGIN
                    INSERT INTO lyrics_fts(lyrics_fts, rowid, plain)
                    VALUES ('delete', old.rowid, old.plain);
                    INSERT INTO lyrics_fts(rowid, plain) VALUES (new.rowid, new.plain);
                END
            """)
            try db.execute(sql: """
                INSERT INTO lyrics_fts(rowid, plain)
                SELECT rowid, plain FROM track_lyrics
            """)
        }

        // Tag-HERKOMST. De analyzer verving de Ollama-gok-tagger door CLAP
        // zero-shot (`clap-zs-v1`) en stempelt dat in `tags_model`, maar die
        // kolom bleef analyzer-only — clients konden gemeten tags dus niet van
        // gegokte onderscheiden en scoorden op allebei. NULL = legacy Ollama.
        migrator.registerMigration("v42_tags_provenance") { db in
            try db.execute(sql: "ALTER TABLE track_audio_features ADD COLUMN tags_model TEXT")
        }

        // Editorial context (artist bios + album reviews) on the detail pages,
        // generalising the artist_bio cache: keyed by (entity_type, entity_key,
        // kind), refreshed after 30 days, `body` NULL = negative cache. `entity_key`
        // is content-derived (artist: lowercased name; album: "album|artist") so it
        // survives resyncs — there is no numeric album/artist id in this DB.
        migrator.registerMigration("v43_editorial_cache") { db in
            try db.create(table: "editorial_cache", ifNotExists: true) { t in
                t.column("entity_type", .text).notNull()   // 'artist' | 'album'
                t.column("entity_key", .text).notNull()
                t.column("kind", .text).notNull()   // 'bio' | 'review'
                t.column("body", .text)             // nil = negative cache
                t.column("source", .text)             // 'wikipedia' | 'last.fm'
                t.column("fetched_at", .text).notNull()
                t.primaryKey(["entity_type", "entity_key", "kind"])
            }
        }

        // Record label as a browse dimension. `album_label` keys albums by
        // `album_key` (there is no numeric album id in this DB). `label_merge`
        // records each merge with the exact album_keys it moved (restored_keys)
        // and the ones newly added to the target (added_keys) so undo restores the
        // precise prior state. Labels are seeded from the dataset-imported
        // track_audio_features.label; external enrichment lands here later.
        migrator.registerMigration("v44_labels") { db in
            try db.create(table: "label", ifNotExists: true) { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("canonical_name", .text).notNull()
                t.column("logo_url", .text)
                t.column("mbid", .text)
            }
            try db.execute(sql: "CREATE UNIQUE INDEX IF NOT EXISTS idx_label_name ON label(LOWER(canonical_name))")
            try db.create(table: "album_label", ifNotExists: true) { t in
                t.column("album_key", .text).notNull()
                t.column("label_id", .integer).notNull()
                t.column("source", .text)            // 'dataset' | 'filetag' | 'musicbrainz' | 'discogs'
                t.primaryKey(["album_key", "label_id"])
            }
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_album_label_label ON album_label(label_id)")
            try db.create(table: "label_merge", ifNotExists: true) { t in
                t.column("from_label_id", .integer).notNull()
                t.column("into_label_id", .integer).notNull()
                t.column("merged_at", .text).notNull()
                t.column("restored_keys", .text)     // JSON [album_key] that were under `from`
                t.column("added_keys", .text)         // JSON [album_key] newly added to `into`
            }
        }

        // Records whether a discovery batch was a full-strength run or a thin
        // fallback (`RunOutcome.degraded` — no taste-seeded items survived, or most
        // producers came back empty). The skip-if-unchanged guard reads it and
        // shortens its window sixfold, so a producer outage isn't frozen into the
        // feed for the full 6h after the cause has cleared. Defaults to 0, so every
        // pre-existing batch keeps counting as healthy.
        migrator.registerMigration("v45_batch_degraded") { db in
            try db.alter(table: "recommendation_batches") { t in
                t.add(column: "degraded", .boolean).notNull().defaults(to: false)
            }
        }

        // The periodic server jobs were a dozen independent
        // `Task { while true { sleep; work } }` loops with no shared state: a
        // restart re-ran every startup grace from scratch and nothing could
        // answer "when did this last succeed". `TaskScheduler` keeps that
        // bookkeeping here, so a restart resumes the cadence instead of
        // restarting it, and /system/tasks (plus the health checks) can read it.
        migrator.registerMigration("v46_scheduled_tasks") { db in
            try db.create(table: "scheduled_tasks", ifNotExists: true) { t in
                t.primaryKey("name", .text)
                t.column("last_execution", .text)     // ISO8601; nil = never ran
                t.column("last_duration", .double)   // seconds
                t.column("last_status", .text)     // TaskScheduler.Status raw value
                t.column("last_error", .text)
                t.column("run_count", .integer).notNull().defaults(to: 0)
                t.column("failure_count", .integer).notNull().defaults(to: 0)
            }
        }

        // The artist grid was the only hot browse query without an index: a full
        // table SCAN plus a temp B-tree for the GROUP BY. Measured on the real
        // 87.820-track library (10 warm iterations in one sqlite3 process):
        // 27,0 ms → 2,5 ms per query, for 2,55 MB of index. Mirrors the existing
        // idx_tracks_lower_title_artist, which already does this for titles.
        migrator.registerMigration("v47_artist_index") { db in
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_tracks_lower_artist ON tracks(LOWER(artist))")
        }

        // What the user pinned to this device. The FILE is the source of truth
        // for playback; this table is the bookkeeping that lets a Downloads
        // screen show titles and sizes without opening every audio file.
        migrator.registerMigration("v48_offline_tracks") { db in
            try db.create(table: "offline_tracks", ifNotExists: true) { t in
                t.primaryKey("match_key", .text)
                t.column("variant", .text).notNull()
                t.column("title", .text).notNull()
                t.column("artist", .text)
                t.column("album", .text)
                t.column("image_key", .text)
                t.column("bytes", .integer).notNull().defaults(to: 0)
                t.column("added_at", .text).notNull()
            }
        }

        // Where a library row came from. The Roon walk is no longer the only
        // source: the analyser knows 66.378 on-disk files, of which ~19.5k never
        // reconcile onto a Roon row (measured 2026-08-23) — their analyses were
        // already synced into track_audio_features but had no `tracks` row to
        // join, so no feature in the app could reach them.
        //
        // The column exists because the Roon walk PRUNES: finishSyncRun deletes
        // every row without a checkpoint of the current generation, and
        // replaceAlbumTracks deletes by album name when album_fp is NULL. Both
        // would wipe a non-Roon row on the next sync. Every delete in the walk is
        // therefore scoped to source='roon' — the walk only ever owns its own rows.
        migrator.registerMigration("v49_track_source") { db in
            try db.execute(sql: "ALTER TABLE tracks ADD COLUMN source TEXT NOT NULL DEFAULT 'roon'")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_tracks_source ON tracks(source)")
        }

        // Where the pinned file actually landed.
        //
        // A NAME, not a path. The download directory lives inside the app's
        // container, whose UUID changes when the app is reinstalled — an
        // absolute path recorded here would point at a directory that no longer
        // exists on the very next launch, which is the classic iOS bug of
        // storing sandbox paths in a database. Resolution happens against the
        // current container in `LocalAudioCache.downloadURL(forFilename:)`.
        //
        // Nullable on purpose: rows written before this migration were stored by
        // the same hashing scheme and are still found by
        // `LocalAudioCache.downloadedFile(forKey:variant:)`, so a NULL here
        // means "look it up by key", not "missing".
        migrator.registerMigration("v50_offline_local_path") { db in
            try db.execute(sql: "ALTER TABLE offline_tracks ADD COLUMN local_path TEXT")
        }

        // Where the file for this row lives on the server's disk.
        //
        // The point of this column is the JOIN it enables. `track_features` is
        // keyed on `file_path`; `tracks` was only ever joinable to it through
        // `TrackIdentity.matchKey` plus a fuzzy reconcile, which loses rows (see
        // STANDALONE_LIBRARY_PLAN). A source that knows the real path — Plex does,
        // Roon's Browse API does not — can join exactly instead.
        //
        // ALWAYS store NFC-normalised (`PlexClient.normalizedPath`). APFS reports
        // filenames decomposed and Plex stores them composed; comparing the two
        // raw silently missed 2.608 of 65.738 paths when measured on 2026-08-23.
        // NULL means "this source has no path", which is the normal case for a
        // Roon row and for the Qobuz/streaming layer.
        migrator.registerMigration("v51_tracks_file_path") { db in
            try db.execute(sql: "ALTER TABLE tracks ADD COLUMN file_path TEXT")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_tracks_file_path ON tracks(file_path)")
        }

        // Unified backend (MediaSage intelligence ported natively into RoonSage):
        // Plex moods, exact Roon play/skip events, and ListenBrainz recommendations.
        migrator.registerMigration("v52_unified_plays_and_moods") { db in
            try db.create(table: "plex_moods", ifNotExists: true) { t in
                t.column("track_id", .text).notNull()
                t.column("mood", .text).notNull()
                t.primaryKey(["track_id", "mood"])
            }
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_plex_moods_mood ON plex_moods(mood)")

            try db.create(table: "roon_play_events", ifNotExists: true) { t in
                t.column("started_at", .integer).notNull()
                t.column("zone", .text).notNull()
                t.column("artist", .text)
                t.column("title", .text)
                t.column("album", .text)
                t.column("length_s", .double)
                t.column("played_s", .double)
                t.column("outcome", .text).notNull()
                t.column("track_id", .text)
                t.primaryKey(["started_at", "zone"])
            }
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_roon_play_events_track ON roon_play_events(track_id)")

            try db.create(table: "listenbrainz_recs", ifNotExists: true) { t in
                t.column("track_id", .text).notNull()
                t.column("source", .text).notNull()
                t.column("score", .double).notNull()
                t.column("synced_at", .text).notNull()
                t.primaryKey(["track_id", "source"])
            }
            try db.create(table: "listenbrainz_recs_state", ifNotExists: true) { t in
                t.primaryKey("id", .integer)
                t.column("fetched_at", .double)
                t.column("cf_total", .integer)
                t.column("cf_matched", .integer)
                t.column("explore_title", .text)
                t.column("explore_total", .integer)
                t.column("explore_matched", .integer)
                t.column("error", .text)
            }
        }

        migrator.registerMigration("v53_taste_v2_and_discovery") { db in
            try db.create(table: "taste_model_v2", ifNotExists: true) { t in
                t.primaryKey("id", .integer)
                t.column("version", .text).notNull()
                t.column("vector_sig", .text).notNull()
                t.column("info_json", .text).notNull()
                t.column("listens_count", .integer).notNull()
                t.column("scores_blob", .blob)
                t.column("keys_json", .text)
                t.column("updated_at", .text).notNull()
            }
            try db.create(table: "taste_history_v2", ifNotExists: true) { t in
                t.column("trained_at", .double).notNull()
                t.column("positives", .integer)
                t.column("auc", .double)
                t.column("auc_new", .double)
                t.column("recall_all", .double)
                t.column("recall_new", .double)
                t.column("weights_json", .text)
            }
            try db.create(table: "discovery_clusters_v2", ifNotExists: true) { t in
                t.primaryKey("track_id", .text)
                t.column("cluster", .integer).notNull()
            }
            try db.create(table: "discovery_centroids_v2", ifNotExists: true) { t in
                t.primaryKey("cluster", .integer)
                t.column("vector", .blob).notNull()
            }
            try db.create(table: "discovery_history_v2", ifNotExists: true) { t in
                t.column("at", .double).notNull()
                t.column("centroid_json", .text).notNull()
                t.column("label", .text)
            }
            try db.create(table: "discovery_meta_v2", ifNotExists: true) { t in
                t.primaryKey("id", .integer)
                t.column("synced_at", .text)
                t.column("n_tracks", .integer)
                t.column("k", .integer)
            }
        }

        migrator.registerMigration("v54_scheduled_mixes_and_presets") { db in
            try db.create(table: "scheduled_mixes", ifNotExists: true) { t in
                t.primaryKey("id", .text)
                t.column("playlist_id", .text)
                t.column("playlist_title", .text).notNull()
                t.column("frequency", .text).notNull()
                t.column("hour", .integer).notNull()
                t.column("weekday", .integer).notNull()
                t.column("timezone", .text).notNull()
                t.column("request_json", .text).notNull()
                t.column("enabled", .integer).notNull().defaults(to: 1)
                t.column("next_run_at", .text)
                t.column("last_run_at", .text)
                t.column("running_since", .text)
                t.column("failure_count", .integer).notNull().defaults(to: 0)
                t.column("last_error", .text)
                t.column("cost_per_run", .double).notNull().defaults(to: 0)
                t.column("created_at", .text).notNull()
            }
            try db.create(table: "schedule_runs", ifNotExists: true) { t in
                t.primaryKey("id", .text)
                t.column("schedule_id", .text).notNull()
                t.column("ran_at", .text).notNull()
                t.column("moment_label", .text)
                t.column("narrative", .text)
                t.column("track_ids_json", .text).notNull()
                t.column("reasons_json", .text)
                t.column("features_json", .text)
                t.column("cost", .double).notNull().defaults(to: 0)
                t.column("duration_s", .double).notNull().defaults(to: 0)
                t.column("outcome", .text).notNull()
                t.column("error", .text)
            }
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_schedule_runs_sched ON schedule_runs(schedule_id, ran_at DESC)")

            try db.create(table: "mix_presets", ifNotExists: true) { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("request_json", .text).notNull()
                t.column("created_at", .text).notNull()
            }
            try db.create(table: "mix_results", ifNotExists: true) { t in
                t.primaryKey("id", .text)
                t.column("result_type", .text).notNull()
                t.column("title", .text).notNull()
                t.column("subtitle", .text)
                t.column("prompt", .text)
                t.column("snapshot_json", .text).notNull()
                t.column("request_json", .text)
                t.column("track_count", .integer).notNull()
                t.column("art_key", .text)
                t.column("created_at", .text).notNull()
            }
            try db.create(table: "mix_votes", ifNotExists: true) { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("track_id", .text).notNull()
                t.column("schedule_id", .text)
                t.column("vote", .text).notNull()
                t.column("created_at", .text).notNull()
            }
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_mix_votes_track ON mix_votes(track_id)")
        }

        migrator.registerMigration("v55_genre_groups_and_calibration") { db in
            try db.create(table: "genre_groups", ifNotExists: true) { t in
                t.primaryKey("name", .text)
                t.column("genres_json", .text).notNull()
                t.column("updated_at", .text).notNull()
            }
            try db.create(table: "calibration_state", ifNotExists: true) { t in
                t.primaryKey("id", .integer)
                t.column("version", .text).notNull()
                t.column("energy_cv_auc", .double)
                t.column("valence_cv_auc", .double)
                t.column("labelled_count", .integer)
                t.column("updated_at", .text).notNull()
            }
        }

        // "live", "concert" and "acoustic" used to count anywhere in a title, so concertos and "Stayin' Alive" were
        // kept out of every mix. The rows that are there are judged again.
        migrator.registerMigration("v56_live_flag_by_word") { db in
            let rows = try Row.fetchAll(db, sql: "SELECT id, title, album, is_live FROM tracks")
            for r in rows {
                let live = TrackIdentity.looksLive(title: r["title"], context: r["album"])
                if live != (r["is_live"] as Bool? ?? false) {
                    try db.execute(sql: "UPDATE tracks SET is_live = ? WHERE id = ?", arguments: [live, r["id"] as String])
                }
            }
        }

        // Discovery showed the same tips for weeks: nothing remembered what it had shown beyond the batches it kept, and a
        // thumb was lost together with its batch.
        migrator.registerMigration("v57_discovery_memory") { db in
            try db.alter(table: "recommendation_items") { t in t.add(column: "section", .text) }
            try db.create(table: "discovery_shown", ifNotExists: true) { t in
                t.primaryKey("dedup_key", .text)
                t.column("name_key", .text).notNull()
                t.column("artist", .text).notNull()
                t.column("album", .text)
                t.column("shown_at", .text).notNull()
            }
            try db.create(table: "discovery_votes", ifNotExists: true) { t in
                t.primaryKey("dedup_key", .text)
                t.column("artist", .text).notNull()
                t.column("album", .text)
                t.column("section", .text)
                t.column("genres_json", .text).notNull()
                t.column("producers_json", .text).notNull()
                t.column("liked", .boolean).notNull()
                t.column("voted_at", .text).notNull()
            }
            for r in try Row.fetchAll(db, sql: """
                SELECT dedup_key, kind, artist, album, MAX(created_at) AS at FROM recommendation_items GROUP BY dedup_key
            """) {
                let kind = RecommendationKind(rawValue: r["kind"]) ?? .artist
                let name = DiscoveryKey.dedupKey(kind: kind, artist: r["artist"], album: r["album"], artistMbid: nil, releaseGroupMbid: nil)
                try db.execute(sql: "INSERT OR IGNORE INTO discovery_shown (dedup_key, name_key, artist, album, shown_at) VALUES (?, ?, ?, ?, ?)",
                               arguments: [r["dedup_key"] as String, name, r["artist"] as String, r["album"] as String?, r["at"] as String])
            }
        }

        migrator.registerMigration("v58_wish_state") { db in
            try db.create(table: "wish_state", ifNotExists: true) { t in
                t.primaryKey("id", .integer).check { $0 == 1 }
                t.column("current_json", .text)
                t.column("history_json", .text).notNull().defaults(to: "[]")
                t.column("updated_at", .text).notNull()
            }
        }

        // What a file cannot tell by its tags: when a song first came out, and how it ends.
        migrator.registerMigration("v59_original_years_and_endings") { db in
            try db.create(table: "track_original_year", ifNotExists: true) { t in
                t.primaryKey("match_key", .text)
                t.column("year", .integer).notNull()
                t.column("source", .text).notNull()
                t.column("found_at", .text).notNull()
            }
            try db.create(table: "album_year_lookup", ifNotExists: true) { t in
                t.primaryKey("album_key", .text)
                t.column("year", .integer)
                t.column("checked_at", .text).notNull()
            }
            try db.create(table: "track_ending", ifNotExists: true) { t in
                t.primaryKey("match_key", .text)
                t.column("kind", .text)
                t.column("wind_down", .double)
                t.column("checked_at", .text).notNull()
            }
        }

        // Which analysed file a library track is, for tracks whose artist in Plex is not the artist in the file.
        migrator.registerMigration("v60_track_file_links") { db in
            try db.create(table: "track_file_links", ifNotExists: true) { t in
                t.primaryKey("track_id", .text)
                t.column("file_path", .text).notNull()
                t.column("match_key", .text).notNull()
            }
            // The links are made during a feature sync, which otherwise waits for a new analysis.
            try db.execute(sql: "DELETE FROM sync_state WHERE key = 'features_synced_revision'")
        }

        // Structured, per-source cached enrichment from MusicBrainz, Discogs, and Last.fm.
        migrator.registerMigration("v61_library_enrichment") { db in
            try db.create(table: "artist_enrichment", ifNotExists: true) { t in
                t.primaryKey("artist_key", .text)
                t.column("artist_name", .text).notNull()
                t.column("mbid", .text)
                t.column("country", .text)
                t.column("area", .text)
                t.column("artist_type", .text)
                t.column("begin_year", .integer)
                t.column("end_year", .integer)
                t.column("disambiguation", .text)
                t.column("members_json", .text)
                t.column("studio_album_count", .integer)
                t.column("lastfm_listeners", .integer)
                t.column("lastfm_bio", .text)
                t.column("similar_json", .text)
                t.column("mb_fetched_at", .text)
                t.column("lastfm_fetched_at", .text)
            }
            try db.create(table: "album_enrichment", ifNotExists: true) { t in
                t.primaryKey("album_key", .text)
                t.column("artist_name", .text).notNull()
                t.column("album_title", .text).notNull()
                t.column("first_release_date", .text)
                t.column("studio_album_number", .integer)
                t.column("studio_album_total", .integer)
                t.column("mb_rg_mbid", .text)
                t.column("discogs_release_id", .integer)
                t.column("discogs_label", .text)
                t.column("discogs_country", .text)
                t.column("discogs_styles_json", .text)
                t.column("discogs_credits_json", .text)
                t.column("discogs_notes", .text)
                t.column("mb_fetched_at", .text)
                t.column("discogs_fetched_at", .text)
            }
        }

        // Extra optional enrichment sources: Deezer fans/similar, TheAudioDB bios/mood/style, and Genius song stories.
        migrator.registerMigration("v62_extra_enrichment_sources") { db in
            try db.alter(table: "artist_enrichment") { t in
                t.add(column: "deezer_fans", .integer)
                t.add(column: "deezer_similar_json", .text)
                t.add(column: "deezer_fetched_at", .text)
                t.add(column: "audiodb_style", .text)
                t.add(column: "audiodb_mood", .text)
                t.add(column: "audiodb_label", .text)
                t.add(column: "audiodb_bio_nl", .text)
                t.add(column: "audiodb_bio_en", .text)
                t.add(column: "audiodb_fetched_at", .text)
            }
            try db.alter(table: "album_enrichment") { t in
                t.add(column: "audiodb_style", .text)
                t.add(column: "audiodb_mood", .text)
                t.add(column: "audiodb_label", .text)
                t.add(column: "audiodb_description", .text)
                t.add(column: "audiodb_fetched_at", .text)
            }
            try db.create(table: "song_enrichment", ifNotExists: true) { t in
                t.primaryKey("song_key", .text)
                t.column("artist_name", .text).notNull()
                t.column("song_title", .text).notNull()
                t.column("genius_song_id", .integer)
                t.column("genius_description", .text)
                t.column("genius_release_date", .text)
                t.column("genius_recording_location", .text)
                t.column("genius_producers_json", .text)
                t.column("genius_writers_json", .text)
                t.column("genius_relations_json", .text)
                t.column("genius_fetched_at", .text)
            }
        }

        // SoulSync-inspired features: taste exclusions, imported streaming history,
        // per-track lyric sync offsets, and web smart playlists.
        migrator.registerMigration("v63_soulsync_features") { db in
            try db.create(table: "taste_exclusions", ifNotExists: true) { t in
                t.primaryKey("id", .text)
                t.column("kind", .text).notNull()     // track | artist | schedule
                t.column("value", .text).notNull()
                t.column("label", .text).notNull()
                t.column("created_at", .text).notNull()
            }
            try db.create(index: "idx_taste_exclusions_kind_value", on: "taste_exclusions", columns: ["kind", "value"], ifNotExists: true)

            try db.create(table: "imported_listens", ifNotExists: true) { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("source", .text).notNull()   // spotify | youtube_music
                t.column("title", .text).notNull()
                t.column("artist", .text).notNull()
                t.column("album", .text)
                t.column("played_at", .text).notNull()
                t.column("include_in_stats", .boolean).notNull().defaults(to: true)
            }
            try db.create(index: "idx_imported_listens_source_at", on: "imported_listens", columns: ["source", "played_at"], ifNotExists: true)

            try db.create(table: "track_lyric_offsets", ifNotExists: true) { t in
                t.primaryKey("track_key", .text)
                t.column("offset_ms", .integer).notNull().defaults(to: 0)
                t.column("updated_at", .text).notNull()
            }

            try db.create(table: "smart_playlists_web", ifNotExists: true) { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("rules_json", .text).notNull()
                t.column("created_at", .text).notNull()
                t.column("updated_at", .text).notNull()
            }
        }

        // Apple Intelligence background lyrical theme & mood extraction over track_lyrics.
        migrator.registerMigration("v64_lyric_themes") { db in
            try db.create(table: "track_lyric_themes", ifNotExists: true) { t in
                t.primaryKey("match_key", .text)
                t.column("themes_json", .text).notNull()
                t.column("mood", .text)
                t.column("summary_nl", .text)
                t.column("summary_en", .text)
                t.column("analyzed_at", .text).notNull()
            }
        }

        // Performance indexes for SQL-level /api/filter/preview, /api/dj/live, album/artist lookups, and genre filters.
        migrator.registerMigration("v65_performance_indexes") { db in
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_taf_camelot_bpm ON track_audio_features(camelot, bpm)")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_tracks_album_artist_year ON tracks(album_key, artist, year)")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_tracks_artist_album ON tracks(artist, album_key)")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_track_genres_genre_track ON track_genres(genre, track_id)")
        }

        // Library-wide reads must not touch the table pages of track_audio_features: a row there carries a 2 KB
        // embedding, so a page holds about one row and a scan reads 344 MB. These indexes let the signature, the
        // "has an embedding" counts and the track list read index pages only (measured on a 92k-row library:
        // signature 132k -> 3.7k pages, unanalysed count 86k -> 3.3k pages, track list 87k -> 11k pages).
        // Additive only. Queries that rely on them say INDEXED BY, because without table statistics SQLite
        // prefers the primary key index, which has no covering columns.
        migrator.registerMigration("v66_covering_indexes") { db in
            // The partial index holds only rows with an embedding: existence, its length and its sync time.
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_taf_embedded
                ON track_audio_features(match_key, LENGTH(embedding), synced_at) WHERE embedding IS NOT NULL
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_taf_meta
                ON track_audio_features(match_key, bpm, bpm_confidence, camelot, energy, attributes, popularity,
                                        loudness, recording_mbid, duration, tags, moods)
                """)
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_tracks_match_key_id ON tracks(match_key, id)")
            // A sync that changes only the year or the file path no longer rewrites the search index entry.
            try db.execute(sql: "DROP TRIGGER IF EXISTS tracks_fts_au")
            try db.execute(sql: """
                CREATE TRIGGER tracks_fts_au AFTER UPDATE ON tracks
                WHEN old.title IS NOT new.title OR old.artist IS NOT new.artist OR old.album IS NOT new.album BEGIN
                    INSERT INTO tracks_fts(tracks_fts, rowid, title, artist, album)
                    VALUES ('delete', old.rowid, old.title, old.artist, old.album);
                    INSERT INTO tracks_fts(rowid, title, artist, album)
                    VALUES (new.rowid, new.title, new.artist, new.album);
                END
                """)
        }

        try migrator.migrate(db)
    }
}
