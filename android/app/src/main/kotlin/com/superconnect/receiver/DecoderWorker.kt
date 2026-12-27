package com.superconnect.receiver

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

/** After start, only the codec thread can stop/release the native decoder. A caller whose
 * bounded wait expires leaves that ownership intact, even if a vendor call ignores interrupts. */
internal class DecoderWorker(
    private val decode: () -> Unit,
    private val release: () -> Unit,
) {
    private val started = AtomicBoolean()
    private val drained = CountDownLatch(1)
    private val worker = Thread({
        try { decode() } finally { releaseOwned() }
    }, "sc-decoder").apply { isDaemon = true }

    fun start() {
        check(started.compareAndSet(false, true)) { "decoder worker already started" }
        try { worker.start() }
        catch (failure: Throwable) {
            // Thread.start did not accept ownership.
            releaseOwned()
            throw failure
        }
    }

    fun stop(waitMs: Long): Boolean {
        worker.interrupt()
        if (Thread.currentThread() === worker) return false
        return try { drained.await(waitMs, TimeUnit.MILLISECONDS) }
        catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            false
        }
    }

    private fun releaseOwned() {
        try { release() } finally { drained.countDown() }
    }
}

/** Surface creation and fatal retries can arrive from the UI. Never configure MediaCodec there. */
internal class ReceiverDecoderDispatch : AutoCloseable {
    private val executor = Executors.newSingleThreadExecutor { operation ->
        Thread(operation, "sc-decoder-configuration").apply { isDaemon = true }
    }

    fun post(operation: () -> Unit) {
        try { executor.execute(operation) }
        catch (_: RejectedExecutionException) { /* detached Activity */ }
    }

    override fun close() { executor.shutdownNow() }
}
