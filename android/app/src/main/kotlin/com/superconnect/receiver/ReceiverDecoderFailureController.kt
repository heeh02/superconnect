package com.superconnect.receiver

import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/** Serializes bounded decoder-fatal recovery without owning the decoder or Activity UI. */
internal class ReceiverDecoderFailureController(
    private val lock: ReentrantLock,
    private val maxAttempts: Int,
    private val isFinishing: () -> Boolean,
    private val dispatch: ((() -> Unit) -> Unit),
    private val isCurrent: (VideoDecoder) -> Boolean,
    private val reset: (Boolean) -> Long,
    private val retry: () -> DecoderStart,
    private val log: (String) -> Unit,
) {
    private var attempts = 0

    fun reset() { attempts = 0 }

    fun onFatal(source: VideoDecoder, reason: String, events: ReceiverDecoderEvents) {
        dispatch {
            if (isFinishing()) return@dispatch
            val result: DecoderStart? = lock.withLock {
                if (!isCurrent(source)) null
                else if (attempts >= maxAttempts) {
                    log("decoder recovery exhausted: $reason")
                    reset(false)
                    DecoderStart.Failed
                } else {
                    attempts++
                    log("decoder fatal; recovery $attempts/$maxAttempts: $reason")
                    retry()
                }
            }
            events.completed(result, recovering = true)
        }
    }
}
