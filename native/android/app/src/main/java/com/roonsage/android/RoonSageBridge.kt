package com.roonsage.android

import android.content.Context
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.webkit.JavascriptInterface
import org.json.JSONArray
import org.json.JSONObject

/** What the bridge asks of the app around it. All three may be called from any thread. */
interface BridgeHost {
    fun onNowPlaying(snapshot: NowPlayingSnapshot)
    fun onNothingPlaying()

    /** Opens the system "save as" screen for the file. False when the file is refused. */
    fun saveFile(file: SaveFileRequest): Boolean
    fun openExternal(url: String)
    fun changeServer()
}

/**
 * Exposed as `window.RoonSageAndroid` inside the WebView (the contract lives in docs/MOBILE_RELEASE.md
 * and js/native-bridge.js): haptic, syncNowPlaying, storeToken, getToken, openExternal, changeServer,
 * discoverServers, getPlatformInfo, clearNowPlaying, saveFile.
 *
 * Android gives a JavaScript interface to every page and frame, so each method first asks the
 * [OriginGate]. A page that is not the RoonSage server gets empty answers and nothing happens.
 */
class RoonSageBridge(
    private val context: Context,
    private val store: SecureStore,
    private val discovery: ServerDiscovery,
    private val gate: OriginGate,
    private val host: BridgeHost
) {
    @JavascriptInterface
    fun haptic(style: String?) {
        if (!gate.isTrusted()) return
        val ms = if (style == "heavy") 22L else if (style == "medium") 14L else 8L
        val vibrator = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            (context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager).defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            context.getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
        }
        vibrator.vibrate(VibrationEffect.createOneShot(ms, VibrationEffect.DEFAULT_AMPLITUDE))
    }

    /** Payload: {title, artist, zoneId, zoneName, isPlaying, ratingKey}. */
    @JavascriptInterface
    fun syncNowPlaying(jsonPayload: String?) {
        if (!gate.isTrusted() || jsonPayload == null) return
        runCatching {
            val obj = JSONObject(jsonPayload)
            val snap = NowPlayingSnapshot.of(
                title = obj.optString("title", ""),
                artist = obj.optString("artist", ""),
                zoneId = obj.optString("zoneId", ""),
                zoneName = obj.optString("zoneName", ""),
                isPlaying = obj.optBoolean("isPlaying", false),
                ratingKey = obj.optString("ratingKey", "")
            ) ?: return
            host.onNowPlaying(snap)
        }
    }

    /** The page says nothing plays in the zone any more: drop the lock screen, the notification and the widget. */
    @JavascriptInterface
    fun clearNowPlaying() {
        if (!gate.isTrusted()) return
        host.onNothingPlaying()
    }

    /** A blob download does nothing in a WebView, so the page hands over the bytes. True when the save screen opened. */
    @JavascriptInterface
    fun saveFile(name: String?, mime: String?, base64: String?): Boolean {
        if (!gate.isTrusted()) return false
        val file = SaveFileRequest.of(name, mime, base64) ?: return false
        return host.saveFile(file)
    }

    @JavascriptInterface
    fun discoverServers(): String {
        if (!gate.isTrusted()) return "[]"
        val arr = JSONArray()
        for (srv in discovery.snapshot()) {
            arr.put(JSONObject().put("name", srv.name).put("url", srv.url))
        }
        return arr.toString()
    }

    /** The page calls this whenever it accepts or saves a device token, and with an empty string when it drops it. */
    @JavascriptInterface
    fun storeToken(token: String?) {
        if (!gate.isTrusted()) return
        store.deviceToken = token.orEmpty().take(MAX_TOKEN)
    }

    @JavascriptInterface
    fun getToken(): String {
        if (!gate.isTrusted()) return ""
        return store.deviceToken
    }

    /** Only http and https, and only from the server's own page. */
    @JavascriptInterface
    fun openExternal(url: String?) {
        if (!gate.isTrusted() || !ServerUrlResolver.isWebUrl(url)) return
        host.openExternal(url.orEmpty())
    }

    @JavascriptInterface
    fun changeServer() {
        if (!gate.isTrusted()) return
        host.changeServer()
    }

    @JavascriptInterface
    fun getPlatformInfo(): String {
        if (!gate.isTrusted()) return "{}"
        return JSONObject()
            .put("platform", "android")
            .put("shell", "RoonSageAndroid")
            .put("version", BuildConfig.VERSION_NAME)
            .put("sdk", Build.VERSION.SDK_INT)
            .toString()
    }

    private companion object {
        const val MAX_TOKEN = 4096
    }
}
