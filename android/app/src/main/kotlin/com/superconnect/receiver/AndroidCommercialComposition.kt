package com.superconnect.receiver

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.content.pm.PackageManager
import android.widget.FrameLayout

/**
 * Standard Android commercial composition root. It owns the distribution-channel choice and the
 * Direct Runtime SDK effect so MainActivity only forwards lifecycle events to the commercial gate.
 */
internal class AndroidCommercialComposition(
    private val activity: Activity,
) : AutoCloseable {
    private val appGalleryEffect: HuaweiAppGalleryIapEffect?
    val access: CommercialAccessGate
    val runtimeDirectAccess: CommercialRuntimeDirectAccess?
    val usesRuntimeDirect: Boolean get() = runtimeDirectAccess != null
    val runtimeSignOutAction: (() -> Unit)? get() = runtimeDirectAccess?.let { { it.signOut() } }
    val runtimeAccountActionTitle: String
        get() = if (usesRuntimeDirect) "管理账号" else "删除账号与授权数据"

    init {
        val configuration = CommercialActivationConfiguration.fromResources(activity)
        val purchaseChannel = purchaseChannel()
        val runtimeLoad = if (purchaseChannel == CommercialPurchaseChannel.ApprovedDirectApk) {
            CommercialRuntimeConfiguration.fromAssets(activity)
        } else null
        val runtimeConfiguration = when {
            runtimeLoad == null || runtimeLoad.isSuccess && runtimeLoad.getOrNull() == null ->
                CommercialRuntimeConfigAvailability.Missing
            runtimeLoad.isFailure -> CommercialRuntimeConfigAvailability.Invalid
            else -> CommercialRuntimeConfigAvailability.Valid
        }
        runtimeDirectAccess = when (CommercialRuntimePolicy.select(
            if (purchaseChannel == CommercialPurchaseChannel.AppGalleryStore) {
                CommercialRuntimeDistribution.AppGalleryStore
            } else CommercialRuntimeDistribution.ApprovedDirectApk,
            runtimeConfiguration,
        )) {
            CommercialRuntimeSelection.Locked -> CommercialRuntimeDirectAccess(
                activity, null,
            )
            CommercialRuntimeSelection.Runtime ->
                CommercialRuntimeDirectAccess(activity, runtimeLoad?.getOrNull())
            CommercialRuntimeSelection.Legacy -> null
        }
        if (runtimeDirectAccess != null) configuration.verificationKeySEC1?.fill(0)
        appGalleryEffect = if (purchaseChannel == CommercialPurchaseChannel.AppGalleryStore) {
            runCatching { HuaweiAppGalleryIapEffect(HuaweiAppGalleryIapBridge(activity)) }.getOrNull()
        } else null
        access = CommercialAccessGate(
            activity,
            if (runtimeDirectAccess == null) configuration
            else CommercialActivationConfiguration.unconfigured(),
            storeAdapter = appGalleryEffect?.let(::AppGalleryPurchaseAdapter),
            purchaseChannel = purchaseChannel,
        )
    }

    fun bindRuntime(
        root: FrameLayout,
        isRuntimeStarted: () -> Boolean,
        setCommercialLocked: (Boolean) -> Unit,
        startAuthorizedRuntime: (Boolean) -> Unit,
        stopAuthorizedRuntime: () -> Unit,
        updateAuthorizedRuntime: (Boolean) -> Unit,
    ): Boolean {
        val runtime = runtimeDirectAccess ?: return false
        runtime.onAuthorizationChanged = { authorization ->
            if (authorization != null) {
                setCommercialLocked(false)
                runtime.removeLocked(root)
                if (isRuntimeStarted()) updateAuthorizedRuntime(authorization.sourceAuthorized)
                else startAuthorizedRuntime(authorization.sourceAuthorized)
            } else if (isRuntimeStarted() && !activity.isFinishing) {
                setCommercialLocked(true)
                stopAuthorizedRuntime()
                runtime.renderLocked(root, ::showLockedWirelessSettings)
            }
        }
        runtime.renderLocked(root, ::showLockedWirelessSettings)
        runtime.start()
        return true
    }

    /** Completes the Standard cold-start gate after root/debug composition has been ruled out. */
    fun initializeStandardRuntime(
        root: FrameLayout,
        initialCallback: String?,
        isRuntimeStarted: () -> Boolean,
        setCommercialLocked: (Boolean) -> Unit,
        startAuthorizedRuntime: (Boolean) -> Unit,
        stopAuthorizedRuntime: () -> Unit,
        updateAuthorizedRuntime: (Boolean) -> Unit,
    ) {
        if (bindRuntime(root, isRuntimeStarted, setCommercialLocked,
                startAuthorizedRuntime, stopAuthorizedRuntime, updateAuthorizedRuntime)) return
        access.onAuthorizationChanged = { runtimeGrant -> activity.runOnUiThread {
            val sourceAuthorized = runtimeGrant == CommercialRuntimeGrant.ALL_DEVICE
            if (runtimeGrant != null) {
                setCommercialLocked(false)
                access.removeLocked(root)
                if (isRuntimeStarted()) updateAuthorizedRuntime(sourceAuthorized)
                else startAuthorizedRuntime(sourceAuthorized)
            } else if (isRuntimeStarted() && !activity.isFinishing) {
                setCommercialLocked(true)
                stopAuthorizedRuntime()
                access.renderLocked(root, ::showLockedWirelessSettings)
            }
        } }
        val cachedRuntimeGrant = restoreCachedGrantAndConsume(initialCallback)
        if (cachedRuntimeGrant == null) {
            setCommercialLocked(true)
            access.renderLocked(root, ::showLockedWirelessSettings)
            return
        }
        setCommercialLocked(false)
        startAuthorizedRuntime(cachedRuntimeGrant == CommercialRuntimeGrant.ALL_DEVICE)
    }

    fun onRuntimeResume() = runtimeDirectAccess?.onResume()
    fun manageRuntimeAccount() = runtimeDirectAccess?.manageAccount()
    fun requestAccountDeletion() = runtimeDirectAccess?.manageAccount() ?: access.requestAccountDeletion()
    fun restoreRuntimeAccess() = runtimeDirectAccess?.restoreAccess()

    /** Restore a cached grant, then retain a cold-start callback until email account proof. */
    fun restoreCachedGrantAndConsume(initialCallback: String?): CommercialRuntimeGrant? {
        if (runtimeDirectAccess != null) return null
        val restored = access.restoreCachedGrant()
        access.consumeDirectCheckoutCallback(initialCallback)
        return restored
    }

    /** Forward a warm singleTop browser return to the pending direct adapter. */
    fun consumeWarmCallback(intent: Intent): Boolean =
        runtimeDirectAccess == null && access.consumeDirectCheckoutCallback(intent.dataString)

    fun consumeActivityResult(requestCode: Int, data: Intent?): Boolean =
        appGalleryEffect?.onActivityResult(requestCode, data) == true

    fun showLockedWirelessSettings() {
        AlertDialog.Builder(activity)
            .setTitle("无线连接 / 设置")
            .setMessage("登录并激活后即可开启无线连接。")
            .setPositiveButton("知道了", null)
            .show()
    }

    override fun close() {
        runtimeDirectAccess?.close()
        access.close()
        appGalleryEffect?.close()
    }

    private fun purchaseChannel(): CommercialPurchaseChannel {
        val metadata = runCatching {
            activity.packageManager.getApplicationInfo(
                activity.packageName,
                PackageManager.GET_META_DATA,
            ).metaData
        }.getOrNull()
        return CommercialPurchaseChannel.fromWireValue(
            metadata?.getString(CommercialPurchaseChannel.METADATA_NAME),
        )
    }
}
