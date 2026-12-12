#!/usr/bin/env python3
"""Create and verify the Standard release manifest v3."""

from __future__ import annotations

import argparse
import json
import os
import sys
import tempfile
from pathlib import Path
from typing import Any, Dict, List, Sequence

from release_manifest import (
    CONTRACT_NAME,
    CURRENT_CORE_ABI,
    SHA256_RE,
    ReleaseManifestError,
    _release,
    hash_artifact,
    load_json,
    manifest_sha256,
    reject,
    require_keys,
    require_object,
    require_positive_int,
    require_relative_file,
    require_string,
)
from release_manifest_v3_artifacts import (
    artifact as _artifact,
    composition as _composition,
)


CONTRACT_VERSION = 3
SECURE_CONNECTION_CONTRACT = "SC-SECURE-CONNECTION-v1"
CURRENT_PROTOCOL = {
    "frame": 1,
    "auth": "SC-AUTH-v1",
    "record": "SC-RECORD-v1",
    "capability": 1,
}

def _artifact_path(manifest_path: Path, relative: str) -> Path:
    base = manifest_path.parent.resolve()
    current = base
    for part in Path(relative).parts:
        current /= part
        if current.is_symlink():
            reject("artifact-symlink", "$.artifacts", "artifact path contains a symlink")
    try:
        current.relative_to(base)
    except ValueError:
        reject("artifact-path", "$.artifacts", "artifact escapes the manifest directory")
    return current


def _compatibility(value: Any) -> Dict[str, Any]:
    compatibility = require_object(value, "$.compatibility")
    require_keys(
        compatibility,
        ("companionCompatibilityId", "coreAbi", "secureConnection", "protocol"),
        "$.compatibility",
    )
    core_abi = require_positive_int(compatibility["coreAbi"], "$.compatibility.coreAbi")
    secure = require_string(
        compatibility["secureConnection"], "$.compatibility.secureConnection", True
    )
    protocol = require_object(compatibility["protocol"], "$.compatibility.protocol")
    require_keys(protocol, CURRENT_PROTOCOL, "$.compatibility.protocol")
    normalized_protocol = {
        "frame": require_positive_int(protocol["frame"], "$.compatibility.protocol.frame"),
        "auth": require_string(protocol["auth"], "$.compatibility.protocol.auth"),
        "record": require_string(protocol["record"], "$.compatibility.protocol.record"),
        "capability": require_positive_int(
            protocol["capability"], "$.compatibility.protocol.capability"
        ),
    }
    if (
        core_abi != CURRENT_CORE_ABI
        or secure != SECURE_CONNECTION_CONTRACT
        or normalized_protocol != CURRENT_PROTOCOL
    ):
        reject("compatibility", "$.compatibility", "portable contract identity differs")
    return {
        "companionCompatibilityId": require_string(
            compatibility["companionCompatibilityId"],
            "$.compatibility.companionCompatibilityId",
            True,
        ),
        "coreAbi": core_abi,
        "secureConnection": secure,
        "protocol": normalized_protocol,
    }


def validate_manifest(
    document: Any,
    manifest_path: Path,
    verify_artifacts: bool = True,
) -> Dict[str, Any]:
    root = require_object(document, "$")
    require_keys(root, ("contract", "release", "compatibility", "artifacts"), "$")
    contract = require_object(root["contract"], "$.contract")
    require_keys(contract, ("name", "version"), "$.contract")
    if (
        require_string(contract["name"], "$.contract.name") != CONTRACT_NAME
        or require_positive_int(contract["version"], "$.contract.version") != CONTRACT_VERSION
    ):
        reject("contract-version", "$.contract", "expected release-manifest v3")
    release = _release(root["release"])
    compatibility = _compatibility(root["compatibility"])
    raw_artifacts = root["artifacts"]
    if not isinstance(raw_artifacts, list) or not raw_artifacts:
        reject("artifact-missing", "$.artifacts", "expected artifact array")
    artifacts = [
        _artifact(raw, "$.artifacts[%d]" % index, release, True)
        for index, raw in enumerate(raw_artifacts)
    ]
    if artifacts != sorted(artifacts, key=lambda item: (item["platform"], item["name"])):
        reject("canonical-order", "$.artifacts", "artifacts must use canonical order")
    _composition(artifacts)
    if verify_artifacts:
        for index, artifact in enumerate(artifacts):
            kind, digest = hash_artifact(_artifact_path(manifest_path, artifact["file"]))
            if kind != artifact["kind"] or digest != artifact["sha256"]:
                reject("artifact-hash", "$.artifacts[%d]" % index, "artifact bytes changed")
            receipt = _artifact_path(
                manifest_path, artifact["signing"]["inspectionReceipt"]
            )
            receipt_kind, receipt_digest = hash_artifact(receipt)
            if (
                receipt_kind != "file"
                or receipt_digest != artifact["signing"]["inspectionReceiptSha256"]
            ):
                reject(
                    "inspection-receipt-hash",
                    "$.artifacts[%d].signing" % index,
                    "inspection receipt bytes changed",
                )
    return {
        "contract": {"name": CONTRACT_NAME, "version": CONTRACT_VERSION},
        "release": release,
        "compatibility": compatibility,
        "artifacts": artifacts,
    }


def load_and_validate_manifest(
    path: Path,
    verify_artifacts: bool = True,
) -> Dict[str, Any]:
    if path.is_symlink():
        reject("manifest-symlink", "$", "release manifest cannot be a symlink")
    return validate_manifest(load_json(path), path, verify_artifacts)


def create_manifest(
    draft_path: Path,
    output_path: Path,
) -> Dict[str, Any]:
    if draft_path.is_symlink():
        reject("draft-symlink", "$", "release draft cannot be a symlink")
    if output_path.exists() or output_path.is_symlink() or output_path.parent.is_symlink():
        reject("output-exists", "$", "release manifest output must not exist")
    draft = require_object(load_json(draft_path, missing_code="draft-missing"), "$")
    require_keys(draft, ("release", "compatibility", "artifacts"), "$")
    release = _release(draft["release"])
    compatibility = _compatibility(draft["compatibility"])
    if not isinstance(draft["artifacts"], list) or not draft["artifacts"]:
        reject("artifact-missing", "$.artifacts", "expected artifact array")
    output_path.parent.mkdir(parents=True, exist_ok=True)
    artifacts: List[Dict[str, Any]] = []
    for index, raw in enumerate(draft["artifacts"]):
        canonical_input = isinstance(raw, dict) and bool({"kind", "sha256"} & set(raw))
        artifact = _artifact(
            raw, "$.artifacts[%d]" % index, release, canonical_input
        )
        source = _artifact_path(draft_path, artifact["file"])
        receipt_source = _artifact_path(
            draft_path, artifact["signing"]["inspectionReceipt"]
        )
        relative = Path(os.path.relpath(source, output_path.parent.resolve())).as_posix()
        receipt_relative = Path(
            os.path.relpath(receipt_source, output_path.parent.resolve())
        ).as_posix()
        artifact["file"] = require_relative_file(relative, "$.artifacts[%d].file" % index)
        artifact["signing"]["inspectionReceipt"] = require_relative_file(
            receipt_relative, "$.artifacts[%d].signing.inspectionReceipt" % index
        )
        kind, digest = hash_artifact(source)
        if canonical_input and (artifact["kind"], artifact["sha256"]) != (kind, digest):
            reject(
                "artifact-hash", "$.artifacts[%d]" % index,
                "pre-bound artifact bytes changed",
            )
        artifact.update({"kind": kind, "sha256": digest})
        artifacts.append(artifact)
    artifacts.sort(key=lambda item: (item["platform"], item["name"]))
    document = {
        "contract": {"name": CONTRACT_NAME, "version": CONTRACT_VERSION},
        "release": release,
        "compatibility": compatibility,
        "artifacts": artifacts,
    }
    validate_manifest(document, output_path, True)
    encoded = (json.dumps(document, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode()
    temporary = ""
    try:
        with tempfile.NamedTemporaryFile(
            mode="wb", dir=output_path.parent, prefix=".release-manifest-v3.", delete=False
        ) as destination:
            temporary = destination.name
            destination.write(encoded)
            destination.flush()
            os.fsync(destination.fileno())
        os.link(temporary, output_path)
    except FileExistsError:
        reject("output-exists", "$", "release manifest output appeared concurrently")
    except OSError as error:
        reject("output-write", "$", str(error))
    finally:
        if temporary and Path(temporary).exists():
            Path(temporary).unlink()
    return load_and_validate_manifest(output_path, True)


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    create = commands.add_parser("create")
    create.add_argument("--input", required=True, type=Path)
    create.add_argument("--output", required=True, type=Path)
    verify = commands.add_parser("verify")
    verify.add_argument("manifest", type=Path)
    return parser.parse_args(argv)


def main(argv: Sequence[str]) -> int:
    args = parse_args(argv)
    try:
        if args.command == "create":
            manifest = create_manifest(args.input, args.output)
            path, verb = args.output, "created"
        else:
            manifest = load_and_validate_manifest(args.manifest)
            path, verb = args.manifest, "valid"
    except ReleaseManifestError as error:
        print(
            "release-manifest-v3-invalid code=%s path=%s detail=%s"
            % (error.code, error.path, error.detail),
            file=sys.stderr,
        )
        return 1
    print(
        "release-manifest-v3-%s release=%s artifacts=%d sha256=%s"
        % (
            verb,
            manifest["release"]["id"],
            len(manifest["artifacts"]),
            manifest_sha256(path),
        )
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
