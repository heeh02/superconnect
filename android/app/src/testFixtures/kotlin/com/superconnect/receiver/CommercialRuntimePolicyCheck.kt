package com.superconnect.receiver

import org.json.JSONArray
import org.json.JSONObject

// Test-only SDK output shape for the pure mapper; no token, payment, or runtime unlock is created.
internal fun verifiedSdkResult(
    grant: String,
    capabilities: List<String>,
    unavailable: List<String> = emptyList(),
): CommercialRuntimeVerifiedLicenseV2 {
    val entitled = (capabilities + unavailable).distinct()
    val fields = JSONObject()
        .put("contract", "SC-LICENSE-V2-VERIFIED-C-v1")
        .put("grant", grant)
        .put("entitledCapabilities", JSONArray(entitled))
        .put("capabilities", JSONArray(capabilities))
        .put("unavailableCapabilities", JSONArray(unavailable))
        .put("policyRevision", 2)
        .put("availabilityRevision", 1)
        .put("entitlementVersion", 7)
        .put("issuedAt", 2_000_000_001L)
        .put("validUntil", 2_000_100_000L)
        .put("offlineUntil", 2_000_200_000L)
        .put("validity", "online")
    return CommercialRuntimeVerifiedLicenseV2.parse(fields)
}

fun main() {
    var checks = 0
    fun expect(value: Boolean) {
        check(value)
        checks += 1
    }

    expect(
        CommercialRuntimePolicy.select(
            CommercialRuntimeDistribution.AppGalleryStore,
            CommercialRuntimeConfigAvailability.Valid,
        ) == CommercialRuntimeSelection.Legacy,
    )
    expect(
        CommercialRuntimePolicy.select(
            CommercialRuntimeDistribution.ApprovedDirectApk,
            CommercialRuntimeConfigAvailability.Missing,
        ) == CommercialRuntimeSelection.Locked,
    )
    expect(
        CommercialRuntimePolicy.select(
            CommercialRuntimeDistribution.ApprovedDirectApk,
            CommercialRuntimeConfigAvailability.Invalid,
        ) == CommercialRuntimeSelection.Locked,
    )
    expect(
        CommercialRuntimePolicy.select(
            CommercialRuntimeDistribution.ApprovedDirectApk,
            CommercialRuntimeConfigAvailability.Valid,
        ) == CommercialRuntimeSelection.Runtime,
    )

    val inbound = CommercialRuntimePolicy.MACOS_TO_ANDROID_CAPABILITY
    val outbound = CommercialRuntimePolicy.ANDROID_TO_MACOS_CAPABILITY
    val supporter = verifiedSdkResult("supporter", listOf(inbound))
    val supporterScope = CommercialRuntimePolicy.directionScopeForVerifiedLicense(supporter)
    expect(supporterScope.receiverCapabilityPresent && !supporterScope.sourceCapabilityPresent)
    val allDirections = verifiedSdkResult("all-device", listOf(inbound, outbound))
    val allDirectionScope = CommercialRuntimePolicy.directionScopeForVerifiedLicense(allDirections)
    expect(allDirectionScope.receiverCapabilityPresent && allDirectionScope.sourceCapabilityPresent)
    expect(CommercialRuntimePolicy.authorizationForVerifiedLicense(supporter) == null)
    expect(CommercialRuntimePolicy.authorizationForVerifiedLicense(allDirections) == null)
    expect(CommercialRuntimePolicy.runtimeAdmissionHoldReason(supporter) ==
        "runtime peer platform unbound")
    expect(CommercialRuntimePolicy.cachedLicenseDisposition(
        CommercialRuntimeAbi.STATUS_OK, supporter,
    ) == CommercialRuntimeCachedLicenseDisposition.Hold)
    expect(CommercialRuntimePolicy.cachedLicenseDisposition(
        CommercialRuntimeAbi.STATUS_PROTOCOL_ERROR, null,
    ) == CommercialRuntimeCachedLicenseDisposition.ClearInvalidDirectToken)
    expect(CommercialRuntimePolicy.cachedLicenseDisposition(
        CommercialRuntimeAbi.STATUS_INVALID_ARGUMENT, null,
    ) == CommercialRuntimeCachedLicenseDisposition.KeepLocked)
    expect(CommercialGrantStore.LEGACY_PREFERENCES_NAME == "sc_commercial_grant_v1")
    expect(CommercialGrantStore.LEGACY_KEY_ALIAS == "sc_commercial_grant_cache_key_v1")
    expect(CommercialGrantStore.DIRECT_V2_PREFERENCES_NAME !=
        CommercialGrantStore.LEGACY_PREFERENCES_NAME)
    expect(CommercialGrantStore.DIRECT_V2_KEY_ALIAS != CommercialGrantStore.LEGACY_KEY_ALIAS)
    val genericOnly = CommercialRuntimePolicy.directionScopeForVerifiedLicense(
        verifiedSdkResult("all-device", listOf("screen_cast")),
    )
    expect(!genericOnly.receiverCapabilityPresent && !genericOnly.sourceCapabilityPresent)
    val wrongDirection = CommercialRuntimePolicy.directionScopeForVerifiedLicense(
        verifiedSdkResult("all-device", listOf(outbound)),
    )
    expect(!wrongDirection.receiverCapabilityPresent && wrongDirection.sourceCapabilityPresent)
    val missing = CommercialRuntimePolicy.directionScopeForVerifiedLicense(
        verifiedSdkResult("supporter", emptyList()),
    )
    expect(!missing.receiverCapabilityPresent && !missing.sourceCapabilityPresent)
    val unavailable = CommercialRuntimePolicy.directionScopeForVerifiedLicense(
        verifiedSdkResult("all-device", listOf(outbound), unavailable = listOf(inbound)),
    )
    expect(!unavailable.receiverCapabilityPresent && unavailable.sourceCapabilityPresent)
    expect(!CommercialRuntimePolicy.AUTHENTICATED_PEER_PLATFORM_BINDING_AVAILABLE)
    expect(
        CommercialRuntimePolicy.acceptsDirectSdkIdentity(
            "superconnect", "superconnect.android.direct", "commercial-sdk-c", "1.3.0", "android",
        ),
    )
    expect(
        !CommercialRuntimePolicy.acceptsDirectSdkIdentity(
            "superconnect", "superconnect.android.direct", "commercial-sdk-c", "1.1.0", "android",
        ),
    )

    expect(CommercialRuntimePolicy.shouldOpenHostedUrl(null, null, "session-1", "https://host/login?a=1"))
    expect(!CommercialRuntimePolicy.shouldOpenHostedUrl("session-1", "https://host/login?a=1", "session-1", "https://host/login?a=1"))
    expect(CommercialRuntimePolicy.shouldOpenHostedUrl("session-1", "https://host/login?a=1", "session-1", "https://host/login?a=2"))
    expect(CommercialRuntimePolicy.shouldOpenHostedUrl("session-1", "https://host/login?a=1", "session-2", "https://host/login?a=1"))
    expect(CommercialRuntimePolicy.shouldOpenHostedUrl("session-1", "https://host/login?a=1", "session-1", "https://host/login?a=1", userInitiated = true))
    expect(CommercialRuntimePolicy.foregroundCommand(2, 1) == 2)
    expect(CommercialRuntimePolicy.foregroundCommand(3, 1) == 3)
    expect(CommercialRuntimePolicy.foregroundCommand(null, 1) == 1)

    expect(CommercialRuntimePolicy.preserveCachedOnFailure(true))
    expect(!CommercialRuntimePolicy.preserveCachedOnFailure(false))
    expect(CommercialRuntimePolicy.performDisposition(CommercialRuntimeAbi.STATUS_OK) ==
        CommercialRuntimePerformDisposition.ProcessOutcome)
    expect(CommercialRuntimePolicy.performDisposition(
        CommercialRuntimeAbi.STATUS_TRANSPORT_UNAVAILABLE,
    ) == CommercialRuntimePerformDisposition.PreserveVerifiedCache)
    listOf(
        CommercialRuntimeAbi.STATUS_INVALID_ARGUMENT,
        CommercialRuntimeAbi.STATUS_BUSY,
        CommercialRuntimeAbi.STATUS_TRANSPORT_REJECTED,
        CommercialRuntimeAbi.STATUS_PROTOCOL_ERROR,
        CommercialRuntimeAbi.STATUS_INTERNAL_ERROR,
    ).forEach { status ->
        expect(CommercialRuntimePolicy.performDisposition(status) ==
            CommercialRuntimePerformDisposition.LockCurrentSession)
    }

    expect(CommercialRuntimePolicy.performDisposition(CommercialRuntimeAbi.STATUS_PROTOCOL_ERROR) ==
        CommercialRuntimePerformDisposition.LockCurrentSession)

    expect(CommercialRuntimePolicy.invalidationDisposition(
        CommercialRuntimeAbi.COMMAND_MANAGE_ACCOUNT,
        "revoked", "revoked", "purchase_refunded", actionComplete = true,
    ) == CommercialRuntimeInvalidationDisposition.AccessRevoked)
    expect(CommercialRuntimePolicy.invalidationDisposition(
        CommercialRuntimeAbi.COMMAND_MANAGE_ACCOUNT,
        "revoked", "revoked", "access_revoked", actionComplete = true,
    ) == CommercialRuntimeInvalidationDisposition.AccessRevoked)
    expect(CommercialRuntimePolicy.invalidationDisposition(
        CommercialRuntimeAbi.COMMAND_MANAGE_ACCOUNT,
        "revoked", "revoked", "account_deleted", actionComplete = true,
    ) == CommercialRuntimeInvalidationDisposition.AccountDeleted)
    expect(CommercialRuntimePolicy.invalidationDisposition(
        CommercialRuntimeAbi.COMMAND_SIGN_OUT,
        "revoked", "revoked", "account_deleted", actionComplete = true,
    ) == CommercialRuntimeInvalidationDisposition.AccessRevoked)
    expect(CommercialRuntimePolicy.invalidationDisposition(
        CommercialRuntimeAbi.COMMAND_SIGN_OUT,
        "locked", "locked", "signed_out", actionComplete = true,
    ) == CommercialRuntimeInvalidationDisposition.SignedOut)
    expect(CommercialRuntimePolicy.invalidationDisposition(
        CommercialRuntimeAbi.COMMAND_ENSURE_ACCESS,
        "locked", "pending", "temporarily_unavailable", actionComplete = false,
    ) == CommercialRuntimeInvalidationDisposition.None)

    println("android commercial Runtime 1.3 policy host checks ok ($checks cases)")
}
