#!/usr/bin/env python3
"""Fail-closed fixtures for the single-standard-product release manifest."""

import copy
import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from release_manifest import ReleaseManifestError  # noqa: E402
from release_manifest_v2 import (  # noqa: E402
    create_manifest,
    load_and_validate_manifest,
    manifest_sha256,
)


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n", encoding="utf-8")


class ReleaseManifestV2Tests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-release-manifest-v2-")
        self.root = Path(self.temporary.name)
        self.artifacts = self.root / "artifacts"
        self.artifacts.mkdir()
        for name in (
            "android-standard",
            "mac-standard",
            "mac-standard-copy",
            "harmony-standard",
            "ipad-standard",
        ):
            (self.artifacts / (name + ".bin")).write_bytes((name + "\n").encode())
        self.draft = {
            "release": {
                "id": "fixture-standard-1",
                "gitSha": "2" * 40,
                "dirty": False,
                "createdAtUtc": "2026-08-16T00:00:00Z",
                "version": "1.0.0",
                "build": "1",
            },
            "commercial": {
                "edition": "standard",
                "storefront": "appgallery",
                "salesModel": "paid-download",
                "currency": "CNY",
                "priceMinor": 600,
                "listingId": "superconnect-cn-standard",
            },
            "compatibility": {
                "companionCompatibilityId": "sc-core1-frame1-auth1-record1-cap1",
                "coreAbi": 1,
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
        self.manifest_path = self.root / "release-manifest-v2.json"

    def tearDown(self):
        self.temporary.cleanup()

    def artifact(self, name, platform, bundle_id, roles):
        marker_platform = {
            "android": "android",
            "macos": "mac",
            "harmonyos": "harmony",
            "ipados": "ipados",
        }[platform]
        scheme = {
            "android": "android-apk",
            "macos": "codesign",
            "harmonyos": "harmony-profile",
            "ipados": "codesign",
        }[platform]
        return {
            "name": name,
            "file": "artifacts/" + name + ".bin",
            "platform": platform,
            "roles": roles,
            "edition": "standard",
            "bundleId": bundle_id,
            "version": "1.0.0",
            "build": "1",
            "capabilities": ["authenticated-records", "tcp"],
            "productMarkers": ["sc_%s_standard_composition_v1" % marker_platform],
            "signing": {
                "scheme": scheme,
                "certificateSha256": "a" * 64,
                "verified": True,
            },
        }

    def create(self, draft=None):
        write_json(self.draft_path, self.draft if draft is None else draft)
        create_manifest(self.draft_path, self.manifest_path)
        return load_and_validate_manifest(self.manifest_path)

    def assert_rejected(self, draft, code):
        write_json(self.draft_path, draft)
        with self.assertRaises(ReleaseManifestError) as raised:
            create_manifest(self.draft_path, self.manifest_path)
        self.assertEqual(code, raised.exception.code)

    def test_schema_and_manifest_fix_one_paid_standard_product(self):
        schema = json.loads(
            (ROOT / "qa/contracts/release-manifest-v2.schema.json").read_text(encoding="utf-8")
        )
        self.assertEqual("Superconnect paid standard release manifest v2", schema["title"])
        self.assertIn("app-store", schema["properties"]["commercial"]["properties"]
                      ["storefront"]["enum"])
        self.assertIn("ipados", schema["$defs"]["artifact"]["properties"]["platform"]["enum"])
        manifest = self.create()
        self.assertEqual(2, manifest["contract"]["version"])
        self.assertEqual(600, manifest["commercial"]["priceMinor"])
        self.assertEqual(["standard", "standard"], [a["edition"] for a in manifest["artifacts"]])
        self.assertEqual(
            hashlib.sha256(self.manifest_path.read_bytes()).hexdigest(),
            manifest_sha256(self.manifest_path),
        )

    def test_manifest_rehashes_final_artifact_bytes(self):
        self.create()
        (self.artifacts / "harmony-standard.bin").write_bytes(b"tampered\n")
        with self.assertRaises(ReleaseManifestError) as raised:
            load_and_validate_manifest(self.manifest_path)
        self.assertEqual("artifact-hash", raised.exception.code)

    def test_app_store_manifest_accepts_only_ipados_standard_receiver(self):
        draft = copy.deepcopy(self.draft)
        draft["commercial"]["storefront"] = "app-store"
        draft["commercial"]["listingId"] = "superconnect-ipados-cn"
        draft["artifacts"][1] = self.artifact(
            "ipad-standard", "ipados", "com.superconnect.ipad", ["receiver"]
        )
        manifest = self.create(draft)
        self.assertEqual("app-store", manifest["commercial"]["storefront"])
        self.assertEqual(["ipados", "macos"], [item["platform"] for item in manifest["artifacts"]])

        wrong_store = copy.deepcopy(draft)
        wrong_store["commercial"]["storefront"] = "appgallery"
        self.assert_rejected(wrong_store, "storefront-platform")

    def test_appgallery_requires_exactly_one_paid_receiver_platform(self):
        both_paid_platforms = copy.deepcopy(self.draft)
        both_paid_platforms["artifacts"].append(
            self.artifact(
                "android-standard", "android", "com.superconnect.android", ["receiver"]
            )
        )
        self.assert_rejected(both_paid_platforms, "storefront-platform")

    def test_appgallery_accepts_android_as_the_single_paid_receiver_platform(self):
        draft = copy.deepcopy(self.draft)
        draft["artifacts"][1] = self.artifact(
            "android-standard", "android", "com.superconnect.android", ["receiver"]
        )
        manifest = self.create(draft)
        self.assertEqual("appgallery", manifest["commercial"]["storefront"])
        self.assertEqual(
            ["android", "macos"], [item["platform"] for item in manifest["artifacts"]]
        )

    def test_legacy_editions_and_wrong_standard_markers_fail_closed(self):
        legacy = copy.deepcopy(self.draft)
        legacy["artifacts"][0]["edition"] = "free"
        self.assert_rejected(legacy, "edition")
        marker = copy.deepcopy(self.draft)
        marker["artifacts"][1]["productMarkers"] = ["sc_harmony_vip_composition_v1"]
        self.assert_rejected(marker, "product-marker")

    def test_price_storefront_and_encrypted_record_contract_are_fixed(self):
        for field, value, code in (
            ("priceMinor", 500, "commercial"),
            ("salesModel", "iap", "commercial"),
            ("storefront", "local", "commercial"),
        ):
            draft = copy.deepcopy(self.draft)
            draft["commercial"][field] = value
            self.assert_rejected(draft, code)
        no_record = copy.deepcopy(self.draft)
        del no_record["compatibility"]["protocol"]["record"]
        self.assert_rejected(no_record, "missing-field")
        plaintext = copy.deepcopy(self.draft)
        plaintext["compatibility"]["protocol"]["record"] = "plaintext"
        self.assert_rejected(plaintext, "protocol-version")

    def test_signing_is_verified_and_platform_specific(self):
        unsigned = copy.deepcopy(self.draft)
        unsigned["artifacts"][0]["signing"]["verified"] = False
        self.assert_rejected(unsigned, "signature")
        wrong_scheme = copy.deepcopy(self.draft)
        wrong_scheme["artifacts"][1]["signing"]["scheme"] = "codesign"
        self.assert_rejected(wrong_scheme, "signature-scheme")
        bad_digest = copy.deepcopy(self.draft)
        bad_digest["artifacts"][1]["signing"]["certificateSha256"] = "a" * 63
        self.assert_rejected(bad_digest, "signature")

    def test_release_set_requires_one_artifact_per_platform_and_both_roles(self):
        duplicate = copy.deepcopy(self.draft)
        duplicate["artifacts"].append(copy.deepcopy(duplicate["artifacts"][0]))
        duplicate["artifacts"][-1]["name"] = "mac-standard-copy"
        duplicate["artifacts"][-1]["file"] = "artifacts/mac-standard-copy.bin"
        self.assert_rejected(duplicate, "platform-product")
        one_platform = copy.deepcopy(self.draft)
        one_platform["artifacts"] = one_platform["artifacts"][:1]
        self.assert_rejected(one_platform, "platform-set")
        no_receiver = copy.deepcopy(self.draft)
        no_receiver["artifacts"][1]["roles"] = ["sender"]
        self.assert_rejected(no_receiver, "companion-role")


if __name__ == "__main__":
    unittest.main()
