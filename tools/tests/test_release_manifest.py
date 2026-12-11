#!/usr/bin/env python3
"""Fail-closed fixtures for the release-manifest v1 contract."""

import copy
import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from release_manifest import (  # noqa: E402
    ReleaseManifestError,
    create_manifest,
    load_and_validate_manifest,
    manifest_sha256,
)


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n", encoding="utf-8")


class ReleaseManifestTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-release-manifest-")
        self.root = Path(self.temporary.name)
        self.artifacts = self.root / "artifacts"
        self.artifacts.mkdir()
        for name in ("mac-free", "mac-vip", "harmony-free", "harmony-vip"):
            (self.artifacts / (name + ".bin")).write_bytes((name + "\n").encode())
        self.draft = {
            "release": {
                "id": "fixture-release-1",
                "gitSha": "1" * 40,
                "dirty": False,
                "createdAtUtc": "2026-08-11T00:00:00Z",
                "version": "0.2.1",
                "build": "3",
            },
            "compatibility": {
                "companionCompatibilityId": "sc-core1-frame1-auth1-cap1",
                "coreAbi": 1,
                "protocol": {"frame": 1, "auth": "SC-AUTH-v1", "capability": 1},
            },
            "artifacts": [
                self.artifact("mac-free", "macos", "free", "com.superconnect.free",
                              ["tcp-source"], []),
                self.artifact("mac-vip", "macos", "vip", "com.superconnect.mac.dev-private",
                              ["private-receiver", "tcp-source"], ["sc_mac_private_receiver"]),
                self.artifact("harmony-free", "harmonyos", "free", "com.superconnect.tablet",
                              ["tcp-receiver"], []),
                self.artifact("harmony-vip", "harmonyos", "vip", "com.superconnect.tablet.vip",
                              ["tcp-receiver", "udp-receiver"], ["sc_harmony_vip_composition_v1"]),
            ],
        }
        self.draft_path = self.root / "draft.json"
        self.manifest_path = self.root / "release-manifest.json"

    def tearDown(self):
        self.temporary.cleanup()

    def artifact(self, name, platform, edition, bundle_id, capabilities, private_markers):
        roles = ["sender"] if platform == "macos" else ["receiver"]
        return {
            "name": name,
            "file": "artifacts/" + name + ".bin",
            "platform": platform,
            "roles": roles,
            "edition": edition,
            "bundleId": bundle_id,
            "version": "0.2.1",
            "build": "3",
            "capabilities": capabilities,
            "privateMarkers": private_markers,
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

    def test_schema_and_created_manifest_are_versioned_and_reproducible(self):
        schema_path = ROOT / "qa" / "contracts" / "release-manifest-v1.schema.json"
        with schema_path.open(encoding="utf-8") as source:
            schema = json.load(source)
        self.assertEqual("Superconnect release manifest v1", schema["title"])
        manifest = self.create()
        self.assertEqual("superconnect.release-manifest", manifest["contract"]["name"])
        self.assertEqual(1, manifest["contract"]["version"])
        self.assertEqual(4, len(manifest["artifacts"]))
        raw_hash = hashlib.sha256(self.manifest_path.read_bytes()).hexdigest()
        self.assertEqual(raw_hash, manifest_sha256(self.manifest_path))

    def test_manifest_binds_the_physical_artifact_bytes(self):
        self.create()
        (self.artifacts / "harmony-vip.bin").write_bytes(b"tampered\n")
        with self.assertRaises(ReleaseManifestError) as raised:
            load_and_validate_manifest(self.manifest_path)
        self.assertEqual("artifact-hash", raised.exception.code)

    def test_free_private_marker_and_vip_without_marker_fail_closed(self):
        free_private = copy.deepcopy(self.draft)
        free_private["artifacts"][0]["privateMarkers"] = ["forbidden-private"]
        self.assert_rejected(free_private, "free-private-marker")
        vip_empty = copy.deepcopy(self.draft)
        vip_empty["artifacts"][1]["privateMarkers"] = []
        self.assert_rejected(vip_empty, "vip-private-marker")

    def test_every_platform_requires_a_distinct_free_vip_pair(self):
        missing = copy.deepcopy(self.draft)
        missing["artifacts"] = missing["artifacts"][:-1]
        self.assert_rejected(missing, "edition-pair")
        duplicate_bundle = copy.deepcopy(self.draft)
        duplicate_bundle["artifacts"][1]["bundleId"] = "com.superconnect.free"
        self.assert_rejected(duplicate_bundle, "bundle-edition-alias")

    def test_vip_capabilities_must_retain_the_free_baseline(self):
        draft = copy.deepcopy(self.draft)
        draft["artifacts"][1]["capabilities"] = ["private-receiver"]
        self.assert_rejected(draft, "capability-regression")

    def test_dirty_or_wrong_core_protocol_candidates_are_never_manifested(self):
        dirty = copy.deepcopy(self.draft)
        dirty["release"]["dirty"] = True
        self.assert_rejected(dirty, "git-dirty")
        wrong_abi = copy.deepcopy(self.draft)
        wrong_abi["compatibility"]["coreAbi"] = 2
        self.assert_rejected(wrong_abi, "core-abi")
        wrong_protocol = copy.deepcopy(self.draft)
        wrong_protocol["compatibility"]["protocol"]["frame"] = 2
        self.assert_rejected(wrong_protocol, "protocol-version")


if __name__ == "__main__":
    unittest.main()
