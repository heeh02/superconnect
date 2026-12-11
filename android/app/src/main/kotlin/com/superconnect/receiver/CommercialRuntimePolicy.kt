package com.superconnect.receiver

internal enum class CommercialRuntimeDistribution { AppGalleryStore, ApprovedDirectApk }

internal enum class CommercialRuntimeConfigAvailability { Missing, Invalid, Valid }

internal enum class CommercialRuntimeSelection { Legacy, Runtime, Locked }

internal enum class CommercialRuntimePerformDisposition {
    ProcessOutcome,
    PreserveVerifiedCache,
    LockCurrentSession,
}

internal enum class CommercialRuntimeCachedLicenseDisposition {
    Admit,
    Hold,
    ClearInvalidDirectToken,
    KeepLocked,
}

internal enum class CommercialRuntimeInvalidationDisposition {
    None,
    AccessRevoked,
    SignedOut,
    AccountDeleted,
}

internal data class CommercialRuntimeAuthorization(
    val grant: CommercialRuntimeGrant,
    val sourceAuthorized: Boolean,
)

internal data class CommercialRuntimeDirectionScope(
    val receiverCapabilityPresent: Boolean,
    val sourceCapabilityPresent: Boolean,
)

/** Pure composition and outcome policy shared by the Android consumer and host fixtures. */
internal object CommercialRuntimePolicy {
    const val MACOS_TO_ANDROID_CAPABILITY = "screen_cast.direction.macos.android"
    const val ANDROID_TO_MACOS_CAPABILITY = "screen_cast.direction.android.macos"
    const val DIRECT_APPLICATION_ID = CommercialRuntimeV2Authority.APPLICATION_ID
    const val DIRECT_CLIENT_TARGET_ID = CommercialRuntimeV2Authority.CLIENT_TARGET_ID
    const val DIRECT_SDK_NAME = CommercialRuntimeV2Authority.SDK_NAME
    const val DIRECT_SDK_VERSION = CommercialRuntimeV2Authority.SDK_VERSION
    const val DIRECT_SDK_PLATFORM = CommercialRuntimeV2Authority.SDK_PLATFORM
    // SC-AUTH-v1 binds peer IDs and nonces, but not the peer platform. Keep both Direct casting
    // roles locked until an authenticated peer-platform fact is added to an approved interface.
    const val AUTHENTICATED_PEER_PLATFORM_BINDING_AVAILABLE = false

    fun select(
        distribution: CommercialRuntimeDistribution,
        configuration: CommercialRuntimeConfigAvailability,
    ): CommercialRuntimeSelection = when (distribution) {
        CommercialRuntimeDistribution.AppGalleryStore -> CommercialRuntimeSelection.Legacy
        CommercialRuntimeDistribution.ApprovedDirectApk -> when (configuration) {
            CommercialRuntimeConfigAvailability.Missing,
            CommercialRuntimeConfigAvailability.Invalid -> CommercialRuntimeSelection.Locked
            CommercialRuntimeConfigAvailability.Valid -> CommercialRuntimeSelection.Runtime
        }
    }

    fun directionScopeForVerifiedLicense(
        verified: CommercialRuntimeVerifiedLicenseV2,
    ): CommercialRuntimeDirectionScope = CommercialRuntimeDirectionScope(
        receiverCapabilityPresent = MACOS_TO_ANDROID_CAPABILITY in verified.capabilities,
        sourceCapabilityPresent = verified.grant == CommercialRuntimeGrant.ALL_DEVICE &&
            ANDROID_TO_MACOS_CAPABILITY in verified.capabilities,
    )

    fun verifiedLicenseForOutcome(
        outcome: CommercialRuntimeOutcome,
    ): CommercialRuntimeVerifiedLicenseV2? {
        val requiredValidity = when (outcome.access.status) {
            "active" -> CommercialRuntimeLicenseValidity.Online
            "grace" -> CommercialRuntimeLicenseValidity.OfflineGrace
            else -> return null
        }
        if (outcome.access.licenseEnvelope == null) return null
        val verified = outcome.verifiedLicenseV2 ?: return null
        if (verified.validity != requiredValidity || !verified.matches(outcome.access)) return null
        return verified
    }

    fun runtimeAdmissionHoldReason(
        verified: CommercialRuntimeVerifiedLicenseV2,
    ): String? {
        val scope = directionScopeForVerifiedLicense(verified)
        if (!scope.receiverCapabilityPresent) return "runtime receiver direction unavailable"
        if (!AUTHENTICATED_PEER_PLATFORM_BINDING_AVAILABLE) return "runtime peer platform unbound"
        return null
    }

    fun authorizationForVerifiedLicense(
        verified: CommercialRuntimeVerifiedLicenseV2,
    ): CommercialRuntimeAuthorization? {
        if (runtimeAdmissionHoldReason(verified) != null) return null
        val sourceAuthorized = directionScopeForVerifiedLicense(verified).sourceCapabilityPresent
        return CommercialRuntimeAuthorization(
            grant = if (sourceAuthorized) CommercialRuntimeGrant.ALL_DEVICE
                else CommercialRuntimeGrant.SUPPORTER,
            sourceAuthorized = sourceAuthorized,
        )
    }

    fun cachedLicenseDisposition(
        status: Int,
        verified: CommercialRuntimeVerifiedLicenseV2?,
    ): CommercialRuntimeCachedLicenseDisposition = when {
        status == CommercialRuntimeAbi.STATUS_OK && verified == null ->
            CommercialRuntimeCachedLicenseDisposition.ClearInvalidDirectToken
        status == CommercialRuntimeAbi.STATUS_OK &&
            authorizationForVerifiedLicense(checkNotNull(verified)) != null ->
            CommercialRuntimeCachedLicenseDisposition.Admit
        status == CommercialRuntimeAbi.STATUS_OK ->
            CommercialRuntimeCachedLicenseDisposition.Hold
        status == CommercialRuntimeAbi.STATUS_PROTOCOL_ERROR ->
            CommercialRuntimeCachedLicenseDisposition.ClearInvalidDirectToken
        else -> CommercialRuntimeCachedLicenseDisposition.KeepLocked
    }

    fun isExplicitRevocation(status: String, state: String, safeReasonCode: String?): Boolean =
        status == "revoked" || state == "revoked" ||
            safeReasonCode in setOf("access_revoked", "signed_out", "account_deleted")

    fun invalidationDisposition(
        command: Int,
        status: String,
        state: String,
        safeReasonCode: String?,
        actionComplete: Boolean,
    ): CommercialRuntimeInvalidationDisposition = when {
        isAccountDeletedCompletion(command, status, state, safeReasonCode, actionComplete) ->
            CommercialRuntimeInvalidationDisposition.AccountDeleted
        isSignedOutCompletion(command, status, state, safeReasonCode, actionComplete) ->
            CommercialRuntimeInvalidationDisposition.SignedOut
        isExplicitRevocation(status, state, safeReasonCode) ->
            CommercialRuntimeInvalidationDisposition.AccessRevoked
        else -> CommercialRuntimeInvalidationDisposition.None
    }

    /** Only an unavailable transport consults the verified cache; other errors lock the session. */
    fun performDisposition(status: Int): CommercialRuntimePerformDisposition = when (status) {
        CommercialRuntimeAbi.STATUS_OK -> CommercialRuntimePerformDisposition.ProcessOutcome
        CommercialRuntimeAbi.STATUS_TRANSPORT_UNAVAILABLE ->
            CommercialRuntimePerformDisposition.PreserveVerifiedCache
        else -> CommercialRuntimePerformDisposition.LockCurrentSession
    }

    fun isSignedOutCompletion(
        command: Int,
        status: String,
        state: String,
        safeReasonCode: String?,
        actionComplete: Boolean,
    ): Boolean = command == CommercialRuntimeAbi.COMMAND_SIGN_OUT &&
        status == "locked" && state == "locked" && safeReasonCode == "signed_out" && actionComplete

    fun isAccountDeletedCompletion(
        command: Int,
        status: String,
        state: String,
        safeReasonCode: String?,
        actionComplete: Boolean,
    ): Boolean = command == CommercialRuntimeAbi.COMMAND_MANAGE_ACCOUNT &&
        status == "revoked" && state == "revoked" && safeReasonCode == "account_deleted" &&
        actionComplete

    fun acceptsDirectSdkIdentity(
        applicationId: String,
        clientTargetId: String,
        sdkName: String,
        sdkVersion: String,
        sdkPlatform: String,
    ): Boolean = applicationId == DIRECT_APPLICATION_ID &&
        clientTargetId == DIRECT_CLIENT_TARGET_ID && sdkName == DIRECT_SDK_NAME &&
        sdkVersion == DIRECT_SDK_VERSION && sdkPlatform == DIRECT_SDK_PLATFORM

    fun canPersistVerifiedLicense(
        localAuthorizationInvalidated: Boolean,
        explicitReauthentication: Boolean,
    ): Boolean = !localAuthorizationInvalidated || explicitReauthentication

    fun preserveCachedOnFailure(hasCachedGrant: Boolean): Boolean = hasCachedGrant

    fun shouldOpenHostedUrl(
        previousRuntimeSessionId: String?,
        previousUrl: String?,
        runtimeSessionId: String,
        url: String,
        userInitiated: Boolean = false,
    ): Boolean = userInitiated || previousRuntimeSessionId != runtimeSessionId || previousUrl != url

    fun foregroundCommand(currentCommand: Int?, ensureCommand: Int): Int =
        currentCommand ?: ensureCommand
}
