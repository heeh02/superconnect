package com.superconnect.receiver

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.os.Bundle
import android.view.Surface
import java.util.concurrent.atomic.AtomicBoolean

/** One H.264 Surface encoder. Only its output worker touches dequeue/release output APIs. */
internal class StandardMediaProjectionEncoder(
    private val encoderGeneration: Long,
    private val configuration: StandardSourceVideoConfiguration,
    private val bitrate: Int,
    private val activity: StandardSourceEncoderActivity,
    /** True transfers ownership of the exact normalized AU to the recovery graph. */
    private val output: (StandardEncodedAccessUnit) -> Boolean,
    private val fatal: (String) -> Unit,
) : AutoCloseable {
    init { require(encoderGeneration > 0) }
    private val running = AtomicBoolean(false)
    private var codec: MediaCodec? = null
    private var inputSurface: Surface? = null
    private var worker: Thread? = null
    private val resources = StandardProjectionEncoderResources<MediaCodec, Surface>(
        MediaCodec::stop, MediaCodec::release, Surface::release,
    )

    fun prepare(pending: () -> Boolean, observe: (String) -> Unit = {}): Surface {
        fun stage(value: String) { runCatching { observe(value) } }
        check(codec == null && inputSurface == null)
        try {
            fun format(repeat: Boolean) = MediaFormat.createVideoFormat(
                MIME, configuration.width, configuration.height,
            ).apply {
                setInteger(MediaFormat.KEY_COLOR_FORMAT,
                    MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
                setInteger(MediaFormat.KEY_BIT_RATE, bitrate.coerceIn(1_000_000, 16_000_000))
                setInteger(MediaFormat.KEY_FRAME_RATE, configuration.refreshRate)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
                // Public API 19+ only promises one extra frame after idle, never a heartbeat.
                if (repeat) setLong(MediaFormat.KEY_REPEAT_PREVIOUS_FRAME_AFTER, REPEAT_AFTER_US)
            }
            fun configure(created: MediaCodec) {
                try {
                    created.configure(format(true), null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                } catch (error: RuntimeException) {
                    if (error !is IllegalArgumentException &&
                        !(error is MediaCodec.CodecException && error.isRecoverable && !error.isTransient)) {
                        throw error
                    }
                    // No Surface has been created yet. Retry only configuration without the hint.
                    check(pending())
                    stage("codec_retry_without_repeat")
                    created.reset()
                    check(pending())
                    created.configure(format(false), null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                }
            }
            val (created, surface) = resources.prepare(
                pending, { MediaCodec.createEncoderByType(MIME) }, ::configure,
                MediaCodec::createInputSurface, MediaCodec::start, ::stage,
            )
            codec = created
            inputSurface = surface
            running.set(true)
            val createdWorker = Thread({ drain(created) }, "sc-standard-source-h264-output").apply {
                isDaemon = true
            }
            worker = createdWorker
            check(pending())
            createdWorker.start()
            stage("output_worker_started")
            return surface
        } catch (error: Throwable) {
            running.set(false)
            worker = null
            if (resources.closeAndReport()) { codec = null; inputSurface = null }
            throw error
        }
    }

    fun requestSyncFrame(): Boolean {
        val active = codec ?: return false
        if (!running.get()) return false
        return runCatching {
            active.setParameters(Bundle().apply {
                putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0)
            })
            true
        }.onFailure { fatal("H.264 sync request failed: ${it.javaClass.simpleName}") }
            .getOrDefault(false)
    }

    private fun drain(active: MediaCodec) {
        val parser = StandardH264AccessUnitParser()
        val info = MediaCodec.BufferInfo()
        try {
            while (running.get()) {
                when (val index = active.dequeueOutputBuffer(info, OUTPUT_TIMEOUT_US)) {
                    MediaCodec.INFO_TRY_AGAIN_LATER -> {
                        if (running.get() && inputSurface?.isValid == true) activity.emptyPoll()
                    }
                    MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> cacheFormat(active.outputFormat, parser)
                    else -> if (index >= 0) {
                        val outputBuffer = active.getOutputBuffer(index)
                        StandardEncoderOutputContract.requireReadable(
                            size = info.size,
                            bufferAvailable = outputBuffer != null,
                            partial = info.flags and MediaCodec.BUFFER_FLAG_PARTIAL_FRAME != 0,
                        )
                        val bytes = outputBuffer?.let { buffer ->
                            val owned = buffer.duplicate()
                            require(info.offset >= 0 && info.size <= owned.limit() - info.offset) {
                                "MediaCodec output range is invalid"
                            }
                            owned.position(info.offset)
                            owned.limit(info.offset + info.size)
                            ByteArray(info.size).also(owned::get)
                        } ?: ByteArray(0)
                        try {
                            active.releaseOutputBuffer(index, false)
                            if (bytes.isNotEmpty()) {
                                parser.consume(
                                    bytes,
                                    codecConfig = info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0,
                                    codecKeyframe = info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME != 0,
                                )?.bind(
                                    presentationTimeUs = info.presentationTimeUs.coerceAtLeast(0),
                                    encoderGeneration = encoderGeneration,
                                )?.let { unit ->
                                    activity.output(deliverStandardEncodedAccessUnit(unit, output))
                                }
                            }
                        } finally {
                            // Parser consumes this copy; this also covers releaseOutputBuffer failure.
                            bytes.fill(0)
                        }
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                            throw IllegalStateException("unexpected encoder EOS")
                        }
                    }
                }
            }
        } catch (error: Throwable) {
            if (running.get()) fatal("H.264 encoder output failed: ${error.message ?: error.javaClass.simpleName}")
        } finally {
            parser.close()
        }
    }

    private fun cacheFormat(format: MediaFormat, parser: StandardH264AccessUnitParser) {
        listOf("csd-0", "csd-1").forEach { key ->
            format.getByteBuffer(key)?.let { source ->
                val owned = source.duplicate()
                val bytes = ByteArray(owned.remaining()).also(owned::get)
                try {
                    if (bytes.isNotEmpty()) {
                        parser.consume(bytes, codecConfig = true, codecKeyframe = false)
                            ?.release()
                    }
                } finally {
                    bytes.fill(0)
                }
            }
        }
    }

    override fun close() {
        if (!running.compareAndSet(true, false) && codec == null && resources.isDrained()) return
        worker?.interrupt()
        if (Thread.currentThread() !== worker) {
            var interrupted = false
            while (worker?.isAlive == true) {
                try { worker?.join() } catch (_: InterruptedException) { interrupted = true }
            }
            if (interrupted) Thread.currentThread().interrupt()
        }
        worker = null
        check(resources.closeAndReport()) { "H.264 codec/surface did not drain" }
        codec = null; inputSurface = null
    }

    private companion object {
        const val MIME = "video/avc"
        const val OUTPUT_TIMEOUT_US = 10_000L
        const val REPEAT_AFTER_US = 1_000_000L
    }
}
