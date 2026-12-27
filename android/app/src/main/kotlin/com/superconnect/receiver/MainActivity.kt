package com.superconnect.receiver
import android.app.Activity
import android.os.Bundle
import android.util.Log
import android.view.*
import android.view.ViewGroup.LayoutParams.*
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.TextView
import kotlin.concurrent.withLock
private const val TAG = "SCRecv"
private const val MAX_DECODER_RECOVERY_ATTEMPTS = 2
class MainActivity : Activity(), SurfaceHolder.Callback {
    private var listenerOwner: ReceiverListenerOwner? = null
    private var runtimeStarted = false
    private var sessionHost: ReceiverSessionHost? = null
    private var wireless: WirelessService? = null
    private val pairingDialog = ReceiverPairingDialog(this)
    internal val windowController = ReceiverWindowController(this)
    internal lateinit var statusView: TextView
    private lateinit var surfaceView: SurfaceView
    private val decoderInstallation = ReceiverDecoderInstallation()
    private val lifecycleLock = decoderInstallation.lock
    private var surface: Surface? = null
    @Volatile private var decoder: VideoDecoder? = null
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
    private var decoderEvents: ReceiverDecoderEvents? = null
    private val receiverSession = ReceiverAuthorizedSessionLifecycle(
        ReceiverSessionGenerationGate(), receiverProgressFeedback, receiverRecovery,
        resetDecoder = {
            decoderEvents?.close(); decoderEvents = null
            videoConfig.clear(); productLowLatencyEnabled = false; resetDecoder(false)
        },
    )
    private val videoConfig = ReceiverVideoConfiguration<ReceiverDecoderRecoveryCallbacks>()
    private val videoSync = VideoSyncGate()
    private val decoderDispatch = ReceiverDecoderDispatch()
    private val decoderFailure = ReceiverDecoderFailureController(
        lifecycleLock, MAX_DECODER_RECOVERY_ATTEMPTS,
        { isFinishing || isDestroyed }, decoderDispatch::post, { decoder === it },
        { resetDecoder(it) }, ::maybeCreateDecoder,
        { Log.w(TAG, it) },
    )
    private val decoderFactory = ReceiverMediaDecoderFactory(
        receiverRecovery, decoderInstallation, { decoder === it },
        publishProgress = { receiverProgressFeedback.publishNow() },
        onFatal = decoderFailure::onFatal,
        onCreateFailure = { generation, error -> Log.e(TAG, "decoder create FAILED", error)
            receiverProgress.fatal(generation, ReceiverProgressFatalReason.Decoder)
            decoderDispatch.post { if (receiverProgress.currentGeneration() == generation) receiverProgressFeedback.publishNow() }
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
    internal val internalRootControl = InternalRootAccessPolicy.controlEnabled(
        flag = BuildConfig.SC_INTERNAL_ROOT_CONTROL_ACCESS,
        debug = BuildConfig.DEBUG,
        applicationId = BuildConfig.APPLICATION_ID,
        flavor = BuildConfig.FLAVOR,
    )
    private val workspaceChrome by lazy {
        createWorkspaceChromeForRuntime()
    }
    @Volatile private var productLowLatencyEnabled = false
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
        startRuntime()
    }

    private fun startRuntime() {
        localInputFeedback = AndroidProductFeatures.createLocalInputFeedback()
        localInputFeedback.attach(root) { decoder?.isStalled == true }
        receiverDisplayController = ReceiverDisplayModeController(
            this, root, surfaceView, workspaceChrome, windowController, ::showControlPanel,
            onExitedFullscreen = { releaseHeldInput("fullscreen_exit"); hideControlPanel() },
            controlAvailable = { (sessionHost?.controlGeneration ?: 0L) > 0L },
            inputEnabled = { (sessionHost?.inputGeneration ?: 0L) > 0L },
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
        runtimeStarted = true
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
            trustGate = { pid, name, _, ownerId, hasMacEphPub, onPromptStarted, onResult ->
                wl.evaluate(pid, name, ownerId, hasMacEphPub, onPromptStarted, onResult)
            },
            log = { Log.i(TAG, "[sess] $it") },
        )
        host.onPeerClosed = { ownerId -> wl.cancelPairing(ownerId) }
        host.onRecoveryAnchor = { identity ->
            lifecycleLock.withLock {
                val events = decoderEvents
                if (receiverRecovery.onMarker(identity) == DecoderStart.Failed) events?.completed(DecoderStart.Failed)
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
        val sender = InputSender(host::trySendInput, ::captureGeneration, ownership)
        inputSender = sender
        val kb = KeyboardHandler(sender) {
            host.setInputEnabled(host.inputGeneration, false)
            ownership.escapeGesture("right_alt")
            keyboardController.hide(imeCatcher)
        }
        keyboard = kb
        val rt = InputRouter(sender,
            { floatArrayOf(surfaceView.left.toFloat(), surfaceView.top.toFloat(),
                surfaceView.width.toFloat(), surfaceView.height.toFloat()) },
            fingerAsPen = { fingerAsPen },
            drawingMode = { drawingMode })
        router = rt
        root.setOnTouchListener { _, event ->
            if (captureGeneration() == 0L) {
                false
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
        val ime = ImeCatcher(this,
            onText = { if (captureGeneration() > 0L) kb.commitText(it) },
            onBackspace = { if (captureGeneration() > 0L) kb.backspace(it) },
            onKey = { captureGeneration() > 0L && kb.onKeyEvent(it) })
        imeCatcher = ime
        root.addView(ime, FrameLayout.LayoutParams(1, 1))
        addFloatingBall()
        windowController.showFirstRunHint(root, ::px)
        workspaceChrome.attach(root)
        host.onPresentationFact = ::applyPresentationFact
        host.onAuthorized = { authorized, generation ->
            runOnUiThread {
                if (!authorized) ownership.connectionLost(generation)
                if (authorized || host.controlGeneration == 0L) {
                    hideControlPanel()
                    keyboardController.hide(imeCatcher)
                    ballHidden = false
                    floatingBall?.alpha = 0.6f
                    presentation.publishInput(InputOwnershipState.Local)
                }
            }
            receiverRuntimeFacts.authorized(generation, authorized)
            if (authorized) {
                host.decoderEvents(generation, decoderDispatch::post, ::applyPresentationFact)?.let { target ->
                    lifecycleLock.withLock {
                        check(receiverSession.begin(generation)) { "receiver progress runtime did not begin" }
                        decoderEvents = target
                    }
                }
            }
            else if (lifecycleLock.withLock {
                receiverProgressFeedback.endSession(generation) && receiverSession.endIfCurrent(generation)
            }) runOnUiThread {
                if (lifecycleLock.withLock { receiverRecovery.callbacks == null }) localInputFeedback.clear()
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
    private var ballHidden = false      // 隐藏悬浮球: fade the ball out (kept long-pressable to restore)
    private var floatingBall: FloatingBall? = null
    private var controlPanel: ControlPanel? = null
    private fun px(v: Int) = (v * resources.displayMetrics.density).toInt()
    override fun dispatchKeyEvent(event: KeyEvent): Boolean =
        (captureGeneration() > 0 && keyboard?.onKeyEvent(event) == true) ||
            super.dispatchKeyEvent(event)
    private fun captureGeneration(): Long {
        if (!runtimeStarted || !hasWindowFocus() || controlPanel != null ||
            !receiverDisplayController.inputCaptureEnabled()) return 0
        val generation = sessionHost?.inputGeneration ?: return 0
        return if (inputOwnership?.owns(generation) == true) generation else 0
    }
    private fun releaseHeldInput(reason: String) {
        keyboardController.hide(imeCatcher)
        if (::localInputFeedback.isInitialized) localInputFeedback.endStroke()
        val host = sessionHost ?: return
        val generation = host.inputGeneration
        if (host.setInputEnabled(generation, false) && inputOwnership?.owns(generation) == true) {
            host.sendInputReset(generation, reason)
            receiverPresentation?.publishInput(InputOwnershipState.Local)
        }
    }
    private fun addFloatingBall() {
        val ball = FloatingBall(this,
            onTap = {
                if ((sessionHost?.inputGeneration ?: 0L) == 0L) showControlPanel()
                else setFingerAsPen(!fingerAsPen)
            },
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
        val host = sessionHost ?: return
        val generation = host.controlGeneration
        val active = lifecycleLock.withLock { videoConfig.current(receiverRecovery.callbacks) }
        val state = ControlPanel.State(
            presentation = receiverDisplayController.presentationSnapshot(), wiredPort = 8888,
            lanPort = listenerOwner?.lanPort ?: 0,
            vWidth = active?.width ?: 0, vHeight = active?.height ?: 0, vCodec = active?.codec.orEmpty(),
            wirelessOn = wireless?.enabled() ?: false, wifiIp = wireless?.wifiIpv4() ?: "",
            pairedPeers = wireless?.trustedPeers()?.toList() ?: emptyList(),
            fingerAsPen = fingerAsPen, drawingMode = drawingMode,
            controlAvailable = generation > 0, inputEnabled = host.inputGeneration > 0, ballHidden = ballHidden,
            receiverFullscreen = receiverDisplayController.isFullscreen(),
            inspectorSource = { ReceiverSessionInspectorSource(receiverDisplayController.presentationSnapshot(), receiverProgress.snapshot()) },
        )
        val cb = ControlPanel.Callbacks(
            onFingerAsPen = { setFingerAsPen(it) },
            onDrawingMode = { drawingMode = it },
            onEnableInput = { enabled ->
                if (generation == host.controlGeneration && receiverDisplayController.isFullscreen()) {
                    if (!enabled) releaseHeldInput("input_paused")
                    else if (host.setInputEnabled(generation, true)) {
                        val owner = inputOwnership
                        if (owner?.owns(generation) == false) owner.begin(generation)
                        if (owner?.owns(generation) == true) receiverPresentation?.publishInput(InputOwnershipState.Remote)
                        else host.setInputEnabled(generation, false)
                    }
                }
                hideControlPanel()
            },
            onHideBall = { ballHidden = it; floatingBall?.alpha = if (it) 0.08f else 0.6f },
            onKeyboard = {
                hideControlPanel()
                if (captureGeneration() == generation && generation > 0) keyboardController.toggle(imeCatcher)
            },
            onToggleWireless = { wireless?.setEnabled(it); hideControlPanel() },
            onForgetPeer = { wireless?.forgetPeer(it) },
            onExitFullscreen = receiverDisplayController::exitFullscreen,
            onClose = { hideControlPanel() },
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
        Log.i(TAG, "video_config ${w}x${h} $codec acceptedLowLatency=$acceptedLowLatency")
        val ticket = lifecycleLock.withLock {
            val owner = receiverRecovery.callbacks ?: return
            val next = videoConfig.replace(owner, w, h, codec, acceptedLowLatency)
            decoderFailure.reset()
            productLowLatencyEnabled = acceptedLowLatency
            val result = maybeCreateDecoder()
            if (videoConfig.current(receiverRecovery.callbacks) !== next || isDestroyed || isFinishing) return
            decoderEvents?.configured(w, h)
            decoderEvents?.completed(result)
            next
        }
        runOnUiThread {
            lifecycleLock.withLock {
                if (videoConfig.current(receiverRecovery.callbacks) !== ticket || isDestroyed || isFinishing) return@withLock
                receiverDisplayController.updateVideoGeometry(w, h)
                if (!acceptedLowLatency) localInputFeedback.clear()
            }
        }
    }
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus && runtimeStarted) releaseHeldInput("focus_lost")
        if (::receiverDisplayController.isInitialized) receiverDisplayController.onWindowFocusChanged(hasFocus)
    }
    private fun onVideo(frame: ReceivedVideoAccessUnit): Boolean =
        lifecycleLock.withLock {
            receiverRuntimeFacts.observeStreamEpoch(frame.streamEpoch)
            frameCount++
            if (frameCount <= 3 || frameCount % 120 == 0)
                Log.i(TAG, "video #$frameCount kf=${frame.isKeyframe} size=${frame.payload.size} " +
                    "source=${frame.sourceFrameId} epoch=${frame.streamEpoch} dec=${decoder != null}")
            val generation = receiverProgress.currentGeneration()
            val recovery = receiverRecovery.onFrame(frame, generation)
            when (recovery.decoderStart) {
                DecoderStart.Failed, DecoderStart.Deferred -> return@withLock false
                DecoderStart.Started, null -> Unit
            }
            // Record after Core replacement so this fact names the consuming decoder; ordinary frames keep generation.
            receiverProgress.receiverComplete(
                receiverProgress.currentGeneration(), frame.sourceFrameId, frame.isKeyframe,
            )
            when (videoSync.onFrame(frame.isKeyframe)) {
                VideoFrameAction.Drop -> {
                    return@withLock false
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
            return DecoderStart.Deferred
        }
        val config = videoConfig.current(receiverRecovery.callbacks) ?: return DecoderStart.Deferred
        if (config.width <= 0 || config.height <= 0) return DecoderStart.Deferred
        var generation = receiverProgress.currentGeneration()
        if (!preserveGeneration) {
            generation = resetDecoder()
            if (receiverProgress.snapshot()?.phase == ReceiverProgressPhase.Fatal)
                generation = receiverProgress.resetDecoderGeneration().also { receiverRecovery.onDecoderReset(it) }
        }
        return decoderFactory.create(
            VideoDecoder.mimeFor(config.codec), config.width, config.height, s, generation,
            AndroidProductFeatures.decoderPolicy(config.lowLatency), decoderEvents ?: return DecoderStart.Deferred,
            current = { !isFinishing && !isDestroyed && surface === s && s.isValid &&
                videoConfig.current(receiverRecovery.callbacks) === config && receiverProgress.currentGeneration() == generation },
            install = { decoder = it; videoSync.onDecoderStarted() },
        )
    }
    override fun surfaceCreated(holder: SurfaceHolder) {
        val created = holder.surface
        lifecycleLock.withLock { surface = created }
        decoderDispatch.post {
            lifecycleLock.withLock {
                if (surface !== created || decoder != null || !created.isValid || isDestroyed || isFinishing)
                    return@post
                val events = decoderEvents ?: return@post
                events.completed(maybeCreateDecoder())
            }
        }
    }
    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}
    override fun surfaceDestroyed(holder: SurfaceHolder) {
        lifecycleLock.withLock { resetDecoder(); surface = null }
    }
    private fun resetDecoder(advanceGeneration: Boolean = true): Long {
        decoderInstallation.invalidate()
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
        owned?.retire()
        videoSync.onDecoderStopped()
        return nextGeneration
    }
    private fun applyPresentationFact(fact: ReceiverPresentationFact) =
        receiverPresentation?.apply(fact) ?: Unit
    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        if (controlPanel != null) { hideControlPanel(); return }
        if (runtimeStarted && receiverDisplayController.consumeBackPress()) return
        if (runtimeStarted && workspaceChrome.consumeBackPress()) return
        @Suppress("DEPRECATION") super.onBackPressed()
    }
    override fun onStop() { if (runtimeStarted) workspaceChrome.onActivityStop(); super.onStop() }
    override fun onResume() {
        super.onResume()
        if (runtimeStarted) workspaceChrome.onActivityResume()
    }
    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: android.content.Intent?) {
        if (!runtimeStarted) { @Suppress("DEPRECATION") super.onActivityResult(requestCode, resultCode, data); return }
        if (!workspaceChrome.onActivityResult(requestCode, resultCode, data)) {
            @Suppress("DEPRECATION") super.onActivityResult(requestCode, resultCode, data)
        }
    }
    override fun onDestroy() {
        // A transferred projection belongs to the foreground service across activity recreation.
        // Explicit finish still cancels the source, discovery, and any pending permission request.
        lifecycleLock.withLock { decoderInstallation.close(); decoderEvents?.close(); videoConfig.clear() }
        decoderDispatch.close()
        releaseHeldInput("application_exit")
        workspaceChrome.close(finishing = isFinishing)
        AndroidProductFeatures.unregisterReceiverRuntime(productRuntimeToken)
        productRuntimeToken = 0
        pairingDialog.dismiss()
        listenerOwner?.dispose(); listenerOwner = null
        sessionHost?.dispose(); sessionHost = null
        wireless?.dispose(); wireless = null
        inputOwnership?.close(); inputOwnership = null; inputSender = null
        localInputFeedback.clear()
        lifecycleLock.withLock { receiverSession.close() }
        receiverProgressFeedback.close()
        receiverPresentation?.close(); receiverPresentation = null
        runtimeStarted = false
        super.onDestroy()
    }
}
