#!/usr/bin/env python3
"""Authority rules for typed storefront evidence attestations."""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any


MACHINE_AUTHORITIES = {"release-tool", "store-api", "independent-collector"}
COLLECTOR_CATEGORIES = {
    "store-returned-artifact",
    "paid-test-purchase",
    "paid-test-restore",
    "paid-test-refund",
    "paid-test-revoke",
    "paid-test-install",
    "paid-test-upgrade",
}
DEVICE_CATEGORIES = {
    "signed-device-acceptance",
    "windows-device-acceptance",
    "public-download-and-update-channel",
}
COMPANION_CATEGORIES = {
    "developer-id-application-certificate",
    "notarytool-profile",
    "production-commercial-trust-anchor",
    "signed-grant-cache-and-restore",
    "signed-device-acceptance",
    "public-download-and-update-channel",
}


class StorefrontAttestationError(Exception):
    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


def fail(code: str) -> None:
    raise StorefrontAttestationError(code)


def authority_types(kind: str) -> set[str]:
    if kind in {"release-manifest-v2", "release-manifest-v3"}:
        return {"release-tool"}
    if kind in COLLECTOR_CATEGORIES:
        return {"store-api", "independent-collector"}
    if kind in DEVICE_CATEGORIES or kind in COMPANION_CATEGORIES:
        return {"independent-collector", "independent-reviewer"}
    return {"store-api", "independent-reviewer"}


def result_code(kind: str) -> str:
    return {
        "release-manifest-v2": "release-manifest-validated",
        "release-manifest-v3": "release-manifest-validated",
        "store-returned-artifact": "store-returned-artifact-matched",
        "paid-test-purchase": "paid-purchase-succeeded",
        "paid-test-restore": "paid-restore-succeeded",
        "paid-test-refund": "paid-refund-succeeded",
        "paid-test-revoke": "paid-revoke-succeeded",
        "paid-test-install": "paid-install-succeeded",
        "paid-test-upgrade": "paid-upgrade-succeeded",
    }.get(kind, kind + "-verified")


def producer_identity(producer: dict[str, Any], kind: str) -> dict[str, Any]:
    producer_type = producer.get("type")
    if not isinstance(producer_type, str) or producer_type not in authority_types(kind):
        fail("authority")
    common = {"type", "name", "attestationId", "attestationSha256"}
    if producer_type in MACHINE_AUTHORITIES:
        if set(producer) != common | {"version"}:
            fail("producer-fields")
        if kind in {"release-manifest-v2", "release-manifest-v3"}:
            version = kind.rsplit("v", 1)[1]
            if (
                producer["name"] != "superconnect-" + kind
                or producer["version"] != version
            ):
                fail("release-tool-identity")
        fields = ("type", "name", "version", "attestationId")
    else:
        if set(producer) != common | {"organization"}:
            fail("producer-fields")
        fields = ("type", "name", "organization", "attestationId")
    return {field: producer[field] for field in fields}


def _load(path: Path) -> dict[str, Any]:
    def pairs(items: list[tuple[str, Any]]) -> dict[str, Any]:
        result: dict[str, Any] = {}
        for key, value in items:
            if key in result:
                fail("attestation-duplicate-json-key")
            result[key] = value
        return result

    try:
        value = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=pairs)
    except StorefrontAttestationError:
        raise
    except (OSError, UnicodeError, json.JSONDecodeError):
        fail("attestation-json")
    if not isinstance(value, dict):
        fail("attestation-root")
    return value


def validate_attestation(
    receipt: dict[str, Any], kind: str, path: Path, producer: dict[str, Any]
) -> None:
    if kind in {"release-manifest-v2", "release-manifest-v3"}:
        return
    authority = producer_identity(producer, kind)
    expected = {
        "contract": "superconnect.storefront-attestation.v1",
        "attestationId": producer["attestationId"],
        "authority": authority,
        "kind": kind,
        "platform": receipt["platform"],
        "listingId": receipt["listingId"],
        "packageIdentity": receipt["packageIdentity"],
        "sourceSha": receipt["sourceSha"],
        "releaseManifestSha256": receipt["releaseManifestSha256"],
        "artifactSha256": receipt["artifactSha256"],
        "signerSha256": receipt["signerSha256"],
        "version": receipt["version"],
        "build": receipt["build"],
        "observedAtUtc": receipt["observedAtUtc"],
        "transaction": receipt["transaction"],
        "result": receipt["result"],
    }
    if _load(path) != expected:
        fail("attestation-content-binding")
