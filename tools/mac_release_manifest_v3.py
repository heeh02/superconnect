#!/usr/bin/env python3
"""Inspect a notarized Mac Standard app and create a commercial v3 release base."""

from __future__ import annotations

import argparse
import hashlib
import json
import shutil
import sys
import tempfile
from pathlib import Path
from typing import Any, Mapping, Optional, Sequence, Tuple

from mac_release_manifest import (
    CAPABILITIES,
    PRODUCT_MARKERS,
    ROLES,
    MacArtifactVerifier,
    MacReleaseManifestError,
    OfficialMacArtifactVerifier,
    _copy_content_addressed,
    _validate_exact_cli,
    load_product_identities,
)
from release_core_abi import ReleaseCoreAbiError, expected_core_abis
from release_manifest import ReleaseManifestError, _release, load_json, reject
from release_manifest_v3 import (
    _authority,
    _commercial,
    _compatibility,
    _validate_product_id,
)
from release_manifest_v3_artifacts import artifact as validate_artifact
from release_manifest_v3_publish import write_content_addressed, write_new
from release_source_provenance import (
    ReleaseSourceProvenanceError,
    _ReleaseSourceFixture,
    verify_standard_release_source,
)


RECEIPT_CONTRACT = "superconnect.mac-release-inspection"


def _load_empty_base(
    path: Path, commercial_authority: Optional[Mapping[str, Any]]
) -> Tuple[dict[str, Any], Mapping[str, Any]]:
    if path.is_symlink():
        reject("base-symlink", "$", "release base cannot be a symlink")
    document = load_json(path, missing_code="base-draft-missing")
    if not isinstance(document, dict) or set(document) != {
        "release", "commercial", "compatibility", "artifacts"
    }:
        reject("base-draft", "$", "expected exact empty v3 release draft")
    authority = _authority(commercial_authority)
    release = _release(document["release"])
    commercial = _commercial(document["commercial"], authority)
    _validate_product_id(commercial, authority)
    compatibility = _compatibility(document["compatibility"])
    if document["artifacts"] != []:
        reject("base-contains-platform", "$.artifacts", "Mac v3 binding starts empty")
    return {
        "release": release,
        "commercial": commercial,
        "compatibility": compatibility,
        "artifacts": [],
    }, authority


def _core_abis() -> list[dict[str, str]]:
    try:
        values = expected_core_abis("macos")
    except ReleaseCoreAbiError as error:
        reject("core-abi-authority", "$.artifacts[0].coreAbis", str(error))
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
            "kind": "directory",
            "sha256": identity["sha256"],
            "bundleId": identity["bundleId"],
            "version": identity["version"],
            "build": identity["build"],
            "releaseBuild": release_build,
        },
        "signing": {
            "scheme": "codesign",
            "certificateSha256": identity["signerSha256"],
            "developerId": True,
            "hardenedRuntime": True,
            "secureTimestamp": True,
            "notarizationStapled": True,
            "gatekeeperAccepted": True,
        },
        "product": {
            "edition": "standard",
            "roles": ROLES,
            "capabilities": CAPABILITIES,
            "productMarkers": PRODUCT_MARKERS,
            "coreAbis": core_abis,
        },
    }
    return (json.dumps(document, ensure_ascii=False, sort_keys=True, separators=(",", ":")) + "\n").encode()


def bind_mac_release_base_v3(
    base_path: Path,
    standard_app: Path,
    output_path: Path,
    verifier: MacArtifactVerifier,
    *,
    commercial_authority: Optional[Mapping[str, Any]] = None,
    _source_fixture: Optional[_ReleaseSourceFixture] = None,
) -> Tuple[dict[str, Any], str]:
    if base_path.is_symlink() or standard_app.is_symlink():
        reject("input-symlink", "$", "release inputs cannot be symlinks")
    base_path = base_path.resolve()
    output_path = output_path.absolute()
    if (
        output_path.parent.resolve() != base_path.parent
        or output_path.exists()
        or output_path.is_symlink()
    ):
        reject("output-path", "$", "output must be a new file beside the empty v3 base")
    repository_root = Path(__file__).resolve().parent.parent
    source_sha = verify_standard_release_source(
        base_path,
        "macos",
        repository_root,
        require_mac_companion=False,
        _fixture=_source_fixture,
    )
    base, _ = _load_empty_base(base_path, commercial_authority)
    identity = verifier.inspect(standard_app, source_sha, canonical_name=True)
    release = base["release"]
    if identity["version"] != release["version"] or identity["build"] != release["build"]:
        reject("version-build-mismatch", "$.release", "Mac app differs from release draft")
    relative: Optional[Path] = None
    receipt_relative: Optional[Path] = None
    created_artifact = False
    created_receipt = False
    try:
        relative, created_artifact = _copy_content_addressed(
            standard_app.absolute(), output_path.parent, identity["sha256"]
        )
        bound = output_path.parent / relative
        if verifier.inspect(bound, source_sha, canonical_name=False) != identity:
            reject("bound-artifact", "$.artifacts[0]", "bound Mac app identity changed")
        core_abis = _core_abis()
        receipt_raw = _inspection_receipt(
            source_sha, relative, identity, core_abis, release["build"]
        )
        receipt_digest = hashlib.sha256(receipt_raw).hexdigest()
        receipt_relative = Path("inspections/macos") / (
            "mac-standard-inspection-%s.json" % receipt_digest
        )
        receipt_path = output_path.parent / receipt_relative
        created_receipt = write_content_addressed(receipt_path, receipt_raw)
        artifact = {
            "name": "mac-standard",
            "file": relative.as_posix(),
            "kind": "directory",
            "sha256": identity["sha256"],
            "platform": "macos",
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
                "certificateSha256": identity["signerSha256"],
                "inspectionReceipt": receipt_relative.as_posix(),
                "inspectionReceiptSha256": receipt_digest,
                "verified": True,
            },
        }
        base["artifacts"] = [validate_artifact(artifact, "$.artifacts[0]", release, True)]
        verify_standard_release_source(
            base_path,
            "macos",
            repository_root,
            require_mac_companion=False,
            _fixture=_source_fixture,
        )
        raw = (json.dumps(base, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode()
        write_new(output_path, raw, prefix=".mac-release-v3.")
        return base, "mac-release-base-v3-created artifactSha256=%s receiptSha256=%s" % (
            identity["sha256"], receipt_digest
        )
    except Exception:
        if created_receipt and receipt_relative is not None:
            (output_path.parent / receipt_relative).unlink(missing_ok=True)
        if created_artifact and relative is not None:
            shutil.rmtree(output_path.parent / relative, ignore_errors=True)
        raise


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    root = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--base-draft", required=True, type=Path)
    parser.add_argument("--standard-app", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--expected-signer-sha256", required=True)
    parser.add_argument(
        "--identity-checker", type=Path, default=root / "tools/check-mac-release-identities.sh"
    )
    parser.add_argument(
        "--product-identities", type=Path, default=root / "mac/app/product-identities.conf"
    )
    parser.add_argument("--codesign", type=Path, default=Path("/usr/bin/codesign"))
    parser.add_argument("--spctl", type=Path, default=Path("/usr/sbin/spctl"))
    parser.add_argument("--stapler", type=Path, default=Path("/usr/bin/xcrun"))
    _validate_exact_cli(
        parser,
        argv,
        (
            "--base-draft", "--standard-app", "--output", "--expected-signer-sha256",
            "--identity-checker", "--product-identities", "--codesign", "--spctl", "--stapler",
        ),
    )
    return parser.parse_args(argv)


def main(argv: Sequence[str], *, _source_fixture: Optional[_ReleaseSourceFixture] = None) -> int:
    args = parse_args(argv)
    wrapper: Optional[Path] = None
    try:
        identities = load_product_identities(args.product_identities)
        stapler = args.stapler
        if stapler.name == "xcrun":
            directory = Path(tempfile.mkdtemp(prefix="sc-stapler-wrapper-"))
            wrapper = directory / "stapler"
            wrapper.write_text("#!/bin/sh\nexec /usr/bin/xcrun stapler \"$@\"\n", encoding="utf-8")
            wrapper.chmod(0o755)
            stapler = wrapper
        manifest, message = bind_mac_release_base_v3(
            args.base_draft,
            args.standard_app,
            args.output,
            OfficialMacArtifactVerifier(
                identities,
                args.identity_checker,
                args.codesign,
                args.spctl,
                stapler,
                args.expected_signer_sha256,
            ),
            _source_fixture=_source_fixture,
        )
    except (
        MacReleaseManifestError,
        ReleaseSourceProvenanceError,
        ReleaseManifestError,
        OSError,
    ) as error:
        code = getattr(error, "code", "io")
        detail = getattr(error, "detail", str(error))
        print("mac-release-manifest-v3-invalid code=%s detail=%s" % (code, detail), file=sys.stderr)
        return 1
    finally:
        if wrapper is not None:
            shutil.rmtree(wrapper.parent, ignore_errors=True)
    print(message)
    print("mac-release-manifest-v3-valid artifacts=%d output=%s" % (
        len(manifest["artifacts"]), args.output
    ))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
