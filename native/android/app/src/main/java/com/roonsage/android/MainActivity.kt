package com.roonsage.android

import android.annotation.SuppressLint
import android.os.Bundle
import android.view.View
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import androidx.activity.OnBackPressedCallback
import androidx.appcompat.app.AppCompatActivity
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.net.HttpURLConnection
import java.net.URL

class MainActivity : AppCompatActivity() {
    private lateinit var store: SecureStore
    private lateinit var discovery: ServerDiscovery
    private lateinit var webView: WebView
    private lateinit var pickerOverlay: LinearLayout
    private lateinit var discoveredBox: LinearLayout
    private lateinit var primaryInput: EditText
    private lateinit var fallbackInput: EditText

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_main)

        store = SecureStore(this)
        discovery = ServerDiscovery(this)
        webView = findViewById(R.id.webview)
        pickerOverlay = findViewById(R.id.server_picker_overlay)
        discoveredBox = findViewById(R.id.discovered_servers)
        primaryInput = findViewById(R.id.input_primary_url)
        fallbackInput = findViewById(R.id.input_fallback_url)

        with(webView.settings) {
            javaScriptEnabled = true
            domStorageEnabled = true
            mediaPlaybackRequiresUserGesture = false
            cacheMode = WebSettings.LOAD_DEFAULT
            userAgentString = "$userAgentString RoonSageAndroid/1.0"
        }

        webView.addJavascriptInterface(
            RoonSageBridge(this, store, discovery) { title, artist, zone, isPlaying ->
                PlaybackService.updateNowPlaying(title, artist, zone, isPlaying)
            },
            "RoonSageAndroid"
        )
        webView.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean {
                return false
            }
        }

        findViewById<Button>(R.id.btn_connect).setOnClickListener {
            val primary = ServerUrlResolver.normalizeOrigin(primaryInput.text?.toString()) ?: return@setOnClickListener
            val fallback = ServerUrlResolver.normalizeOrigin(fallbackInput.text?.toString()).orEmpty()
            store.primaryOrigin = primary
            store.fallbackOrigin = fallback
            pickerOverlay.visibility = View.GONE
            discovery.stop()
            loadWithFallback()
        }

        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                if (webView.canGoBack()) webView.goBack() else finish()
            }
        })

        val saved = ServerUrlResolver.normalizeOrigin(store.primaryOrigin)
        if (saved != null) {
            pickerOverlay.visibility = View.GONE
            loadWithFallback()
        } else {
            showPicker()
        }
    }

    private fun showPicker() {
        pickerOverlay.visibility = View.VISIBLE
        primaryInput.setText(store.primaryOrigin)
        fallbackInput.setText(store.fallbackOrigin)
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
                                store.primaryOrigin = srv.url
                                pickerOverlay.visibility = View.GONE
                                discovery.stop()
                                loadWithFallback()
                            }
                        })
                    }
                }
            }
        }
    }

    private fun loadWithFallback() {
        val candidates = ServerUrlResolver.candidateOrigins(store.primaryOrigin, store.fallbackOrigin)
        if (candidates.isEmpty()) { showPicker(); return }
        CoroutineScope(Dispatchers.IO).launch {
            val chosen = candidates.firstOrNull { isHealthy(it) } ?: candidates.first()
            withContext(Dispatchers.Main) {
                webView.loadUrl(chosen)
            }
        }
    }

    private fun isHealthy(origin: String): Boolean {
        return runCatching {
            val conn = (URL("$origin/api/livez").openConnection() as HttpURLConnection).apply {
                connectTimeout = 2500
                readTimeout = 2500
                requestMethod = "GET"
            }
            val code = conn.responseCode
            conn.disconnect()
            code in 200..299
        }.getOrDefault(false)
    }

    override fun onDestroy() {
        discovery.stop()
        super.onDestroy()
    }
}
