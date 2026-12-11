package com.superconnect.receiver

fun main() {
    val fence = CommercialRuntimeOperationFence()
    var cachedV2TokenPersisted = false
    var accessRevokedFence = false
    var authorizationCallbacks = 0

    // Model a pending v2 cache write and callback; no token or payment is constructed here.
    val pendingPerformGeneration = fence.snapshot()
    val activeResultSave = {
        fence.commitIfCurrent(pendingPerformGeneration) {
            cachedV2TokenPersisted = true
            accessRevokedFence = false
        }
    }
    val activeResultCallback = {
        fence.commitIfCurrent(pendingPerformGeneration) { authorizationCallbacks += 1 }
    }

    val signOutGeneration = fence.advance()
    accessRevokedFence = true
    check(fence.isCurrent(signOutGeneration))
    check(!activeResultSave())
    check(!activeResultCallback())
    check(accessRevokedFence)
    check(!cachedV2TokenPersisted)
    check(authorizationCallbacks == 0)

    // Background resume can verify a license but cannot clear the sign-out fence.
    val resumeGeneration = fence.snapshot()
    check(fence.commitIfCurrent(resumeGeneration) {
        if (CommercialRuntimePolicy.canPersistVerifiedLicense(
                localAuthorizationInvalidated = accessRevokedFence,
                explicitReauthentication = false,
            )) {
            cachedV2TokenPersisted = true
            accessRevokedFence = false
        }
    })
    check(accessRevokedFence && !cachedV2TokenPersisted)

    // An explicit later user reauthentication uses the new generation normally.
    val reauthenticationGeneration = fence.advance()
    check(fence.commitIfCurrent(reauthenticationGeneration) {
        if (CommercialRuntimePolicy.canPersistVerifiedLicense(
                localAuthorizationInvalidated = accessRevokedFence,
                explicitReauthentication = true,
            )) {
            cachedV2TokenPersisted = true
            accessRevokedFence = false
            authorizationCallbacks += 1
        }
    })
    check(cachedV2TokenPersisted)
    check(!accessRevokedFence)
    check(authorizationCallbacks == 1)

    // A callback queued before a later sign-out is suppressed when UI dispatch runs.
    val queuedCallbackGeneration = fence.snapshot()
    fence.advance()
    var delayedCallbackDelivered = false
    check(!fence.commitIfCurrent(queuedCallbackGeneration) {
        delayedCallbackDelivered = true
    })
    check(!delayedCallbackDelivered)

    println("android Runtime authorization generation fence ok")
}
