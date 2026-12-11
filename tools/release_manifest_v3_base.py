"""Validate one physical Mac companion base before a Store platform v3 bind."""

from __future__ import annotations

from pathlib import Path
from typing import Any, Mapping, Optional, Tuple

from release_manifest import _release, hash_artifact, load_json, reject
from release_manifest_v3 import (
    _artifact_path,
    _authority,
    _commercial,
    _compatibility,
    _validate_product_id,
)
from release_manifest_v3_artifacts import artifact as validate_artifact


def load_mac_base(
    path: Path,
    *,
    storefront: str,
    platform: str,
    commercial_authority: Optional[Mapping[str, Any]],
) -> Tuple[dict[str, Any], Mapping[str, Any]]:
    if path.is_symlink():
        reject("base-symlink", "$", "release base cannot be a symlink")
    document = load_json(path, missing_code="base-draft-missing")
    if not isinstance(document, dict) or set(document) != {
        "release", "commercial", "compatibility", "artifacts"
    }:
        reject("base-draft", "$", "expected exact Mac v3 release base")
    authority = _authority(commercial_authority)
    release = _release(document["release"])
    commercial = _commercial(document["commercial"], authority)
    _validate_product_id(commercial, authority)
    if commercial["storefront"] != storefront or commercial["platform"] != platform:
        reject("base-commercial", "$.commercial", "Store platform differs from binder")
    compatibility = _compatibility(document["compatibility"])
    if not isinstance(document["artifacts"], list) or len(document["artifacts"]) != 1:
        reject("base-draft", "$.artifacts", "expected one Mac v3 companion")
    mac = validate_artifact(document["artifacts"][0], "$.artifacts[0]", release, True)
    if (
        mac["platform"] != "macos"
        or mac["roles"] != ["sender"]
        or mac["productMarkers"] != ["sc_mac_standard_composition_v1"]
    ):
        reject("base-draft", "$.artifacts[0]", "expected one verified Mac v3 sender")
    kind, digest = hash_artifact(_artifact_path(path, mac["file"]))
    receipt_kind, receipt_digest = hash_artifact(
        _artifact_path(path, mac["signing"]["inspectionReceipt"])
    )
    if (
        (kind, digest) != (mac["kind"], mac["sha256"])
        or receipt_kind != "file"
        or receipt_digest != mac["signing"]["inspectionReceiptSha256"]
    ):
        reject("base-draft", "$.artifacts[0]", "Mac artifact or inspection receipt changed")
    return {
        "release": release,
        "commercial": commercial,
        "compatibility": compatibility,
        "artifacts": [mac],
    }, authority
