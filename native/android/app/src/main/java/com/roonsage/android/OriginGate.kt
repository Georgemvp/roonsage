package com.roonsage.android

/**
 * Decides whether the page in the WebView may use the native bridge. Only pages of the
 * configured server origins may; every other page (a news link, a redirect, about:blank) gets nothing.
 *
 * The WebView client feeds it every address the page moves to; the bridge asks [isTrusted] before
 * each call. Bridge calls come in on another thread, hence the volatile fields.
 */
class OriginGate {
    @Volatile private var allowed: List<String> = emptyList()
    @Volatile private var trusted = false

    fun setAllowed(origins: List<String>) {
        allowed = origins.mapNotNull { ServerUrlResolver.originOf(it) }.distinct()
        trusted = false
    }

    fun isAllowedUrl(url: String?): Boolean {
        val origin = ServerUrlResolver.originOf(url) ?: return false
        return origin in allowed
    }

    /** Call for every main-frame address: a page start, a finished page, a history change. */
    fun onPageUrl(url: String?) {
        trusted = isAllowedUrl(url)
    }

    fun isTrusted(): Boolean = trusted
}
