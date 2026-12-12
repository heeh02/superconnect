#!/usr/bin/env python3
"""Draft 2020-12 instance validation for Direct v4 schemas."""

from __future__ import annotations

import copy
import json
import sys
import tempfile
import unittest
from pathlib import Path

from jsonschema import Draft202012Validator


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "tools"))

from tools.tests.direct_release_v4_fixture import DirectReleaseFixture  # noqa: E402


class DirectReleaseV4SchemaTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(
            prefix="sc-direct-v4-schema-"
        )
        self.fixture = DirectReleaseFixture(Path(self.temporary.name))
        self.manifest_schema = self.read(
            ROOT / "qa/contracts/release-manifest-direct-v4.schema.json"
        )
        self.receipt_schema = self.read(
            ROOT / "qa/contracts/direct-artifact-inspection-v1.schema.json"
        )
        Draft202012Validator.check_schema(self.manifest_schema)
        Draft202012Validator.check_schema(self.receipt_schema)
        self.manifest_validator = Draft202012Validator(self.manifest_schema)
        self.receipt_validator = Draft202012Validator(self.receipt_schema)

    def tearDown(self) -> None:
        self.temporary.cleanup()

    @staticmethod
    def read(path: Path) -> dict:
        return json.loads(path.read_text(encoding="utf-8"))

    def test_three_platform_fixture_manifests_and_receipts_validate(self) -> None:
        for platform in ("macos", "windows", "android"):
            with self.subTest(platform=platform):
                manifest_path = self.fixture.bind(platform, "1")
                manifest = self.read(manifest_path)
                receipt_path = manifest_path.parent / manifest["artifact"][
                    "signing"
                ]["inspectionReceipt"]
                self.manifest_validator.validate(manifest)
                self.receipt_validator.validate(self.read(receipt_path))

    def test_three_platform_native_receipt_shapes_validate(self) -> None:
        for platform in ("macos", "windows", "android"):
            with self.subTest(platform=platform):
                receipt = self.fixture.inputs(
                    platform, "2", evidence="native"
                )[2]
                self.receipt_validator.validate(self.read(receipt))

    def test_manifest_schema_rejects_platform_feed_relation_and_channel_drift(
        self,
    ) -> None:
        manifest_path = self.fixture.bind("macos", "1")
        manifest = self.read(manifest_path)
        mutations = (
            lambda item: item["feed"].__setitem__(
                "format", "winsparkle-appcast-rss-v2"
            ),
            lambda item: item["feed"].__setitem__(
                "url",
                "https://superconnect.geminihe.org/updates/macos/beta/appcast.xml",
            ),
            lambda item: item["artifact"]["packageBinding"].__setitem__(
                "relation", "nsis-installer-to-executable"
            ),
            lambda item: item["artifact"]["signing"].__setitem__(
                "scheme", "authenticode"
            ),
            lambda item: item.__setitem__("runtime", {}),
        )
        for mutate in mutations:
            poisoned = copy.deepcopy(manifest)
            mutate(poisoned)
            self.assertTrue(
                list(self.manifest_validator.iter_errors(poisoned))
            )

    def test_schema_rejects_retired_sidecars_in_manifest_and_receipt(self) -> None:
        for platform in ("macos", "windows", "android"):
            with self.subTest(platform=platform):
                manifest = self.read(self.fixture.bind(platform, "1"))
                receipt = self.read(self.fixture.inputs(platform, "2")[2])
                for item, validator in (
                    (manifest, self.manifest_validator),
                    (receipt, self.receipt_validator),
                ):
                    self.assertNotIn("runtime", item)
                    item["runtime"] = {}
                    self.assertTrue(list(validator.iter_errors(item)))

    def test_schema_rejects_evidence_signature_and_windows_arm64_drift(
        self,
    ) -> None:
        mac_path = self.fixture.bind("macos", "1")
        mac = self.read(mac_path)
        mac["evidenceClass"] = "native"
        self.assertTrue(list(self.manifest_validator.iter_errors(mac)))

        windows_path = self.fixture.bind("windows", "1")
        windows = self.read(windows_path)
        windows["platform"]["architectures"] = ["arm64"]
        self.assertTrue(list(self.manifest_validator.iter_errors(windows)))

        receipt = self.fixture.inputs("macos", "2", evidence="native")[2]
        receipt_value = self.read(receipt)
        receipt_value["signing"]["updateSignature"] = None
        self.assertTrue(list(self.receipt_validator.iter_errors(receipt_value)))
        missing_update_key = self.read(receipt)
        del missing_update_key["signing"]["updateSignature"]["publicKeyBase64"]
        self.assertTrue(
            list(self.receipt_validator.iter_errors(missing_update_key))
        )

        windows_receipt = self.fixture.inputs("windows", "3")[2]
        wrong_relation = self.read(windows_receipt)
        wrong_relation["packageBinding"]["relation"] = "sparkle-archive-to-app"
        self.assertTrue(
            list(self.receipt_validator.iter_errors(wrong_relation))
        )

        wrong_inspector = self.read(windows_receipt)
        wrong_inspector["inspector"][
            "id"
        ] = "official-windows-direct-reinspection-v1"
        self.assertTrue(
            list(self.receipt_validator.iter_errors(wrong_inspector))
        )


if __name__ == "__main__":
    unittest.main()
