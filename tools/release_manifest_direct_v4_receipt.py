"""Cross-bind one Direct v4 inspection receipt to its release manifest."""

from __future__ import annotations

from typing import Any, Mapping

from release_manifest import reject, require_keys, require_object, require_string
from release_manifest_direct_v4_contract import (
    PLATFORM_RULES,
    RECEIPT_CONTRACT,
    compatibility as normalize_compatibility,
    package_binding as normalize_package_binding,
    platform as normalize_platform,
    product as normalize_product,
    runtime as normalize_runtime,
    sha256,
    signing as normalize_signing,
    source as normalize_source,
)


def inspection_receipt(
    value: Any,
    manifest: Mapping[str, Any],
) -> dict[str, Any]:
    root = require_object(value, "$.inspectionReceipt")
    keys = (
        "contract", "evidenceClass", "source", "platform", "product",
        "compatibility", "runtime", "artifact", "packageBinding", "signing",
        "inspector",
    )
    require_keys(root, keys, "$.inspectionReceipt")
    if (
        root["contract"] != RECEIPT_CONTRACT
        or root["evidenceClass"] != manifest["evidenceClass"]
    ):
        reject(
            "inspection-contract",
            "$.inspectionReceipt",
            "inspection contract or evidence class differs",
        )
    receipt_platform = normalize_platform(root["platform"])
    receipt_source = normalize_source(root["source"])
    receipt_product = normalize_product(
        root["product"], receipt_platform["name"]
    )
    receipt_compatibility = normalize_compatibility(
        root["compatibility"], receipt_platform
    )
    receipt_runtime = normalize_runtime(
        root["runtime"], receipt_platform["name"]
    )
    receipt_binding = normalize_package_binding(
        root["packageBinding"], receipt_platform["name"]
    )
    receipt_signing = normalize_signing(
        root["signing"],
        receipt_platform["name"],
        root["evidenceClass"],
        manifest=False,
    )
    artifact = require_object(
        root["artifact"], "$.inspectionReceipt.artifact"
    )
    require_keys(
        artifact,
        ("file", "kind", "format", "sha256", "sizeBytes"),
        "$.inspectionReceipt.artifact",
    )
    normalized_artifact = {
        "file": require_string(
            artifact["file"], "$.inspectionReceipt.artifact.file"
        ),
        "kind": artifact["kind"],
        "format": artifact["format"],
        "sha256": sha256(
            artifact["sha256"], "$.inspectionReceipt.artifact.sha256"
        ),
        "sizeBytes": artifact["sizeBytes"],
    }
    expected_artifact = {
        key: manifest["artifact"][key] for key in normalized_artifact
    }
    expected_signing = {
        key: manifest["artifact"]["signing"][key] for key in receipt_signing
    }
    if (
        receipt_source != manifest["source"]
        or receipt_platform != manifest["platform"]
        or receipt_product != manifest["product"]
        or receipt_compatibility != manifest["compatibility"]
        or receipt_runtime != manifest["runtime"]
        or normalized_artifact != expected_artifact
        or receipt_binding != manifest["artifact"]["packageBinding"]
        or receipt_signing != expected_signing
    ):
        reject(
            "inspection-binding",
            "$.inspectionReceipt",
            "inspection facts differ from the manifest",
        )
    inspector = require_object(
        root["inspector"], "$.inspectionReceipt.inspector"
    )
    require_keys(
        inspector,
        ("id", "version", "implementationSha256"),
        "$.inspectionReceipt.inspector",
    )
    rules = PLATFORM_RULES[receipt_platform["name"]]
    expected_id = (
        rules["inspector"]
        if root["evidenceClass"] == "native"
        else rules["fixtureInspector"]
    )
    normalized_inspector = {
        "id": require_string(
            inspector["id"], "$.inspectionReceipt.inspector.id", True
        ),
        "version": require_string(
            inspector["version"],
            "$.inspectionReceipt.inspector.version",
            True,
        ),
        "implementationSha256": sha256(
            inspector["implementationSha256"],
            "$.inspectionReceipt.inspector.implementationSha256",
            nonzero=True,
        ),
    }
    if (
        normalized_inspector["id"] != expected_id
        or normalized_inspector["version"] != "1"
    ):
        reject(
            "native-inspector-identity",
            "$.inspectionReceipt.inspector",
            "inspector identity differs from the selected evidence mode",
        )
    return {
        "contract": RECEIPT_CONTRACT,
        "evidenceClass": root["evidenceClass"],
        "source": receipt_source,
        "platform": receipt_platform,
        "product": receipt_product,
        "compatibility": receipt_compatibility,
        "runtime": receipt_runtime,
        "artifact": normalized_artifact,
        "packageBinding": receipt_binding,
        "signing": receipt_signing,
        "inspector": normalized_inspector,
    }
