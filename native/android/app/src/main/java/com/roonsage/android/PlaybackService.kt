package com.roonsage.android

import androidx.media3.common.ForwardingPlayer
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.SimpleBasePlayer
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import java.net.HttpURLConnection
import java.net.URL

/**
 * Media3 MediaSessionService surfacing RoonSage transport controls to the Lock Screen,
 * Bluetooth headsets, and Android Auto by relaying commands to `/api/roon/control`.
 */
class PlaybackService : MediaSessionService() {
    private var mediaSession: MediaSession? = null
    private val scope = CoroutineScope(Dispatchers.IO)

    override fun onCreate() {
        super.onCreate()
        val store = SecureStore(this)
        val remotePlayer = object : SimpleBasePlayer(mainLooper) {
            override fun getState(): State = State.Builder()
                .setAvailableCommands(
                    Player.Commands.Builder()
                        .add(Player.COMMAND_PLAY_PAUSE)
                        .add(Player.COMMAND_SEEK_TO_NEXT)
                        .add(Player.COMMAND_SEEK_TO_PREVIOUS)
                        .build()
                )
                .setPlayWhenReady(currentIsPlaying, Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST)
                .setPlaybackState(if (currentTitle.isEmpty()) Player.STATE_IDLE else Player.STATE_READY)
                .setPlaylist(
                    if (currentTitle.isEmpty()) emptyList() else listOf(
                        MediaItemData.Builder("now")
                            .setMediaItem(
                                MediaItem.Builder()
                                    .setMediaId("now")
                                    .setMediaMetadata(
                                        MediaMetadata.Builder()
                                            .setTitle(currentTitle)
                                            .setArtist(currentArtist)
                                            .setStation(currentZone)
                                            .build()
                                    )
                                    .build()
                            )
                            .build()
                    )
                )
                .build()

            override fun handleSetPlayWhenReady(playWhenReady: Boolean): ListenableFuture<*> {
                currentIsPlaying = playWhenReady
                sendControl(store, "playpause")
                return Futures.immediateVoidFuture()
            }

            override fun handleSeek(
                mediaItemIndex: Int,
                positionMs: Long,
                seekCommand: Int
            ): ListenableFuture<*> {
                when (seekCommand) {
                    Player.COMMAND_SEEK_TO_NEXT, Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM -> sendControl(store, "next")
                    Player.COMMAND_SEEK_TO_PREVIOUS, Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM -> sendControl(store, "previous")
                }
                return Futures.immediateVoidFuture()
            }
        }
        mediaSession = MediaSession.Builder(this, ForwardingPlayer(remotePlayer)).build()
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? = mediaSession

    override fun onDestroy() {
        mediaSession?.run {
            player.release()
            release()
        }
        mediaSession = null
        super.onDestroy()
    }

    private fun sendControl(store: SecureStore, action: String) {
        val origin = ServerUrlResolver.normalizeOrigin(store.primaryOrigin) ?: return
        val token = store.deviceToken
        scope.launch {
            runCatching {
                val conn = (URL("$origin/api/roon/control").openConnection() as HttpURLConnection).apply {
                    requestMethod = "POST"
                    connectTimeout = 5000
                    readTimeout = 5000
                    doOutput = true
                    setRequestProperty("Content-Type", "application/json")
                    if (token.isNotEmpty()) setRequestProperty("X-RoonSage-Token", token)
                }
                conn.outputStream.use { it.write("""{"action":"$action"}""".toByteArray()) }
                conn.responseCode
                conn.disconnect()
            }
        }
    }

    companion object {
        @Volatile var currentTitle: String = ""
        @Volatile var currentArtist: String = ""
        @Volatile var currentZone: String = ""
        @Volatile var currentIsPlaying: Boolean = false

        fun updateNowPlaying(title: String, artist: String, zone: String, isPlaying: Boolean) {
            currentTitle = title
            currentArtist = artist
            currentZone = zone
            currentIsPlaying = isPlaying
        }
    }
}
