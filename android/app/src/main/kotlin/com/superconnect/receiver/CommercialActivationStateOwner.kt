package com.superconnect.receiver

import java.util.concurrent.atomic.AtomicLong

/**
 * Serialized commercial state owner. It intentionally has no Android or casting dependencies, which
 * keeps email-code success from being able to publish casting authorization by construction.
 */
internal class CommercialActivationStateOwner(
    private val effects: CommercialActivationEffects,
    private val createDeviceProof: (CommercialDeviceChallenge) -> CommercialDeviceProof,
    private val deviceThumbprint: () -> ByteArray,
    /** Returns the runtime grant class only after the canonical verifier accepts the token. */
    private val verifyGrant: (CommercialSignedGrant) -> CommercialRuntimeGrant?,
    initiallyLocked: CommercialActivationLockReason = CommercialActivationLockReason.ConfigurationUnavailable,
) : AutoCloseable {
    @Volatile var onStateChanged: ((CommercialActivationState) -> Unit)? = null
    @Volatile var state: CommercialActivationState = CommercialActivationState.Locked(initiallyLocked)
        private set

    val castingAuthorized: Boolean get() = runtimeGrant != null

    /** Source role is a stronger commercial fact than general casting authorization. */
    val sourceAuthorized: Boolean
        get() = when (val current = state) {
            is CommercialActivationState.Authorized ->
                current.runtimeGrant == CommercialRuntimeGrant.ALL_DEVICE
            is CommercialActivationState.DeletingAccount ->
                current.runtimeGrant == CommercialRuntimeGrant.ALL_DEVICE
            else -> false
        }

    val runtimeGrant: CommercialRuntimeGrant?
        get() = when (val current = state) {
            is CommercialActivationState.Authorized -> current.runtimeGrant
            is CommercialActivationState.DeletingAccount -> current.runtimeGrant
            else -> null
        }

    private val lock = Any()
    private var generation = 1L
    private val operationSequence = AtomicLong(0)
    private var accountSession: CommercialAccountSession? = null
    private var challenge: CommercialDeviceChallenge? = null
    private var enrollment: CommercialDeviceEnrollment? = null
    private var activeProof: CommercialDeviceProof? = null
    private var activeOperation = 0L
    private var closed = false

    fun requestEmailCode(value: String) {
        val request = runCatching { CommercialEmailCodeRequest(value) }.getOrNull()
        if (request == null) {
            lock(CommercialActivationLockReason.InvalidInput)
            return
        }
        val token: Pair<Long, Long>
        val next: CommercialActivationState
        synchronized(lock) {
            if (closed || state !is CommercialActivationState.Locked) return
            accountSession = null
            challenge = null
            enrollment = null
            generation = nextPositive(generation)
            token = generation to operationSequence.incrementAndGet().coerceAtLeast(1)
            activeOperation = token.second
            next = CommercialActivationState.RequestingEmailCode(token.first, token.second)
            state = next
        }
        publish(next)
        runCatching {
            effects.requestEmailCode(request, token.second) { result -> emailCodeCompleted(token, result) }
        }.onFailure { emailCodeCompleted(token, Result.failure(it)) }
    }

    fun verifyEmailCode(value: String) {
        val token: Pair<Long, Long>
        val request: CommercialEmailSessionRequest
        val next: CommercialActivationState
        synchronized(lock) {
            if (closed) return
            val awaiting = state as? CommercialActivationState.AwaitingEmailCode ?: return
            request = runCatching {
                CommercialEmailSessionRequest(awaiting.response.requestId, value)
            }.getOrNull() ?: run {
                // The caller retains no code after this method returns; invalid input never reaches
                // the service effect.
                return
            }
            if (!matchesLocked(awaiting.generation, awaiting.operation)) return
            token = generation to operationSequence.incrementAndGet().coerceAtLeast(1)
            activeOperation = token.second
            next = awaiting.copy(operation = token.second)
            state = next
        }
        publish(next)
        runCatching {
            effects.verifyEmailCode(request, token.second) { result -> sessionCompleted(token, result) }
        }.onFailure { sessionCompleted(token, Result.failure(it)) }
    }

    fun submitProviderReference(reference: CommercialProviderReference) {
        val session: CommercialAccountSession
        val token: Pair<Long, Long>
        val next: CommercialActivationState
        synchronized(lock) {
            if (closed) return
            session = (state as? CommercialActivationState.AccountAuthenticated)?.session ?: return
            token = generation to operationSequence.incrementAndGet().coerceAtLeast(1)
            activeOperation = token.second
            next = CommercialActivationState.VerifyingPaymentOrRestore(
                token.first, token.second, session, reference,
            )
            state = next
        }
        publish(next)
        runCatching {
            effects.verifyPaymentOrRestore(session, reference, token.second) {
                paymentCompleted(token, session, it)
            }
        }.onFailure { paymentCompleted(token, session, Result.failure(it)) }
    }

    /** Restore an existing paid account from the server ledger without opening another checkout. */
    fun restoreAccountGrant() {
        val session: CommercialAccountSession
        val token: Pair<Long, Long>
        val next: CommercialActivationState
        synchronized(lock) {
            if (closed) return
            session = (state as? CommercialActivationState.AccountAuthenticated)?.session ?: return
            token = generation to operationSequence.incrementAndGet().coerceAtLeast(1)
            activeOperation = token.second
            next = CommercialActivationState.EnrollingDevice(token.first, token.second, session)
            state = next
        }
        publish(next)
        requestChallenge(token, session, CommercialDeviceOperation.ENROLL)
    }

    /** Delete the authenticated account; local authorization is cleared only after service success. */
    fun deleteAccount() {
        val session: CommercialAccountSession
        val token: Pair<Long, Long>
        val next: CommercialActivationState.DeletingAccount
        synchronized(lock) {
            if (closed) return
            session = when (val current = state) {
                is CommercialActivationState.AccountAuthenticated -> current.session
                is CommercialActivationState.Authorized -> accountSession ?: return
                else -> return
            }
            token = generation to operationSequence.incrementAndGet().coerceAtLeast(1)
            activeOperation = token.second
            next = CommercialActivationState.DeletingAccount(
                token.first,
                token.second,
                session,
                (state as? CommercialActivationState.Authorized)?.grant,
                (state as? CommercialActivationState.Authorized)?.runtimeGrant,
            )
            state = next
        }
        publish(next)
        runCatching {
            effects.deleteAccount(session, token.second) { result ->
                accountDeletionCompleted(token, result)
            }
        }.onFailure { accountDeletionCompleted(token, Result.failure(it)) }
    }

    /** Restore is accepted only after the same Rust verifier used for a freshly issued grant. */
    fun restoreAuthorized(grant: CommercialSignedGrant): Boolean {
        val runtimeGrant = runCatching { verifyGrant(grant) }.getOrNull() ?: return false
        val next = synchronized(lock) {
            if (closed) return false
            clearTransientLocked()
            activeOperation = 0
            CommercialActivationState.Authorized(grant, runtimeGrant).also { state = it }
        }
        publish(next)
        return true
    }

    fun cancel() {
        val operation: Long
        val next: CommercialActivationState
        synchronized(lock) {
            if (closed) return
            operation = activeOperation
            generation = nextPositive(generation)
            activeOperation = 0
            clearTransientLocked()
            next = CommercialActivationState.Locked(CommercialActivationLockReason.Cancelled)
            state = next
        }
        if (operation > 0) runCatching { effects.cancel(operation) }
        publish(next)
    }

    override fun close() {
        val operation: Long
        synchronized(lock) {
            if (closed) return
            closed = true
            operation = activeOperation
            activeOperation = 0
            generation = nextPositive(generation)
            clearTransientLocked()
            state = CommercialActivationState.Locked(CommercialActivationLockReason.Cancelled)
        }
        if (operation > 0) runCatching { effects.cancel(operation) }
    }

    private fun emailCodeCompleted(token: Pair<Long, Long>, result: Result<CommercialEmailCodeResponse>) {
        val next = synchronized(lock) {
            if (!matchesLocked(token.first, token.second)) return
            val response = result.getOrNull()
            if (response == null || !validEmailCodeResponse(response)) {
                clearTransientLocked()
                CommercialActivationState.Locked(CommercialActivationLockReason.RequestFailed)
            } else {
                CommercialActivationState.AwaitingEmailCode(token.first, token.second, response)
            }.also { state = it }
        }
        publish(next)
    }

    private fun sessionCompleted(token: Pair<Long, Long>, result: Result<CommercialEmailSessionResponse>) {
        val next = synchronized(lock) {
            if (!matchesLocked(token.first, token.second)) return
            val response = result.getOrNull()
            if (response == null || !validSessionResponse(response)) {
                clearTransientLocked()
                CommercialActivationState.Locked(CommercialActivationLockReason.EmailSessionRejected)
            } else {
                val session = CommercialAccountSession(response.sessionToken, response.expiresAtUnixSeconds)
                accountSession = session
                activeOperation = 0
                CommercialActivationState.AccountAuthenticated(token.first, token.second, session)
            }.also { state = it }
        }
        publish(next)
    }

    private fun paymentCompleted(
        token: Pair<Long, Long>,
        session: CommercialAccountSession,
        result: Result<CommercialPaymentVerification>,
    ) {
        val shouldChallenge = synchronized(lock) {
            if (!matchesLocked(token.first, token.second)) return
            val payment = result.getOrNull()
            if (payment?.verified != true) {
                activeOperation = 0
                CommercialActivationState.AccountAuthenticated(token.first, token.second, session)
                    .also { state = it }
                false
            } else {
                CommercialActivationState.EnrollingDevice(token.first, token.second, session)
                    .also { state = it }
                true
            }
        }
        val next = synchronized(lock) { state }
        publish(next)
        if (!shouldChallenge) return
        requestChallenge(token, session, CommercialDeviceOperation.ENROLL)
    }

    private fun requestChallenge(
        token: Pair<Long, Long>,
        session: CommercialAccountSession,
        operation: CommercialDeviceOperation,
    ) {
        runCatching {
            effects.requestDeviceChallenge(session, operation, token.second) {
                challengeCompleted(token, session, operation, it)
            }
        }.onFailure { challengeCompleted(token, session, operation, Result.failure(it)) }
    }

    private fun challengeCompleted(
        token: Pair<Long, Long>,
        session: CommercialAccountSession,
        operation: CommercialDeviceOperation,
        result: Result<CommercialDeviceChallenge>,
    ) {
        val next = synchronized(lock) {
            if (!matchesLocked(token.first, token.second)) return
            val value = result.getOrNull()
            if (value == null || value.operation != operation) {
                clearTransientLocked()
                CommercialActivationState.Locked(CommercialActivationLockReason.DeviceRejected)
                    .also { state = it }
            } else {
                challenge = value
                CommercialActivationState.EnrollingDevice(token.first, token.second, session, value)
                    .also { state = it }
            }
        }
        publish(next)
        val deviceChallenge = when (next) {
            is CommercialActivationState.EnrollingDevice -> next.challenge
            else -> null
        } ?: return
        val proof = runCatching { createDeviceProof(deviceChallenge) }.getOrElse {
            lock(CommercialActivationLockReason.DeviceRejected)
            return
        }
        synchronized(lock) {
            if (!matchesLocked(token.first, token.second)) {
                proof.close()
                return
            }
            activeProof?.close()
            activeProof = proof
        }
        if (operation == CommercialDeviceOperation.ENROLL) {
            runCatching {
                effects.enrollDevice(session, deviceChallenge, proof, token.second) {
                    enrollmentCompleted(token, session, it)
                }
            }.onFailure {
                proof.close()
                enrollmentCompleted(token, session, Result.failure(it))
            }
        } else {
            val enrolled = synchronized(lock) { enrollment }
            if (enrolled == null) {
                proof.close()
                lock(CommercialActivationLockReason.DeviceRejected)
                return
            }
            val refreshing = CommercialActivationState.RefreshingGrant(
                token.first, token.second, session, deviceChallenge,
            )
            synchronized(lock) { if (matchesLocked(token.first, token.second)) state = refreshing else return }
            publish(refreshing)
            runCatching {
                effects.refreshGrant(session, deviceChallenge, proof, token.second) {
                    grantCompleted(token, it)
                }
            }.onFailure {
                proof.close()
                grantCompleted(token, Result.failure(it))
            }
        }
    }

    private fun enrollmentCompleted(
        token: Pair<Long, Long>,
        session: CommercialAccountSession,
        result: Result<CommercialDeviceEnrollment>,
    ) {
        val next = synchronized(lock) {
            if (!matchesLocked(token.first, token.second)) return
            val value = result.getOrNull()
            val localThumbprint = value?.let { runCatching { deviceThumbprint() }.getOrNull() }
            val bindingMatches = value != null && value.thumbprint.size == 32 &&
                localThumbprint?.let { constantTimeEquals(value.thumbprint, it) } == true
            localThumbprint?.fill(0)
            if (!bindingMatches) {
                value?.thumbprint?.fill(0)
                clearTransientLocked()
                CommercialActivationState.Locked(CommercialActivationLockReason.DeviceRejected)
                    .also { state = it }
            } else {
                enrollment = value
                // Keep the user-facing phase at enrolling until the refresh challenge is obtained.
                CommercialActivationState.EnrollingDevice(token.first, token.second, session, challenge)
                    .also { state = it }
            }
        }
        publish(next)
        if (next !is CommercialActivationState.EnrollingDevice) return
        requestChallenge(token, session, CommercialDeviceOperation.REFRESH)
    }

    private fun grantCompleted(token: Pair<Long, Long>, result: Result<CommercialSignedGrant>) {
        if (synchronized(lock) { !matchesLocked(token.first, token.second) }) {
            result.getOrNull()?.token?.fill(0)
            return
        }
        val next = synchronized(lock) {
            val grant = result.getOrNull()
            val runtimeGrant = grant?.let { runCatching { verifyGrant(it) }.getOrNull() }
            if (runtimeGrant == null) {
                grant?.token?.fill(0)
                clearTransientLocked()
                CommercialActivationState.Locked(CommercialActivationLockReason.GrantRejected)
                    .also { state = it }
            } else {
                clearTransientLocked(keepAccountSession = true)
                activeOperation = 0
                CommercialActivationState.Authorized(checkNotNull(grant), runtimeGrant).also { state = it }
            }
        }
        synchronized(lock) {
            activeProof?.close()
            activeProof = null
        }
        publish(next)
    }

    private fun accountDeletionCompleted(token: Pair<Long, Long>, result: Result<Unit>) {
        val next = synchronized(lock) {
            val deleting = state as? CommercialActivationState.DeletingAccount ?: return
            if (!matchesLocked(token.first, token.second)) return
            activeOperation = 0
            if (result.isSuccess) {
                generation = nextPositive(generation)
                deleting.grant?.token?.fill(0)
                clearTransientLocked()
                CommercialActivationState.Locked(CommercialActivationLockReason.AccountDeleted)
                    .also { state = it }
            } else {
                deleting.grant?.let { grant ->
                    deleting.runtimeGrant?.let { CommercialActivationState.Authorized(grant, it) }
                }
                    ?: CommercialActivationState.AccountAuthenticated(
                        deleting.generation,
                        deleting.operation,
                        deleting.session,
                    )
            }.also { state = it }
        }
        publish(next)
    }

    private fun lock(reason: CommercialActivationLockReason) {
        val operation: Long
        val next: CommercialActivationState
        synchronized(lock) {
            if (closed) return
            operation = activeOperation
            generation = nextPositive(generation)
            activeOperation = 0
            clearTransientLocked()
            next = CommercialActivationState.Locked(reason).also { state = it }
        }
        if (operation > 0) runCatching { effects.cancel(operation) }
        publish(next)
    }

    private fun matchesLocked(expectedGeneration: Long, expectedOperation: Long): Boolean =
        !closed && generation == expectedGeneration && activeOperation == expectedOperation

    private fun clearTransientLocked(keepAccountSession: Boolean = false) {
        if (!keepAccountSession) accountSession = null
        challenge?.nonce?.fill(0)
        challenge = null
        enrollment?.thumbprint?.fill(0)
        enrollment = null
        activeProof?.close()
        activeProof = null
    }

    private fun publish(next: CommercialActivationState) {
        runCatching { onStateChanged?.invoke(next) }
    }

    private companion object {
        fun nextPositive(value: Long): Long = if (value == Long.MAX_VALUE) 1 else value + 1

        fun validEmailCodeResponse(value: CommercialEmailCodeResponse): Boolean =
            value.contract == CommercialEmailActivationContract.ID &&
                value.requestId.startsWith("em_") && value.expiresAtUnixSeconds > 0 &&
                value.resendAfterUnixSeconds in 1..value.expiresAtUnixSeconds

        fun validSessionResponse(value: CommercialEmailSessionResponse): Boolean =
            value.contract == CommercialEmailActivationContract.ID &&
                value.sessionToken.isNotBlank() && value.expiresAtUnixSeconds > 0

        fun constantTimeEquals(left: ByteArray, right: ByteArray): Boolean {
            if (left.size != right.size) return false
            var difference = 0
            left.indices.forEach { index -> difference = difference or (left[index].toInt() xor right[index].toInt()) }
            return difference == 0
        }
    }
}
