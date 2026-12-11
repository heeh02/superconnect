#!/usr/bin/env python3

from __future__ import annotations

import copy
import importlib.util
import json
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "tools" / "check-commercial-offerings.py"
SPEC = importlib.util.spec_from_file_location("commercial_offerings_check", SCRIPT)
assert SPEC and SPEC.loader
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class CommercialOfferingsTests(unittest.TestCase):
    def setUp(self) -> None:
        self.value = json.loads(
            (ROOT / "architecture" / "commercial-offerings-v1.json").read_text(encoding="utf-8")
        )

    def test_current_contract(self) -> None:
        MODULE.validate_contract(self.value)
        MODULE.scan_core_boundary(ROOT)

    def assert_rejected(self, value: dict, code: str) -> None:
        with self.assertRaisesRegex(MODULE.ContractError, code):
            MODULE.validate_contract(value)

    def test_rejects_free_tier(self) -> None:
        value = copy.deepcopy(self.value)
        value["freeTier"] = True
        self.assert_rejected(value, "free-tier-must-be-false")

    def test_rejects_nearby_price(self) -> None:
        value = copy.deepcopy(self.value)
        value["offerings"][0]["priceMinor"] = 599
        self.assert_rejected(value, "price:supporter-6")

    def test_rejects_ambiguous_active_tier_names(self) -> None:
        value = copy.deepcopy(self.value)
        value["offerings"][0]["displayNameZhHans"] = "支持档"
        self.assert_rejected(value, "display-name:supporter-6")

    def test_direction_policy_fixes_four_supporter_and_twelve_all_device_paths(self) -> None:
        MODULE.validate_contract(self.value)
        policy = self.value["directionAuthorization"]
        supporter = policy["grants"]["supporter"]
        all_device = policy["grants"]["all-device"]
        self.assertEqual(4, len(supporter["crossPlatformAllow"]))
        self.assertEqual(8, len(supporter["crossPlatformDeny"]))
        self.assertEqual(12, len(all_device["crossPlatformAllow"]))
        self.assertEqual([], all_device["crossPlatformDeny"])
        self.assertEqual(4, len(all_device["samePlatformTarget"]))
        self.assertEqual([], supporter["samePlatformTarget"])

    def test_rejects_supporter_reverse_or_missing_allow(self) -> None:
        value = copy.deepcopy(self.value)
        policy = value["directionAuthorization"]["grants"]["supporter"]
        policy["crossPlatformAllow"][0] = "harmonyos->macos"
        self.assert_rejected(value, "direction-supporter-allow")

        value = copy.deepcopy(self.value)
        policy = value["directionAuthorization"]["grants"]["supporter"]
        policy["crossPlatformDeny"].pop()
        self.assert_rejected(value, "direction-supporter-deny")

    def test_rejects_incomplete_all_device_or_same_platform_scope(self) -> None:
        value = copy.deepcopy(self.value)
        value["directionAuthorization"]["grants"]["all-device"]["crossPlatformAllow"].pop()
        self.assert_rejected(value, "direction-all-device-allow")

        value = copy.deepcopy(self.value)
        value["directionAuthorization"]["grants"]["all-device"]["samePlatformTarget"].pop()
        self.assert_rejected(value, "direction-all-device-same-platform")

    def test_rejects_gui_only_or_core_wire_direction_enforcement(self) -> None:
        value = copy.deepcopy(self.value)
        value["directionAuthorization"]["enforcement"]["guiOnly"] = "allowed"
        self.assert_rejected(value, "direction-enforcement")

        value = copy.deepcopy(self.value)
        value["directionAuthorization"]["enforcement"]["commercialFactsInCoreWire"] = "allowed"
        self.assert_rejected(value, "direction-enforcement")

    def test_legacy_purchase_identity_and_unknown_scope_remain_safe(self) -> None:
        migration = self.value["directionAuthorization"]["legacyPurchaseCompatibility"]
        self.assertEqual(["supporter-6", "all-device-66"], migration["stableOfferIds"])
        self.assertEqual("preserve", migration["stableProductIdsContaining6Or66"])
        self.assertEqual(
            "preserve-exact-verified-historical-capability-snapshot",
            migration["validPurchases"],
        )
        self.assertEqual(
            "valid-billing-fact-actionable-reconciliation-no-repurchase",
            migration["unknownScope"],
        )
        self.assertEqual(
            "mutation-counter-not-policy-revision", migration["entitlementVersionUse"]
        )
        self.assertEqual(
            "retain-compatible-authorized-path-until-active-purchases-reconciled",
            migration["legacyAccessContinuity"],
        )
        self.assertEqual(
            "not-migration-or-access-preservation-evidence", migration["tokenExpiry"]
        )

        value = copy.deepcopy(self.value)
        value["directionAuthorization"]["legacyPurchaseCompatibility"]["unknownScope"] = (
            "upgrade-to-all-device"
        )
        self.assert_rejected(value, "direction-legacy-compatibility")

    def test_direction_consumer_adoption_keeps_paused_clients_deferred(self) -> None:
        adoption = self.value["directionAuthorization"]["consumerAdoption"]
        self.assertEqual("IMPLEMENT", adoption["macos"]["decision"])
        self.assertEqual("IMPLEMENT", adoption["android"]["decision"])
        self.assertEqual("DEFERRED", adoption["windows"]["decision"])
        self.assertEqual("DEFERRED", adoption["harmonyos"]["decision"])
        self.assertEqual("DEFERRED", adoption["ipados"]["decision"])
        self.assertEqual("DEFERRED", adoption["linux"]["decision"])
        value = copy.deepcopy(self.value)
        value["directionAuthorization"]["consumerAdoption"]["ipados"]["decision"] = "IMPLEMENT"
        self.assert_rejected(value, "direction-consumer-adoption")

    def test_current_direct_slice_cannot_claim_deferred_delivery(self) -> None:
        current = self.value["directionAuthorization"]["currentReleaseSlice"]
        self.assertEqual(["macos", "android"], current["activeConsumers"])
        self.assertEqual("PREPARATION_ONLY", current["status"])
        self.assertEqual([], current["productionEligibleDirections"])
        self.assertEqual(["android->macos"], current["internalEvidenceNotReleaseEligible"])

        value = copy.deepcopy(self.value)
        value["directionAuthorization"]["currentReleaseSlice"]["activeConsumers"].append(
            "windows"
        )
        self.assert_rejected(value, "direction-current-release-slice")

        value = copy.deepcopy(self.value)
        value["directionAuthorization"]["currentReleaseSlice"]["fullFourPlatformClaim"] = (
            "allowed"
        )
        self.assert_rejected(value, "direction-current-release-slice")

    def test_approved_license_v2_revision_cannot_be_claimed_as_selected_or_wired(self) -> None:
        producer = self.value["directionAuthorization"]["producerCompatibility"]
        self.assertEqual("REVISION_REQUESTED_NOT_SELECTED", producer["status"])
        self.assertEqual("APPROVED_FOR_IMPLEMENTATION", producer["approvalStatus"])
        self.assertEqual("SC-LICENSE-v2", producer["licenseContract"])
        self.assertEqual("1.3.0", producer["sdkNegotiationFloor"])
        self.assertEqual(
            [
                "iss", "sub", "aud", "cnf", "grant", "entitled_cap", "cap",
                "unavailable_cap", "policy_rev", "availability_rev", "iat", "exp",
                "grace_until", "ver", "jti",
            ],
            producer["signedCapabilityClaims"],
        )
        self.assertIn("production", producer["notWired"])

        value = copy.deepcopy(self.value)
        value["directionAuthorization"]["producerCompatibility"]["status"] = "DEPLOYED"
        self.assert_rejected(value, "direction-producer-compatibility")

    def test_rejects_monthly_or_yearly_mapping_fields(self) -> None:
        for key, period in (("billingPeriod", "month"), ("renewalPeriod", "year")):
            with self.subTest(key=key):
                value = copy.deepcopy(self.value)
                value["offerings"][0][key] = period
                self.assert_rejected(value, "offering-keys:supporter-6")

    def test_rejects_commercial_type_drift(self) -> None:
        value = copy.deepcopy(self.value)
        value["offerings"][2]["commercialType"] = "one-time-digital-entitlement"
        self.assert_rejected(value, "commercial-type:custom-request-666")

    def test_rejects_custom_service_runtime_grant(self) -> None:
        value = copy.deepcopy(self.value)
        value["offerings"][2]["runtimeGrant"] = "custom"
        self.assert_rejected(value, "grant:custom-request-666")

    def test_rejects_custom_service_store_sku(self) -> None:
        value = copy.deepcopy(self.value)
        value["plannedStoreProducts"][0]["supporterProductId"] = "product-666"
        self.assert_rejected(value, "custom-service-store-product")

    def test_price_status_and_both_observation_digests_are_atomic(self) -> None:
        verified_without_evidence = copy.deepcopy(self.value)
        verified_without_evidence["plannedStoreProducts"][0]["pricePointStatus"] = "VERIFIED"
        self.assert_rejected(verified_without_evidence, "verified-price-observation")

        evidence_without_verified = copy.deepcopy(self.value)
        product = evidence_without_verified["plannedStoreProducts"][0]
        product["supporterPriceObservationSha256"] = "a" * 64
        product["allDevicePriceObservationSha256"] = "b" * 64
        self.assert_rejected(evidence_without_verified, "unverified-price-observation")

        verified = copy.deepcopy(self.value)
        product = verified["plannedStoreProducts"][0]
        product["pricePointStatus"] = "VERIFIED"
        product["supporterPriceObservationSha256"] = "a" * 64
        product["allDevicePriceObservationSha256"] = "b" * 64
        MODULE.validate_contract(verified)

    def test_rejects_missing_license_application_path(self) -> None:
        value = copy.deepcopy(self.value)
        paths = value["license"]["serviceImplementation"]["implementationPaths"]
        paths.remove("services/licensing/src/api.rs")
        self.assert_rejected(value, "service-paths-incomplete")

    def test_rejects_missing_authenticated_principal_composition(self) -> None:
        value = copy.deepcopy(self.value)
        implemented = value["license"]["serviceImplementation"]["implemented"]
        implemented.remove("authenticated-principal enrollment and grant-refresh composition")
        self.assert_rejected(value, "service-capabilities-incomplete")

        value = copy.deepcopy(self.value)
        implemented = value["license"]["serviceImplementation"]["implemented"]
        implemented.remove(
            "AppGallery ES256 PurchaseOrderPayload verification with exact pinned Huawei root x5c chain leaf OID signed developer-payload price state and revocation mapping"
        )
        self.assert_rejected(value, "service-capabilities-incomplete")

        value = copy.deepcopy(self.value)
        implemented = value["license"]["serviceImplementation"]["implemented"]
        implemented.remove(
            "fixed AppGallery China HTTPS order query with no redirects ES256 JWT exact-body digest authentication and bounded response parsing"
        )
        self.assert_rejected(value, "service-capabilities-incomplete")

        value = copy.deepcopy(self.value)
        implemented = value["license"]["serviceImplementation"]["implemented"]
        implemented.remove(
            "AppGallery v3 ES256 x5c notification verification producing deterministic order-refresh triggers without direct ledger authority"
        )
        self.assert_rejected(value, "service-capabilities-incomplete")

        value = copy.deepcopy(self.value)
        implemented = value["license"]["serviceImplementation"]["implemented"]
        implemented.remove(
            "owner-only nofollow SQLite AES-256-GCM AppGallery notification queue with active-key and historical-key-ID rotation request-digest idempotency lease recovery backoff dead-letter and completed tombstones"
        )
        self.assert_rejected(value, "service-capabilities-incomplete")

        value = copy.deepcopy(self.value)
        implemented = value["license"]["serviceImplementation"]["implemented"]
        implemented.remove(
            "AppGallery notification worker re-queries latest signed order resolves signed developer-payload through server account authority applies only Store-admitted events and classifies retry versus dead-letter"
        )
        self.assert_rejected(value, "service-capabilities-incomplete")

        value = copy.deepcopy(self.value)
        implemented = value["license"]["serviceImplementation"]["implemented"]
        implemented.remove(
            "fixed public AppGallery notification Router returns empty 200 only after ES256 x5c verification and durable enqueue with strict MIME body concurrency and security headers"
        )
        self.assert_rejected(value, "service-capabilities-incomplete")

    def test_rejects_missing_ipados_storekit_source_or_lock_boundary(self) -> None:
        value = copy.deepcopy(self.value)
        paths = value["platformAdoption"]["ipados"]["implementationPaths"]
        paths.remove("ipados/Sources/SuperconnectIPadAdapter/IPadStoreKit2Effect.swift")
        self.assert_rejected(value, "ipados-storekit-paths-incomplete")

        value = copy.deepcopy(self.value)
        implemented = value["platformAdoption"]["ipados"]["implemented"]
        implemented.remove(
            "Store verification remains locked until a separately signed device-bound grant refresh"
        )
        self.assert_rejected(value, "ipados-storekit-capabilities-incomplete")

        value = copy.deepcopy(self.value)
        implemented = value["platformAdoption"]["ipados"]["implemented"]
        implemented.remove(
            "invalid token, wrong device, refund or refresh failure removes the cached grant and locks casting"
        )
        self.assert_rejected(value, "ipados-storekit-capabilities-incomplete")

    def test_rejects_missing_harmony_appgallery_source_or_lock_boundary(self) -> None:
        value = copy.deepcopy(self.value)
        paths = value["platformAdoption"]["harmonyos"]["implementationPaths"]
        paths.remove(
            "harmony/entry/src/main/ets/commercial/AppGalleryPurchaseCoordinator.ets"
        )
        self.assert_rejected(value, "harmony-appgallery-paths-incomplete")

        value = copy.deepcopy(self.value)
        implemented = value["platformAdoption"]["harmonyos"]["implemented"]
        implemented.remove(
            "Store verification completes AppGallery delivery before requesting a separate signed device grant"
        )
        self.assert_rejected(value, "harmony-appgallery-capabilities-incomplete")

    def test_rejects_missing_android_email_activation_source_or_lock_boundary(self) -> None:
        value = copy.deepcopy(self.value)
        paths = value["platformAdoption"]["android"]["implementationPaths"]
        paths.remove(
            "android/app/src/main/kotlin/com/superconnect/receiver/CommercialActivationStateOwner.kt"
        )
        self.assert_rejected(value, "android-email-activation-paths-incomplete")

        value = copy.deepcopy(self.value)
        implemented = value["platformAdoption"]["android"]["implemented"]
        implemented.remove(
            "AppGallery and approved-direct purchase references remain non-authoritative until server verification and signed grant"
        )
        self.assert_rejected(value, "android-email-activation-capabilities-incomplete")

    def test_rejects_missing_windows_email_activation_source_or_lock_boundary(self) -> None:
        value = copy.deepcopy(self.value)
        paths = value["platformAdoption"]["windows"]["implementationPaths"]
        paths.remove("windows/src/commercial/email_activation.cpp")
        self.assert_rejected(value, "windows-email-activation-paths-incomplete")

        value = copy.deepcopy(self.value)
        implemented = value["platformAdoption"]["windows"]["implemented"]
        implemented.remove(
            "approved direct checkout account session remains non-authoritative until payment verification device proof and signed grant"
        )
        self.assert_rejected(value, "windows-email-activation-capabilities-incomplete")

    def test_rejects_missing_release_manifest_v3_authority(self) -> None:
        value = copy.deepcopy(self.value)
        value["releaseManifest"]["version"] = 2
        self.assert_rejected(value, "release-version")

    def test_rejects_666_release_manifest_capability(self) -> None:
        value = copy.deepcopy(self.value)
        implemented = value["releaseManifest"]["implemented"]
        implemented.remove("custom-request-666 exclusion from runtime release manifests")
        self.assert_rejected(value, "release-capabilities-incomplete")

    def test_rejects_commercial_authority_in_core(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "core").mkdir()
            (root / "proto").mkdir()
            (root / "core" / "bad.rs").write_text("const PRICE: &str = \"CNY\";", encoding="utf-8")
            with self.assertRaisesRegex(MODULE.ContractError, "commercial-authority-in-portable-core"):
                MODULE.scan_core_boundary(root)


if __name__ == "__main__":
    unittest.main()
