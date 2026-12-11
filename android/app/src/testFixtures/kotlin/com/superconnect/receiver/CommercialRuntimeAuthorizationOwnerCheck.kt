package com.superconnect.receiver

private const val TEST_SERVER_TIME = 2_000_000_001L
private val validSdkToken = "opaque-v2-cache-fixture".toByteArray()
private val legacyStoreToken = "legacy-store-cache-fixture".toByteArray()

fun main() {
    // Exercise the cache owner through its production verifier boundary. The test token bytes are
    // opaque fixtures; no checkout, provider result, or payment grant is simulated.
    val legacyPreferences = MemoryPreferences()
    val legacyStore = store(legacyPreferences)
    check(legacyStore.save(CommercialSignedGrant(legacyStoreToken, TEST_SERVER_TIME)))

    val directPreferences = MemoryPreferences()
    val directStore = store(directPreferences)
    check(directStore.load() == null)
    val heldOwner = CommercialRuntimeAuthorizationOwner(directStore) { handle, token, serverTime ->
        check(handle == 7L)
        check(serverTime == TEST_SERVER_TIME)
        check(token.contentEquals(validSdkToken))
        CommercialRuntimeCacheVerification(
            CommercialRuntimeAbi.STATUS_OK,
            verifiedSdkResult(
                "supporter",
                listOf(CommercialRuntimePolicy.MACOS_TO_ANDROID_CAPABILITY),
            ),
        )
    }

    val heldGeneration = heldOwner.snapshotGeneration()
    check(heldOwner.persistVerifiedLicense(
        String(validSdkToken, Charsets.UTF_8), TEST_SERVER_TIME, heldGeneration,
        explicitReauthentication = false,
    ) == CommercialRuntimeLicensePersistenceResult.Saved)
    check(directStore.load()?.token?.contentEquals(validSdkToken) == true)
    check(directStore.load()?.serverTimeUnixSeconds == TEST_SERVER_TIME)
    check(heldOwner.cachedAuthorization() == null)
    val held = heldOwner.refreshCachedAuthorization(7L, heldGeneration)
    check(held is CommercialRuntimeCachedAuthorizationResult.Held)
    check((held as CommercialRuntimeCachedAuthorizationResult.Held).reason ==
        "runtime peer platform unbound")
    check(heldOwner.cachedAuthorization() == null)
    check(store(directPreferences).load()?.token?.contentEquals(validSdkToken) == true)
    check(store(directPreferences).load()?.serverTimeUnixSeconds == TEST_SERVER_TIME)
    check(!directPreferences.getBoolean("accessRevoked", false))
    check(!directPreferences.getBoolean("accountDeleted", false))
    check(legacyStore.load()?.token?.contentEquals(legacyStoreToken) == true)
    heldOwner.close()

    val invalidPreferences = MemoryPreferences()
    val invalidStore = store(invalidPreferences)
    val invalidToken = "expired-v2-cache-fixture".toByteArray()
    check(invalidStore.save(CommercialSignedGrant(invalidToken, TEST_SERVER_TIME)))
    val invalidOwner = CommercialRuntimeAuthorizationOwner(invalidStore) { _, _, _ ->
        CommercialRuntimeCacheVerification(CommercialRuntimeAbi.STATUS_PROTOCOL_ERROR, null)
    }
    val invalid = invalidOwner.refreshCachedAuthorization(8L, invalidOwner.snapshotGeneration())
    check(invalid == CommercialRuntimeCachedAuthorizationResult.InvalidStoredLicense)
    check(invalidStore.load() == null)
    check(!invalidPreferences.getBoolean("accessRevoked", false))
    check(!invalidPreferences.getBoolean("accountDeleted", false))
    check(legacyStore.load()?.token?.contentEquals(legacyStoreToken) == true)
    invalidOwner.close()

    val revokedPreferences = MemoryPreferences()
    val revokedStore = store(revokedPreferences)
    check(revokedStore.save(CommercialSignedGrant(validSdkToken, TEST_SERVER_TIME)))
    val revokedOwner = CommercialRuntimeAuthorizationOwner(revokedStore) { _, _, _ ->
        CommercialRuntimeCacheVerification(CommercialRuntimeAbi.STATUS_OK, null)
    }
    val inFlightGeneration = revokedOwner.snapshotGeneration()
    check(revokedOwner.invalidate(accountDeleted = false) != null)
    // A prior active-perform result cannot repopulate the cache after the sign-out fence.
    check(revokedOwner.persistVerifiedLicense(
        "stale-cache-write-sentinel", TEST_SERVER_TIME, inFlightGeneration,
        explicitReauthentication = false,
    ) == CommercialRuntimeLicensePersistenceResult.Stale)
    check(revokedStore.load() == null)
    check(revokedPreferences.getBoolean("accessRevoked", false))
    check(!revokedPreferences.getBoolean("accountDeleted", false))
    check(legacyStore.load()?.token?.contentEquals(legacyStoreToken) == true)
    revokedOwner.close()

    val deletedPreferences = MemoryPreferences()
    val deletedStore = store(deletedPreferences)
    check(deletedStore.save(CommercialSignedGrant(validSdkToken, TEST_SERVER_TIME)))
    val deletedOwner = CommercialRuntimeAuthorizationOwner(deletedStore) { _, _, _ ->
        CommercialRuntimeCacheVerification(CommercialRuntimeAbi.STATUS_OK, null)
    }
    check(deletedOwner.invalidate(accountDeleted = true) != null)
    check(deletedStore.load() == null)
    check(!deletedPreferences.getBoolean("accessRevoked", false))
    check(deletedPreferences.getBoolean("accountDeleted", false))
    check(legacyStore.load()?.token?.contentEquals(legacyStoreToken) == true)
    deletedOwner.close()

    println("android Direct v2 cache retention/isolation/revocation checks ok")
}
