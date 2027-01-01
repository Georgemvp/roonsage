package com.roonsage.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ServerUrlResolverTest {
    @Test
    fun normalizesBareHostAndTrailingSlash() {
        assertEquals("http://192.168.1.10:5767", ServerUrlResolver.normalizeOrigin("192.168.1.10:5767/"))
        assertEquals("https://music.example.ts.net", ServerUrlResolver.normalizeOrigin("https://music.example.ts.net/"))
        assertNull(ServerUrlResolver.normalizeOrigin("javascript:alert(1)"))
        assertNull(ServerUrlResolver.normalizeOrigin(""))
    }

    @Test
    fun detectsPrivateAndTailnetHosts() {
        assertTrue(ServerUrlResolver.isPrivateOrTailnetHost("http://192.168.1.20:5767"))
        assertTrue(ServerUrlResolver.isPrivateOrTailnetHost("http://100.96.1.2:5767"))
        assertTrue(ServerUrlResolver.isPrivateOrTailnetHost("http://mini.local:5767"))
        assertFalse(ServerUrlResolver.isPrivateOrTailnetHost("https://public.example.com"))
    }

    @Test
    fun deduplicatesCandidates() {
        assertEquals(
            listOf("http://192.168.1.20:5767", "https://mini.ts.net"),
            ServerUrlResolver.candidateOrigins("192.168.1.20:5767", "https://mini.ts.net")
        )
        assertEquals(
            listOf("http://192.168.1.20:5767"),
            ServerUrlResolver.candidateOrigins("http://192.168.1.20:5767", "http://192.168.1.20:5767/")
        )
    }

    @Test
    fun plainHttpOnlyForPrivateHosts() {
        assertTrue(ServerUrlResolver.isAcceptableServer("http://10.0.0.5:5767"))
        assertTrue(ServerUrlResolver.isAcceptableServer("http://172.16.0.1"))
        assertTrue(ServerUrlResolver.isAcceptableServer("http://172.31.255.1"))
        assertTrue(ServerUrlResolver.isAcceptableServer("http://100.127.0.1:5767"))
        assertTrue(ServerUrlResolver.isAcceptableServer("http://music-mini.tail0abcde.ts.net:5767"))
        assertTrue(ServerUrlResolver.isAcceptableServer("http://[fd7a:115c:a1e0::1]:5767"))
        assertTrue(ServerUrlResolver.isAcceptableServer("https://music.example.com"))
        assertFalse(ServerUrlResolver.isAcceptableServer("http://music.example.com"))
        assertFalse(ServerUrlResolver.isAcceptableServer("http://8.8.8.8:5767"))
        assertFalse(ServerUrlResolver.isAcceptableServer("http://172.32.0.1"))
        assertFalse(ServerUrlResolver.isAcceptableServer("http://100.128.0.1"))
        assertFalse(ServerUrlResolver.isAcceptableServer("http://100.63.0.1"))
        assertFalse(ServerUrlResolver.isAcceptableServer(null))
        assertFalse(ServerUrlResolver.isAcceptableServer("ftp://192.168.1.2"))
    }

    @Test
    fun lookAlikeHostsAreNotPrivate() {
        // A name that only starts like a private address must not pass.
        assertFalse(ServerUrlResolver.isPrivateOrTailnetHost("http://10.evil.com"))
        assertFalse(ServerUrlResolver.isPrivateOrTailnetHost("http://192.168.1.10.evil.com"))
        assertFalse(ServerUrlResolver.isPrivateOrTailnetHost("http://127.0.0.1.evil.com"))
        assertFalse(ServerUrlResolver.isPrivateOrTailnetHost("http://192.168.1.300"))
        assertFalse(ServerUrlResolver.isPrivateOrTailnetHost("http://evil.com.local.example.org"))
        assertFalse(ServerUrlResolver.isPrivateOrTailnetHost("http://nottailscale.net"))
    }

    @Test
    fun sameOriginIgnoresCaseAndDefaultPort() {
        assertTrue(ServerUrlResolver.sameOrigin("http://Mini.local:5767/a?b=1", "http://mini.local:5767"))
        assertTrue(ServerUrlResolver.sameOrigin("https://x.ts.net/", "https://x.ts.net:443/path"))
        assertTrue(ServerUrlResolver.sameOrigin("http://192.168.1.2/", "http://192.168.1.2:80"))
        assertFalse(ServerUrlResolver.sameOrigin("http://192.168.1.2:5767", "http://192.168.1.2:5768"))
        assertFalse(ServerUrlResolver.sameOrigin("http://192.168.1.2:5767", "https://192.168.1.2:5767"))
        assertFalse(ServerUrlResolver.sameOrigin("http://192.168.1.2@evil.com/", "http://192.168.1.2"))
        assertFalse(ServerUrlResolver.sameOrigin("about:blank", "about:blank"))
        assertFalse(ServerUrlResolver.sameOrigin(null, null))
    }

    @Test
    fun onlyHttpAndHttpsCountAsWebUrls() {
        assertTrue(ServerUrlResolver.isWebUrl("https://github.com/x"))
        assertFalse(ServerUrlResolver.isWebUrl("javascript:alert(1)"))
        assertFalse(ServerUrlResolver.isWebUrl("intent://x#Intent;end"))
        assertFalse(ServerUrlResolver.isWebUrl("file:///etc/passwd"))
        assertFalse(ServerUrlResolver.isWebUrl(""))
    }

    @Test
    fun blocksCleartextToPublicHostsOnly() {
        assertTrue(ServerUrlResolver.isBlockedCleartext("http://cdn.example.com/a.png"))
        assertFalse(ServerUrlResolver.isBlockedCleartext("https://cdn.example.com/a.png"))
        assertFalse(ServerUrlResolver.isBlockedCleartext("http://192.168.1.2:5767/api/x"))
        assertFalse(ServerUrlResolver.isBlockedCleartext("data:text/plain,hi"))
    }

    @Test
    fun buildsAnOriginFromADiscoveredHost() {
        assertEquals("http://192.168.1.2:5767", ServerUrlResolver.originFor("192.168.1.2", 5767))
        assertEquals("http://192.168.1.2:5767", ServerUrlResolver.originFor("192.168.1.2", 0))
        assertEquals("http://[fe80::1]:5800", ServerUrlResolver.originFor("fe80::1%wlan0", 5800))
        assertNull(ServerUrlResolver.originFor("", 5767))
    }
}
