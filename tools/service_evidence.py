#!/usr/bin/env python3
"""Validate typed evidence for the out-of-band CNY 666 requirement-review service."""

from __future__ import annotations

import hashlib
import ipaddress
import json
import re
from datetime import datetime, timezone
from pathlib import Path, PurePosixPath
from typing import Any, Iterable, NoReturn
from urllib.parse import urlsplit


DOSSIER_CONTRACT = "superconnect.requirement-review-service-evidence.v1"
RECEIPT_CONTRACT = "superconnect.requirement-review-service-evidence-receipt.v1"
ATTESTATION_CONTRACT = "superconnect.requirement-review-service-attestation.v1"
CHECKOUT_CATEGORY = "public-checkout-and-support-owner"
IDENTIFIER_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:+-]*$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
UTC_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")
DNS_LABEL_RE = re.compile(r"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$")


class ServiceEvidenceError(Exception):
    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


def fail(code: str) -> NoReturn:
    raise ServiceEvidenceError(code)


def keys(value: dict[str, Any], expected: Iterable[str], code: str) -> None:
    if set(value) != set(expected):
        fail(code)


def text(value: Any, code: str, *, identifier: bool = False) -> str:
    if not isinstance(value, str) or not value or value.strip() != value:
        fail(code)
    if identifier and not IDENTIFIER_RE.fullmatch(value):
        fail(code)
    return value


def sha256(value: Any, code: str) -> str:
    result = text(value, code)
    if not SHA256_RE.fullmatch(result):
        fail(code)
    return result


def utc(value: Any, code: str) -> str:
    result = text(value, code)
    if not UTC_RE.fullmatch(result):
        fail(code)
    try:
        datetime.strptime(result, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
    except ValueError:
        fail(code)
    return result


def public_url(value: Any) -> str:
    raw = text(value, "public-url")
    try:
        parsed = urlsplit(raw)
        port = parsed.port
    except ValueError:
        fail("public-url")
    host = parsed.hostname
    if (
        parsed.scheme != "https"
        or host is None
        or parsed.username is not None
        or parsed.password is not None
        or parsed.fragment
        or parsed.query
        or port not in (None, 443)
        or not parsed.path.startswith("/")
    ):
        fail("public-url")
    host = host.lower()
    try:
        ipaddress.ip_address(host)
    except ValueError:
        pass
    else:
        fail("public-url")
    labels = host.split(".")
    if (
        len(labels) < 2
        or host == "localhost"
        or host.endswith(".local")
        or any(not DNS_LABEL_RE.fullmatch(label) for label in labels)
    ):
        fail("public-url")
    return raw


def canonical_digest(value: object) -> str:
    return hashlib.sha256(json.dumps(
        value, ensure_ascii=False, sort_keys=True, separators=(",", ":")
    ).encode("utf-8")).hexdigest()


def validate_identity(value: Any) -> dict[str, Any]:
    if not isinstance(value, dict):
        fail("service-identity")
    fields = (
        "id", "currency", "priceMinor", "serviceModel", "saleChannel", "runtimeGrant",
        "publicCheckoutUrl", "publicSupportUrl",
    )
    keys(value, fields, "service-identity-fields")
    if (
        value["id"] != "custom-request-666"
        or value["currency"] != "CNY"
        or value["priceMinor"] != 66600
        or value["serviceModel"] != "one-time-feasibility-review"
        or value["saleChannel"] != "separate-service-contract"
        or value["runtimeGrant"] is not None
    ):
        fail("service-identity")
    return {
        "id": value["id"],
        "currency": value["currency"],
        "priceMinor": value["priceMinor"],
        "serviceModel": value["serviceModel"],
        "saleChannel": value["saleChannel"],
        "runtimeGrant": None,
        "publicCheckoutUrl": public_url(value["publicCheckoutUrl"]),
        "publicSupportUrl": public_url(value["publicSupportUrl"]),
    }


def safe_file(root: Path, value: Any, code: str) -> Path:
    raw = text(value, code + ":path")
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


def hash_file(path: Path, code: str) -> str:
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


def load_json(path: Path, code: str) -> dict[str, Any]:
    def unique(items: list[tuple[str, Any]]) -> dict[str, Any]:
        result: dict[str, Any] = {}
        for key, value in items:
            if key in result:
                fail("duplicate-json-key:" + key)
            result[key] = value
        return result

    try:
        value = json.loads(
            path.read_text(encoding="utf-8"),
            object_pairs_hook=unique,
            parse_constant=lambda value: fail("nonfinite-number:" + value),
        )
    except ServiceEvidenceError:
        raise
    except (OSError, UnicodeError, json.JSONDecodeError):
        fail(code + ":json")
    if not isinstance(value, dict):
        fail(code + ":root")
    return value


def producer(value: Any, kind: str) -> tuple[dict[str, Any], str]:
    if not isinstance(value, dict):
        fail("producer")
    common = {"type", "name", "attestationId", "attestationSha256"}
    producer_type = value.get("type")
    if producer_type == "independent-reviewer":
        keys(value, common | {"organization"}, "producer-fields")
        authority = {
            "type": producer_type,
            "name": text(value["name"], "producer-name"),
            "organization": text(value["organization"], "producer-organization"),
            "attestationId": text(value["attestationId"], "attestation-id", identifier=True),
        }
    elif producer_type == "independent-collector" and kind == CHECKOUT_CATEGORY:
        keys(value, common | {"version"}, "producer-fields")
        authority = {
            "type": producer_type,
            "name": text(value["name"], "producer-name", identifier=True),
            "version": text(value["version"], "producer-version", identifier=True),
            "attestationId": text(value["attestationId"], "attestation-id", identifier=True),
        }
    else:
        fail("authority")
    return authority, sha256(value["attestationSha256"], "attestation-sha256")


def validate_receipt(
    root: Path, receipt: Any, identity_digest: str, category: str
) -> None:
    if not isinstance(receipt, dict):
        fail("receipt")
    fields = (
        "contract", "kind", "identitySha256", "observedAtUtc", "producer", "rawLogs",
        "result",
    )
    keys(receipt, fields, "receipt-fields")
    if receipt["contract"] != RECEIPT_CONTRACT or receipt["kind"] != category:
        fail("receipt-kind")
    if sha256(receipt["identitySha256"], "identity-sha256") != identity_digest:
        fail("identity-binding")
    observed = utc(receipt["observedAtUtc"], "observed-at")
    authority, attestation_digest = producer(receipt["producer"], category)
    logs = receipt["rawLogs"]
    if not isinstance(logs, list) or len(logs) != 1 or not isinstance(logs[0], dict):
        fail("raw-logs")
    raw = logs[0]
    keys(raw, ("role", "path", "sha256"), "raw-log-fields")
    if raw["role"] != category:
        fail("raw-log-role")
    path = safe_file(root, raw["path"], "raw-log")
    raw_digest = sha256(raw["sha256"], "raw-log-sha256")
    if hash_file(path, "raw-log") != raw_digest:
        fail("raw-log:content")
    if raw_digest != attestation_digest:
        fail("attestation-binding")
    result = receipt["result"]
    if not isinstance(result, dict):
        fail("result")
    keys(result, ("status", "code"), "result-fields")
    if result != {"status": "PASS", "code": category + "-verified"}:
        fail("result")
    expected = {
        "contract": ATTESTATION_CONTRACT,
        "attestationId": authority["attestationId"],
        "authority": authority,
        "identitySha256": identity_digest,
        "kind": category,
        "observedAtUtc": observed,
        "result": result,
    }
    if load_json(path, "attestation") != expected:
        fail("attestation-content-binding")


def validate_service_dossier(
    relative_path: Any,
    evidence_root: Path,
    expected_identity: dict[str, Any],
    required_categories: set[str],
) -> str:
    identity = validate_identity(expected_identity)
    identity_digest = canonical_digest(identity)
    path = safe_file(evidence_root, relative_path, "dossier")
    dossier = load_json(path, "dossier")
    keys(dossier, ("contract", "identity", "receipts"), "dossier-fields")
    if dossier["contract"] != DOSSIER_CONTRACT:
        fail("dossier-contract")
    if dossier["identity"] != expected_identity or validate_identity(dossier["identity"]) != identity:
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
    for receipt in receipts:
        validate_receipt(evidence_root, receipt, identity_digest, receipt["kind"])
    return identity_digest
