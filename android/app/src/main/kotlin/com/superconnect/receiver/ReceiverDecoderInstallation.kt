package com.superconnect.receiver

import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/** The Activity and recovery callbacks share this lock. A vendor MediaCodec.configure or start
 * may hang indefinitely. Never hold the Activity lock across those operations. An identity ticket
 * also covers a destroyed and recreated Surface whose Java wrapper is reused by SurfaceView. */
internal class ReceiverDecoderInstallation {
    val lock = ReentrantLock()
    private val codecLock = ReentrantLock()
    private var pending: Any? = null
    private var closed = false

    fun invalidate() {
        check(lock.isHeldByCurrentThread)
        pending = null
    }

    fun close() = lock.withLock {
        closed = true
        invalidate()
    }

    /** Call with exactly one acquisition. Only configure can block. Discard is a no-wait
     * cancellation: any resources already handed to the codec worker remain owned by it. */
    fun configure(
        current: () -> Boolean,
        start: () -> Unit,
        discard: () -> Unit,
        failed: (Exception) -> Unit,
        install: () -> Boolean,
    ): DecoderStart {
        check(lock.isHeldByCurrentThread && lock.holdCount == 1)
        if (closed || !current()) return DecoderStart.Deferred
        val request = Any()
        pending = request
        var attempted = false
        var failure: Exception? = null
        lock.unlock()
        try {
            // A Surface callback and the transport can ask to configure concurrently.
            // Keep vendor calls serial while allowing UI invalidation to win immediately.
            codecLock.withLock {
                if (lock.withLock { pending === request && current() }) {
                    attempted = true
                    try { start() } catch (error: Exception) { failure = error }
                }
            }
        } finally { lock.lock() }
        val valid = pending === request && current()
        if (pending === request) pending = null
        if (!valid || !attempted) {
            if (attempted) discard()
            return DecoderStart.Deferred
        }
        failure?.let {
            discard()
            failed(it)
            return DecoderStart.Failed
        }
        // A worker may have exited between Thread.start and installing its owner.
        // Publish the owner first, then check liveness to close that callback window.
        if (install()) return DecoderStart.Started
        discard()
        failed(IllegalStateException("decoder exited during startup"))
        return DecoderStart.Failed
    }
}
