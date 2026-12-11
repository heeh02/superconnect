package com.superconnect.receiver

import android.util.Log
import android.view.Surface

/** Constructs one native decoder and attaches the shared Receiver completion owner. */
internal class ReceiverMediaDecoderFactory(
    private val recovery: ReceiverMediaRecoveryLifecycle,
    private val publishRecovery: () -> Unit,
    private val requestKeyframe: () -> Unit,
    private val publishPresented: () -> Unit,
    private val publishProgress: () -> Unit,
    private val onFatal: (VideoDecoder, String) -> Unit,
    private val onCreateFailure: (Long, Throwable) -> Unit,
) {
    fun create(
        mime: String,
        width: Int,
        height: Int,
        surface: Surface,
        generation: Long,
        policy: VideoDecoderPolicy,
    ): VideoDecoder? = try {
        val decoder = VideoDecoder(mime, width, height, surface, generation, policy) {
            Log.i("SCRecv", "[dec] $it")
        }
        recovery.attach(
            decoder,
            publishRecovery,
            requestKeyframe,
            publishPresented,
            fatal = { source, reason ->
                publishProgress()
                onFatal(source, reason)
            },
        )
        decoder.start()
        decoder
    } catch (error: Exception) {
        onCreateFailure(generation, error)
        null
    }
}
