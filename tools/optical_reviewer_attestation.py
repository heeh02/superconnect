#!/usr/bin/env python3
"""Verify an independently trusted SSH Ed25519 optical-evidence review."""

from __future__ import annotations

import hashlib
import json
import re
import shutil
import subprocess
import tempfile
from pathlib import Path
from typing import Any, Dict, Iterable, NoReturn, Sequence, Tuple


SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
ID_RE = re.compile(r"^[a-z0-9][a-z0-9._-]{2,127}$")
UTC_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")


class OpticalReviewError(Exception):
    def __init__(self, code: str, path: str, detail: str) -> None:
        super().__init__(detail)
        self.code, self.path, self.detail = "optical-" + code, path, detail


def reject(code: str, path: str, detail: str) -> NoReturn:
    raise OpticalReviewError(code, path, detail)


def require_object(value: Any, path: str) -> Dict[str, Any]:
    if not isinstance(value, dict):
        reject("review-type", path, "expected object")
    return value


def require_keys(value: Dict[str, Any], expected: Iterable[str], path: str) -> None:
    expected_set, actual_set = set(expected), set(value)
    missing, extra = sorted(expected_set - actual_set), sorted(actual_set - expected_set)
    if missing:
        reject("review-missing-field", path, "missing: " + ",".join(missing))
    if extra:
        reject("review-unknown-field", path, "unknown: " + ",".join(extra))


def require_string(value: Any, path: str) -> str:
    if not isinstance(value, str) or not value.strip():
        reject("review-type", path, "expected non-empty string")
    return value


def require_sha256(value: Any, path: str) -> str:
    digest = require_string(value, path)
    if not SHA256_RE.fullmatch(digest):
        reject("review-hash", path, "expected lowercase SHA-256 hex")
    return digest


def load_document(path: Path, label: str) -> Dict[str, Any]:
    def unique(pairs: Sequence[Tuple[str, Any]]) -> Dict[str, Any]:
        result: Dict[str, Any] = {}
        for key, value in pairs:
            if key in result:
                reject("review-duplicate-key", "$" + label, "duplicate JSON key: " + key)
            result[key] = value
        return result
    try:
        if path.is_symlink() or not path.is_file():
            reject("review-file-unreadable", "$" + label, "expected regular non-symlink file")
        with path.open("r", encoding="utf-8") as source:
            return require_object(json.load(source, object_pairs_hook=unique), "$" + label)
    except OpticalReviewError:
        raise
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        reject("review-file-unreadable", "$" + label, str(error))


def file_sha256(path: Path, label: str) -> str:
    try:
        if path.is_symlink() or not path.is_file():
            reject(label + "-missing", "$.review", "expected regular file")
        digest = hashlib.sha256()
        with path.open("rb") as source:
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(chunk)
        return digest.hexdigest()
    except OpticalReviewError:
        raise
    except OSError as error:
        reject(label + "-unreadable", "$.review", str(error))


def load_trusted_reviewer(trust_path: Path, reviewer_id: str, key_digest: str) -> str:
    trust = load_document(trust_path, "reviewer-trust")
    require_keys(trust, ("contract", "reviewers"), "$reviewer-trust")
    if trust["contract"] != {
        "name": "superconnect.optical-reviewer-trust", "version": 1
    }:
        reject("reviewer-trust-contract", "$reviewer-trust.contract", "unexpected trust file")
    reviewers = trust["reviewers"]
    if not isinstance(reviewers, list):
        reject("reviewer-trust-type", "$reviewer-trust.reviewers", "expected array")
    matches, seen = [], set()
    for index, raw in enumerate(reviewers):
        path = "$reviewer-trust.reviewers[%d]" % index
        reviewer = require_object(raw, path)
        require_keys(
            reviewer,
            ("id", "algorithm", "publicKey", "publicKeySha256", "independent", "status"),
            path,
        )
        identity = require_string(reviewer["id"], path + ".id")
        key = require_string(reviewer["publicKey"], path + ".publicKey")
        claimed = require_sha256(reviewer["publicKeySha256"], path + ".publicKeySha256")
        if identity in seen or not ID_RE.fullmatch(identity):
            reject("reviewer-trust-id", path + ".id", "reviewer IDs must be valid and unique")
        seen.add(identity)
        if claimed != hashlib.sha256(key.encode("utf-8")).hexdigest():
            reject("reviewer-trust-key-hash", path + ".publicKeySha256", "trust entry changed")
        if identity == reviewer_id:
            matches.append(reviewer)
    if len(matches) != 1:
        reject("reviewer-untrusted", "$.review.reviewerId", "reviewer is not uniquely trusted")
    reviewer = matches[0]
    if (
        reviewer["algorithm"] != "ssh-ed25519" or reviewer["independent"] is not True
        or reviewer["status"] != "active" or reviewer["publicKeySha256"] != key_digest
        or not reviewer["publicKey"].startswith("ssh-ed25519 ")
    ):
        reject("reviewer-untrusted", "$.review", "reviewer is not active and independent")
    return reviewer["publicKey"]


def verify_signature(
    reviewer_id: str, public_key: str, attestation_path: Path, signature_path: Path
) -> None:
    ssh_keygen = shutil.which("ssh-keygen")
    if ssh_keygen is None:
        reject("signature-verifier-unavailable", "$.review", "ssh-keygen is unavailable")
    try:
        attestation = attestation_path.read_bytes()
        with tempfile.TemporaryDirectory(prefix="sc-optical-review-") as directory:
            allowed = Path(directory) / "allowed_signers"
            allowed.write_text(reviewer_id + " " + public_key + "\n", encoding="utf-8")
            result = subprocess.run(
                [
                    ssh_keygen, "-Y", "verify", "-f", str(allowed), "-I", reviewer_id,
                    "-n", "superconnect-optical-review-v1", "-s", str(signature_path),
                ], input=attestation, capture_output=True, check=False,
            )
    except OSError as error:
        reject("signature-verifier", "$.review", str(error))
    if result.returncode != 0:
        reject("reviewer-signature", "$.review.signatureSha256", "attestation signature failed")


def validate_optical_review(
    review_value: Any, trust_path: Path, attestation_path: Path, signature_path: Path,
    *, expected: Dict[str, Any], digests: Dict[str, str],
) -> None:
    review = require_object(review_value, "$.review")
    require_keys(
        review,
        ("reviewerId", "publicKeySha256", "attestationSha256", "signatureSha256"),
        "$.review",
    )
    reviewer_id = require_string(review["reviewerId"], "$.review.reviewerId")
    if not ID_RE.fullmatch(reviewer_id):
        reject("reviewer-id", "$.review.reviewerId", "invalid reviewer identity")
    key_digest = require_sha256(review["publicKeySha256"], "$.review.publicKeySha256")
    public_key = load_trusted_reviewer(trust_path, reviewer_id, key_digest)
    if require_sha256(review["attestationSha256"], "$.review.attestationSha256") \
            != file_sha256(attestation_path, "attestation"):
        reject("attestation-hash", "$.review.attestationSha256", "attestation changed")
    if require_sha256(review["signatureSha256"], "$.review.signatureSha256") \
            != file_sha256(signature_path, "signature"):
        reject("signature-hash", "$.review.signatureSha256", "signature changed")
    attestation = load_document(attestation_path, "reviewer-attestation")
    required = (
        "contract", "reviewerId", "decision", "reviewedAtUtc", "sourceSha",
        "receiverArtifactSha256", "sessionIdSha256", "generation", "opticalPayloadSha256",
        "videoSha256", "observerToolSha256", "observerOutputSha256",
        "timeSyncCalibrationSha256",
    )
    require_keys(attestation, required, "$reviewer-attestation")
    reviewed_at = require_string(attestation["reviewedAtUtc"], "$reviewer-attestation.reviewedAtUtc")
    if not UTC_RE.fullmatch(reviewed_at):
        reject("review-time", "$reviewer-attestation.reviewedAtUtc", "expected UTC seconds")
    actual = dict(attestation)
    actual.pop("reviewedAtUtc")
    bound = {
        "contract": {"name": "superconnect.optical-presentation-attestation", "version": 1},
        "reviewerId": reviewer_id, "decision": "PASS", **expected, **digests,
    }
    if actual != bound:
        reject("attestation-binding", "$reviewer-attestation", "review does not bind exact evidence")
    verify_signature(reviewer_id, public_key, attestation_path, signature_path)
