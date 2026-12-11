#!/usr/bin/env python3
"""Contract and CLI tests for the additive Standard Direct v4 binder."""

from __future__ import annotations

import copy
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "tools"))

from release_manifest import ReleaseManifestError  # noqa: E402
from release_manifest_direct_v4 import (  # noqa: E402
    bind_manifest,
    load_and_validate_manifest,
    validate_manifest,
)
from release_manifest_direct_v4_contract import PLATFORM_RULES  # noqa: E402
from release_manifest_v3 import validate_manifest as validate_store_v3  # noqa: E402
from release_core_abi import expected_core_abis  # noqa: E402
from tools.tests.direct_release_v4_fixture import (  # noqa: E402
    DirectReleaseFixture,
    SOURCE,
)


class DirectReleaseManifestV4Tests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-direct-release-v4-")
        self.root = Path(self.temporary.name)
        self.fixture = DirectReleaseFixture(self.root)

    def tearDown(self) -> None:
        self.temporary.cleanup()

    @staticmethod
    def read(path: Path) -> dict:
        return json.loads(path.read_text(encoding="utf-8"))

    def rejected(self, path: Path, mutate, code: str) -> None:
        value = self.read(path)
        mutate(value)
        with self.assertRaises(ReleaseManifestError) as raised:
            validate_manifest(value, path)
        self.assertEqual(code, raised.exception.code)

    def test_binds_one_standalone_artifact_for_each_direct_platform(self) -> None:
        expected = {
            "macos": ("sparkle-archive-to-app", "Superconnect.app", "app-bundle"),
            "windows": (
                "nsis-installer-to-executable",
                "superconnect.exe",
                "pe-executable",
            ),
            "android": (
                "apk-to-installed-package",
                "com.superconnect.receiver",
                "installed-package",
            ),
        }
        identities = {
            "macos": ("bundle-id", "com.superconnect.mac"),
            "windows": ("executable-name", "superconnect.exe"),
            "android": ("package-name", "com.superconnect.receiver"),
        }
        for platform in ("macos", "windows", "android"):
            with self.subTest(platform=platform):
                manifest = self.fixture.bind(platform, "1")
                value = load_and_validate_manifest(manifest)
                binding = value["artifact"]["packageBinding"]
                self.assertEqual(
                    expected[platform],
                    (
                        binding["relation"],
                        binding["payload"]["member"],
                        binding["payload"]["kind"],
                    ),
                )
                self.assertEqual(
                    ("direct", 4, "standard", "fixture"),
                    (
                        value["contract"]["profile"],
                        value["contract"]["version"],
                        value["product"]["edition"],
                        value["evidenceClass"],
                    ),
                )
                self.assertNotIn("commercial", value)
                self.assertNotIn("artifacts", value)
                self.assertIsNone(value["artifact"]["signing"]["updateSignature"])
                self.assertEqual(
                    identities[platform],
                    (
                        value["platform"]["installedIdentity"]["kind"],
                        value["platform"]["installedIdentity"]["id"],
                    ),
                )

    def test_binder_publishes_content_addressed_artifact_and_receipt_once(self) -> None:
        draft, artifact, receipt, output = self.fixture.inputs("windows", "1")
        first = bind_manifest(
            draft,
            artifact,
            receipt,
            output,
            fixture=True,
            _source_fact=SOURCE,
        )
        bound_artifact = output.parent / first["artifact"]["file"]
        bound_receipt = output.parent / first["artifact"]["signing"]["inspectionReceipt"]
        artifact_before = bound_artifact.read_bytes()
        receipt_before = bound_receipt.read_bytes()
        with self.assertRaises(ReleaseManifestError) as raised:
            bind_manifest(
                draft,
                artifact,
                receipt,
                output,
                fixture=True,
                _source_fact=SOURCE,
            )
        self.assertEqual("output-exists", raised.exception.code)
        self.assertEqual(artifact_before, bound_artifact.read_bytes())
        self.assertEqual(receipt_before, bound_receipt.read_bytes())

    def test_windows_direct_contract_is_x64_only(self) -> None:
        draft, artifact, receipt, output = self.fixture.inputs("windows", "1")
        target = "aarch64-pc-windows-msvc"
        core = [{
            "target": target,
            "variant": "full",
            "identity": expected_core_abis("windows")[target],
        }]
        draft_value = self.read(draft)
        receipt_value = self.read(receipt)
        for value in (draft_value, receipt_value):
            value["platform"]["architectures"] = ["arm64"]
            value["compatibility"]["coreAbis"] = core
        draft.write_text(
            json.dumps(draft_value, indent=2, sort_keys=True) + "\n",
            encoding="utf-8",
        )
        receipt.write_text(
            json.dumps(receipt_value, sort_keys=True, separators=(",", ":")) + "\n",
            encoding="utf-8",
        )
        with self.assertRaises(ReleaseManifestError) as raised:
            bind_manifest(
                draft,
                artifact,
                receipt,
                output,
                fixture=True,
                _source_fact=SOURCE,
            )
        self.assertEqual("architecture", raised.exception.code)

    def test_store_v3_reader_rejects_direct_profile_without_reinterpretation(self) -> None:
        manifest = self.fixture.bind("android", "1")
        with self.assertRaises(ReleaseManifestError) as raised:
            validate_store_v3(
                self.read(manifest),
                manifest,
                verify_artifacts=False,
                commercial_authority={},
            )
        self.assertIn(raised.exception.code, {"missing-field", "unknown-field"})

    def test_fixture_cannot_carry_a_fake_native_update_signature(self) -> None:
        draft, artifact, receipt, output = self.fixture.inputs("macos", "1")
        draft_value = self.read(draft)
        draft_value["artifact"]["signing"]["updateSignature"] = {
            "format": "ed25519",
            "publicKeySha256": "6" * 64,
            "value": "A" * 88,
        }
        draft.write_text(
            json.dumps(draft_value, indent=2, sort_keys=True) + "\n",
            encoding="utf-8",
        )
        with self.assertRaises(ReleaseManifestError) as raised:
            bind_manifest(
                draft,
                artifact,
                receipt,
                output,
                fixture=True,
                _source_fact=SOURCE,
            )
        self.assertEqual("fake-update-signature", raised.exception.code)

    def test_channel_platform_updater_and_package_relation_are_exact(self) -> None:
        manifest = self.fixture.bind("macos", "1")
        cases = (
            (
                lambda value: value["feed"].__setitem__(
                    "url",
                    "https://superconnect.geminihe.org/updates/macos/beta/appcast.xml",
                ),
                "wrong-channel",
            ),
            (
                lambda value: value["platform"]["updater"].__setitem__(
                    "family", "winsparkle"
                ),
                "updater",
            ),
            (
                lambda value: value["artifact"]["packageBinding"].__setitem__(
                    "relation", "nsis-installer-to-executable"
                ),
                "package-binding",
            ),
            (
                lambda value: value["platform"].__setitem__("name", "windows"),
                "architecture",
            ),
        )
        original = self.read(manifest)
        for mutate, code in cases:
            value = copy.deepcopy(original)
            mutate(value)
            with self.subTest(code=code):
                with self.assertRaises(ReleaseManifestError) as raised:
                    validate_manifest(value, manifest)
                self.assertEqual(code, raised.exception.code)

    def test_tamper_root_debug_secret_signer_runtime_and_core_fail_closed(self) -> None:
        manifest = self.fixture.bind("android", "1")
        self.rejected(
            manifest,
            lambda value: value["product"].__setitem__("edition", "root"),
            "root-debug",
        )
        for field in ("accountId", "orderId", "grant", "licenseSecret"):
            self.rejected(
                manifest,
                lambda value, field=field: value.__setitem__(field, "forbidden"),
                "unknown-field",
            )
        self.rejected(
            manifest,
            lambda value: value["artifact"]["signing"].__setitem__(
                "signerSha256", "0" * 64
            ),
            "sha256",
        )
        self.rejected(
            manifest,
            lambda value: value["compatibility"]["coreAbis"][0].__setitem__(
                "identity", "0" * 16
            ),
            "core-compatibility",
        )
        artifact = self.fixture.release_set / self.read(manifest)["artifact"]["file"]
        artifact.write_bytes(artifact.read_bytes() + b"tampered")
        with self.assertRaises(ReleaseManifestError) as raised:
            load_and_validate_manifest(manifest)
        self.assertEqual("artifact-hash", raised.exception.code)

        fresh = self.fixture.bind("android", "2")
        self.fixture.config.write_text('{"profile":"root"}\n', encoding="utf-8")
        with self.assertRaises(ReleaseManifestError) as raised:
            load_and_validate_manifest(fresh)
        self.assertEqual("runtime-hash", raised.exception.code)

    def test_receipt_tamper_and_unsafe_paths_fail_closed(self) -> None:
        manifest = self.fixture.bind("windows", "1")
        value = self.read(manifest)
        receipt = self.fixture.release_set / value["artifact"]["signing"][
            "inspectionReceipt"
        ]
        receipt.write_bytes(receipt.read_bytes() + b" ")
        with self.assertRaises(ReleaseManifestError) as raised:
            load_and_validate_manifest(manifest)
        self.assertEqual("inspection-receipt-hash", raised.exception.code)

        fresh = self.fixture.bind("windows", "2")
        fresh_value = self.read(fresh)
        bound = self.fixture.release_set / fresh_value["artifact"]["file"]
        original = self.root / "original.exe"
        original.write_bytes(bound.read_bytes())
        bound.unlink()
        bound.symlink_to(original)
        with self.assertRaises(ReleaseManifestError) as raised:
            load_and_validate_manifest(fresh)
        self.assertEqual("path-symlink", raised.exception.code)

    def test_fixture_cli_binds_and_revalidates_the_real_entry_path(self) -> None:
        draft, artifact, receipt, output = self.fixture.inputs("android", "1")
        source = self.root / "source.json"
        source.write_text(
            json.dumps(SOURCE, sort_keys=True, separators=(",", ":")) + "\n",
            encoding="utf-8",
        )
        result = subprocess.run(
            [
                sys.executable,
                str(ROOT / "tools/release_manifest_direct_v4.py"),
                "bind",
                "--draft",
                str(draft),
                "--artifact",
                str(artifact),
                "--inspection-receipt",
                str(receipt),
                "--output",
                str(output),
                "--fixture",
                "--fixture-source",
                str(source),
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(0, result.returncode, result.stderr)
        self.assertIn("direct-release-manifest-v4-bound", result.stdout)
        verified = subprocess.run(
            [
                sys.executable,
                str(ROOT / "tools/release_manifest_direct_v4.py"),
                "verify",
                str(output),
                "--fixture",
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(0, verified.returncode, verified.stderr)
        self.assertIn("direct-release-manifest-v4-verified", verified.stdout)
        feed = self.root / "cli-feed/update.json"
        generated = subprocess.run(
            [
                sys.executable,
                str(ROOT / "tools/direct_update_feed_v1.py"),
                "--manifest",
                str(output),
                "--output",
                str(feed),
                "--fixture",
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(0, generated.returncode, generated.stderr)
        self.assertIn("direct-update-feed-v1-generated", generated.stdout)
        self.assertEqual("android", self.read(feed)["platform"])

    def test_platform_rules_reuse_current_product_fact_authorities(self) -> None:
        from android_standard_release_inspector import (
            CAPABILITIES as android_capabilities,
            ROLES as android_roles,
        )
        from mac_release_manifest import (
            CAPABILITIES as mac_capabilities,
            ROLES as mac_roles,
        )
        from windows_release_manifest_v3 import (
            CAPABILITIES as windows_capabilities,
            ROLES as windows_roles,
        )

        expected = {
            "macos": (mac_roles, mac_capabilities),
            "windows": (windows_roles, windows_capabilities),
            "android": (android_roles, android_capabilities),
        }
        for platform, facts in expected.items():
            self.assertEqual(
                facts,
                (
                    PLATFORM_RULES[platform]["roles"],
                    PLATFORM_RULES[platform]["capabilities"],
                ),
            )

    def test_release_gates_require_explicit_g2_selection(self) -> None:
        gate_path = ROOT / "qa/gates/release-v1.json"
        gate_manifest = self.read(gate_path)
        self.assertEqual(
            {"dependsOn": []}, gate_manifest["stages"]["g2-release-tooling"]
        )
        direct_id = "release-manifest-direct-v4-contract"
        direct = next(
            gate for gate in gate_manifest["gates"] if gate["id"] == direct_id
        )
        self.assertEqual("g2-release-tooling", direct["stage"])
        self.assertTrue(direct["required"])
        self.assertEqual(
            ["zsh", "tools/check-release-manifest-direct-v4.sh"], direct["argv"]
        )
        harmony = next(
            gate
            for gate in gate_manifest["gates"]
            if gate["id"] == "harmony-appgallery-update-host"
        )
        self.assertEqual(
            ["zsh", "tools/check-harmony-appgallery-update.sh"], harmony["argv"]
        )
        selected = {
            gate["id"]
            for gate in gate_manifest["gates"]
            if gate["stage"] == "g2-release-tooling" and gate["required"]
        }
        self.assertEqual(
            {direct_id, "harmony-appgallery-update-host"}, selected
        )
        self.assertIn(
            "g2-release-tooling",
            gate_manifest["stages"]["store-all"]["dependsOn"],
        )
        reachable = set()
        pending = ["store-all"]
        while pending:
            stage = pending.pop()
            if stage in reachable:
                continue
            reachable.add(stage)
            pending.extend(gate_manifest["stages"][stage]["dependsOn"])
        self.assertEqual(set(gate_manifest["stages"]), reachable)
        integration = {
            gate["id"]
            for gate in gate_manifest["gates"]
            if gate["stage"] == "integration"
        }
        self.assertTrue(selected.isdisjoint(integration))


if __name__ == "__main__":
    unittest.main()
