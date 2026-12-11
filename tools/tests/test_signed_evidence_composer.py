#!/usr/bin/env python3
"""Focused tests for the canonical signed-evidence composer."""

from __future__ import annotations

import hashlib
import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]
GATE_DIR = ROOT / "tools/gates"
sys.path.insert(0, str(GATE_DIR))
sys.path.insert(0, str(ROOT / "tools"))
SPEC = importlib.util.spec_from_file_location(
    "build_signed_evidence_tests", GATE_DIR / "build_signed_evidence.py"
)
assert SPEC and SPEC.loader
COMPOSER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(COMPOSER)


class SignedEvidenceComposerTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-signed-composer-")
        self.root = Path(self.temporary.name).resolve()
        self.source_sha = "2" * 40
        (self.root / "artifacts").mkdir()
        (self.root / "artifacts/mac.bin").write_bytes(b"mac artifact\n")
        (self.root / "artifacts/android.bin").write_bytes(b"android artifact\n")
        (self.root / "artifacts/harmony.bin").write_bytes(b"harmony artifact\n")
        (self.root / "raw-signing.log").write_bytes(b"operator signing log\n")

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def release(self, platform: str) -> dict:
        second = {
            "android": ("android.bin", "com.superconnect.receiver", "android-apk"),
            "harmonyos": ("harmony.bin", "com.superconnect.pad", "harmony-profile"),
        }[platform]
        artifacts = []
        for current, name, bundle, scheme in (
            ("macos", "mac.bin", "com.superconnect.mac", "codesign"),
            (platform, *second),
        ):
            path = self.root / "artifacts" / name
            artifacts.append({
                "name": current + "-standard",
                "file": "artifacts/" + name,
                "kind": "file",
                "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
                "platform": current,
                "roles": ["sender"] if current == "macos" else ["receiver"],
                "edition": "standard",
                "bundleId": bundle,
                "version": "1.0.0",
                "build": "1",
                "releaseBuild": "1",
                "capabilities": ["authenticated-records", "tcp"],
                "productMarkers": [
                    "sc_mac_standard_composition_v1"
                    if current == "macos"
                    else "sc_%s_standard_composition_v1" % current
                ],
                "coreAbis": [],
                "signing": {
                    "scheme": scheme,
                    "certificateSha256": ("a" if current == "macos" else "b") * 64,
                    "inspectionReceipt": "embedded/%s.json" % current,
                    "inspectionReceiptSha256": "c" * 64,
                    "verified": True,
                },
            })
        return {"release": {"gitSha": self.source_sha}, "artifacts": artifacts}

    def prepare(self, platform: str) -> dict:
        release = self.release(platform)
        manifest = self.root / "release-manifest-v3.json"
        manifest.write_text(json.dumps(release, sort_keys=True), encoding="utf-8")
        return release

    def binding(self, platform: str) -> dict[str, str]:
        return {
            "inspectorId": "official-%s-release-reinspection-v1" % platform,
            "inspectorDigest": ("d" if platform == "android" else "e") * 64,
        }

    def identity(self, platform: str, release: dict) -> dict:
        artifact = next(item for item in release["artifacts"] if item["platform"] == platform)
        identity = {
            "sha256": artifact["sha256"],
            "bundleId": artifact["bundleId"],
            "version": artifact["version"],
            "build": artifact["build"],
            "signerSha256": artifact["signing"]["certificateSha256"],
        }
        if platform != "macos":
            identity.update({
                "versionCode": "1",
                "capabilities": artifact["capabilities"],
                "productMarkers": artifact["productMarkers"],
                "roles": artifact["roles"],
            })
        return identity

    def compose(self, platform: str, *, validation_status: int = 0):
        release = self.prepare(platform)

        def reinspect(name, _path, _source, _signer):
            return 0, self.identity(name, release)

        with mock.patch.object(COMPOSER, "_current_source_sha", return_value=self.source_sha):
            with mock.patch.object(COMPOSER, "load_release", return_value=release):
                with mock.patch.object(COMPOSER, "inspector_binding", side_effect=self.binding):
                    with mock.patch.object(COMPOSER, "official_reinspect", side_effect=reinspect):
                        with mock.patch.object(
                            COMPOSER, "validate_signed", return_value=validation_status
                        ) as validate:
                            result = COMPOSER.compose_signed_evidence(
                                self.root,
                                Path("release-manifest-v3.json"),
                                [Path("raw-signing.log")],
                            )
        return result, validate

    def test_composes_derived_mac_android_descriptor(self) -> None:
        (output, document), validate = self.compose("android")
        self.assertEqual("signed/android.json", output.relative_to(self.root).as_posix())
        self.assertEqual(["macos", "android"], document["metadata"]["platforms"])
        self.assertEqual(1, validate.call_count)
        self.assertEqual(["macos", "android"], validate.call_args.args[3])
        self.assertEqual(
            {
                "release-manifest",
                "raw-log-signing",
                "artifact-inspection-macos",
                "artifact-inspection-android",
            },
            {item["id"] for item in document["files"]},
        )
        for platform in ("macos", "android"):
            ref = next(item for item in document["files"] if item["id"] == "artifact-inspection-" + platform)
            receipt = json.loads((self.root / ref["path"]).read_text())
            self.assertEqual("superconnect.artifact-inspection", receipt["contract"]["name"])
            self.assertEqual(self.source_sha, receipt["sourceSha"])
            self.assertEqual(self.binding(platform)["inspectorId"], receipt["inspectorId"])

    def test_composes_mac_harmony_with_default_descriptor_name(self) -> None:
        (output, document), _validate = self.compose("harmonyos")
        self.assertEqual("signed/mac-harmony.json", output.relative_to(self.root).as_posix())
        self.assertEqual(["macos", "harmonyos"], document["metadata"]["platforms"])

    def test_ipados_default_descriptor_name_is_platform_specific(self) -> None:
        self.assertEqual(
            Path("signed/ipados.json"), COMPOSER._default_output(("macos", "ipados"))
        )

    def test_current_source_sha_rejects_dirty_formal_tree(self) -> None:
        completed = subprocess.CompletedProcess(
            ["git"], 0, stdout=self.source_sha + "\n", stderr=""
        )
        with mock.patch.object(COMPOSER.subprocess, "run", return_value=completed):
            with mock.patch.object(
                COMPOSER,
                "verify_formal_tree",
                side_effect=COMPOSER.runner.GateContractError("formal-untracked-files"),
            ) as verify:
                with self.assertRaisesRegex(COMPOSER.SignedEvidenceError, "formal-untracked-files"):
                    COMPOSER._current_source_sha()
        verify.assert_called_once_with(COMPOSER.ROOT, self.source_sha)

    def test_windows_platform_requires_cross_host_attestation_before_writing(self) -> None:
        release = self.release("android")
        release["artifacts"][1]["platform"] = "windows"
        path = self.root / "release-manifest-v3.json"
        path.write_text(json.dumps(release), encoding="utf-8")
        with mock.patch.object(COMPOSER, "_current_source_sha", return_value=self.source_sha):
            with mock.patch.object(COMPOSER, "load_release", return_value=release), \
                    self.assertRaisesRegex(COMPOSER.SignedEvidenceError, "Windows requires attestation"):
                COMPOSER.compose_signed_evidence(
                    self.root, Path("release-manifest-v3.json"), [Path("raw-signing.log")]
                )
        self.assertFalse((self.root / "signed").exists())

    def test_failed_final_validation_removes_new_receipts_and_descriptor(self) -> None:
        with self.assertRaisesRegex(COMPOSER.SignedEvidenceError, "validator exit=75"):
            self.compose("android", validation_status=75)
        self.assertFalse((self.root / "signed/android.json").exists())
        self.assertFalse(list((self.root / "inspections").glob("gate/*.json")))

    def test_descriptor_hash_recheck_cleans_after_post_write_mutation(self) -> None:
        for relative in (Path("raw-signing.log"), Path("release-manifest-v3.json")):
            with self.subTest(relative=relative):
                original = None
                path = self.root / relative

                def mutate(root, gate, source_sha, *, path=path):
                    nonlocal original
                    original = path.read_bytes()
                    path.write_bytes(original + b"mutated-after-descriptor\n")
                    return real_loader(root, gate, source_sha)

                real_loader = COMPOSER.runner._load_evidence_descriptor
                try:
                    with mock.patch.object(
                        COMPOSER.runner, "_load_evidence_descriptor", side_effect=mutate
                    ):
                        with self.assertRaisesRegex(COMPOSER.runner.GateContractError, "content"):
                            self.compose("android")
                finally:
                    if original is not None:
                        path.write_bytes(original)
                self.assertFalse((self.root / "signed/android.json").exists())
                self.assertFalse(list((self.root / "inspections").glob("gate/*.json")))

    def test_preexisting_identical_receipts_survive_later_failure(self) -> None:
        release = self.prepare("android")
        receipts = {}
        for platform in ("macos", "android"):
            artifact = next(item for item in release["artifacts"] if item["platform"] == platform)
            identity = self.identity(platform, release)
            raw = COMPOSER._inspection_receipt(
                platform, self.source_sha, artifact, identity, self.binding(platform)
            )
            digest = COMPOSER.runner.sha256_bytes(raw)
            path = self.root / (
                "inspections/gate/%s-artifact-inspection-%s.json" % (platform, digest)
            )
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(raw)
            receipts[path] = raw

        with self.assertRaisesRegex(COMPOSER.SignedEvidenceError, "validator exit=75"):
            self.compose("android", validation_status=75)
        self.assertFalse((self.root / "signed/android.json").exists())
        for path, raw in receipts.items():
            self.assertEqual(raw, path.read_bytes())


if __name__ == "__main__":
    unittest.main()
