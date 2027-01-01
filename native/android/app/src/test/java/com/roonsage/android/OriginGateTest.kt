package com.roonsage.android

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class OriginGateTest {
    private fun gate(): OriginGate = OriginGate().apply {
        setAllowed(listOf("http://192.168.1.10:5767", "https://mini.tail1234.ts.net"))
    }

    @Test
    fun startsUntrusted() {
        assertFalse(gate().isTrusted())
    }

    @Test
    fun trustsThePagesOfTheServerOnly() {
        val g = gate()
        g.onPageUrl("http://192.168.1.10:5767/#speelt")
        assertTrue(g.isTrusted())
        g.onPageUrl("https://mini.tail1234.ts.net/")
        assertTrue(g.isTrusted())
        g.onPageUrl("https://github.com/Georgemvp/roonsage/releases")
        assertFalse(g.isTrusted())
    }

    @Test
    fun aDifferentPortOrSchemeIsAnotherOrigin() {
        val g = gate()
        g.onPageUrl("http://192.168.1.10:8080/")
        assertFalse(g.isTrusted())
        g.onPageUrl("https://192.168.1.10:5767/")
        assertFalse(g.isTrusted())
    }

    @Test
    fun nonWebPagesAreNeverTrusted() {
        val g = gate()
        for (url in listOf("about:blank", "data:text/html,hi", "javascript:1", "file:///x", "", null)) {
            g.onPageUrl(url)
            assertFalse("$url", g.isTrusted())
        }
    }

    @Test
    fun changingTheServerDropsTheTrustUntilTheNextPage() {
        val g = gate()
        g.onPageUrl("http://192.168.1.10:5767/")
        assertTrue(g.isTrusted())
        g.setAllowed(listOf("http://10.0.0.2:5767"))
        assertFalse(g.isTrusted())
        g.onPageUrl("http://192.168.1.10:5767/")
        assertFalse(g.isTrusted())
    }

    @Test
    fun aUserInfoTrickDoesNotPass() {
        val g = gate()
        g.onPageUrl("http://192.168.1.10:5767@evil.com/")
        assertFalse(g.isTrusted())
    }
}
