package com.roonsage.android

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.widget.Toast
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors

/**
 * Sends play, pause, next and previous to the RoonSage server for the lock screen, a headset
 * and the widget. One place, so all three send the same thing: the action, the zone id and the
 * device token.
 *
 * The log gets the action and the HTTP status only, never an address or the token.
 */
object RoonControl {
    private const val TAG = "RoonControl"
    private val worker = Executors.newSingleThreadExecutor()

    /** Runs in the background, in order. [onDone] is called on the worker thread when the request is over. */
    fun sendInBackground(context: Context, action: String, onDone: () -> Unit = {}) {
        val appContext = context.applicationContext
        try {
            worker.execute {
                var ok = false
                try {
                    ok = send(appContext, action)
                } catch (e: Exception) {
                    Log.w(TAG, "$action failed: ${e.javaClass.simpleName}")
                } finally {
                    if (!ok) {
                        Handler(Looper.getMainLooper()).post {
                            Toast.makeText(appContext, R.string.control_failed, Toast.LENGTH_SHORT).show()
                        }
                    }
                    onDone()
                }
            }
        } catch (_: Exception) {
            onDone()
        }
    }

    /** Blocking; never call it on the main thread. True when the server accepted the command. */
    fun send(context: Context, action: String): Boolean {
        val store = SecureStore(context)
        val snap = NowPlayingStore.load(context)
        val body = ControlRequest.body(action, snap?.zoneId)
        if (body == null) {
            Log.w(TAG, "$action not sent: no zone known yet (open RoonSage once)")
            return false
        }
        val token = store.deviceToken
        for (origin in ControlRequest.origins(store.activeOrigin, store.primaryOrigin, store.fallbackOrigin)) {
            val url = ControlRequest.url(origin) ?: continue
            val code = try {
                post(url, token, body)
            } catch (_: IOException) {
                continue // this address did not answer, try the next one
            }
            if (code in 200..299) return true
            Log.w(TAG, "$action rejected: HTTP $code")
            return false // the server answered, another address will not change that
        }
        Log.w(TAG, "$action not sent: no server address answered")
        return false
    }

    /**
     * Blocking; never call it on the main thread. The body of `GET /api/roon/now`, or null when no
     * saved address answered (the caller keeps what it shows and tries again later).
     */
    fun fetchNow(context: Context): String? {
        val store = SecureStore(context)
        val token = store.deviceToken
        for (origin in ControlRequest.origins(store.activeOrigin, store.primaryOrigin, store.fallbackOrigin)) {
            val url = ControlRequest.nowUrl(origin) ?: continue
            try {
                val conn = URL(url).openConnection() as HttpURLConnection
                try {
                    conn.requestMethod = "GET"
                    conn.connectTimeout = 4000
                    conn.readTimeout = 5000
                    conn.instanceFollowRedirects = false // a redirect would carry the token elsewhere
                    if (token.isNotEmpty()) conn.setRequestProperty("X-RoonSage-Token", token)
                    if (conn.responseCode !in 200..299) return null
                    return conn.inputStream.use { it.readBytes().toString(Charsets.UTF_8) }
                } finally {
                    conn.disconnect()
                }
            } catch (_: IOException) {
                continue
            }
        }
        return null
    }

    private fun post(url: String, token: String, body: String): Int {
        val conn = URL(url).openConnection() as HttpURLConnection
        try {
            conn.requestMethod = "POST"
            conn.connectTimeout = 4000
            conn.readTimeout = 5000
            conn.doOutput = true
            // A redirect would send the token to wherever it points.
            conn.instanceFollowRedirects = false
            conn.setRequestProperty("Content-Type", "application/json")
            if (token.isNotEmpty()) conn.setRequestProperty("X-RoonSage-Token", token)
            conn.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            return conn.responseCode
        } finally {
            conn.disconnect()
        }
    }
}
