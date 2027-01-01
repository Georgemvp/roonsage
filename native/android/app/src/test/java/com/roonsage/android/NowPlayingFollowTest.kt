package com.roonsage.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NowPlayingFollowTest {
    private fun body(state: String, title: String = "Song", zone: String = "z1", key: String = "null") =
        """{"zones":[{"zone_id":"$zone","zone":"Living","display_name":"Living room","state":"$state","title":"$title","artist":"Band","rating_key":$key}]}"""

    @Test
    fun aPlayingZoneGivesASong() {
        val r = NowPlayingParser.parse(body("playing", key = "\"abc\""), "z1") as NowPlayingParser.Result.Song
        assertEquals("Song", r.snapshot.title)
        assertEquals("Living room", r.snapshot.zoneName)
        assertTrue(r.snapshot.isPlaying)
        assertEquals("abc", r.snapshot.ratingKey)
    }

    @Test
    fun aJsonNullRatingKeyIsNotTheWordNull() {
        val r = NowPlayingParser.parse(body("paused"), "z1") as NowPlayingParser.Result.Song
        assertEquals("", r.snapshot.ratingKey)
        assertFalse(r.snapshot.isPlaying)
    }

    @Test
    fun aMissingOrStoppedZoneMeansNothingPlays() {
        assertEquals(NowPlayingParser.Result.Empty, NowPlayingParser.parse(body("playing", zone = "other"), "z1"))
        assertEquals(NowPlayingParser.Result.Empty, NowPlayingParser.parse(body("stopped"), "z1"))
        assertEquals(NowPlayingParser.Result.Empty, NowPlayingParser.parse("""{"zones":[]}""", "z1"))
    }

    @Test
    fun garbageIsUnreadableNotEmpty() {
        assertEquals(NowPlayingParser.Result.Unreadable, NowPlayingParser.parse(null, "z1"))
        assertEquals(NowPlayingParser.Result.Unreadable, NowPlayingParser.parse("<html>", "z1"))
        assertEquals(NowPlayingParser.Result.Unreadable, NowPlayingParser.parse("{}", "z1"))
        assertEquals(NowPlayingParser.Result.Unreadable, NowPlayingParser.parse(body("playing"), ""))
    }

    @Test
    fun theLockScreenIsClearedOnlyAfterTwoEmptyAnswersInARow() {
        val policy = FollowPolicy()
        val song = NowPlayingParser.parse(body("playing"), "z1")
        assertTrue(policy.onResult(song) is FollowPolicy.Action.Show)
        assertEquals(FollowPolicy.Action.Keep, policy.onResult(NowPlayingParser.Result.Empty))
        assertEquals(FollowPolicy.Action.Clear, policy.onResult(NowPlayingParser.Result.Empty))
    }

    @Test
    fun aSongBetweenTwoEmptyAnswersStartsTheCountAgain() {
        val policy = FollowPolicy()
        val song = NowPlayingParser.parse(body("playing"), "z1")
        policy.onResult(NowPlayingParser.Result.Empty)
        policy.onResult(song)
        assertEquals(FollowPolicy.Action.Keep, policy.onResult(NowPlayingParser.Result.Empty))
    }

    @Test
    fun failuresNeverClearAndSlowTheLoopDown() {
        val policy = FollowPolicy()
        repeat(5) {
            policy.onFailure()
            assertEquals(FollowPolicy.Action.Keep, policy.onResult(NowPlayingParser.Result.Unreadable))
        }
        assertEquals(FollowPolicy.SLOW_MS, policy.delayMs(true))
    }

    @Test
    fun theServerIsNotAskedWhilePageReports() {
        val policy = FollowPolicy()
        assertFalse(policy.shouldAsk(nowMs = 20_000, lastPageReportMs = 10_000))
        assertTrue(policy.shouldAsk(nowMs = 30_000, lastPageReportMs = 10_000))
        assertTrue(policy.delayMs(true) < policy.delayMs(false))
    }

    @Test
    fun theNowAddressFollowsTheSameRulesAsTheControlAddress() {
        assertEquals("http://192.168.1.5:5767/api/roon/now", ControlRequest.nowUrl("http://192.168.1.5:5767"))
        assertNull(ControlRequest.nowUrl("http://example.com"))
        assertNull(ControlRequest.nowUrl(null))
    }
}
