#!/usr/bin/env python3
"""Android signed-artifact reinspection and release-set fixtures."""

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
from gate_runner_test_support import (  # noqa: E402
    EVIDENCE_VALIDATOR,
    RUNNER,
    create_manifest,
    write_json,
)


MODULE_PATH = GATE_DIR / "signed_reinspection.py"
SPEC = importlib.util.spec_from_file_location("signed_reinspection_tests", MODULE_PATH)
assert SPEC and SPEC.loader
REINSPECTION = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(REINSPECTION)
ANDROID_CLI_SPEC = importlib.util.spec_from_file_location(
    "verify_android_release_artifact_tests",
    ROOT / "tools/verify-android-release-artifact.py",
)
assert ANDROID_CLI_SPEC and ANDROID_CLI_SPEC.loader
ANDROID_CLI = importlib.util.module_from_spec(ANDROID_CLI_SPEC)
ANDROID_CLI_SPEC.loader.exec_module(ANDROID_CLI)


class AndroidReinspectionBindingTests(unittest.TestCase):
    """Android-specific source, tool, and CLI binding tests."""

    @staticmethod
    def tool_rows(platform: str, digest: str = "a" * 64):
        return [{
            "id": platform + "-fixture-tool",
            "path": "/fixed/" + platform + "/tool",
            "sha256": digest,
            "size": 123,
            "executable": True,
        }]

    def test_android_source_bundle_has_dedicated_inspector_identity(self) -> None:
        binding = REINSPECTION.inspector_binding(
            "android", tool_identity_provider=lambda platform: self.tool_rows(platform)
        )
        self.assertEqual(
            "official-android-release-reinspection-v1", binding["inspectorId"]
        )
        self.assertIn(
            "tools/verify-android-release-artifact.py",
            {row["path"] for row in binding["sources"]},
        )

    def test_signed_platform_sets_are_wired_to_dedicated_inspectors(self) -> None:
        self.assertEqual(
            {
                frozenset({"macos", "harmonyos"}),
                frozenset({"macos", "android"}),
                frozenset({"macos", "ipados"}),
            },
            set(REINSPECTION.SUPPORTED_REINSPECTION_COMBINATIONS),
        )

    def test_android_reinspect_dispatches_to_explicit_release_verifier(self) -> None:
        paths = {
            "android_home": Path("/fixed/android-sdk"),
            "java_home": Path("/fixed/jbr"),
            "java": Path("/fixed/jbr/bin/java"),
            "apksigner": Path("/fixed/android-sdk/build-tools/35.0.0/apksigner"),
            "aapt2": Path("/fixed/android-sdk/build-tools/35.0.0/aapt2"),
            "dexdump": Path("/fixed/android-sdk/build-tools/35.0.0/dexdump"),
            "llvm_nm": Path("/fixed/android-sdk/ndk/27.2.12479018/llvm-nm"),
            "ripgrep": Path("/fixed/pinned-ripgrep/rg"),
            "composition_gate": Path("/repo/tools/check-android-product-compositions.sh"),
        }
        identity = {
            "sha256": "a" * 64,
            "bundleId": "com.superconnect.receiver",
            "version": "1.0.0",
            "build": "1000003",
            "versionCode": "1000003",
            "signerSha256": "b" * 64,
            "capabilities": ["authenticated-records"],
            "productMarkers": ["sc_android_standard_composition_v1"],
            "roles": ["receiver"],
        }
        completed = subprocess.CompletedProcess(
            ["python3"], 0, stdout=json.dumps(identity), stderr=""
        )
        with mock.patch.object(REINSPECTION, "_android_paths", return_value=paths):
            with mock.patch.object(
                REINSPECTION, "_resolved_python3", return_value=Path("/fixed/python3")
            ):
                with mock.patch.object(
                    REINSPECTION.subprocess, "run", return_value=completed
                ) as run:
                    code, result = REINSPECTION.official_reinspect(
                        "android", Path("/fixed/artifact.apk"), "2" * 40, "b" * 64
                    )
        self.assertEqual(0, code)
        self.assertEqual(identity, result)
        argv = run.call_args.args[0]
        self.assertIn(
            str(REINSPECTION.ROOT / "tools/verify-android-release-artifact.py"), argv
        )
        self.assertIn("--android-home", argv)
        self.assertIn("/fixed/android-sdk", argv)
        self.assertIn("--llvm-nm", argv)
        self.assertIn("--ripgrep", argv)
        self.assertIn("/fixed/pinned-ripgrep/rg", argv)
        self.assertNotIn("PYTHONPATH", run.call_args.kwargs["env"])

    def test_android_cli_identity_matches_reinspection_contract(self) -> None:
        raw = {
            "sha256": "a" * 64,
            "bundleId": "com.superconnect.receiver",
            "version": "1.0.0",
            "build": "1000003",
            "signerSha256": "b" * 64,
            "capabilities": ["authenticated-records"],
            "productMarkers": ["sc_android_standard_composition_v1"],
            "roles": ["receiver"],
            "coreMemberSha256": "c" * 64,
        }
        identity = ANDROID_CLI.public_identity(raw)
        self.assertEqual(
            set(ANDROID_CLI.PUBLIC_IDENTITY_KEYS) | {"versionCode"},
            set(identity),
        )
        self.assertNotIn("coreMemberSha256", identity)
        artifact = {
            "sha256": raw["sha256"],
            "bundleId": raw["bundleId"],
            "version": raw["version"],
            "build": raw["build"],
            "capabilities": raw["capabilities"],
            "productMarkers": raw["productMarkers"],
            "roles": raw["roles"],
            "signing": {"certificateSha256": raw["signerSha256"]},
        }
        REINSPECTION.require_reinspected_identity("android", identity, artifact)
        with self.assertRaises(REINSPECTION.runner.GateContractError):
            REINSPECTION.require_reinspected_identity(
                "android", {**identity, "coreMemberSha256": "c" * 64}, artifact
            )


class AndroidSignedEvidenceTests(unittest.TestCase):
    """Android release-set fixtures owned by the signed reinspection test module."""

    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-signed-android-evidence-")
        self.root = Path(self.temporary.name)
        self.source_sha = "2" * 40
        self.platforms = ["macos", "android"]
        (self.root / "artifacts").mkdir()
        (self.root / "artifacts/mac.bin").write_bytes(b"mac artifact\n")
        (self.root / "artifacts/android.bin").write_bytes(b"android artifact\n")
        (self.root / "raw.log").write_bytes(b"formal signing log\n")
        self.draft = self.root / "draft.json"
        self.release = self.root / "release.json"
        write_json(self.draft, self.release_draft())
        create_manifest(self.draft, self.release)
        self.write_inspections(self_reported=True)
        self.bundle = self.root / "signed/android.json"
        self.write_bundle()

    def tearDown(self) -> None:
        self.temporary.cleanup()

    @staticmethod
    def artifact(name: str, platform: str, bundle: str, role: str) -> dict:
        return {
            "name": name,
            "file": f"artifacts/{name}.bin",
            "platform": platform,
            "roles": [role],
            "edition": "standard",
            "bundleId": bundle,
            "version": "1.0.0",
            "build": "1",
            "capabilities": ["authenticated-records", "tcp"],
            "productMarkers": [
                "sc_android_standard_composition_v1"
                if platform == "android"
                else "sc_mac_standard_composition_v1"
            ],
            "signing": {
                "scheme": "android-apk" if platform == "android" else "codesign",
                "certificateSha256": "a" * 64,
                "verified": True,
            },
        }

    def release_draft(self) -> dict:
        return {
            "release": {
                "id": "fixture-android-signed-1",
                "gitSha": self.source_sha,
                "dirty": False,
                "createdAtUtc": "2026-08-30T00:00:00Z",
                "version": "1.0.0",
                "build": "1",
            },
            "commercial": {
                "edition": "standard",
                "storefront": "appgallery",
                "salesModel": "paid-download",
                "currency": "CNY",
                "priceMinor": 600,
                "listingId": "fixture-android-listing",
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
                self.artifact("mac", "macos", "com.superconnect.mac", "sender"),
                self.artifact(
                    "android", "android", "com.superconnect.receiver", "receiver"
                ),
            ],
        }

    def binding(self, platform: str) -> dict:
        return {
            "inspectorId": f"official-{platform}-fixture-reinspection-v1",
            "inspectorDigest": ("c" if platform == "macos" else "d") * 64,
        }

    def write_inspections(self, *, self_reported: bool) -> None:
        release = json.loads(self.release.read_text())
        for artifact in release["artifacts"]:
            platform = artifact["platform"]
            inspector = (
                {"inspectorId": "self-reported-inspector", "inspectorDigest": "b" * 64}
                if self_reported
                else self.binding(platform)
            )
            write_json(
                self.root / f"inspection-{platform}.json",
                {
                    "contract": {"name": "superconnect.artifact-inspection", "version": 1},
                    "platform": platform,
                    "sourceSha": self.source_sha,
                    "artifactSha256": artifact["sha256"],
                    "signerSha256": "a" * 64,
                    **inspector,
                    "status": "PASS",
                },
            )

    def write_bundle(self) -> None:
        inspection_files = [
            {
                "id": "artifact-inspection-" + platform,
                "path": f"inspection-{platform}.json",
                "sha256": hashlib.sha256(
                    (self.root / f"inspection-{platform}.json").read_bytes()
                ).hexdigest(),
            }
            for platform in self.platforms
        ]
        write_json(
            self.bundle,
            {
                "contract": {"name": "superconnect.gate-evidence", "version": 1},
                "sourceSha": self.source_sha,
                "evidenceClass": "SIGNED",
                "files": [
                    {
                        "id": "release-manifest",
                        "path": self.release.relative_to(self.root).as_posix(),
                        "sha256": hashlib.sha256(self.release.read_bytes()).hexdigest(),
                    },
                    {
                        "id": "raw-log-signing",
                        "path": "raw.log",
                        "sha256": hashlib.sha256(
                            (self.root / "raw.log").read_bytes()
                        ).hexdigest(),
                    },
                    *inspection_files,
                ],
                "metadata": {
                    "platforms": self.platforms,
                    "expectedSignerSha256": {
                        platform: "a" * 64 for platform in self.platforms
                    },
                },
            },
        )

    def direct_inputs(self) -> tuple[dict, dict[ str, Path]]:
        document = json.loads(self.bundle.read_text())
        return document, EVIDENCE_VALIDATOR.file_map(document, self.root)

    @staticmethod
    def identity_for(artifact: dict) -> dict:
        identity = {
            "sha256": artifact["sha256"],
            "bundleId": artifact["bundleId"],
            "version": artifact["version"],
            "build": artifact["build"],
            "signerSha256": artifact["signing"]["certificateSha256"],
        }
        if artifact["platform"] == "android":
            identity.update(
                {
                    "versionCode": artifact["build"],
                    "capabilities": artifact["capabilities"],
                    "productMarkers": artifact["productMarkers"],
                    "roles": artifact["roles"],
                }
            )
        return identity

    def test_android_signed_release_manifest_shape_uses_v3_verifier(self) -> None:
        v3 = {
            "contract": {"name": "superconnect.release-manifest", "version": 3},
            "release": {
                "id": "fixture-v3-android",
                "gitSha": self.source_sha,
                "dirty": False,
                "createdAtUtc": "2026-08-30T00:00:00Z",
                "version": "1.0.0",
                "build": "1",
            },
            "commercial": {
                "contractId": "SC-COMMERCIAL-OFFERINGS-v1",
                "edition": "standard",
                "storefront": "appgallery",
                "platform": "android",
                "offerId": "supporter-6",
                "grant": "supporter",
                "salesModel": "one-time-digital-grant",
                "currency": "CNY",
                "priceMinor": 600,
                "priceObservationSha256": "b" * 64,
                "productId": "com.superconnect.commercial.supporter6.v1",
                "listingId": "fixture-android-listing",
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
                {
                    "name": "mac-standard",
                    "file": "artifacts/mac.bin",
                    "kind": "file",
                    "sha256": "c" * 64,
                    "platform": "macos",
                    "roles": ["sender"],
                    "edition": "standard",
                    "bundleId": "com.superconnect.mac",
                    "version": "1.0.0",
                    "build": "1",
                    "releaseBuild": "1",
                    "capabilities": ["authenticated-records", "tcp"],
                    "productMarkers": ["sc_mac_standard_composition_v1"],
                    "coreAbis": [{
                        "target": "aarch64-apple-darwin",
                        "variant": "full",
                        "identity": "a" * 16,
                    }],
                    "signing": {
                        "scheme": "codesign",
                        "certificateSha256": "a" * 64,
                        "inspectionReceipt": "inspections/mac.json",
                        "inspectionReceiptSha256": "d" * 64,
                        "verified": True,
                    },
                },
                {
                    "name": "android-standard",
                    "file": "artifacts/android.bin",
                    "kind": "file",
                    "sha256": "e" * 64,
                    "platform": "android",
                    "roles": ["receiver"],
                    "edition": "standard",
                    "bundleId": "com.superconnect.receiver",
                    "version": "1.0.0",
                    "build": "1",
                    "releaseBuild": "1",
                    "capabilities": ["authenticated-records", "tcp"],
                    "productMarkers": ["sc_android_standard_composition_v1"],
                    "coreAbis": [{
                        "target": "aarch64-linux-android",
                        "variant": "full",
                        "identity": "b" * 16,
                    }],
                    "signing": {
                        "scheme": "android-apk",
                        "certificateSha256": "a" * 64,
                        "inspectionReceipt": "inspections/android.json",
                        "inspectionReceiptSha256": "f" * 64,
                        "verified": True,
                    },
                },
            ],
        }
        path = self.root / "release-v3.json"
        write_json(path, v3)
        with mock.patch.object(EVIDENCE_VALIDATOR, "run_checked", return_value=0) as run:
            loaded = EVIDENCE_VALIDATOR.load_release(
                path, self.source_sha, {"macos", "android"}
            )
        self.assertEqual(3, loaded["contract"]["version"])
        self.assertEqual(
            str(ROOT / "tools/release_manifest_v3.py"), run.call_args.args[0][1]
        )

    def test_android_platform_requires_bound_official_inspection(self) -> None:
        document, files = self.direct_inputs()
        with mock.patch.object(
            EVIDENCE_VALIDATOR, "load_release", return_value=json.loads(self.release.read_text())
        ):
            with self.assertRaisesRegex(
                RUNNER.GateContractError, "signed-inspector-source-binding:macos"
            ):
                EVIDENCE_VALIDATOR.validate_signed(
                    document, files, self.source_sha, self.platforms
                )

    def test_android_signed_evidence_reinspection_fixture(self) -> None:
        self.write_inspections(self_reported=False)
        self.write_bundle()
        bindings = {platform: self.binding(platform) for platform in self.platforms}
        document, files = self.direct_inputs()
        release = json.loads(self.release.read_text())
        artifacts = {item["platform"]: item for item in release["artifacts"]}
        calls = []

        def reinspect(platform, path, source_sha, signer_sha256):
            calls.append((platform, path, source_sha, signer_sha256))
            return 0, self.identity_for(artifacts[platform])

        with mock.patch.object(EVIDENCE_VALIDATOR, "load_release", return_value=release):
            status = EVIDENCE_VALIDATOR.validate_signed(
                document,
                files,
                self.source_sha,
                self.platforms,
                reinspect=reinspect,
                binding_resolver=lambda platform: bindings[platform],
            )
        self.assertEqual(0, status)
        self.assertEqual(self.platforms, [call[0] for call in calls])




if __name__ == "__main__":
    unittest.main()
