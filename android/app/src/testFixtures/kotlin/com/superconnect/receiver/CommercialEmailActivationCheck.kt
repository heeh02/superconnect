package com.superconnect.receiver

/**
 * Host RED/GREEN contract for the Android commercial email activation adapter.
 * This fixture deliberately stays independent of Android UI and provider SDKs.
 */
private class FakeCommercialActivationEffects : CommercialActivationEffects {
    var emailCodeRequest: ((Result<CommercialEmailCodeResponse>) -> Unit)? = null
    var emailSessionRequest: ((Result<CommercialEmailSessionResponse>) -> Unit)? = null
    var paymentRequest: ((Result<CommercialPaymentVerification>) -> Unit)? = null
    var challengeRequest: ((Result<CommercialDeviceChallenge>) -> Unit)? = null
    var enrollmentRequest: ((Result<CommercialDeviceEnrollment>) -> Unit)? = null
    var refreshRequest: ((Result<CommercialSignedGrant>) -> Unit)? = null
    var deleteRequest: ((Result<Unit>) -> Unit)? = null
    var paymentRequests = 0
    var cancelled = mutableListOf<Long>()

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
    ) { paymentRequests += 1; paymentRequest = complete }

    override fun requestDeviceChallenge(
        session: CommercialAccountSession,
        deviceOperation: CommercialDeviceOperation,
        operation: Long,
        complete: (Result<CommercialDeviceChallenge>) -> Unit,
    ) { challengeRequest = complete }

    override fun enrollDevice(
        session: CommercialAccountSession,
        challenge: CommercialDeviceChallenge,
        proof: CommercialDeviceProof,
        operation: Long,
        complete: (Result<CommercialDeviceEnrollment>) -> Unit,
    ) { proof.close(); enrollmentRequest = complete }

    override fun refreshGrant(
        session: CommercialAccountSession,
        challenge: CommercialDeviceChallenge,
        proof: CommercialDeviceProof,
        operation: Long,
        complete: (Result<CommercialSignedGrant>) -> Unit,
    ) { proof.close(); refreshRequest = complete }

    override fun deleteAccount(
        session: CommercialAccountSession,
        operation: Long,
        complete: (Result<Unit>) -> Unit,
    ) { deleteRequest = complete }

    override fun cancel(operation: Long) { cancelled += operation }
}

private fun emailCodeResponse() = CommercialEmailCodeResponse(
    contract = CommercialEmailActivationContract.ID,
    requestId = "em_request-1",
    expiresAtUnixSeconds = 2_000_000_600,
    resendAfterUnixSeconds = 2_000_000_060,
)

private fun accountSession() = CommercialAccountSession(
    token = "signed-account-session",
    expiresAtUnixSeconds = 2_000_001_500,
)

private fun deviceChallenge() = CommercialDeviceChallenge(
    operation = CommercialDeviceOperation.ENROLL,
    audience = "com.superconnect.receiver",
    challengeId = "challenge-1",
    nonce = ByteArray(32) { it.toByte() },
    expiresAtUnixSeconds = 2_000_000_300,
    serverTimeUnixSeconds = 2_000_000_010,
)

private fun providerReference() = CommercialProviderReference.AppGallery(
    purchaseOrderId = "order-1",
    purchaseToken = "token-1",
    productId = "configured-product-id",
)

fun main() {
    check(CommercialEmailCodeRequest.fromJson("{\"email\":\"person@domain.example\"}") != null)
    check(CommercialEmailCodeRequest.fromJson("{\"email\":\"person@domain.example\",\"extra\":1}") == null)
    check(CommercialEmailCodeRequest.fromJson("{\"email\":\"person@domain.example\",\"email\":\"other@domain.example\"}") == null)
    check(CommercialEmailSessionRequest.fromJson("{\"requestId\":\"em_request-1\",\"code\":\"123456\"}") != null)
    check(CommercialEmailSessionRequest.fromJson("{\"requestId\":\"em_request-1\",\"code\":\"１２３４５６\"}") == null)
    check(CommercialEmailSessionRequest.fromJson("{\"requestId\":\"em_request-1\",\"code\":\"12345\"}") == null)

    val effects = FakeCommercialActivationEffects()
    val states = mutableListOf<CommercialActivationState>()
    var verified = 0
    val owner = CommercialActivationStateOwner(
        effects = effects,
        createDeviceProof = { CommercialDeviceProof(ByteArray(65) { if (it == 0) 4 else 1 }, ByteArray(8) { 2 }) },
        deviceThumbprint = { ByteArray(32) { 1 } },
        verifyGrant = { grant ->
            verified += 1
            grant.token.takeIf { it.contentEquals(byteArrayOf(7, 8, 9)) }
                ?.let { CommercialRuntimeGrant.ALL_DEVICE }
        },
    )
    owner.onStateChanged = { states += it }
    check(owner.state is CommercialActivationState.Locked)

    owner.requestEmailCode("person@domain.example")
    check(owner.state is CommercialActivationState.RequestingEmailCode)
    checkNotNull(effects.emailCodeRequest).invoke(Result.success(emailCodeResponse()))
    check(owner.state is CommercialActivationState.AwaitingEmailCode)

    owner.verifyEmailCode("123456")
    checkNotNull(effects.emailSessionRequest).invoke(Result.success(
        CommercialEmailSessionResponse(
            CommercialEmailActivationContract.ID,
            "signed-account-session",
            2_000_001_500,
        ),
    ))
    check(owner.state is CommercialActivationState.AccountAuthenticated)
    check(!owner.castingAuthorized)
    check(verified == 0)

    // Account control alone cannot unlock casting; payment/restore is a separate operation.
    owner.submitProviderReference(providerReference())
    check(owner.state is CommercialActivationState.VerifyingPaymentOrRestore)
    checkNotNull(effects.paymentRequest).invoke(Result.success(
        CommercialPaymentVerification(verified = false, changed = false, serverTimeUnixSeconds = 2_000_000_020),
    ))
    check(owner.state is CommercialActivationState.AccountAuthenticated)
    check(!owner.castingAuthorized)
    check(verified == 0)

    owner.submitProviderReference(providerReference())
    checkNotNull(effects.paymentRequest).invoke(Result.success(
        CommercialPaymentVerification(verified = true, changed = true, serverTimeUnixSeconds = 2_000_000_030),
    ))
    check(owner.state is CommercialActivationState.EnrollingDevice)
    checkNotNull(effects.challengeRequest).invoke(Result.success(deviceChallenge()))
    check(owner.state is CommercialActivationState.EnrollingDevice)
    checkNotNull(effects.enrollmentRequest).invoke(Result.success(
        CommercialDeviceEnrollment(
            thumbprint = ByteArray(32) { 1 },
            changed = true,
            serverTimeUnixSeconds = 2_000_000_040,
        ),
    ))
    check(owner.state is CommercialActivationState.EnrollingDevice)
    checkNotNull(effects.challengeRequest).invoke(Result.success(deviceChallenge().copy(
        operation = CommercialDeviceOperation.REFRESH,
    )))
    check(owner.state is CommercialActivationState.RefreshingGrant)
    checkNotNull(effects.refreshRequest).invoke(Result.success(
        CommercialSignedGrant(
            token = byteArrayOf(7, 8, 9),
            serverTimeUnixSeconds = 2_000_000_050,
        ),
    ))
    check(owner.state is CommercialActivationState.Authorized)
    check((owner.state as CommercialActivationState.Authorized).runtimeGrant ==
        CommercialRuntimeGrant.ALL_DEVICE)
    check(owner.castingAuthorized)
    check(owner.sourceAuthorized)
    check(verified == 1)

    // A live authenticated session remains available for account deletion; local grant data is
    // wiped only after the service confirms the deletion.
    val grantBeforeDeletion = (owner.state as CommercialActivationState.Authorized).grant
    owner.deleteAccount()
    check(owner.state is CommercialActivationState.DeletingAccount)
    checkNotNull(effects.deleteRequest).invoke(Result.success(Unit))
    check(owner.state == CommercialActivationState.Locked(CommercialActivationLockReason.AccountDeleted))
    check(grantBeforeDeletion.token.all { it == 0.toByte() })

    owner.cancel()
    check(owner.state is CommercialActivationState.Locked)
    check(!owner.castingAuthorized)

    // A delayed callback from a cancelled operation must never revive authorization.
    owner.requestEmailCode("person@domain.example")
    val lateCode = checkNotNull(effects.emailCodeRequest)
    owner.cancel()
    lateCode(Result.success(emailCodeResponse()))
    check(owner.state is CommercialActivationState.Locked)
    check(!owner.castingAuthorized)

    // Existing paid users restore from the authenticated account ledger; no checkout or payment
    // reference is requested again. The device proof and signed grant still remain mandatory.
    owner.requestEmailCode("person@domain.example")
    checkNotNull(effects.emailCodeRequest).invoke(Result.success(emailCodeResponse()))
    owner.verifyEmailCode("123456")
    checkNotNull(effects.emailSessionRequest).invoke(Result.success(
        CommercialEmailSessionResponse(
            CommercialEmailActivationContract.ID,
            "signed-account-session-restore",
            2_000_001_500,
        ),
    ))
    check(owner.state is CommercialActivationState.AccountAuthenticated)
    val paymentRequestsBeforeRestore = effects.paymentRequests
    owner.restoreAccountGrant()
    check(owner.state is CommercialActivationState.EnrollingDevice)
    checkNotNull(effects.challengeRequest).invoke(Result.success(deviceChallenge().copy(
        operation = CommercialDeviceOperation.ENROLL,
        challengeId = "challenge-restore",
    )))
    check(owner.state is CommercialActivationState.EnrollingDevice)
    checkNotNull(effects.enrollmentRequest).invoke(Result.success(
        CommercialDeviceEnrollment(
            thumbprint = ByteArray(32) { 1 },
            changed = false,
            serverTimeUnixSeconds = 2_000_000_040,
        ),
    ))
    check(owner.state is CommercialActivationState.EnrollingDevice)
    checkNotNull(effects.challengeRequest).invoke(Result.success(deviceChallenge().copy(
        operation = CommercialDeviceOperation.REFRESH,
        challengeId = "challenge-restore-refresh",
    )))
    check(owner.state is CommercialActivationState.RefreshingGrant)
    checkNotNull(effects.refreshRequest).invoke(Result.success(
        CommercialSignedGrant(
            token = byteArrayOf(7, 8, 9),
            serverTimeUnixSeconds = 2_000_000_050,
        ),
    ))
    check(owner.state is CommercialActivationState.Authorized)
    check(effects.paymentRequests == paymentRequestsBeforeRestore) {
        "account-ledger restore unexpectedly opened a payment verification"
    }
    check(states.isNotEmpty())
    println("android commercial email activation RED/GREEN contract ok")
}
