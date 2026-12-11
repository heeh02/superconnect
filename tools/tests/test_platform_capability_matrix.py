#!/usr/bin/env python3
"""Negative fixtures for generated platform effect and directed compatibility facts."""

from __future__ import annotations

import copy
import importlib.util
import json
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "platform_matrix", ROOT / "tools/generate_platform_capability_matrix.py"
)
MATRIX = importlib.util.module_from_spec(SPEC)
assert SPEC and SPEC.loader
SPEC.loader.exec_module(MATRIX)


class PlatformCapabilityMatrixTests(unittest.TestCase):
    def setUp(self) -> None:
        self.value = json.loads(
            (ROOT / "architecture/platform-effect-matrix-v1.json").read_text()
        )

    def test_checked_in_matrix_is_derived_and_has_no_device_claim(self) -> None:
        MATRIX.verify(self.value)
        ready = [item for item in MATRIX.derive(self.value) if item["status"] == "HOST_COMPATIBLE"]
        self.assertEqual(25, len(ready))
        self.assertEqual(20, sum(item["source"] != item["receiver"] for item in ready))
        self.assertFalse(any(item["deviceEvidence"] for item in ready))
        directions = {(item["source"], item["receiver"]) for item in ready}
        for source in MATRIX.PLATFORMS:
            for receiver in MATRIX.PLATFORMS:
                self.assertIn((source, receiver), directions)

    def test_windows_source_is_only_the_implemented_mirror_profile(self) -> None:
        windows = self.value["platformFacts"]["windows"]
        self.assertTrue(windows["capture"] and windows["encode"])
        self.assertFalse(windows["inputInject"] or windows["udp"] or windows["deviceEvidence"])
        profiles = windows["sessionProfiles"]["source"]
        self.assertEqual(1, len(profiles))
        self.assertEqual("capability-intent-v2", profiles[0]["wire"])
        for field, expected in {
            "sourceTopologies": ["mirror"], "sinkPresentations": ["windowed"],
            "inputPolicies": ["view-only"], "transportPreferences": ["reliable"],
            "topologies": ["direct"], "recordVersions": [1], "frameMetaVersions": [2],
        }.items():
            self.assertEqual(expected, profiles[0][field])

    def test_profiles_resolve_real_wire_and_six_axis_intersection(self) -> None:
        rows = {
            (item["source"], item["receiver"]): item
            for item in MATRIX.derive(self.value, "1" * 40)
        }
        mac_ipad = rows[("macos", "ipados")]
        self.assertEqual("HOST_COMPATIBLE", mac_ipad["status"])
        intent = next(profile for profile in mac_ipad["compatibleProfiles"]
                      if profile["wire"] == "capability-intent-v2")
        legacy = next(profile for profile in mac_ipad["compatibleProfiles"]
                      if profile["wire"] == "capability-v1")
        self.assertEqual(["view-only"], intent["inputPolicies"])
        self.assertEqual(["extend"], legacy["sourceTopologies"])
        self.assertNotIn("inputPolicies", legacy)
        android_windows = rows[("android", "windows")]
        self.assertEqual("HOST_COMPATIBLE", android_windows["status"])
        self.assertEqual(["view-only"], android_windows["compatibleProfiles"][0]["inputPolicies"])

    def test_role_requires_matching_session_profile(self) -> None:
        candidate = copy.deepcopy(self.value)
        candidate["platformFacts"]["android"]["sessionProfiles"]["source"] = []
        with self.assertRaisesRegex(MATRIX.MatrixError, "platform_matrix_role_profiles"):
            MATRIX.verify(candidate)

    def test_unknown_or_incomplete_profile_is_rejected(self) -> None:
        for mutation in ("wire", "axis", "negotiated-axes"):
            candidate = copy.deepcopy(self.value)
            profile = candidate["platformFacts"]["android"]["sessionProfiles"]["source"][0]
            if mutation == "wire":
                profile["wire"] = "platform-private-v9"
            elif mutation == "negotiated-axes":
                profile["negotiatedAxes"] = ["sourceTopologies"]
            else:
                profile["inputPolicies"] = []
            with self.subTest(mutation=mutation), self.assertRaises(MATRIX.MatrixError):
                MATRIX.verify(candidate)

    def test_platform_profile_change_blocks_route_without_pair_override(self) -> None:
        candidate = copy.deepcopy(self.value)
        windows = candidate["platformFacts"]["windows"]["sessionProfiles"]["receiver"][0]
        windows["inputPolicies"] = ["remote-control"]
        rows = {
            (item["source"], item["receiver"]): item
            for item in MATRIX.derive(candidate, "1" * 40)
        }
        route = rows[("android", "windows")]
        self.assertEqual("UNSUPPORTED", route["status"])
        self.assertIn("session-profile-intersection", route["missing"])

    def test_record_or_frame_version_mismatch_blocks_route(self) -> None:
        for field in ("recordVersions", "frameMetaVersions"):
            candidate = copy.deepcopy(self.value)
            candidate["platformFacts"]["macos"]["sessionProfiles"]["receiver"][0][field] = [99]
            row = MATRIX.combination(
                "android", "macos", candidate["platformFacts"]
            )
            with self.subTest(field=field):
                self.assertEqual("UNSUPPORTED", row["status"])
                self.assertIn("session-profile-intersection", row["missing"])

    def test_ipados_legacy_source_fallback_is_recorded(self) -> None:
        profiles = self.value["platformFacts"]["ipados"]["sessionProfiles"]["source"]
        legacy = next(profile for profile in profiles if profile["wire"] == "capability-v1")
        self.assertEqual(["extend"], legacy["sourceTopologies"])
        self.assertEqual(["sourceTopologies", "transportPreferences"], legacy["negotiatedAxes"])

    def test_profile_order_does_not_change_derived_output(self) -> None:
        candidate = copy.deepcopy(self.value)
        for value in candidate["platformFacts"].values():
            value["sessionProfiles"]["source"].reverse()
            value["sessionProfiles"]["receiver"].reverse()
        self.assertEqual(
            MATRIX.derive(self.value, "1" * 40),
            MATRIX.derive(candidate, "1" * 40),
        )

    def test_manual_status_or_role_relabel_is_rejected(self) -> None:
        for mutation in ("status", "windows-source", "capability"):
            candidate = copy.deepcopy(self.value)
            if mutation == "status":
                candidate["directedCombinations"] = []
            elif mutation == "windows-source":
                candidate["platformFacts"]["windows"]["source"] = False
            else:
                candidate["directedCombinations"] = []
            with self.subTest(mutation=mutation), self.assertRaises(MATRIX.MatrixError):
                MATRIX.verify(candidate)

    def test_empty_capability_intersection_is_unsupported(self) -> None:
        candidate = copy.deepcopy(self.value)
        candidate["platformFacts"]["harmonyos"]["capabilities"] = ["unsupported-codec"]
        row = MATRIX.derive(candidate, "1" * 40)[1]
        self.assertEqual("UNSUPPORTED", row["status"])
        self.assertIn("capability-intersection", row["missing"])

    def test_role_claim_requires_matching_source_path(self) -> None:
        candidate = copy.deepcopy(self.value)
        candidate["platformFacts"]["windows"]["sourceEvidencePaths"] = []
        with self.assertRaisesRegex(MATRIX.MatrixError, "platform_matrix_role_evidence"):
            MATRIX.derive(candidate, "1" * 40)

    def test_report_stdout_is_json_only(self) -> None:
        completed = subprocess.run(
            ["python3", str(ROOT / "tools/generate_platform_capability_matrix.py"), "--report"],
            cwd=ROOT, check=False, capture_output=True, text=True,
        )
        self.assertEqual(0, completed.returncode)
        self.assertEqual(25, len(json.loads(completed.stdout)))
        self.assertEqual("", completed.stderr)

    def test_device_claim_requires_real_evidence_path(self) -> None:
        candidate = copy.deepcopy(self.value)
        candidate["platformFacts"]["macos"]["deviceEvidence"] = True
        with self.assertRaisesRegex(MATRIX.MatrixError, "platform_matrix_device_evidence"):
            MATRIX.verify(candidate)

    def test_generator_update_is_stable(self) -> None:
        with tempfile.TemporaryDirectory(prefix="sc-platform-matrix-") as directory:
            path = Path(directory) / "matrix.json"
            path.write_text(MATRIX.canonical(self.value), encoding="utf-8")
            document = MATRIX.load(path)
            first = MATRIX.canonical(MATRIX.derive(document, "1" * 40))
            self.assertEqual(first, MATRIX.canonical(MATRIX.derive(document, "1" * 40)))

    def test_old_source_device_evidence_is_rejected(self) -> None:
        with tempfile.TemporaryDirectory(dir=ROOT, prefix=".sc-matrix-evidence-") as directory:
            path = Path(directory) / "device.json"
            path.write_text(json.dumps({"sourceSha": "0" * 40}), encoding="utf-8")
            candidate = copy.deepcopy(self.value)
            relative = path.relative_to(ROOT).as_posix()
            candidate["platformFacts"]["macos"].update(
                deviceEvidence=True, evidencePaths=[relative]
            )
            with self.assertRaisesRegex(MATRIX.MatrixError, "platform_matrix_evidence_source_sha"):
                MATRIX.derive(candidate, "1" * 40)


if __name__ == "__main__":
    unittest.main()
