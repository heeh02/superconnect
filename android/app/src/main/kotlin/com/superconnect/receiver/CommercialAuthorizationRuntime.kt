package com.superconnect.receiver

import android.content.Context

/** Composition-root commercial verifier/cache. It never exposes a grant to Rust capability policy. */
internal class CommercialAuthorizationRuntime(
    context: Context,
    private val configuration: CommercialActivationConfiguration,
    private val deviceKeys: CommercialDeviceKeyStore = CommercialDeviceKeyStore(),
    private val cache: CommercialGrantStore = CommercialGrantStore(context),
) : AutoCloseable {
    private val service: CommercialLicenseServiceClient? = if (configuration.productionReady) {
        runCatching { CommercialLicenseServiceClient(configuration) }.getOrNull()
    } else null

    val productionReady: Boolean get() = configuration.productionReady && service != null

    val stateOwner = CommercialActivationStateOwner(
        effects = service ?: UnconfiguredCommercialActivationEffects,
        createDeviceProof = deviceKeys::sign,
        deviceThumbprint = deviceKeys::thumbprint,
        verifyGrant = ::verifyGrant,
        initiallyLocked = if (productionReady) CommercialActivationLockReason.AwaitingAccount
            else CommercialActivationLockReason.ConfigurationUnavailable,
    )

    fun restoreCachedGrant(): CommercialRuntimeGrant? {
        if (!productionReady) return null
        val cached = cache.load() ?: return null
        if (stateOwner.restoreAuthorized(cached)) return stateOwner.runtimeGrant
        cached.token.fill(0)
        cache.clear()
        return null
    }

    fun persistGrant(grant: CommercialSignedGrant): Boolean =
        if (productionReady) cache.save(grant) else false

    fun clearGrant() = cache.clear()

    fun markAccountDeleted(): Boolean = cache.markAccountDeleted().complete

    private fun verifyGrant(grant: CommercialSignedGrant): CommercialRuntimeGrant? {
        if (!configuration.productionReady) return null
        val publicKey = configuration.verificationKeySEC1?.copyOf() ?: return null
        val issuer = configuration.issuer ?: return null
        val audience = configuration.audience ?: return null
        val thumbprint = runCatching { deviceKeys.thumbprint() }.getOrNull() ?: return null
        val wallClock = (System.currentTimeMillis() / 1_000).coerceAtLeast(0L)
        return try {
            CommercialGrantNative.verify(
                token = grant.token,
                publicKeySEC1 = publicKey,
                issuer = issuer,
                audience = audience,
                deviceThumbprint = thumbprint,
                wallClockSeconds = wallClock,
                trustedServerTimeSeconds = grant.serverTimeUnixSeconds,
            )?.grant
        } catch (_: Throwable) {
            null
        } finally {
            publicKey.fill(0)
            thumbprint.fill(0)
        }
    }

    override fun close() {
        stateOwner.close()
        service?.close()
    }
}
