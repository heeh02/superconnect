"""Validate the commercial direction scope outside casting Core and wire."""

from __future__ import annotations

from typing import Any, Callable

Require = Callable[[bool, str], None]

TARGET_PLATFORMS = ["macos", "windows", "harmonyos", "android"]
SUPPORTER_ALLOW = [
    "macos->harmonyos",
    "macos->android",
    "windows->harmonyos",
    "windows->android",
]
ALL_CROSS_PLATFORM = [
    f"{source}->{receiver}"
    for source in TARGET_PLATFORMS
    for receiver in TARGET_PLATFORMS
    if source != receiver
]
SUPPORTER_DENY = [
    direction for direction in ALL_CROSS_PLATFORM if direction not in SUPPORTER_ALLOW
]
SAME_PLATFORM = [f"{platform}->{platform}" for platform in TARGET_PLATFORMS]


def exact(value: Any, keys: set[str], require: Require, code: str) -> dict[str, Any]:
    require(isinstance(value, dict) and set(value) == keys, code)
    return value


def validate_grant(
    value: Any,
    grant: str,
    price_minor: int,
    allowed: list[str],
    denied: list[str],
    same_platform: list[str],
    require: Require,
) -> None:
    value = exact(
        value,
        {"runtimeGrant", "priceMinor", "crossPlatformAllow", "crossPlatformDeny",
         "samePlatformTarget"},
        require,
        f"direction-{grant}-keys",
    )
    require(value["runtimeGrant"] == grant, f"direction-{grant}-grant")
    require(value["priceMinor"] == price_minor, f"direction-{grant}-price")
    require(value["crossPlatformAllow"] == allowed, f"direction-{grant}-allow")
    require(value["crossPlatformDeny"] == denied, f"direction-{grant}-deny")
    require(
        value["samePlatformTarget"] == same_platform,
        f"direction-{grant}-same-platform",
    )


def validate_direction_authorization(value: Any, require: Require) -> None:
    value = exact(
        value,
        {"contract", "directionUnit", "targetPlatforms", "grants", "enforcement",
         "currentReleaseSlice", "legacyPurchaseCompatibility", "producerCompatibility",
         "consumerAdoption"},
        require,
        "direction-authorization-keys",
    )
    require(value["contract"] == "SC-COMMERCIAL-DIRECTION-AUTHORIZATION-v1",
            "direction-contract")
    require(value["directionUnit"] == "source-platform-to-receiver-platform",
            "direction-unit")
    require(value["targetPlatforms"] == TARGET_PLATFORMS, "direction-platforms")
    grants = exact(value["grants"], {"supporter", "all-device"}, require,
                   "direction-grants")
    validate_grant(
        grants["supporter"], "supporter", 2800, SUPPORTER_ALLOW, SUPPORTER_DENY, [], require
    )
    validate_grant(
        grants["all-device"], "all-device", 6800, ALL_CROSS_PLATFORM, [],
        SAME_PLATFORM, require,
    )
    enforcement = exact(
        value["enforcement"],
        {"localRolePreflight", "peerPlatformBinding", "guiOnly",
         "commercialFactsInCoreWire", "qualityOrSecurityDegradationByTier",
         "controlAuthorization", "releaseAvailability"},
        require,
        "direction-enforcement",
    )
    require(enforcement == {
        "localRolePreflight": "composition-root-before-source-effects",
        "peerPlatformBinding": "authenticated-session-platform-before-media-or-input",
        "guiOnly": "forbidden",
        "commercialFactsInCoreWire": "forbidden",
        "qualityOrSecurityDegradationByTier": "forbidden",
        "controlAuthorization": "separate-native-capability-and-os-consent",
        "releaseAvailability":
            "direction-policy-intersect-native-capability-and-signed-device-evidence",
    }, "direction-enforcement")
    current = exact(
        value["currentReleaseSlice"],
        {"status", "channel", "activeConsumers", "productionEligibleDirections",
         "internalEvidenceNotReleaseEligible", "notExecutedDirections",
         "availabilityProjection", "checkoutDisclosure", "fullFourPlatformClaim",
         "harmonyCompatibility"},
        require,
        "direction-current-release-slice",
    )
    require(current == {
        "status": "PREPARATION_ONLY",
        "channel": "direct",
        "activeConsumers": ["macos", "android"],
        "productionEligibleDirections": [],
        "internalEvidenceNotReleaseEligible": ["android->macos"],
        "notExecutedDirections": ["macos->android"],
        "availabilityProjection":
            "entitlement-intersect-native-capability-signed-device-release-evidence",
        "checkoutDisclosure":
            "list-exact-available-and-unavailable-directions-before-payment",
        "fullFourPlatformClaim": "forbidden-until-corresponding-release-evidence",
        "harmonyCompatibility":
            "android-apk-in-zhuoyitong-is-not-native-harmony-or-appgallery-approval",
    }, "direction-current-release-slice")
    legacy = exact(
        value["legacyPurchaseCompatibility"],
        {"status", "stableOfferIds", "stableProductIdsContaining6Or66",
         "historicalReceiptsAndHashes", "historicalEntitlementEncoding",
         "exactLegacyMigrationInput", "priceVersionUse", "entitlementVersionUse",
         "validPurchases", "unknownScope", "v1TokenLifetime",
         "legacyAccessContinuity", "tokenExpiry", "migrationAuthority"},
        require,
        "direction-legacy-compatibility",
    )
    require(legacy == {
        "status": "PRODUCER_AUDITED_V2_REQUIRED",
        "stableOfferIds": ["supporter-6", "all-device-66"],
        "stableProductIdsContaining6Or66": "preserve",
        "historicalReceiptsAndHashes": "immutable",
        "historicalEntitlementEncoding": "role-seams-not-exact-direction-matrix",
        "exactLegacyMigrationInput": "signed-preserved-capability-snapshot",
        "priceVersionUse": "server-only-policy-resolution",
        "entitlementVersionUse": "mutation-counter-not-policy-revision",
        "validPurchases": "preserve-exact-verified-historical-capability-snapshot",
        "unknownScope": "valid-billing-fact-actionable-reconciliation-no-repurchase",
        "v1TokenLifetime": "original-signed-expiry-and-grace-no-local-extension",
        "legacyAccessContinuity":
            "retain-compatible-authorized-path-until-active-purchases-reconciled",
        "tokenExpiry": "not-migration-or-access-preservation-evidence",
        "migrationAuthority": "commercial-owner-versioned-policy-mapping",
    }, "direction-legacy-compatibility")
    producer = exact(
        value["producerCompatibility"],
        {"status", "approvalStatus", "designRef", "sourceCommit", "contractPath",
         "contractSha256", "licenseContract", "sdkNegotiationFloor",
         "signedCapabilityClaims", "effectiveCapabilityRule",
         "effectiveCapabilityCalculation", "unavailableCapabilityCalculation",
         "genericScreenCastAuthorization", "notWired", "currentV1Runtime"},
        require,
        "direction-producer-compatibility",
    )
    require(producer == {
        "status": "REVISION_REQUESTED_NOT_SELECTED",
        "approvalStatus": "APPROVED_FOR_IMPLEMENTATION",
        "designRef": "735d407806862aab87e9ed5617e8ce85ac477561",
        "sourceCommit": "dea4dcf5e4ad4d95066b1c1c0d393fee58e7b0cc",
        "contractPath": "contracts/superconnect-direction-entitlement-v2.json",
        "contractSha256":
            "90cefa77b0facd1ce6e6e3c62d980b481218f6e95170614df694357823dfaa00",
        "licenseContract": "SC-LICENSE-v2",
        "sdkNegotiationFloor": "1.3.0",
        "signedCapabilityClaims": [
            "iss", "sub", "aud", "cnf", "grant", "entitled_cap", "cap",
            "unavailable_cap", "policy_rev", "availability_rev", "iat", "exp",
            "grace_until", "ver", "jti",
        ],
        "effectiveCapabilityRule": "only-signed-cap-may-create-direction-intent",
        "effectiveCapabilityCalculation":
            "entitled-cap-intersect-accepted-release-availability",
        "unavailableCapabilityCalculation": "entitled-cap-minus-effective-cap",
        "genericScreenCastAuthorization": "forbidden-without-effective-direction-cap",
        "notWired": [
            "commercial-http-service", "commercial-sdk-1.3", "native-verifiers",
            "server-config", "production",
        ],
        "currentV1Runtime": "preserve-internal-sandbox-and-compatible-legacy-access",
    }, "direction-producer-compatibility")
    adoption = exact(
        value["consumerAdoption"],
        {"macos", "windows", "harmonyos", "android", "ipados", "linux"},
        require,
        "direction-consumer-adoption",
    )
    expected = {
        "macos": {"decision": "IMPLEMENT", "scope": "direct-runtime-composition"},
        "windows": {"decision": "DEFERRED", "scope": "preserve-direct-runtime-cng-dpapi-wip"},
        "harmonyos": {
            "decision": "DEFERRED",
            "scope": "preserve-store-runtime-v3-iapkit-wip-functional-f1-separate",
        },
        "android": {"decision": "IMPLEMENT", "scope": "explicit-direct-channel-runtime"},
        "ipados": {"decision": "DEFERRED", "scope": "preserve-interface-no-build"},
        "linux": {"decision": "DEFERRED", "scope": "no-client-development"},
    }
    require(adoption == expected, "direction-consumer-adoption")
