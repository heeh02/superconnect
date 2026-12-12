"""Receipt binding for exact-source prebuilt Core archives."""

from __future__ import annotations

import hashlib
from pathlib import Path

from harmony_device_debug.contracts import (
    CORE_PROFILE,
    CORE_VARIANT,
    TARGET,
    canonical,
    hash_file,
    reject,
    strict_json_bytes,
)

def core_receipt(
    receipt_path: Path,
    archive: Path,
    manifest: Path,
    *,
    source_sha: str,
    source_tree: str,
) -> dict[str, object]:
    try:
        raw = receipt_path.read_bytes()
    except OSError:
        reject("core-receipt-missing")
    document = strict_json_bytes(raw, "core-receipt-json")
    if raw != canonical(document):
        reject("core-receipt-not-canonical")
    if document.get("contract") != {
        "name": "superconnect.core-ffi-receipt", "version": 1,
    }:
        reject("core-receipt-contract")
    source, build, artifact = (
        document.get("source"), document.get("build"), document.get("artifact")
    )
    if (
        not isinstance(source, dict)
        or source.get("gitSha") != source_sha
        or source.get("gitTree") != source_tree
        or source.get("dirty") is not False
    ):
        reject("core-receipt-source-binding")
    if (
        not isinstance(build, dict)
        or build.get("target") != TARGET
        or build.get("profile") != CORE_PROFILE
        or build.get("variant") != CORE_VARIANT
        or build.get("rustVersion") != "1.97.1"
    ):
        reject("core-receipt-build-binding")
    if (
        not isinstance(artifact, dict)
        or artifact.get("file") != archive.name
        or artifact.get("sha256") != hash_file(archive)
        or artifact.get("size") != archive.stat().st_size
    ):
        reject("core-receipt-artifact-binding")
    manifest_sha256 = hash_file(manifest)
    inputs = document.get("inputs")
    if not isinstance(inputs, dict) or inputs.get("abiManifestSha256") != manifest_sha256:
        reject("core-receipt-manifest-binding")
    return {
        "archiveSha256": artifact["sha256"],
        "abiManifestSha256": manifest_sha256,
        "receiptSha256": hashlib.sha256(raw).hexdigest(),
        "receiptStatus": "VERIFIED",
        "sourceGitSha": source_sha,
        "target": TARGET,
        "profile": CORE_PROFILE,
        "variant": CORE_VARIANT,
    }
