"""Artifact, signing, and Core ABI contract for release-manifest v3."""

from __future__ import annotations

import re
from typing import Any, Dict, List

from release_core_abi import ReleaseCoreAbiError, expected_core_abis
from release_manifest import (
    ROLES,
    SHA256_RE,
    normalize_strings,
    reject,
    require_keys,
    require_object,
    require_relative_file,
    require_sorted_strings,
    require_string,
)


ABI_ID_RE = re.compile(r"^[0-9a-f]{16}$")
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
STOREFRONT_PLATFORMS = {
    "appgallery": {"android", "harmonyos"},
    "app-store": {"ipados"},
    "microsoft-store": {"windows"},
}
CORE_TARGETS = {
    "macos": {"aarch64-apple-darwin", "x86_64-apple-darwin"},
    "harmonyos": {"aarch64-unknown-linux-ohos"},
    "android": {"aarch64-linux-android"},
    "windows": {"aarch64-pc-windows-msvc", "x86_64-pc-windows-msvc"},
    "ipados": {"aarch64-apple-ios"},
}


def core_abis(value: Any, path: str, platform: str, canonical: bool) -> List[Dict[str, Any]]:
    if not isinstance(value, list) or not value:
        reject("core-abi-surface", path, "expected at least one target ABI identity")
    result: List[Dict[str, Any]] = []
    for index, raw in enumerate(value):
        item_path = "%s[%d]" % (path, index)
        item = require_object(raw, item_path)
        require_keys(item, ("target", "variant", "identity"), item_path)
        target = require_string(item["target"], item_path + ".target", True)
        variant = require_string(item["variant"], item_path + ".variant", True)
        identity = require_string(item["identity"], item_path + ".identity")
        if target not in CORE_TARGETS[platform] or variant != "full" or not ABI_ID_RE.fullmatch(identity):
            reject("core-abi-surface", item_path, "unsupported target, variant or identity")
        result.append({"target": target, "variant": variant, "identity": identity})
    if len({item["target"] for item in result}) != len(result):
        reject("core-abi-surface", path, "target identities must be unique")
    ordered = sorted(result, key=lambda item: item["target"])
    if canonical and result != ordered:
        reject("canonical-order", path, "Core ABI targets must be sorted")
    if platform == "macos" and {item["target"] for item in result} != CORE_TARGETS["macos"]:
        reject("core-abi-surface", path, "Mac companion must bind both universal targets")
    try:
        expected = expected_core_abis(platform)
    except ReleaseCoreAbiError as error:
        reject("core-abi-authority", path, str(error))
    if any(expected[item["target"]] != item["identity"] for item in result):
        reject("core-abi-identity", path, "identity differs from generated Core ABI authority")
    return ordered


def signing(value: Any, path: str, platform: str) -> Dict[str, Any]:
    owner = require_object(value, path)
    require_keys(
        owner,
        (
            "scheme", "certificateSha256", "inspectionReceipt", "inspectionReceiptSha256",
            "verified",
        ),
        path,
    )
    scheme = require_string(owner["scheme"], path + ".scheme", True)
    certificate = require_string(owner["certificateSha256"], path + ".certificateSha256")
    receipt = require_string(owner["inspectionReceiptSha256"], path + ".inspectionReceiptSha256")
    if (
        scheme != SIGNING_SCHEMES[platform]
        or not SHA256_RE.fullmatch(certificate)
        or not SHA256_RE.fullmatch(receipt)
        or owner["verified"] is not True
    ):
        reject("signature", path, "platform signature and inspection receipt are required")
    return {
        "scheme": scheme,
        "certificateSha256": certificate,
        "inspectionReceipt": require_relative_file(
            owner["inspectionReceipt"], path + ".inspectionReceipt"
        ),
        "inspectionReceiptSha256": receipt,
        "verified": True,
    }


def artifact(raw: Any, path: str, release: Dict[str, Any], canonical: bool) -> Dict[str, Any]:
    owner = require_object(raw, path)
    common = (
        "name", "file", "platform", "roles", "edition", "bundleId", "version", "build",
        "releaseBuild",
        "capabilities", "productMarkers", "coreAbis", "signing",
    )
    require_keys(owner, common + (("kind", "sha256") if canonical else ()), path)
    platform = require_string(owner["platform"], path + ".platform", True)
    if platform not in STANDARD_MARKERS:
        reject("platform", path + ".platform", "unsupported Standard platform")
    if require_string(owner["edition"], path + ".edition", True) != "standard":
        reject("edition", path + ".edition", "only Standard artifacts are supported")
    read_strings = require_sorted_strings if canonical else normalize_strings
    roles = read_strings(owner["roles"], path + ".roles", ROLES)
    capabilities = read_strings(owner["capabilities"], path + ".capabilities")
    markers = read_strings(owner["productMarkers"], path + ".productMarkers")
    if "authenticated-records" not in capabilities or markers != [STANDARD_MARKERS[platform]]:
        reject("product-contract", path, "authenticated Standard product marker is required")
    version = require_string(owner["version"], path + ".version", True)
    build = require_string(owner["build"], path + ".build", True)
    release_build = require_string(owner["releaseBuild"], path + ".releaseBuild", True)
    if version != release["version"] or release_build != release["build"]:
        reject("artifact-version", path, "artifact version/release build differs")
    result = {
        "name": require_string(owner["name"], path + ".name", True),
        "file": require_relative_file(owner["file"], path + ".file"),
        "platform": platform,
        "roles": roles,
        "edition": "standard",
        "bundleId": require_string(owner["bundleId"], path + ".bundleId", True),
        "version": version,
        "build": build,
        "releaseBuild": release_build,
        "capabilities": capabilities,
        "productMarkers": markers,
        "coreAbis": core_abis(owner["coreAbis"], path + ".coreAbis", platform, canonical),
        "signing": signing(owner["signing"], path + ".signing", platform),
    }
    if canonical:
        kind = require_string(owner["kind"], path + ".kind", True)
        digest = require_string(owner["sha256"], path + ".sha256")
        if kind not in {"file", "directory"} or not SHA256_RE.fullmatch(digest):
            reject("artifact-hash", path, "canonical kind and SHA-256 are required")
        result.update({"kind": kind, "sha256": digest})
    return result


def composition(artifacts: List[Dict[str, Any]], commercial: Dict[str, Any]) -> None:
    if len({item["name"] for item in artifacts}) != len(artifacts) or len(
        {item["file"] for item in artifacts}
    ) != len(artifacts):
        reject("artifact-duplicate", "$.artifacts", "artifact names and files must be unique")
    receipts = [item["signing"]["inspectionReceipt"] for item in artifacts]
    if len(set(receipts)) != len(receipts) or set(receipts) & {item["file"] for item in artifacts}:
        reject("inspection-receipt-duplicate", "$.artifacts", "receipt paths must be unique")
    by_platform = {item["platform"]: item for item in artifacts}
    if len(by_platform) != len(artifacts) or "macos" not in by_platform:
        reject("platform-set", "$.artifacts", "one Mac companion and one Store artifact required")
    paid = set(by_platform) - {"macos"}
    expected = STOREFRONT_PLATFORMS[commercial["storefront"]]
    if len(paid) != 1 or not paid.issubset(expected) or paid != {commercial["platform"]}:
        reject("storefront-platform", "$.artifacts", "Store artifact differs from storefront")
    if {role for item in artifacts for role in item["roles"]} != ROLES:
        reject("companion-role", "$.artifacts", "sender and receiver roles are required")
    platform = commercial["platform"]
    if "receiver" not in by_platform[platform]["roles"]:
        reject("platform-set", "$.artifacts", "Store artifact must include receiver role")
