package com.superconnect.receiver

import android.util.Log
import android.view.Surface

/** Constructs one native decoder and attaches the shared Receiver completion owner. */
internal class ReceiverMediaDecoderFactory(
    private val recovery: ReceiverMediaRecoveryLifecycle,
    private val installation: ReceiverDecoderInstallation,
    private val isInstalled: (VideoDecoder) -> Boolean,
    private val publishProgress: () -> Unit,
    private val onFatal: (VideoDecoder, String, ReceiverDecoderEvents) -> Unit,
    private val onCreateFailure: (Long, Throwable) -> Unit,
) {
    fun create(
        mime: String,
        width: Int,
        height: Int,
        surface: Surface,
        generation: Long,
        policy: VideoDecoderPolicy,
        events: ReceiverDecoderEvents,
        current: () -> Boolean,
        install: (VideoDecoder) -> Unit,
    ): DecoderStart {
        val decoder = VideoDecoder(mime, width, height, surface, generation, policy) {
            Log.i("SCRecv", "[dec] $it")
        }
        recovery.attach(
            decoder,
            events::backlog,
            events::requestKeyframe,
            events::presented,
            fatal = { source, reason ->
                publishProgress()
                onFatal(source, reason, events)
            },
            isInstalled = { isInstalled(decoder) },
        )
        return installation.configure(
            current = current,
            start = decoder::start,
            discard = decoder::retire,
            failed = { onCreateFailure(generation, it) },
            install = { install(decoder); decoder.isRunning },
        )
    }
}
