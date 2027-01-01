package com.roonsage.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NowPlayingSnapshotTest {
    @Test
    fun keepsEveryFieldOfThePayload() {
        val s = NowPlayingSnapshot.of("Song", "Band", "zone-1", "Living room", true, "42")!!
        assertEquals("Song", s.title)
        assertEquals("Band", s.artist)
        assertEquals("zone-1", s.zoneId)
        assertEquals("Living room", s.zoneName)
        assertTrue(s.isPlaying)
        assertEquals("42", s.ratingKey)
    }

    @Test
    fun noTitleMeansNothingIsPlaying() {
        assertNull(NowPlayingSnapshot.of("", "Band", "z", "Zone", true, ""))
        assertNull(NowPlayingSnapshot.of("  ", null, null, null, false, null))
    }

    @Test
    fun fillsInAZoneNameAndTrimsLongText() {
        val s = NowPlayingSnapshot.of(" Song ", null, " z ", "", false, null)!!
        assertEquals("Song", s.title)
        assertEquals("z", s.zoneId)
        assertEquals("Roon", s.zoneName)
        assertEquals("", s.artist)
        assertEquals(300, NowPlayingSnapshot.of("x".repeat(5000), "", "", "", false, "")!!.title.length)
    }
}
