package com.superconnect.receiver

import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

internal enum class StandardSourceRecoveryPhase { Idle, Recovering, Ready, Streaming, Terminal }

internal data class StandardSourceRecoverySnapshot(
    val ownerInstance: Long,
    val phase: StandardSourceRecoveryPhase,
    val session: StandardSourceSessionSnapshot?,
    val recoverySessionGeneration: Long?,
    val attempt: Long?,
    val streamEpoch: Long?,
    val detail: String?,
    val terminalReason: StandardSourceConnectionTerminal? = null,
    val recoveryFailure: StandardSourceConnectionFailure? = null,
)

internal data class StandardSourceMediaAttachment(
    var configuration: StandardSourceVideoConfiguration,
    val prepareEncoder: (StandardSourceEncoderGenerationGate, (Boolean) -> Unit) -> Unit,
    val activateEncoder: (StandardSourceEncoderGenerationGate, (Boolean) -> Unit) -> Unit,
    val requestKeyframe: (StandardSourceEncoderGenerationGate) -> Unit,
    val cancelEncoder: (StandardSourceEncoderGenerationGate) -> Unit,
    val fatal: (String) -> Unit,
    /** Optional same-session encoder replacement; absent in host-only recovery fixtures. */
    val reconfigureEncoder: ((StandardSourceEncoderGenerationGate,
        StandardSourceVideoConfiguration, (Boolean) -> Unit) -> Unit)? = null,
)

/** Linearizes a binding detach against the one physical VirtualDisplay surface swap. */
internal class StandardSourceEncoderGenerationGate(
    val token: Long,
    private val remainsCurrent: () -> Boolean = { true },
) {
    private var current = true
    private var activated = false
    val activity = StandardSourceEncoderActivity()
    @Synchronized fun isActive(): Boolean = activated && current && remainsCurrent()
    init { require(token > 0) }
    @Synchronized fun cancel() { current = false }
    @Synchronized fun isCurrent(): Boolean = current && remainsCurrent()
    @Synchronized fun isCancelled(): Boolean = !current
    @Synchronized fun activate(swap: () -> Unit): Boolean {
        if (!current || activated || !remainsCurrent()) return false
        return runCatching { swap(); activated = true; true }.getOrDefault(false)
    }
}

internal data class StandardSourceRecoveryBinding(
    val token: Long,
    val attempt: Long,
    val driver: StandardSourceRecoverySession,
    val route: StandardSourceRouteTransport,
    val evidenceAdmissionVersion: Long,
    var recoverySession: Long? = null,
    var sessionSnapshot: StandardSourceSessionSnapshot,
    var configuration: StandardSourceVideoConfiguration? = null,
    var streamEpoch: Long? = null,
    var configured: Boolean = false,
    var reconfiguring: Boolean = false,
    var intentionalClose: Boolean = false,
    var heartbeatSeq: Long = 0,
    var pendingPong: Long? = null,
    var firstFrameRetry: Boolean = false,
    var mediaWatchdogStarted: Boolean = false,
    var encoderGate: StandardSourceEncoderGenerationGate? = null,
    var detached: Boolean = false,
)

internal fun interface StandardSourceRecoveryTask { fun cancel() }

internal interface StandardSourceRecoveryExecutor : AutoCloseable {
    fun execute(action: () -> Unit)
    fun schedule(delayMs: Long, action: () -> Unit): StandardSourceRecoveryTask
    fun drainAndClose(timeoutMs: Long): Boolean
}

internal class StandardSourceRecoverySerialExecutor : StandardSourceRecoveryExecutor {
    private val executor: ScheduledExecutorService =
        Executors.newSingleThreadScheduledExecutor { runnable ->
            Thread(runnable, "sc-standard-source-recovery").apply { isDaemon = true }
        }

    override fun execute(action: () -> Unit) { executor.execute(action) }
    override fun schedule(delayMs: Long, action: () -> Unit): StandardSourceRecoveryTask {
        val future = executor.schedule(action, delayMs, TimeUnit.MILLISECONDS)
        return StandardSourceRecoveryTask { future.cancel(false) }
    }
    override fun drainAndClose(timeoutMs: Long): Boolean {
        executor.shutdown()
        return try { executor.awaitTermination(timeoutMs, TimeUnit.MILLISECONDS) }
        catch (_: InterruptedException) { Thread.currentThread().interrupt(); false }
    }
    override fun close() { executor.shutdownNow() }
}

internal object StandardSourceRecoverySeed {
    private val next = AtomicLong((System.nanoTime() and Long.MAX_VALUE).coerceAtLeast(1))
    fun take(): Long {
        while (true) {
            val value = next.get()
            check(value in 1..Long.MAX_VALUE - STRIDE) { "recovery owner seed exhausted" }
            if (next.compareAndSet(value, value + STRIDE)) return value
        }
    }
    private const val STRIDE = 4096L
}

internal fun standardSourceNextPositive(value: Long): Long {
    check(value in 0 until Long.MAX_VALUE) { "recovery platform identifier exhausted" }
    return value + 1
}

internal fun standardSourceRouteInvalidated(
    route: StandardSourceRouteTransport,
    before: StandardSourcePathObservation?,
    after: StandardSourcePathObservation,
): Boolean = when (route.kind) {
    StandardSourceDialRouteKind.Loopback -> false
    StandardSourceDialRouteKind.Preferred -> before?.preferredIdentity != after.preferredIdentity ||
        before?.preferredFingerprint != after.preferredFingerprint
    StandardSourceDialRouteKind.Default -> before?.defaultIdentity != after.defaultIdentity ||
        before?.defaultFingerprint != after.defaultFingerprint
}

internal fun standardSourceRouteAvailable(
    route: StandardSourceRouteTransport,
    value: StandardSourcePathObservation,
): Boolean = when (route.kind) {
    StandardSourceDialRouteKind.Loopback -> true
    StandardSourceDialRouteKind.Preferred -> route.identity == value.preferredIdentity &&
        route.fingerprint == value.preferredFingerprint
    StandardSourceDialRouteKind.Default -> route.identity == value.defaultIdentity &&
        route.fingerprint == value.defaultFingerprint
}

internal fun standardSourceAcquireRecoveryOwnerResources(
    platform: StandardSourceConnectionPlatform,
    runtime: () -> StandardSourceConnectionRecoveryRuntime,
    mediaRoute: () -> StandardSourceRecoveryMediaRoute,
    publish: (StandardSourceConnectionRecoveryRuntime, StandardSourceRecoveryMediaRoute) ->
        Pair<StandardSourceConnectionRecoveryRuntime, StandardSourceRecoveryMediaRoute> = { first, second ->
            first to second
        },
): Pair<StandardSourceConnectionRecoveryRuntime, StandardSourceRecoveryMediaRoute> {
    var first: StandardSourceConnectionRecoveryRuntime? = null
    var second: StandardSourceRecoveryMediaRoute? = null
    return try {
        first = runtime()
        second = mediaRoute()
        publish(first, second)
    } catch (error: Throwable) {
        standardSourceRollbackConstruction(second, StandardSourceRecoveryMediaRoute::close, error)
        standardSourceRollbackConstruction(first, StandardSourceConnectionRecoveryRuntime::close, error)
        standardSourceRollbackConstruction(platform, StandardSourceConnectionPlatform::close, error)
        throw error
    }
}

internal fun <T : Any> standardSourceRollbackConstruction(
    owner: T?,
    close: (T) -> Unit,
    error: Throwable,
) {
    if (owner == null) return
    runCatching { close(owner) }.exceptionOrNull()?.let { failure ->
        error.addSuppressed(failure)
        StandardSourceRecoveryDrain.quarantineConstruction(owner) { close(owner) }
    }
}

internal fun standardSourceValidateRecoveryOwner(
    platform: StandardSourceConnectionPlatform,
    vararg durations: Long,
) {
    try { require(durations.all { it > 0 }) }
    catch (error: Throwable) {
        standardSourceRollbackConstruction(platform, StandardSourceConnectionPlatform::close, error)
        throw error
    }
}

internal fun StandardSourceSessionFailure?.toConnectionRecoveryFailure() = when (this) {
    StandardSourceSessionFailure.Timeout -> StandardSourceConnectionFailure.Timeout
    StandardSourceSessionFailure.AuthenticationRejected ->
        StandardSourceConnectionFailure.AuthenticationRejected
    StandardSourceSessionFailure.ProtocolIncompatible -> StandardSourceConnectionFailure.ProtocolIncompatible
    StandardSourceSessionFailure.UserCancelled -> StandardSourceConnectionFailure.UserCancelled
    StandardSourceSessionFailure.Network, null -> StandardSourceConnectionFailure.NetworkDown
}

internal fun StandardSourceConnectionFailure.toSourceSessionFailure() = when (this) {
    StandardSourceConnectionFailure.NetworkDown,
    StandardSourceConnectionFailure.NetworkUnreachable,
    StandardSourceConnectionFailure.PathLost,
    StandardSourceConnectionFailure.AddressChanged -> StandardSourceSessionFailure.Network
    StandardSourceConnectionFailure.Timeout -> StandardSourceSessionFailure.Timeout
    StandardSourceConnectionFailure.AuthenticationRejected ->
        StandardSourceSessionFailure.AuthenticationRejected
    StandardSourceConnectionFailure.ProtocolIncompatible ->
        StandardSourceSessionFailure.ProtocolIncompatible
    StandardSourceConnectionFailure.UserCancelled -> StandardSourceSessionFailure.UserCancelled
}

/** True accepts, false rejects after drain, and null quarantines a failed validation/drain. */
internal fun standardSourceValidateUnpublishedRoute(
    route: StandardSourceRouteTransport,
    residual: StandardSourceResidualSessions,
    timeoutMs: Long,
): Boolean? {
    val current = runCatching(route.remainsCurrent).getOrElse {
        residual.closeTransport(route.transport, timeoutMs)
        return null
    }
    if (current) return true
    return false.takeIf { residual.closeTransport(route.transport, timeoutMs) }
}

internal class StandardSourceResidualSessions {
    private val lock = Any()
    private val values = java.util.IdentityHashMap<StandardSourceRecoverySession, Boolean>()
    private val releases = java.util.IdentityHashMap<Any, () -> Unit>()
    fun retain(value: StandardSourceRecoverySession) = synchronized(lock) { values[value] = true }
    fun retain(release: () -> Unit) = retain(release, release)
    fun retain(owner: Any, release: () -> Unit) = synchronized(lock) {
        releases.putIfAbsent(owner, release)
    }
    fun released(owner: Any) = synchronized(lock) { releases.remove(owner) }
    fun closeTransport(value: StandardSourceDialTransport, timeoutMs: Long): Boolean = runCatching {
        check(value.closeAndDrain(timeoutMs)) { "unused dial transport did not drain" }
        true
    }.getOrElse {
        retain { check(value.closeAndDrain(timeoutMs)) }
        false
    }
    fun drain(timeoutMs: Long): Boolean {
        val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMs)
        val snapshot = synchronized(lock) { values.keys.toList() }
        for (value in snapshot) {
            val remaining = TimeUnit.NANOSECONDS.toMillis(
                (deadline - System.nanoTime()).coerceAtLeast(0),
            )
            if (remaining > 0 && runCatching {
                    value.closeAndDrain(remaining)
                }.getOrDefault(false)) synchronized(lock) { values.remove(value) }
        }
        if (synchronized(lock) { values.isNotEmpty() }) return false
        while (true) {
            val entry = synchronized(lock) {
                releases.entries.firstOrNull()?.let { it.key to it.value }
            } ?: break
            val release = entry.second
            if (runCatching(release).isFailure) return false
            synchronized(lock) { releases.remove(entry.first) }
        }
        return synchronized(lock) { values.isEmpty() && releases.isEmpty() }
    }
}

internal class StandardSourceRetryableCancellations(
    private val residual: StandardSourceResidualSessions,
    private val failed: (String, Throwable) -> Unit,
) {
    fun cancel(
        label: String,
        task: StandardSourceRecoveryTask?,
        clear: () -> Unit,
    ): Boolean {
        if (task == null) return true
        val release = { task.cancel(); clear() }
        return runCatching(release).fold({ residual.released(task); true }, { error ->
            residual.retain(task, release)
            failed(label, error)
            false
        })
    }
}

internal class StandardSourceRecoveryCancellationSlots(
    private val cancellations: StandardSourceRetryableCancellations,
) {
    var heartbeatTask: StandardSourceRecoveryTask? = null
    var heartbeatDeadline: StandardSourceRecoveryTask? = null
    var firstFrameDeadline: StandardSourceRecoveryTask? = null
    var resizeRetry: StandardSourceRecoveryTask? = null
    fun cancelResize(): Boolean {
        val task = resizeRetry
        resizeRetry = null // Invalidate callbacks even if physical cancellation needs a retry.
        return cancellations.cancel("resize retry", task) {}
    }
    fun cancelHeartbeat(): Boolean {
        val task = heartbeatTask; val deadline = heartbeatDeadline
        return cancellations.cancel("heartbeat", task) {
            if (heartbeatTask === task) heartbeatTask = null } and
            cancellations.cancel("heartbeat deadline", deadline) {
                if (heartbeatDeadline === deadline) heartbeatDeadline = null }
    }
    fun cancelHeartbeatDeadline(): Boolean { val task = heartbeatDeadline
        return cancellations.cancel("heartbeat deadline", task) {
            if (heartbeatDeadline === task) heartbeatDeadline = null } }
    fun cancelFirstFrame(): Boolean { val task = firstFrameDeadline
        return cancellations.cancel("first-frame deadline", task) {
            if (firstFrameDeadline === task) firstFrameDeadline = null } }
}

/** Owns the encoder/route half of one recovery binding; the outer owner remains the serial arbiter. */
internal class StandardSourceConnectionRecoveryMediaOwner(
    private val executor: StandardSourceRecoveryExecutor,
    private val firstFrameTimeoutMs: Long,
    private val mediaProgress: StandardSourceMediaProgressWatchdog,
    private val cancellationSlots: StandardSourceRecoveryCancellationSlots,
    private val mediaRoute: StandardSourceRecoveryMediaRoute,
    private val binding: () -> StandardSourceRecoveryBinding?,
    private val attachment: () -> StandardSourceMediaAttachment?,
    private val enqueue: ((() -> Unit) -> Unit),
    private val failBinding: (StandardSourceRecoveryBinding,
        StandardSourceConnectionFailure, String) -> Unit,
    private val setTerminalDetail: (String) -> Unit,
    private val syncEvidence: () -> Unit,
    private val publish: () -> Unit,
    private val log: (String) -> Unit,
    private val accepting: () -> Boolean,
) {
    private var nextEncoderToken = StandardSourceRecoverySeed.take()
    private val resizeDelaysMs = longArrayOf(25, 50, 100, 200, 400, 800)

    fun submitMedia(unit: StandardEncodedAccessUnit): Boolean = mediaRoute.submit(unit)

    fun reconfigureMedia(configuration: StandardSourceVideoConfiguration, retry: Int = 0) {
        // A return to the active geometry supersedes a queued resize, too.
        if (!cancellationSlots.cancelResize() || !accepting()) return
        val current = binding() ?: return
        val media = attachment() ?: return
        if (current.intentionalClose || !current.configured || current.streamEpoch == null ||
            current.reconfiguring || current.configuration == configuration) return
        val replacement = media.reconfigureEncoder ?: return
        val oldGate = current.encoderGate ?: return
        if (!oldGate.isCurrent()) return
        var nextToken = standardSourceNextPositive(nextEncoderToken)
        while (nextToken == current.token || nextToken == oldGate.token) {
            nextToken = standardSourceNextPositive(nextToken)
        }
        val nextGate = StandardSourceEncoderGenerationGate(nextToken, current.route.remainsCurrent)
        nextEncoderToken = nextGate.token
        current.reconfiguring = true
        val accepted = current.driver.reconfigureMedia(configuration) { sent -> enqueue {
            if (binding() !== current || current.intentionalClose || !current.reconfiguring) return@enqueue
            if (!sent) {
                current.reconfiguring = false
                media.fatal("same-session video_config update failed")
                return@enqueue
            }
            replacement(nextGate, configuration) { active -> enqueue {
                if (binding() !== current || current.intentionalClose || !current.reconfiguring) {
                    nextGate.cancel(); return@enqueue
                }
                if (!active || !current.route.remainsCurrent()) {
                    nextGate.cancel(); current.reconfiguring = false
                    media.fatal("same-session encoder replacement failed")
                    return@enqueue
                }
                if (!mediaRoute.replaceEncoder(
                        current.token, nextGate.token, current.driver::submitMedia)) {
                    nextGate.cancel(); current.reconfiguring = false
                    media.fatal("same-session media route replacement failed")
                    return@enqueue
                }
                if (!current.driver.resumeMedia()) {
                    nextGate.cancel(); current.reconfiguring = false
                    media.fatal("same-session media admission did not resume")
                    return@enqueue
                }
                current.encoderGate = nextGate
                current.configuration = configuration
                current.reconfiguring = false
                log("capture resize active ${configuration.width}x${configuration.height}")
                syncEvidence(); requestFreshKeyframe(current); publish()
            } }
        } }
        if (accepted) {
            oldGate.cancel()
            // A grace timer armed against the old Surface must not terminate its replacement.
            if (current.mediaWatchdogStarted) mediaProgress.start(current, checkNotNull(current.streamEpoch))
        } else {
            current.reconfiguring = false
            nextGate.cancel()
            // No configuration was queued. Keep the active encoder until admission succeeds.
            if (!accepting() || current.intentionalClose || !oldGate.isCurrent()) return
            val delay = resizeDelaysMs.getOrNull(retry)
                ?: return media.fatal("capture resize was not admitted")
            log("capture resize not admitted, retry in ${delay}ms")
            lateinit var task: StandardSourceRecoveryTask
            task = executor.schedule(delay) { enqueue {
                if (cancellationSlots.resizeRetry !== task) return@enqueue
                cancellationSlots.resizeRetry = null
                if (binding() === current && current.encoderGate === oldGate && oldGate.isCurrent())
                    reconfigureMedia(configuration, retry + 1)
            } }
            cancellationSlots.resizeRetry = task
        }
    }

    fun beginMedia(current: StandardSourceRecoveryBinding) {
        val media = attachment() ?: return
        if (binding() !== current || current.intentionalClose || current.streamEpoch != null) return
        val epoch = StandardSourceStreamEpoch.take()
        current.configuration = media.configuration
        current.streamEpoch = epoch
        current.encoderGate = StandardSourceEncoderGenerationGate(current.token,
            current.route.remainsCurrent); syncEvidence()
        val accepted = current.driver.beginMedia(epoch, media.configuration) {
            enqueue { configured(current, epoch) } }
        if (!accepted) {
            val detail = "fresh media writer rejected"
            setTerminalDetail(detail)
            media.fatal(detail)
        }
        publish()
    }

    private fun configured(current: StandardSourceRecoveryBinding, epoch: Long) {
        if (binding() !== current || current.intentionalClose || current.streamEpoch != epoch) return
        if (!current.route.remainsCurrent()) return failBinding(
            current, StandardSourceConnectionFailure.AddressChanged, "media route changed")
        val media = attachment() ?: return
        val gate = current.encoderGate ?: return
        media.prepareEncoder(gate) { prepared -> enqueue {
            if (binding() !== current || current.intentionalClose || current.streamEpoch != epoch) {
                gate.cancel(); media.cancelEncoder(gate); return@enqueue
            }
            if (!prepared) {
                gate.cancel(); media.cancelEncoder(gate)
                return@enqueue encoderGenerationFailed(current, media, "prepare")
            }
            media.activateEncoder(gate) { active -> enqueue {
                if (binding() !== current || current.intentionalClose || current.streamEpoch != epoch) {
                    gate.cancel(); media.cancelEncoder(gate); return@enqueue
                }
                if (!active) {
                    gate.cancel(); media.cancelEncoder(gate)
                    return@enqueue encoderGenerationFailed(current, media, "activate")
                }
                if (!mediaRoute.activate(current.token, current.driver::submitMedia)) return@enqueue
                current.configured = true; syncEvidence(); requestFreshKeyframe(current)
                armFirstFrameDeadline(current); publish()
            } }
        } }
    }

    private fun encoderGenerationFailed(
        current: StandardSourceRecoveryBinding,
        media: StandardSourceMediaAttachment,
        stage: String,
    ) {
        if (!current.route.remainsCurrent()) failBinding(current,
            StandardSourceConnectionFailure.AddressChanged, "media route changed during encoder $stage")
        else media.fatal("fresh encoder generation $stage failed")
    }

    private fun armFirstFrameDeadline(current: StandardSourceRecoveryBinding) {
        if (!cancellationSlots.cancelFirstFrame()) return
        cancellationSlots.firstFrameDeadline = executor.schedule(firstFrameTimeoutMs) {
            if (binding() !== current || current.intentionalClose ||
                current.sessionSnapshot.phase == StandardSourceSessionPhase.Streaming) return@schedule
            if (!current.firstFrameRetry) {
                current.firstFrameRetry = true
                requestFreshKeyframe(current)
                armFirstFrameDeadline(current)
            } else {
                attachment()?.fatal?.invoke("fresh session produced no IDR before deadline")
            }
        }
    }

    fun requestCurrentKeyframe() {
        binding()?.takeIf { it.configured && !it.intentionalClose }?.let(::requestFreshKeyframe)
    }

    fun requestFreshKeyframe(current: StandardSourceRecoveryBinding) {
        if (binding() !== current || !current.configured || current.intentionalClose) return
        syncEvidence(); current.encoderGate?.let { attachment()?.requestKeyframe?.invoke(it) }
    }
}
