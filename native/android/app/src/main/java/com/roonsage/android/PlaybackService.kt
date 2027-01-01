package com.roonsage.android

import android.os.Handler
import android.os.Looper
import androidx.media3.common.ForwardingPlayer
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.SimpleBasePlayer
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * Media3 MediaSessionService that puts RoonSage's transport controls on the lock screen, in the
 * notification and on Bluetooth headsets. Nothing plays on this phone: the player below only
 * mirrors the song the web page reported, and every press is sent to the server by [RoonControl].
 *
 * The service is started when [MainActivity] connects a MediaController after the first
 * now-playing report. The page reports again on each change, which calls [updateNowPlaying].
 */
class PlaybackService : MediaSessionService() {
    private var mediaSession: MediaSession? = null
    private var remote: RemotePlayer? = null

    // The page cannot report while the app is in the background, so the service asks the server itself.
    // Everything below runs on this one thread, so the policy needs no lock.
    private val follower = Executors.newSingleThreadScheduledExecutor()
    private val policy = FollowPolicy()
    private var followScheduled = false

    override fun onCreate() {
        super.onCreate()
        val player = RemotePlayer(applicationContext, mainLooper)
        remote = player
        mediaSession = MediaSession.Builder(this, SkipPlayer(player)).build()
        instance = this
        ensureFollowing()
    }

    /** Starts the follow loop when it is not running. It stops by itself when nothing is shown. */
    private fun ensureFollowing() {
        try {
            follower.execute {
                if (followScheduled || current == null) return@execute
                followScheduled = true
                follower.schedule({ followOnce() }, FollowPolicy.PLAYING_MS, TimeUnit.MILLISECONDS)
            }
        } catch (_: Exception) {
            // The service is shutting down.
        }
    }

    private fun followOnce() {
        followScheduled = false
        val shown = current ?: return // nothing shown: no requests until the page reports a song again
        val now = System.currentTimeMillis()
        if (policy.shouldAsk(now, lastPageReportMs)) {
            val body = RoonControl.fetchNow(applicationContext)
            if (body == null) {
                policy.onFailure()
            } else {
                when (val action = policy.onResult(NowPlayingParser.parse(body, shown.zoneId))) {
                    is FollowPolicy.Action.Show -> if (action.snapshot != current) {
                        current = action.snapshot
                        NowPlayingWidgetProvider.update(applicationContext, action.snapshot)
                        mainHandler.post { refresh() }
                    }
                    FollowPolicy.Action.Clear -> {
                        current = null
                        NowPlayingWidgetProvider.clear(applicationContext)
                        mainHandler.post { refresh() }
                    }
                    FollowPolicy.Action.Keep -> Unit
                }
            }
        }
        val next = current ?: return
        followScheduled = true
        follower.schedule({ followOnce() }, policy.delayMs(next.isPlaying), TimeUnit.MILLISECONDS)
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? = mediaSession

    override fun onDestroy() {
        if (instance === this) instance = null
        mediaSession?.run {
            player.release()
            release()
        }
        mediaSession = null
        remote = null
        follower.shutdownNow()
        super.onDestroy()
    }

    private fun refresh() {
        remote?.refresh()
    }

    /** The song as the session shows it. State changes are read on the main thread. */
    private class RemotePlayer(
        private val context: android.content.Context,
        looper: Looper
    ) : SimpleBasePlayer(looper) {

        override fun getState(): SimpleBasePlayer.State {
            val snap = current
            val builder = SimpleBasePlayer.State.Builder().setAvailableCommands(COMMANDS)
            if (snap == null) return builder.setPlaybackState(Player.STATE_IDLE).build()
            val item = SimpleBasePlayer.MediaItemData.Builder("now-${snap.ratingKey.ifEmpty { snap.title }}")
                .setMediaItem(
                    MediaItem.Builder()
                        .setMediaId("now")
                        .setMediaMetadata(
                            MediaMetadata.Builder()
                                .setTitle(snap.title)
                                .setArtist(snap.artist)
                                .setStation(snap.zoneName)
                                .build()
                        )
                        .build()
                )
                .build()
            return builder
                .setPlayWhenReady(snap.isPlaying, Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST)
                .setPlaybackState(Player.STATE_READY)
                .setPlaylist(listOf(item))
                .build()
        }

        fun refresh() {
            invalidateState()
        }

        fun command(action: String) {
            RoonControl.sendInBackground(context, action)
        }

        override fun handleSetPlayWhenReady(playWhenReady: Boolean): ListenableFuture<*> {
            // Show the new state at once; the page's next report confirms or corrects it.
            current = current?.copy(isPlaying = playWhenReady)
            command(if (playWhenReady) "play" else "pause")
            return Futures.immediateVoidFuture()
        }

        override fun handleSeek(mediaItemIndex: Int, positionMs: Long, seekCommand: Int): ListenableFuture<*> {
            when (seekCommand) {
                Player.COMMAND_SEEK_TO_NEXT, Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM -> command("next")
                Player.COMMAND_SEEK_TO_PREVIOUS, Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM -> command("previous")
            }
            return Futures.immediateVoidFuture()
        }
    }

    /**
     * With one song in the list the base player thinks there is no next or previous song and would
     * ignore the buttons, so next and previous go straight to the server.
     */
    private class SkipPlayer(private val remote: RemotePlayer) : ForwardingPlayer(remote) {
        override fun seekToNext() = remote.command("next")
        override fun seekToNextMediaItem() = remote.command("next")
        override fun seekToPrevious() = remote.command("previous")
        override fun seekToPreviousMediaItem() = remote.command("previous")
    }

    companion object {
        // The metadata commands are what lets the notification and lock screen read the title and artist.
        private val COMMANDS: Player.Commands = Player.Commands.Builder()
            .add(Player.COMMAND_PLAY_PAUSE)
            .add(Player.COMMAND_SEEK_TO_NEXT)
            .add(Player.COMMAND_SEEK_TO_PREVIOUS)
            .add(Player.COMMAND_GET_CURRENT_MEDIA_ITEM)
            .add(Player.COMMAND_GET_TIMELINE)
            .add(Player.COMMAND_GET_METADATA)
            .build()

        @Volatile private var current: NowPlayingSnapshot? = null
        @Volatile private var lastPageReportMs = 0L
        @Volatile private var instance: PlaybackService? = null
        private val mainHandler = Handler(Looper.getMainLooper())

        /** Called from any thread; the session's state is refreshed on the main thread. */
        fun updateNowPlaying(snapshot: NowPlayingSnapshot) {
            current = snapshot
            lastPageReportMs = System.currentTimeMillis()
            mainHandler.post { instance?.refresh(); instance?.ensureFollowing() }
        }

        /** The page says nothing plays any more: the session and its notification go away. */
        fun clearNowPlaying() {
            current = null
            mainHandler.post { instance?.refresh() }
        }
    }
}
