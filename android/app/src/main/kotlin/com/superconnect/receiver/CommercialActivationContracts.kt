package com.superconnect.receiver

/**
 * Runtime grant classification returned by the verified SC-LICENSE-v1 token.
 *
 * This is deliberately a local runtime fact: prices, SKU/order data and store state
 * remain on the commercial service side and never cross into the casting protocol or Rust core.
 */
internal enum class CommercialRuntimeGrant { SUPPORTER, ALL_DEVICE }

/** Commercial service effects are separate from the casting runtime and never mint locally. */
internal interface CommercialActivationEffects {
    fun requestEmailCode(
        request: CommercialEmailCodeRequest,
        operation: Long,
        complete: (Result<CommercialEmailCodeResponse>) -> Unit,
    )

    fun verifyEmailCode(
        request: CommercialEmailSessionRequest,
        operation: Long,
        complete: (Result<CommercialEmailSessionResponse>) -> Unit,
    )

    fun verifyPaymentOrRestore(
        session: CommercialAccountSession,
        reference: CommercialProviderReference,
        operation: Long,
        complete: (Result<CommercialPaymentVerification>) -> Unit,
    )

    fun requestDeviceChallenge(
        session: CommercialAccountSession,
        deviceOperation: CommercialDeviceOperation,
        operation: Long,
        complete: (Result<CommercialDeviceChallenge>) -> Unit,
    )

    fun enrollDevice(
        session: CommercialAccountSession,
        challenge: CommercialDeviceChallenge,
        proof: CommercialDeviceProof,
        operation: Long,
        complete: (Result<CommercialDeviceEnrollment>) -> Unit,
    )

    fun refreshGrant(
        session: CommercialAccountSession,
        challenge: CommercialDeviceChallenge,
        proof: CommercialDeviceProof,
        operation: Long,
        complete: (Result<CommercialSignedGrant>) -> Unit,
    )

    fun deleteAccount(
        session: CommercialAccountSession,
        operation: Long,
        complete: (Result<Unit>) -> Unit,
    )

    fun cancel(operation: Long)
}

internal enum class CommercialActivationLockReason {
    ConfigurationUnavailable,
    AwaitingAccount,
    InvalidInput,
    RequestFailed,
    EmailSessionRejected,
    PaymentUnverified,
    DeviceRejected,
    GrantRejected,
    AccountDeleted,
    Cancelled,
}

internal sealed interface CommercialActivationState {
    data class Locked(val reason: CommercialActivationLockReason) : CommercialActivationState
    data class RequestingEmailCode(val generation: Long, val operation: Long) : CommercialActivationState
    data class AwaitingEmailCode(
        val generation: Long,
        val operation: Long,
        val response: CommercialEmailCodeResponse,
    ) : CommercialActivationState
    data class AccountAuthenticated(
        val generation: Long,
        val operation: Long,
        val session: CommercialAccountSession,
    ) : CommercialActivationState
    data class VerifyingPaymentOrRestore(
        val generation: Long,
        val operation: Long,
        val session: CommercialAccountSession,
        val reference: CommercialProviderReference,
    ) : CommercialActivationState
    data class EnrollingDevice(
        val generation: Long,
        val operation: Long,
        val session: CommercialAccountSession,
        val challenge: CommercialDeviceChallenge? = null,
    ) : CommercialActivationState
    data class RefreshingGrant(
        val generation: Long,
        val operation: Long,
        val session: CommercialAccountSession,
        val challenge: CommercialDeviceChallenge,
    ) : CommercialActivationState
    data class DeletingAccount(
        val generation: Long,
        val operation: Long,
        val session: CommercialAccountSession,
        val grant: CommercialSignedGrant?,
        val runtimeGrant: CommercialRuntimeGrant?,
    ) : CommercialActivationState
    data class Authorized(
        val grant: CommercialSignedGrant,
        val runtimeGrant: CommercialRuntimeGrant,
    ) : CommercialActivationState
}
