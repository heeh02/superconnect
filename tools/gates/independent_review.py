"""Verify an independent SSH Ed25519 review of a formal DEVICE or STORE bundle."""

from __future__ import annotations

import hashlib
import os
import re
import shutil
import stat
import subprocess
import tempfile
from pathlib import Path
from typing import Any

from gate_contract import (
    EVIDENCE_CONTRACT,
    ID_RE,
    SHA1_RE,
    GateContractError,
    canonical_json,
    load_json_bytes,
    require_bool,
    require_exact_keys,
    require_rfc3339,
    require_sha256,
    require_string,
    sha256_bytes,
)


ATTESTATION_ID = "independent-review-attestation"
SIGNATURE_ID = "independent-review-signature"
REVIEW_FILE_IDS = {ATTESTATION_ID, SIGNATURE_ID}
ATTESTATION_CONTRACT = {
    "name": "superconnect.gate-bundle-review-attestation",
    "version": 1,
}
TRUST_CONTRACT = {
    "name": "superconnect.gate-bundle-reviewer-trust",
    "version": 1,
}
SIGNATURE_NAMESPACE = "superconnect-gate-bundle-review-v1"
PUBLIC_KEY_RE = re.compile(r"^ssh-ed25519 [A-Za-z0-9+/]+={0,2}$")


class IndependentReviewUnavailable(Exception):
    """A valid bundle cannot run because its independent review is not available yet."""

    def __init__(self, reason: str) -> None:
        super().__init__(reason)
        self.reason = reason


def _read_regular(path: Path, owner: str) -> bytes:
    try:
        flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
        descriptor = os.open(path, flags)
    except OSError as error:
        raise GateContractError(owner + ":unreadable") from error
    try:
        with os.fdopen(descriptor, "rb") as source:
            if not stat.S_ISREG(os.fstat(source.fileno()).st_mode):
                raise GateContractError(owner + ":regular-file-required")
            raw = source.read()
    except OSError as error:
        raise GateContractError(owner + ":unreadable") from error
    if not raw:
        raise GateContractError(owner + ":empty")
    return raw


def _stream_sha256(path: Path, owner: str) -> str:
    try:
        flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
        descriptor = os.open(path, flags)
    except OSError as error:
        raise GateContractError(owner + ":unreadable") from error
    digest = hashlib.sha256()
    size = 0
    try:
        with os.fdopen(descriptor, "rb") as source:
            if not stat.S_ISREG(os.fstat(source.fileno()).st_mode):
                raise GateContractError(owner + ":regular-file-required")
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                size += len(chunk)
                digest.update(chunk)
    except OSError as error:
        raise GateContractError(owner + ":unreadable") from error
    if size == 0:
        raise GateContractError(owner + ":empty")
    return digest.hexdigest()


def _descriptor_binding(document: dict[str, Any]) -> tuple[dict[str, Any], dict[str, str]]:
    require_exact_keys(
        document,
        {"contract", "sourceSha", "evidenceClass", "files", "metadata"},
        "independent-review.descriptor",
    )
    if document["contract"] != EVIDENCE_CONTRACT:
        raise GateContractError("independent-review.descriptor:contract")
    source_sha = require_string(
        document["sourceSha"], "independent-review.descriptor.sourceSha"
    )
    if not SHA1_RE.fullmatch(source_sha):
        raise GateContractError("independent-review.descriptor:source-sha")
    evidence_class = require_string(
        document["evidenceClass"], "independent-review.descriptor.evidenceClass"
    )
    if evidence_class not in {"DEVICE", "STORE"}:
        raise GateContractError("independent-review.descriptor:class")
    metadata = document["metadata"]
    if not isinstance(metadata, dict):
        raise GateContractError("independent-review.descriptor:metadata")
    raw_files = document["files"]
    if not isinstance(raw_files, list) or not raw_files:
        raise GateContractError("independent-review.descriptor:files")

    refs: dict[str, str] = {}
    bound: list[dict[str, str]] = []
    for index, raw_ref in enumerate(raw_files):
        owner = "independent-review.descriptor.files[%d]" % index
        ref = require_exact_keys(raw_ref, {"id", "path", "sha256"}, owner)
        identifier = require_string(ref["id"], owner + ".id")
        if not ID_RE.fullmatch(identifier) or identifier in refs:
            raise GateContractError(owner + ":id")
        digest = require_sha256(ref["sha256"], owner + ".sha256")
        refs[identifier] = digest
        if identifier not in REVIEW_FILE_IDS:
            bound.append({"id": identifier, "sha256": digest})

    sidecars = REVIEW_FILE_IDS & set(refs)
    if not sidecars:
        raise IndependentReviewUnavailable("independent-review-missing")
    if sidecars != REVIEW_FILE_IDS:
        raise GateContractError("independent-review-sidecar-set")
    if not bound:
        raise GateContractError("independent-review-empty-file-set")
    bound.sort(key=lambda item: item["id"])
    return {
        "contract": EVIDENCE_CONTRACT,
        "sourceSha": source_sha,
        "evidenceClass": evidence_class,
        "metadata": metadata,
        "files": bound,
    }, refs


def _load_reviewer(
    trust_path: Path, reviewer_id: str, expected_key_digest: str
) -> str:
    raw = _read_regular(trust_path, "independent-review.trust")
    trust = load_json_bytes(raw, "independent-review.trust")
    require_exact_keys(trust, {"contract", "reviewers"}, "independent-review.trust")
    if trust["contract"] != TRUST_CONTRACT:
        raise GateContractError("independent-review.trust:contract")
    reviewers = trust["reviewers"]
    if not isinstance(reviewers, list):
        raise GateContractError("independent-review.trust:reviewers")
    if not reviewers:
        raise IndependentReviewUnavailable("independent-reviewer-not-enrolled")

    matches: list[dict[str, Any]] = []
    seen_ids: set[str] = set()
    seen_keys: set[str] = set()
    for index, raw_reviewer in enumerate(reviewers):
        owner = "independent-review.trust.reviewers[%d]" % index
        reviewer = require_exact_keys(
            raw_reviewer,
            {
                "id", "algorithm", "publicKey", "publicKeySha256", "independent",
                "status",
            },
            owner,
        )
        identity = require_string(reviewer["id"], owner + ".id")
        if (
            not ID_RE.fullmatch(identity)
            or identity.startswith("fixture")
            or identity in seen_ids
        ):
            raise GateContractError(owner + ":id")
        seen_ids.add(identity)
        if reviewer["algorithm"] != "ssh-ed25519":
            raise GateContractError(owner + ":algorithm")
        key = require_string(reviewer["publicKey"], owner + ".publicKey")
        if not PUBLIC_KEY_RE.fullmatch(key):
            raise GateContractError(owner + ":public-key")
        key_digest = require_sha256(
            reviewer["publicKeySha256"], owner + ".publicKeySha256"
        )
        if key_digest != sha256_bytes(key.encode("utf-8")) or key_digest in seen_keys:
            raise GateContractError(owner + ":public-key-hash")
        seen_keys.add(key_digest)
        require_bool(reviewer["independent"], owner + ".independent")
        if reviewer["status"] not in {"active", "revoked"}:
            raise GateContractError(owner + ":status")
        if identity == reviewer_id:
            matches.append(reviewer)

    if len(matches) != 1:
        raise GateContractError("independent-reviewer-untrusted")
    reviewer = matches[0]
    if (
        reviewer["independent"] is not True
        or reviewer["status"] != "active"
        or reviewer["publicKeySha256"] != expected_key_digest
    ):
        raise GateContractError("independent-reviewer-untrusted")
    return str(reviewer["publicKey"])


def _verify_signature(
    reviewer_id: str, public_key: str, attestation: bytes, signature: bytes
) -> None:
    ssh_keygen = shutil.which("ssh-keygen")
    if ssh_keygen is None:
        raise IndependentReviewUnavailable("independent-review-verifier-unavailable")
    try:
        with tempfile.TemporaryDirectory(prefix="sc-gate-bundle-review-") as directory:
            temporary = Path(directory)
            allowed = temporary / "allowed_signers"
            signature_path = temporary / "attestation.sig"
            allowed.write_text(reviewer_id + " " + public_key + "\n", encoding="utf-8")
            signature_path.write_bytes(signature)
            completed = subprocess.run(
                [
                    ssh_keygen,
                    "-Y",
                    "verify",
                    "-f",
                    str(allowed),
                    "-I",
                    reviewer_id,
                    "-n",
                    SIGNATURE_NAMESPACE,
                    "-s",
                    str(signature_path),
                ],
                input=attestation,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                check=False,
            )
    except OSError as error:
        raise GateContractError("independent-review-signature-verifier") from error
    if completed.returncode != 0:
        raise GateContractError("independent-review-signature-invalid")


def validate_independent_review(
    document: dict[str, Any], files: dict[str, Path], trust_path: Path
) -> dict[str, str]:
    """Validate one exact review over every non-review file in a DEVICE/STORE descriptor."""

    expected_descriptor, refs = _descriptor_binding(document)
    if set(files) != set(refs):
        raise GateContractError("independent-review-file-map")
    for identifier, path in sorted(files.items()):
        if identifier in REVIEW_FILE_IDS:
            continue
        if _stream_sha256(path, "independent-review.file." + identifier) != refs[identifier]:
            raise GateContractError("independent-review-file-hash:" + identifier)
    attestation_path = files[ATTESTATION_ID]
    signature_path = files[SIGNATURE_ID]
    attestation_raw = _read_regular(
        attestation_path, "independent-review.attestation"
    )
    signature_raw = _read_regular(signature_path, "independent-review.signature")
    if sha256_bytes(attestation_raw) != refs[ATTESTATION_ID]:
        raise GateContractError("independent-review-attestation-hash")
    if sha256_bytes(signature_raw) != refs[SIGNATURE_ID]:
        raise GateContractError("independent-review-signature-hash")

    attestation = load_json_bytes(attestation_raw, "independent-review.attestation")
    require_exact_keys(
        attestation,
        {
            "contract", "reviewerId", "publicKeySha256", "decision", "reviewedAtUtc",
            "descriptor",
        },
        "independent-review.attestation",
    )
    if attestation["contract"] != ATTESTATION_CONTRACT:
        raise GateContractError("independent-review-attestation-contract")
    reviewer_id = require_string(
        attestation["reviewerId"], "independent-review.attestation.reviewerId"
    )
    if not ID_RE.fullmatch(reviewer_id):
        raise GateContractError("independent-review-attestation-reviewer")
    public_key_digest = require_sha256(
        attestation["publicKeySha256"],
        "independent-review.attestation.publicKeySha256",
    )
    if attestation["decision"] != "PASS":
        raise GateContractError("independent-review-decision")
    require_rfc3339(
        attestation["reviewedAtUtc"], "independent-review.attestation.reviewedAtUtc"
    )
    attested_descriptor = attestation["descriptor"]
    if canonical_json(attested_descriptor) != canonical_json(expected_descriptor):
        raise GateContractError("independent-review-descriptor-binding")

    public_key = _load_reviewer(trust_path, reviewer_id, public_key_digest)
    _verify_signature(reviewer_id, public_key, attestation_raw, signature_raw)
    return {
        "reviewerId": reviewer_id,
        "attestationSha256": refs[ATTESTATION_ID],
        "publicKeySha256": public_key_digest,
    }
