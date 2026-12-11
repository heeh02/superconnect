"""Canonical source rows for platform inspector bundles."""

from __future__ import annotations

import hashlib
import json
import sys
from pathlib import Path
from typing import Any, Sequence

import runner

WINDOWS_SOURCES = (
    "windows/reinspect-signed-release.ps1",
    "windows/create-host-reinspection-attestation.ps1",
    "windows/tests/check_product_artifacts.ps1",
    "windows/tests/removed_code_map_evidence.ps1",
    "windows/src/product/release_version.rc.h",
    "windows/release_core_symbols.txt",
    "windows/tests/check_core_abi_observer_products.ps1",
    "windows/build-store-msix.ps1",
    "tools/windows_release_receipt.py",
    "tools/windows_release_manifest_v3.py",
    "tools/core_abi_behavior_evidence.py",
)


def rows(root: Path, bundle: Sequence[str], platform: str) -> list[dict[str, Any]]:
    result = []
    for relative in bundle:
        path = root / relative
        if path.is_symlink() or not path.is_file():
            raise runner.GateContractError("signed-inspector-source:" + relative)
        raw = path.read_bytes()
        result.append({"path": relative, "sha256": hashlib.sha256(raw).hexdigest(), "size": len(raw)})
    return result


def main(argv: list[str]) -> int:
    if len(argv) != 2 or argv[0] != "--root":
        return 64
    root = Path(argv[1]).resolve()
    from signed_reinspection import INSPECTOR_IDS, SOURCE_BUNDLES
    platform = "windows"
    value = {
        "contract": {"name": "superconnect.inspector-source-bundle", "version": 1},
        "inspectorId": INSPECTOR_IDS[platform], "platform": platform,
        "sources": rows(root, SOURCE_BUNDLES[platform], platform),
    }
    print(json.dumps(value, sort_keys=True, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
