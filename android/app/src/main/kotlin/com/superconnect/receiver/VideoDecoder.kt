package com.superconnect.receiver

import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Surface

internal data class DecoderFrameFact(
    val generation: Long,
    val sourceFrameId: Long,
    val recoveryBinding: MediaReceiverRecoveryBinding? = null,
)

internal data class DecoderFatalFact(
    val generation: Long,
    val reason: String,
)

/**
 * Hardware H.264/HEVC decode → Surface, the Android analogue of the HarmonyOS native OH_VideoDecoder
 * path. The Mac streams Annex-B with INLINE SPS/PPS (each keyframe carries them), so MediaCodec is
 * configured without csd and parses parameter sets in-band. Edition-specific format hints and queue
 * budgets enter only through [VideoDecoderPolicy]; the shared decoder does not choose product behavior.
 * Frames render straight to the SurfaceView's Surface. Runs on its own thread; `submit()` is called from
 * the network thread.
 *
 * @param mime "video/avc" (H.264) or "video/hevc" (HEVC)
 */
internal class VideoDecoder(
    private val mime: String,
    private val width: Int,
    private val height: Int,
    private val surface: Surface,
    private val progressGeneration: Long,
    private val policy: VideoDecoderPolicy,
    private val log: (String) -> Unit = {},
) {
    /** The decoder dropped a dependency chain and needs a fresh keyframe to resync. MainActivity wires
     *  this to Session.requestKeyframe() so recovery is ~1 frame, not the Mac's ~1s keyframe cadence.
     *  @Volatile: assigned on the UI thread before start(), invoked from the network thread in submit(). */
    @Volatile var onNeedKeyframe: ((generation: Long) -> Unit)? = null
    /** The codec worker exited while the session was still live. MainActivity rebuilds this exact decoder
     *  instance with a bounded retry count, then requests a fresh IDR. */
    @Volatile var onFatalError: ((DecoderFatalFact) -> Unit)? = null
    @Volatile var onDecoderSubmit: ((DecoderFrameFact) -> Unit)? = null
    @Volatile var onDecoderOutput: ((DecoderFrameFact) -> Unit)? = null
    @Volatile var onRenderCalled: ((DecoderFrameFact) -> Unit)? = null
    /** Invoked only by MediaCodec's Surface-backed frame-rendered callback. */
    @Volatile var onPresented: ((DecoderFrameFact) -> Unit)? = null
    private var lastKeyframeReqMs = 0L   // throttle request_keyframe so a sustained backlog can't fire one per frame

    private val frames = VideoFrameOwnershipQueue()
    private val lock = Object()
    private val presentationLock = Any()
    private val presentationFacts = LinkedHashMap<Long, DecoderFrameFact>()
    @Volatile private var running = false
    internal val isRunning: Boolean get() = running
    private var worker: DecoderWorker? = null
    private var heldInput = -1
    private var ptsUs = 0L

    /** True while the picture is FROZEN waiting for a fresh keyframe to resync (a backlog drop). The ink
     *  overlay reads this to PAUSE its fade so local ink doesn't vanish before the real ink reappears. */
    val isStalled: Boolean get() = frames.isAwaitingKeyframe

    fun start() {
        var lastError: Exception? = null
        val sdkInt = Build.VERSION.SDK_INT
        val attemptCount = policy.attemptCount(sdkInt).coerceIn(1, MAX_CONFIGURATION_ATTEMPTS)
        for (attempt in 0 until attemptCount) {
            val description = policy.describeAttempt(sdkInt, attempt)
            try {
                val c = configureCodec(sdkInt, attempt)
                val owner = DecoderWorker(
                    decode = { loop(c) },
                    release = {
                        runCatching { c.stop() }
                        runCatching { c.release() }
                        synchronized(presentationLock) { presentationFacts.clear() }
                    },
                )
                worker = owner
                running = true
                owner.start()
                log("decoder started $mime ${width}x$height policy=$description")
                return
            } catch (error: Exception) {
                running = false
                lastError = error
                log("decoder configure failed policy=$description: $error")
            }
        }
        throw lastError ?: IllegalStateException("decoder did not start")
    }

    private fun configureCodec(sdkInt: Int, attempt: Int): MediaCodec {
        val c = MediaCodec.createDecoderByType(mime)
        try {
            val fmt = MediaFormat.createVideoFormat(mime, width, height)
            fmt.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE,
                AndroidVideoCompatibility.suggestedMaxInputSize(width, height))
            policy.configureFormat(fmt, sdkInt, attempt)
            c.configure(fmt, surface, null, 0)
            c.setOnFrameRenderedListener({ _, presentationTimeUs, _ ->
                val fact = synchronized(presentationLock) {
                    presentationFacts.remove(presentationTimeUs)
                }
                if (running && fact != null) onPresented?.invoke(fact)
            }, Handler(Looper.getMainLooper()))
            c.start()
            return c
        } catch (error: Exception) {
            try { c.release() } catch (_: Exception) {}
            throw error
        }
    }

    /**
     * Enqueue one encoded frame (Annex-B). True transfers ownership of the exact [frame] array to
     * this decoder; false leaves ownership with the caller. Every accepted array is overwritten
     * after MediaCodec submission or when dropped by replacement, backpressure, failure, or stop.
     */
    fun submit(
        frame: ByteArray,
        isKeyframe: Boolean = false,
        sourceFrameId: Long = 0,
        recoveryBinding: MediaReceiverRecoveryBinding? = null,
    ): Boolean {
        var needKeyframe = false
        var accepted = false
        synchronized(lock) {
            if (!running) return false
            val maxQueue = policy.queueCapacity.coerceIn(1, MAX_QUEUE_CAPACITY)
            when (frames.offer(frame, isKeyframe, sourceFrameId, maxQueue, recoveryBinding)) {
                VideoFrameAdmission.Accepted -> {
                    accepted = true
                    if (isKeyframe) lastKeyframeReqMs = 0L
                }
                VideoFrameAdmission.Rejected -> Unit // caller releases the rejected P-frame
                VideoFrameAdmission.Backpressured -> {
                    val now = SystemClock.uptimeMillis()
                    if (now - lastKeyframeReqMs >= KEYFRAME_REQ_MIN_MS) {
                        lastKeyframeReqMs = now
                        needKeyframe = true
                    }
                }
            }
            lock.notifyAll()
        }
        if (needKeyframe) runCatching { onNeedKeyframe?.invoke(progressGeneration) }
            .onFailure { log("keyframe callback failed: $it") }
        return accepted
    }

    private fun nextFrame(timeoutMs: Long): OwnedDecoderFrame? {
        synchronized(lock) {
            if (running && frames.isEmpty) {
                try { lock.wait(timeoutMs) } catch (_: InterruptedException) {}
            }
            return if (running) frames.take() else null
        }
    }

    private fun loop(c: MediaCodec) {
        val info = MediaCodec.BufferInfo()
        var rendered = 0
        var fed = 0
        var errs = 0   // consecutive recoverable errors; give up only if the codec is truly wedged
        var fatalReason: String? = null
        // The try/catch is INSIDE the loop so ONE bad frame/buffer can't kill the worker permanently
        // (which froze the picture while the session still showed "connected"). A single bad buffer is
        // dropped and decoding continues; only a persistently-wedged codec exits.
        try {
            while (running) try {
                if (heldInput < 0) heldInput = c.dequeueInputBuffer(5_000)
                if (heldInput >= 0) {
                    val queued = nextFrame(5)
                    if (queued != null) {
                        val frame = queued.data
                        try {
                            val ib = c.getInputBuffer(heldInput)
                            if (ib == null) {
                                fatalReason = "decoder input slot unavailable"
                                break
                            } else {
                                if (ib.capacity() < frame.size) {
                                    // Silently dropping an IDR leaves the sync gate open while MediaCodec never
                                    // received the reference frame. Escalate so MainActivity rebuilds the codec
                                    // and asks for a new IDR instead of remaining connected with a black surface.
                                    fatalReason = "input buffer too small: cap=${ib.capacity()} need=${frame.size} keyframe=${queued.isKeyframe}"
                                    log(fatalReason)
                                    break
                                } else {
                                    ib.clear(); ib.put(frame)
                                    val acceptedPtsUs = ptsUs
                                    val fact = DecoderFrameFact(
                                        progressGeneration, queued.sourceFrameId, queued.recoveryBinding,
                                    )
                                    synchronized(presentationLock) {
                                        presentationFacts[acceptedPtsUs] = fact
                                        while (presentationFacts.size > MAX_PENDING_PRESENTATIONS) {
                                            val oldest = presentationFacts.entries.firstOrNull()?.key ?: break
                                            presentationFacts.remove(oldest)
                                        }
                                    }
                                    try {
                                        c.queueInputBuffer(heldInput, 0, frame.size, acceptedPtsUs, 0)
                                    } catch (error: Exception) {
                                        synchronized(presentationLock) { presentationFacts.remove(acceptedPtsUs) }
                                        throw error
                                    }
                                    if (running) onDecoderSubmit?.invoke(fact)
                                    ptsUs += 16_666   // ~60 fps spacing; PTS only needs to be monotonic for display
                                    if (++fed <= 2) log("fed input #$fed (${frame.size}B)")
                                }
                            }
                        } finally {
                            queued.release()
                        }
                        heldInput = -1
                    }
                }
                if (!running) break
                var outIdx = c.dequeueOutputBuffer(info, 0)
                if (outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) log("output format: ${c.outputFormat}")
                while (running && outIdx >= 0) {
                    val fact = synchronized(presentationLock) {
                        presentationFacts[info.presentationTimeUs]
                    }
                    if (fact != null) onDecoderOutput?.invoke(fact)
                    // MediaCodec dispatches the Surface-backed frame-rendered callback through the
                    // main Handler. Hold the existing presentation map lock across release and the
                    // synchronous render observation so an async onPresented callback cannot report
                    // before the matching onRenderCalled fact reaches Rust.
                    synchronized(presentationLock) {
                        if (running) {
                            c.releaseOutputBuffer(outIdx, true)   // render to the Surface
                            if (fact != null) onRenderCalled?.invoke(fact)
                        }
                    }
                    if (++rendered == 1) log("FIRST FRAME RENDERED ✓")
                    outIdx = c.dequeueOutputBuffer(info, 0)
                }
                errs = 0
            } catch (e: IllegalStateException) {
                // stop() sets running=false before touching MediaCodec, so only report failures that occurred
                // while the decoder was expected to remain live.
                if (running) { fatalReason = "decoder loop fatal: $e"; log(fatalReason) }
                break
            } catch (e: Exception) {
                // Recoverable (e.g. a bad buffer slipped past the guard): drop the held slot and keep going.
                heldInput = -1
                if (++errs >= 30) {
                    fatalReason = "decoder loop giving up after $errs consecutive errors: $e"
                    log(fatalReason)
                    break
                }
            }
        } finally {
            val notify = synchronized(lock) {
                val live = running
                running = false
                releaseQueuedFramesLocked()
                live
            }
            if (notify && fatalReason != null) {
                onFatalError?.invoke(DecoderFatalFact(progressGeneration, fatalReason))
            }
        }
    }

    fun stop() = stop(if (Looper.myLooper() == Looper.getMainLooper()) 0L else 500L)

    /** Lifecycle replacement must never wait for a worker under the Activity lock. */
    internal fun retire() = stop(0L)

    private fun stop(waitMs: Long) {
        synchronized(lock) {
            running = false
            releaseQueuedFramesLocked()
            lock.notifyAll()
        }
        if (worker?.stop(waitMs) == false && waitMs > 0) {
            log("decoder draining on its worker after stop")
        }
    }

    private fun releaseQueuedFramesLocked() {
        frames.releaseAll()
    }

    companion object {
        private const val MAX_QUEUE_CAPACITY = 4
        private const val MAX_PENDING_PRESENTATIONS = 128
        private const val MAX_CONFIGURATION_ATTEMPTS = 2
        private const val KEYFRAME_REQ_MIN_MS = 100L // min gap between request_keyframe sends under sustained backlog

        fun mimeFor(codec: String): String =
            if (codec.equals("hevc", true) || codec.equals("h265", true)) "video/hevc" else "video/avc"
    }
}
