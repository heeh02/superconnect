package com.superconnect.receiver

import android.content.Intent
import android.content.Context
import android.media.projection.MediaProjectionConfig
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.provider.Settings

/** Root-only composition facts for one Source control session. */
internal class StandardSourceControlComposition(val enabled: Boolean) : AutoCloseable {
    private val shared = if (enabled) sharedLease() else null
    val bridge = shared?.bridge ?: AndroidSourceControlBridge(false)
    val consented: Boolean get() = shared?.consent == true
    val negotiated: Boolean get() = shared?.negotiated == true
    @Volatile var onControlStateChanged: (() -> Unit)? = null

    init {
        if (enabled) bridge.onRemoteControlInvalidated = {
            shared?.negotiated = false
            onControlStateChanged?.invoke()
        }
    }

    fun setConsent(value: Boolean, negotiate: Boolean) {
        if (!enabled) return
        shared?.consent = value
        bridge.setConsent(value)
        if (negotiate) shared?.negotiated = value && bridge.serviceConnected()
    }

    fun updateConsent(value: Boolean, activeSession: Boolean): Boolean {
        if (!enabled || (activeSession && !negotiated)) return false
        setConsent(value, negotiate = !activeSession)
        return true
    }

    fun updateConsent(
        value: Boolean,
        connection: StandardSourceConnectionState,
    ): ProductCapabilityProfileV2? {
        val active = connection !in setOf(
            StandardSourceConnectionState.Idle,
            StandardSourceConnectionState.Closed,
            StandardSourceConnectionState.Failed,
        )
        if (!updateConsent(value, active)) return null
        return if (active) null else profile()
    }

    fun profile(): ProductCapabilityProfileV2 {
        val effective = enabled && consented && bridge.serviceConnected()
        shared?.negotiated = effective
        return ProductPolicy.sourceWorkspaceProfileV2(effective)
    }

    fun serviceStatus(): String = if (bridge.serviceConnected()) "Accessibility 服务已连接" else
        "Accessibility 服务未连接"

    fun openSettings(context: Context) {
        if (enabled) context.startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
    }

    fun projectionIntent(manager: MediaProjectionManager): Intent =
        if (negotiated && Build.VERSION.SDK_INT >= 34) {
            manager.createScreenCaptureIntent(MediaProjectionConfig.createConfigForDefaultDisplay())
        } else manager.createScreenCaptureIntent()

    fun reset() {
        shared?.consent = false
        shared?.negotiated = false
        bridge.setConsent(false)
    }

    override fun close() {
        if (enabled) synchronized(StandardSourceControlComposition::class.java) {
            sharedLeaseValue = null
        }
        bridge.close()
    }

    private data class SharedLease(
        val bridge: AndroidSourceControlBridge,
        var consent: Boolean = false,
        var negotiated: Boolean = false,
    )

    private companion object {
        private var sharedLeaseValue: SharedLease? = null

        @Synchronized fun sharedLease(): SharedLease {
            return sharedLeaseValue ?: SharedLease(AndroidSourceControlBridge(true)).also {
                sharedLeaseValue = it
            }
        }
    }
}
