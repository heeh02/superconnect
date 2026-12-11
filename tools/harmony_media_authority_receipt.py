#!/usr/bin/env python3
"""Validate detached snapshots and independent review for Harmony media rules."""

from __future__ import annotations

import argparse
import hashlib
import ipaddress
import json
import re
import sys
from datetime import datetime, timezone
from pathlib import Path, PurePosixPath
from typing import Any, Iterable, NoReturn
from urllib.parse import urlsplit


RECEIPT_CONTRACT = "superconnect.harmony-media-authority-receipt.v1"
REVIEW_CONTRACT = "superconnect.harmony-media-authority-review.v1"
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
IDENTIFIER_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:+-]*$")
UTC_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")
DOMAIN_RE = re.compile(
    r"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?"
    r"(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$"
)
FALLBACKS = {
    "third-party-size-summary", "historical-console-memory", "guessed-dimensions",
    "scaled-placeholder-media",
}


class AuthorityReceiptError(Exception):
    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


def fail(code: str) -> NoReturn:
    raise AuthorityReceiptError(code)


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


def canonical_digest(value: object) -> str:
    return hashlib.sha256(json.dumps(
        value, sort_keys=True, separators=(",", ":")
    ).encode("utf-8")).hexdigest()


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
        value = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique)
    except AuthorityReceiptError:
        raise
    except (OSError, UnicodeError, json.JSONDecodeError):
        fail(code + ":json")
    if not isinstance(value, dict):
        fail(code + ":root")
    return value


def evidence_file(root: Path, value: Any, code: str) -> tuple[str, Path]:
    name = text(value, code + ":name")
    relative = PurePosixPath(name)
    if relative.is_absolute() or len(relative.parts) != 1 or relative.name != name:
        fail(code + ":path")
    path = root / name
    if path.is_symlink() or not path.is_file():
        fail(code + ":file")
    try:
        path.resolve().relative_to(root.resolve())
    except (OSError, ValueError):
        fail(code + ":path")
    return name, path


def reviewer(value: Any) -> tuple[dict[str, str], str]:
    if not isinstance(value, dict):
        fail("review-authority")
    fields = {
        "type", "name", "organization", "attestationId", "attestationSha256",
    }
    keys(value, fields, "review-producer-fields")
    if value["type"] != "independent-reviewer":
        fail("review-authority")
    authority = {
        "type": value["type"],
        "name": text(value["name"], "reviewer-name"),
        "organization": text(value["organization"], "reviewer-organization"),
        "attestationId": text(value["attestationId"], "review-attestation-id", identifier=True),
    }
    return authority, sha256(value["attestationSha256"], "review-attestation-sha256")


def validate_authority_receipt(
    authority: dict[str, Any],
    authority_path: Path,
    receipt: Any,
    pack_dir: Path,
) -> set[str]:
    if authority_path.is_symlink() or not authority_path.is_file():
        fail("authority-file")
    try:
        authority_path.resolve().relative_to(pack_dir.resolve())
    except (OSError, ValueError):
        fail("authority-path")
    if not isinstance(receipt, dict):
        fail("receipt")
    fields = {
        "contract", "schemaVersion", "status", "authoritySha256", "reasonCode",
        "snapshots", "review",
    }
    keys(receipt, fields, "receipt-fields")
    if receipt["contract"] != RECEIPT_CONTRACT or receipt["schemaVersion"] != 1:
        fail("receipt-contract")
    status = authority.get("status")
    if receipt["status"] != status or status not in {"BLOCKED", "VERIFIED"}:
        fail("receipt-status")
    authority_digest = sha256(receipt["authoritySha256"], "authority-sha256")
    if hash_file(authority_path, "authority") != authority_digest:
        fail("authority-binding")
    snapshots = receipt["snapshots"]
    if status == "BLOCKED":
        exact = authority.get("exactSpecifications")
        reason = exact.get("reasonCode") if isinstance(exact, dict) else None
        if receipt["reasonCode"] != reason or snapshots != [] or receipt["review"] is not None:
            fail("blocked-claims")
        return set()
    if receipt["reasonCode"] is not None:
        fail("verified-reason")

    sources = authority.get("officialSources")
    if not isinstance(sources, list) or not isinstance(snapshots, list) \
            or len(snapshots) != len(sources) or len(snapshots) < 2:
        fail("snapshot-count")
    evidence_files: set[str] = set()
    snapshot_bindings: list[dict[str, str]] = []
    for index, (source, snapshot) in enumerate(zip(sources, snapshots)):
        if not isinstance(source, dict) or not isinstance(snapshot, dict):
            fail("snapshot")
        keys(snapshot, ("url", "file", "sha256", "observedAtUtc"), "snapshot-fields")
        if snapshot["url"] != source.get("url"):
            fail("snapshot-binding")
        name, path = evidence_file(pack_dir, snapshot["file"], "snapshot")
        expected = sha256(snapshot["sha256"], "snapshot-sha256")
        if expected not in name:
            fail("snapshot-filename")
        if hash_file(path, "snapshot") != expected:
            fail("snapshot-content")
        utc(snapshot["observedAtUtc"], "snapshot-observed-at")
        if name in evidence_files:
            fail("snapshot-duplicate")
        evidence_files.add(name)
        snapshot_bindings.append({"url": snapshot["url"], "sha256": expected})

    review = receipt["review"]
    if not isinstance(review, dict):
        fail("review")
    keys(review, ("reviewedAtUtc", "producer", "rawAttestation"), "review-fields")
    reviewed_at = utc(review["reviewedAtUtc"], "reviewed-at")
    authority_identity, attestation_digest = reviewer(review["producer"])
    raw = review["rawAttestation"]
    if not isinstance(raw, dict):
        fail("review-raw")
    keys(raw, ("file", "sha256"), "review-raw-fields")
    raw_name, raw_path = evidence_file(pack_dir, raw["file"], "review")
    raw_digest = sha256(raw["sha256"], "review-sha256")
    if raw_digest != attestation_digest or hash_file(raw_path, "review") != raw_digest:
        fail("review-content")
    if raw_name in evidence_files:
        fail("review-file-duplicate")
    evidence_files.add(raw_name)
    expected_review = {
        "contract": REVIEW_CONTRACT,
        "attestationId": authority_identity["attestationId"],
        "authority": authority_identity,
        "authoritySha256": authority_digest,
        "snapshotBindings": snapshot_bindings,
        "exactSpecificationsSha256": canonical_digest(authority["exactSpecifications"]),
        "reviewedAtUtc": reviewed_at,
        "result": {"status": "PASS", "code": "official-media-rules-reviewed"},
    }
    if load_json(raw_path, "review-attestation") != expected_review:
        fail("review-attestation-binding")
    return evidence_files


def huawei_url(value: Any) -> str:
    raw = text(value, "authority-url")
    try:
        parsed = urlsplit(raw)
        port = parsed.port
    except ValueError:
        fail("authority-url")
    host = (parsed.hostname or "").lower()
    if (
        parsed.scheme != "https"
        or host != "developer.huawei.com"
        or parsed.username is not None
        or parsed.password is not None
        or port not in (None, 443)
        or parsed.query
        or parsed.fragment
        or "%" in parsed.path
        or "\\" in parsed.path
        or DOMAIN_RE.fullmatch(host) is None
    ):
        fail("authority-url")
    try:
        ipaddress.ip_address(host)
    except ValueError:
        return raw
    fail("authority-url")


def exact_object(value: Any, expected: Iterable[str], code: str) -> dict[str, Any]:
    if not isinstance(value, dict):
        fail(code)
    keys(value, expected, code + "-fields")
    return value


def string_list(value: Any, code: str) -> list[str]:
    if not isinstance(value, list) or not value:
        fail(code)
    result = [text(item, code) for item in value]
    if len(result) != len(set(result)):
        fail(code + "-duplicate")
    return result


def dimensions(value: Any, code: str) -> list[list[int]]:
    if not isinstance(value, list) or not value or not all(
        isinstance(item, list)
        and len(item) == 2
        and all(isinstance(number, int) and not isinstance(number, bool) and number > 0
                for number in item)
        for item in value
    ):
        fail(code)
    return value


def validate_media_authority(
    document: Any,
    *,
    authority_path: Path | None = None,
    receipt: Any = None,
    pack_dir: Path | None = None,
) -> dict[str, Any] | None:
    top = exact_object(document, (
        "contract", "schemaVersion", "status", "scope", "accessedAtUtc",
        "officialSources", "exactSpecifications", "prohibitedFallbacks",
    ), "authority")
    if (
        top["contract"] != "superconnect.harmony-listing-media-authority.v1"
        or top["schemaVersion"] != 1
        or top["scope"] != "appgallery-harmonyos-listing-media"
        or top["status"] not in {"BLOCKED", "VERIFIED"}
    ):
        fail("authority-contract")
    utc(top["accessedAtUtc"], "authority-accessed-at")
    sources = top["officialSources"]
    if not isinstance(sources, list) or len(sources) < 2:
        fail("authority-sources")
    for source in sources:
        source = exact_object(
            source, ("url", "title", "lastUpdated", "observation", "supports"),
            "authority-source",
        )
        huawei_url(source["url"])
        text(source["title"], "authority-source-title")
        if source["lastUpdated"] is not None:
            text(source["lastUpdated"], "authority-source-updated")
        text(source["observation"], "authority-source-observation")
        text(source["supports"], "authority-source-supports")
    if set(string_list(top["prohibitedFallbacks"], "authority-fallbacks")) != FALLBACKS:
        fail("authority-fallbacks")
    exact = exact_object(
        top["exactSpecifications"], ("status", "reasonCode", "screenshots", "icon"),
        "authority-exact",
    )
    screenshots = exact_object(
        exact["screenshots"],
        ("minimumCount", "maximumCount", "allowedDimensionsPixels", "allowedFormats", "maximumBytes"),
        "authority-screenshots",
    )
    icon = exact_object(
        exact["icon"],
        ("required", "allowedDimensionsPixels", "allowedFormats", "maximumBytes"),
        "authority-icon",
    )
    if top["status"] == "BLOCKED":
        if exact["status"] != "BLOCKED" or not isinstance(exact["reasonCode"], str):
            fail("authority-blocked")
        if any(value is not None for value in screenshots.values()) \
                or any(value is not None for value in icon.values()):
            fail("authority-guessed")
        if receipt is not None:
            if authority_path is None or pack_dir is None:
                fail("authority-receipt-context")
            validate_authority_receipt(top, authority_path, receipt, pack_dir)
        return None
    if exact["status"] != "VERIFIED" or exact["reasonCode"] is not None:
        fail("authority-verified")
    minimum = screenshots["minimumCount"]
    maximum = screenshots["maximumCount"]
    maximum_bytes = screenshots["maximumBytes"]
    if any(isinstance(value, bool) or not isinstance(value, int)
           for value in (minimum, maximum, maximum_bytes)) \
            or minimum < 1 or maximum < minimum or maximum_bytes < 1:
        fail("authority-rules")
    dimensions(screenshots["allowedDimensionsPixels"], "authority-rules")
    screenshot_formats = set(string_list(screenshots["allowedFormats"], "authority-rules"))
    if not screenshot_formats <= {"PNG", "JPEG"}:
        fail("authority-rules")
    if not isinstance(icon["required"], bool) \
            or isinstance(icon["maximumBytes"], bool) \
            or not isinstance(icon["maximumBytes"], int) or icon["maximumBytes"] < 1:
        fail("authority-icon-rules")
    dimensions(icon["allowedDimensionsPixels"], "authority-icon-rules")
    icon_formats = set(string_list(icon["allowedFormats"], "authority-icon-rules"))
    if not icon_formats <= {"PNG", "JPEG"}:
        fail("authority-icon-rules")
    if authority_path is None or receipt is None or pack_dir is None:
        fail("authority-external-review-required")
    evidence_files = validate_authority_receipt(top, authority_path, receipt, pack_dir)
    return {**screenshots, "_evidenceFiles": sorted(evidence_files)}


def blocked_receipt(authority: dict[str, Any], authority_path: Path) -> dict[str, Any]:
    if authority.get("status") != "BLOCKED":
        fail("blocked-authority-required")
    exact = authority.get("exactSpecifications")
    reason = exact.get("reasonCode") if isinstance(exact, dict) else None
    if not isinstance(reason, str) or not reason:
        fail("blocked-reason")
    return {
        "contract": RECEIPT_CONTRACT,
        "schemaVersion": 1,
        "status": "BLOCKED",
        "authoritySha256": hash_file(authority_path, "authority"),
        "reasonCode": reason,
        "snapshots": [],
        "review": None,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    subparsers = parser.add_subparsers(dest="command", required=True)
    blocked_parser = subparsers.add_parser("blocked", allow_abbrev=False)
    blocked_parser.add_argument("--authority", required=True, type=Path)
    blocked_parser.add_argument("--output", required=True, type=Path)
    blocked_parser.add_argument("--replace", action="store_true")
    verify_parser = subparsers.add_parser("verify", allow_abbrev=False)
    verify_parser.add_argument("--authority", required=True, type=Path)
    verify_parser.add_argument("--receipt", required=True, type=Path)
    args = parser.parse_args()
    try:
        authority = load_json(args.authority, "authority")
        if args.command == "blocked":
            if args.output.parent.resolve() != args.authority.parent.resolve():
                fail("output-directory")
            if args.output.is_symlink() or (args.output.exists() and not args.output.is_file()):
                fail("output-file")
            if args.output.exists() and not args.replace:
                fail("output-exists")
            receipt = blocked_receipt(authority, args.authority)
            args.output.write_text(
                json.dumps(receipt, indent=2, sort_keys=True) + "\n", encoding="utf-8"
            )
            validate_media_authority(
                authority,
                authority_path=args.authority,
                receipt=receipt,
                pack_dir=args.authority.parent,
            )
            print("harmony_media_authority_receipt:BLOCKED:generated=" + str(args.output))
        else:
            receipt = load_json(args.receipt, "receipt")
            result = validate_media_authority(
                authority,
                authority_path=args.authority,
                receipt=receipt,
                pack_dir=args.authority.parent,
            )
            print("harmony_media_authority_receipt:%s" % (
                "BLOCKED" if result is None else "VERIFIED"
            ))
    except (AuthorityReceiptError, OSError) as error:
        code = error.code if isinstance(error, AuthorityReceiptError) else "io"
        print("harmony_media_authority_receipt:FAIL:" + code, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
