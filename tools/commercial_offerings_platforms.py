"""Validate five-platform commercial-adoption source authority."""

from __future__ import annotations

from typing import Any, Callable


Require = Callable[[bool, str], None]

MAC_PATHS = {
    "mac/Sources/SuperconnectMacCommercial/MacCommercialAccountDeletion.swift",
    "mac/Sources/SuperconnectMacCommercial/MacCommercialDeletionFence.swift",
    "mac/Sources/SuperconnectMacCommercial/MacCommercialLicenseServiceWire.swift",
    "mac/Sources/SuperconnectMacCommercial/MacCommercialLicenseExchange.swift",
    "mac/Sources/SuperconnectMacCommercial/MacCommercialLicenseHTTPTransport.swift",
    "mac/Sources/superconnect-app/App/AppEnvironment.swift",
    "mac/Sources/superconnect-app/Views/AccountSettingsView.swift",
    "mac/Tests/SuperconnectMacPlatformTests/MacCommercialAccountDeletionTests.swift",
}

MAC_CAPABILITIES = {
    "strict account-free SC-LICENSE-HTTP-v1 challenge and proof DTOs",
    "P-256 device enrollment composition without local unlock",
    "authenticated refresh response verification and device-bound grant cache",
    "strict HTTPS route, MIME, size, redirect and authentication-mutation enforcement",
    "composition-root injection boundary for an external account-session authorizer",
    "authenticated account deletion accepts only empty 204 then durably fences cached grants clears account session rejects unsolicited late checkout callbacks and locks the source runtime",
}

HARMONY_PATHS = {
    "harmony/entry/src/main/ets/commercial/CommercialAccessGate.ets",
    "harmony/entry/src/main/ets/commercial/CommercialAccountDeletionTransport.ets",
    "harmony/entry/src/main/ets/commercial/CommercialConfiguration.ets",
    "harmony/entry/src/main/ets/commercial/CommercialDeletionFence.ets",
    "harmony/entry/src/main/ets/commercial/CommercialProductComposition.ets",
    "harmony/entry/src/main/ets/commercial/CommercialLockedView.ets",
    "harmony/entry/src/main/ets/pages/Index.ets",
    "harmony/entry/src/main/ets/services/connection/role/SourceConnectionOwner.ets",
    "harmony/entry/src/main/ets/commercial/AppGalleryPurchaseCoordinator.ets",
    "harmony/entry/src/main/ets/commercial/AppGalleryIapEffect.ets",
    "harmony/entry/src/main/ets/commercial/CommercialStoreReferenceTransport.ets",
    "harmony/entry/src/main/ets/commercial/CommercialGrantVerifier.ets",
    "harmony/entry/src/main/ets/commercial/CommercialDeviceKey.ets",
    "harmony/entry/src/main/ets/commercial/CommercialGrantCache.ets",
    "harmony/entry/src/main/ets/commercial/CommercialAccessRuntime.ets",
    "harmony/entry/src/main/ets/commercial/CommercialDeviceProof.ets",
    "harmony/entry/src/main/ets/commercial/CommercialLicenseServiceWire.ets",
    "harmony/entry/src/main/ets/commercial/CommercialLicenseTransport.ets",
    "harmony/entry/src/main/ets/commercial/CommercialLicenseExchange.ets",
    "harmony/entry/src/test/HarmonyAppGalleryPurchaseFixture.mjs",
    "harmony/entry/src/test/HarmonyAccountDeletionCoordinationFixture.mjs",
    "harmony/entry/src/test/HarmonyCommercialProductionCompositionFixture.mjs",
    "harmony/entry/src/test/HarmonySourceGrantGateFixture.mjs",
    "harmony/entry/src/main/cpp/CommercialGrantNapi.cpp",
    "harmony/entry/src/main/cpp/CommercialGrantNapi.h",
}

HARMONY_CAPABILITIES = {
    "AppGallery non-consumable product loading with signed developer-payload and application-user account binding",
    "current-entitlement and unfinished-purchase restore with pagination and de-duplication",
    "opaque purchase JWS reference extraction without local entitlement authority",
    "strict authenticated AppGallery Store-reference HTTPS transport without client account, price, grant or receipt authority",
    "Store verification completes AppGallery delivery before requesting a separate signed device grant",
    "strict Harmony grant-header routing into the Rust SC-LICENSE verifier NAPI with owned-buffer cleanup",
    "permanent HUKS P-256 device identity with canonical public-key thumbprint and proof signing",
    "device-bound monotonic Asset Store grant cache with mismatch and corruption fail-closed cleanup",
    "composition-root cached-grant restore and authenticated-server grant acceptance through Rust verification",
    "canonical SC-DEVICE-PROOF-v1 message generation with fresh challenge ownership and buffer cleanup",
    "strict challenge enrollment and refresh DTOs over authenticated no-redirect HTTPS",
    "enrollment thumbprint binding and signed-grant refresh composition with stale-request isolation",
    "formal composition remains locked when production account endpoint trust anchor or verified grant is absent",
    "receiver GUI owns preview fullscreen edge reveal and disconnected wireless projection while the explicit Source entry remains hidden unless a verified all-device grant is active",
    "all-device authorization gates the consented HarmonyOS Source composition without placing grant or price facts in the casting session",
    "production Index composition loads one strict non-secret HTTPS commercial configuration and account deletion waits for stable AppGallery verification before Asset Store fencing cache removal session cancellation and receiver shutdown",
}

IPADOS_PATHS = {
    "ipados/App/IPadCommercialAccess.swift",
    "ipados/App/IPadAccountSettings.swift",
    "ipados/App/IPadCommercialLockedView.swift",
    "ipados/App/IPadSourceComposition.swift",
    "ipados/App/IPadSourceEntryPolicy.swift",
    "ipados/App/SuperconnectIPadApp.swift",
    "ipados/App/commercial-license-config.json",
    "ipados/require-core-archive.sh",
    "ipados/Sources/SuperconnectIPadAdapter/IPadStorePurchaseCoordinator.swift",
    "ipados/Sources/SuperconnectIPadAdapter/IPadAccountDeletion.swift",
    "ipados/Sources/SuperconnectIPadAdapter/IPadStoreKit2Effect.swift",
    "ipados/Sources/SuperconnectIPadAdapter/IPadStoreReferenceHTTPTransport.swift",
    "ipados/Sources/SuperconnectIPadAdapter/IPadCommercialLicenseConfiguration.swift",
    "ipados/Sources/SuperconnectIPadAdapter/IPadCommercialDeviceProof.swift",
    "ipados/Sources/SuperconnectIPadAdapter/IPadCommercialDeviceKeyStore.swift",
    "ipados/Sources/SuperconnectIPadAdapter/IPadCommercialGrantCache.swift",
    "ipados/Sources/SuperconnectIPadAdapter/IPadCommercialLicenseServiceWire.swift",
    "ipados/Sources/SuperconnectIPadAdapter/IPadCommercialLicenseHTTPTransport.swift",
    "ipados/Sources/SuperconnectIPadAdapter/IPadCommercialAccessRuntime.swift",
    "ipados/Sources/SuperconnectIPadAdapter/IPadCommercialLicenseExchange.swift",
    "ipados/Sources/SuperconnectIPadAdapter/IPadCommercialStrictJSON.swift",
    "ipados/Tests/IPadStorePurchaseCheck.swift",
    "ipados/Tests/IPadCommercialGrantExchangeCheck.swift",
    "ipados/Tests/IPadEmailActivationGUIWorkerCheck.swift",
    "ipados/Tests/IPadSourceAppCompositionCheck.swift",
    "tools/check-ipados-store-purchase.sh",
}

IPADOS_CAPABILITIES = {
    "StoreKit 2 non-consumable product loading and account-token-bound purchase",
    "explicit-user restore through AppStore sync and current entitlement reconciliation",
    "verified transaction update handling for pending completion and revocation",
    "strict authenticated Store reference HTTPS transport without client account, price, grant or receipt authority",
    "Store verification remains locked until a separately signed device-bound grant refresh",
    "ThisDeviceOnly P-256 device identity and canonical SC-DEVICE-PROOF-v1 exchange",
    "strict challenge, enrollment and refresh wire over the shared authenticated HTTPS transport",
    "Rust-verified SC-LICENSE grant acceptance and monotonic device-bound Keychain cache",
    "invalid token, wrong device, refund or refresh failure removes the cached grant and locks casting",
    "grant loss terminates the active Source or Receiver session and restores locked UI before any restart",
    "iPadOS 27 system-picker Source entry and capture start require an explicit user action plus a verified all-device grant while supporter and email-only states remain unable to send",
    "authenticated account deletion pauses StoreKit transaction updates around empty 204 then persists the Keychain deletion fence clears grant session and Store references and stops the receiver",
}

ANDROID_PATHS = {
    "android/app/src/main/kotlin/com/superconnect/receiver/CommercialAccessGate.kt",
    "android/app/src/main/kotlin/com/superconnect/receiver/CommercialActivationStateOwner.kt",
    "android/app/src/main/kotlin/com/superconnect/receiver/CommercialAuthorizationRuntime.kt",
    "android/app/src/main/kotlin/com/superconnect/receiver/CommercialDeviceKeyStore.kt",
    "android/app/src/main/kotlin/com/superconnect/receiver/CommercialDeviceProof.kt",
    "android/app/src/main/kotlin/com/superconnect/receiver/CommercialEmailActivationDto.kt",
    "android/app/src/main/kotlin/com/superconnect/receiver/CommercialEmailSessionBinding.kt",
    "android/app/src/main/kotlin/com/superconnect/receiver/CommercialGrantStore.kt",
    "android/app/src/main/kotlin/com/superconnect/receiver/CommercialLicenseServiceClient.kt",
    "android/app/src/main/kotlin/com/superconnect/receiver/CommercialLicenseServiceWire.kt",
    "android/app/src/main/kotlin/com/superconnect/receiver/CommercialPurchaseAdapters.kt",
    "android/app/src/main/kotlin/com/superconnect/receiver/HuaweiAppGalleryIapBridge.kt",
    "android/app/src/main/kotlin/com/superconnect/receiver/HuaweiAppGalleryIapEffect.kt",
    "android/app/src/testFixtures/kotlin/com/superconnect/receiver/CommercialAccountDeletionCheck.kt",
    "android/app/src/testFixtures/kotlin/com/superconnect/receiver/CommercialGrantStoreDeletionFenceCheck.kt",
    "android/app/src/testFixtures/kotlin/com/superconnect/receiver/CommercialPurchaseDeletionBarrierCheck.kt",
    "android/app/src/testFixtures/kotlin/com/superconnect/receiver/CommercialEmailSessionBindingCheck.kt",
    "android/app/src/testFixtures/kotlin/com/superconnect/receiver/HuaweiAppGalleryIapEffectCheck.kt",
    "android/tools/tests/check-commercial-activation.sh",
    "android/tools/tests/check-appgallery-composition.sh",
}

ANDROID_CAPABILITIES = {
    "strict SC-EMAIL-ACTIVATION-v1 request session and license-service wire DTOs",
    "generation-fenced activation state owner clears raw email and code material on replacement cancellation failure and shutdown",
    "AndroidKeyStore P-256 device proof and AES-GCM device-bound signed-grant cache seams",
    "AppGallery and approved-direct purchase references remain non-authoritative until server verification and signed grant",
    "AppGallery non-consumable purchase and owned-product restore are bound to the authenticated opaque email subject before server verification",
    "commercial authorization remains locked before a verified grant and disconnected wireless UI remains available without starting discovery",
    "authenticated account deletion waits for completed purchase effects then durably fences the grant and atomically removes and fences the direct-checkout reference so late callbacks cannot survive restart",
}

WINDOWS_PATHS = {
    "windows/src/commercial/email_activation.cpp",
    "windows/src/commercial/email_activation.hpp",
    "windows/src/commercial/email_activation_json.cpp",
    "windows/src/commercial/windows_checkout_callback.cpp",
    "windows/src/commercial/windows_checkout_callback.hpp",
    "windows/src/commercial/windows_license_service_wire.cpp",
    "windows/src/commercial/windows_license_service_wire.hpp",
    "windows/src/win/windows_activation_view.cpp",
    "windows/src/win/windows_activation_view_native.cpp",
    "windows/src/win/windows_commercial_account_deletion.cpp",
    "windows/src/win/windows_commercial_account_deletion.hpp",
    "windows/src/win/windows_commercial_access.cpp",
    "windows/src/win/windows_commercial_access_platform.cpp",
    "windows/src/win/windows_commercial_checkout_reference_platform.cpp",
    "windows/src/win/windows_commercial_composition.cpp",
    "windows/src/win/windows_commercial_composition.hpp",
    "windows/src/win/windows_commercial_configuration.cpp",
    "windows/src/win/windows_commercial_configuration.hpp",
    "windows/src/win/windows_commercial_device_proof_platform.cpp",
    "windows/src/win/windows_commercial_fence.cpp",
    "windows/src/win/windows_commercial_http.cpp",
    "windows/src/win/windows_commercial_http.hpp",
    "windows/src/win/windows_commercial_storage.cpp",
    "windows/src/win/windows_commercial_storage.hpp",
    "windows/src/win/windows_gui_projection.cpp",
    "windows/src/win/receiver_main.cpp",
    "windows/src/win/windows_receiver_runtime.cpp",
    "windows/src/win/windows_receiver_runtime.hpp",
    "windows/src/win/windows_single_instance.cpp",
    "windows/src/win/windows_single_instance.hpp",
    "windows/tests/commercial_access_tests.cpp",
    "windows/tests/commercial_composition_tests.cpp",
    "windows/tests/windows_gui_projection_tests.cpp",
}

WINDOWS_CAPABILITIES = {
    "strict SC-EMAIL-ACTIVATION-v1 JSON and activation state owner with operation and generation completion fencing",
    "Windows CNG P-256 and DPAPI-backed device proof signed-grant storage seams",
    "approved direct checkout account session remains non-authoritative until payment verification device proof and signed grant",
    "interactive native email code checkout and account-ledger restore controls drive one asynchronous commercial composition",
    "fixed WinHTTP effects call only the email store verification device challenge enrollment and grant refresh service routes without blocking the UI thread",
    "quoted protocol command lines and a single-instance forwarder deliver warm or cold superconnect transaction callbacks registered by the MSIX package",
    "existing-purchase restore skips another payment reference but still performs device enrollment refresh Rust grant verification and DPAPI cache",
    "grant loss stops the receiver runtime off the UI thread and returns to locked controls so a later verified grant can restart the receiver",
    "native activation snapshot GUI and receiver preview fullscreen edge reveal use live authorization state",
    "release Core symbol authority is canonicalized and the product composition consumes the same symbol set",
    "authenticated account deletion serializes WinHTTP completion and checkout callbacks then persists a durable deletion fence clears DPAPI-protected grant and checkout-reference caches clears the account session and stops the receiver",
}


def validate_platform_adoption(adoption: dict[str, Any], require: Require) -> None:
    mac = adoption["macos"]
    require(
        MAC_PATHS.issubset(set(mac.get("implementationPaths") or [])),
        "mac-license-exchange-paths-incomplete",
    )
    require(
        MAC_CAPABILITIES.issubset(set(mac.get("implemented") or [])),
        "mac-license-exchange-capabilities-incomplete",
    )
    require(
        "production mail delivery account session keys and license-service endpoint configuration"
        in set(mac.get("missing") or []),
        "mac-account-session-boundary-hidden",
    )

    harmony = adoption["harmonyos"]
    require(
        HARMONY_PATHS.issubset(set(harmony.get("implementationPaths") or [])),
        "harmony-appgallery-paths-incomplete",
    )
    require(
        HARMONY_CAPABILITIES.issubset(set(harmony.get("implemented") or [])),
        "harmony-appgallery-capabilities-incomplete",
    )
    require(
        "production mail delivery account session provider AppGallery product endpoint and trust-anchor configuration"
        in set(harmony.get("missing") or []),
        "harmony-production-account-boundary-hidden",
    )

    ipados = adoption["ipados"]
    require(
        IPADOS_PATHS.issubset(set(ipados.get("implementationPaths") or [])),
        "ipados-storekit-paths-incomplete",
    )
    require(
        IPADOS_CAPABILITIES.issubset(set(ipados.get("implemented") or [])),
        "ipados-storekit-capabilities-incomplete",
    )
    require(
        "production mail delivery account session provider and App Store product configuration"
        in set(ipados.get("missing") or []),
        "ipados-production-account-boundary-hidden",
    )

    android = adoption["android"]
    require(
        ANDROID_PATHS.issubset(set(android.get("implementationPaths") or [])),
        "android-email-activation-paths-incomplete",
    )
    require(
        ANDROID_CAPABILITIES.issubset(set(android.get("implemented") or [])),
        "android-email-activation-capabilities-incomplete",
    )
    require(
        "production mail delivery license-service endpoint keys and trust anchor"
        in set(android.get("missing") or []),
        "android-production-activation-boundary-hidden",
    )

    windows = adoption["windows"]
    require(
        WINDOWS_PATHS.issubset(set(windows.get("implementationPaths") or [])),
        "windows-email-activation-paths-incomplete",
    )
    require(
        WINDOWS_CAPABILITIES.issubset(set(windows.get("implemented") or [])),
        "windows-email-activation-capabilities-incomplete",
    )
    require(
        "real production license-service origin issuer verification key mail delivery Paddle CNY 28 and CNY 68 payment and restore evidence"
        in set(windows.get("missing") or []),
        "windows-production-activation-boundary-hidden",
    )
