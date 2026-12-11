#!/usr/bin/env python3
"""Identity and cross-grant invariants for typed storefront evidence v3."""

from __future__ import annotations

import copy
import dataclasses
import json
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "tools"))

from storefront_evidence import (  # noqa: E402
    StorefrontEvidenceError,
    require_common_mac_companion,
    validate_dossier,
    validate_ready_identity,
)
from storefront_readiness import (  # noqa: E402
    StorefrontReadinessError,
    expected_identity,
    require_common_target,
    required_categories,
    validate_grant_dossier,
)
from tools.tests.test_storefront_evidence import EvidenceFixture  # noqa: E402


def unique_json_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise AssertionError("duplicate schema key: " + key)
        result[key] = value
    return result


class StorefrontEvidenceIdentityTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-store-evidence-identity-")
        self.addCleanup(self.temporary.cleanup)
        self.fixture = EvidenceFixture(Path(self.temporary.name))

    def policy_item(self) -> dict:
        return {
            "id": "appgallery-harmony",
            "platform": "harmonyos",
            "packageId": "com.superconnect.pad",
            "publisherId": None,
            "storePackageId": None,
            "listingId": "harmony-paid-cn",
            "productIds": {
                "supporter6": "com.superconnect.commercial.supporter6.v1",
                "allDevice66": "com.superconnect.commercial.all-device66.v1",
            },
        }

    def policy_categories(self) -> set[str]:
        return {
            "merchant-agreement",
            "supporter-purchase-restore-refund-revoke",
            "all-device-direction-evidence",
            "all-device-purchase-restore-refund-revoke",
            "install-and-upgrade",
        }

    def binding(self):
        self.fixture.save()
        return validate_dossier(
            self.fixture.dossier_path.name,
            self.fixture.root,
            self.fixture.identity,
            self.fixture.required,
            expected_storefront="appgallery",
            commercial_authority=self.fixture.authority,
        )

    def assert_rejected(self, code: str) -> None:
        with self.assertRaises(StorefrontEvidenceError) as raised:
            self.binding()
        self.assertIn(code, raised.exception.code)

    def test_all_paid_listings_must_share_one_mac_companion(self) -> None:
        first = self.binding()
        same = copy.deepcopy(first)
        require_common_mac_companion([first, same], expected_count=2)
        different = dataclasses.replace(
            first,
            mac_companion=dataclasses.replace(
                first.mac_companion, signer_sha256="f" * 64
            ),
        )
        with self.assertRaises(StorefrontEvidenceError) as raised:
            require_common_mac_companion([first, different], expected_count=2)
        self.assertIn("mac-companion-binding", raised.exception.code)

    def test_windows_ready_identity_requires_package_publisher_and_store_ids(self) -> None:
        identity = copy.deepcopy(self.fixture.identity)
        identity["platform"] = "windows"
        identity["storefront"] = "microsoft-store"
        identity["productId"] = "superconnect-supporter-6-v1"
        for field in ("packageId", "publisherId", "storeProductId"):
            with self.subTest(field=field):
                candidate = copy.deepcopy(identity)
                candidate["packageIdentity"][field] = None
                with self.assertRaises(StorefrontEvidenceError) as raised:
                    validate_ready_identity(candidate)
                self.assertIn("windows-package-identity", raised.exception.code)
        identity["packageIdentity"] = {
            "packageId": "Superconnect.Standard",
            "publisherId": "CN=Publisher",
            "storeProductId": "9NTESTPRODUCT",
        }
        validate_ready_identity(identity)

    def test_schema_exposes_canonical_receipt_and_transaction_contract(self) -> None:
        schema = json.loads(
            (ROOT / "qa/contracts/storefront-evidence-v3.schema.json").read_text(
                encoding="utf-8"
            ),
            object_pairs_hook=unique_json_object,
        )
        self.assertEqual("Superconnect typed storefront evidence v3", schema["title"])
        required = set(schema["$defs"]["receipt"]["required"])
        self.assertTrue({
            "kind", "platform", "listingId", "packageIdentity", "sourceSha",
            "releaseManifestSha256", "artifactSha256", "signerSha256",
            "observedAtUtc", "producer", "rawLogs", "result",
        }.issubset(required))
        self.assertIn("externalAttestation", schema["$defs"])
        self.assertIn("allOf", schema["$defs"]["receipt"])

    def test_release_manifest_and_store_returned_receipts_must_cross_bind(self) -> None:
        returned = self.fixture.receipt("store-returned-artifact")
        returned["artifactSha256"] = "e" * 64
        self.fixture.refresh_attestation("store-returned-artifact")
        self.assert_rejected("receipt-binding")

    def test_malformed_path_and_authority_types_reject_without_crashing(self) -> None:
        self.fixture.receipt("merchant-agreement")["rawLogs"][0]["path"] = []
        self.assert_rejected("path")
        self.fixture.dossier = self.fixture.make_dossier()
        self.fixture.receipt("merchant-agreement")["producer"]["type"] = []
        self.assert_rejected("authority")

    def test_ordinary_tool_cannot_self_attest_merchant_or_store_returned_evidence(self) -> None:
        for kind in ("merchant-agreement", "store-returned-artifact"):
            with self.subTest(kind=kind):
                original = copy.deepcopy(self.fixture.dossier)
                producer = self.fixture.receipt(kind)["producer"]
                producer.clear()
                producer.update({
                    "type": "tool",
                    "name": "self-reporter",
                    "version": "1.0",
                    "attestationId": "self-report",
                    "attestationSha256": self.fixture.receipt(kind)["rawLogs"][0]["sha256"],
                })
                self.assert_rejected("authority")
                self.fixture.dossier = original

    def test_grant_identities_are_distinct_one_time_products(self) -> None:
        supporter = expected_identity(
            self.policy_item(), "supporter", self.fixture.authority
        )
        all_device = expected_identity(
            self.policy_item(), "all-device", self.fixture.authority
        )
        self.assertEqual(
            ("supporter-6", "supporter", 2800, "b" * 64),
            (
                supporter["offerId"], supporter["grant"],
                supporter["priceMinor"], supporter["priceObservationSha256"],
            ),
        )
        self.assertEqual(
            ("all-device-66", "all-device", 6800, "c" * 64),
            (
                all_device["offerId"], all_device["grant"],
                all_device["priceMinor"], all_device["priceObservationSha256"],
            ),
        )
        self.assertNotEqual(supporter["id"], all_device["id"])
        self.assertEqual("one-time-digital-grant", supporter["salesModel"])
        self.assertEqual("one-time-digital-grant", all_device["salesModel"])

    def test_historical_receipt_amounts_remain_readable_but_not_current_identity(self) -> None:
        for grant, historical in (("supporter", 600), ("all-device", 6600)):
            with self.subTest(grant=grant):
                current = expected_identity(self.policy_item(), grant, self.fixture.authority)
                old = copy.deepcopy(current)
                old["priceMinor"] = historical
                self.assertEqual(historical, validate_ready_identity(old)["priceMinor"])
                self.assertNotEqual(current, old)
        self.fixture.dossier["identity"]["priceMinor"] = 600
        self.assert_rejected("dossier-identity")

    def test_unverified_price_or_product_drift_fails_closed(self) -> None:
        authority = copy.deepcopy(self.fixture.authority)
        authority["plannedStoreProducts"][0]["pricePointStatus"] = "UNVERIFIED"
        with self.assertRaises(StorefrontReadinessError) as raised:
            expected_identity(self.policy_item(), "supporter", authority)
        self.assertEqual("price-point-unverified", raised.exception.code)

        item = self.policy_item()
        item["productIds"]["supporter6"] = "nearby-product"
        with self.assertRaises(StorefrontReadinessError) as raised:
            expected_identity(item, "supporter", self.fixture.authority)
        self.assertEqual("product-authority", raised.exception.code)

    def test_each_grant_requires_its_own_purchase_lifecycle(self) -> None:
        supporter = required_categories(self.policy_categories(), "supporter")
        all_device = required_categories(self.policy_categories(), "all-device")
        for required in (
            "paid-test-purchase", "paid-test-restore", "paid-test-refund",
            "paid-test-revoke", "paid-test-install", "paid-test-upgrade",
        ):
            self.assertIn(required, supporter)
            self.assertIn(required, all_device)
        self.assertNotIn("all-device-direction-evidence", supporter)
        self.assertIn("all-device-direction-evidence", all_device)
        self.assertFalse(supporter & {
            "supporter-purchase-restore-refund-revoke",
            "all-device-purchase-restore-refund-revoke",
            "install-and-upgrade",
        })

    def test_supporter_and_all_device_dossiers_bind_same_artifacts(self) -> None:
        supporter = validate_grant_dossier(
            self.policy_item(), "supporter", self.fixture.dossier_path.name,
            self.fixture.root, self.policy_categories(), self.fixture.authority,
        )
        all_fixture = EvidenceFixture(self.fixture.root / "all-device", "all-device")
        all_device = validate_grant_dossier(
            self.policy_item(), "all-device", all_fixture.dossier_path.name,
            all_fixture.root, self.policy_categories(), all_fixture.authority,
        )
        require_common_target([supporter, all_device])
        require_common_mac_companion([supporter, all_device], expected_count=2)
        changed = dataclasses.replace(
            all_device,
            target=dataclasses.replace(all_device.target, artifact_sha256="e" * 64),
        )
        with self.assertRaises(StorefrontReadinessError) as raised:
            require_common_target([supporter, changed])
        self.assertEqual("target-artifact-binding", raised.exception.code)


if __name__ == "__main__":
    unittest.main()
