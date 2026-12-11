#!/usr/bin/env python3
"""Contract fixtures for collector-produced Android device evidence v2."""

from __future__ import annotations

import copy
import hashlib
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
VALIDATOR = ROOT / "tools" / "validate-android-device-evidence-v2.py"
MANIFEST_TOOL = ROOT / "tools" / "release_manifest_v2.py"
SCHEMA = ROOT / "qa" / "contracts" / "android-device-evidence-v2.schema.json"
PASS = ROOT / "tools" / "tests" / "fixtures" / "android-device-evidence-v2" / "pass.json"


def canonical(value):
    return json.dumps(value, ensure_ascii=False, allow_nan=False,
                      separators=(",", ":"), sort_keys=True).encode("utf-8")


def create_release(directory: Path) -> Path:
    artifacts = directory / "artifacts"
    artifacts.mkdir()
    contents = {
        "mac-standard.app": b"mac standard\n",
        "android-standard.apk": b"android standard final fixture\n",
    }
    for name, value in contents.items():
        (artifacts / name).write_bytes(value)

    def artifact(name, file, platform, roles, bundle, capabilities, marker, scheme, signer):
        return {
            "name": name, "file": "artifacts/" + file, "platform": platform,
            "roles": roles, "edition": "standard", "bundleId": bundle,
            "version": "1.0.0", "build": "3", "capabilities": capabilities,
            "productMarkers": [marker],
            "signing": {"scheme": scheme, "certificateSha256": signer, "verified": True},
        }

    draft = {
        "release": {
            "id": "android-evidence-v2-fixture", "gitSha": "1" * 40,
            "dirty": False, "createdAtUtc": "2026-08-12T00:00:00Z",
            "version": "1.0.0", "build": "3",
        },
        "commercial": {
            "edition": "standard", "storefront": "appgallery", "salesModel": "paid-download",
            "currency": "CNY", "priceMinor": 600, "listingId": "fixture-listing",
        },
        "compatibility": {
            "companionCompatibilityId": "sc-core1-frame1-auth1-cap1", "coreAbi": 1,
            "protocol": {"frame": 1, "auth": "SC-AUTH-v1", "record": "SC-RECORD-v1", "capability": 1},
        },
        "artifacts": [
            artifact("android-standard", "android-standard.apk", "android", ["receiver", "sender"],
                     "com.superconnect.receiver",
                     ["authenticated-records", "connection-recovery", "media-projection-source",
                      "tcp-receiver", "tcp-source", "view-only-source"],
                     "sc_android_standard_composition_v1", "android-apk", "3" * 64),
            artifact("mac-standard", "mac-standard.app", "macos", ["sender"],
                     "com.superconnect.mac", ["authenticated-records", "tcp-source"],
                     "sc_mac_standard_composition_v1", "codesign", "5" * 64),
        ],
    }
    draft_path = directory / "draft.json"
    manifest_path = directory / "release-manifest-v2.json"
    draft_path.write_text(json.dumps(draft), encoding="utf-8")
    result = subprocess.run(
        [sys.executable, str(MANIFEST_TOOL), "create", "--input", str(draft_path),
         "--output", str(manifest_path)], text=True, capture_output=True, check=False,
    )
    if result.returncode:
        raise AssertionError(result.stdout + result.stderr)
    return manifest_path


def bind_fixture(directory: Path, manifest_path: Path) -> Path:
    document = json.loads(PASS.read_text(encoding="utf-8"))
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    artifact = next(value for value in manifest["artifacts"] if value["name"] == "android-standard")
    selected = document["releaseSet"]["artifact"]
    for field in ("name", "platform", "edition", "bundleId", "version", "build", "sha256"):
        selected[field] = artifact[field]
    selected["roles"] = sorted(artifact["roles"])
    selected["capabilities"] = sorted(artifact["capabilities"])
    document["releaseSet"].update({
        "id": manifest["release"]["id"],
        "manifestSha256": hashlib.sha256(manifest_path.read_bytes()).hexdigest(),
        "companionCompatibilityId": manifest["compatibility"]["companionCompatibilityId"],
    })
    document["installed"]["apkSha256"] = artifact["sha256"]
    nonce = document["transcript"]["run"]["nonce"]
    document["collection"]["runNonceSha256"] = hashlib.sha256(bytes.fromhex(nonce)).hexdigest()
    document["collection"]["transcriptSha256"] = hashlib.sha256(
        canonical(document["transcript"])
    ).hexdigest()
    path = directory / "evidence.json"
    path.write_text(json.dumps(document, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    return path


def run_validator(path: Path, manifest: Path) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, str(VALIDATOR), str(path), "--release-manifest", str(manifest)],
        text=True, capture_output=True, check=False,
    )


class AndroidDeviceEvidenceV2Tests(unittest.TestCase):
    def test_schema_and_pass_fixture_are_frozen(self) -> None:
        def unique(pairs):
            value = {}
            for key, item in pairs:
                self.assertNotIn(key, value, "duplicate schema key: " + key)
                value[key] = item
            return value

        schema = json.loads(SCHEMA.read_text(encoding="utf-8"), object_pairs_hook=unique)
        self.assertEqual("Superconnect Android device evidence v2", schema["title"])
        self.assertEqual(2, schema["properties"]["contract"]["properties"]["version"]["const"])
        binding = schema["$defs"]["transcript"]["properties"]["binding"]
        self.assertIn("sourceTransportBindingSha256", binding["required"])
        self.assertIn("receiverTransportBindingSha256", binding["required"])
        fixture = json.loads(PASS.read_text(encoding="utf-8"))
        self.assertEqual(2, fixture["contract"]["version"])
        self.assertEqual("physical-unattested", fixture["device"]["deviceClass"])

    def test_bound_v2_passes_and_v1_never_does(self) -> None:
        with tempfile.TemporaryDirectory(prefix="sc-android-evidence-v2-") as raw:
            directory = Path(raw)
            manifest = create_release(directory)
            evidence = bind_fixture(directory, manifest)
            passed = run_validator(evidence, manifest)
            self.assertEqual(0, passed.returncode, passed.stderr)
            self.assertIn("android-device-evidence-v2-valid", passed.stdout)
            document = json.loads(evidence.read_text(encoding="utf-8"))
            document["contract"]["version"] = 1
            evidence.write_text(json.dumps(document), encoding="utf-8")
            failed = run_validator(evidence, manifest)
            self.assertEqual(1, failed.returncode)
            self.assertIn("code=contract", failed.stderr)

    def test_all_high_value_mutations_fail_closed(self) -> None:
        cases = {
            "nonce-binding": (("collection", "runNonceSha256"), "0" * 64, "collection-binding"),
            "process": (("transcript", "process", "pid"), 999, "process"),
            "gap": (("transcript", "samples", 3, "atMonotonicMs"), 103500, "heartbeat"),
            "presented-source": (("transcript", "samples", 5, "pipeline", "presentedSource"), "renderSubmission", "presented"),
            "owner": (("transcript", "samples", 5, "owner", "active"), 0, "active-owner"),
            "transport-binding": (("transcript", "binding", "receiverTransportBindingSha256"), "c" * 64, "transport-binding"),
            "pending-conservation": (("transcript", "samples", 5, "senderLedger", "pending"), 99, "ledger-conservation"),
            "generation": (("transcript", "samples", 5, "generations", "decoder"), 2, "generation"),
            "input": (("transcript", "samples", 5, "input", "forwarded"), 1, "input-policy"),
            "apk": (("installed", "apkSha256"), "a" * 64, "installed-artifact"),
            "device-class": (("device", "deviceClass"), "emulator", "device-class"),
            "attestation": (("collection", "hardwareAttested"), True, "provenance"),
        }
        with tempfile.TemporaryDirectory(prefix="sc-android-evidence-v2-") as raw:
            directory = Path(raw)
            manifest = create_release(directory)
            baseline_path = bind_fixture(directory, manifest)
            baseline = json.loads(baseline_path.read_text(encoding="utf-8"))
            for name, (components, value, code) in cases.items():
                with self.subTest(name=name):
                    mutated = copy.deepcopy(baseline)
                    cursor = mutated
                    for component in components[:-1]:
                        cursor = cursor[component]
                    cursor[components[-1]] = value
                    if components[0] == "transcript":
                        mutated["collection"]["transcriptSha256"] = hashlib.sha256(
                            canonical(mutated["transcript"])
                        ).hexdigest()
                    path = directory / (name + ".json")
                    path.write_text(json.dumps(mutated), encoding="utf-8")
                    result = run_validator(path, manifest)
                    self.assertEqual(1, result.returncode, result.stdout + result.stderr)
                    self.assertIn("code=" + code, result.stderr)

    def test_pending_may_drain_while_conservation_remains_exact(self) -> None:
        with tempfile.TemporaryDirectory(prefix="sc-android-evidence-v2-") as raw:
            directory = Path(raw)
            manifest = create_release(directory)
            evidence = bind_fixture(directory, manifest)
            document = json.loads(evidence.read_text(encoding="utf-8"))
            ledger = document["transcript"]["samples"][1]["senderLedger"]
            ledger["pending"] = 0
            ledger["reliableSubmitted"] += 1
            document["collection"]["transcriptSha256"] = hashlib.sha256(
                canonical(document["transcript"])
            ).hexdigest()
            evidence.write_text(json.dumps(document), encoding="utf-8")
            result = run_validator(evidence, manifest)
            self.assertEqual(0, result.returncode, result.stderr)


if __name__ == "__main__":
    unittest.main()
