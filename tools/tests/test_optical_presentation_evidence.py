#!/usr/bin/env python3
"""Cryptographic and generation-fencing tests for Harmony optical presentation evidence."""

import hashlib
import contextlib
import importlib.util
import io
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
from optical_presentation_evidence import (  # noqa: E402
    OpticalEvidenceError,
    canonical_evidence_sha256,
    canonical_payload_sha256,
    validate_optical_presentation,
)
from release_manifest_v2 import create_manifest, manifest_sha256  # noqa: E402


ROOT = Path(__file__).resolve().parents[2]
SOURCE_SHA = "2" * 40
ARTIFACT = {
    "platform": "harmonyos", "bundleId": "com.superconnect.pad",
    "sha256": hashlib.sha256(b"paid Standard Harmony HAP\n").hexdigest(),
}
SESSION = {"idSha256": "b" * 64, "generation": 9}


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def write_json(path, document):
    path.write_text(
        json.dumps(document, ensure_ascii=False, separators=(",", ":"), sort_keys=True) + "\n",
        encoding="utf-8",
    )


def create_bundle(root):
    paths = {name: root / name for name in (
        "video.mp4", "observer", "observer-output.json", "time-sync.json", "reviewer",
        "trust.json", "attestation.json", "evidence.json",
    )}
    paths["video.mp4"].write_bytes(b"raw independent camera video\n")
    paths["observer"].write_bytes(b"immutable optical observer binary\n")
    release_root = root / "release"
    artifacts = release_root / "artifacts"
    mac = artifacts / "mac-standard.app"
    mac.mkdir(parents=True)
    (mac / "Contents.txt").write_text("paid Standard Mac app\n", encoding="utf-8")
    (artifacts / "harmony-standard.hap").write_bytes(b"paid Standard Harmony HAP\n")
    def release_artifact(name, platform, bundle, roles, scheme):
        return {
            "name": name,
            "file": "artifacts/" + (
                "mac-standard.app" if platform == "macos" else "harmony-standard.hap"
            ),
            "platform": platform, "roles": roles, "edition": "standard",
            "bundleId": bundle, "version": "1.0.0", "build": "1",
            "capabilities": ["authenticated-records", "tcp"],
            "productMarkers": ["sc_%s_standard_composition_v1" % (
                "mac" if platform == "macos" else "harmony"
            )],
            "signing": {
                "scheme": scheme, "certificateSha256": "c" * 64, "verified": True,
            },
        }
    draft = {
        "release": {
            "id": "standard-optical-fixture", "gitSha": SOURCE_SHA, "dirty": False,
            "createdAtUtc": "2026-08-24T00:00:00Z", "version": "1.0.0", "build": "1",
        },
        "commercial": {
            "edition": "standard", "storefront": "appgallery",
            "salesModel": "paid-download", "currency": "CNY", "priceMinor": 600,
            "listingId": "fixture-standard-listing",
        },
        "compatibility": {
            "companionCompatibilityId": "sc-core1-frame1-auth1-record1-cap1",
            "coreAbi": 1,
            "protocol": {"frame": 1, "auth": "SC-AUTH-v1", "record": "SC-RECORD-v1", "capability": 1},
        },
        "artifacts": [
            release_artifact("mac-standard", "macos", "com.superconnect.mac", ["sender"], "codesign"),
            release_artifact("harmony-standard", "harmonyos", "com.superconnect.pad", ["receiver"], "harmony-profile"),
        ],
    }
    release_root.mkdir(exist_ok=True)
    write_json(release_root / "draft.json", draft)
    paths["release-manifest"] = release_root / "release-manifest-v2.json"
    manifest = create_manifest(release_root / "draft.json", paths["release-manifest"])
    receiver = next(item for item in manifest["artifacts"] if item["platform"] == "harmonyos")
    assert {key: receiver[key] for key in ARTIFACT} == ARTIFACT
    selected = [{
        "name": item["name"], "role": item["roles"][0], "platform": item["platform"],
        "edition": item["edition"], "bundleId": item["bundleId"], "sha256": item["sha256"],
    } for item in manifest["artifacts"]]
    manifest_digest = manifest_sha256(paths["release-manifest"])
    release_payload = {
        "artifacts": sorted(selected, key=lambda item: (
            item["role"], item["platform"], item["edition"], item["name"], item["sha256"]
        )),
        "companionCompatibilityId": draft["compatibility"]["companionCompatibilityId"],
        "id": draft["release"]["id"], "manifestSha256": manifest_digest,
    }
    device_evidence = json.loads((
        ROOT / "tools/tests/fixtures/device-evidence/pass-periodic.json"
    ).read_text(encoding="utf-8"))
    device_evidence["releaseSet"] = {
        "id": draft["release"]["id"], "manifestSha256": manifest_digest,
        "sha256": hashlib.sha256(json.dumps(
            release_payload, ensure_ascii=False, separators=(",", ":"), sort_keys=True
        ).encode()).hexdigest(),
        "companionCompatibilityId": draft["compatibility"]["companionCompatibilityId"],
        "artifacts": selected,
    }
    device_evidence["session"]["idSha256"] = SESSION["idSha256"]
    device_evidence["session"]["generation"] = SESSION["generation"]
    for sample in device_evidence["observation"]["samples"]:
        sample["sessionGeneration"] = SESSION["generation"]
    paths["device-evidence"] = root / "device-evidence.json"
    write_json(paths["device-evidence"], device_evidence)
    subprocess.run(
        ["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(paths["reviewer"])],
        check=True,
    )
    public_key = subprocess.run(
        ["ssh-keygen", "-y", "-f", str(paths["reviewer"])],
        check=True, capture_output=True, text=True,
    ).stdout.strip()
    public_key_digest = hashlib.sha256(public_key.encode()).hexdigest()
    write_json(paths["trust.json"], {
        "contract": {"name": "superconnect.optical-reviewer-trust", "version": 1},
        "reviewers": [{
            "id": "fixture-independent-reviewer", "algorithm": "ssh-ed25519",
            "publicKey": public_key, "publicKeySha256": public_key_digest,
            "independent": True, "status": "active",
        }],
    })
    observations = []
    for index in range(6):
        camera_time = index * 1_000_000
        observations.append({
            "kind": "first" if index == 0 else "periodic",
            "cameraTimeUs": camera_time,
            "videoFrameSha256": hashlib.sha256(("frame-%d" % index).encode()).hexdigest(),
            "watermark": {
                "contract": "superconnect.frame-watermark.v1",
                "sessionIdSha256": SESSION["idSha256"], "generation": SESSION["generation"],
                "sourceFrameId": 100 + index,
                "senderMonotonicUs": 19_900_000 + camera_time,
            },
        })
    calibration = {
        "contract": {"name": "superconnect.optical-time-sync-calibration", "version": 1},
        "sourceSha": SOURCE_SHA, "sessionIdSha256": SESSION["idSha256"],
        "generation": SESSION["generation"], "method": "independent-camera-sender-event-v1",
        "anchors": [{
            "eventIdSha256": hashlib.sha256(("sync-%d" % index).encode()).hexdigest(),
            "cameraTimeUs": index * 500_000,
            "senderMonotonicUs": 20_000_000 + index * 500_000 + (index - 1) * 500,
        } for index in range(3)],
    }
    write_json(paths["time-sync.json"], calibration)
    time_sync = {
        "method": "independent-camera-sender-event-v1",
        "cameraToSenderOffsetUs": 20_000_000, "maxErrorUs": 1_000,
        "calibrationSha256": digest(paths["time-sync.json"]),
    }
    observer_output = {
        "contract": {"name": "superconnect.optical-observer-output", "version": 1},
        "sourceSha": SOURCE_SHA, "receiverArtifactSha256": ARTIFACT["sha256"],
        "sessionIdSha256": SESSION["idSha256"], "generation": SESSION["generation"],
        "videoSha256": digest(paths["video.mp4"]), "timeSync": time_sync,
        "observations": observations,
    }
    write_json(paths["observer-output.json"], observer_output)
    evidence = {
        "contract": {"name": "superconnect.optical-presentation-evidence", "version": 1},
        "sourceSha": SOURCE_SHA, "receiverArtifact": ARTIFACT, "session": SESSION,
        "capture": {
            "videoSha256": digest(paths["video.mp4"]), "durationUs": 6_000_000,
            "cameraClock": "capture-media-time",
        },
        "timeSync": time_sync,
        "observer": {
            "toolId": "fixture-optical-observer-v1",
            "toolSha256": digest(paths["observer"]),
            "rawOutputSha256": digest(paths["observer-output.json"]),
        },
        "observations": observations,
    }
    attestation = {
        "contract": {"name": "superconnect.optical-presentation-attestation", "version": 1},
        "reviewerId": "fixture-independent-reviewer", "decision": "PASS",
        "reviewedAtUtc": "2026-08-24T12:00:00Z", "sourceSha": SOURCE_SHA,
        "receiverArtifactSha256": ARTIFACT["sha256"],
        "sessionIdSha256": SESSION["idSha256"], "generation": SESSION["generation"],
        "opticalPayloadSha256": canonical_payload_sha256(evidence),
        "videoSha256": digest(paths["video.mp4"]),
        "observerToolSha256": digest(paths["observer"]),
        "observerOutputSha256": digest(paths["observer-output.json"]),
        "timeSyncCalibrationSha256": digest(paths["time-sync.json"]),
    }
    write_json(paths["attestation.json"], attestation)
    subprocess.run([
        "ssh-keygen", "-Y", "sign", "-f", str(paths["reviewer"]),
        "-n", "superconnect-optical-review-v1", str(paths["attestation.json"]),
    ], check=True, capture_output=True)
    paths["signature"] = Path(str(paths["attestation.json"]) + ".sig")
    evidence["review"] = {
        "reviewerId": "fixture-independent-reviewer",
        "publicKeySha256": public_key_digest,
        "attestationSha256": digest(paths["attestation.json"]),
        "signatureSha256": digest(paths["signature"]),
    }
    evidence["evidenceSha256"] = canonical_evidence_sha256(evidence)
    write_json(paths["evidence.json"], evidence)
    return paths, evidence, observer_output


def validate(paths):
    return validate_optical_presentation(
        paths["evidence.json"], paths["video.mp4"], paths["observer"],
        paths["observer-output.json"], paths["time-sync.json"], paths["trust.json"],
        paths["attestation.json"], paths["signature"], expected_source_sha=SOURCE_SHA,
        expected_receiver_artifact=ARTIFACT, expected_session=SESSION,
    )


def load_device_validator():
    spec = importlib.util.spec_from_file_location(
        "sc_device_evidence_validator", ROOT / "tools/validate-device-evidence.py"
    )
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class OpticalPresentationEvidenceTests(unittest.TestCase):
    def test_standard_hap_optical_evidence_requires_raw_output_and_signed_review(self):
        with tempfile.TemporaryDirectory(prefix="sc-optical-valid-") as directory:
            paths, _, _ = create_bundle(Path(directory))
            result = validate(paths)
            manifest = json.loads(paths["release-manifest"].read_text(encoding="utf-8"))
        self.assertEqual("optical", result["mode"])
        self.assertEqual(6, result["observationCount"])
        self.assertEqual("standard", manifest["commercial"]["edition"])
        self.assertEqual(600, manifest["commercial"]["priceMinor"])

    def test_device_require_presented_accepts_only_trusted_standard_optical_path(self):
        with tempfile.TemporaryDirectory(prefix="sc-optical-device-gate-") as directory:
            paths, _, _ = create_bundle(Path(directory))
            validator = load_device_validator()
            validator.OPTICAL_TRUST = paths["trust.json"]
            argv = [
                str(paths["device-evidence"]), "--release-manifest", str(paths["release-manifest"]),
                "--expected-platform", "harmonyos", "--require-presented",
                "--optical-evidence", str(paths["evidence.json"]),
                "--optical-video", str(paths["video.mp4"]),
                "--optical-observer-tool", str(paths["observer"]),
                "--optical-observer-output", str(paths["observer-output.json"]),
                "--optical-time-sync-calibration", str(paths["time-sync.json"]),
                "--optical-reviewer-attestation", str(paths["attestation.json"]),
                "--optical-reviewer-signature", str(paths["signature"]),
            ]
            stdout, stderr = io.StringIO(), io.StringIO()
            with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                code = validator.main(argv)
        self.assertEqual(0, code, stderr.getvalue())
        self.assertIn("presentationProof=optical", stdout.getvalue())

    def test_tamper_stale_generation_and_render_only_material_never_qualify(self):
        cases = (
            ("evidence-tamper", "optical-evidence-hash"),
            ("old-generation", "optical-generation"),
            ("changed-video", "optical-video-hash"),
            ("changed-observer", "optical-observer-tool-hash"),
            ("changed-output", "optical-observer-output-hash"),
            ("changed-time-sync", "optical-time-sync-calibration-hash"),
            ("stale-time-sync", "optical-time-sync-generation"),
            ("projection-self-calibration", "optical-time-sync-method"),
            ("future-watermark", "optical-presentation-causality"),
            ("only-first", "optical-observation-count"),
            ("untrusted-reviewer", "optical-reviewer-untrusted"),
            ("forged-signature", "optical-reviewer-signature"),
        )
        for mode, expected in cases:
            with self.subTest(mode=mode), tempfile.TemporaryDirectory(
                prefix="sc-optical-negative-"
            ) as directory:
                paths, evidence, output = create_bundle(Path(directory))
                if mode == "evidence-tamper":
                    evidence["observations"][1]["watermark"]["sourceFrameId"] += 1
                elif mode == "old-generation":
                    evidence["session"] = {**SESSION, "generation": 8}
                    evidence["evidenceSha256"] = canonical_evidence_sha256(evidence)
                elif mode == "changed-video":
                    paths["video.mp4"].write_bytes(b"changed video\n")
                elif mode == "changed-observer":
                    paths["observer"].write_bytes(b"changed observer\n")
                elif mode == "changed-output":
                    paths["observer-output.json"].write_bytes(b"changed output\n")
                elif mode == "changed-time-sync":
                    paths["time-sync.json"].write_bytes(b"changed calibration\n")
                elif mode in ("stale-time-sync", "projection-self-calibration"):
                    calibration = json.loads(paths["time-sync.json"].read_text(encoding="utf-8"))
                    if mode == "stale-time-sync":
                        calibration["generation"] = SESSION["generation"] - 1
                    else:
                        calibration["method"] = "visible-projection-self-calibration"
                        evidence["timeSync"]["method"] = calibration["method"]
                    write_json(paths["time-sync.json"], calibration)
                    evidence["timeSync"]["calibrationSha256"] = digest(paths["time-sync.json"])
                    output["timeSync"] = evidence["timeSync"]
                    write_json(paths["observer-output.json"], output)
                    evidence["observer"]["rawOutputSha256"] = digest(paths["observer-output.json"])
                    evidence["evidenceSha256"] = canonical_evidence_sha256(evidence)
                elif mode == "future-watermark":
                    watermark = evidence["observations"][1]["watermark"]
                    watermark["senderMonotonicUs"] = (
                        evidence["observations"][1]["cameraTimeUs"]
                        + evidence["timeSync"]["cameraToSenderOffsetUs"] + 2_000
                    )
                    output["observations"] = evidence["observations"]
                    write_json(paths["observer-output.json"], output)
                    evidence["observer"]["rawOutputSha256"] = digest(paths["observer-output.json"])
                    evidence["evidenceSha256"] = canonical_evidence_sha256(evidence)
                elif mode == "only-first":
                    evidence["observations"] = evidence["observations"][:1]
                    output["observations"] = output["observations"][:1]
                    write_json(paths["observer-output.json"], output)
                    evidence["observer"]["rawOutputSha256"] = digest(paths["observer-output.json"])
                    evidence["evidenceSha256"] = canonical_evidence_sha256(evidence)
                elif mode == "untrusted-reviewer":
                    write_json(paths["trust.json"], {
                        "contract": {"name": "superconnect.optical-reviewer-trust", "version": 1},
                        "reviewers": [],
                    })
                elif mode == "forged-signature":
                    paths["signature"].write_bytes(b"forged signature\n")
                    evidence["review"]["signatureSha256"] = digest(paths["signature"])
                    evidence["evidenceSha256"] = canonical_evidence_sha256(evidence)
                write_json(paths["evidence.json"], evidence)
                with self.assertRaises(OpticalEvidenceError) as caught:
                    validate(paths)
                self.assertEqual(expected, caught.exception.code)

    def test_contract_schema_and_production_trust_registry_are_explicit(self):
        schema = json.loads((
            ROOT / "qa/contracts/optical-presentation-evidence-v1.schema.json"
        ).read_text(encoding="utf-8"))
        trust = json.loads((
            ROOT / "qa/trust/optical-reviewers-v1.json"
        ).read_text(encoding="utf-8"))
        self.assertEqual("Superconnect optical presentation evidence v1", schema["title"])
        self.assertEqual([], trust["reviewers"])

    def test_fixture_reviewer_cannot_enter_production_trust_boundary(self):
        with tempfile.TemporaryDirectory(prefix="sc-optical-production-trust-") as directory:
            paths, _, _ = create_bundle(Path(directory))
            paths["trust.json"] = ROOT / "qa/trust/optical-reviewers-v1.json"
            with self.assertRaises(OpticalEvidenceError) as caught:
                validate(paths)
        self.assertEqual("optical-reviewer-untrusted", caught.exception.code)

    def test_standalone_validator_rejects_symlinked_semantic_inputs(self):
        with tempfile.TemporaryDirectory(prefix="sc-optical-symlink-") as directory:
            root = Path(directory)
            paths, _, _ = create_bundle(root)
            original = paths["evidence.json"]
            target = root / "evidence-target.json"
            original.rename(target)
            original.symlink_to(target)
            with self.assertRaises(OpticalEvidenceError) as caught:
                validate(paths)
        self.assertEqual("optical-evidence-missing", caught.exception.code)


if __name__ == "__main__":
    unittest.main()
