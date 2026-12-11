package com.superconnect.receiver

import android.media.MediaFormat
import android.view.MotionEvent
import android.view.View
import android.widget.FrameLayout

/**
 * Product-neutral seams used by the shared receiver. Concrete implementations live in exactly one
 * single `src/standard` source set, so the product graph cannot silently split into local tiers.
 */
internal interface VideoDecoderPolicy {
    val queueCapacity: Int

    /** A bounded list of codec configuration attempts, selected by the edition implementation. */
    fun attemptCount(sdkInt: Int): Int

    /** Apply edition-owned optional hints to a fresh format before MediaCodec.configure(). */
    fun configureFormat(format: MediaFormat, sdkInt: Int, attempt: Int)

    fun describeAttempt(sdkInt: Int, attempt: Int): String
}

/** Optional local feedback owned by the Standard product adapter. */
internal interface LocalInputFeedback {
    fun attach(root: FrameLayout, stallProvider: () -> Boolean)

    fun onTouch(
        event: MotionEvent,
        enabled: Boolean,
        fingerAsPen: Boolean,
        drawingMode: Boolean,
        videoBounds: View,
    )

    fun endStroke()
    fun clear()
}

/** Standard-owned workspace chrome. */
internal interface EditionWorkspaceChrome {
    fun attach(root: FrameLayout)
    fun setCommercialAuthorized(authorized: Boolean)
    /** Separate source-role authorization; a supporter grant still permits the receiver runtime. */
    fun setSourceAuthorized(authorized: Boolean)
    fun setReceiverFullscreen(fullscreen: Boolean)
    fun consumeBackPress(): Boolean
    fun onActivityResume() {}
    fun onActivityResult(requestCode: Int, resultCode: Int, data: android.content.Intent?): Boolean
    fun onActivityStop()
    fun close(finishing: Boolean)
}

/** Product-neutral receiver runtime snapshot. */
internal data class ProductInputRuntimeFacts(
    val sessionGeneration: Long,
    val captured: Long,
    val forwarded: Long,
)

internal data class ProductReceiverRuntimeFacts(
    val sessionGeneration: Long,
    val decoderGeneration: Long,
    val streamEpoch: Long,
    val activeOwnerCount: Int,
    val localPeerIdSha256: String,
    val remotePeerIdSha256: String,
    val transportBindingSha256: String,
    val listenerOrigin: String,
    val inputPolicy: String,
    val receiverComplete: Long,
    val decoderSubmit: Long,
    val decoderOutput: Long,
    val renderCalled: Long,
    val presented: Long,
    val input: ProductInputRuntimeFacts,
)
