package com.roonsage.android

import android.content.Context
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.webkit.JavascriptInterface
import org.json.JSONArray
import org.json.JSONObject

/** Exposed as `window.RoonSageAndroid` inside the WebView. */
class RoonSageBridge(
    private val context: Context,
    private val store: SecureStore,
    private val discovery: ServerDiscovery,
    private val onNowPlaying: (title: String, artist: String, zone: String, isPlaying: Boolean) -> Unit
) {
    @JavascriptInterface
    fun haptic(style: String) {
        val ms = if (style == "heavy") 22L else if (style == "medium") 14L else 8L
        val vibrator = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            (context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager).defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            context.getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
        }
        vibrator.vibrate(VibrationEffect.createOneShot(ms, VibrationEffect.DEFAULT_AMPLITUDE))
    }

    @JavascriptInterface
    fun syncNowPlaying(jsonPayload: String) {
        runCatching {
            val obj = JSONObject(jsonPayload)
            val title = obj.optString("title", "")
            if (title.isEmpty()) return
            val artist = obj.optString("artist", "")
            val zone = obj.optString("zoneName", "Roon")
            val isPlaying = obj.optBoolean("isPlaying", false)
            onNowPlaying(title, artist, zone, isPlaying)
            NowPlayingWidgetProvider.update(context, title, artist, zone, isPlaying)
        }
    }

    @JavascriptInterface
    fun discoverServers(): String {
        val arr = JSONArray()
        for (srv in discovery.snapshot()) {
            arr.put(JSONObject().put("name", srv.name).put("url", srv.url))
        }
        return arr.toString()
    }

    @JavascriptInterface
    fun storeToken(token: String) {
        store.deviceToken = token
    }

    @JavascriptInterface
    fun getToken(): String = store.deviceToken

    @JavascriptInterface
    fun getPlatformInfo(): String {
        return JSONObject()
            .put("platform", "android")
            .put("sdk", Build.VERSION.SDK_INT)
            .toString()
    }
}
