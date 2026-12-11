package com.superconnect.receiver

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.graphics.Path
import android.app.KeyguardManager
import android.os.Handler
import android.os.Looper
import android.view.accessibility.AccessibilityEvent
import com.superconnect.protocol.InputEvent
import com.superconnect.protocol.InputType
import kotlin.math.max
import kotlin.math.min

/**
 * Root-composition-only OS effect for the already-authenticated Source INPUT contract.
 * It never owns capability negotiation or treats dispatchGesture admission as completion.
 */
internal class StandardControlAccessibilityService : AccessibilityService() {
    private val main = Handler(Looper.getMainLooper())
    private var activePointer: ActivePointer? = null
    private var nextOperation = 0L
    private var activeOperation = 0L
    private var sessionGeneration = 0L
    private val inFlight = mutableSetOf<GestureOperation>()
    private val invalidThrough = java.util.concurrent.atomic.AtomicLong(0L)

    override fun onServiceConnected() {
        super.onServiceConnected()
        activeInstance = this
        pendingInvalidThrough.get().takeIf { it > 0 }?.let(::invalidateLease)
        notifyStateChanged()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) = Unit

    override fun onInterrupt() = detach(this)

    override fun onUnbind(intent: android.content.Intent?): Boolean {
        detach(this)
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        detach(this)
        super.onDestroy()
    }

    private fun accept(event: InputEvent, lease: Long): Boolean {
        if (Looper.myLooper() === Looper.getMainLooper()) return acceptOnMain(event, lease)
        if (!isLeaseValid(lease)) return false
        main.post { acceptOnMain(event, lease) }
        return true // queue admission only; GestureResultCallback owns OS completion.
    }

    private fun acceptOnMain(event: InputEvent, lease: Long): Boolean {
        if (!isLeaseValid(lease) || activeInstance !== this) return false
        val keyguard = getSystemService(KEYGUARD_SERVICE) as? KeyguardManager
        if (keyguard?.isKeyguardLocked == true || keyguard?.isDeviceLocked == true) {
            detach(this)
            return false
        }
        val metrics = resources.displayMetrics
        val width = metrics.widthPixels.coerceAtLeast(1).toFloat()
        val height = metrics.heightPixels.coerceAtLeast(1).toFloat()
        val x = (event.x.coerceIn(0f, 1f) * width)
        val y = (event.y.coerceIn(0f, 1f) * height)
        return when (event.type) {
            InputType.TOUCH_DOWN.value -> {
                activeOperation = nextOperation()
                activePointer = ActivePointer(
                    event.pointerId, x, y, x, y, event.timestampMs,
                    sessionGeneration, activeOperation,
                )
                true
            }
            InputType.TOUCH_MOVE.value -> {
                val active = activePointer?.takeIf { it.id == event.pointerId } ?: return false
                active.lastX = x; active.lastY = y
                true
            }
            InputType.TOUCH_UP.value -> {
                val active = activePointer?.takeIf { it.id == event.pointerId } ?: return false
                activePointer = null
                dispatchStroke(
                    active.startX, active.startY, x, y,
                    event.timestampMs - active.startTimeMs,
                    active.operation, active.generation,
                )
            }
            InputType.SCROLL.value -> {
                val startX = x
                val startY = y
                val endX = (startX + event.scrollX.coerceIn(-1_000f, 1_000f)).coerceIn(0f, width)
                val endY = (startY + event.scrollY.coerceIn(-1_000f, 1_000f)).coerceIn(0f, height)
                dispatchStroke(startX, startY, endX, endY, 100L,
                    nextOperation(), sessionGeneration)
            }
            InputType.HOVER.value -> true
            InputType.ZOOM.value, InputType.KEY_DOWN.value, InputType.KEY_UP.value -> false
            else -> false
        }
    }

    private fun dispatchStroke(
        startX: Float,
        startY: Float,
        endX: Float,
        endY: Float,
        durationMs: Long,
        operation: Long,
        generation: Long,
    ): Boolean {
        val path = Path().apply {
            moveTo(startX, startY)
            lineTo(endX, endY)
        }
        val stroke = GestureDescription.StrokeDescription(
            path, 0L, max(1L, min(500L, durationMs)),
        )
        inFlight += GestureOperation(operation, generation)
        val accepted = runCatching {
            dispatchGesture(
                GestureDescription.Builder().addStroke(stroke).build(),
                object : GestureResultCallback() {
                    override fun onCompleted(gestureDescription: GestureDescription?) {
                        finishGesture(operation, generation)
                    }
                    override fun onCancelled(gestureDescription: GestureDescription?) {
                        finishGesture(operation, generation)
                    }
                },
                null,
            )
        }.getOrDefault(false)
        if (!accepted) inFlight.remove(GestureOperation(operation, generation))
        return accepted
    }

    private fun finishGesture(operation: Long, generation: Long) {
        inFlight.remove(GestureOperation(operation, generation))
        if (operation == activeOperation && generation == sessionGeneration) {
            activeOperation = 0L
        }
    }

    private fun reset(reason: String) {
        if (Looper.myLooper() !== Looper.getMainLooper()) {
            main.post { reset(reason) }
            return
        }
        sessionGeneration = if (sessionGeneration == Long.MAX_VALUE) 1L else sessionGeneration + 1L
        activeOperation = 0L
        activePointer = null
        // The reason is deliberately not logged with peer/session identifiers.
        if (reason.isBlank()) Unit
    }

    private data class ActivePointer(
        val id: Int,
        val startX: Float,
        val startY: Float,
        var lastX: Float,
        var lastY: Float,
        val startTimeMs: Long,
        val generation: Long,
        val operation: Long,
    )

    private data class GestureOperation(val operation: Long, val generation: Long)

    private fun nextOperation(): Long {
        nextOperation = if (nextOperation == Long.MAX_VALUE) 1L else nextOperation + 1L
        return nextOperation
    }

    companion object {
        @Volatile private var activeInstance: StandardControlAccessibilityService? = null
        private val stateObservers = java.util.concurrent.CopyOnWriteArraySet<() -> Unit>()
        private val pendingInvalidThrough = java.util.concurrent.atomic.AtomicLong(0L)

        fun isConnected(): Boolean = activeInstance != null

        fun dispatch(event: InputEvent, lease: Long): Boolean =
            activeInstance?.accept(event, lease) == true

        fun reset(reason: String) { activeInstance?.reset(reason) }

        fun invalidateLease(lease: Long) {
            if (lease <= 0) return
            pendingInvalidThrough.accumulateAndGet(lease, ::maxOf)
            activeInstance?.invalidateLease(lease)
        }

        fun observeState(observer: () -> Unit) { stateObservers += observer }
        fun removeStateObserver(observer: () -> Unit) { stateObservers -= observer }

        private fun detach(instance: StandardControlAccessibilityService) {
            if (activeInstance === instance) activeInstance = null
            instance.reset("service_detached")
            notifyStateChanged()
        }

        private fun notifyStateChanged() { stateObservers.forEach { it() } }
    }

    private fun isLeaseValid(lease: Long): Boolean = lease > invalidThrough.get()

    private fun invalidateLease(lease: Long) {
        if (lease <= 0) return
        invalidThrough.accumulateAndGet(lease, ::maxOf)
        reset("lease_invalidated")
    }
}

/** Local per-session consent and OS-service gate; standard composition never enables it. */
internal class AndroidSourceControlBridge(
    private val rootControlOptIn: Boolean,
) : AutoCloseable {
    private var consented = false
    private var closed = false
    private var remoteInvalidated = false
    private var leaseId = nextLease()
    private val stateObserver: () -> Unit = { serviceStateChanged() }
    @Volatile var onRemoteControlInvalidated: ((String) -> Unit)? = null
    @Volatile private var sessionInvalidation: ((String) -> Unit)? = null

    init {
        if (rootControlOptIn) StandardControlAccessibilityService.observeState(stateObserver)
    }

    @Synchronized fun setConsent(value: Boolean) {
        if (closed) return
        consented = value
        if (!value) invalidateRemoteControl("consent_revoked")
        else if (serviceConnected()) remoteInvalidated = false
    }

    @Synchronized fun serviceConnected(): Boolean =
        rootControlOptIn && !closed && StandardControlAccessibilityService.isConnected()

    @Synchronized fun negotiatedProfileAllowed(): Boolean =
        rootControlOptIn && !closed && consented && StandardControlAccessibilityService.isConnected()

    fun dispatch(event: InputEvent): Boolean {
        val lease = synchronized(this) {
            if (closed || !negotiatedProfileAllowed()) return false
            leaseId
        }
        return StandardControlAccessibilityService.dispatch(event, lease)
    }

    fun reset(reason: String) {
        val oldLease = synchronized(this) {
            if (closed) return
            val old = leaseId
            leaseId = nextLease()
            old
        }
        StandardControlAccessibilityService.invalidateLease(oldLease)
        StandardControlAccessibilityService.reset(reason)
    }

    fun bindSessionInvalidation(callback: ((String) -> Unit)?) {
        sessionInvalidation = callback
    }

    private fun serviceStateChanged() {
        if (!closed && consented && !serviceConnected()) {
            invalidateRemoteControl("accessibility_unavailable")
        }
    }

    private fun invalidateRemoteControl(reason: String) {
        val oldLease = synchronized(this) {
            if (remoteInvalidated) return
            remoteInvalidated = true
            val old = leaseId
            leaseId = nextLease()
            old
        }
        StandardControlAccessibilityService.invalidateLease(oldLease)
        StandardControlAccessibilityService.reset(reason)
        onRemoteControlInvalidated?.invoke(reason)
        sessionInvalidation?.invoke(reason)
    }

    @Synchronized override fun close() {
        if (closed) return
        val oldLease = leaseId
        closed = true
        consented = false
        leaseId = nextLease()
        StandardControlAccessibilityService.invalidateLease(oldLease)
        if (rootControlOptIn) StandardControlAccessibilityService.removeStateObserver(stateObserver)
        reset("source_closed")
    }

    private companion object {
        private val leaseSource = java.util.concurrent.atomic.AtomicLong(0L)
        private fun nextLease(): Long = leaseSource.updateAndGet {
            if (it == Long.MAX_VALUE) 1L else it + 1L
        }
    }
}
