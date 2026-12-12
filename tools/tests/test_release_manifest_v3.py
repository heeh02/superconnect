#!/usr/bin/env python3
"""Fail-closed fixtures for the signed release manifest v3."""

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
        self.draft = {
            "release": {
                "id": "fixture-standard-1",
                "gitSha": "2" * 40,
                "dirty": False,
                "createdAtUtc": "2026-08-27T00:00:00Z",
                "version": "1.0.0",
                "build": "1",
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
        return create_manifest(self.draft_path, self.manifest_path)

    def assert_rejected(self, draft: dict, code: str) -> None:
        write_json(self.draft_path, draft)
        with self.assertRaises(ReleaseManifestError) as raised:
            create_manifest(self.draft_path, self.manifest_path)
        self.assertEqual(code, raised.exception.code)

    def test_schema_and_signed_artifact_identity(self) -> None:
        schema = json.loads(
            (ROOT / "qa/contracts/release-manifest-v3.schema.json").read_text(encoding="utf-8")
        )
        self.assertEqual("Superconnect Standard release manifest v3", schema["title"])
        Draft202012Validator.check_schema(schema)
        manifest = self.create()
        Draft202012Validator(schema).validate(manifest)
        self.assertEqual(3, manifest["contract"]["version"])
        self.assertEqual({"macos", "harmonyos"}, {a["platform"] for a in manifest["artifacts"]})
        self.assertEqual(
            hashlib.sha256(self.manifest_path.read_bytes()).hexdigest(),
            manifest_sha256(self.manifest_path),
        )

    def test_extra_top_level_data_rejected(self) -> None:
        draft = copy.deepcopy(self.draft)
        draft["extra"] = {}
        with self.assertRaises(ReleaseManifestError):
            self.create(draft)

    def test_second_receiver_rejected(self) -> None:
        draft = copy.deepcopy(self.draft)
        draft["artifacts"].append(self.artifact(
            "ipad-standard", "ipados", "com.superconnect.ipad", ["receiver"]
        ))
        self.assert_rejected(draft, "storefront-platform")

    def test_artifact_hash_signature_receipt_and_core_abi_are_immutable(self) -> None:
        self.create()
        (self.artifacts / "harmony-standard.bin").write_bytes(b"tampered\n")
        with self.assertRaises(ReleaseManifestError) as raised:
            load_and_validate_manifest(self.manifest_path)
        self.assertEqual("artifact-hash", raised.exception.code)

        self.create_after_reset()
        (self.inspections / "harmony-standard.json").write_bytes(b"tampered inspection\n")
        with self.assertRaises(ReleaseManifestError) as raised:
            load_and_validate_manifest(self.manifest_path)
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
            create_manifest(self.draft_path, self.manifest_path)
        self.assertEqual("output-exists", raised.exception.code)
        self.assertEqual(original, self.manifest_path.read_bytes())

    def test_platform_binder_can_consume_a_prebound_canonical_mac_base(self) -> None:
        first = self.create()
        rebound_draft = {
            key: first[key]
            for key in ("release", "compatibility", "artifacts")
        }
        rebound_path = self.root / "prebound-draft.json"
        rebound_output = self.root / "prebound-release-manifest-v3.json"
        write_json(rebound_path, rebound_draft)
        second = create_manifest(rebound_path, rebound_output)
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
            create_manifest(draft_link, self.manifest_path)
        self.assertEqual("draft-symlink", raised.exception.code)

        self.create()
        manifest_link = self.root / "manifest-link.json"
        manifest_link.symlink_to(self.manifest_path)
        with self.assertRaises(ReleaseManifestError) as raised:
            load_and_validate_manifest(manifest_link)
        self.assertEqual("manifest-symlink", raised.exception.code)


if __name__ == "__main__":
    unittest.main()
