package com.superconnect.receiver

private class AccountDeletionEffects : CommercialActivationEffects {
    var emailCodeRequest: ((Result<CommercialEmailCodeResponse>) -> Unit)? = null
    var emailSessionRequest: ((Result<CommercialEmailSessionResponse>) -> Unit)? = null
    var deleteRequest: ((Result<Unit>) -> Unit)? = null

    override fun requestEmailCode(
        request: CommercialEmailCodeRequest,
        operation: Long,
        complete: (Result<CommercialEmailCodeResponse>) -> Unit,
    ) { emailCodeRequest = complete }

    override fun verifyEmailCode(
        request: CommercialEmailSessionRequest,
        operation: Long,
        complete: (Result<CommercialEmailSessionResponse>) -> Unit,
    ) { emailSessionRequest = complete }

    override fun verifyPaymentOrRestore(
        session: CommercialAccountSession,
        reference: CommercialProviderReference,
        operation: Long,
        complete: (Result<CommercialPaymentVerification>) -> Unit,
    ) = Unit

    override fun requestDeviceChallenge(
        session: CommercialAccountSession,
        deviceOperation: CommercialDeviceOperation,
        operation: Long,
        complete: (Result<CommercialDeviceChallenge>) -> Unit,
    ) = Unit

    override fun enrollDevice(
        session: CommercialAccountSession,
        challenge: CommercialDeviceChallenge,
        proof: CommercialDeviceProof,
        operation: Long,
        complete: (Result<CommercialDeviceEnrollment>) -> Unit,
    ) { proof.close() }

    override fun refreshGrant(
        session: CommercialAccountSession,
        challenge: CommercialDeviceChallenge,
        proof: CommercialDeviceProof,
        operation: Long,
        complete: (Result<CommercialSignedGrant>) -> Unit,
    ) { proof.close() }

    override fun deleteAccount(
        session: CommercialAccountSession,
        operation: Long,
        complete: (Result<Unit>) -> Unit,
    ) { deleteRequest = complete }

    override fun cancel(operation: Long) = Unit
}

fun main() {
    val effects = AccountDeletionEffects()
    val owner = CommercialActivationStateOwner(
        effects = effects,
        createDeviceProof = { error("not needed") },
        deviceThumbprint = { ByteArray(32) },
        verifyGrant = { null },
    )
    owner.requestEmailCode("person@domain.example")
    checkNotNull(effects.emailCodeRequest).invoke(Result.success(
        CommercialEmailCodeResponse(
            CommercialEmailActivationContract.ID,
            "em_delete",
            2_000_000_600,
            2_000_000_060,
        ),
    ))
    owner.verifyEmailCode("123456")
    checkNotNull(effects.emailSessionRequest).invoke(Result.success(
        CommercialEmailSessionResponse(
            CommercialEmailActivationContract.ID,
            "account-session-delete",
            2_000_001_500,
        ),
    ))
    check(owner.state is CommercialActivationState.AccountAuthenticated)

    owner.deleteAccount()
    check(owner.state is CommercialActivationState.DeletingAccount)
    check(effects.deleteRequest != null)
    check(owner.state !is CommercialActivationState.Locked)

    checkNotNull(effects.deleteRequest).invoke(Result.failure(IllegalStateException("offline")))
    check(owner.state is CommercialActivationState.AccountAuthenticated)

    owner.deleteAccount()
    checkNotNull(effects.deleteRequest).invoke(Result.success(Unit))
    check(owner.state == CommercialActivationState.Locked(CommercialActivationLockReason.AccountDeleted))
    check(!owner.castingAuthorized)
    println("android account deletion contract ok")
}
