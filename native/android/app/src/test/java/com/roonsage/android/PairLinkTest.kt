package com.roonsage.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PairLinkTest {
    @Test
    fun theLinkTheServerPrintsIsUnderstood() {
        val link = PairLink.parse(" http://192.168.1.5:5767/#pair=AbC123_-xyz ")!!
        assertEquals("http://192.168.1.5:5767", link.origin)
        assertEquals("AbC123_-xyz", link.ticket)
        assertEquals("http://192.168.1.5:5767/#pair=AbC123_-xyz", PairLink.loadUrl(link))
    }

    @Test
    fun anAddressWithoutATicketIsNotALink() {
        assertNull(PairLink.parse("http://192.168.1.5:5767"))
        assertNull(PairLink.parse(""))
        assertNull(PairLink.parse(null))
        assertNull(PairLink.parse("#pair=abcdef"))
    }

    @Test
    fun oddTicketsAreRefused() {
        assertNull(PairLink.parse("http://192.168.1.5:5767/#pair=ab"))
        assertNull(PairLink.parse("http://192.168.1.5:5767/#pair=abc def"))
        assertNull(PairLink.parse("http://192.168.1.5:5767/#pair=<script>"))
    }

    @Test
    fun aPublicHttpLinkParsesButIsNotAnAcceptableServer() {
        val link = PairLink.parse("http://example.com/#pair=abcdef")!!
        assertFalse(ServerUrlResolver.isAcceptableServer(link.origin))
    }

    @Test
    fun aCrashingPageIsReloadedTwiceThenStopped() {
        val guard = CrashLoopGuard(maxCrashes = 2, windowMs = 60_000)
        assertTrue(guard.allowReload(1_000))
        assertTrue(guard.allowReload(2_000))
        assertFalse(guard.allowReload(3_000))
        assertTrue(guard.allowReload(100_000))
    }
}
