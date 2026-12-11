package com.superconnect.receiver

import com.superconnect.protocol.Channel
import com.superconnect.protocol.InputCodec
import com.superconnect.protocol.InputEvent
import com.superconnect.protocol.InputType

/**
 * Sends captured input to the Mac: fixed-size InputEvent records on the INPUT channel, and committed
 * (soft-keyboard / IME) text on the CONTROL channel as `{"type":"text",...}` — byte-identical to the
 * HarmonyOS FrameInputSender. The Mac's InputInjector executes the INPUT records (finger/pen/scroll/zoom/
 * key) and `Session.onText → injectText` types the committed text. Input handlers go through this seam
 * only (never the transport directly), mirroring the HarmonyOS Sender contract.
 */
class InputSender(
    private val sendFrame: (channel: Int, flags: Int, payload: ByteArray) -> Boolean,
    private val ownership: InputOwnershipRuntime,
) {

    // Motion samples supersede one another. Cap them to 125 Hz so a short socket stall
    // cannot turn into a long ordered input backlog. Edge-triggered events stay lossless.
    private val motionLock = Any()
    private var lastMotionSentAtMs = 0L
    private val evidenceLock = Any()
    private var runtimeSessionGeneration = 0L
    private var capturedForRuntime = 0L
    private var forwardedForRuntime = 0L
    private companion object { const val MOTION_MIN_INTERVAL_MS = 8L }

    fun send(e: InputEvent) {
        if (e.type == InputType.TOUCH_MOVE.value || e.type == InputType.HOVER.value) {
            val now = android.os.SystemClock.elapsedRealtime()
            synchronized(motionLock) {
                if (now - lastMotionSentAtMs < MOTION_MIN_INTERVAL_MS) return
                lastMotionSentAtMs = now
            }
        }
        val kind = if (e.type == InputType.KEY_DOWN.value || e.type == InputType.KEY_UP.value) {
            InputOwnershipKind.Key
        } else {
            InputOwnershipKind.Pointer
        }
        recordCaptured()
        if (!ownership.routeInput(kind)) return
        if (sendFrame(Channel.INPUT.value, 0, InputCodec.encode(e))) recordForwarded()
    }

    /** Committed IME/soft-keyboard text → CONTROL `{type:text}` (Mac types it verbatim, incl. CJK). */
    fun sendText(text: String) {
        if (text.isEmpty()) return
        recordCaptured()
        if (!ownership.routeInput(InputOwnershipKind.Key)) return
        val payload = ControlEnvelopeNative.encodeText(text) ?: return
        if (sendFrame(Channel.CONTROL.value, 0, payload)) recordForwarded()
    }

    internal fun beginRuntimeSession(generation: Long) = synchronized(evidenceLock) {
        runtimeSessionGeneration = generation.takeIf { it > 0 } ?: 0
        capturedForRuntime = 0
        forwardedForRuntime = 0
    }

    internal fun endRuntimeSession(generation: Long) = synchronized(evidenceLock) {
        if (generation == runtimeSessionGeneration) runtimeSessionGeneration = 0
    }

    internal fun runtimeFacts(): ProductInputRuntimeFacts = synchronized(evidenceLock) {
        ProductInputRuntimeFacts(
            runtimeSessionGeneration, capturedForRuntime, forwardedForRuntime,
        )
    }

    private fun recordCaptured() = synchronized(evidenceLock) {
        if (runtimeSessionGeneration > 0 && capturedForRuntime < Long.MAX_VALUE) {
            capturedForRuntime += 1
        }
    }

    private fun recordForwarded() = synchronized(evidenceLock) {
        if (runtimeSessionGeneration > 0 && forwardedForRuntime < Long.MAX_VALUE) {
            forwardedForRuntime += 1
        }
    }
}
