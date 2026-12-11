#!/usr/bin/env python3
"""Failure-injection tests for independent formal DEVICE/STORE bundle review."""

from __future__ import annotations

import contextlib
import copy
import hashlib
import io
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from gate_runner_test_support import EVIDENCE_VALIDATOR, ROOT, RUNNER, write_json

from independent_review import (
    ATTESTATION_CONTRACT,
    ATTESTATION_ID,
    SIGNATURE_ID,
    SIGNATURE_NAMESPACE,
    IndependentReviewUnavailable,
    validate_independent_review,
)


SOURCE_SHA = "2" * 40


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


class ReviewBundle:
    def __init__(self, root: Path, evidence_class: str) -> None:
        self.root = root
        self.key = root / "reviewer"
        subprocess.run(
            ["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(self.key)],
            check=True,
        )
        raw_public_key = subprocess.run(
            ["ssh-keygen", "-y", "-f", str(self.key)],
            check=True,
            capture_output=True,
            text=True,
        ).stdout.strip()
        self.public_key = " ".join(raw_public_key.split()[:2])
        self.key_digest = hashlib.sha256(self.public_key.encode("utf-8")).hexdigest()
        self.trust = root / "trust.json"
        write_json(
            self.trust,
            {
                "contract": {
                    "name": "superconnect.gate-bundle-reviewer-trust",
                    "version": 1,
                },
                "reviewers": [
                    {
                        "id": "qa-independent-reviewer",
                        "algorithm": "ssh-ed25519",
                        "publicKey": self.public_key,
                        "publicKeySha256": self.key_digest,
                        "independent": True,
                        "status": "active",
                    }
                ],
            },
        )
        self.metadata = (
            {"platform": "harmonyos", "requirePresented": True}
            if evidence_class == "DEVICE"
            else {"platforms": ["harmonyos"]}
        )
        names = (
            ("raw-log-device", "raw.log"),
            ("release-manifest", "release.json"),
            ("device-evidence", "device.json"),
        ) if evidence_class == "DEVICE" else (
            ("raw-log-store", "raw.log"),
            ("release-manifest-harmonyos", "release.json"),
            ("store-dossier", "store.json"),
        )
        refs = []
        for identifier, name in names:
            path = root / name
            path.write_bytes((identifier + "\n").encode("utf-8"))
            refs.append(
                {"id": identifier, "path": name, "sha256": digest(path)}
            )
        self.document = {
            "contract": {"name": "superconnect.gate-evidence", "version": 1},
            "sourceSha": SOURCE_SHA,
            "evidenceClass": evidence_class,
            "files": refs,
            "metadata": self.metadata,
        }
        self.attestation = root / "independent-review.json"
        self.signature = Path(str(self.attestation) + ".sig")
        self.write_review()

    def expected_descriptor(self) -> dict:
        files = [
            {"id": item["id"], "sha256": item["sha256"]}
            for item in self.document["files"]
            if item["id"] not in {ATTESTATION_ID, SIGNATURE_ID}
        ]
        files.sort(key=lambda item: item["id"])
        return {
            "contract": self.document["contract"],
            "sourceSha": self.document["sourceSha"],
            "evidenceClass": self.document["evidenceClass"],
            "metadata": self.document["metadata"],
            "files": files,
        }

    def write_review(self, descriptor: dict | None = None) -> None:
        attestation = {
            "contract": ATTESTATION_CONTRACT,
            "reviewerId": "qa-independent-reviewer",
            "publicKeySha256": self.key_digest,
            "decision": "PASS",
            "reviewedAtUtc": "2026-08-24T12:00:00Z",
            "descriptor": descriptor or self.expected_descriptor(),
        }
        write_json(self.attestation, attestation)
        if self.signature.exists():
            self.signature.unlink()
        subprocess.run(
            [
                "ssh-keygen", "-Y", "sign", "-f", str(self.key), "-n",
                SIGNATURE_NAMESPACE, str(self.attestation),
            ],
            check=True,
            capture_output=True,
        )
        review_refs = {
            ATTESTATION_ID: {
                "id": ATTESTATION_ID,
                "path": self.attestation.name,
                "sha256": digest(self.attestation),
            },
            SIGNATURE_ID: {
                "id": SIGNATURE_ID,
                "path": self.signature.name,
                "sha256": digest(self.signature),
            },
        }
        self.document["files"] = [
            item for item in self.document["files"] if item["id"] not in review_refs
        ] + [review_refs[ATTESTATION_ID], review_refs[SIGNATURE_ID]]

    def files(self) -> dict[str, Path]:
        return EVIDENCE_VALIDATOR.file_map(self.document, self.root)


class IndependentReviewTests(unittest.TestCase):
    def test_formal_validator_entrypoint_accepts_only_reviewed_bundle(self) -> None:
        with tempfile.TemporaryDirectory(prefix="sc-independent-review-entrypoint-") as directory:
            bundle = ReviewBundle(Path(directory), "DEVICE")
            descriptor_path = bundle.root / "device-bundle.json"
            write_json(descriptor_path, bundle.document)
            stdout, stderr = io.StringIO(), io.StringIO()
            with (
                mock.patch.object(EVIDENCE_VALIDATOR, "load_release", return_value={}),
                mock.patch.object(EVIDENCE_VALIDATOR, "run_checked", return_value=0),
                mock.patch.object(
                    EVIDENCE_VALIDATOR, "INDEPENDENT_REVIEW_TRUST", bundle.trust
                ),
                contextlib.redirect_stdout(stdout),
                contextlib.redirect_stderr(stderr),
            ):
                code = EVIDENCE_VALIDATOR.main(
                    [
                        "device", "--bundle", str(descriptor_path), "--evidence-root",
                        str(bundle.root), "--source-sha", SOURCE_SHA, "--platform",
                        "harmonyos", "--require-presented",
                    ]
                )
        self.assertEqual(0, code, stderr.getvalue())
        self.assertIn("executionTrust=INDEPENDENT_REVIEWED", stdout.getvalue())

    def test_exact_device_and_store_reviews_are_independently_reviewed(self) -> None:
        for evidence_class in ("DEVICE", "STORE"):
            with self.subTest(evidence_class=evidence_class), tempfile.TemporaryDirectory(
                prefix="sc-independent-review-valid-"
            ) as directory:
                bundle = ReviewBundle(Path(directory), evidence_class)
                result = validate_independent_review(
                    bundle.document, bundle.files(), bundle.trust
                )
                expected_attestation = digest(bundle.attestation)
            self.assertEqual("qa-independent-reviewer", result["reviewerId"])
            self.assertEqual(expected_attestation, result["attestationSha256"])

    def test_device_and_store_validators_require_review_then_report_trust(self) -> None:
        for evidence_class in ("DEVICE", "STORE"):
            with self.subTest(evidence_class=evidence_class), tempfile.TemporaryDirectory(
                prefix="sc-independent-review-validator-"
            ) as directory:
                bundle = ReviewBundle(Path(directory), evidence_class)
                output = io.StringIO()
                with (
                    mock.patch.object(EVIDENCE_VALIDATOR, "load_release", return_value={}),
                    mock.patch.object(EVIDENCE_VALIDATOR, "run_checked", return_value=0),
                    mock.patch.object(
                        EVIDENCE_VALIDATOR, "INDEPENDENT_REVIEW_TRUST", bundle.trust
                    ),
                    contextlib.redirect_stdout(output),
                ):
                    if evidence_class == "DEVICE":
                        code = EVIDENCE_VALIDATOR.validate_device(
                            bundle.document, bundle.files(), SOURCE_SHA, "harmonyos", True
                        )
                    else:
                        code = EVIDENCE_VALIDATOR.validate_store(
                            bundle.document, bundle.files(), SOURCE_SHA, ["harmonyos"], bundle.root
                        )
            self.assertEqual(0, code)
            self.assertIn("executionTrust=INDEPENDENT_REVIEWED", output.getvalue())
            self.assertNotIn("executionTrust=SELF_REPORTED", output.getvalue())

    def test_missing_review_and_empty_production_trust_never_pass(self) -> None:
        production = ROOT / "qa/gates/trust/independent-reviewers-v1.json"
        self.assertEqual([], json.loads(production.read_text())["reviewers"])
        with tempfile.TemporaryDirectory(prefix="sc-independent-review-blocked-") as directory:
            bundle = ReviewBundle(Path(directory), "DEVICE")
            bundle.document["files"] = [
                item for item in bundle.document["files"]
                if item["id"] not in {ATTESTATION_ID, SIGNATURE_ID}
            ]
            with self.assertRaises(IndependentReviewUnavailable) as missing:
                validate_independent_review(bundle.document, bundle.files(), production)
            self.assertEqual("independent-review-missing", missing.exception.reason)

            bundle.write_review()
            with self.assertRaises(IndependentReviewUnavailable) as unenrolled:
                validate_independent_review(bundle.document, bundle.files(), production)
            self.assertEqual("independent-reviewer-not-enrolled", unenrolled.exception.reason)

    def test_forgery_omission_extra_and_order_fail_closed(self) -> None:
        mutations = (
            "forged-signature", "omitted", "extra", "unordered", "metadata",
            "source-sha", "evidence-class",
        )
        for mutation in mutations:
            with self.subTest(mutation=mutation), tempfile.TemporaryDirectory(
                prefix="sc-independent-review-negative-"
            ) as directory:
                bundle = ReviewBundle(Path(directory), "DEVICE")
                if mutation == "forged-signature":
                    bundle.signature.write_bytes(b"forged signature\n")
                    for item in bundle.document["files"]:
                        if item["id"] == SIGNATURE_ID:
                            item["sha256"] = digest(bundle.signature)
                elif mutation == "metadata":
                    bundle.document["metadata"]["requirePresented"] = False
                elif mutation == "source-sha":
                    bundle.document["sourceSha"] = "3" * 40
                elif mutation == "evidence-class":
                    bundle.document["evidenceClass"] = "STORE"
                else:
                    descriptor = bundle.expected_descriptor()
                    if mutation == "omitted":
                        descriptor["files"] = descriptor["files"][1:]
                    elif mutation == "extra":
                        descriptor["files"].append({"id": "invented", "sha256": "a" * 64})
                    else:
                        descriptor["files"].reverse()
                    bundle.write_review(descriptor)
                with self.assertRaises(RUNNER.GateContractError):
                    validate_independent_review(bundle.document, bundle.files(), bundle.trust)

    def test_changed_non_review_file_bytes_fail_before_signature_acceptance(self) -> None:
        with tempfile.TemporaryDirectory(prefix="sc-independent-review-bytes-") as directory:
            bundle = ReviewBundle(Path(directory), "DEVICE")
            (bundle.root / "raw.log").write_bytes(b"changed after review\n")
            with self.assertRaisesRegex(RUNNER.GateContractError, "file-hash"):
                validate_independent_review(bundle.document, bundle.files(), bundle.trust)

    def test_added_descriptor_file_and_partial_sidecars_fail(self) -> None:
        with tempfile.TemporaryDirectory(prefix="sc-independent-review-file-set-") as directory:
            bundle = ReviewBundle(Path(directory), "STORE")
            extra = bundle.root / "extra.bin"
            extra.write_bytes(b"extra\n")
            bundle.document["files"].append(
                {"id": "extra-evidence", "path": extra.name, "sha256": digest(extra)}
            )
            with self.assertRaisesRegex(RUNNER.GateContractError, "descriptor-binding"):
                validate_independent_review(bundle.document, bundle.files(), bundle.trust)

            bundle.document["files"] = [
                item for item in bundle.document["files"] if item["id"] != SIGNATURE_ID
            ]
            with self.assertRaisesRegex(RUNNER.GateContractError, "sidecar-set"):
                validate_independent_review(bundle.document, bundle.files(), bundle.trust)

    def test_semantic_file_ids_cannot_resolve_to_same_path(self) -> None:
        with tempfile.TemporaryDirectory(prefix="sc-independent-review-alias-") as directory:
            bundle = ReviewBundle(Path(directory), "DEVICE")
            first, second = bundle.document["files"][0:2]
            second["path"] = first["path"]
            second["sha256"] = first["sha256"]
            with self.assertRaisesRegex(RUNNER.GateContractError, "duplicate-file-path"):
                bundle.files()

    def test_semantic_file_ids_cannot_reuse_one_hard_link_inode(self) -> None:
        with tempfile.TemporaryDirectory(prefix="sc-independent-review-hardlink-") as directory:
            bundle = ReviewBundle(Path(directory), "DEVICE")
            first, second = bundle.document["files"][0:2]
            hardlink = bundle.root / "hardlink.bin"
            os.link(bundle.root / first["path"], hardlink)
            second["path"] = hardlink.name
            second["sha256"] = first["sha256"]
            with self.assertRaisesRegex(RUNNER.GateContractError, "duplicate-file-inode"):
                bundle.files()

    def test_fixture_reviewer_id_is_rejected_even_when_key_is_valid(self) -> None:
        with tempfile.TemporaryDirectory(prefix="sc-independent-review-fixture-id-") as directory:
            bundle = ReviewBundle(Path(directory), "DEVICE")
            trust = json.loads(bundle.trust.read_text(encoding="utf-8"))
            trust["reviewers"][0]["id"] = "fixture-reviewer"
            write_json(bundle.trust, trust)
            with self.assertRaisesRegex(RUNNER.GateContractError, r"reviewers\[0\]:id"):
                validate_independent_review(bundle.document, bundle.files(), bundle.trust)

    def test_contract_schemas_and_signed_fail_open_blocker_are_explicit(self) -> None:
        try:
            import jsonschema
        except ImportError:
            self.skipTest("jsonschema is required for schema validation")
        schemas = {}
        for name in (
            "independent-review-attestation-v1.schema.json",
            "independent-reviewer-trust-v1.schema.json",
        ):
            schema = json.loads(
                (ROOT / "qa/gates/contracts" / name).read_text(encoding="utf-8")
            )
            jsonschema.Draft202012Validator.check_schema(schema)
            schemas[name] = schema
        production = json.loads(
            (ROOT / "qa/gates/trust/independent-reviewers-v1.json").read_text(
                encoding="utf-8"
            )
        )
        jsonschema.Draft202012Validator(
            schemas["independent-reviewer-trust-v1.schema.json"]
        ).validate(production)
        invalid = copy.deepcopy(production)
        invalid["reviewers"] = [{
            "id": "fixture-reviewer", "algorithm": "ssh-ed25519",
            "publicKey": "ssh-ed25519 AAAA", "publicKeySha256": "a" * 64,
            "independent": True, "status": "active",
        }]
        with self.assertRaises(jsonschema.ValidationError):
            jsonschema.Draft202012Validator(
                schemas["independent-reviewer-trust-v1.schema.json"]
            ).validate(invalid)
        self.assertEqual({"signed-release-v2"}, RUNNER.SELF_REPORTED_BLOCKING_VALIDATORS)


if __name__ == "__main__":
    unittest.main()
