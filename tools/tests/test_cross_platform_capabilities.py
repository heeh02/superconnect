#!/usr/bin/env python3

from __future__ import annotations

import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from tools.check_cross_platform_capabilities import ContractError, REGISTRY, resolve_pointer, validate


ROOT = Path(__file__).resolve().parents[2]


class CrossPlatformCapabilityTests(unittest.TestCase):
    def receiver_display_generator_fixture(self, mutate) -> tuple[tempfile.TemporaryDirectory[str], Path]:
        temporary = tempfile.TemporaryDirectory(prefix="sc-receiver-display.")
        root = Path(temporary.name)
        (root / "tools").mkdir(parents=True)
        (root / "ui").mkdir(parents=True)
        shutil.copy2(
            ROOT / "tools/generate-receiver-display-mode-contract.mjs",
            root / "tools/generate-receiver-display-mode-contract.mjs",
        )
        authority = json.loads(
            (ROOT / "ui/receiver-display-mode-v1.json").read_text(encoding="utf-8")
        )
        mutate(authority)
        (root / "ui/receiver-display-mode-v1.json").write_text(
            json.dumps(authority), encoding="utf-8"
        )
        return temporary, root

    @staticmethod
    def run_receiver_display_generator(root: Path) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            ["node", "tools/generate-receiver-display-mode-contract.mjs"],
            cwd=root,
            text=True,
            capture_output=True,
            check=False,
        )

    def fixture(self) -> tuple[tempfile.TemporaryDirectory[str], Path]:
        temporary = tempfile.TemporaryDirectory(prefix="sc-cross-platform.")
        root = Path(temporary.name)
        registry = json.loads((ROOT / REGISTRY).read_text(encoding="utf-8"))
        paths = {REGISTRY, *(Path(v) for v in registry["platformEffectMatrix"].values())}
        for contract in registry["contracts"]:
            paths.update(
                Path(contract[key]) for key in ("authority", "generator", "verificationGate")
            )
            authority = json.loads((ROOT / contract["authority"]).read_text(encoding="utf-8"))
            if "contracts" in authority:
                portable = authority["contracts"][contract["id"]]
                paths.update(Path(portable[field]) for field in ("rustAuthority", "cAbi", "verificationGate"))
            for adoption in resolve_pointer(authority, contract["platformMatrixPointer"]).values():
                paths.update(Path(value) for value in adoption.get("implementationPaths", []))
                if "hostGate" in adoption:
                    paths.add(Path(adoption["hostGate"]))
                paths.update(Path(value) for value in adoption.get("evidencePaths", []))
        for relative in paths:
            destination = root / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(ROOT / relative, destination)
        return temporary, root

    def test_repository_registry_passes(self) -> None:
        validate(ROOT)

    def test_script_and_module_entry_points_both_validate_the_effect_matrix(self) -> None:
        temporary, root = self.fixture()
        self.addCleanup(temporary.cleanup)
        matrix_path = root / "architecture/platform-effect-matrix-v1.json"
        matrix = json.loads(matrix_path.read_text(encoding="utf-8"))
        matrix["matrixId"] = "invalid"
        matrix_path.write_text(json.dumps(matrix), encoding="utf-8")
        for invocation in (
            ["tools/check_cross_platform_capabilities.py"],
            ["-m", "tools.check_cross_platform_capabilities"],
        ):
            with self.subTest(invocation=invocation):
                result = subprocess.run(
                    [sys.executable, "-E", *invocation, "--root", str(root)],
                    cwd=ROOT,
                    capture_output=True,
                    text=True,
                )
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn("platform_matrix_identity", result.stdout)
                self.assertEqual(result.stderr, "")

    def test_omitted_platform_fails(self) -> None:
        temporary, root = self.fixture()
        self.addCleanup(temporary.cleanup)
        authority_path = root / "ui/receiver-display-mode-v1.json"
        authority = json.loads(authority_path.read_text(encoding="utf-8"))
        del authority["platformAdoption"]["windows"]
        authority_path.write_text(json.dumps(authority), encoding="utf-8")
        with self.assertRaisesRegex(ContractError, "adoption_platform_set_invalid"):
            validate(root)

    def test_device_claim_without_evidence_fails(self) -> None:
        temporary, root = self.fixture()
        self.addCleanup(temporary.cleanup)
        authority_path = root / "ui/receiver-display-mode-v1.json"
        authority = json.loads(authority_path.read_text(encoding="utf-8"))
        authority["platformAdoption"]["android"]["verificationStatus"] = "DEVICE_VERIFIED"
        authority_path.write_text(json.dumps(authority), encoding="utf-8")
        with self.assertRaisesRegex(ContractError, "device_evidence_absent"):
            validate(root)

    def test_missing_implementation_path_fails(self) -> None:
        temporary, root = self.fixture()
        self.addCleanup(temporary.cleanup)
        authority_path = root / "ui/receiver-display-mode-v1.json"
        authority = json.loads(authority_path.read_text(encoding="utf-8"))
        authority["platformAdoption"]["android"]["implementationPaths"] = [
            "android/missing.kt"
        ]
        authority_path.write_text(json.dumps(authority), encoding="utf-8")
        with self.assertRaisesRegex(ContractError, "path_missing"):
            validate(root)

    def test_device_refresh_claim_requires_open_work(self) -> None:
        temporary, root = self.fixture()
        self.addCleanup(temporary.cleanup)
        authority_path = root / "ui/receiver-display-mode-v1.json"
        authority = json.loads(authority_path.read_text(encoding="utf-8"))
        del authority["platformAdoption"]["android"]["missing"]
        authority_path.write_text(json.dumps(authority), encoding="utf-8")
        with self.assertRaisesRegex(ContractError, "device_refresh_work_absent"):
            validate(root)

    def test_desktop_interactive_mirror_policy_keeps_default_receiver_modes(self) -> None:
        authority = json.loads(
            (ROOT / "ui/receiver-display-mode-v1.json").read_text(encoding="utf-8")
        )
        policy = authority["desktopInteractiveMirror"]
        self.assertFalse(policy["defaultOptIn"])
        self.assertTrue(policy["macosExplicitOptInRequired"])
        self.assertEqual(
            policy["captureConditions"],
            [
                "explicitOptIn",
                "sessionReady",
                "recordActive",
                "controlNegotiated",
                "sourceConsent",
                "osInjectionAvailable",
                "presentedGeometryValid",
                "focused",
                "contentHitTest",
            ],
        )
        self.assertEqual(
            policy["releaseConditions"],
            [
                "explicitOptInLost",
                "sessionNotReady",
                "recordInactive",
                "controlNotNegotiated",
                "sourceConsentLost",
                "osInjectionUnavailable",
                "presentedGeometryInvalid",
                "focusLost",
                "disconnect",
                "revoked",
            ],
        )
        self.assertEqual(policy["adoption"]["macos"]["decision"], "IMPLEMENT")
        self.assertEqual(policy["adoption"]["macos"]["implementationStatus"], "IMPLEMENTED")
        self.assertEqual(policy["adoption"]["macos"]["verificationStatus"], "HOST_VERIFIED")
        self.assertEqual(policy["adoption"]["windows"]["decision"], "IMPLEMENT")
        self.assertEqual(policy["adoption"]["windows"]["implementationStatus"], "IMPLEMENTED")
        self.assertEqual(policy["adoption"]["windows"]["verificationStatus"], "HOST_VERIFIED")
        for platform in ("android", "harmonyos", "ipados"):
            self.assertEqual(policy["adoption"][platform]["decision"], "NO_CHANGE")

        registry = json.loads(
            (ROOT / REGISTRY).read_text(encoding="utf-8")
        )
        receiver_contract = next(
            item for item in registry["contracts"] if item["id"] == "SC-RECEIVER-DISPLAY-v1"
        )
        extension = receiver_contract["policyExtensions"]["desktopInteractiveMirror"]
        self.assertEqual(extension["authorityPointer"], "/desktopInteractiveMirror")
        self.assertEqual(extension["platformAdoption"]["macos"]["decision"], "IMPLEMENT")
        self.assertEqual(extension["platformAdoption"]["windows"]["decision"], "IMPLEMENT")
        self.assertEqual(extension["linux"]["decision"], "EXCLUDED_NON_CLIENT")
        self.assertIn(
            "mac/Sources/SuperconnectDesignSystem/ReceiverDisplayModeContract.generated.swift",
            authority["platformAdoption"]["macos"]["implementationPaths"],
        )

    def test_experience_semantics_generator_accepts_positive_contract(self) -> None:
        temporary, root = self.receiver_display_generator_fixture(lambda _: None)
        self.addCleanup(temporary.cleanup)
        result = self.run_receiver_display_generator(root)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("ReceiverExperienceCopyKeys", (
            root / "android/app/src/main/kotlin/com/superconnect/receiver/"
            "ReceiverDisplayModeContract.generated.kt"
        ).read_text(encoding="utf-8"))

    def test_experience_semantics_generator_rejects_missing_required_key(self) -> None:
        def remove_key(authority: dict) -> None:
            authority["experienceSemantics"]["copyKeys"]["capture"].remove("againStart")

        temporary, root = self.receiver_display_generator_fixture(remove_key)
        self.addCleanup(temporary.cleanup)
        result = self.run_receiver_display_generator(root)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("experience semantics required copy keys", result.stderr)

    def test_experience_semantics_generator_rejects_duplicate_key(self) -> None:
        def duplicate_key(authority: dict) -> None:
            authority["experienceSemantics"]["copyKeys"]["session"].append("devices")

        temporary, root = self.receiver_display_generator_fixture(duplicate_key)
        self.addCleanup(temporary.cleanup)
        result = self.run_receiver_display_generator(root)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("experience semantics copy keys", result.stderr)

    def test_experience_semantics_generator_rejects_invalid_key_and_rule(self) -> None:
        def mutate(authority: dict) -> None:
            authority["experienceSemantics"]["copyKeys"]["navigation"][0] = "send-this-device"

        temporary, root = self.receiver_display_generator_fixture(mutate)
        self.addCleanup(temporary.cleanup)
        result = self.run_receiver_display_generator(root)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("experience semantics copy keys", result.stderr)

        def invalid_rule(authority: dict) -> None:
            authority["experienceSemantics"]["rules"]["stopEndsSession"] = "true"

        temporary_rule, root_rule = self.receiver_display_generator_fixture(invalid_rule)
        self.addCleanup(temporary_rule.cleanup)
        result_rule = self.run_receiver_display_generator(root_rule)
        self.assertNotEqual(result_rule.returncode, 0)
        self.assertIn("experience semantics rules", result_rule.stderr)


if __name__ == "__main__":
    unittest.main()
