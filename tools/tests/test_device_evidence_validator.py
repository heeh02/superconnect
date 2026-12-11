#!/usr/bin/env python3
"""Fixture tests for the fail-closed device evidence validator."""

import copy
import hashlib
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
from release_manifest_v2 import create_manifest, manifest_sha256  # noqa: E402


ROOT = Path(__file__).resolve().parents[2]
VALIDATOR = ROOT / "tools" / "validate-device-evidence.py"
FIXTURES = ROOT / "tools" / "tests" / "fixtures" / "device-evidence"
RELEASE_FIXTURES = ROOT / "tools" / "tests" / "fixtures" / "release-manifest"
MANIFEST = RELEASE_FIXTURES / "release-manifest-v1.json"
TARGET_HASH = "541959b2746dfed74af02be6774a31872f1bffa452481ccf82a7fda9abbcbb25"


def run_validator(path, *extra, manifest=MANIFEST):
    return subprocess.run(
        [
            sys.executable,
            str(VALIDATOR),
            str(path),
            "--release-manifest",
            str(manifest),
            *extra,
        ],
        text=True,
        capture_output=True,
        check=False,
    )


def mutate(document, operations):
    result = copy.deepcopy(document)
    for operation in operations:
        cursor = result
        for component in operation["path"][:-1]:
            cursor = cursor[component]
        leaf = operation["path"][-1]
        if operation["op"] == "set":
            cursor[leaf] = operation["value"]
        elif operation["op"] == "delete":
            del cursor[leaf]
        else:
            raise AssertionError("unknown fixture operation: %s" % operation["op"])
    return result


class DeviceEvidenceValidatorTests(unittest.TestCase):
    def test_versioned_schema_is_checked_in_and_parseable(self):
        schema_path = ROOT / "qa" / "contracts" / "device-evidence-v1.schema.json"
        with schema_path.open(encoding="utf-8") as source:
            schema = json.load(source)
        self.assertEqual("Superconnect device evidence v1", schema["title"])
        self.assertEqual(1, schema["properties"]["contract"]["properties"]["version"]["const"])
        release_required = schema["properties"]["releaseSet"]["required"]
        self.assertIn("manifestSha256", release_required)
        self.assertIn("companionCompatibilityId", release_required)

    def test_periodic_and_explicit_static_evidence_pass(self):
        for name in ("pass-periodic.json", "pass-static.json"):
            with self.subTest(name=name):
                result = run_validator(FIXTURES / name, "--expected-platform", "harmonyos")
                self.assertEqual(0, result.returncode, result.stderr)
                self.assertIn("device-evidence-valid contract=v1", result.stdout)

    def test_latency_claim_gate_requires_real_presentation_feedback(self):
        unavailable = run_validator(
            FIXTURES / "pass-static.json", "--expected-platform", "harmonyos",
            "--require-presented",
        )
        self.assertEqual(1, unavailable.returncode)
        self.assertIn("code=presented-required", unavailable.stderr)
        document = json.loads((FIXTURES / "pass-static.json").read_text(encoding="utf-8"))
        for sample in document["observation"]["samples"]:
            sample["pipeline"]["presented"] = {
                "status": "measured", "count": 1, "source": "displayFeedback"
            }
        with tempfile.TemporaryDirectory(prefix="sc-presented-evidence-") as directory:
            path = Path(directory) / "evidence.json"
            path.write_text(json.dumps(document), encoding="utf-8")
            measured = run_validator(
                path, "--expected-platform", "harmonyos", "--require-presented"
            )
            measured_without_claim = run_validator(
                path, "--expected-platform", "harmonyos"
            )
        self.assertEqual(1, measured.returncode)
        self.assertIn("code=harmony-platform-presentation-unsupported", measured.stderr)
        self.assertEqual(1, measured_without_claim.returncode)
        self.assertIn(
            "code=harmony-platform-presentation-unsupported", measured_without_claim.stderr
        )
        for sample in document["observation"]["samples"]:
            sample["pipeline"]["presented"]["count"] = 0
        with tempfile.TemporaryDirectory(prefix="sc-zero-presented-") as directory:
            zero_path = Path(directory) / "evidence.json"
            zero_path.write_text(json.dumps(document), encoding="utf-8")
            zero = run_validator(
                zero_path, "--expected-platform", "harmonyos", "--require-presented"
            )
        self.assertEqual(1, zero.returncode)
        self.assertIn("code=harmony-platform-presentation-unsupported", zero.stderr)

    def test_paid_standard_v2_release_set_is_accepted(self):
        with tempfile.TemporaryDirectory(prefix="sc-standard-device-evidence-") as directory:
            root = Path(directory)
            artifacts = root / "artifacts"
            mac = artifacts / "mac-standard.app"
            mac.mkdir(parents=True)
            (mac / "Contents.txt").write_text("mac\n", encoding="utf-8")
            harmony = artifacts / "harmony-standard.hap"
            harmony.write_bytes(b"harmony\n")
            def artifact(name, platform, bundle, roles, scheme):
                return {
                    "name": name,
                    "file": "artifacts/" + ("mac-standard.app" if platform == "macos" else "harmony-standard.hap"),
                    "platform": platform,
                    "roles": roles,
                    "edition": "standard",
                    "bundleId": bundle,
                    "version": "1.0.0",
                    "build": "1",
                    "capabilities": ["authenticated-records", "tcp"],
                    "productMarkers": ["sc_%s_standard_composition_v1" % ("mac" if platform == "macos" else "harmony")],
                    "signing": {"scheme": scheme, "certificateSha256": "a" * 64, "verified": True},
                }
            draft = {
                "release": {"id": "standard-1", "gitSha": "1" * 40, "dirty": False,
                            "createdAtUtc": "2026-08-16T00:00:00Z", "version": "1.0.0", "build": "1"},
                "commercial": {"edition": "standard", "storefront": "appgallery",
                               "salesModel": "paid-download", "currency": "CNY",
                               "priceMinor": 600, "listingId": "listing-1"},
                "compatibility": {"companionCompatibilityId": "sc-core1-frame1-auth1-record1-cap1",
                                  "coreAbi": 1, "protocol": {"frame": 1, "auth": "SC-AUTH-v1",
                                  "record": "SC-RECORD-v1", "capability": 1}},
                "artifacts": [artifact("mac-standard", "macos", "com.superconnect.mac", ["sender"], "codesign"),
                              artifact("harmony-standard", "harmonyos", "com.superconnect.pad", ["receiver"], "harmony-profile")],
            }
            draft_path = root / "draft.json"
            manifest_path = root / "release-manifest-v2.json"
            draft_path.write_text(json.dumps(draft), encoding="utf-8")
            manifest = create_manifest(draft_path, manifest_path)
            selected = [
                {"name": item["name"], "role": item["roles"][0], "platform": item["platform"],
                 "edition": item["edition"], "bundleId": item["bundleId"], "sha256": item["sha256"]}
                for item in manifest["artifacts"]
            ]
            manifest_digest = manifest_sha256(manifest_path)
            canonical = {"artifacts": sorted(selected, key=lambda item: (
                item["role"], item["platform"], item["edition"], item["name"], item["sha256"])),
                "companionCompatibilityId": draft["compatibility"]["companionCompatibilityId"],
                "id": draft["release"]["id"], "manifestSha256": manifest_digest}
            evidence = json.loads((FIXTURES / "pass-periodic.json").read_text(encoding="utf-8"))
            evidence["releaseSet"] = {"id": draft["release"]["id"],
                "manifestSha256": manifest_digest,
                "sha256": hashlib.sha256(json.dumps(canonical, separators=(",", ":"), sort_keys=True).encode()).hexdigest(),
                "companionCompatibilityId": draft["compatibility"]["companionCompatibilityId"],
                "artifacts": selected}
            evidence_path = root / "evidence.json"
            evidence_path.write_text(json.dumps(evidence), encoding="utf-8")
            result = run_validator(evidence_path, "--expected-platform", "harmonyos", manifest=manifest_path)
            self.assertEqual(0, result.returncode, result.stderr)

    def test_device_target_hash_is_bound_without_exposing_raw_target(self):
        evidence = FIXTURES / "pass-periodic.json"
        success = run_validator(evidence, "--expected-device-sha256", TARGET_HASH)
        self.assertEqual(0, success.returncode, success.stderr)
        mismatch = run_validator(evidence, "--expected-device-sha256", "d" * 64)
        self.assertEqual(1, mismatch.returncode)
        self.assertIn("code=device-target", mismatch.stderr)

    def test_v1_cannot_be_presented_as_android_collector_evidence(self):
        document = json.loads((FIXTURES / "pass-periodic.json").read_text(encoding="utf-8"))
        document["device"]["platform"] = "android"
        with tempfile.TemporaryDirectory(prefix="sc-device-evidence-v1-android-") as directory:
            path = Path(directory) / "evidence.json"
            path.write_text(json.dumps(document), encoding="utf-8")
            result = run_validator(path)
        self.assertEqual(1, result.returncode)
        self.assertIn("code=android-v2-required", result.stderr)

    def test_every_fail_fixture_is_rejected_with_its_named_reason(self):
        with (FIXTURES / "fail-cases.json").open(encoding="utf-8") as source:
            cases = json.load(source)["cases"]
        self.assertGreaterEqual(len(cases), 23)
        with tempfile.TemporaryDirectory(prefix="sc-device-evidence-") as directory:
            temporary = Path(directory)
            for case in cases:
                with self.subTest(name=case["name"]):
                    with (FIXTURES / case["base"]).open(encoding="utf-8") as source:
                        document = json.load(source)
                    document = mutate(document, case["operations"])
                    path = temporary / (case["name"] + ".json")
                    with path.open("w", encoding="utf-8") as destination:
                        json.dump(document, destination)
                    result = run_validator(path)
                    self.assertEqual(1, result.returncode, result.stdout + result.stderr)
                    self.assertIn(
                        "device-evidence-invalid code=" + case["expectedCode"],
                        result.stderr,
                    )

    def test_missing_file_never_passes(self):
        result = run_validator(FIXTURES / "does-not-exist.json")
        self.assertEqual(1, result.returncode)
        self.assertIn("code=evidence-missing", result.stderr)

    def test_missing_release_manifest_never_passes(self):
        result = subprocess.run(
            [
                sys.executable,
                str(VALIDATOR),
                str(FIXTURES / "pass-periodic.json"),
                "--release-manifest",
                str(RELEASE_FIXTURES / "does-not-exist.json"),
            ],
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(1, result.returncode)
        self.assertIn("code=release-manifest-missing", result.stderr)

    def test_changed_physical_artifact_never_passes(self):
        with tempfile.TemporaryDirectory(prefix="sc-release-evidence-") as directory:
            copied = Path(directory) / "release-manifest"
            shutil.copytree(RELEASE_FIXTURES, copied)
            (copied / "artifacts" / "harmony-vip.bin").write_bytes(b"changed\n")
            result = subprocess.run(
                [
                    sys.executable,
                    str(VALIDATOR),
                    str(FIXTURES / "pass-periodic.json"),
                    "--release-manifest",
                    str(copied / "release-manifest-v1.json"),
                ],
                text=True,
                capture_output=True,
                check=False,
            )
        self.assertEqual(1, result.returncode)
        self.assertIn("code=release-manifest-artifact-hash", result.stderr)


if __name__ == "__main__":
    unittest.main()
