#!/usr/bin/env python3
"""Idempotent one-shot migration from MediaSage SQLite (library_cache.db) into
the unified native RoonSage library.db (schema v52-v55).

Defaults to --dry-run and opens the source DB strictly read-only.
Stdlib-only Python 3.

Usage:
  python3 native/scripts/migrate-from-mediasage.py --dry-run
  python3 native/scripts/migrate-from-mediasage.py --apply \
      --mediasage-db /Users/casper/mediasage-docker/data/library_cache.db \
      --target-db "$HOME/Library/Application Support/RoonSage/library.db"
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import sqlite3
import struct
import sys
import uuid
from pathlib import Path

DEFAULT_SRC = "/Users/casper/mediasage-docker/data/library_cache.db"
DEFAULT_DST = os.path.expanduser("~/Library/Application Support/RoonSage/library.db")


def iso_now() -> str:
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def epoch_to_iso(val: float | int | None) -> str:
    if val is None:
        return iso_now()
    try:
        return dt.datetime.fromtimestamp(float(val), tz=dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    except (ValueError, OSError, OverflowError):
        return iso_now()


def plex_id(rk: object) -> str | None:
    if rk is None:
        return None
    s = str(rk).strip()
    if not s:
        return None
    return s if s.startswith("plex::") else f"plex::{s}"


def decode_centroid_json(raw: object) -> str:
    if raw is None:
        return "[]"
    if isinstance(raw, (bytes, bytearray)):
        if len(raw) % 4 == 0 and len(raw) > 0:
            vals = struct.unpack(f"<{len(raw) // 4}f", raw)
            return json.dumps([round(v, 6) for v in vals])
        return "[]"
    if isinstance(raw, str):
        s = raw.strip()
        return s if s else "[]"
    return "[]"


def open_readonly(path: str) -> sqlite3.Connection:
    resolved = os.path.abspath(path)
    if not os.path.exists(resolved):
        raise FileNotFoundError(f"Source DB not found: {resolved}")
    return sqlite3.connect(f"file:{resolved}?mode=ro", uri=True)


def table_exists(con: sqlite3.Connection, name: str) -> bool:
    row = con.execute(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", (name,)
    ).fetchone()
    return row is not None


def migrate(src_path: str, dst_path: str, apply: bool) -> dict[str, dict[str, int]]:
    src = open_readonly(src_path)
    src.row_factory = sqlite3.Row
    stats: dict[str, dict[str, int]] = {}

    now_iso = iso_now()

    if apply:
        dst_file = Path(os.path.expanduser(dst_path))
        if not dst_file.exists():
            raise FileNotFoundError(f"Target DB not found: {dst_file}")
        dst = sqlite3.connect(str(dst_file))
        dst.execute("PRAGMA busy_timeout=15000")
        dst.execute("PRAGMA journal_mode=WAL")
    else:
        dst = None

    def ensure(name: str) -> dict[str, int]:
        return stats.setdefault(name, {"source": 0, "inserted": 0, "skipped": 0})

    try:
        # 1. schedules -> scheduled_mixes
        if table_exists(src, "schedules"):
            st = ensure("scheduled_mixes")
            rows = src.execute("SELECT * FROM schedules").fetchall()
            st["source"] = len(rows)
            for r in rows:
                if dst:
                    cur = dst.execute(
                        """
                        INSERT OR IGNORE INTO scheduled_mixes
                        (id, playlist_id, playlist_title, frequency, hour, weekday, timezone,
                         request_json, enabled, next_run_at, last_run_at, running_since,
                         failure_count, last_error, cost_per_run, created_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        (
                            r["id"],
                            r["playlist_id"],
                            r["playlist_title"] or "Geplande mix",
                            r["frequency"] or "daily",
                            int(r["hour"] or 6),
                            int(r["weekday"] or 0),
                            r["timezone"] or "Europe/Amsterdam",
                            r["request"] or "{}",
                            int(r["enabled"] if r["enabled"] is not None else 1),
                            r["next_run_at"],
                            r["last_run_at"],
                            r["running_since"],
                            int(r["failures"] or 0),
                            r["last_error"],
                            float(r["cost_per_run"] or 0.0),
                            r["last_run_at"] or now_iso,
                        ),
                    )
                    if cur.rowcount:
                        st["inserted"] += 1
                    else:
                        st["skipped"] += 1

        # 2. schedule_runs -> schedule_runs
        if table_exists(src, "schedule_runs"):
            st = ensure("schedule_runs")
            rows = src.execute("SELECT * FROM schedule_runs").fetchall()
            st["source"] = len(rows)
            for r in rows:
                raw_id = r["run_id"]
                if raw_id:
                    rid = str(raw_id)
                else:
                    digest = hashlib.sha256(
                        f"{r['schedule_id']}|{r['run_at']}".encode("utf-8")
                    ).hexdigest()[:24]
                    rid = f"mig-{digest}"
                if dst:
                    cur = dst.execute(
                        """
                        INSERT OR IGNORE INTO schedule_runs
                        (id, schedule_id, ran_at, moment_label, narrative, track_ids_json,
                         reasons_json, features_json, cost, duration_s, outcome, error)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        (
                            rid,
                            r["schedule_id"],
                            r["run_at"] or now_iso,
                            r["label"],
                            None,
                            r["keys"] or "[]",
                            r["reasons"],
                            r["report"],
                            float(r["cost"] or 0.0),
                            float(r["duration_s"] or 0.0),
                            "ok",
                            None,
                        ),
                    )
                    if cur.rowcount:
                        st["inserted"] += 1
                    else:
                        st["skipped"] += 1

        # 3. results -> mix_results
        if table_exists(src, "results"):
            st = ensure("mix_results")
            rows = src.execute("SELECT * FROM results").fetchall()
            st["source"] = len(rows)
            for r in rows:
                if dst:
                    cur = dst.execute(
                        """
                        INSERT OR IGNORE INTO mix_results
                        (id, result_type, title, subtitle, prompt, snapshot_json,
                         request_json, track_count, art_key, created_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        (
                            r["id"],
                            r["type"] or "prompt_playlist",
                            r["title"] or "Mix",
                            r["subtitle"],
                            r["prompt"],
                            r["snapshot"] or "[]",
                            r["request"],
                            int(r["track_count"] or 0),
                            plex_id(r["art_rating_key"]),
                            r["created_at"] or now_iso,
                        ),
                    )
                    if cur.rowcount:
                        st["inserted"] += 1
                    else:
                        st["skipped"] += 1

        # 4. presets -> mix_presets
        if table_exists(src, "presets"):
            st = ensure("mix_presets")
            rows = src.execute("SELECT * FROM presets").fetchall()
            st["source"] = len(rows)
            for r in rows:
                req_obj: dict[str, object] = {}
                if r["prompt"]:
                    req_obj["prompt"] = r["prompt"]
                if r["filters"]:
                    try:
                        req_obj["filters"] = json.loads(r["filters"])
                    except Exception:
                        req_obj["filters_raw"] = r["filters"]
                if dst:
                    cur = dst.execute(
                        """
                        INSERT OR IGNORE INTO mix_presets (id, name, request_json, created_at)
                        VALUES (?, ?, ?, ?)
                        """,
                        (
                            str(r["id"] or uuid.uuid4()),
                            r["name"] or "Preset",
                            json.dumps(req_obj),
                            r["created_at"] or now_iso,
                        ),
                    )
                    if cur.rowcount:
                        st["inserted"] += 1
                    else:
                        st["skipped"] += 1

        # 5. roon_plays -> roon_play_events
        if table_exists(src, "roon_plays"):
            st = ensure("roon_play_events")
            rows = src.execute("SELECT * FROM roon_plays").fetchall()
            st["source"] = len(rows)
            for r in rows:
                if dst:
                    cur = dst.execute(
                        """
                        INSERT OR IGNORE INTO roon_play_events
                        (started_at, zone, artist, title, album, length_s, played_s, outcome, track_id)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        (
                            int(r["started_at"]),
                            r["zone"] or "",
                            r["artist"],
                            r["title"],
                            r["album"],
                            r["length_s"],
                            r["played_s"],
                            r["outcome"] or "stopped",
                            plex_id(r["rating_key"]),
                        ),
                    )
                    if cur.rowcount:
                        st["inserted"] += 1
                    else:
                        st["skipped"] += 1

        # 6. listens -> listening_history (dedupe on artist|title|played_at)
        if table_exists(src, "listens"):
            st = ensure("listening_history")
            rows = src.execute("SELECT * FROM listens").fetchall()
            st["source"] = len(rows)
            existing: set[tuple[str, str, str]] = set()
            if dst:
                for er in dst.execute("SELECT artist, title, played_at FROM listening_history"):
                    existing.add(((er[0] or "").lower(), (er[1] or "").lower(), er[2] or ""))
                batch = []
                for r in rows:
                    played_at = epoch_to_iso(r["listened_at"])
                    artist = r["artist"] or ""
                    title = r["title"] or ""
                    if not title:
                        st["skipped"] += 1
                        continue
                    key = (artist.lower(), title.lower(), played_at)
                    if key in existing:
                        st["skipped"] += 1
                        continue
                    existing.add(key)
                    batch.append((title, artist, None, None, None, played_at, "mediasage"))
                if batch:
                    dst.executemany(
                        """
                        INSERT INTO listening_history
                        (title, artist, album, zone_id, zone_name, played_at, source)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        """,
                        batch,
                    )
                    st["inserted"] = len(batch)

        # 7. track_moods -> plex_moods
        if table_exists(src, "track_moods"):
            st = ensure("plex_moods")
            rows = src.execute("SELECT rating_key, mood FROM track_moods").fetchall()
            st["source"] = len(rows)
            if dst:
                batch = [(plex_id(r["rating_key"]) or "", r["mood"]) for r in rows if r["rating_key"] and r["mood"]]
                before = dst.execute("SELECT COUNT(*) FROM plex_moods").fetchone()[0]
                dst.executemany(
                    "INSERT OR IGNORE INTO plex_moods (track_id, mood) VALUES (?, ?)",
                    batch,
                )
                after = dst.execute("SELECT COUNT(*) FROM plex_moods").fetchone()[0]
                st["inserted"] = after - before
                st["skipped"] = st["source"] - st["inserted"]

        # 8. track_bans + track_skips -> mix_votes (deduped on track_id|schedule_id|vote)
        vote_rows: list[tuple[str, str | None, str, str]] = []
        if table_exists(src, "track_bans"):
            for r in src.execute("SELECT rating_key, schedule_id, banned_at FROM track_bans"):
                tid = plex_id(r["rating_key"])
                if tid:
                    vote_rows.append((tid, r["schedule_id"], "down", r["banned_at"] or now_iso))
        if table_exists(src, "track_skips"):
            for r in src.execute("SELECT rating_key, schedule_id, playlist_since FROM track_skips"):
                tid = plex_id(r["rating_key"])
                if tid:
                    vote_rows.append((tid, r["schedule_id"], "down", r["playlist_since"] or now_iso))
        if vote_rows or table_exists(src, "track_bans") or table_exists(src, "track_skips"):
            st = ensure("mix_votes")
            st["source"] = len(vote_rows)
            if dst:
                seen_votes: set[tuple[str, str, str]] = set()
                for er in dst.execute("SELECT track_id, COALESCE(schedule_id,''), vote FROM mix_votes"):
                    seen_votes.add((er[0], er[1], er[2]))
                for tid, sid, vote, created in vote_rows:
                    key = (tid, sid or "", vote)
                    if key in seen_votes:
                        st["skipped"] += 1
                        continue
                    seen_votes.add(key)
                    dst.execute(
                        "INSERT INTO mix_votes (track_id, schedule_id, vote, created_at) VALUES (?, ?, ?, ?)",
                        (tid, sid, vote, created),
                    )
                    st["inserted"] += 1

        # 9. genre_groups + genre_mappings -> genre_groups
        if table_exists(src, "genre_groups"):
            st = ensure("genre_groups")
            groups = {r["name"]: [] for r in src.execute("SELECT name FROM genre_groups") if r["name"]}
            if table_exists(src, "genre_mappings"):
                for r in src.execute("SELECT genre, group_name FROM genre_mappings"):
                    gname = r["group_name"]
                    genre = r["genre"]
                    if gname and genre:
                        groups.setdefault(gname, []).append(genre)
            st["source"] = len(groups)
            if dst:
                for gname, members in groups.items():
                    cur = dst.execute(
                        "INSERT OR IGNORE INTO genre_groups (name, genres_json, updated_at) VALUES (?, ?, ?)",
                        (gname, json.dumps(sorted(set(members))), now_iso),
                    )
                    if cur.rowcount:
                        st["inserted"] += 1
                    else:
                        st["skipped"] += 1

        # 10. discovery_history -> discovery_history_v2
        if table_exists(src, "discovery_history"):
            st = ensure("discovery_history_v2")
            rows = src.execute("SELECT at, centroid, label FROM discovery_history").fetchall()
            st["source"] = len(rows)
            if dst:
                seen_at = {float(r[0]) for r in dst.execute("SELECT at FROM discovery_history_v2")}
                for r in rows:
                    at_val = float(r["at"])
                    if at_val in seen_at:
                        st["skipped"] += 1
                        continue
                    seen_at.add(at_val)
                    dst.execute(
                        "INSERT INTO discovery_history_v2 (at, centroid_json, label) VALUES (?, ?, ?)",
                        (at_val, decode_centroid_json(r["centroid"]), r["label"]),
                    )
                    st["inserted"] += 1

        # 11. lb_recommendations + lb_recommendations_state
        if table_exists(src, "lb_recommendations"):
            st = ensure("listenbrainz_recs")
            rows = src.execute("SELECT rating_key, source, score FROM lb_recommendations").fetchall()
            st["source"] = len(rows)
            if dst:
                before = dst.execute("SELECT COUNT(*) FROM listenbrainz_recs").fetchone()[0]
                batch = [
                    (plex_id(r["rating_key"]) or "", r["source"] or "cf", float(r["score"] or 0.0), now_iso)
                    for r in rows
                    if r["rating_key"]
                ]
                dst.executemany(
                    "INSERT OR IGNORE INTO listenbrainz_recs (track_id, source, score, synced_at) VALUES (?, ?, ?, ?)",
                    batch,
                )
                after = dst.execute("SELECT COUNT(*) FROM listenbrainz_recs").fetchone()[0]
                st["inserted"] = after - before
                st["skipped"] = st["source"] - st["inserted"]

        if table_exists(src, "lb_recommendations_state"):
            st = ensure("listenbrainz_recs_state")
            rows = src.execute("SELECT * FROM lb_recommendations_state").fetchall()
            st["source"] = len(rows)
            if dst:
                for r in rows:
                    cur = dst.execute(
                        """
                        INSERT OR IGNORE INTO listenbrainz_recs_state
                        (id, fetched_at, cf_total, cf_matched, explore_title, explore_total, explore_matched, error)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        (
                            int(r["id"] or 1),
                            r["fetched_at"],
                            r["cf_total"],
                            r["cf_matched"],
                            r["explore_title"],
                            r["explore_total"],
                            r["explore_matched"],
                            r["error"],
                        ),
                    )
                    if cur.rowcount:
                        st["inserted"] += 1
                    else:
                        st["skipped"] += 1

        if dst:
            dst.commit()
    finally:
        src.close()
        if dst:
            dst.close()

    return stats


def main() -> int:
    parser = argparse.ArgumentParser(description="Migrate MediaSage SQLite data into RoonSage library.db")
    parser.add_argument("--mediasage-db", default=DEFAULT_SRC, help="Path to MediaSage library_cache.db")
    parser.add_argument("--target-db", default=DEFAULT_DST, help="Path to RoonSage library.db")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--dry-run", action="store_true", help="Read-only preview (default)")
    mode.add_argument("--apply", action="store_true", help="Write migrated rows into target DB")
    args = parser.parse_args()

    apply = bool(args.apply)
    print(f"Mode: {'APPLY' if apply else 'DRY-RUN (read-only)'}")
    print(f"Source: {args.mediasage_db}")
    print(f"Target: {args.target_db}")
    stats = migrate(args.mediasage_db, args.target_db, apply=apply)
    print("\nSummary:")
    for table, counts in stats.items():
        if apply:
            print(f"  {table:26s} source={counts['source']:6d}  inserted={counts['inserted']:6d}  skipped={counts['skipped']:6d}")
        else:
            print(f"  {table:26s} source={counts['source']:6d}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
