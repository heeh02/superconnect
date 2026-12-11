package com.superconnect.receiver

import android.content.Context
import java.net.URI
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** Narrow seam for the SDK-owned SC-DEVICE-PROOF canonical message helper. */
internal fun interface CommercialRuntimeProofBuilder {
    fun canonicalMessage(payloadBase64Url: String, publicKeySEC1: ByteArray): ByteArray?
}

/** Thin Android consumer of the synchronous commercial runtime C ABI. */
internal class CommercialRuntimeSdk(
    context: Context,
    private val configuration: CommercialRuntimeConfiguration,
    private val listener: Listener,
    private val deviceKeys: CommercialDeviceKeyStore = CommercialDeviceKeyStore(context),
    private val proofBuilder: CommercialRuntimeProofBuilder? = null,
    private val executor: ExecutorService = Executors.newSingleThreadExecutor {
        Thread(it, "sc-commercial-runtime").apply { isDaemon = true }
    },
) : AutoCloseable {
    interface Listener {
        fun onHostedUrl(url: String, operationGeneration: Long)
        fun onLocked(reason: String, operationGeneration: Long)
        fun onAuthorized(authorization: CommercialRuntimeAuthorization, operationGeneration: Long)
    }

    private val lock = Any()
    private val authorizationOwner = CommercialRuntimeAuthorizationOwner(context)
    private val performQueued = AtomicBoolean(false)
    private var handle: Long
    private var closed = false
    private var activeCommand: Int? = null
    private var clientNeedsRecreate = false
    private var pendingCommand: Pair<Int, Boolean>? = null
    private var openedHostedUrl: Pair<String, String>? = null

    init {
        handle = createClientOrThrow()
    }

    fun start() = enqueuePerform(COMMAND_ENSURE_ACCESS, userInitiated = false)
    fun ensureAccess() = enqueuePerform(
        COMMAND_ENSURE_ACCESS, userInitiated = true, advanceAuthorizationGeneration = true,
    )
    fun manageAccount() = enqueuePerform(
        COMMAND_MANAGE_ACCOUNT, userInitiated = true, advanceAuthorizationGeneration = true,
    )
    fun restoreAccess() = enqueuePerform(
        COMMAND_RESTORE_ACCESS, userInitiated = true, advanceAuthorizationGeneration = true,
    )
    fun signOut() {
        val invalidation = authorizationOwner.invalidate(accountDeleted = false) ?: return
        notifyLocked(when {
            !invalidation.fence.durable -> "runtime sign out local fence unavailable"
            !invalidation.fence.cacheCleared -> "runtime sign out local cache fenced"
            else -> "runtime sign out pending"
        }, invalidation.operationGeneration)
        enqueuePerform(COMMAND_SIGN_OUT, userInitiated = true)
    }

    /** Foreground recovery is a read-only SDK perform; no direct callback is consumed here. */
    fun onResume() {
        val command = synchronized(lock) {
            CommercialRuntimePolicy.foregroundCommand(activeCommand, COMMAND_ENSURE_ACCESS)
        }
        enqueuePerform(command, userInitiated = false)
    }

    override fun close() {
        authorizationOwner.close()
        val owned: Long
        synchronized(lock) {
            if (closed) return
            closed = true
            owned = handle
            handle = 0L
        }
        val cleanup = {
            if (owned != 0L) CommercialRuntimeNative.nativeDestroy(owned)
        }
        runCatching { executor.execute(cleanup) }
        executor.shutdown()
    }

    private fun enqueuePerform(
        command: Int,
        userInitiated: Boolean,
        advanceAuthorizationGeneration: Boolean = false,
    ) {
        if (userInitiated && advanceAuthorizationGeneration) {
            if (synchronized(lock) { closed }) return
            authorizationOwner.advanceForUserAction()
        }
        synchronized(lock) {
            if (closed) return
            if (userInitiated) openedHostedUrl = null
            if (performQueued.get()) {
                pendingCommand = command to userInitiated
                return
            }
        }
        if (!performQueued.compareAndSet(false, true)) return
        runCatching {
            executor.execute {
                val generation = authorizationOwner.snapshotGeneration()
                try {
                    if (isAuthorizationGenerationCurrent(generation)) {
                        performUntilStable(command, userInitiated, generation)
                    }
                } finally {
                    performQueued.set(false)
                    val pending = synchronized(lock) {
                        pendingCommand.also { pendingCommand = null }
                    }
                    pending?.let { enqueuePerform(it.first, it.second) }
                }
            }
        }.onFailure {
            performQueued.set(false)
            notifyLocked("runtime worker unavailable", authorizationOwner.snapshotGeneration())
        }
    }

    private fun performUntilStable(
        command: Int,
        userInitiated: Boolean,
        operationGeneration: Long,
    ) {
        if (!isAuthorizationGenerationCurrent(operationGeneration) ||
            !switchCommand(command, operationGeneration)) return
        if (refreshCachedGrant(notify = true, operationGeneration)) return
        repeat(MAX_ACTION_STEPS) {
            if (!isAuthorizationGenerationCurrent(operationGeneration)) return
            val ownedHandle = synchronized(lock) { if (closed) 0L else handle }
            if (ownedHandle == 0L) return
            val result = CommercialRuntimeNative.perform(ownedHandle, command)
                ?: return lockWithoutInvalidating("runtime outcome unavailable", operationGeneration)
            if (!isAuthorizationGenerationCurrent(operationGeneration)) return
            when (CommercialRuntimePolicy.performDisposition(result.status)) {
                CommercialRuntimePerformDisposition.PreserveVerifiedCache ->
                    return preserveOrLock("runtime transport unavailable", operationGeneration)
                CommercialRuntimePerformDisposition.LockCurrentSession ->
                    return lockWithoutInvalidating(
                        "runtime perform rejected status=${result.status}", operationGeneration,
                    )
                CommercialRuntimePerformDisposition.ProcessOutcome -> Unit
            }
            val json = result.outcomeJson
                ?: return lockWithoutInvalidating("runtime outcome rejected", operationGeneration)
            val outcome = CommercialRuntimeOutcome.parse(json)
                ?: return lockWithoutInvalidating("runtime outcome rejected", operationGeneration)
            if (!isAuthorizationGenerationCurrent(operationGeneration)) return
            if (outcome.access.applicationId != configuration.applicationId ||
                outcome.access.clientTargetId != configuration.clientTargetId) {
                return lockWithoutInvalidating("runtime target mismatch", operationGeneration)
            }
            val actionComplete = outcome.nextAction is CommercialRuntimeNextAction.Complete
            when (CommercialRuntimePolicy.invalidationDisposition(
                command, outcome.access.status, outcome.state,
                outcome.access.safeReasonCode, actionComplete,
            )) {
                CommercialRuntimeInvalidationDisposition.AccountDeleted ->
                    return invalidateAndLock(
                        "runtime account_deleted", accountDeleted = true,
                        expectedGeneration = operationGeneration,
                    )
                CommercialRuntimeInvalidationDisposition.SignedOut ->
                    return invalidateAndLock(
                        "runtime signed_out", expectedGeneration = operationGeneration,
                    )
                CommercialRuntimeInvalidationDisposition.AccessRevoked ->
                    return invalidateAndLock(
                        "runtime access revoked", expectedGeneration = operationGeneration,
                    )
                CommercialRuntimeInvalidationDisposition.None -> Unit
            }
            if (command == COMMAND_SIGN_OUT) {
                return lockWithoutInvalidating(
                    "runtime sign out outcome rejected", operationGeneration,
                )
            }
            val verifiedLicense = CommercialRuntimePolicy.verifiedLicenseForOutcome(outcome)
            if (outcome.access.status == "active" || outcome.access.status == "grace") {
                val verified = verifiedLicense ?: return lockWithoutInvalidating(
                    "runtime v2 license verification mismatch", operationGeneration,
                )
                val persisted = authorizationOwner.persistVerifiedLicense(
                    outcome.access.licenseEnvelope!!,
                    outcome.access.issuedAt,
                    operationGeneration,
                    explicitReauthentication = userInitiated &&
                        command in setOf(COMMAND_ENSURE_ACCESS, COMMAND_RESTORE_ACCESS),
                )
                when (persisted) {
                    CommercialRuntimeLicensePersistenceResult.Saved -> Unit
                    CommercialRuntimeLicensePersistenceResult.Stale -> return
                    CommercialRuntimeLicensePersistenceResult.ReauthenticationRequired ->
                        return lockWithoutInvalidating(
                            "runtime sign-out requires explicit reauthentication",
                            operationGeneration,
                        )
                    CommercialRuntimeLicensePersistenceResult.StorageUnavailable ->
                        return lockWithoutInvalidating(
                            "runtime license cache unavailable", operationGeneration,
                        )
                }
                val authorization = CommercialRuntimePolicy.authorizationForVerifiedLicense(verified)
                if (authorization == null) {
                    finishCommand(operationGeneration)
                    return lockWithoutInvalidating(
                        CommercialRuntimePolicy.runtimeAdmissionHoldReason(verified)
                            ?: "runtime direct access held",
                        operationGeneration,
                    )
                }
                val published = authorizationOwner.authorize(authorization, operationGeneration)
                if (!published) return
                finishCommand(operationGeneration)
                notifyAuthorized(authorization, operationGeneration)
                return
            }
            when (val action = outcome.nextAction) {
                is CommercialRuntimeNextAction.OpenHostedUrl -> {
                    if (authorizationOwner.cachedAuthorization() != null && !userInitiated) return
                    if (!trustedHostedUrl(action.url)) {
                        return lockWithoutInvalidating("hosted URL rejected", operationGeneration)
                    }
                    val shouldOpen = synchronized(lock) {
                        val previous = openedHostedUrl
                        if (!CommercialRuntimePolicy.shouldOpenHostedUrl(
                                previous?.first, previous?.second,
                                outcome.runtimeSessionId, action.url, userInitiated,
                            )) {
                            false
                        } else {
                            openedHostedUrl = outcome.runtimeSessionId to action.url
                            true
                        }
                    }
                    if (!isAuthorizationGenerationCurrent(operationGeneration)) return
                    if (shouldOpen) notifyHostedUrl(action.url, operationGeneration)
                    return
                }
                is CommercialRuntimeNextAction.SignDeviceChallenge -> {
                    if (acceptDeviceChallenge(action, operationGeneration) != 0) {
                        if (!isAuthorizationGenerationCurrent(operationGeneration)) return
                        return lockWithoutInvalidating(
                            "device proof rejected", operationGeneration,
                        )
                    }
                    // The SDK queues proof material; immediately poll the same owner again.
                }
                CommercialRuntimeNextAction.Wait,
                is CommercialRuntimeNextAction.UpgradeSdk ->
                    return preserveOrLock("runtime access pending", operationGeneration)
                CommercialRuntimeNextAction.Complete -> {
                    finishCommand(operationGeneration)
                    return preserveOrLock("runtime access pending", operationGeneration)
                }
            }
        }
        lockWithoutInvalidating("runtime action limit reached", operationGeneration)
    }

    private fun acceptDeviceChallenge(
        action: CommercialRuntimeNextAction.SignDeviceChallenge,
        operationGeneration: Long,
    ): Int {
        if (!isAuthorizationGenerationCurrent(operationGeneration)) return -1
        val publicKey = runCatching { deviceKeys.publicKeySEC1() }.getOrNull() ?: return -1
        val canonicalMessage = runCatching {
            proofBuilder?.canonicalMessage(action.payloadBase64Url, publicKey)
        }.getOrNull() ?: run {
            publicKey.fill(0)
            return -1
        }
        val proof = runCatching { deviceKeys.signRuntimeCanonicalMessage(canonicalMessage) }.getOrElse {
            publicKey.fill(0)
            canonicalMessage.fill(0)
            return -1
        }
        return try {
            val publicKeyValue = CommercialLicenseServiceWire.encodeBase64Url(proof.publicKeySEC1)
            val signature = CommercialLicenseServiceWire.encodeBase64Url(proof.signatureDER)
            var status = -1
            val committed = authorizationOwner.commitIfCurrent(operationGeneration) {
                val ownedHandle = synchronized(lock) { if (closed) 0L else handle }
                if (ownedHandle != 0L) {
                    status = CommercialRuntimeNative.nativeAcceptDeviceProof(
                        ownedHandle, action.challengeId, publicKeyValue, signature,
                    )
                }
            }
            if (committed) status else -1
        } catch (_: Throwable) {
            -1
        } finally {
            proof.close()
            publicKey.fill(0)
            canonicalMessage.fill(0)
        }
    }

    private fun createClientOrThrow(): Long {
        val thumbprint = deviceKeys.thumbprint()
        val installationId = try { deviceKeys.runtimeInstallationId() }
        finally { thumbprint.fill(0) }
        val configThumbprint = deviceKeys.thumbprint()
        return try {
            val configJson = configuration.toJson(installationId, configThumbprint)
            val configBytes = configJson.toByteArray(Charsets.UTF_8)
            try {
                CommercialRuntimeNative.createOrNull(configBytes)
            } finally {
                configBytes.fill(0)
            }
        } finally {
            configThumbprint.fill(0)
        } ?: error("commercial runtime SDK unavailable")
    }

    private fun switchCommand(command: Int, operationGeneration: Long): Boolean {
        if (!isAuthorizationGenerationCurrent(operationGeneration)) return false
        val oldHandle: Long
        synchronized(lock) {
            if (closed) return false
            val recreate = clientNeedsRecreate || activeCommand != null && activeCommand != command
            if (!recreate) {
                activeCommand = command
                return true
            }
            oldHandle = handle
            handle = 0L
            activeCommand = command
            clientNeedsRecreate = false
        }
        if (oldHandle != 0L) CommercialRuntimeNative.nativeDestroy(oldHandle)
        val replacement = runCatching { createClientOrThrow() }.getOrNull() ?: run {
            authorizationOwner.commitIfCurrent(operationGeneration) {
                synchronized(lock) { if (!closed) clientNeedsRecreate = true }
            }
            notifyLocked("runtime worker unavailable", operationGeneration)
            return false
        }
        var installed = false
        val committed = authorizationOwner.commitIfCurrent(operationGeneration) {
            synchronized(lock) {
                handle = replacement
                installed = true
            }
        }
        if (!committed || !installed) {
            CommercialRuntimeNative.nativeDestroy(replacement)
            synchronized(lock) {
                if (!closed) {
                    activeCommand = null
                    clientNeedsRecreate = true
                }
            }
            return false
        }
        return true
    }

    private fun finishCommand(operationGeneration: Long) {
        authorizationOwner.commitIfCurrent(operationGeneration) {
            synchronized(lock) {
                activeCommand = null
                clientNeedsRecreate = true
            }
        }
    }

    private fun refreshCachedGrant(
        notify: Boolean,
        operationGeneration: Long,
    ): Boolean {
        val ownedHandle = synchronized(lock) { if (closed) 0L else handle }
        when (val result = authorizationOwner.refreshCachedAuthorization(
            ownedHandle, operationGeneration,
        )) {
            CommercialRuntimeCachedAuthorizationResult.Stale -> return true
            CommercialRuntimeCachedAuthorizationResult.NoStoredLicense -> return false
            CommercialRuntimeCachedAuthorizationResult.InvalidStoredLicense -> {
                if (notify) notifyLocked("cached access could not be verified", operationGeneration)
                return false
            }
            CommercialRuntimeCachedAuthorizationResult.VerificationUnavailable -> {
                if (notify) notifyLocked(
                    "cached Runtime verification unavailable", operationGeneration,
                )
                return false
            }
            is CommercialRuntimeCachedAuthorizationResult.Held -> {
                if (notify) notifyLocked(result.reason, operationGeneration)
                return true
            }
            is CommercialRuntimeCachedAuthorizationResult.Authorized -> {
                if (notify && result.changed) {
                    notifyAuthorized(result.authorization, operationGeneration)
                }
                return false
            }
        }
    }

    private fun preserveOrLock(reason: String, operationGeneration: Long) {
        if (!isAuthorizationGenerationCurrent(operationGeneration)) return
        if (refreshCachedGrant(notify = true, operationGeneration)) return
        if (CommercialRuntimePolicy.preserveCachedOnFailure(
                authorizationOwner.cachedAuthorization() != null,
            )) return
        lockWithoutInvalidating(reason, operationGeneration)
    }

    private fun trustedHostedUrl(value: String): Boolean {
        val target = runCatching { URI(value) }.getOrNull() ?: return false
        if (target.scheme != "https" || target.host.isNullOrBlank() || target.userInfo != null) return false
        return configuration.trustedHostedFlowOrigins.any { origin ->
            val trusted = runCatching { URI(origin) }.getOrNull() ?: return@any false
            trusted.scheme == target.scheme && trusted.host.equals(target.host, ignoreCase = true) &&
                effectivePort(trusted) == effectivePort(target)
        }
    }

    private fun effectivePort(uri: URI): Int = if (uri.port >= 0) uri.port else 443

    fun isAuthorizationGenerationCurrent(operationGeneration: Long): Boolean =
        authorizationOwner.isCurrent(operationGeneration)

    fun dispatchIfAuthorizationGenerationCurrent(
        operationGeneration: Long,
        dispatch: () -> Unit,
    ): Boolean = authorizationOwner.dispatchIfCurrent(operationGeneration, dispatch)

    private fun invalidateAndLock(
        reason: String,
        accountDeleted: Boolean = false,
        expectedGeneration: Long? = null,
    ) {
        if (expectedGeneration != null) finishCommand(expectedGeneration)
        val invalidation =
            authorizationOwner.invalidate(accountDeleted, expectedGeneration) ?: return
        val reasonWithFence = when {
            !invalidation.fence.durable -> "$reason; local fence unavailable"
            !invalidation.fence.cacheCleared -> "$reason; stale cache fenced"
            else -> reason
        }
        notifyLocked(reasonWithFence, invalidation.operationGeneration)
    }

    private fun lockWithoutInvalidating(reason: String, operationGeneration: Long) {
        finishCommand(operationGeneration)
        if (authorizationOwner.clearCachedAuthorization(operationGeneration)) {
            notifyLocked(reason, operationGeneration)
        }
    }

    private fun notifyAuthorized(
        authorization: CommercialRuntimeAuthorization,
        operationGeneration: Long,
    ) {
        authorizationOwner.dispatchIfCurrent(operationGeneration) {
            listener.onAuthorized(authorization, operationGeneration)
        }
    }

    private fun notifyHostedUrl(url: String, operationGeneration: Long) {
        authorizationOwner.dispatchIfCurrent(operationGeneration) {
            listener.onHostedUrl(url, operationGeneration)
        }
    }

    private fun notifyLocked(
        reason: String,
        operationGeneration: Long = authorizationOwner.snapshotGeneration(),
    ) {
        authorizationOwner.dispatchIfCurrent(operationGeneration) {
            listener.onLocked(reason, operationGeneration)
        }
    }

    companion object {
        const val COMMAND_ENSURE_ACCESS = CommercialRuntimeAbi.COMMAND_ENSURE_ACCESS
        const val COMMAND_MANAGE_ACCOUNT = CommercialRuntimeAbi.COMMAND_MANAGE_ACCOUNT
        const val COMMAND_RESTORE_ACCESS = CommercialRuntimeAbi.COMMAND_RESTORE_ACCESS
        const val COMMAND_SIGN_OUT = CommercialRuntimeAbi.COMMAND_SIGN_OUT
        private const val MAX_ACTION_STEPS = 4
    }
}
