package com.superconnect.receiver
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.util.Log
import android.view.*
import android.view.ViewGroup.LayoutParams.*
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.TextView
private const val TAG = "SCRecv"
private const val MAX_DECODER_RECOVERY_ATTEMPTS = 2
class MainActivity : Activity(), SurfaceHolder.Callback {
    private var listenerOwner: ReceiverListenerOwner? = null
    private var commercialLocked = false
    private var runtimeStarted = false
    private var commercialComposition: AndroidCommercialComposition? = null
    private var sessionHost: ReceiverSessionHost? = null
    private var wireless: WirelessService? = null
    private val pairingDialog = ReceiverPairingDialog(this)
    internal val windowController = ReceiverWindowController(this)
    internal lateinit var statusView: TextView
    private lateinit var surfaceView: SurfaceView
    private val lifecycleLock = Any()
    private var surface: Surface? = null
    private var decoder: VideoDecoder? = null
    private val receiverProgress = ReceiverProgressRuntime()
    private val receiverRecovery = ReceiverMediaRecoveryLifecycle(
        receiverProgress,
        sendRecoveryControl = { type, identity -> sessionHost?.sendRecoveryControl(type, identity) },
        replaceDecoder = {
            resetDecoder(advanceGeneration = false)
            maybeCreateDecoder(preserveGeneration = true)
        },
    )
    internal var receiverPresentation: AndroidReceiverPresentationOwner? = null
    private val receiverProgressFeedback = ReceiverProgressFeedbackController(receiverProgress,
        { generation, json -> sessionHost?.trySendReceiverProgress(generation, json) == true },
        { videoSync.isAwaitingKeyframe || decoder?.isStalled == true })
    private val receiverSession = ReceiverAuthorizedSessionLifecycle(
        ReceiverSessionGenerationGate(), receiverProgressFeedback, receiverRecovery,
        resetDecoder = { resetDecoder(false) },
    )
    private var cfgW = 0; private var cfgH = 0
    private var cfgMime = "video/avc"
    private val videoSync = VideoSyncGate()
    private val decoderFailure = ReceiverDecoderFailureController(
        lifecycleLock, MAX_DECODER_RECOVERY_ATTEMPTS,
        { isFinishing || isDestroyed }, { action -> runOnUiThread(action) }, { decoder === it },
        { resetDecoder(it) }, ::maybeCreateDecoder,
        { receiverPresentation?.publishMediaRecovery(ReceiverPresentationReason.DecoderFatal); sessionHost?.requestKeyframeFromActive() },
        { receiverPresentation?.publishMediaFailure(ReceiverPresentationReason.DecoderRebuildFailed) },
        { Log.w(TAG, it) },
    )
    private val decoderFactory = ReceiverMediaDecoderFactory(
        receiverRecovery,
        publishRecovery = { receiverPresentation?.publishMediaRecovery(ReceiverPresentationReason.DecoderBacklog) }, requestKeyframe = { sessionHost?.requestKeyframeFromActive() },
        publishPresented = { receiverPresentation?.publishAnchorPresented() }, publishProgress = { receiverProgressFeedback.publishNow() },
        onFatal = decoderFailure::onFatal,
        onCreateFailure = { generation, error -> Log.e(TAG, "decoder create FAILED", error)
            receiverProgress.fatal(generation, ReceiverProgressFatalReason.Decoder); receiverProgressFeedback.publishNow()
            videoSync.onDecoderStopped(); decoder = null },
    )
    private var productRuntimeToken = 0L
    private val receiverRuntimeFacts by lazy {
        ReceiverRuntimeFactsOwner(
            localPeerId = { DeviceInfo.peerId(this) },
            sessionHost = { sessionHost },
            progress = receiverProgress,
            input = { inputSender },
        )
    }
    private lateinit var root: FrameLayout
    private lateinit var localInputFeedback: LocalInputFeedback
    internal var internalRootControl = false
    private val workspaceChrome by lazy { // Standard composition keeps createWorkspaceChrome(this) path.
        createWorkspaceChromeForRuntime()
    }
    @Volatile private var productLowLatencyEnabled = false
    private var vW = 0   // last video_config width/height (for aspect-correct sizing)
    private var vH = 0
    internal lateinit var receiverDisplayController: ReceiverDisplayModeController
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        actionBar?.hide()   // no "Superconnect" title bar — full-bleed video
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        root = FrameLayout(this).apply { setBackgroundColor(SuperconnectTheme.videoBackdrop) }
        surfaceView = SurfaceView(this).also { it.holder.addCallback(this) }
        root.addView(surfaceView, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT, Gravity.CENTER))
        root.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ ->
            if (::receiverDisplayController.isInitialized) receiverDisplayController.onRootLayout() }
        statusView = TextView(this).apply {
            textSize = SuperconnectTheme.bodySize; gravity = Gravity.CENTER
            setTextColor(SuperconnectTheme.primaryText); setBackgroundColor(SuperconnectTheme.canvas)
            val inset = px(SuperconnectTheme.padding)
            setPadding(inset, inset, inset, inset); setLineSpacing(0f, 1.3f)
        }
        root.addView(statusView, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT))
        setContentView(root)
        val internalRootAccess = InternalRootAccessPolicy.enabled(
                flag = BuildConfig.SC_INTERNAL_ROOT_ACCESS,
                debug = BuildConfig.DEBUG,
                applicationId = BuildConfig.APPLICATION_ID,
                flavor = BuildConfig.FLAVOR,
            )
        val internalRootSourceAccess = InternalRootAccessPolicy.sourceEnabled(
            access = internalRootAccess,
            sourceFlag = BuildConfig.SC_INTERNAL_ROOT_SOURCE_ACCESS,
        )
        internalRootControl = InternalRootAccessPolicy.controlEnabled(
            access = internalRootAccess,
            controlFlag = BuildConfig.SC_INTERNAL_ROOT_CONTROL_ACCESS,
        )
        if (internalRootAccess) {
            commercialLocked = false
            Log.i(TAG, "composition=superconnect_root internal access source=$internalRootSourceAccess")
            startAuthorizedRuntime(sourceAuthorized = internalRootSourceAccess)
            return
        }
        val composition = AndroidCommercialComposition(this)
        commercialComposition = composition
        commercialLocked = true
        composition.initializeStandardRuntime(
            root, intent?.dataString, { runtimeStarted }, { commercialLocked = it },
            ::startAuthorizedRuntime, ::stopAuthorizedRuntime,
            { source -> workspaceChrome.setCommercialAuthorized(true)
                workspaceChrome.setSourceAuthorized(source) },
        )
    }

    private fun startAuthorizedRuntime(sourceAuthorized: Boolean) {
        if (runtimeStarted || commercialLocked) return
        runtimeStarted = true
        workspaceChrome.setCommercialAuthorized(true)
        workspaceChrome.setSourceAuthorized(sourceAuthorized)
        localInputFeedback = AndroidProductFeatures.createLocalInputFeedback()
        localInputFeedback.attach(root) { decoder?.isStalled == true }
        receiverDisplayController = ReceiverDisplayModeController(
            this, root, surfaceView, workspaceChrome, windowController, ::showControlPanel,
            onExitedFullscreen = { hideControlPanel(); localInputFeedback.endStroke() },
        )
        val presentation = try {
            AndroidReceiverPresentationOwner(
                inputReturnSupported = true,
                activeGeneration = { sessionHost?.activePeerId()?.takeIf { it > 0 }?.toLong() ?: 0L },
                publishSnapshot = { snapshot ->
                    runOnUiThread { receiverDisplayController.renderPresentation(snapshot, statusView) }
                },
                logFailure = { error ->
                    Log.e(TAG, "Rust receiver presentation rejected malformed platform fact", error)
                },
            )
        } catch (error: Throwable) {
            Log.e(TAG, "mandatory Rust receiver presentation unavailable", error)
            statusView.text = "接收端核心不可用\n请更新或重新安装 Superconnect"
            statusView.contentDescription = "接收端核心不可用"
            return
        }
        receiverPresentation = presentation
        receiverDisplayController.renderPresentation(presentation.snapshot(), statusView)
        receiverProgress.onPhaseChanged = { snapshot -> presentation.publishProgress(snapshot) }
        val caps = DeviceInfo.caps(this)
        val wl = WirelessService(this) { Log.i(TAG, "[wl] $it") }
        wl.onPairingRequest = { _, name, promptId ->
            runOnUiThread { pairingDialog.show(name, promptId, wl::respondPairing) }
        }
        wl.onPairingDismiss = { runOnUiThread { pairingDialog.dismiss() } }
        wireless = wl
        Log.i(TAG, "composition=${AndroidProductFeatures.compositionMarker}")
        Log.i(TAG, "caps ${caps.screenWidth}x${caps.screenHeight}@${caps.scale} wired 127.0.0.1:8888")
        val host = ReceiverSessionHost(
            caps = caps,
            deviceName = DeviceInfo.deviceName(),
            peerId = DeviceInfo.peerId(this),
            authorizedCapabilities = ProductPolicy.authorizedCapabilityBits,
            intentProductProfileV2 = ProductPolicy.intentProductProfileV2,
            trustGate = { pid, name, local, ownerId, hasMacEphPub, onPromptStarted, onResult ->
                wl.evaluate(pid, name, local, ownerId, hasMacEphPub, onPromptStarted, onResult)
            },
            log = { Log.i(TAG, "[sess] $it") },
        )
        host.onPeerClosed = { ownerId -> wl.cancelPairing(ownerId) }
        host.onRecoveryAnchor = { identity ->
            synchronized(lifecycleLock) {
                if (receiverRecovery.onMarker(identity) == DecoderStart.Failed) {
                    receiverPresentation?.publishMediaFailure(ReceiverPresentationReason.DecoderRebuildFailed)
                }
            }
        }
        lateinit var owner: ReceiverListenerOwner
        owner = ReceiverListenerOwner(
            listeners = ReceiverListeners(host::accept) { Log.i(TAG, "[tcp] $it") },
            wireless = wl,
            mainHandler = android.os.Handler(android.os.Looper.getMainLooper()),
            runOnUiThread = { action -> runOnUiThread(action) },
            onPresentationFact = ::applyPresentationFact,
            logWarning = { Log.w(TAG, it) },
        )
        val ownership = InputOwnershipRuntime(
            sendRemoteReset = host::sendInputReset,
            onStateChanged = { _, state -> presentation.publishInput(state) },
            onFatal = { _, _ -> presentation.publishInputFailure() },
        )
        inputOwnership = ownership
        val sender = InputSender(host::trySendToActive, ownership)
        inputSender = sender
        val kb = KeyboardHandler(sender) { ownership.escapeGesture("right_alt") }; keyboard = kb
        val rt = InputRouter(sender,
            { floatArrayOf(surfaceView.left.toFloat(), surfaceView.top.toFloat(),
                surfaceView.width.toFloat(), surfaceView.height.toFloat()) },
            fingerAsPen = { fingerAsPen },
            drawingMode = { drawingMode })
        router = rt
        root.setOnTouchListener { _, event ->
            if (!receiverDisplayController.inputCaptureEnabled()) {
                false
            } else if (inputDisabled) {
                true
            } else {
                localInputFeedback.onTouch(
                    event,
                    productLowLatencyEnabled,
                    fingerAsPen,
                    drawingMode,
                    surfaceView,
                )
                rt.onTouch(event)
            }
        }
        val ime = ImeCatcher(this, onText = { kb.commitText(it) }, onBackspace = { kb.backspace(it) },
            onKey = { kb.onKeyEvent(it) })
        imeCatcher = ime
        root.addView(ime, FrameLayout.LayoutParams(1, 1))
        addFloatingBall()
        windowController.showFirstRunHint(root, ::px)
        workspaceChrome.attach(root)
        host.onPresentationFact = ::applyPresentationFact
        host.onAuthorized = { authorized, generation ->
            if (authorized) ownership.begin(generation) else ownership.connectionLost(generation)
            receiverRuntimeFacts.authorized(generation, authorized)
            if (authorized) {
                synchronized(lifecycleLock) {
                    check(receiverSession.begin(generation)) { "receiver progress runtime did not begin" }
                }
            }
            else if (receiverProgressFeedback.endSession(generation)) {
                runOnUiThread {
                    val shouldClean = synchronized(lifecycleLock) {
                        receiverSession.endIfCurrent(generation)
                    }
                    if (shouldClean) localInputFeedback.clear()
                }
            }
        }
        host.onVideoConfig = { width, height, codec, _, lowLatency -> onVideoConfig(width, height, codec, lowLatency) }
        host.onVideo = ::onVideo
        sessionHost = host
        productRuntimeToken = AndroidProductFeatures.registerReceiverRuntime(receiverRuntimeFacts.provider)
        listenerOwner = owner
        owner.start()
    }
    private var frameCount = 0
    private var router: InputRouter? = null
    private var keyboard: KeyboardHandler? = null
    private var imeCatcher: ImeCatcher? = null
    private var inputOwnership: InputOwnershipRuntime? = null
    private var inputSender: InputSender? = null
    private val keyboardController = ReceiverKeyboardController(this)
    private var fingerAsPen = false     // 手指当笔: finger emits PEN ink (write on any device)
    private var drawingMode = false     // 绘画模式(触控笔): palm-reject fingers while the stylus is active
    private var inputDisabled = false   // 暂停输入: swallow screen touches (operate the tablet itself)
    private var ballHidden = false      // 隐藏悬浮球: fade the ball out (kept long-pressable to restore)
    private var floatingBall: FloatingBall? = null
    private var controlPanel: ControlPanel? = null
    private var lastCodec = ""
    private fun px(v: Int) = (v * resources.displayMetrics.density).toInt()
    override fun dispatchKeyEvent(event: KeyEvent): Boolean =
        (::receiverDisplayController.isInitialized && receiverDisplayController.inputCaptureEnabled() && keyboard?.onKeyEvent(event) == true) ||
            super.dispatchKeyEvent(event)
    private fun addFloatingBall() {
        val ball = FloatingBall(this,
            onTap = { setFingerAsPen(!fingerAsPen) },
            onLongPress = { showControlPanel() })
        floatingBall = ball
        ball.visibility = View.INVISIBLE
        root.addView(ball, FrameLayout.LayoutParams(WRAP_CONTENT, WRAP_CONTENT))
        receiverDisplayController.bindFloatingControls(ball)
        ball.post {   // initial dock: bottom-right, once root + ball are measured
            ball.x = (root.width - ball.width - px(20)).toFloat()
            ball.y = (root.height - ball.height - px(80)).toFloat()
        }
    }
    private fun setFingerAsPen(on: Boolean) { fingerAsPen = on; floatingBall?.active = on }
    private fun showControlPanel() {
        if (controlPanel != null) return
        val state = ControlPanel.State(
            presentation = receiverDisplayController.presentationSnapshot(), wiredPort = 8888,
            lanPort = listenerOwner?.lanPort ?: 0,
            vWidth = vW, vHeight = vH, vCodec = lastCodec,
            wirelessOn = wireless?.enabled() ?: false, wifiIp = wireless?.wifiIpv4() ?: "",
            pairedPeers = wireless?.trustedPeers()?.toList() ?: emptyList(),
            fingerAsPen = fingerAsPen, drawingMode = drawingMode,
            inputDisabled = inputDisabled, ballHidden = ballHidden,
            receiverFullscreen = receiverDisplayController.isFullscreen(),
            inspectorSource = { ReceiverSessionInspectorSource(receiverDisplayController.presentationSnapshot(), receiverProgress.snapshot()) },
        )
        val cb = ControlPanel.Callbacks(
            onFingerAsPen = { setFingerAsPen(it) },
            onDrawingMode = { drawingMode = it },
            onPauseInput = { inputDisabled = it; if (it) localInputFeedback.endStroke() },
            onHideBall = { ballHidden = it; floatingBall?.alpha = if (it) 0.08f else 0.6f },
            onKeyboard = { keyboardController.toggle(imeCatcher) },
            onToggleWireless = { wireless?.setEnabled(it); hideControlPanel() },
            onForgetPeer = { wireless?.forgetPeer(it) },
            onExitFullscreen = receiverDisplayController::exitFullscreen,
            onDeleteAccount = { commercialComposition?.requestAccountDeletion() },
            onSignOut = commercialComposition?.runtimeSignOutAction,
            onClose = { hideControlPanel() },
            showAccountAction = commercialComposition != null,
            accountActionTitle = commercialComposition?.runtimeAccountActionTitle ?: "内部测试无账号",
        )
        val panel = ControlPanel(this, state, cb)
        controlPanel = panel
        root.addView(panel)
    }
    private fun hideControlPanel() {
        controlPanel?.let { root.removeView(it) }
        controlPanel = null
    }
    private fun onVideoConfig(w: Int, h: Int, codec: String, lowLatency: Boolean) {
        val acceptedLowLatency = AndroidProductFeatures.acceptsPeerLowLatency(lowLatency)
        Log.i(TAG, "video_config ${w}x${h} $codec (mime=${VideoDecoder.mimeFor(codec)}) " +
            "peerLowLatency=$lowLatency acceptedLowLatency=$acceptedLowLatency surface=${surface != null}")
        val decoderStart = synchronized(lifecycleLock) {
            cfgW = w; cfgH = h; cfgMime = VideoDecoder.mimeFor(codec)
            decoderFailure.reset()
            productLowLatencyEnabled = acceptedLowLatency
            maybeCreateDecoder()
        }
        runOnUiThread {
            vW = w; vH = h; lastCodec = codec
            receiverDisplayController.updateVideoGeometry(w, h)
            if (!acceptedLowLatency) localInputFeedback.clear()
        }
        receiverPresentation?.publishMediaConfigured(w, h)
        if (decoderStart == DecoderStart.Failed) receiverPresentation?.publishMediaFailure(
            ReceiverPresentationReason.DecoderRebuildFailed)
        if (decoderStart == DecoderStart.Started) sessionHost?.requestKeyframeFromActive()
    }
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (::receiverDisplayController.isInitialized) receiverDisplayController.onWindowFocusChanged(hasFocus)
    }
    private fun onVideo(frame: ReceivedVideoAccessUnit): Boolean =
        synchronized(lifecycleLock) {
            receiverRuntimeFacts.observeStreamEpoch(frame.streamEpoch)
            frameCount++
            if (frameCount <= 3 || frameCount % 120 == 0)
                Log.i(TAG, "video #$frameCount kf=${frame.isKeyframe} size=${frame.payload.size} " +
                    "source=${frame.sourceFrameId} epoch=${frame.streamEpoch} dec=${decoder != null}")
            val generation = receiverProgress.currentGeneration()
            val recovery = receiverRecovery.onFrame(frame, generation)
            when (recovery.decoderStart) {
                DecoderStart.Failed, DecoderStart.Deferred -> return@synchronized false
                DecoderStart.Started, null -> Unit
            }
            // Record after Core replacement so this fact names the consuming decoder; ordinary frames keep generation.
            receiverProgress.receiverComplete(
                receiverProgress.currentGeneration(), frame.sourceFrameId, frame.isKeyframe,
            )
            when (videoSync.onFrame(frame.isKeyframe)) {
                VideoFrameAction.Drop -> {
                    return@synchronized false
                }
                VideoFrameAction.Start -> Log.i(TAG, "first keyframe (#$frameCount) → submitting to decoder")
                VideoFrameAction.Submit -> Unit
            }
            val submitted = decoder?.submit(frame.payload, frame.isKeyframe, frame.sourceFrameId, recovery.boundBinding) == true
            submitted
        }
    private fun maybeCreateDecoder(preserveGeneration: Boolean = false): DecoderStart {
        val s = surface
        if (s == null) {
            resetDecoder()
            Log.i(TAG, "decoder deferred: no surface yet")
            return DecoderStart.Deferred
        }
        if (cfgW <= 0 || cfgH <= 0) { Log.i(TAG, "decoder deferred: no video_config"); return DecoderStart.Deferred }
        var generation = receiverProgress.currentGeneration()
        if (!preserveGeneration) {
            generation = resetDecoder()
            if (receiverProgress.snapshot()?.phase == ReceiverProgressPhase.Fatal)
                generation = receiverProgress.resetDecoderGeneration().also { receiverRecovery.onDecoderReset(it) }
        }
        if (receiverRecovery.callbacks == null) return DecoderStart.Deferred
        val created = decoderFactory.create(
            cfgMime, cfgW, cfgH, s, generation,
            AndroidProductFeatures.decoderPolicy(productLowLatencyEnabled),
        ) ?: return DecoderStart.Failed
        decoder = created
        videoSync.onDecoderStarted()
        return DecoderStart.Started
    }
    override fun surfaceCreated(holder: SurfaceHolder) {
        val decoderStart = synchronized(lifecycleLock) { surface = holder.surface; maybeCreateDecoder() }
        if (decoderStart == DecoderStart.Started) sessionHost?.requestKeyframeFromActive()
        if (decoderStart == DecoderStart.Failed) {
            receiverPresentation?.publishMediaFailure(
                ReceiverPresentationReason.DecoderRebuildFailed)
        }
    }
    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}
    override fun surfaceDestroyed(holder: SurfaceHolder) {
        synchronized(lifecycleLock) { resetDecoder(); surface = null }
    }
    private fun resetDecoder(advanceGeneration: Boolean = true): Long {
        val owned = decoder
        decoder = null
        val nextGeneration = if (owned != null && advanceGeneration) {
            receiverProgress.resetDecoderGeneration()
        } else {
            receiverProgress.currentGeneration()
        }
        if (owned != null && advanceGeneration && nextGeneration != 0L) {
            receiverRecovery.onDecoderReset(nextGeneration)
        }
        owned?.stop()
        videoSync.onDecoderStopped()
        return nextGeneration
    }
    private fun applyPresentationFact(fact: ReceiverPresentationFact) =
        receiverPresentation?.apply(fact) ?: Unit
    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        if (commercialLocked) { @Suppress("DEPRECATION") super.onBackPressed(); return }
        if (controlPanel != null) { hideControlPanel(); return }
        if (receiverDisplayController.consumeBackPress()) return
        if (workspaceChrome.consumeBackPress()) return
        @Suppress("DEPRECATION") super.onBackPressed()
    }
    override fun onStop() { if (runtimeStarted) workspaceChrome.onActivityStop(); super.onStop() }
    override fun onResume() {
        super.onResume()
        commercialComposition?.onRuntimeResume()
        if (runtimeStarted) workspaceChrome.onActivityResume()
    }
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        commercialComposition?.let { composition ->
            if (!composition.usesRuntimeDirect) composition.consumeWarmCallback(intent)
        }
    }
    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: android.content.Intent?) {
        if (commercialComposition?.consumeActivityResult(requestCode, data) == true) return
        if (!runtimeStarted) { @Suppress("DEPRECATION") super.onActivityResult(requestCode, resultCode, data); return }
        if (!workspaceChrome.onActivityResult(requestCode, resultCode, data)) {
            @Suppress("DEPRECATION") super.onActivityResult(requestCode, resultCode, data)
        }
    }
    override fun onDestroy() {
        if (runtimeStarted) stopAuthorizedRuntime(
            preserveTransferredSource = !isFinishing,
        )
        commercialComposition?.close()
        commercialComposition = null
        super.onDestroy()
    }
    private fun stopAuthorizedRuntime(preserveTransferredSource: Boolean = false) {
        if (!runtimeStarted) return
        if (!preserveTransferredSource) {
            workspaceChrome.setSourceAuthorized(false)
            workspaceChrome.setCommercialAuthorized(false)
        }
        // A non-finishing Activity destroy may follow the system consent handoff or an OEM
        // configuration transition. The foreground projection service owns the transferred source
        // request; close the UI observer without revoking that request. Explicit finish/revocation
        // takes the normal false path above and stops it.
        workspaceChrome.close(finishing = !preserveTransferredSource)
        AndroidProductFeatures.unregisterReceiverRuntime(productRuntimeToken)
        productRuntimeToken = 0
        pairingDialog.dismiss()
        listenerOwner?.dispose(); listenerOwner = null
        sessionHost?.dispose(); sessionHost = null
        wireless?.dispose(); wireless = null
        inputOwnership?.close(); inputOwnership = null; inputSender = null
        localInputFeedback.clear()
        synchronized(lifecycleLock) {
            receiverSession.close()
        }
        receiverProgressFeedback.close()
        receiverPresentation?.close(); receiverPresentation = null
        root.setOnTouchListener(null)
        root.removeAllViews()
        root.addView(surfaceView, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT, Gravity.CENTER))
        root.addView(statusView, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT))
        runtimeStarted = false
    }
}
