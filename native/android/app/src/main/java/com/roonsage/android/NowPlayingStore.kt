package com.roonsage.android

import android.content.Context

/**
 * The last song on disk, for the widget and for the lock-screen controls after the page is gone.
 * It holds no token and no server address.
 */
object NowPlayingStore {
    private const val PREFS = "roonsage_widget_snapshot"

    fun save(context: Context, snap: NowPlayingSnapshot) {
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString("title", snap.title)
            .putString("artist", snap.artist)
            .putString("zone_id", snap.zoneId)
            .putString("zone", snap.zoneName)
            .putString("rating_key", snap.ratingKey)
            .putBoolean("playing", snap.isPlaying)
            .apply()
    }

    /** Nothing plays any more: the widget and the lock-screen buttons must not act on the old song. */
    fun clear(context: Context) {
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear().apply()
    }

    fun load(context: Context): NowPlayingSnapshot? {
        val prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        return NowPlayingSnapshot.of(
            title = prefs.getString("title", ""),
            artist = prefs.getString("artist", ""),
            zoneId = prefs.getString("zone_id", ""),
            zoneName = prefs.getString("zone", ""),
            isPlaying = prefs.getBoolean("playing", false),
            ratingKey = prefs.getString("rating_key", "")
        )
    }
}
