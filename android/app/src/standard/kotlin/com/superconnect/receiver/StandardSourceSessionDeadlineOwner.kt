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
    @Volatile private var revision = 0L

    fun hasTimer(): Boolean = timerToken != 0L

    fun arm(token: Long, fired: (Long, Long) -> Unit) {
        check(token > 0 && timerToken == 0L) { "invalid session timer" }
        timerToken = token
        schedule(75, fired) // The receiver may still be displaying first-pair confirmation.
    }

    fun helloAccepted(fired: (Long, Long) -> Unit) {
        if (timerToken != 0L) schedule(30, fired)
    }

    private fun schedule(seconds: Long, fired: (Long, Long) -> Unit) {
        timer?.cancel(false)
        val token = timerToken
        val ticket = ++revision
        timer = scheduler.schedule({ fired(token, ticket) }, seconds, TimeUnit.SECONDS)
    }

    fun isCurrent(token: Long, ticket: Long): Boolean =
        timerToken == token && token != 0L && ticket == revision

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
