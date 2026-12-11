package com.superconnect.receiver
import android.app.*
import android.content.*
import android.content.pm.ServiceInfo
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
    private val main = Handler(Looper.getMainLooper())
    private val resourcesOwner = StandardProjectionResourceStack()
    private val drainCompletions = StandardProjectionDrainCompletionOwner()
    private val drainExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "sc-standard-source-projection-drain").apply { isDaemon = true }
    }
    private val encoderCoordinator by lazy { StandardProjectionEncoderCoordinator(
        main, drainExecutor, ::accepts, { drainStarted || finished }, ::fail,
    ) }
    private var owned: StandardProjectionOwnedRequest? = null
    private var lifecycle: StandardSourceLifecycleRuntime? = null
    private var recoveryOwner: StandardSourceConnectionRecoveryOwner? = null
    private var generation: ULong? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var virtualDisplayCreated = false
    private var captureConfiguration: StandardSourceVideoConfiguration? = null
    private var pendingCaptureConfiguration: StandardSourceVideoConfiguration? = null
    private val projectionConfiguration = StandardProjectionConfigurationOwner()
    private val terminal = StandardProjectionTerminal()
    private var finished = false
    private var drainStarted = false
    private var lifecycleDrained = false
    private var resourcesDrained = false
    private var evidenceSourceToken = 0L
    override fun onBind(intent: Intent?): IBinder? = null
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val handoffId = intent?.getLongExtra(EXTRA_HANDOFF, 0) ?: 0
        if (owned != null || finished) {
            if (handoffId != 0L) StandardProjectionHandoff.failPending(
                handoffId, "投屏服务正在完成上一会话，请重试",
            )
            return START_NOT_STICKY
        }
        try {
            startForegroundBeforeProjection()
        } catch (error: Throwable) {
            val reason = "前台投屏服务启动失败：${error.message ?: error.javaClass.simpleName}"
            if (handoffId != 0L) StandardProjectionHandoff.failPending(handoffId, reason)
            finished = true
            stopSelf()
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
        val runtime = try { StandardSourceLifecycleRuntime(this) } catch (error: Throwable) {
            fail("源生命周期初始化失败：${error.message ?: error.javaClass.simpleName}")
            return START_NOT_STICKY
        }
        lifecycle = runtime
        runCatching { runtime.start() }.onFailure {
            fail("源生命周期启动失败：${it.message ?: it.javaClass.simpleName}")
        }
        return START_NOT_STICKY
    }
    override fun startDrivers(generation: ULong) {
        check(Looper.myLooper() == Looper.getMainLooper())
        check(this.generation == null && generation != 0uL)
        this.generation = generation
        val request = checkNotNull(owned).request
        main.post {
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
                if (!accepts(generation)) return
                val next = sourceConfiguration(width, height) ?: return
                if (next == captureConfiguration && pendingCaptureConfiguration == null) return
                pendingCaptureConfiguration = next
                Log.i(TAG, "captured content resized ${next.width}x${next.height}; replacing encoder")
                recovery.reconfigureMedia(next)
            }
        }
        projection.registerCallback(callback, main)
        check(resourcesOwner.own { projection.unregisterCallback(callback) })
        val configuration = sourceConfiguration()
        // Ordinary launcher/IME configuration changes keep this projection alive. Android 14+
        // reports actual captured-content geometry separately; that callback replaces only the
        // encoder/video_config inside this authenticated session.
        projectionConfiguration.begin(generation, configuration)
        captureConfiguration = configuration
        check(resourcesOwner.own {
            check(encoderCoordinator.closeAndReport()) {
                "encoder generations did not drain"
            }
        })
        recovery.onSnapshot = { snapshot -> main.post {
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
                main.post { encoderCoordinator.prepare(StandardProjectionEncoderPrepareRequest(
                    gate, recovery, generation, mediaAttachment.configuration,
                    StandardProjectionEncoderCompletion(complete), requestedAtNanos,
                )) }
            },
            activateEncoder = { gate, complete -> main.post {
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
            requestKeyframe = { gate -> main.post {
                encoderCoordinator.requestKeyframe(gate, generation)
            } },
            cancelEncoder = { gate -> main.post { encoderCoordinator.cancel(gate) } },
            reconfigureEncoder = { gate, next, complete ->
                val requestedAtNanos = System.nanoTime()
                StandardProjectionDiagnostics.prepare(gate.token, requestedAtNanos, "queued", null)
                main.post {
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
            fatal = { reason -> main.post {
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
                main,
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
        main.post {
            if (generation == null || generation == this.generation) {
                lifecycleDrained = true
                tryFinishStopped()
            }
        }
    }
    override fun requestStop(reason: String) {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            main.post { requestStop(reason) }
            return
        }
        if (finished) return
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
            main.postDelayed(::finishStopped, RESOURCE_RETRY_MS)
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
        owned = null
        recoveryOwner?.let(StandardSourceRecoveryDrain::releaseLease)
        recoveryOwner = null
        finished = true
        generation = null
        captureConfiguration = null
        pendingCaptureConfiguration = null
        projectionConfiguration.clear()
        removeForeground()
        drainExecutor.shutdown()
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
                main.post {
                    encoderCoordinator.clearAfterDrain(); virtualDisplay = null
                    resourcesDrained = true; drainCompletions.drained()
                }
            } else main.postDelayed({ drainProjectionResources() },
                RESOURCE_RETRY_MS)
        }
    }
    private fun finishAfterDrainFailure() {
        if (finished) return
        val runtime = lifecycle
        if (runtime == null) {
            main.postDelayed(::finishAfterDrainFailure, RESOURCE_RETRY_MS)
            return
        }
        when (runCatching { runtime.snapshot().phase }.getOrNull()) {
            StandardSourceLifecyclePhase.Stopped -> {
                lifecycleDrained = true
                tryFinishStopped()
            }
            StandardSourceLifecyclePhase.Running, StandardSourceLifecyclePhase.Idle -> {
                runCatching { runtime.requestStop() }
                main.postDelayed(::finishAfterDrainFailure, RESOURCE_RETRY_MS)
            }
            StandardSourceLifecyclePhase.Stopping -> {
                generation?.let { runCatching { runtime.driversDrained(it) } }
                main.postDelayed(::finishAfterDrainFailure, RESOURCE_RETRY_MS)
            }
            null -> main.postDelayed(::finishAfterDrainFailure, RESOURCE_RETRY_MS)
        }
    }
    private fun tryFinishStopped() {
        if (resourcesDrained && lifecycleDrained) finishStopped()
    }
    private fun finishWithoutOwner() {
        if (finished) return
        finished = true
        removeForeground()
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
    private fun sourceConfiguration(): StandardSourceVideoConfiguration {
        val metrics = resources.displayMetrics
        return checkNotNull(sourceConfiguration(metrics.widthPixels, metrics.heightPixels))
    }
    private fun sourceConfiguration(rawWidth: Int, rawHeight: Int): StandardSourceVideoConfiguration? {
        return standardSourceCaptureConfiguration(rawWidth, rawHeight, MAX_LONG_EDGE, FRAME_RATE)
    }
    private fun accepts(value: ULong): Boolean = runCatching {
        lifecycle?.acceptsCallback(value) == true
    }.getOrDefault(false)
    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (projectionConfiguration.onConfigurationChanged()) {
            // Do not stop the FGS here. MediaProjection.Callback owns actual captured-content
            // resize and queues same-session video_config/encoder replacement when supported.
            Log.i(TAG, "configuration changed; retaining projection until captured-content resize")
            return
        }
    }
    private fun startForegroundBeforeProjection() {
        val manager = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) manager.createNotificationChannel(NotificationChannel(
            CHANNEL_ID, "Superconnect 投屏", NotificationManager.IMPORTANCE_LOW,
        ))
        val pending = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL_ID)
            else @Suppress("DEPRECATION") Notification.Builder(this)
        notification.setSmallIcon(android.R.drawable.stat_sys_upload)
            .setContentTitle("Superconnect 正在投屏")
            .setContentText("仅观看 · H.264 可靠直连")
            .setOngoing(true)
            .setContentIntent(pending)
        if (Build.VERSION.SDK_INT >= 29) startForeground(
            NOTIFICATION_ID, notification.build(),
            ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION,
        ) else startForeground(NOTIFICATION_ID, notification.build())
    }
    private fun removeForeground() {
        if (Build.VERSION.SDK_INT >= 24) stopForeground(STOP_FOREGROUND_REMOVE)
        else @Suppress("DEPRECATION") stopForeground(true)
    }
    override fun onDestroy() {
        AndroidDeviceEvidenceRuntime.unregisterSource(evidenceSourceToken)
        evidenceSourceToken = 0
        if (!finished) requestStop("service destroyed")
        super.onDestroy()
    }
    companion object {
        private const val ACTION_START = "com.superconnect.receiver.standard.PROJECTION_START"
        private const val EXTRA_HANDOFF = "handoff"
        private const val CHANNEL_ID = "superconnect_standard_projection"
        private const val NOTIFICATION_ID = 8601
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
