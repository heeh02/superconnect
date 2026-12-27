package com.superconnect.receiver

import android.os.Handler
import android.util.Log
import android.view.Surface
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit

/** Android physical adapter around the host-testable encoder transition owner. */
internal class StandardProjectionEncoderCoordinator(
    private val main: Handler,
    codecExecutor: ExecutorService,
    private val accepts: (ULong) -> Boolean,
    stopping: () -> Boolean,
    private val fatal: (String) -> Unit,
) {
    private val transition = StandardProjectionEncoderTransitionOwner<
        StandardSourceEncoderGenerationGate, StandardMediaProjectionEncoder, Surface>(
        execute = { task -> codecExecutor.execute(task) },
        post = { task -> main.post(task) },
        schedule = { delay, action ->
            val task = Runnable(action)
            val cancel = { main.removeCallbacks(task); Unit }
            main.postDelayed(task, delay)
            cancel
        },
        sameKey = { left, right -> left === right },
        invalidate = StandardSourceEncoderGenerationGate::cancel,
        stopping = stopping,
        fatal = fatal,
    )

    fun prepare(request: StandardProjectionEncoderPrepareRequest) {
        val requestedAtNanos = request.requestedAtNanos
        val trace = { stage: String, success: Boolean? ->
            StandardProjectionDiagnostics.prepare(
                request.gate.token, requestedAtNanos, stage, success,
            )
        }
        trace("owner_start", null)
        transition.prepare(StandardProjectionTransitionPrepare(
            key = request.gate,
            token = request.gate.token,
            current = { current(request) },
            create = { trace("owner_create", null); createEncoder(request) },
            prepare = { encoder ->
                trace("worker_start", null)
                try {
                    // Only consult synchronized cancellation state on the physical worker.
                    encoder.prepare(
                        pending = { !request.completion.isResolved() && !request.gate.isCancelled() },
                        observe = { stage -> trace(stage, null) },
                    ).also { trace("worker_complete", true) }
                } catch (error: Throwable) {
                    trace("worker_complete", false)
                    throw error
                }
            },
            completion = StandardProjectionEncoderCompletion { success ->
                trace("completion", success)
                request.completion.resolve(success)
            },
            onOwnerCallback = { success -> trace("owner_callback", success) },
        ))
    }

    fun activate(gate: StandardSourceEncoderGenerationGate, lifecycleGeneration: ULong,
        completion: StandardProjectionEncoderCompletion, install: (Surface) -> Unit) {
        transition.activate(
            gate, gate.token,
            current = { accepts(lifecycleGeneration) && gate.isCurrent() },
            completion = completion,
            synchronize = StandardMediaProjectionEncoder::requestSyncFrame,
            install = { surface -> gate.activate { install(surface) } },
        )
    }

    fun requestKeyframe(gate: StandardSourceEncoderGenerationGate, lifecycleGeneration: ULong) {
        transition.requestKeyframe(
            gate,
            current = { accepts(lifecycleGeneration) && gate.isCurrent() },
            synchronize = StandardMediaProjectionEncoder::requestSyncFrame,
        )
    }

    fun cancel(gate: StandardSourceEncoderGenerationGate) = transition.cancel(gate, gate.token)
    fun abort() = transition.abort()
    fun closeAndReport(): Boolean = transition.closeAndReport()
    fun clearAfterDrain() = transition.clearAfterDrain()

    private fun createEncoder(request: StandardProjectionEncoderPrepareRequest): StandardMediaProjectionEncoder {
        val configuration = request.configuration
        return StandardMediaProjectionEncoder(
            request.gate.token,
            configuration,
            (configuration.width.toLong() * configuration.height * 4L)
                .coerceIn(2_000_000L, 12_000_000L).toInt(),
            activity = request.gate.activity,
            output = { unit ->
                if (accepts(request.lifecycleGeneration) &&
                    transition.acceptsOutput(unit.encoderGeneration)) {
                    request.recovery.submitMedia(unit)
                } else false
            },
            fatal = { reason -> main.post {
                if (accepts(request.lifecycleGeneration) && request.gate.isCurrent()) {
                    transition.encoderFailed(request.gate, reason)
                }
            } },
        )
    }

    private fun current(request: StandardProjectionEncoderPrepareRequest): Boolean =
        accepts(request.lifecycleGeneration) && request.gate.isCurrent()
}

/** Stable, bounded projection diagnostics; these observations never drive codec/session state. */
internal object StandardProjectionDiagnostics {
    private const val TAG = "SCProjection"
    private const val REASON_LIMIT = 160

    fun prepare(
        generation: Long,
        requestedAtNanos: Long,
        stage: String,
        success: Boolean?,
    ) {
        val elapsedMs = TimeUnit.NANOSECONDS.toMillis(
            (System.nanoTime() - requestedAtNanos).coerceAtLeast(0),
        )
        val outcome = success?.let { " success=$it" } ?: ""
        Log.i(TAG, "encoder prepare generation=$generation stage=$stage elapsedMs=$elapsedMs$outcome")
    }

    fun stop(reason: String) {
        val safeReason = reason.replace('\r', ' ').replace('\n', ' ').take(REASON_LIMIT)
        Log.i(TAG, "projection stop category=${stopCategory(reason)} reason=$safeReason")
    }

    fun stopCategory(reason: String): String = when {
        reason == "H.264 encoder prepare timed out" -> "encoder_prepare_timeout"
        reason.startsWith("H.264 encoder prepare failed:") -> "encoder_prepare_failed"
        reason.startsWith("H.264 encoder output failed:") -> "encoder_output"
        reason.contains("sync request timed out") -> "encoder_sync_timeout"
        reason.contains("encoder generation") -> "encoder_generation"
        reason.contains("configuration", ignoreCase = true) || reason.contains("配置") -> "configuration"
        reason.contains("projection revoked", ignoreCase = true) -> "system_projection_revoked"
        reason.contains("permission", ignoreCase = true) || reason.contains("授权") -> "permission"
        reason.contains("lifecycle", ignoreCase = true) || reason.contains("生命周期") -> "source_lifecycle"
        reason.contains("service", ignoreCase = true) || reason.contains("服务") -> "service"
        else -> "other"
    }
}
