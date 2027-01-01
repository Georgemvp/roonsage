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
}
