package com.roonsage.android

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.widget.RemoteViews

class NowPlayingWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val snap = NowPlayingStore.load(context)
        val title = snap?.title ?: context.getString(R.string.widget_empty)
        for (id in ids) {
            render(context, manager, id, title, snap?.artist.orEmpty(), snap?.isPlaying ?: false)
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        val action = when (intent.action) {
            ACTION_PLAY_PAUSE -> "playpause"
            ACTION_NEXT -> "next"
            else -> return
        }
        // The request takes a moment; goAsync keeps the process alive until it is over.
        val pending = goAsync()
        RoonControl.sendInBackground(context, action) { pending.finish() }
    }

    companion object {
        const val ACTION_PLAY_PAUSE = "com.roonsage.android.ACTION_PLAY_PAUSE"
        const val ACTION_NEXT = "com.roonsage.android.ACTION_NEXT"

        fun update(context: Context, snap: NowPlayingSnapshot) {
            NowPlayingStore.save(context, snap)
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(ComponentName(context, NowPlayingWidgetProvider::class.java))
            for (id in ids) render(context, manager, id, snap.title, snap.artist, snap.isPlaying)
        }

        /** Back to "Open RoonSage to connect": nothing plays, and the buttons have no song to act on. */
        fun clear(context: Context) {
            NowPlayingStore.clear(context)
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(ComponentName(context, NowPlayingWidgetProvider::class.java))
            val empty = context.getString(R.string.widget_empty)
            for (id in ids) render(context, manager, id, empty, "", false)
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
