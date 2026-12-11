#!/usr/bin/env python3
"""Formal inspection and Runtime-selection tests for Direct v4."""

from __future__ import annotations

import hashlib
import importlib.util
import json
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "tools"))

from release_manifest import ReleaseManifestError  # noqa: E402
from release_manifest_direct_v4 import (  # noqa: E402
    CommandNativeInspector,
    bind_manifest,
)
from tools.tests.direct_release_v4_fixture import (  # noqa: E402
    DirectReleaseFixture,
    SOURCE,
)


class DirectReleaseV4InspectionTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(
            prefix="sc-direct-v4-inspection-"
        )
        self.root = Path(self.temporary.name)
        self.fixture = DirectReleaseFixture(self.root)

    def tearDown(self) -> None:
        self.temporary.cleanup()

    @staticmethod
    def read(path: Path) -> dict:
        return json.loads(path.read_text(encoding="utf-8"))

    @staticmethod
    def rewrite_inspector_pin(receipt: Path, digest: str) -> None:
        value = DirectReleaseV4InspectionTests.read(receipt)
        value["inspector"]["implementationSha256"] = digest
        receipt.write_bytes(
            (
                json.dumps(
                    value,
                    ensure_ascii=False,
                    sort_keys=True,
                    separators=(",", ":"),
                )
                + "\n"
            ).encode()
        )

    def test_native_label_without_inspector_fails_closed(self) -> None:
        draft, artifact, receipt, output = self.fixture.inputs(
            "macos", "1", evidence="native"
        )
        with self.assertRaises(ReleaseManifestError) as raised:
            bind_manifest(
                draft,
                artifact,
                receipt,
                output,
                fixture=False,
                native_inspector=None,
                _source_fact=SOURCE,
            )
        self.assertEqual("native-inspector-required", raised.exception.code)
        self.assertFalse(output.exists())

    def test_runtime_snapshots_match_each_native_consumer_shape(self) -> None:
        expected = {
            "macos": ("macos-commercial-direct-files", {"licenseConfig", "runtimeConfig"}),
            "windows": ("windows-commercial-runtime-files", {"config", "trust"}),
            "android": (
                "android-commercial-direct-inputs",
                {"runtimeConfig", "resources"},
            ),
        }
        for platform, (kind, names) in expected.items():
            with self.subTest(platform=platform):
                draft, _, _, _ = self.fixture.inputs(platform, "1")
                runtime = self.read(draft)["runtime"]
                self.assertEqual(kind, runtime["kind"])
                self.assertEqual(names, set(runtime) - {"kind"})
                snapshots = {
                    name: self.read(self.fixture.release_set / runtime[name]["file"])
                    for name in names
                }
                if platform == "macos":
                    self.assertEqual(
                        "https://commercial.geminihe.org/v1/tenants/superconnect/grants/refresh",
                        snapshots["licenseConfig"]["refreshUrl"],
                    )
                    self.assertEqual(
                        "superconnect.macos.direct",
                        snapshots["runtimeConfig"]["clientTargetId"],
                    )
                    self.assertEqual(
                        "SC-LICENSE-v2",
                        snapshots["runtimeConfig"]["licenseV2Trust"]["tokenType"],
                    )
                    self.assertEqual(
                        "1.3.0", snapshots["runtimeConfig"]["sdk"]["version"]
                    )
                elif platform == "windows":
                    self.assertEqual(
                        "superconnect.windows-commercial-runtime-trust.v1",
                        snapshots["trust"]["contract"],
                    )
                    self.assertNotIn("platform", snapshots["trust"])
                else:
                    self.assertEqual(
                        "superconnect.android.direct",
                        snapshots["runtimeConfig"]["clientTargetId"],
                    )
                    self.assertEqual(
                        "1.3.0", snapshots["runtimeConfig"]["sdk"]["version"]
                    )
                    self.assertEqual(
                        "com.superconnect.receiver",
                        snapshots["runtimeConfig"]["licenseV2Trust"]["audience"],
                    )
                    self.assertEqual(
                        "approved-direct-apk",
                        snapshots["resources"]["purchaseChannel"],
                    )

    def test_active_direct_runtime_matches_frozen_sdk_successor(self) -> None:
        successor = self.read(ROOT / "commercial/sdk/config-successor-v2.json")
        expected = {
            item["platform"]: item["operatorConfigs"]["production"]
            for item in successor["directLicenseV2"]
        }
        self.assertEqual({"macos", "android"}, set(expected))
        for platform in ("macos", "android"):
            with self.subTest(platform=platform):
                draft, _, _, _ = self.fixture.inputs(platform, "1")
                runtime = self.read(draft)["runtime"]
                descriptor = runtime.get("runtimeConfig")
                self.assertIsInstance(descriptor, dict)
                actual = self.read(self.fixture.release_set / descriptor["file"])
                self.assertEqual(expected[platform], actual)

    def test_fixture_native_inspector_matches_the_v2_successor(self) -> None:
        path = ROOT / "tools/tests/fixtures/direct_v4_native_inspector.py"
        spec = importlib.util.spec_from_file_location("direct_v4_native_inspector", path)
        self.assertIsNotNone(spec)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        successor = self.read(ROOT / "commercial/sdk/config-successor-v2.json")
        expected = {
            item["platform"]: item["operatorConfigs"]["production"]
            for item in successor["directLicenseV2"]
        }
        for platform in ("macos", "android"):
            with self.subTest(platform=platform):
                self.assertEqual(
                    expected[platform],
                    module.expected_runtime(platform)["runtimeConfig"],
                )

    def test_v2_runtime_trust_is_required_and_exact(self) -> None:
        class SuccessEchoInspector:
            def __init__(self) -> None:
                self.calls = 0

            def verify(self, *args, **kwargs) -> None:
                self.calls += 1

        cases = (
            ("macos", lambda value: value.pop("licenseV2Trust"), "missing-field"),
            (
                "android",
                lambda value: value["licenseV2Trust"].__setitem__(
                    "policyRevision", 1
                ),
                "runtime-selection",
            ),
        )
        for platform, mutate, code in cases:
            with self.subTest(platform=platform):
                draft, artifact, receipt, output = self.fixture.inputs(
                    platform, "1", evidence="native"
                )
                self.fixture.replace_runtime_input(
                    draft, receipt, platform, "runtimeConfig", mutate
                )
                inspector = SuccessEchoInspector()
                with self.assertRaises(ReleaseManifestError) as raised:
                    bind_manifest(
                        draft,
                        artifact,
                        receipt,
                        output,
                        fixture=False,
                        native_inspector=inspector,
                        _source_fact=SOURCE,
                    )
                self.assertEqual(code, raised.exception.code)
                self.assertEqual(0, inspector.calls)
                self.assertFalse(output.exists())

    def test_root_runtime_is_rejected_before_success_echo_inspector(self) -> None:
        class SuccessEchoInspector:
            def __init__(self) -> None:
                self.calls = 0

            def verify(self, *args, **kwargs) -> None:
                self.calls += 1

        expected_codes = {
            "macos": "runtime-selection",
            "windows": "runtime-selection",
            "android": "missing-field",
        }
        for platform in ("macos", "windows", "android"):
            with self.subTest(platform=platform):
                draft, artifact, receipt, output = self.fixture.inputs(
                    platform,
                    "1",
                    evidence="native",
                    runtime_environment="root",
                )
                inspector = SuccessEchoInspector()
                with self.assertRaises(ReleaseManifestError) as raised:
                    bind_manifest(
                        draft,
                        artifact,
                        receipt,
                        output,
                        fixture=False,
                        native_inspector=inspector,
                        _source_fact=SOURCE,
                    )
                self.assertEqual(expected_codes[platform], raised.exception.code)
                self.assertEqual(0, inspector.calls)
                self.assertFalse(output.exists())

    def test_alternate_runtime_trust_key_with_consistent_hashes_is_rejected(
        self,
    ) -> None:
        class SuccessEchoInspector:
            def __init__(self) -> None:
                self.calls = 0

            def verify(self, *args, **kwargs) -> None:
                self.calls += 1

        alternate = (
            "BKi7lXkWEqjWnqhkkN4b8xmrTOXIEgbjlNcClcghnvd2AXPj7HWak8e2BLavCtncqd0-EAPoDQJUxrpxxnCpGWY"
        )
        cases = {
            "macos": (
                "licenseConfig",
                lambda value: value["verificationKeys"][0].__setitem__(
                    "publicKeySEC1Base64URL", alternate
                ),
            ),
            "windows": (
                "trust",
                lambda value: value.__setitem__(
                    "verificationKeySEC1Base64URL", alternate
                ),
            ),
            "android": (
                "resources",
                lambda value: value["resources"].__setitem__(
                    "sc_commercial_runtime_license_public_key", alternate
                ),
            ),
        }
        for platform, (name, mutate) in cases.items():
            with self.subTest(platform=platform):
                draft, artifact, receipt, output = self.fixture.inputs(
                    platform, "1", evidence="native"
                )
                self.fixture.replace_runtime_input(
                    draft, receipt, platform, name, mutate
                )
                inspector = SuccessEchoInspector()
                with self.assertRaises(ReleaseManifestError) as raised:
                    bind_manifest(
                        draft,
                        artifact,
                        receipt,
                        output,
                        fixture=False,
                        native_inspector=inspector,
                        _source_fact=SOURCE,
                    )
                self.assertEqual("runtime-selection", raised.exception.code)
                self.assertEqual(0, inspector.calls)
                self.assertFalse(output.exists())

    def test_exit_zero_without_bound_result_is_not_inspection(self) -> None:
        draft, artifact, receipt, output = self.fixture.inputs(
            "windows", "1", evidence="native"
        )
        executable = self.root / "untrusted-inspector"
        executable.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        executable.chmod(0o700)
        digest = hashlib.sha256(executable.read_bytes()).hexdigest()
        self.rewrite_inspector_pin(receipt, digest)
        with self.assertRaises(ReleaseManifestError) as raised:
            bind_manifest(
                draft,
                artifact,
                receipt,
                output,
                fixture=False,
                native_inspector=CommandNativeInspector(executable, digest),
                _source_fact=SOURCE,
            )
        self.assertEqual("native-inspector-result", raised.exception.code)
        self.assertFalse(output.exists())

    def test_update_key_hash_must_match_decoded_ed25519_key(self) -> None:
        draft, artifact, receipt, output = self.fixture.inputs(
            "windows", "1", evidence="native"
        )
        for path in (draft, receipt):
            value = self.read(path)
            signing = (
                value["artifact"]["signing"] if path == draft else value["signing"]
            )
            signing["updateSignature"]["publicKeySha256"] = "6" * 64
            path.write_bytes(
                (
                    json.dumps(value, sort_keys=True, separators=(",", ":")) + "\n"
                ).encode()
                if path == receipt
                else (json.dumps(value, indent=2, sort_keys=True) + "\n").encode()
            )
        with self.assertRaises(ReleaseManifestError) as raised:
            bind_manifest(
                draft,
                artifact,
                receipt,
                output,
                fixture=False,
                native_inspector=object(),
                _source_fact=SOURCE,
            )
        self.assertEqual("update-signature", raised.exception.code)

    def test_pinned_inspector_validates_deferred_windows_runtime_snapshot(
        self,
    ) -> None:
        executable = (
            ROOT / "tools/tests/fixtures/direct_v4_native_inspector.py"
        )
        digest = hashlib.sha256(executable.read_bytes()).hexdigest()
        draft, artifact, receipt, output = self.fixture.inputs(
            "windows", "1", evidence="native"
        )
        self.rewrite_inspector_pin(receipt, digest)
        manifest = bind_manifest(
            draft,
            artifact,
            receipt,
            output,
            fixture=False,
            native_inspector=CommandNativeInspector(executable, digest),
            _source_fact=SOURCE,
        )
        self.assertEqual("native", manifest["evidenceClass"])
        self.assertTrue(output.is_file())

    def test_current_sdk_native_release_waits_for_rotation_authority(self) -> None:
        class Inspector:
            def __init__(self) -> None:
                self.calls = 0

            def verify(self, *args, **kwargs) -> None:
                self.calls += 1

        for platform in ("macos", "android"):
            with self.subTest(platform=platform):
                draft, artifact, receipt, output = self.fixture.inputs(
                    platform, "1", evidence="native"
                )
                inspector = Inspector()
                with self.assertRaises(ReleaseManifestError) as raised:
                    bind_manifest(
                        draft,
                        artifact,
                        receipt,
                        output,
                        fixture=False,
                        native_inspector=inspector,
                        _source_fact=SOURCE,
                    )
                self.assertEqual(
                    "runtime-release-authority", raised.exception.code
                )
                self.assertEqual(0, inspector.calls)
                self.assertFalse(output.exists())

    def test_source_commit_and_tree_are_rechecked_after_inspector(self) -> None:
        class SuccessInspector:
            calls = 0

            def verify(self, *args, **kwargs) -> None:
                self.calls += 1

        changed = {**SOURCE, "gitSha": "3" * 40}
        facts = iter((SOURCE, SOURCE, changed))
        draft, artifact, receipt, output = self.fixture.inputs(
            "windows", "1", evidence="native"
        )
        inspector = SuccessInspector()
        with self.assertRaises(ReleaseManifestError) as raised:
            bind_manifest(
                draft,
                artifact,
                receipt,
                output,
                fixture=False,
                native_inspector=inspector,
                _source_fact=lambda: next(facts),
            )
        self.assertEqual("source-mutated", raised.exception.code)
        self.assertEqual(1, inspector.calls)
        self.assertFalse(output.exists())


if __name__ == "__main__":
    unittest.main()
