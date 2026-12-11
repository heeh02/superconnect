#!/usr/bin/env python3
"""Fail-closed fixtures for the one-time commercial release manifest v3."""

from __future__ import annotations

import copy
import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path

from jsonschema import Draft202012Validator, ValidationError


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from release_manifest import ReleaseManifestError, manifest_sha256  # noqa: E402
from release_manifest_v3 import (  # noqa: E402
    create_manifest,
    load_and_validate_manifest,
)
from release_core_abi import expected_core_abis  # noqa: E402


def write_json(path: Path, value: object) -> None:
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n", encoding="utf-8")


class ReleaseManifestV3Tests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-release-manifest-v3-")
        self.root = Path(self.temporary.name)
        self.artifacts = self.root / "artifacts"
        self.artifacts.mkdir()
        self.inspections = self.root / "inspections"
        self.inspections.mkdir()
        for name in ("mac-standard", "harmony-standard", "android-standard", "ipad-standard"):
            (self.artifacts / (name + ".bin")).write_bytes((name + "\n").encode())
            (self.inspections / (name + ".json")).write_bytes((name + " inspection\n").encode())
        self.authority = json.loads(
            (ROOT / "architecture/commercial-offerings-v1.json").read_text(encoding="utf-8")
        )
        for product in self.authority["plannedStoreProducts"]:
            product["pricePointStatus"] = "VERIFIED"
            product["supporterPriceObservationSha256"] = "b" * 64
            product["allDevicePriceObservationSha256"] = "c" * 64
        self.draft = {
            "release": {
                "id": "fixture-standard-1",
                "gitSha": "2" * 40,
                "dirty": False,
                "createdAtUtc": "2026-08-27T00:00:00Z",
                "version": "1.0.0",
                "build": "1",
            },
            "commercial": {
                "contractId": "SC-COMMERCIAL-OFFERINGS-v1",
                "edition": "standard",
                "storefront": "appgallery",
                "platform": "harmonyos",
                "offerId": "supporter-6",
                "grant": "supporter",
                "salesModel": "one-time-digital-grant",
                "currency": "CNY",
                "priceMinor": 2800,
                "priceObservationSha256": "b" * 64,
                "productId": "com.superconnect.commercial.supporter6.v1",
                "listingId": "superconnect-cn-harmony",
            },
            "compatibility": {
                "companionCompatibilityId": "sc-core1-frame1-auth1-record1-cap1",
                "coreAbi": 1,
                "secureConnection": "SC-SECURE-CONNECTION-v1",
                "protocol": {
                    "frame": 1,
                    "auth": "SC-AUTH-v1",
                    "record": "SC-RECORD-v1",
                    "capability": 1,
                },
            },
            "artifacts": [
                self.artifact("mac-standard", "macos", "com.superconnect.mac", ["sender"]),
                self.artifact(
                    "harmony-standard", "harmonyos", "com.superconnect.pad", ["receiver"]
                ),
            ],
        }
        self.draft_path = self.root / "draft.json"
        self.manifest_path = self.root / "release-manifest-v3.json"

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def artifact(self, name: str, platform: str, bundle: str, roles: list[str]) -> dict:
        marker = {
            "macos": "sc_mac_standard_composition_v1",
            "harmonyos": "sc_harmony_standard_composition_v1",
            "android": "sc_android_standard_composition_v1",
            "ipados": "sc_ipados_standard_composition_v1",
        }[platform]
        scheme = {
            "macos": "codesign",
            "harmonyos": "harmony-profile",
            "android": "android-apk",
            "ipados": "codesign",
        }[platform]
        core_identities = expected_core_abis(platform)
        receipt = self.inspections / (name + ".json")
        return {
            "name": name,
            "file": "artifacts/" + name + ".bin",
            "platform": platform,
            "roles": roles,
            "edition": "standard",
            "bundleId": bundle,
            "version": "1.0.0",
            "build": "1",
            "releaseBuild": "1",
            "capabilities": ["authenticated-records", "tcp"],
            "productMarkers": [marker],
            "coreAbis": [
                {"target": target, "variant": "full", "identity": identity}
                for target, identity in core_identities.items()
            ],
            "signing": {
                "scheme": scheme,
                "certificateSha256": "a" * 64,
                "inspectionReceipt": "inspections/" + name + ".json",
                "inspectionReceiptSha256": hashlib.sha256(receipt.read_bytes()).hexdigest(),
                "verified": True,
            },
        }

    def create(self, draft: dict | None = None) -> dict:
        write_json(self.draft_path, self.draft if draft is None else draft)
        return create_manifest(self.draft_path, self.manifest_path, self.authority)

    def assert_rejected(self, draft: dict, code: str) -> None:
        write_json(self.draft_path, draft)
        with self.assertRaises(ReleaseManifestError) as raised:
            create_manifest(self.draft_path, self.manifest_path, self.authority)
        self.assertEqual(code, raised.exception.code)

    def test_schema_and_supporter_manifest_bind_exact_commercial_identity(self) -> None:
        schema = json.loads(
            (ROOT / "qa/contracts/release-manifest-v3.schema.json").read_text(encoding="utf-8")
        )
        self.assertEqual("Superconnect commercial Standard release manifest v3", schema["title"])
        self.assertNotIn("custom-request-666", json.dumps(schema))
        Draft202012Validator.check_schema(schema)
        manifest = self.create()
        Draft202012Validator(schema).validate(manifest)
        self.assertEqual(3, manifest["contract"]["version"])
        self.assertEqual("supporter", manifest["commercial"]["grant"])
        self.assertEqual("one-time-digital-grant", manifest["commercial"]["salesModel"])
        self.assertEqual("b" * 64, manifest["commercial"]["priceObservationSha256"])
        self.assertEqual(
            hashlib.sha256(self.manifest_path.read_bytes()).hexdigest(),
            manifest_sha256(self.manifest_path),
        )

    def test_all_device_is_a_separate_one_time_product(self) -> None:
        draft = copy.deepcopy(self.draft)
        draft["commercial"].update(
            {
                "offerId": "all-device-66",
                "grant": "all-device",
                "priceMinor": 6800,
                "priceObservationSha256": "c" * 64,
                "productId": "com.superconnect.commercial.all-device66.v1",
            }
        )
        manifest = self.create(draft)
        self.assertEqual("all-device", manifest["commercial"]["grant"])
        self.assertEqual(6800, manifest["commercial"]["priceMinor"])

    def test_schema_preserves_historical_prices_without_crossing_grants(self) -> None:
        schema = json.loads(
            (ROOT / "qa/contracts/release-manifest-v3.schema.json").read_text(encoding="utf-8")
        )
        validator = Draft202012Validator(schema)
        manifest = self.create()
        for grant, offer, product, observation, allowed, rejected in (
            ("supporter", "supporter-6", "supporter6", "b", (600, 2800), (6600, 6800, 66600)),
            ("all-device", "all-device-66", "all-device66", "c", (6600, 6800), (600, 2800, 66600)),
        ):
            document = copy.deepcopy(manifest)
            document["commercial"].update(
                grant=grant, offerId=offer, productId=f"com.superconnect.commercial.{product}.v1",
                priceObservationSha256=observation * 64,
            )
            for price in allowed:
                with self.subTest(grant=grant, readablePrice=price):
                    document["commercial"]["priceMinor"] = price
                    validator.validate(document)
            for price in rejected:
                with self.subTest(grant=grant, rejectedPrice=price):
                    document["commercial"]["priceMinor"] = price
                    with self.assertRaises(ValidationError):
                        validator.validate(document)

    def test_current_release_authority_rejects_historical_prices(self) -> None:
        for grant, offer, product, observation, price in (
            ("supporter", "supporter-6", "supporter6", "b", 600),
            ("all-device", "all-device-66", "all-device66", "c", 6600),
        ):
            with self.subTest(grant=grant, historicalPrice=price):
                draft = copy.deepcopy(self.draft)
                draft["commercial"].update(
                    grant=grant, offerId=offer, productId=f"com.superconnect.commercial.{product}.v1",
                    priceObservationSha256=observation * 64, priceMinor=price,
                )
                self.assert_rejected(draft, "commercial-offer")

    def test_periodic_consumable_and_custom_service_fields_fail_closed(self) -> None:
        for field, value in (
            ("billingPeriod", "month"),
            ("renewalPeriod", "year"),
            ("consumable", True),
        ):
            with self.subTest(field=field):
                draft = copy.deepcopy(self.draft)
                draft["commercial"][field] = value
                self.assert_rejected(draft, "unknown-field")
        custom = copy.deepcopy(self.draft)
        custom["commercial"].update(
            {"offerId": "custom-request-666", "grant": "custom", "priceMinor": 66600}
        )
        self.assert_rejected(custom, "commercial")

    def test_grant_offer_price_and_product_id_cannot_be_relabelled(self) -> None:
        mutations = (
            ("priceMinor", 6800, "commercial-offer"),
            ("offerId", "all-device-66", "commercial-offer"),
            ("productId", "com.superconnect.commercial.all-device66.v1", "store-product-id"),
            ("priceObservationSha256", "d" * 64, "store-price-observation"),
            ("salesModel", "subscription", "commercial"),
        )
        for field, value, code in mutations:
            with self.subTest(field=field):
                draft = copy.deepcopy(self.draft)
                draft["commercial"][field] = value
                self.assert_rejected(draft, code)

    def test_current_unverified_store_price_blocks_real_manifest_creation(self) -> None:
        write_json(self.draft_path, self.draft)
        with self.assertRaises(ReleaseManifestError) as raised:
            create_manifest(self.draft_path, self.manifest_path)
        self.assertEqual("store-price-unverified", raised.exception.code)

    def test_verified_status_without_both_authority_digests_is_rejected(self) -> None:
        authority = copy.deepcopy(self.authority)
        product = next(
            item for item in authority["plannedStoreProducts"]
            if item["platform"] == "harmonyos"
        )
        product["supporterPriceObservationSha256"] = None
        write_json(self.draft_path, self.draft)
        with self.assertRaises(ReleaseManifestError) as raised:
            create_manifest(self.draft_path, self.manifest_path, authority)
        self.assertEqual("store-price-observation", raised.exception.code)

    def test_storefront_platform_and_exact_product_authority_are_bound(self) -> None:
        app_store = copy.deepcopy(self.draft)
        app_store["commercial"].update(
            {
                "storefront": "app-store",
                "platform": "ipados",
                "productId": "com.superconnect.commercial.supporter6.v1",
                "listingId": "superconnect-ipad-cn",
            }
        )
        app_store["artifacts"][1] = self.artifact(
            "ipad-standard", "ipados", "com.superconnect.ipad", ["receiver"]
        )
        manifest = self.create(app_store)
        self.assertEqual("app-store", manifest["commercial"]["storefront"])
        self.manifest_path.unlink()
        wrong = copy.deepcopy(app_store)
        wrong["artifacts"][1] = self.artifact(
            "android-standard", "android", "com.superconnect.receiver", ["receiver"]
        )
        self.assert_rejected(wrong, "storefront-platform")

    def test_artifact_hash_signature_receipt_and_core_abi_are_immutable(self) -> None:
        self.create()
        (self.artifacts / "harmony-standard.bin").write_bytes(b"tampered\n")
        with self.assertRaises(ReleaseManifestError) as raised:
            load_and_validate_manifest(self.manifest_path, commercial_authority=self.authority)
        self.assertEqual("artifact-hash", raised.exception.code)

        self.create_after_reset()
        (self.inspections / "harmony-standard.json").write_bytes(b"tampered inspection\n")
        with self.assertRaises(ReleaseManifestError) as raised:
            load_and_validate_manifest(self.manifest_path, commercial_authority=self.authority)
        self.assertEqual("inspection-receipt-hash", raised.exception.code)

        for mutation, code in (
            (("signing", "inspectionReceiptSha256", "c" * 63), "signature"),
            (("coreAbis", 0, {"target": "x86_64-pc-windows-msvc", "variant": "full", "identity": "1" * 16}), "core-abi-surface"),
            (("coreAbis", 0, {"target": "aarch64-unknown-linux-ohos", "variant": "full", "identity": "1" * 16}), "core-abi-identity"),
        ):
            draft = copy.deepcopy(self.draft)
            owner, key, value = mutation
            draft["artifacts"][1][owner][key] = value
            self.manifest_path.unlink(missing_ok=True)
            self.assert_rejected(draft, code)

    def test_output_is_publish_once(self) -> None:
        self.create()
        original = self.manifest_path.read_bytes()
        with self.assertRaises(ReleaseManifestError) as raised:
            create_manifest(self.draft_path, self.manifest_path, self.authority)
        self.assertEqual("output-exists", raised.exception.code)
        self.assertEqual(original, self.manifest_path.read_bytes())

    def test_platform_binder_can_consume_a_prebound_canonical_mac_base(self) -> None:
        first = self.create()
        rebound_draft = {
            key: first[key]
            for key in ("release", "commercial", "compatibility", "artifacts")
        }
        rebound_path = self.root / "prebound-draft.json"
        rebound_output = self.root / "prebound-release-manifest-v3.json"
        write_json(rebound_path, rebound_draft)
        second = create_manifest(rebound_path, rebound_output, self.authority)
        self.assertEqual(first, second)

    def create_after_reset(self) -> dict:
        self.manifest_path.unlink(missing_ok=True)
        (self.artifacts / "harmony-standard.bin").write_bytes(b"harmony-standard\n")
        return self.create()

    def test_manifest_draft_and_artifact_symlinks_fail_closed(self) -> None:
        artifact_link = self.artifacts / "harmony-link.bin"
        artifact_link.symlink_to(self.artifacts / "harmony-standard.bin")
        draft = copy.deepcopy(self.draft)
        draft["artifacts"][1]["file"] = "artifacts/harmony-link.bin"
        self.assert_rejected(draft, "artifact-symlink")

        write_json(self.draft_path, self.draft)
        draft_link = self.root / "draft-link.json"
        draft_link.symlink_to(self.draft_path)
        with self.assertRaises(ReleaseManifestError) as raised:
            create_manifest(draft_link, self.manifest_path, self.authority)
        self.assertEqual("draft-symlink", raised.exception.code)

        self.create()
        manifest_link = self.root / "manifest-link.json"
        manifest_link.symlink_to(self.manifest_path)
        with self.assertRaises(ReleaseManifestError) as raised:
            load_and_validate_manifest(manifest_link, commercial_authority=self.authority)
        self.assertEqual("manifest-symlink", raised.exception.code)


if __name__ == "__main__":
    unittest.main()
