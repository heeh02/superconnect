package com.superconnect.receiver
import android.app.*
import android.content.*
import android.content.res.Configuration
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.*
import android.util.Log
import java.util.concurrent.*
import java.io.*
import java.security.MessageDigest
/** Standard foreground service. Rust lifecycle generation fences every projection/codec/session callback. */
internal class StandardMediaProjectionService : Service(), StandardSourceLifecyclePlatformDriver,
    StandardProjectionStopOwner {
    // All projection, display and transition callbacks share a serial looper off the UI thread.
    private val captureThread = HandlerThread("sc-standard-projection").apply { start() }
    private val capture = Handler(captureThread.looper)
    private val captureDisplay by lazy { StandardCaptureDisplay(this) }
    private val resourcesOwner = StandardProjectionResourceStack()
    private val drainCompletions = StandardProjectionDrainCompletionOwner()
    private val drainExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "sc-standard-source-projection-drain").apply { isDaemon = true }
    }
    private val encoderCoordinator by lazy { StandardProjectionEncoderCoordinator(
        capture, drainExecutor, ::accepts, { drainStarted || finished }, ::fail,
    ) }
    @Volatile private var owned: StandardProjectionOwnedRequest? = null
    @Volatile private var lifecycle: StandardSourceLifecycleRuntime? = null
    private var recoveryOwner: StandardSourceConnectionRecoveryOwner? = null
    private var generation: ULong? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var virtualDisplayCreated = false
    private var captureConfiguration: StandardSourceVideoConfiguration? = null
    private var pendingCaptureConfiguration: StandardSourceVideoConfiguration? = null
    private val projectionConfiguration = StandardProjectionConfigurationOwner()
    private val terminal = StandardProjectionTerminal()
    @Volatile private var finished = false
    private var drainStarted = false
    private var lifecycleDrained = false
    private var resourcesDrained = false
    private var evidenceSourceToken = 0L
    override fun onBind(intent: Intent?): IBinder? = null
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val handoffId = intent?.getLongExtra(EXTRA_HANDOFF, 0) ?: 0
        if (intent?.action == StandardProjectionNotification.STOP) {
            val active = owned
            if (active == null && !finished) finishWithoutOwner()
            else if (active?.id == handoffId) requestStop("notification stop")
            return START_NOT_STICKY
        }
        if (owned != null || finished) {
            if (handoffId != 0L) StandardProjectionHandoff.failPending(
                handoffId, "投屏服务正在完成上一会话，请重试",
            )
            return START_NOT_STICKY
        }
        try {
            StandardProjectionNotification.start(this, handoffId)
        } catch (error: Throwable) {
            val reason = "前台投屏服务启动失败：${error.message ?: error.javaClass.simpleName}"
            if (handoffId != 0L) StandardProjectionHandoff.failPending(handoffId, reason)
            finishWithoutOwner()
            return START_NOT_STICKY
        }
        val accepted = StandardProjectionHandoff.consume(handoffId, this)
        if (accepted == null) {
            finishWithoutOwner()
            return START_NOT_STICKY
        }
        owned = accepted
        recoveryOwner = accepted.request.recoveryOwner
        evidenceSourceToken = AndroidDeviceEvidenceRuntime.registerSource(
            ::deviceEvidenceSourceFacts,
        )
        capture.post { startLifecycle() }
        return START_NOT_STICKY
    }
    private fun startLifecycle() {
        val runtime = try { StandardSourceLifecycleRuntime(this) } catch (error: Throwable) {
            fail("源生命周期初始化失败：${error.message ?: error.javaClass.simpleName}")
            return
        }
        lifecycle = runtime
        runCatching { runtime.start() }.onFailure {
            fail("源生命周期启动失败：${it.message ?: it.javaClass.simpleName}")
        }
    }
    override fun startDrivers(generation: ULong) {
        check(Looper.myLooper() == capture.looper)
        check(this.generation == null && generation != 0uL)
        this.generation = generation
        val request = checkNotNull(owned).request
        capture.post {
            if (!accepts(generation)) return@post
            runCatching { startProjection(request, generation) }.onFailure { error ->
                fail("投屏启动失败：${error.message ?: error.javaClass.simpleName}")
            }
        }
    }
    private fun startProjection(value: StandardProjectionRequest, generation: ULong) {
        val recovery = value.recoveryOwner
        val manager = getSystemService(MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        val projection = checkNotNull(
            manager.getMediaProjection(value.resultCode, value.permissionData)
        ) { "MediaProjection token rejected" }
        check(resourcesOwner.own { projection.stop() })
        val callback = object : MediaProjection.Callback() {
            override fun onStop() {
                if (accepts(generation)) requestStop("system projection revoked")
            }
            override fun onCapturedContentResize(width: Int, height: Int) {
                captureResized(generation, width, height)
            }
        }
        projection.registerCallback(callback, capture)
        check(resourcesOwner.own { projection.unregisterCallback(callback) })
        captureDisplay.observeLegacy(capture, resourcesOwner) { width, height ->
            captureResized(generation, width, height)
        }
        val bounds = captureDisplay.size()
        val configuration = checkNotNull(sourceConfiguration(bounds.x, bounds.y))
        projectionConfiguration.begin(generation, configuration)
        captureConfiguration = configuration
        check(resourcesOwner.own {
            check(encoderCoordinator.closeAndReport()) {
                "encoder generations did not drain"
            }
        })
        recovery.onSnapshot = { snapshot -> capture.post {
            if (!accepts(generation)) return@post
            when (snapshot.phase) {
                StandardSourceRecoveryPhase.Recovering -> owned?.let {
                    StandardProjectionHandoff.update(
                        it.id, StandardProjectionStatus(StandardProjectionPhase.Recovering))
                }
                StandardSourceRecoveryPhase.Streaming -> owned?.let {
                    StandardProjectionHandoff.update(
                        it.id, StandardProjectionStatus(StandardProjectionPhase.Streaming))
                }
                StandardSourceRecoveryPhase.Terminal ->
                    snapshot.toProjectionTerminalDecision().let { (phase, reason) ->
                        if (phase == StandardProjectionPhase.Stopped) requestStop(reason) else fail(reason) }
                else -> Unit
            }
        } }
        recovery.snapshot().takeIf { it.phase == StandardSourceRecoveryPhase.Terminal }?.let { snapshot ->
            snapshot.toProjectionTerminalDecision().let { (phase, reason) ->
                if (phase == StandardProjectionPhase.Stopped) requestStop(reason) else fail(reason) }
            return
        }
        lateinit var mediaAttachment: StandardSourceMediaAttachment
        mediaAttachment = StandardSourceMediaAttachment(
            configuration = configuration,
            prepareEncoder = { gate, complete ->
                val requestedAtNanos = System.nanoTime()
                StandardProjectionDiagnostics.prepare(gate.token, requestedAtNanos, "queued", null)
                capture.post { encoderCoordinator.prepare(StandardProjectionEncoderPrepareRequest(
                    gate, recovery, generation, mediaAttachment.configuration,
                    StandardProjectionEncoderCompletion(complete), requestedAtNanos,
                )) }
            },
            activateEncoder = { gate, complete -> capture.post {
                val result = StandardProjectionEncoderCompletion { success ->
                    complete(success)
                    if (success) queuePendingCaptureResize(recovery)
                }
                encoderCoordinator.activate(gate, generation, result) {
                    surface -> installProjectionSurface(
                        projection, surface, mediaAttachment.configuration,
                    )
                }
            } },
            requestKeyframe = { gate -> capture.post {
                encoderCoordinator.requestKeyframe(gate, generation)
            } },
            cancelEncoder = { gate -> capture.post { encoderCoordinator.cancel(gate) } },
            reconfigureEncoder = { gate, next, complete ->
                val requestedAtNanos = System.nanoTime()
                StandardProjectionDiagnostics.prepare(gate.token, requestedAtNanos, "queued", null)
                capture.post {
                    if (!accepts(generation) || !gate.isCurrent()) {
                        complete(false)
                        return@post
                    }
                    val result = StandardProjectionEncoderCompletion { success ->
                        if (success) {
                            captureConfiguration = next
                            mediaAttachment.configuration = next
                            if (pendingCaptureConfiguration == next) pendingCaptureConfiguration = null
                        }
                        complete(success)
                        if (success) queuePendingCaptureResize(recovery)
                    }
                    encoderCoordinator.prepare(StandardProjectionEncoderPrepareRequest(
                        gate, recovery, generation, next,
                        StandardProjectionEncoderCompletion { prepared ->
                            if (!prepared) result.resolve(false)
                            else encoderCoordinator.activate(gate, generation, result) {
                                surface -> installProjectionSurface(projection, surface, next)
                            }
                        },
                        requestedAtNanos,
                    ))
                }
            },
            fatal = { reason -> capture.post {
                if (accepts(generation)) fail(reason)
            } },
        )
        recovery.attachMedia(mediaAttachment)
    }
    private fun installProjectionSurface(
        projection: MediaProjection,
        surface: android.view.Surface,
        configuration: StandardSourceVideoConfiguration,
    ) {
        val display = virtualDisplay
        if (display == null) {
            check(!virtualDisplayCreated) { "MediaProjection token reused for VirtualDisplay" }
            virtualDisplayCreated = true
            val created = checkNotNull(projection.createVirtualDisplay(
                "Superconnect Standard view-only",
                configuration.width,
                configuration.height,
                resources.displayMetrics.densityDpi.coerceAtLeast(1),
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                surface,
                null,
                capture,
            )) { "VirtualDisplay creation failed" }
            check(resourcesOwner.own { created.release() })
            virtualDisplay = created
        } else {
            display.resize(
                configuration.width, configuration.height,
                resources.displayMetrics.densityDpi.coerceAtLeast(1),
            )
            display.setSurface(surface)
        }
    }
    override fun stopDrivers(generation: ULong) {
        check(this.generation == generation)
        drainOwnedRecovery {
            runCatching { lifecycle?.driversDrained(generation) }.onFailure {
                finishAfterDrainFailure()
            }
        }
    }
    override fun stopped(generation: ULong?) {
        capture.post {
            if (generation == null || generation == this.generation) {
                lifecycleDrained = true
                tryFinishStopped()
            }
        }
    }
    override fun requestStop(reason: String) {
        if (Looper.myLooper() != capture.looper) {
            capture.post { requestStop(reason) }
            return
        }
        if (finished) return
        owned?.let {
            StandardProjectionHandoff.update(it.id, StandardProjectionStatus(StandardProjectionPhase.Stopping))
        }
        StandardProjectionDiagnostics.stop(reason)
        terminal.stop(reason)
        val runtime = lifecycle
        if (runtime == null) drainWithoutRuntime()
        else runCatching { runtime.requestStop() }.onFailure { drainWithoutRuntime() }
    }
    private fun fail(reason: String) {
        if (finished) return
        terminal.fail(reason)
        requestStop(reason)
    }
    private fun finishStopped() {
        if (finished) return
        val runtime = lifecycle
        if (!resourcesDrained || !lifecycleDrained || runtime == null) return
        val freeFailure = runCatching { runtime.close() }.exceptionOrNull()
        if (freeFailure != null) {
            terminal.fail("source lifecycle free status failed")
            capture.postDelayed(::finishStopped, RESOURCE_RETRY_MS)
            return
        }
        lifecycle = null
        completeService()
    }
    private fun completeService() {
        AndroidDeviceEvidenceRuntime.unregisterSource(evidenceSourceToken)
        evidenceSourceToken = 0
        owned?.let { value ->
            StandardProjectionHandoff.update(
                value.id,
                terminal.take(),
            )
        }
        finished = true
        owned = null
        recoveryOwner?.let(StandardSourceRecoveryDrain::releaseLease)
        recoveryOwner = null
        generation = null
        captureConfiguration = null
        pendingCaptureConfiguration = null
        projectionConfiguration.clear()
        removeForeground()
        drainExecutor.shutdown()
        captureThread.quitSafely()
        stopSelf()
    }
    private fun drainWithoutRuntime() {
        drainOwnedRecovery {
            if (lifecycle == null) completeService() else finishAfterDrainFailure()
        }
    }
    /** Keeps this service/resource graph alive while the process arbiter quarantines a worker. */
    private fun drainOwnedRecovery(complete: () -> Unit) {
        if (!drainCompletions.await(complete)) return
        drainStarted = true
        encoderCoordinator.abort()
        val recovery = recoveryOwner
        if (recovery == null) drainProjectionResources()
        else StandardSourceRecoveryDrain.submitHoldingLease(recovery) {
            drainProjectionResources()
        }
    }
    private fun drainProjectionResources() {
        drainExecutor.execute {
            val drained = resourcesOwner.closeAndReport()
            if (drained) {
                capture.post {
                    encoderCoordinator.clearAfterDrain(); virtualDisplay = null
                    resourcesDrained = true; drainCompletions.drained()
                }
            } else capture.postDelayed({ drainProjectionResources() },
                RESOURCE_RETRY_MS)
        }
    }
    private fun finishAfterDrainFailure() {
        if (finished) return
        val runtime = lifecycle
        if (runtime == null) {
            capture.postDelayed(::finishAfterDrainFailure, RESOURCE_RETRY_MS)
            return
        }
        when (runCatching { runtime.snapshot().phase }.getOrNull()) {
            StandardSourceLifecyclePhase.Stopped -> {
                lifecycleDrained = true
                tryFinishStopped()
            }
            StandardSourceLifecyclePhase.Running, StandardSourceLifecyclePhase.Idle -> {
                runCatching { runtime.requestStop() }
                capture.postDelayed(::finishAfterDrainFailure, RESOURCE_RETRY_MS)
            }
            StandardSourceLifecyclePhase.Stopping -> {
                generation?.let { runCatching { runtime.driversDrained(it) } }
                capture.postDelayed(::finishAfterDrainFailure, RESOURCE_RETRY_MS)
            }
            null -> capture.postDelayed(::finishAfterDrainFailure, RESOURCE_RETRY_MS)
        }
    }
    private fun tryFinishStopped() {
        if (resourcesDrained && lifecycleDrained) finishStopped()
    }
    private fun finishWithoutOwner() {
        if (finished) return
        finished = true
        removeForeground()
        drainExecutor.shutdown()
        captureThread.quitSafely()
        stopSelf()
    }
    /**
     * Read-only, nonexported app dump seam. ActivityManager enforces the signature-level DUMP
     * permission before asynchronously dispatching here; Binder caller identity is unavailable on
     * this main-thread callback, so an in-app getCallingUid gate would reject legitimate adb shell.
     */
    protected override fun dump(
        fd: FileDescriptor,
        writer: PrintWriter,
        args: Array<out String>,
    ) {
        writer.println("$EVIDENCE_PREFIX ${AndroidDeviceEvidenceRuntime.dump(args)}")
    }
    private fun deviceEvidenceSourceFacts(): AndroidDeviceEvidenceSourceFacts? {
        val request = owned?.request ?: return null
        val lifecycleSnapshot = runCatching { lifecycle?.snapshot() }.getOrNull() ?: return null
        val evidence = request.recoveryOwner.evidenceSnapshot() ?: return null
        val sourceSession = evidence.session
        val binding = evidence.binding
        val ledger = evidence.ledger
        val activeGeneration = lifecycleSnapshot.activeGeneration?.toLong() ?: return null
        if (lifecycleSnapshot.phase != StandardSourceLifecyclePhase.Running ||
            sourceSession.phase != StandardSourceSessionPhase.Streaming) return null
        return AndroidDeviceEvidenceSourceFacts(
            sessionGeneration = sourceSession.generation,
            lifecycleGeneration = activeGeneration,
            streamEpoch = ledger.streamEpoch,
            inputPolicy = when (evidence.inputPolicy) {
                IntentV2InputPolicy.ViewOnly -> "view_only"
                IntentV2InputPolicy.RemoteControl -> "remote_control"
                IntentV2InputPolicy.RequestControl -> "request_control"
            },
            localPeerIdSha256 = sha256(binding.localPeerId),
            remotePeerIdSha256 = sha256(binding.remotePeerId),
            targetHostSha256 = sha256(binding.targetHost),
            targetPort = binding.targetPort,
            transportBindingSha256 = evidence.transportBindingSha256,
            ledgerActive = ledger.active,
            ledgerFaulted = ledger.faulted,
            encoded = ledger.encoded,
            reliableSubmitted = ledger.reliableSubmitted,
            auxiliarySubmitted = ledger.auxiliarySubmitted,
            dropped = ledger.dropped,
            pending = ledger.pending,
        )
    }
    private fun sha256(value: String): String = MessageDigest.getInstance("SHA-256")
        .digest(value.toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(it) }
    private fun queuePendingCaptureResize(recovery: StandardSourceConnectionRecoveryOwner) {
        val pending = pendingCaptureConfiguration ?: return
        if (pending == captureConfiguration) {
            pendingCaptureConfiguration = null
            return
        }
        recovery.reconfigureMedia(pending)
    }
    private fun captureResized(generation: ULong, width: Int, height: Int) {
        if (!accepts(generation)) return
        val next = sourceConfiguration(width, height) ?: return
        if (!projectionConfiguration.observe(generation, next)) return
        pendingCaptureConfiguration = next
        Log.i(TAG, "captured content resized ${next.width}x${next.height}; replacing encoder")
        recoveryOwner?.reconfigureMedia(next)
    }
    private fun sourceConfiguration(rawWidth: Int, rawHeight: Int): StandardSourceVideoConfiguration? {
        return standardSourceCaptureConfiguration(rawWidth, rawHeight, MAX_LONG_EDGE, FRAME_RATE)
    }
    private fun accepts(value: ULong): Boolean = runCatching {
        lifecycle?.acceptsCallback(value) == true
    }.getOrDefault(false)
    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (Build.VERSION.SDK_INT < 34) capture.post {
            val current = generation ?: return@post
            if (!projectionConfiguration.onConfigurationChanged()) return@post
            val size = captureDisplay.size()
            captureResized(current, size.x, size.y)
        }
    }
    private fun removeForeground() {
        if (Build.VERSION.SDK_INT >= 24) stopForeground(STOP_FOREGROUND_REMOVE)
        else @Suppress("DEPRECATION") stopForeground(true)
    }
    override fun onDestroy() {
        AndroidDeviceEvidenceRuntime.unregisterSource(evidenceSourceToken)
        evidenceSourceToken = 0
        if (!finished && owned == null) finishWithoutOwner()
        else if (!finished) requestStop("service destroyed")
        super.onDestroy()
    }
    companion object {
        private const val ACTION_START = "com.superconnect.receiver.standard.PROJECTION_START"
        private const val EXTRA_HANDOFF = StandardProjectionNotification.HANDOFF
        private const val MAX_LONG_EDGE = 1920
        private const val FRAME_RATE = 30
        private const val RESOURCE_RETRY_MS = 25L
        private const val EVIDENCE_PREFIX = "SC_ANDROID_DEVICE_EVIDENCE_V2"
        private const val TAG = "SCProjection"

        fun launch(context: Context, request: StandardProjectionRequest): Long? {
            val id = StandardProjectionHandoff.publishOrClose(request) ?: return null
            val intent = Intent(context, StandardMediaProjectionService::class.java)
                .setAction(ACTION_START).putExtra(EXTRA_HANDOFF, id)
            return try {
                if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(intent)
                else context.startService(intent)
                id
            } catch (error: Throwable) {
                StandardProjectionHandoff.failPending(
                    id, "前台投屏服务启动失败：${error.message ?: error.javaClass.simpleName}",
                )
                null
            }
        }
        @Suppress("UNUSED_PARAMETER")
        fun stop(context: Context, reason: String) = StandardProjectionHandoff.stopCurrent(reason)
    }
}
