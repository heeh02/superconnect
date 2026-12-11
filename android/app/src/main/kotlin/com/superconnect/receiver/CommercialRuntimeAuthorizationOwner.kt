package com.superconnect.receiver

import android.content.Context
import org.json.JSONObject

internal data class CommercialRuntimeAuthorizationInvalidation(
    val fence: CommercialGrantFenceResult,
    val operationGeneration: Long,
)

internal data class CommercialRuntimeCacheVerification(
    val status: Int,
    val verified: CommercialRuntimeVerifiedLicenseV2?,
)

internal enum class CommercialRuntimeLicensePersistenceResult {
    Saved,
    Stale,
    ReauthenticationRequired,
    StorageUnavailable,
}

internal sealed interface CommercialRuntimeCachedAuthorizationResult {
    object Stale : CommercialRuntimeCachedAuthorizationResult
    object NoStoredLicense : CommercialRuntimeCachedAuthorizationResult
    object InvalidStoredLicense : CommercialRuntimeCachedAuthorizationResult
    object VerificationUnavailable : CommercialRuntimeCachedAuthorizationResult
    data class Held(val reason: String) : CommercialRuntimeCachedAuthorizationResult
    data class Authorized(
        val authorization: CommercialRuntimeAuthorization,
        val changed: Boolean,
    ) : CommercialRuntimeCachedAuthorizationResult
}

/** Owns the Direct v2 cache, verification results, and authorization-operation fence. */
internal class CommercialRuntimeAuthorizationOwner(
    private val grantCache: CommercialGrantStore,
    private val cachedLicenseVerifier: (
        handle: Long,
        token: ByteArray,
        trustedServerTime: Long,
    ) -> CommercialRuntimeCacheVerification?,
) : AutoCloseable {
    constructor(context: Context) : this(
        CommercialGrantStore.directRuntimeV2(context),
        ::verifyCachedLicenseWithSdk,
    )

    private val lock = Any()
    private val operationFence = CommercialRuntimeOperationFence()
    private var cachedAuthorization: CommercialRuntimeAuthorization? = null
    private var localAuthorizationInvalidated = false
    private var closed = false

    fun snapshotGeneration(): Long = operationFence.snapshot()

    fun advanceForUserAction(): Long = operationFence.advance()

    fun isCurrent(operationGeneration: Long): Boolean =
        operationFence.isCurrent(operationGeneration) && synchronized(lock) { !closed }

    fun dispatchIfCurrent(operationGeneration: Long, dispatch: () -> Unit): Boolean {
        var dispatched = false
        val committed = operationFence.commitIfCurrent(operationGeneration) {
            if (synchronized(lock) { !closed }) {
                dispatch()
                dispatched = true
            }
        }
        return committed && dispatched
    }

    fun commitIfCurrent(operationGeneration: Long, action: () -> Unit): Boolean =
        operationFence.commitIfCurrent(operationGeneration) {
            synchronized(lock) { if (!closed) action() }
        }

    fun cachedAuthorization(): CommercialRuntimeAuthorization? =
        synchronized(lock) { cachedAuthorization }

    fun authorize(
        authorization: CommercialRuntimeAuthorization,
        operationGeneration: Long,
    ): Boolean = commitIfCurrent(operationGeneration) {
        cachedAuthorization = authorization
        localAuthorizationInvalidated = false
    }

    fun clearCachedAuthorization(operationGeneration: Long): Boolean =
        commitIfCurrent(operationGeneration) { cachedAuthorization = null }

    fun persistVerifiedLicense(
        tokenText: String,
        trustedServerTime: Long,
        operationGeneration: Long,
        explicitReauthentication: Boolean,
    ): CommercialRuntimeLicensePersistenceResult {
        val token = tokenText.toByteArray(Charsets.UTF_8)
        var result = CommercialRuntimeLicensePersistenceResult.StorageUnavailable
        try {
            val committed = operationFence.commitIfCurrent(operationGeneration) {
                synchronized(lock) {
                    when {
                        closed -> result = CommercialRuntimeLicensePersistenceResult.Stale
                        !CommercialRuntimePolicy.canPersistVerifiedLicense(
                            localAuthorizationInvalidated, explicitReauthentication,
                        ) ->
                            result = CommercialRuntimeLicensePersistenceResult.ReauthenticationRequired
                        else -> {
                            val saved = grantCache.save(CommercialSignedGrant(token, trustedServerTime))
                            if (saved) {
                                localAuthorizationInvalidated = false
                                result = CommercialRuntimeLicensePersistenceResult.Saved
                            }
                        }
                    }
                }
            }
            return if (committed) result else CommercialRuntimeLicensePersistenceResult.Stale
        } finally {
            token.fill(0)
        }
    }

    fun refreshCachedAuthorization(
        handle: Long,
        operationGeneration: Long,
    ): CommercialRuntimeCachedAuthorizationResult {
        if (handle == 0L || !isCurrent(operationGeneration)) {
            return CommercialRuntimeCachedAuthorizationResult.Stale
        }
        val previous = synchronized(lock) {
            if (closed) return CommercialRuntimeCachedAuthorizationResult.Stale
            cachedAuthorization
        }
        val invalidated = synchronized(lock) { localAuthorizationInvalidated }
        if (invalidated) {
            val committed = commitIfCurrent(operationGeneration) { cachedAuthorization = null }
            if (!committed) return CommercialRuntimeCachedAuthorizationResult.Stale
            return if (previous != null) {
                CommercialRuntimeCachedAuthorizationResult.Held("cached access invalidated")
            } else {
                CommercialRuntimeCachedAuthorizationResult.NoStoredLicense
            }
        }

        val stored = grantCache.load() ?: run {
            val committed = commitIfCurrent(operationGeneration) { cachedAuthorization = null }
            if (!committed) return CommercialRuntimeCachedAuthorizationResult.Stale
            return if (previous != null) {
                CommercialRuntimeCachedAuthorizationResult.Held("cached access unavailable")
            } else {
                CommercialRuntimeCachedAuthorizationResult.NoStoredLicense
            }
        }
        val verification = try {
            cachedLicenseVerifier(handle, stored.token, stored.serverTimeUnixSeconds)
        } finally {
            stored.token.fill(0)
        } ?: return CommercialRuntimeCachedAuthorizationResult.Stale
        if (!isCurrent(operationGeneration)) return CommercialRuntimeCachedAuthorizationResult.Stale

        val disposition = CommercialRuntimePolicy.cachedLicenseDisposition(
            verification.status, verification.verified,
        )
        return when (disposition) {
            CommercialRuntimeCachedLicenseDisposition.Admit -> {
                val verified = checkNotNull(verification.verified)
                val authorization = checkNotNull(
                    CommercialRuntimePolicy.authorizationForVerifiedLicense(verified),
                )
                var changed = false
                val committed = commitIfCurrent(operationGeneration) {
                    changed = cachedAuthorization != authorization
                    cachedAuthorization = authorization
                    localAuthorizationInvalidated = false
                }
                if (!committed) CommercialRuntimeCachedAuthorizationResult.Stale
                else CommercialRuntimeCachedAuthorizationResult.Authorized(authorization, changed)
            }
            CommercialRuntimeCachedLicenseDisposition.Hold -> {
                val verified = checkNotNull(verification.verified)
                val reason = CommercialRuntimePolicy.runtimeAdmissionHoldReason(verified)
                    ?: "runtime direct access held"
                val committed = commitIfCurrent(operationGeneration) { cachedAuthorization = null }
                if (!committed) CommercialRuntimeCachedAuthorizationResult.Stale
                else CommercialRuntimeCachedAuthorizationResult.Held(reason)
            }
            CommercialRuntimeCachedLicenseDisposition.ClearInvalidDirectToken -> {
                val committed = commitIfCurrent(operationGeneration) {
                    cachedAuthorization = null
                    grantCache.clear()
                }
                if (!committed) CommercialRuntimeCachedAuthorizationResult.Stale
                else CommercialRuntimeCachedAuthorizationResult.InvalidStoredLicense
            }
            CommercialRuntimeCachedLicenseDisposition.KeepLocked -> {
                val committed = commitIfCurrent(operationGeneration) { cachedAuthorization = null }
                if (!committed) CommercialRuntimeCachedAuthorizationResult.Stale
                else CommercialRuntimeCachedAuthorizationResult.VerificationUnavailable
            }
        }
    }

    fun invalidate(
        accountDeleted: Boolean,
        expectedGeneration: Long? = null,
    ): CommercialRuntimeAuthorizationInvalidation? {
        val generation = if (expectedGeneration == null) {
            operationFence.advance()
        } else {
            operationFence.advanceIfCurrent(expectedGeneration) ?: return null
        }
        val active = synchronized(lock) {
            if (closed) false else {
                cachedAuthorization = null
                localAuthorizationInvalidated = true
                true
            }
        }
        if (!active) return null
        val fence = if (accountDeleted) grantCache.markAccountDeleted()
        else grantCache.markAccessRevoked()
        return CommercialRuntimeAuthorizationInvalidation(fence, generation)
    }

    override fun close() {
        val shouldClose = synchronized(lock) {
            if (closed) false else {
                closed = true
                cachedAuthorization = null
                true
            }
        }
        if (shouldClose) operationFence.advance()
    }

    private companion object {
        fun verifyCachedLicenseWithSdk(
            handle: Long,
            token: ByteArray,
            trustedServerTime: Long,
        ): CommercialRuntimeCacheVerification? {
            if (handle == 0L || token.isEmpty() || token.size > 4_096 ||
                trustedServerTime <= 0L) {
                return CommercialRuntimeCacheVerification(
                    CommercialRuntimeAbi.STATUS_INVALID_ARGUMENT, null,
                )
            }
            val now = (System.currentTimeMillis() / 1_000).coerceAtLeast(0L)
            if (now <= 0L) {
                return CommercialRuntimeCacheVerification(
                    CommercialRuntimeAbi.STATUS_INVALID_ARGUMENT, null,
                )
            }
            val response = CommercialRuntimeNative.verifyCachedLicenseV2(
                handle, token, now, trustedServerTime,
            ) ?: return CommercialRuntimeCacheVerification(
                CommercialRuntimeAbi.STATUS_INTERNAL_ERROR, null,
            )
            if (response.status != CommercialRuntimeAbi.STATUS_OK) {
                return CommercialRuntimeCacheVerification(response.status, null)
            }
            val fields = response.outcomeJson?.let { runCatching { JSONObject(it) }.getOrNull() }
                ?: return CommercialRuntimeCacheVerification(
                    CommercialRuntimeAbi.STATUS_PROTOCOL_ERROR, null,
                )
            val verified = runCatching {
                CommercialRuntimeVerifiedLicenseV2.parse(fields)
            }.getOrNull() ?: return CommercialRuntimeCacheVerification(
                CommercialRuntimeAbi.STATUS_PROTOCOL_ERROR, null,
            )
            return CommercialRuntimeCacheVerification(CommercialRuntimeAbi.STATUS_OK, verified)
        }
    }

}
