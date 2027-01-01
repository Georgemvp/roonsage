package com.roonsage.android

import java.util.Base64
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class SaveFileRequestTest {
    private fun b64(text: String) = Base64.getEncoder().encodeToString(text.toByteArray())

    @Test
    fun aGoodFileKeepsItsBytes() {
        val file = SaveFileRequest.of("report.json", "application/json", b64("{}"))!!
        assertEquals("report.json", file.name)
        assertEquals("application/json", file.mime)
        assertArrayEquals("{}".toByteArray(), file.bytes)
    }

    @Test
    fun badDataIsRefused() {
        assertNull(SaveFileRequest.of("a", "text/plain", null))
        assertNull(SaveFileRequest.of("a", "text/plain", ""))
        assertNull(SaveFileRequest.of("a", "text/plain", "not base64 !!"))
        assertNull(SaveFileRequest.of("a", "text/plain", "A".repeat(SaveFileRequest.MAX_BYTES * 2)))
    }

    @Test
    fun namesLoseFoldersAndOddCharacters() {
        assertEquals("passwd", SaveFileRequest.cleanName("../../etc/passwd"))
        assertEquals("a.csv", SaveFileRequest.cleanName("C:\\x\\a.csv"))
        assertEquals("roonsage-file", SaveFileRequest.cleanName("  "))
        assertEquals("roonsage-file", SaveFileRequest.cleanName(null))
        assertEquals("hidden", SaveFileRequest.cleanName(".hidden"))
        assertEquals(100, SaveFileRequest.cleanName("x".repeat(300)).length)
        assertNotNull(SaveFileRequest.of(null, null, b64("x")))
    }

    @Test
    fun aWrongMimeBecomesGeneric() {
        assertEquals("text/csv", SaveFileRequest.cleanMime(" Text/CSV "))
        assertEquals("application/octet-stream", SaveFileRequest.cleanMime("text/html; x=1"))
        assertEquals("application/octet-stream", SaveFileRequest.cleanMime(null))
    }
}
