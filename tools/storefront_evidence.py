#!/usr/bin/env python3
"""Validate typed, release-bound evidence for the paid Standard storefronts."""

from __future__ import annotations

import hashlib
import json
import re
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path, PurePosixPath
from typing import Any, Mapping

from release_manifest import ReleaseManifestError
from release_manifest_v3 import load_and_validate_manifest
from storefront_attestation import (
    StorefrontAttestationError,
    producer_identity,
    result_code,
    validate_attestation,
)
from storefront_evidence_identity import (
    StorefrontEvidenceError,
    fail,
    keys as _keys,
    package_identity as _package_identity,
    sha256 as _sha256,
    text as _text,
    validate_companion_identity,
    validate_ready_identity,
)


DOSSIER_CONTRACT = "superconnect.storefront-evidence.v3"
RECEIPT_CONTRACT = "superconnect.storefront-evidence-receipt.v3"
BOUND_RELEASE_CATEGORIES = {"release-manifest-v3", "store-returned-artifact"}
TRANSACTION_CATEGORIES = {
    "paid-test-purchase": "purchase",
    "paid-test-restore": "restore",
    "paid-test-refund": "refund",
    "paid-test-revoke": "revoke",
    "paid-test-install": "install",
    "paid-test-upgrade": "upgrade",
}
SOURCE_SHA_RE = re.compile(r"^[0-9a-f]{40}(?:[0-9a-f]{24})?$")
UTC_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")


@dataclass(frozen=True)
class ArtifactBinding:
    source_sha: str
    release_manifest_sha256: str
    artifact_sha256: str
    signer_sha256: str
    version: str
    build: str
    package_id: str


@dataclass(frozen=True)
class DossierBinding:
    identity_id: str
    platform: str
    grant: str
    product_id: str
    price_observation_sha256: str
    target: ArtifactBinding
    mac_companion: ArtifactBinding


def _utc(value: Any, code: str) -> datetime:
    result = _text(value, code)
    if not UTC_RE.fullmatch(result):
        fail(code)
    try:
        parsed = datetime.strptime(result, "%Y-%m-%dT%H:%M:%SZ").replace(
            tzinfo=timezone.utc
        )
    except ValueError:
        fail(code)
    return parsed


def _safe_file(root: Path, value: Any, code: str) -> Path:
    raw = _text(value, code + ":path")
    relative = PurePosixPath(raw)
    if (
        relative.is_absolute()
        or relative.as_posix() != raw
        or not relative.parts
        or any(part in ("", ".", "..") for part in relative.parts)
    ):
        fail(code + ":path")
    if root.is_symlink() or not root.is_dir():
        fail("evidence-root")
    current = root
    for part in relative.parts:
        current /= part
        if current.is_symlink():
            fail(code + ":symlink")
    if not current.is_file():
        fail(code + ":file")
    return current


def _hash_file(path: Path, code: str) -> str:
    digest = hashlib.sha256()
    size = 0
    try:
        with path.open("rb") as source:
            for block in iter(lambda: source.read(1024 * 1024), b""):
                size += len(block)
                digest.update(block)
    except OSError:
        fail(code + ":file")
    if size == 0:
        fail(code + ":empty")
    return digest.hexdigest()


def _load_json(path: Path, code: str) -> dict[str, Any]:
    def unique_pairs(items: list[tuple[str, Any]]) -> dict[str, Any]:
        result: dict[str, Any] = {}
        for key, value in items:
            if key in result:
                fail("duplicate-json-key:" + key)
            result[key] = value
        return result

    def nonfinite(value: str) -> None:
        fail("nonfinite-number:" + value)

    try:
        document = json.loads(
            path.read_text(encoding="utf-8"),
            object_pairs_hook=unique_pairs,
            parse_constant=nonfinite,
        )
    except StorefrontEvidenceError:
        raise
    except (OSError, UnicodeError, json.JSONDecodeError):
        fail(code + ":json")
    if not isinstance(document, dict):
        fail(code + ":root")
    return document


def _producer(value: Any, kind: str, code: str) -> str:
    if not isinstance(value, dict):
        fail(code)
    try:
        identity = producer_identity(value, kind)
    except StorefrontAttestationError as error:
        fail(error.code)
    producer_type = identity["type"]
    if producer_type in {"release-tool", "store-api", "independent-collector"}:
        _text(value["name"], code + ":name", identifier=True)
        _text(value["version"], code + ":version", identifier=True)
    elif producer_type == "independent-reviewer":
        _text(value["name"], code + ":name")
        _text(value["organization"], code + ":organization")
    _text(value["attestationId"], code + ":attestation-id", identifier=True)
    return _sha256(value["attestationSha256"], code + ":attestation-sha256")


def _transaction(value: Any, kind: str, code: str) -> str | None:
    expected = TRANSACTION_CATEGORIES.get(kind)
    if expected is None:
        if value is not None:
            fail(code + ":unexpected")
        return None
    if not isinstance(value, dict):
        fail(code)
    _keys(value, ("id", "operation", "startedAtUtc", "completedAtUtc"), code + "-fields")
    identifier = _text(value["id"], code + ":id", identifier=True)
    if value["operation"] != expected:
        fail("transaction-operation")
    started = _utc(value["startedAtUtc"], code + ":started")
    completed = _utc(value["completedAtUtc"], code + ":completed")
    if completed < started:
        fail(code + ":time-order")
    return identifier


def _raw_logs(root: Path, value: Any, code: str) -> dict[str, Path]:
    if not isinstance(value, list) or not value:
        fail(code)
    normalized: list[tuple[str, str]] = []
    result: dict[str, Path] = {}
    paths: set[str] = set()
    for index, raw in enumerate(value):
        owner = f"{code}[{index}]"
        if not isinstance(raw, dict):
            fail(owner)
        _keys(raw, ("role", "path", "sha256"), owner + "-fields")
        role = _text(raw["role"], owner + ":role", identifier=True)
        raw_path = _text(raw["path"], owner + ":path")
        if role in result or raw_path in paths:
            fail(code + ":duplicate")
        path = _safe_file(root, raw_path, owner)
        expected = _sha256(raw["sha256"], owner + ":sha256")
        if _hash_file(path, owner) != expected:
            fail(owner + ":content")
        result[role] = path
        paths.add(raw_path)
        normalized.append((role, raw_path))
    if normalized != sorted(normalized):
        fail(code + ":canonical-order")
    return result


def _receipt(
    root: Path,
    value: Any,
    identity: dict[str, Any],
    category: str,
) -> tuple[ArtifactBinding, dict[str, Path], str | None]:
    code = "receipt:" + category
    if not isinstance(value, dict):
        fail(code)
    fields = (
        "contract", "kind", "platform", "listingId", "packageIdentity", "sourceSha",
        "releaseManifestSha256", "artifactSha256", "signerSha256", "version", "build",
        "observedAtUtc", "producer", "rawLogs", "transaction", "result",
    )
    _keys(value, fields, code + "-fields")
    if value["contract"] != RECEIPT_CONTRACT or value["kind"] != category:
        fail("receipt-kind")
    if value["platform"] != identity["platform"]:
        fail("platform")
    if value["listingId"] != identity["listingId"]:
        fail("listing")
    if _package_identity(value["packageIdentity"], code + ":package") != identity["packageIdentity"]:
        fail("package")
    source = _text(value["sourceSha"], code + ":source")
    if not SOURCE_SHA_RE.fullmatch(source):
        fail(code + ":source")
    binding = ArtifactBinding(
        source_sha=source,
        release_manifest_sha256=_sha256(value["releaseManifestSha256"], code + ":manifest"),
        artifact_sha256=_sha256(value["artifactSha256"], code + ":artifact"),
        signer_sha256=_sha256(value["signerSha256"], code + ":signer"),
        version=_text(value["version"], code + ":version", identifier=True),
        build=_text(value["build"], code + ":build", identifier=True),
        package_id=identity["packageIdentity"]["packageId"],
    )
    _utc(value["observedAtUtc"], code + ":observed")
    attestation_sha256 = _producer(value["producer"], category, code + ":producer")
    if category == "release-manifest-v3" and value["producer"]["attestationId"] != (
        "release-manifest-" + binding.release_manifest_sha256
    ):
        fail("release-attestation-id")
    logs = _raw_logs(root, value["rawLogs"], code + ":raw-logs")
    if set(logs) != {category}:
        fail("raw-log-role")
    if _hash_file(logs[category], code + ":attestation") != attestation_sha256:
        fail("attestation-binding")
    try:
        validate_attestation(value, category, logs[category], value["producer"])
    except StorefrontAttestationError as error:
        fail(error.code)
    transaction = _transaction(value["transaction"], category, code + ":transaction")
    result = value["result"]
    if not isinstance(result, dict):
        fail(code + ":result")
    _keys(result, ("status", "code"), code + ":result-fields")
    if result["status"] != "PASS":
        fail(code + ":result-status")
    if result["code"] != result_code(category):
        fail("result-code")
    return binding, logs, transaction


def _manifest_artifact(manifest: dict[str, Any], platform: str) -> dict[str, Any]:
    selected = [item for item in manifest["artifacts"] if item["platform"] == platform]
    if len(selected) != 1:
        fail("manifest-platform-artifact")
    return selected[0]


def _artifact_binding(
    manifest_sha: str, source_sha: str, artifact: dict[str, Any]
) -> ArtifactBinding:
    return ArtifactBinding(
        source_sha=source_sha,
        release_manifest_sha256=manifest_sha,
        artifact_sha256=artifact["sha256"],
        signer_sha256=artifact["signing"]["certificateSha256"],
        version=artifact["version"],
        build=artifact["build"],
        package_id=artifact["bundleId"],
    )


def validate_dossier(
    relative_path: Any,
    evidence_root: Path,
    expected_identity: dict[str, Any],
    required_categories: set[str],
    *,
    expected_storefront: str | None,
    commercial_authority: Mapping[str, Any] | None = None,
) -> DossierBinding:
    identity = validate_ready_identity(expected_identity)
    dossier_path = _safe_file(evidence_root, relative_path, "dossier")
    dossier = _load_json(dossier_path, "dossier")
    _keys(dossier, ("contract", "identity", "receipts"), "dossier-fields")
    if dossier["contract"] != DOSSIER_CONTRACT:
        fail("dossier-contract")
    if dossier["identity"] != expected_identity or validate_ready_identity(dossier["identity"]) != identity:
        fail("dossier-identity")
    raw_receipts = dossier["receipts"]
    if not isinstance(raw_receipts, list) or not raw_receipts:
        fail("receipts")
    categories: list[str] = []
    for raw in raw_receipts:
        if not isinstance(raw, dict) or not isinstance(raw.get("kind"), str):
            fail("receipt-kind")
        categories.append(raw["kind"])
    if len(set(categories)) != len(categories):
        fail("duplicate-category")
    expected = required_categories | BOUND_RELEASE_CATEGORIES
    if set(categories) != expected:
        fail("category-set")
    if categories != sorted(categories):
        fail("category-order")

    parsed: dict[str, tuple[ArtifactBinding, dict[str, Path], str | None]] = {}
    transaction_ids: list[str] = []
    for raw in raw_receipts:
        category = raw["kind"]
        parsed[category] = _receipt(evidence_root, raw, identity, category)
        transaction_id = parsed[category][2]
        if transaction_id is not None:
            transaction_ids.append(transaction_id)
    if len(set(transaction_ids)) != len(transaction_ids):
        fail("transaction-duplicate")
    bindings = {item[0] for item in parsed.values()}
    if len(bindings) != 1:
        fail("receipt-binding")
    receipt_binding = next(iter(bindings))

    release_logs = parsed["release-manifest-v3"][1]
    if set(release_logs) != {"release-manifest-v3"}:
        fail("release-manifest-raw-log")
    returned_logs = parsed["store-returned-artifact"][1]
    if "store-returned-artifact" not in returned_logs:
        fail("store-returned-raw-log")
    manifest_path = release_logs["release-manifest-v3"]
    if _hash_file(manifest_path, "release-manifest") != receipt_binding.release_manifest_sha256:
        fail("manifest-digest")
    try:
        manifest = load_and_validate_manifest(
            manifest_path, commercial_authority=commercial_authority
        )
    except ReleaseManifestError as error:
        fail("manifest:" + error.code)
    release = manifest["release"]
    if (
        release["gitSha"] != receipt_binding.source_sha
        or release["version"] != receipt_binding.version
        or release["build"] != receipt_binding.build
    ):
        fail("manifest-release-binding")
    target = _manifest_artifact(manifest, identity["platform"])
    manifest_target = _artifact_binding(
        receipt_binding.release_manifest_sha256, receipt_binding.source_sha, target
    )
    if manifest_target != receipt_binding:
        fail("manifest-artifact-binding")
    commercial = manifest["commercial"]
    if expected_storefront is not None and (
        commercial["storefront"] != expected_storefront
        or commercial["platform"] != identity["platform"]
        or commercial["contractId"] != identity["contractId"]
        or commercial["offerId"] != identity["offerId"]
        or commercial["grant"] != identity["grant"]
        or commercial["listingId"] != identity["listingId"]
        or commercial["salesModel"] != identity["salesModel"]
        or commercial["currency"] != identity["currency"]
        or commercial["priceMinor"] != identity["priceMinor"]
        or commercial["priceObservationSha256"] != identity["priceObservationSha256"]
        or commercial["productId"] != identity["productId"]
    ):
        fail("manifest-commercial-binding")
    mac = _manifest_artifact(manifest, "macos")
    mac_binding = _artifact_binding(
        receipt_binding.release_manifest_sha256, receipt_binding.source_sha, mac
    )
    return DossierBinding(
        identity["id"], identity["platform"], identity["grant"], identity["productId"],
        identity["priceObservationSha256"], manifest_target, mac_binding,
    )


def validate_artifact_dossier(
    relative_path: Any,
    evidence_root: Path,
    expected_identity: dict[str, Any],
    expected_binding: ArtifactBinding,
    required_categories: set[str],
    *,
    dossier_contract: str,
) -> None:
    if dossier_contract != "superconnect.mac-companion-evidence.v1":
        fail("artifact-dossier-contract")
    identity = validate_companion_identity(expected_identity)
    dossier_path = _safe_file(evidence_root, relative_path, "artifact-dossier")
    dossier = _load_json(dossier_path, "artifact-dossier")
    _keys(dossier, ("contract", "identity", "receipts"), "artifact-dossier-fields")
    if dossier["contract"] != dossier_contract:
        fail("artifact-dossier-contract")
    if (
        dossier["identity"] != expected_identity
        or validate_companion_identity(dossier["identity"]) != identity
    ):
        fail("dossier-identity")
    receipts = dossier["receipts"]
    if not isinstance(receipts, list) or not receipts:
        fail("receipts")
    categories = [
        receipt.get("kind") if isinstance(receipt, dict) else None
        for receipt in receipts
    ]
    if any(not isinstance(category, str) for category in categories):
        fail("receipt-kind")
    if len(set(categories)) != len(categories):
        fail("duplicate-category")
    if set(categories) != required_categories:
        fail("category-set")
    if categories != sorted(categories):
        fail("category-order")
    bindings = {
        _receipt(evidence_root, receipt, identity, receipt["kind"])[0]
        for receipt in receipts
    }
    if bindings != {expected_binding}:
        fail("receipt-binding")


def require_common_mac_companion(
    bindings: list[DossierBinding], *, expected_count: int | None = None
) -> None:
    if expected_count is not None and len(bindings) != expected_count:
        fail("mac-companion-count")
    common = {
        (
            value.mac_companion.source_sha,
            value.mac_companion.artifact_sha256,
            value.mac_companion.signer_sha256,
            value.mac_companion.version,
            value.mac_companion.build,
            value.mac_companion.package_id,
        )
        for value in bindings
    }
    if len(common) > 1:
        fail("mac-companion-binding")
