package com.superconnect.receiver

import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

internal class StandardSourceSessionDeadlineOwner : AutoCloseable {
    val scheduler = Executors.newSingleThreadScheduledExecutor { runnable ->
        Thread(runnable, "sc-standard-source-session-deadline").apply { isDaemon = true }
    }
    private var timerToken = 0L
    private var timer: ScheduledFuture<*>? = null

    fun hasTimer(): Boolean = timerToken != 0L

    fun arm(token: Long, fired: (Long) -> Unit) {
        check(token > 0 && timerToken == 0L) { "invalid session timer" }
        timerToken = token
        timer = scheduler.schedule({ fired(token) }, 30, TimeUnit.SECONDS)
    }

    fun cancel(token: Long) {
        if (timerToken != token) return
        timer?.cancel(false)
        timer = null
        timerToken = 0L
    }

    fun cancelAll() {
        timer?.cancel(false)
        timer = null
        timerToken = 0L
    }

    fun pendingToken(): Long = timerToken

    override fun close() {
        cancelAll()
        scheduler.shutdownNow()
    }
}
