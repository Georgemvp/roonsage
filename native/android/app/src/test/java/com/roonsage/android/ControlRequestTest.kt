package com.roonsage.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ControlRequestTest {
    @Test
    fun bodyCarriesActionAndZoneId() {
        // The server answers 400 "Choose a Roon zone" without zone_id.
        val body = ControlRequest.body("playpause", "16010a2b")
        assertEquals("""{"action":"playpause","zone_id":"16010a2b"}""", body)
        assertTrue(body!!.contains("\"zone_id\""))
    }

    @Test
    fun noZoneMeansNoRequest() {
        assertNull(ControlRequest.body("next", ""))
        assertNull(ControlRequest.body("next", "   "))
        assertNull(ControlRequest.body("next", null))
    }

    @Test
    fun onlyKnownActionsAreSent() {
        for (a in listOf("play", "pause", "playpause", "next", "previous", "stop")) {
            assertTrue(a, ControlRequest.body(a, "z") != null)
        }
        assertNull(ControlRequest.body("format-disk", "z"))
        assertNull(ControlRequest.body("", "z"))
    }

    @Test
    fun zoneIdIsEscaped() {
        assertEquals("""{"action":"next","zone_id":"a\"b\\c\nd"}""", ControlRequest.body("next", "a\"b\\c\nd"))
    }

    @Test
    fun urlOnlyForAcceptableServers() {
        assertEquals("http://192.168.1.10:5767/api/roon/control", ControlRequest.url("192.168.1.10:5767/"))
        assertEquals("https://music.example.com/api/roon/control", ControlRequest.url("https://music.example.com"))
        assertNull(ControlRequest.url("http://music.example.com"))
        assertNull(ControlRequest.url(""))
        assertNull(ControlRequest.url(null))
    }

    @Test
    fun originsAreOrderedAndUnique() {
        assertEquals(
            listOf("http://192.168.1.10:5767", "https://mini.ts.net"),
            ControlRequest.origins("http://192.168.1.10:5767", "192.168.1.10:5767", "https://mini.ts.net")
        )
        assertEquals(emptyList<String>(), ControlRequest.origins("", null, ""))
    }

    @Test
    fun jsonQuotingHandlesControlCharacters() {
        assertEquals("\"a\\u0001b\"", JsonText.quote("a\u0001b"))
        assertEquals("\"\\t\"", JsonText.quote("\t"))
        assertEquals("\"é✓\"", JsonText.quote("é✓"))
    }
}
