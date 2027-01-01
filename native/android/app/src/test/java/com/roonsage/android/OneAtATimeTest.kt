package com.roonsage.android

import org.junit.Assert.assertEquals
import org.junit.Test

class OneAtATimeTest {
    @Test
    fun runsOneJobAtATimeInOrder() {
        val started = mutableListOf<String>()
        val queue = OneAtATime<String> { started.add(it) }
        queue.submit("a")
        queue.submit("b")
        queue.submit("c")
        assertEquals(listOf("a"), started)
        queue.finished()
        assertEquals(listOf("a", "b"), started)
        queue.finished()
        queue.finished()
        assertEquals(listOf("a", "b", "c"), started)
    }

    @Test
    fun startsAtOnceWhenIdleAgain() {
        val started = mutableListOf<String>()
        val queue = OneAtATime<String> { started.add(it) }
        queue.submit("a")
        queue.finished()
        queue.submit("b")
        assertEquals(listOf("a", "b"), started)
    }

    @Test
    fun aJobThatCannotStartDoesNotBlockTheNext() {
        val started = mutableListOf<String>()
        val queue = OneAtATime<String> {
            if (it == "bad") throw IllegalStateException("listener already in use")
            started.add(it)
        }
        queue.submit("bad")
        queue.submit("good")
        assertEquals(listOf("good"), started)
    }

    @Test
    fun clearForgetsWhatWaits() {
        val started = mutableListOf<String>()
        val queue = OneAtATime<String> { started.add(it) }
        queue.submit("a")
        queue.submit("b")
        queue.clear()
        queue.finished()
        queue.submit("c")
        assertEquals(listOf("a", "c"), started)
    }
}
