package com.roonsage.android

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.widget.RemoteViews
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import java.net.HttpURLConnection
import java.net.URL

class NowPlayingWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val title = prefs.getString("title", context.getString(R.string.widget_empty)).orEmpty()
        val artist = prefs.getString("artist", "").orEmpty()
        val playing = prefs.getBoolean("playing", false)
        for (id in ids) {
            render(context, manager, id, title, artist, playing)
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        val action = when (intent.action) {
            ACTION_PLAY_PAUSE -> "playpause"
            ACTION_NEXT -> "next"
            else -> return
        }
        val store = SecureStore(context)
        val origin = ServerUrlResolver.normalizeOrigin(store.primaryOrigin) ?: return
        CoroutineScope(Dispatchers.IO).launch {
            runCatching {
                val conn = (URL("$origin/api/roon/control").openConnection() as HttpURLConnection).apply {
                    requestMethod = "POST"
                    connectTimeout = 5000
                    readTimeout = 5000
                    doOutput = true
                    setRequestProperty("Content-Type", "application/json")
                    if (store.deviceToken.isNotEmpty()) setRequestProperty("X-RoonSage-Token", store.deviceToken)
                }
                conn.outputStream.use { it.write("""{"action":"$action"}""".toByteArray()) }
                conn.responseCode
                conn.disconnect()
            }
        }
    }

    companion object {
        private const val PREFS = "roonsage_widget_snapshot"
        const val ACTION_PLAY_PAUSE = "com.roonsage.android.ACTION_PLAY_PAUSE"
        const val ACTION_NEXT = "com.roonsage.android.ACTION_NEXT"

        fun update(context: Context, title: String, artist: String, zone: String, isPlaying: Boolean) {
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
                .putString("title", title)
                .putString("artist", artist)
                .putString("zone", zone)
                .putBoolean("playing", isPlaying)
                .apply()
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(ComponentName(context, NowPlayingWidgetProvider::class.java))
            for (id in ids) render(context, manager, id, title, artist, isPlaying)
        }

        private fun render(context: Context, manager: AppWidgetManager, widgetId: Int, title: String, artist: String, isPlaying: Boolean) {
            val views = RemoteViews(context.packageName, R.layout.widget_now_playing)
            views.setTextViewText(R.id.widget_title, title)
            views.setTextViewText(R.id.widget_artist, artist)
            views.setTextViewText(R.id.widget_play_pause, if (isPlaying) "❚❚" else "▶")
            val ppIntent = PendingIntent.getBroadcast(
                context, 0, Intent(context, NowPlayingWidgetProvider::class.java).setAction(ACTION_PLAY_PAUSE),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            val nextIntent = PendingIntent.getBroadcast(
                context, 1, Intent(context, NowPlayingWidgetProvider::class.java).setAction(ACTION_NEXT),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            val openIntent = PendingIntent.getActivity(
                context, 2, Intent(context, MainActivity::class.java),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            views.setOnClickPendingIntent(R.id.widget_play_pause, ppIntent)
            views.setOnClickPendingIntent(R.id.widget_next, nextIntent)
            views.setOnClickPendingIntent(R.id.widget_root, openIntent)
            manager.updateAppWidget(widgetId, views)
        }
    }
}
