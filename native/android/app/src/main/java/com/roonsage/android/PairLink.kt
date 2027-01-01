package com.roonsage.android

/**
 * The link the server prints and shows as a QR code: `http://<address>:5767/#pair=<ticket>`. A phone camera opens it
 * in the browser, so the app accepts the same link pasted into its server field: the address is saved and the
 * page loads with the ticket, which is how the page pairs this device. Pure, unit-tested.
 */
object PairLink {
    data class Parsed(val origin: String, val ticket: String)

    private val TICKET = Regex("^[A-Za-z0-9_.~-]{4,256}$")

    fun parse(raw: String?): Parsed? {
        val text = raw?.trim().orEmpty()
        val marker = text.indexOf("#pair=")
        if (marker <= 0) return null
        val ticket = text.substring(marker + "#pair=".length)
        if (!TICKET.matches(ticket)) return null
        val origin = ServerUrlResolver.normalizeOrigin(text.substring(0, marker)) ?: return null
        return Parsed(origin, ticket)
    }

    /** The address to load: the server with the ticket in the part after `#`, which the server never sees. */
    fun loadUrl(link: Parsed): String = "${link.origin}/#pair=${link.ticket}"
}

/** Stops a page whose renderer keeps dying from being reloaded forever. */
class CrashLoopGuard(private val maxCrashes: Int = 2, private val windowMs: Long = 60_000L) {
    private val times = ArrayDeque<Long>()

    /** True when the page may be loaded again, false when it crashed too often lately. */
    fun allowReload(nowMs: Long): Boolean {
        while (times.isNotEmpty() && nowMs - times.first() > windowMs) times.removeFirst()
        times.addLast(nowMs)
        return times.size <= maxCrashes
    }
}
