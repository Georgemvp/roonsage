package com.roonsage.android

import android.Manifest
import android.annotation.SuppressLint
import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.view.View
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import androidx.activity.OnBackPressedCallback
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.ContextCompat
import androidx.lifecycle.lifecycleScope
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.google.common.util.concurrent.ListenableFuture
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.ByteArrayInputStream
import java.net.HttpURLConnection
import java.net.URL

/**
 * The shell around the RoonSage web page. Rules it keeps:
 * - only the saved server addresses load in the WebView; any other link opens in the browser;
 * - the native bridge answers only while the page is one of those server addresses ([OriginGate]);
 * - plain http only goes to private, Tailscale and .local hosts ([ServerUrlResolver.isAcceptableServer]).
 */
class MainActivity : AppCompatActivity() {
    private lateinit var store: SecureStore
    private lateinit var discovery: ServerDiscovery
    private lateinit var webView: WebView
    private lateinit var pickerOverlay: LinearLayout
    private lateinit var errorOverlay: LinearLayout
    private lateinit var discoveredBox: LinearLayout
    private lateinit var primaryInput: EditText
    private lateinit var fallbackInput: EditText
    private lateinit var pickerError: TextView
    private lateinit var pickerCancel: Button
    private val gate = OriginGate()

    /** True from a failed page load until the next page starts, so a finished page does not hide the error. */
    private var loadFailed = false
    private var mediaController: ListenableFuture<MediaController>? = null

    private val notificationPermission =
        registerForActivityResult(ActivityResultContracts.RequestPermission()) { /* the lock screen controls simply stay off when refused */ }

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_main)

        store = SecureStore(this)
        discovery = ServerDiscovery(this)
        webView = findViewById(R.id.webview)
        pickerOverlay = findViewById(R.id.server_picker_overlay)
        errorOverlay = findViewById(R.id.error_overlay)
        discoveredBox = findViewById(R.id.discovered_servers)
        primaryInput = findViewById(R.id.input_primary_url)
        fallbackInput = findViewById(R.id.input_fallback_url)
        pickerError = findViewById(R.id.picker_error)
        pickerCancel = findViewById(R.id.btn_picker_cancel)

        with(webView.settings) {
            javaScriptEnabled = true
            domStorageEnabled = true
            mediaPlaybackRequiresUserGesture = false
            cacheMode = WebSettings.LOAD_DEFAULT
            allowFileAccess = false
            allowContentAccess = false
            setSupportMultipleWindows(false)
            userAgentString = "$userAgentString RoonSageAndroid/${BuildConfig.VERSION_NAME}"
        }

        webView.addJavascriptInterface(RoonSageBridge(this, store, discovery, gate, bridgeHost), "RoonSageAndroid")
        webView.webViewClient = shellClient

        findViewById<Button>(R.id.btn_connect).setOnClickListener { connectFromInputs() }
        pickerCancel.setOnClickListener { hidePicker() }
        findViewById<Button>(R.id.btn_retry).setOnClickListener { loadWithFallback() }
        findViewById<Button>(R.id.btn_change_server).setOnClickListener { showPicker() }

        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                when {
                    pickerOverlay.visibility == View.VISIBLE && hasSavedServer() -> hidePicker()
                    errorOverlay.visibility == View.VISIBLE -> finish()
                    webView.canGoBack() -> webView.goBack()
                    else -> finish()
                }
            }
        })

        if (hasSavedServer()) {
            pickerOverlay.visibility = View.GONE
            loadWithFallback()
        } else {
            showPicker()
        }
    }

    // --- what the page may ask of the app ---------------------------------------------------

    private val bridgeHost = object : BridgeHost {
        override fun onNowPlaying(snapshot: NowPlayingSnapshot) {
            NowPlayingWidgetProvider.update(applicationContext, snapshot)
            PlaybackService.updateNowPlaying(snapshot)
            runOnUiThread {
                connectMediaSession()
                askNotificationPermissionOnce()
            }
        }

        override fun openExternal(url: String) {
            runOnUiThread { openInBrowser(url) }
        }

        override fun changeServer() {
            runOnUiThread { showPicker() }
        }
    }

    // --- the WebView client ---------------------------------------------------------------

    private val shellClient = object : WebViewClient() {
        override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean {
            val req = request ?: return true
            val url = req.url.toString()
            if (gate.isAllowedUrl(url)) return false
            // Another site: the browser opens it, never this WebView with the bridge in it.
            if (req.isForMainFrame && req.hasGesture()) openInBrowser(url)
            return true
        }

        override fun shouldInterceptRequest(view: WebView?, request: WebResourceRequest?): WebResourceResponse? {
            val req = request ?: return null
            if (!ServerUrlResolver.isBlockedCleartext(req.url.toString())) return null
            if (req.isForMainFrame) view?.post { showError() }
            return WebResourceResponse("text/plain", "utf-8", 403, "Blocked", emptyMap(), ByteArrayInputStream(ByteArray(0)))
        }

        override fun onPageStarted(view: WebView?, url: String?, favicon: Bitmap?) {
            loadFailed = false
            gate.onPageUrl(url)
        }

        override fun doUpdateVisitedHistory(view: WebView?, url: String?, isReload: Boolean) {
            gate.onPageUrl(url)
        }

        override fun onPageFinished(view: WebView?, url: String?) {
            gate.onPageUrl(url)
        }

        override fun onReceivedError(view: WebView?, request: WebResourceRequest?, error: WebResourceError?) {
            if (request?.isForMainFrame == true) {
                loadFailed = true
                showError()
            }
        }

        override fun onReceivedHttpError(view: WebView?, request: WebResourceRequest?, errorResponse: WebResourceResponse?) {
            if (request?.isForMainFrame == true && (errorResponse?.statusCode ?: 0) >= 500) {
                loadFailed = true
                showError()
            }
        }
    }

    // --- choosing a server ----------------------------------------------------------------

    private fun hasSavedServer(): Boolean =
        ServerUrlResolver.isAcceptableServer(ServerUrlResolver.normalizeOrigin(store.primaryOrigin))

    private fun connectFromInputs() {
        val primary = ServerUrlResolver.normalizeOrigin(primaryInput.text?.toString()) ?: return
        val fallback = ServerUrlResolver.normalizeOrigin(fallbackInput.text?.toString()).orEmpty()
        val fallbackOk = fallback.isEmpty() || ServerUrlResolver.isAcceptableServer(fallback)
        if (!ServerUrlResolver.isAcceptableServer(primary) || !fallbackOk) {
            pickerError.setText(R.string.picker_error_cleartext)
            pickerError.visibility = View.VISIBLE
            return
        }
        saveServer(primary, fallback)
        hidePicker()
        loadWithFallback()
    }

    /** A token belongs to one server: a different server starts without the old one's token. */
    private fun saveServer(primary: String, fallback: String) {
        if (ServerUrlResolver.originOf(primary) != ServerUrlResolver.originOf(store.primaryOrigin)) {
            store.deviceToken = ""
            store.activeOrigin = ""
        }
        store.primaryOrigin = primary
        store.fallbackOrigin = fallback
    }

    private fun showPicker() {
        errorOverlay.visibility = View.GONE
        pickerOverlay.visibility = View.VISIBLE
        pickerCancel.visibility = if (hasSavedServer()) View.VISIBLE else View.GONE
        pickerError.visibility = View.GONE
        primaryInput.setText(store.primaryOrigin)
        fallbackInput.setText(store.fallbackOrigin)
        if (store.primaryOrigin.isNotEmpty() && !hasSavedServer()) {
            // An address saved by an older version that this version no longer reaches over plain http.
            pickerError.setText(R.string.picker_error_cleartext)
            pickerError.visibility = View.VISIBLE
        }
        discovery.start { list ->
            runOnUiThread {
                discoveredBox.removeAllViews()
                if (list.isEmpty()) {
                    discoveredBox.addView(TextView(this).apply { text = getString(R.string.picker_scanning) })
                } else {
                    for (srv in list) {
                        discoveredBox.addView(Button(this).apply {
                            text = "${srv.name} (${srv.url})"
                            setOnClickListener {
                                saveServer(srv.url, "")
                                hidePicker()
                                loadWithFallback()
                            }
                        })
                    }
                }
            }
        }
    }

    private fun hidePicker() {
        pickerOverlay.visibility = View.GONE
        discovery.stop()
        if (loadFailed) showError()
    }

    // --- loading ----------------------------------------------------------------------------

    private fun showError() {
        pickerOverlay.visibility = View.GONE
        errorOverlay.visibility = View.VISIBLE
    }

    private fun loadWithFallback() {
        val candidates = ServerUrlResolver.candidateOrigins(store.primaryOrigin, store.fallbackOrigin)
            .filter { ServerUrlResolver.isAcceptableServer(it) }
        if (candidates.isEmpty()) {
            showPicker()
            return
        }
        gate.setAllowed(candidates)
        errorOverlay.visibility = View.GONE
        loadFailed = false
        lifecycleScope.launch(Dispatchers.IO) {
            val chosen = candidates.firstOrNull { isHealthy(it) }
            withContext(Dispatchers.Main) {
                if (chosen == null) {
                    loadFailed = true
                    showError()
                } else {
                    store.activeOrigin = chosen
                    webView.loadUrl(chosen)
                }
            }
        }
    }

    private fun isHealthy(origin: String): Boolean {
        return runCatching {
            val conn = (URL("$origin/api/livez").openConnection() as HttpURLConnection).apply {
                connectTimeout = 2500
                readTimeout = 2500
                requestMethod = "GET"
                instanceFollowRedirects = false
            }
            val code = conn.responseCode
            conn.disconnect()
            code in 200..299
        }.getOrDefault(false)
    }

    // --- other apps and the lock screen -----------------------------------------------------

    private fun openInBrowser(url: String) {
        if (!ServerUrlResolver.isWebUrl(url)) return
        try {
            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE))
        } catch (_: ActivityNotFoundException) {
            // No browser installed: nothing to open.
        }
    }

    /** Connecting a controller is what starts [PlaybackService], so the lock screen shows the song. */
    private fun connectMediaSession() {
        if (mediaController != null) return
        runCatching {
            val token = SessionToken(this, ComponentName(this, PlaybackService::class.java))
            mediaController = MediaController.Builder(this, token).buildAsync()
        }
    }

    private fun askNotificationPermissionOnce() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val granted = ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        if (granted || store.askedNotificationPermission) return
        store.askedNotificationPermission = true
        notificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
    }

    override fun onDestroy() {
        discovery.stop()
        mediaController?.let { MediaController.releaseFuture(it) }
        mediaController = null
        super.onDestroy()
    }
}
