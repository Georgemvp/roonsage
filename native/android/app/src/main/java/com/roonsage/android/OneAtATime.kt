package com.roonsage.android

/**
 * Runs one job at a time and keeps the rest waiting. Android's NsdManager allows only one
 * `resolveService` at once (a second call fails with FAILURE_ALREADY_ACTIVE), so every found
 * service goes through here and [finished] is called from both resolve callbacks.
 */
class OneAtATime<T : Any>(private val start: (T) -> Unit) {
    private val waiting = ArrayDeque<T>()
    private var busy = false

    fun submit(item: T) {
        val runNow: T? = synchronized(this) {
            if (busy) {
                waiting.addLast(item)
                null
            } else {
                busy = true
                item
            }
        }
        if (runNow != null) run(runNow)
    }

    /** The running job is over (done or failed): start the next one. */
    fun finished() {
        val next: T? = synchronized(this) {
            val item = waiting.removeFirstOrNull()
            if (item == null) busy = false
            item
        }
        if (next != null) run(next)
    }

    /** Forget everything that waits and allow a new job at once. */
    fun clear() {
        synchronized(this) {
            waiting.clear()
            busy = false
        }
    }

    private fun run(item: T) {
        try {
            start(item)
        } catch (_: Exception) {
            // A job that cannot even start must not block the ones behind it.
            finished()
        }
    }
}
