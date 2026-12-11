package com.superconnect.receiver

import android.content.Context

/** Physical Standard composition with receiver, sender, low-latency, and local-feedback support. */
internal object AndroidProductFeatures {
    val compositionMarker: String get() = ProductPolicy.compositionMarker

    fun acceptsPeerLowLatency(peerRequested: Boolean): Boolean =
        ProductPolicy.acceptsPeerLowLatency(peerRequested)

    fun decoderPolicy(lowLatencyEnabled: Boolean): VideoDecoderPolicy =
        StandardLowLatencyDecoderPolicy(lowLatencyEnabled)

    fun createLocalInputFeedback(): LocalInputFeedback = StandardLocalInkFeedback()

    fun createWorkspaceChrome(
        context: Context,
        internalControlOptIn: Boolean = false,
        onReceiverChromeVisibilityChanged: (Boolean) -> Unit = {},
    ): EditionWorkspaceChrome = StandardWorkspaceChrome(
        context,
        internalControlOptIn,
        onReceiverChromeVisibilityChanged,
    )

    fun createWorkspaceChrome(
        context: Context,
        onReceiverChromeVisibilityChanged: (Boolean) -> Unit,
    ): EditionWorkspaceChrome = StandardWorkspaceChrome(
        context,
        false,
        onReceiverChromeVisibilityChanged,
    )

    fun registerReceiverRuntime(provider: () -> ProductReceiverRuntimeFacts?): Long =
        AndroidDeviceEvidenceRuntime.registerReceiver(provider)

    fun unregisterReceiverRuntime(token: Long) =
        AndroidDeviceEvidenceRuntime.unregisterReceiver(token)
}
