#!/usr/bin/env python3
"""Bind one verified iPadOS App Store IPA into release-manifest v3."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
import tempfile
from pathlib import Path
from typing import Any, Mapping, Optional, Sequence, Tuple

from ipados_release_manifest import (
    IPadArtifactVerifier,
    IPadReleaseBindingError,
    OfficialIPadArtifactVerifier,
)
from release_core_abi import ReleaseCoreAbiError, expected_core_abis
from release_manifest import ReleaseManifestError, hash_artifact, manifest_sha256, reject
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


RECEIPT_CONTRACT = "superconnect.ipados-release-inspection"
ROLES = ["receiver"]
CAPABILITIES = [
    "authenticated-records",
    "h264-receiver",
    "receiver-progress",
    "tcp-receiver",
]
PRODUCT_MARKERS = ["sc_ipados_standard_composition_v1"]


def _core_abis() -> list[dict[str, str]]:
    try:
        values = expected_core_abis("ipados")
    except ReleaseCoreAbiError as error:
        reject("core-abi-authority", "$.artifacts[1].coreAbis", str(error))
    return [
        {"target": target, "variant": "full", "identity": identity}
        for target, identity in values.items()
    ]


def _inspection_receipt(
    source_sha: str,
    relative: Path,
    digest: str,
    identity: Mapping[str, Any],
    core_abis: list[dict[str, str]],
    release_build: str,
) -> bytes:
    document = {
        "contract": {"name": RECEIPT_CONTRACT, "version": 1},
        "sourceGitSha": source_sha,
        "artifact": {
            "file": relative.as_posix(),
            "kind": "file",
            "sha256": digest,
            "bundleId": identity["bundleId"],
            "version": identity["version"],
            "build": identity["build"],
            "releaseBuild": release_build,
        },
        "signing": {
            "scheme": "codesign",
            "certificateSha256": identity["certificateSha256"],
            "teamId": identity["teamId"],
            "appleDistribution": True,
            "appStoreProfile": True,
            "getTaskAllow": False,
        },
        "product": {
            "edition": "standard",
            "roles": ROLES,
            "capabilities": CAPABILITIES,
            "productMarkers": PRODUCT_MARKERS,
            "coreAbis": core_abis,
        },
        "checks": {
            "ipaMemberGraph": True,
            "signatureAndEntitlements": True,
            "distributionProfile": True,
            "arm64Executable": True,
            "canonicalCoreSymbols": True,
            "retiredProductTokensAbsent": True,
        },
    }
    return (json.dumps(document, sort_keys=True, separators=(",", ":")) + "\n").encode()


def _hash_ipa(path: Path) -> str:
    kind, digest = hash_artifact(path)
    if kind != "file":
        reject("artifact-kind", "$.artifacts[1]", "iPadOS artifact must be one IPA file")
    return digest


def bind_ipados_release_manifest_v3(
    base_path: Path,
    standard_ipa: Path,
    output_path: Path,
    verifier: IPadArtifactVerifier,
    *,
    commercial_authority: Optional[Mapping[str, Any]] = None,
    _source_fixture: Optional[_ReleaseSourceFixture] = None,
) -> Tuple[dict[str, Any], str]:
    if base_path.is_symlink() or standard_ipa.is_symlink():
        reject("input-symlink", "$", "release inputs cannot be symlinks")
    base_path = base_path.resolve()
    standard_ipa = standard_ipa.absolute()
    output_path = output_path.absolute()
    if standard_ipa.suffix.lower() != ".ipa" or not standard_ipa.is_file():
        reject("artifact-kind", "$.artifacts[1]", "expected one physical IPA file")
    if (
        output_path.parent.resolve() != base_path.parent
        or output_path.exists()
        or output_path.is_symlink()
    ):
        reject("output-path", "$", "output must be a new file beside the Mac v3 base")

    repository_root = Path(__file__).resolve().parent.parent
    source_sha = verify_standard_release_source(
        base_path,
        "ipados",
        repository_root,
        require_mac_companion=True,
        _fixture=_source_fixture,
    )
    base, authority = load_mac_base(
        base_path,
        storefront="app-store",
        platform="ipados",
        commercial_authority=commercial_authority,
    )
    identity = verifier.inspect(standard_ipa)
    release = base["release"]
    if identity["version"] != release["version"]:
        reject("artifact-version", "$.artifacts[1]", "iPadOS version differs from release")
    digest = _hash_ipa(standard_ipa)

    relative: Optional[Path] = None
    receipt_relative: Optional[Path] = None
    created_artifact = False
    created_receipt = False
    draft_name = ""
    candidate: Optional[Path] = None
    try:
        relative, created_artifact = copy_content_addressed_file(
            standard_ipa,
            output_path.parent,
            platform="ipados",
            digest=digest,
            suffixes={".ipa"},
        )
        bound = output_path.parent / relative
        if verifier.inspect(bound) != identity or _hash_ipa(bound) != digest:
            reject("bound-artifact", "$.artifacts[1]", "bound iPadOS identity changed")

        core_abis = _core_abis()
        receipt_raw = _inspection_receipt(
            source_sha, relative, digest, identity, core_abis, release["build"]
        )
        receipt_digest = hashlib.sha256(receipt_raw).hexdigest()
        receipt_relative = Path("inspections/ipados") / (
            "ipados-standard-inspection-%s.json" % receipt_digest
        )
        created_receipt = write_content_addressed(
            output_path.parent / receipt_relative, receipt_raw
        )
        artifact = {
            "name": "ipados-standard",
            "file": relative.as_posix(),
            "kind": "file",
            "sha256": digest,
            "platform": "ipados",
            "roles": ROLES,
            "edition": "standard",
            "bundleId": identity["bundleId"],
            "version": identity["version"],
            "build": identity["build"],
            "releaseBuild": release["build"],
            "capabilities": CAPABILITIES,
            "productMarkers": PRODUCT_MARKERS,
            "coreAbis": core_abis,
            "signing": {
                "scheme": "codesign",
                "certificateSha256": identity["certificateSha256"],
                "inspectionReceipt": receipt_relative.as_posix(),
                "inspectionReceiptSha256": receipt_digest,
                "verified": True,
            },
        }
        base["artifacts"].append(
            validate_artifact(artifact, "$.artifacts[1]", release, True)
        )
        with tempfile.NamedTemporaryFile(
            mode="w",
            encoding="utf-8",
            dir=base_path.parent,
            prefix=".ipados-standard-v3.",
            suffix=".json",
            delete=False,
        ) as draft:
            draft_name = draft.name
            json.dump(base, draft, indent=2, sort_keys=True)
            draft.write("\n")
            draft.flush()
            os.fsync(draft.fileno())
        candidate = output_path.parent / (".release-manifest-v3-%s.json" % receipt_digest)
        if candidate.exists() or candidate.is_symlink():
            reject("candidate-exists", "$", "temporary manifest candidate already exists")
        manifest = create_manifest(Path(draft_name), candidate, authority)
        if verifier.inspect(bound) != identity or _hash_ipa(bound) != digest:
            reject("bound-artifact", "$.artifacts[1]", "final iPadOS identity changed")
        verify_standard_release_source(
            base_path,
            "ipados",
            repository_root,
            require_mac_companion=True,
            _fixture=_source_fixture,
        )
        write_new(output_path, candidate.read_bytes(), prefix=".ipados-release-v3.")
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
    parser.add_argument("--standard-ipa", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--expected-team-id", required=True)
    parser.add_argument("--expected-bundle-id", default="com.superconnect.ipad")
    parser.add_argument("--expected-version", required=True)
    parser.add_argument("--expected-build", required=True)
    parser.add_argument("--expected-certificate-sha256", required=True)
    if list(argv) not in (["-h"], ["--help"]):
        allowed = {
            "--base-draft", "--standard-ipa", "--output", "--expected-team-id",
            "--expected-bundle-id", "--expected-version", "--expected-build",
            "--expected-certificate-sha256",
        }
        seen: set[str] = set()
        for index in range(0, len(argv), 2):
            if index + 1 >= len(argv) or argv[index] not in allowed or argv[index] in seen:
                parser.error("options must be exact, unique, and carry one value")
            seen.add(argv[index])
    return parser.parse_args(argv)


def main(argv: Sequence[str]) -> int:
    args = parse_args(argv)
    try:
        manifest, message = bind_ipados_release_manifest_v3(
            args.base_draft,
            args.standard_ipa,
            args.output,
            OfficialIPadArtifactVerifier(
                args.expected_team_id,
                args.expected_bundle_id,
                args.expected_version,
                args.expected_build,
                args.expected_certificate_sha256,
            ),
        )
    except (
        IPadReleaseBindingError,
        ReleaseSourceProvenanceError,
        ReleaseManifestError,
        OSError,
    ) as error:
        code = getattr(error, "code", "io")
        detail = getattr(error, "detail", str(error))
        print("ipados-release-manifest-v3-invalid code=%s detail=%s" % (
            code, detail
        ), file=sys.stderr)
        return 1
    print(message)
    print("ipados-release-manifest-v3-valid release=%s artifacts=%d output=%s" % (
        manifest["release"]["id"], len(manifest["artifacts"]), args.output
    ))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
