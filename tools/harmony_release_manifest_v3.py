#!/usr/bin/env python3
"""Bind one verified Harmony Standard artifact into release-manifest v3."""

from __future__ import annotations

import hashlib
import json
import os
import sys
import tempfile
from pathlib import Path
from typing import Any, Mapping, Optional, Sequence, Tuple

from harmony_release_archive import NativeSymbolInspector, OfficialLlvmNmSymbolInspector
from harmony_release_artifact import (
    HapSignatureVerifier,
    HarmonyReleaseArtifactError,
    OfficialHapSignVerifier,
    inspect_harmony_release_artifact,
)
from harmony_release_manifest import (
    HarmonyReleaseBindingError,
    _same_identity,
    parse_args,
)
from release_core_abi import ReleaseCoreAbiError, expected_core_abis
from release_manifest import ReleaseManifestError, manifest_sha256, reject
from release_manifest_v3 import (
    create_manifest,
    load_and_validate_manifest,
)
from release_manifest_v3_base import load_mac_base
from release_manifest_v3_copy import copy_content_addressed_file
from release_manifest_v3_artifacts import artifact as validate_artifact
from release_manifest_v3_publish import write_content_addressed, write_new
from release_source_provenance import (
    ReleaseSourceProvenanceError,
    _ReleaseSourceFixture,
    verify_standard_release_source,
)


RECEIPT_CONTRACT = "superconnect.harmony-release-inspection"


def _core_abis() -> list[dict[str, str]]:
    try:
        values = expected_core_abis("harmonyos")
    except ReleaseCoreAbiError as error:
        reject("core-abi-authority", "$.artifacts[1].coreAbis", str(error))
    return [
        {"target": target, "variant": "full", "identity": identity}
        for target, identity in values.items()
    ]


def _inspection_receipt(
    source_sha: str,
    relative_artifact: Path,
    identity: Mapping[str, Any],
    core_abis: list[dict[str, str]],
    release_build: str,
) -> bytes:
    document = {
        "contract": {"name": RECEIPT_CONTRACT, "version": 1},
        "sourceGitSha": source_sha,
        "artifact": {
            "file": relative_artifact.as_posix(),
            "kind": "file",
            "sha256": identity["sha256"],
            "bundleId": identity["bundleId"],
            "version": identity["version"],
            "build": identity["build"],
            "releaseBuild": release_build,
        },
        "signing": {
            "scheme": "harmony-profile",
            "certificateSha256": identity["signerSha256"],
            "officialSignatureVerified": True,
        },
        "product": {
            "edition": "standard",
            "roles": identity["roles"],
            "capabilities": identity["capabilities"],
            "productMarkers": identity["productMarkers"],
            "coreAbis": core_abis,
        },
        "checks": {
            "releaseMode": True,
            "authenticatedRecords": True,
            "secureConnectionRuntime": True,
            "typedControlAndCapability": True,
        },
    }
    return (json.dumps(document, ensure_ascii=False, sort_keys=True, separators=(",", ":")) + "\n").encode()


def bind_harmony_release_manifest_v3(
    base_path: Path,
    standard_artifact: Path,
    output_path: Path,
    verifier: HapSignatureVerifier,
    symbol_inspector: NativeSymbolInspector,
    *,
    commercial_authority: Optional[Mapping[str, Any]] = None,
    _source_fixture: Optional[_ReleaseSourceFixture] = None,
) -> Tuple[dict[str, Any], str]:
    if base_path.is_symlink() or standard_artifact.is_symlink():
        reject("input-symlink", "$", "release inputs cannot be symlinks")
    base_path = base_path.resolve()
    standard_artifact = standard_artifact.absolute()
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
        "harmonyos",
        repository_root,
        require_mac_companion=True,
        _fixture=_source_fixture,
    )
    base, authority = load_mac_base(
        base_path,
        storefront="appgallery",
        platform="harmonyos",
        commercial_authority=commercial_authority,
    )
    identity = inspect_harmony_release_artifact(standard_artifact, verifier, symbol_inspector)
    release = base["release"]
    if identity["version"] != release["version"] or identity["build"] != release["build"]:
        reject("artifact-version", "$.artifacts[1]", "Harmony artifact differs from release")
    relative: Optional[Path] = None
    receipt_relative: Optional[Path] = None
    created_artifact = False
    created_receipt = False
    draft_name = ""
    candidate: Optional[Path] = None
    try:
        relative, created_artifact = copy_content_addressed_file(
            standard_artifact,
            output_path.parent,
            platform="harmonyos",
            digest=identity["sha256"],
            suffixes={".hap", ".app"},
        )
        bound = output_path.parent / relative
        rebound = inspect_harmony_release_artifact(bound, verifier, symbol_inspector)
        expected_metadata = {
            "name": "harmony-standard",
            "platform": "harmonyos",
            "roles": identity["roles"],
            "edition": "standard",
            "bundleId": identity["bundleId"],
            "version": identity["version"],
            "build": identity["build"],
            "capabilities": identity["capabilities"],
            "productMarkers": identity["productMarkers"],
            "signing": {
                "scheme": "harmony-profile",
                "certificateSha256": identity["signerSha256"],
                "verified": True,
            },
        }
        _same_identity(expected_metadata, rebound, identity["sha256"])
        core_abis = _core_abis()
        receipt_raw = _inspection_receipt(
            source_sha, relative, identity, core_abis, release["build"]
        )
        receipt_digest = hashlib.sha256(receipt_raw).hexdigest()
        receipt_relative = Path("inspections/harmonyos") / (
            "harmony-standard-inspection-%s.json" % receipt_digest
        )
        created_receipt = write_content_addressed(
            output_path.parent / receipt_relative, receipt_raw
        )
        artifact = {
            **{key: expected_metadata[key] for key in (
                "name", "platform", "roles", "edition", "bundleId", "version", "build",
                "capabilities", "productMarkers",
            )},
            "file": relative.as_posix(),
            "kind": "file",
            "sha256": identity["sha256"],
            "releaseBuild": release["build"],
            "coreAbis": core_abis,
            "signing": {
                "scheme": "harmony-profile",
                "certificateSha256": identity["signerSha256"],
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
            prefix=".harmony-standard-v3.", suffix=".json", delete=False,
        ) as draft:
            draft_name = draft.name
            json.dump(base, draft, ensure_ascii=False, indent=2, sort_keys=True)
            draft.write("\n"); draft.flush(); os.fsync(draft.fileno())
        candidate = output_path.parent / (".release-manifest-v3-%s.json" % receipt_digest)
        if candidate.exists() or candidate.is_symlink():
            reject("candidate-exists", "$", "temporary manifest candidate already exists")
        manifest = create_manifest(Path(draft_name), candidate, authority)
        final_rebound = inspect_harmony_release_artifact(bound, verifier, symbol_inspector)
        _same_identity(expected_metadata, final_rebound, identity["sha256"])
        verify_standard_release_source(
            base_path,
            "harmonyos",
            repository_root,
            require_mac_companion=True,
            _fixture=_source_fixture,
        )
        write_new(output_path, candidate.read_bytes(), prefix=".harmony-release-v3.")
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


def main(argv: Sequence[str]) -> int:
    args = parse_args(argv)
    try:
        manifest, message = bind_harmony_release_manifest_v3(
            args.base_draft,
            args.standard_artifact,
            args.output,
            OfficialHapSignVerifier(args.java, args.hap_sign_tool, args.expected_signer_sha256),
            OfficialLlvmNmSymbolInspector(args.llvm_nm),
        )
    except (
        HarmonyReleaseArtifactError,
        HarmonyReleaseBindingError,
        ReleaseSourceProvenanceError,
        ReleaseManifestError,
        OSError,
    ) as error:
        code = getattr(error, "code", "io")
        detail = getattr(error, "detail", str(error))
        print("harmony-release-manifest-v3-invalid code=%s detail=%s" % (
            code, detail
        ), file=sys.stderr)
        return 1
    print(message)
    print("harmony-release-manifest-v3-valid release=%s artifacts=%d output=%s" % (
        manifest["release"]["id"], len(manifest["artifacts"]), args.output
    ))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
