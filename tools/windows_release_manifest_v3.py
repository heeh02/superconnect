#!/usr/bin/env python3
"""Bind one Windows-native inspected Standard MSIX into release-manifest v3."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
import tempfile
from pathlib import Path
from typing import Any, Mapping, Optional, Sequence, Tuple

from release_manifest import ReleaseManifestError, manifest_sha256, reject
from release_manifest_v3 import create_manifest, load_and_validate_manifest
from release_manifest_v3_artifacts import artifact as validate_artifact
from release_manifest_v3_base import load_mac_base
from release_manifest_v3_copy import copy_content_addressed_file
from release_manifest_v3_publish import write_content_addressed, write_new
from release_source_provenance import (
    ReleaseSourceProvenanceError,
    _ReleaseSourceFixture,
    verify_standard_release_source,
)
from windows_release_receipt import WindowsReleaseReceiptError, verify as verify_receipt


ROLES = ["receiver"]
CAPABILITIES = [
    "authenticated-records",
    "connection-recovery",
    "input-return",
    "projection-extend",
    "projection-mirror",
    "projection-primary",
    "tcp-receiver",
]
PRODUCT_MARKERS = ["sc_windows_standard_composition_v1"]


def bind_windows_release_manifest_v3(
    base_path: Path,
    standard_msix: Path,
    inspection_receipt: Path,
    output_path: Path,
    *,
    expected_signer_sha256: str,
    commercial_authority: Optional[Mapping[str, Any]] = None,
    _source_fixture: Optional[_ReleaseSourceFixture] = None,
) -> Tuple[dict[str, Any], str]:
    if base_path.is_symlink() or standard_msix.is_symlink() or inspection_receipt.is_symlink():
        reject("input-symlink", "$", "release inputs cannot be symlinks")
    base_path = base_path.resolve()
    standard_msix = standard_msix.absolute()
    inspection_receipt = inspection_receipt.absolute()
    output_path = output_path.absolute()
    if (
        output_path.parent.resolve() != base_path.parent
        or output_path.exists()
        or output_path.is_symlink()
    ):
        reject("output-path", "$", "output must be a new file beside the Mac v3 base")
    repository_root = Path(__file__).resolve().parent.parent
    source_sha = verify_standard_release_source(
        base_path,
        "windows",
        repository_root,
        require_mac_companion=True,
        _fixture=_source_fixture,
    )
    base, authority = load_mac_base(
        base_path,
        storefront="microsoft-store",
        platform="windows",
        commercial_authority=commercial_authority,
    )
    receipt = verify_receipt(
        inspection_receipt,
        standard_msix,
        source_sha=source_sha,
        certificate_sha256=expected_signer_sha256,
        require_timestamp=True,
    )
    native = receipt["artifact"]
    release = base["release"]
    if native["version"] != release["version"]:
        reject("artifact-version", "$.artifacts[1]", "Windows version differs from release")
    relative: Optional[Path] = None
    receipt_relative: Optional[Path] = None
    created_artifact = False
    created_receipt = False
    draft_name = ""
    candidate: Optional[Path] = None
    try:
        relative, created_artifact = copy_content_addressed_file(
            standard_msix,
            output_path.parent,
            platform="windows",
            digest=native["sha256"],
            suffixes={".msix"},
        )
        bound = output_path.parent / relative
        verify_receipt(
            inspection_receipt,
            bound,
            source_sha=source_sha,
            certificate_sha256=expected_signer_sha256,
            require_timestamp=True,
            artifact_name=native["file"],
        )
        receipt_raw = inspection_receipt.read_bytes()
        receipt_digest = hashlib.sha256(receipt_raw).hexdigest()
        receipt_relative = Path("inspections/windows") / (
            "windows-standard-inspection-%s.json" % receipt_digest
        )
        created_receipt = write_content_addressed(
            output_path.parent / receipt_relative, receipt_raw
        )
        artifact = {
            "name": "windows-standard",
            "file": relative.as_posix(),
            "kind": "file",
            "sha256": native["sha256"],
            "platform": "windows",
            "roles": ROLES,
            "edition": "standard",
            "bundleId": native["packageName"],
            "version": native["version"],
            "build": native["build"],
            "releaseBuild": release["build"],
            "capabilities": CAPABILITIES,
            "productMarkers": PRODUCT_MARKERS,
            "coreAbis": [{
                "target": receipt["core"]["target"],
                "variant": "full",
                "identity": receipt["core"]["abiIdentity"],
            }],
            "signing": {
                "scheme": "authenticode",
                "certificateSha256": expected_signer_sha256,
                "inspectionReceipt": receipt_relative.as_posix(),
                "inspectionReceiptSha256": receipt_digest,
                "verified": True,
            },
        }
        base["artifacts"].append(
            validate_artifact(artifact, "$.artifacts[1]", release, True)
        )
        with tempfile.NamedTemporaryFile(
            mode="w", encoding="utf-8", dir=base_path.parent,
            prefix=".windows-standard-v3.", suffix=".json", delete=False,
        ) as draft:
            draft_name = draft.name
            json.dump(base, draft, indent=2, sort_keys=True)
            draft.write("\n"); draft.flush(); os.fsync(draft.fileno())
        candidate = output_path.parent / (".release-manifest-v3-%s.json" % receipt_digest)
        if candidate.exists() or candidate.is_symlink():
            reject("candidate-exists", "$", "temporary manifest candidate already exists")
        manifest = create_manifest(Path(draft_name), candidate, authority)
        verify_receipt(
            output_path.parent / receipt_relative,
            bound,
            source_sha=source_sha,
            certificate_sha256=expected_signer_sha256,
            require_timestamp=True,
            artifact_name=native["file"],
        )
        verify_standard_release_source(
            base_path,
            "windows",
            repository_root,
            require_mac_companion=True,
            _fixture=_source_fixture,
        )
        write_new(output_path, candidate.read_bytes(), prefix=".windows-release-v3.")
        result = load_and_validate_manifest(output_path, commercial_authority=authority)
        return result, "release-manifest-v3-created release=%s artifacts=%d sha256=%s" % (
            manifest["release"]["id"], len(manifest["artifacts"]), manifest_sha256(output_path)
        )
    except Exception:
        if created_receipt and receipt_relative is not None:
            (output_path.parent / receipt_relative).unlink(missing_ok=True)
        if created_artifact and relative is not None:
            (output_path.parent / relative).unlink(missing_ok=True)
        raise
    finally:
        if draft_name and Path(draft_name).exists():
            Path(draft_name).unlink()
        if candidate is not None and candidate.exists():
            candidate.unlink()


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--base-draft", required=True, type=Path)
    parser.add_argument("--standard-msix", required=True, type=Path)
    parser.add_argument("--inspection-receipt", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--expected-signer-sha256", required=True)
    return parser.parse_args(argv)


def main(argv: Sequence[str]) -> int:
    args = parse_args(argv)
    try:
        manifest, message = bind_windows_release_manifest_v3(
            args.base_draft,
            args.standard_msix,
            args.inspection_receipt,
            args.output,
            expected_signer_sha256=args.expected_signer_sha256,
        )
    except (
        WindowsReleaseReceiptError,
        ReleaseSourceProvenanceError,
        ReleaseManifestError,
        OSError,
    ) as error:
        code = getattr(error, "code", "io")
        detail = getattr(error, "detail", str(error))
        print("windows-release-manifest-v3-invalid code=%s detail=%s" % (
            code, detail
        ), file=sys.stderr)
        return 1
    print(message)
    print("windows-release-manifest-v3-valid release=%s artifacts=%d output=%s" % (
        manifest["release"]["id"], len(manifest["artifacts"]), args.output
    ))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
