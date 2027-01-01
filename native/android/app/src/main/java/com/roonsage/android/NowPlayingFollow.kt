package com.roonsage.android

import org.json.JSONObject

/**
 * Reads `GET /api/roon/now` for one zone. The page cannot report while the app is in the background (an
 * Android WebView that is stopped counts as hidden), so the shell asks the server itself. Pure, unit-tested.
 */
object NowPlayingParser {
    sealed class Result {
        /** The zone is playing or paused on a song. */
        data class Song(val snapshot: NowPlayingSnapshot) : Result()

        /** The server answered and the zone has no song (stopped, or gone). */
        object Nothing : Result()

        /** The answer could not be read: keep what is shown. */
        object Unreadable : Result()
    }

    fun parse(body: String?, zoneId: String): Result {
        if (body.isNullOrBlank() || zoneId.isBlank()) return Result.Unreadable
        return try {
            val zones = JSONObject(body).optJSONArray("zones") ?: return Result.Unreadable
            for (i in 0 until zones.length()) {
                val zone = zones.optJSONObject(i) ?: continue
                if (zone.optString("zone_id") != zoneId) continue
                val state = zone.optString("state")
                val snap = NowPlayingSnapshot.of(
                    title = zone.optString("title"),
                    artist = zone.optString("artist"),
                    zoneId = zoneId,
                    zoneName = zone.optString("display_name").ifEmpty { zone.optString("zone") },
                    isPlaying = state == "playing",
                    ratingKey = zone.optString("rating_key").let { if (it == "null") "" else it }
                )
                return if (snap == null || state == "stopped") Result.Nothing else Result.Song(snap)
            }
            Result.Nothing
        } catch (_: Exception) {
            Result.Unreadable
        }
    }
}

/**
 * When to ask the server, and what to do with the answer. One "nothing playing" answer can be a hiccup while
 * a song changes, so the lock screen is cleared only after [CLEAR_AFTER] in a row. A failed request never clears.
 */
class FollowPolicy {
    sealed class Action {
        data class Show(val snapshot: NowPlayingSnapshot) : Action()
        object Clear : Action()
        object Keep : Action()
    }

    private var empty = 0
    private var failures = 0

    /** False while the page itself is reporting (it is in front), so the server is not asked twice. */
    fun shouldAsk(nowMs: Long, lastPageReportMs: Long): Boolean = nowMs - lastPageReportMs >= PAGE_QUIET_MS

    /** Modest pace: a song rarely changes faster than this, and a paused or unreachable server gets asked less. */
    fun delayMs(isPlaying: Boolean): Long = when {
        failures >= 3 -> SLOW_MS
        isPlaying -> PLAYING_MS
        else -> PAUSED_MS
    }

    fun onResult(result: NowPlayingParser.Result): Action = when (result) {
        is NowPlayingParser.Result.Song -> { empty = 0; failures = 0; Action.Show(result.snapshot) }
        NowPlayingParser.Result.Nothing -> {
            failures = 0
            empty += 1
            if (empty >= CLEAR_AFTER) Action.Clear else Action.Keep
        }
        NowPlayingParser.Result.Unreadable -> Action.Keep
    }

    fun onFailure() { failures += 1 }

    companion object {
        const val PAGE_QUIET_MS = 15_000L
        const val PLAYING_MS = 10_000L
        const val PAUSED_MS = 30_000L
        const val SLOW_MS = 60_000L
        const val CLEAR_AFTER = 2
    }
}
