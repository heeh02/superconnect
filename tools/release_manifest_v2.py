#!/usr/bin/env python3
"""Create and verify the signed, single-standard-product release manifest v2."""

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
    PLATFORMS,
    ROLES,
    SHA256_RE,
    ReleaseManifestError,
    _release,
    _resolve_artifact,
    hash_artifact,
    manifest_sha256,
    normalize_strings,
    reject,
    require_keys,
    require_object,
    require_positive_int,
    require_relative_file,
    require_sorted_strings,
    require_string,
    load_json,
)


CONTRACT_VERSION = 2
CURRENT_PROTOCOL = {
    "frame": 1,
    "auth": "SC-AUTH-v1",
    "record": "SC-RECORD-v1",
    "capability": 1,
}
STANDARD_MARKERS = {
    "macos": "sc_mac_standard_composition_v1",
    "harmonyos": "sc_harmony_standard_composition_v1",
    "android": "sc_android_standard_composition_v1",
    "windows": "sc_windows_standard_composition_v1",
    "ipados": "sc_ipados_standard_composition_v1",
}
SIGNING_SCHEMES = {
    "macos": "codesign",
    "harmonyos": "harmony-profile",
    "android": "android-apk",
    "windows": "authenticode",
    "ipados": "codesign",
}
STANDARD_PLATFORMS = PLATFORMS | {"ipados"}
STOREFRONT_PLATFORMS = {
    "appgallery": {"android", "harmonyos"},
    "app-store": {"ipados"},
    "microsoft-store": {"windows"},
}


def _commercial(value: Any) -> Dict[str, Any]:
    commercial = require_object(value, "$.commercial")
    require_keys(
        commercial,
        ("edition", "storefront", "salesModel", "currency", "priceMinor", "listingId"),
        "$.commercial",
    )
    normalized = {
        "edition": require_string(commercial["edition"], "$.commercial.edition", True),
        "storefront": require_string(
            commercial["storefront"], "$.commercial.storefront", True
        ),
        "salesModel": require_string(
            commercial["salesModel"], "$.commercial.salesModel", True
        ),
        "currency": require_string(commercial["currency"], "$.commercial.currency", True),
        "priceMinor": require_positive_int(commercial["priceMinor"], "$.commercial.priceMinor"),
        "listingId": require_string(commercial["listingId"], "$.commercial.listingId", True),
    }
    expected = {
        "edition": "standard",
        "salesModel": "paid-download",
        "currency": "CNY",
        "priceMinor": 600,
    }
    if normalized["storefront"] not in STOREFRONT_PLATFORMS or any(
        normalized[key] != expected[key] for key in expected
    ):
        reject("commercial", "$.commercial", "expected one supported CNY 6.00 paid download")
    return normalized


def _compatibility(value: Any) -> Dict[str, Any]:
    compatibility = require_object(value, "$.compatibility")
    require_keys(
        compatibility, ("companionCompatibilityId", "coreAbi", "protocol"), "$.compatibility"
    )
    core_abi = require_positive_int(compatibility["coreAbi"], "$.compatibility.coreAbi")
    if core_abi != CURRENT_CORE_ABI:
        reject("core-abi", "$.compatibility.coreAbi", "expected active core ABI v1")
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
    if normalized_protocol != CURRENT_PROTOCOL:
        reject("protocol-version", "$.compatibility.protocol", "unsupported protocol contract")
    return {
        "companionCompatibilityId": require_string(
            compatibility["companionCompatibilityId"],
            "$.compatibility.companionCompatibilityId",
            True,
        ),
        "coreAbi": core_abi,
        "protocol": normalized_protocol,
    }


def _signing(value: Any, path: str, platform: str) -> Dict[str, Any]:
    signing = require_object(value, path)
    require_keys(signing, ("scheme", "certificateSha256", "verified"), path)
    scheme = require_string(signing["scheme"], path + ".scheme", True)
    if scheme != SIGNING_SCHEMES[platform]:
        reject("signature-scheme", path + ".scheme", "signing scheme differs from platform")
    certificate = require_string(signing["certificateSha256"], path + ".certificateSha256")
    if not SHA256_RE.fullmatch(certificate) or signing["verified"] is not True:
        reject("signature", path, "final signature and pinned certificate are required")
    return {"scheme": scheme, "certificateSha256": certificate, "verified": True}


def _artifact_metadata(
    raw: Any, path: str, release: Dict[str, Any], canonical: bool
) -> Dict[str, Any]:
    artifact = require_object(raw, path)
    common = (
        "name", "file", "platform", "roles", "edition", "bundleId", "version", "build",
        "capabilities", "productMarkers", "signing",
    )
    require_keys(artifact, common + (("kind", "sha256") if canonical else ()), path)
    platform = require_string(artifact["platform"], path + ".platform", True)
    if platform not in STANDARD_PLATFORMS:
        reject("platform", path + ".platform", "unsupported release platform")
    edition = require_string(artifact["edition"], path + ".edition", True)
    if edition != "standard":
        reject("edition", path + ".edition", "release manifest v2 accepts standard only")
    string_reader = require_sorted_strings if canonical else normalize_strings
    roles = string_reader(artifact["roles"], path + ".roles", ROLES)
    capabilities = string_reader(artifact["capabilities"], path + ".capabilities")
    if "authenticated-records" not in capabilities:
        reject(
            "record-capability", path + ".capabilities",
            "formal artifacts must retain authenticated records",
        )
    markers = string_reader(artifact["productMarkers"], path + ".productMarkers")
    if markers != [STANDARD_MARKERS[platform]]:
        reject("product-marker", path + ".productMarkers", "expected exact standard marker")
    version = require_string(artifact["version"], path + ".version", True)
    build = require_string(artifact["build"], path + ".build", True)
    if version != release["version"] or build != release["build"]:
        reject("artifact-version", path, "artifact version/build differs from release")
    result = {
        "name": require_string(artifact["name"], path + ".name", True),
        "file": require_relative_file(artifact["file"], path + ".file"),
        "platform": platform,
        "roles": roles,
        "edition": edition,
        "bundleId": require_string(artifact["bundleId"], path + ".bundleId", True),
        "version": version,
        "build": build,
        "capabilities": capabilities,
        "productMarkers": markers,
        "signing": _signing(artifact["signing"], path + ".signing", platform),
    }
    if canonical:
        kind = require_string(artifact["kind"], path + ".kind", True)
        if kind not in ("file", "directory"):
            reject("artifact-kind", path + ".kind", "expected file or directory")
        digest = require_string(artifact["sha256"], path + ".sha256")
        if not SHA256_RE.fullmatch(digest):
            reject("artifact-hash", path + ".sha256", "expected lowercase SHA-256 hex")
        result.update({"kind": kind, "sha256": digest})
    return result


def _validate_composition(artifacts: List[Dict[str, Any]], storefront: str) -> None:
    if len({item["name"] for item in artifacts}) != len(artifacts):
        reject("artifact-duplicate", "$.artifacts", "artifact names must be unique")
    if len({item["file"] for item in artifacts}) != len(artifacts):
        reject("artifact-duplicate", "$.artifacts", "artifact files must be unique")
    by_platform: Dict[str, Dict[str, Any]] = {}
    for artifact in artifacts:
        platform = artifact["platform"]
        if platform in by_platform:
            reject("platform-product", "$.artifacts", "one standard artifact per platform")
        by_platform[platform] = artifact
    if "macos" not in by_platform:
        reject("platform-set", "$.artifacts", "formal release requires the macOS companion")
    paid_platforms = set(by_platform) - {"macos"}
    expected_platforms = STOREFRONT_PLATFORMS[storefront]
    if not paid_platforms:
        reject("platform-set", "$.artifacts", "storefront receiver artifact is missing")
    all_roles = {role for artifact in artifacts for role in artifact["roles"]}
    if all_roles != ROLES:
        reject("companion-role", "$.artifacts", "release set requires sender and receiver roles")
    if not paid_platforms.issubset(expected_platforms):
        reject(
            "storefront-platform", "$.artifacts",
            "paid artifact platform differs from the selected storefront",
        )
    if storefront == "appgallery" and len(paid_platforms) != 1:
        reject(
            "storefront-platform", "$.artifacts",
            "AppGallery requires exactly one paid Android or HarmonyOS artifact",
        )
    if not any(
        artifact["platform"] in expected_platforms and "receiver" in artifact["roles"]
        for artifact in artifacts
    ):
        reject("platform-set", "$.artifacts", "storefront receiver artifact is missing")


def validate_manifest(
    document: Any, manifest_path: Path, verify_artifacts: bool = True
) -> Dict[str, Any]:
    root = require_object(document, "$")
    require_keys(root, ("contract", "release", "commercial", "compatibility", "artifacts"), "$")
    contract = require_object(root["contract"], "$.contract")
    require_keys(contract, ("name", "version"), "$.contract")
    if (
        require_string(contract["name"], "$.contract.name") != CONTRACT_NAME
        or require_positive_int(contract["version"], "$.contract.version") != CONTRACT_VERSION
    ):
        reject("contract-version", "$.contract", "expected release-manifest v2")
    release = _release(root["release"])
    commercial = _commercial(root["commercial"])
    compatibility = _compatibility(root["compatibility"])
    raw_artifacts = root["artifacts"]
    if not isinstance(raw_artifacts, list) or not raw_artifacts:
        reject("artifact-missing", "$.artifacts", "expected artifact array")
    artifacts = [
        _artifact_metadata(raw, "$.artifacts[%d]" % index, release, True)
        for index, raw in enumerate(raw_artifacts)
    ]
    if artifacts != sorted(artifacts, key=lambda item: (item["platform"], item["name"])):
        reject("canonical-order", "$.artifacts", "artifacts must use canonical order")
    _validate_composition(artifacts, commercial["storefront"])
    if verify_artifacts:
        for index, artifact in enumerate(artifacts):
            kind, digest = hash_artifact(_resolve_artifact(manifest_path, artifact["file"]))
            if kind != artifact["kind"]:
                reject("artifact-kind", "$.artifacts[%d].kind" % index, "artifact kind changed")
            if digest != artifact["sha256"]:
                reject("artifact-hash", "$.artifacts[%d].sha256" % index, "artifact bytes changed")
    return {
        "contract": {"name": CONTRACT_NAME, "version": CONTRACT_VERSION},
        "release": release,
        "commercial": commercial,
        "compatibility": compatibility,
        "artifacts": artifacts,
    }


def load_and_validate_manifest(path: Path, verify_artifacts: bool = True) -> Dict[str, Any]:
    return validate_manifest(load_json(path), path, verify_artifacts)


def create_manifest(draft_path: Path, output_path: Path) -> Dict[str, Any]:
    draft = require_object(load_json(draft_path, missing_code="draft-missing"), "$")
    require_keys(draft, ("release", "commercial", "compatibility", "artifacts"), "$")
    release = _release(draft["release"])
    commercial = _commercial(draft["commercial"])
    compatibility = _compatibility(draft["compatibility"])
    raw_artifacts = draft["artifacts"]
    if not isinstance(raw_artifacts, list) or not raw_artifacts:
        reject("artifact-missing", "$.artifacts", "expected artifact array")
    output_path.parent.mkdir(parents=True, exist_ok=True)
    artifacts: List[Dict[str, Any]] = []
    for index, raw in enumerate(raw_artifacts):
        artifact = _artifact_metadata(raw, "$.artifacts[%d]" % index, release, False)
        source = _resolve_artifact(draft_path, artifact["file"])
        relative = Path(os.path.relpath(source, output_path.parent.resolve())).as_posix()
        artifact["file"] = require_relative_file(relative, "$.artifacts[%d].file" % index)
        kind, digest = hash_artifact(source)
        artifact.update({"kind": kind, "sha256": digest})
        artifacts.append(artifact)
    artifacts.sort(key=lambda item: (item["platform"], item["name"]))
    document = {
        "contract": {"name": CONTRACT_NAME, "version": CONTRACT_VERSION},
        "release": release,
        "commercial": commercial,
        "compatibility": compatibility,
        "artifacts": artifacts,
    }
    validate_manifest(document, output_path)
    encoded = (json.dumps(document, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode()
    temporary_name = ""
    try:
        with tempfile.NamedTemporaryFile(
            mode="wb", dir=output_path.parent, prefix=".release-manifest-v2.", delete=False
        ) as destination:
            temporary_name = destination.name
            destination.write(encoded)
            destination.flush()
            os.fsync(destination.fileno())
        os.replace(temporary_name, output_path)
    finally:
        if temporary_name and Path(temporary_name).exists():
            Path(temporary_name).unlink()
    return load_and_validate_manifest(output_path)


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
            "release-manifest-v2-invalid code=%s path=%s detail=%s"
            % (error.code, error.path, error.detail),
            file=sys.stderr,
        )
        return 1
    print(
        "release-manifest-v2-%s release=%s artifacts=%d sha256=%s"
        % (verb, manifest["release"]["id"], len(manifest["artifacts"]), manifest_sha256(path))
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
