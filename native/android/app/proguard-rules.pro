# Keep JS bridge methods exposed to WebView
-keepclassmembers class com.roonsage.android.RoonSageBridge {
    @android.webkit.JavascriptInterface <methods>;
}
