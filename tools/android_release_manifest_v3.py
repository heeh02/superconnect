#!/usr/bin/env python3
"""Bind one verified Android Standard APK into release-manifest v3."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
import tempfile
from pathlib import Path
from typing import Any, Mapping, Optional, Sequence, Tuple

from android_standard_release_inspector import (
    AndroidArtifactVerifier,
    AndroidReleaseArtifactError,
    OfficialAndroidArtifactVerifier,
    pinned_ripgrep_sha256,
)
from release_core_abi import ReleaseCoreAbiError, expected_core_abis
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


RECEIPT_CONTRACT = "superconnect.android-release-inspection"


def _core_abis() -> list[dict[str, str]]:
    try:
        values = expected_core_abis("android")
    except ReleaseCoreAbiError as error:
        reject("core-abi-authority", "$.artifacts[1].coreAbis", str(error))
    return [
        {"target": target, "variant": "full", "identity": identity}
        for target, identity in values.items()
    ]


def _inspection_receipt(
    source_sha: str,
    release_build: str,
    relative: Path,
    identity: Mapping[str, Any],
    core_abis: list[dict[str, str]],
) -> bytes:
    document = {
        "contract": {"name": RECEIPT_CONTRACT, "version": 1},
        "sourceGitSha": source_sha,
        "artifact": {
            "file": relative.as_posix(),
            "kind": "file",
            "sha256": identity["sha256"],
            "bundleId": identity["bundleId"],
            "version": identity["version"],
            "build": identity["build"],
            "releaseBuild": release_build,
        },
        "signing": {
            "scheme": "android-apk",
            "certificateSha256": identity["signerSha256"],
            "apkSignatureV2OrV3Verified": True,
        },
        "product": {
            "edition": "standard",
            "roles": identity["roles"],
            "capabilities": identity["capabilities"],
            "productMarkers": identity["productMarkers"],
            "coreAbis": core_abis,
            "coreMemberSha256": identity["coreMemberSha256"],
        },
        "checks": {
            "releaseMode": True,
            "packageAndVersion": True,
            "authenticatedRecords": True,
            "secureConnectionRuntime": True,
            "sourceAndReceiverComposition": True,
        },
    }
    return (json.dumps(document, sort_keys=True, separators=(",", ":")) + "\n").encode()


def bind_android_release_manifest_v3(
    base_path: Path,
    standard_apk: Path,
    output_path: Path,
    verifier: AndroidArtifactVerifier,
    *,
    commercial_authority: Optional[Mapping[str, Any]] = None,
    _source_fixture: Optional[_ReleaseSourceFixture] = None,
) -> Tuple[dict[str, Any], str]:
    if base_path.is_symlink() or standard_apk.is_symlink():
        reject("input-symlink", "$", "release inputs cannot be symlinks")
    base_path = base_path.resolve()
    standard_apk = standard_apk.absolute()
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
        "android",
        repository_root,
        require_mac_companion=True,
        _fixture=_source_fixture,
    )
    base, authority = load_mac_base(
        base_path,
        storefront="appgallery",
        platform="android",
        commercial_authority=commercial_authority,
    )
    identity = verifier.inspect(standard_apk)
    release = base["release"]
    if identity["version"] != release["version"]:
        reject("artifact-version", "$.artifacts[1]", "Android version differs from release")
    relative: Optional[Path] = None
    receipt_relative: Optional[Path] = None
    created_artifact = False
    created_receipt = False
    draft_name = ""
    candidate: Optional[Path] = None
    try:
        relative, created_artifact = copy_content_addressed_file(
            standard_apk,
            output_path.parent,
            platform="android",
            digest=identity["sha256"],
            suffixes={".apk"},
        )
        bound = output_path.parent / relative
        if verifier.inspect(bound) != identity:
            reject("bound-artifact", "$.artifacts[1]", "bound Android identity changed")
        core_abis = _core_abis()
        receipt_raw = _inspection_receipt(
            source_sha, release["build"], relative, identity, core_abis
        )
        receipt_digest = hashlib.sha256(receipt_raw).hexdigest()
        receipt_relative = Path("inspections/android") / (
            "android-standard-inspection-%s.json" % receipt_digest
        )
        created_receipt = write_content_addressed(
            output_path.parent / receipt_relative, receipt_raw
        )
        artifact = {
            "name": "android-standard",
            "file": relative.as_posix(),
            "kind": "file",
            "sha256": identity["sha256"],
            "platform": "android",
            "roles": identity["roles"],
            "edition": "standard",
            "bundleId": identity["bundleId"],
            "version": identity["version"],
            "build": identity["build"],
            "releaseBuild": release["build"],
            "capabilities": identity["capabilities"],
            "productMarkers": identity["productMarkers"],
            "coreAbis": core_abis,
            "signing": {
                "scheme": "android-apk",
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
            prefix=".android-standard-v3.", suffix=".json", delete=False,
        ) as draft:
            draft_name = draft.name
            json.dump(base, draft, indent=2, sort_keys=True)
            draft.write("\n"); draft.flush(); os.fsync(draft.fileno())
        candidate = output_path.parent / (".release-manifest-v3-%s.json" % receipt_digest)
        if candidate.exists() or candidate.is_symlink():
            reject("candidate-exists", "$", "temporary manifest candidate already exists")
        manifest = create_manifest(Path(draft_name), candidate, authority)
        if verifier.inspect(bound) != identity:
            reject("bound-artifact", "$.artifacts[1]", "final Android identity changed")
        verify_standard_release_source(
            base_path,
            "android",
            repository_root,
            require_mac_companion=True,
            _fixture=_source_fixture,
        )
        write_new(output_path, candidate.read_bytes(), prefix=".android-release-v3.")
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


def _exact_cli(parser: argparse.ArgumentParser, argv: Sequence[str]) -> None:
    if list(argv) in (["-h"], ["--help"]):
        return
    allowed = {
        "--base-draft", "--standard-apk", "--output", "--expected-signer-sha256",
        "--android-home", "--apksigner", "--aapt2", "--dexdump", "--llvm-nm",
        "--composition-gate", "--java-home", "--ripgrep",
    }
    seen = set()
    for index in range(0, len(argv), 2):
        if index + 1 >= len(argv) or argv[index] not in allowed or argv[index] in seen:
            parser.error("unknown, duplicate or valueless option")
        seen.add(argv[index])


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    android_home = Path(os.environ.get("ANDROID_HOME", str(Path.home() / "Library/Android/sdk")))
    build_tools = android_home / "build-tools/35.0.0"
    llvm_nm = android_home / (
        "ndk/27.2.12479018/toolchains/llvm/prebuilt/darwin-x86_64/bin/llvm-nm"
    )
    if not llvm_nm.exists():
        candidates = sorted((android_home / "ndk/27.2.12479018/toolchains/llvm/prebuilt").glob(
            "*/bin/llvm-nm"
        ))
        if len(candidates) == 1:
            llvm_nm = candidates[0]
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--base-draft", required=True, type=Path)
    parser.add_argument("--standard-apk", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--expected-signer-sha256", required=True)
    parser.add_argument("--android-home", type=Path, default=android_home)
    parser.add_argument(
        "--java-home",
        type=Path,
        default=Path("/Applications/Android Studio.app/Contents/jbr/Contents/Home"),
    )
    parser.add_argument("--apksigner", type=Path, default=build_tools / "apksigner")
    parser.add_argument("--aapt2", type=Path, default=build_tools / "aapt2")
    parser.add_argument("--dexdump", type=Path, default=build_tools / "dexdump")
    parser.add_argument("--llvm-nm", type=Path, default=llvm_nm)
    parser.add_argument(
        "--ripgrep",
        type=Path,
        default=Path(os.environ.get("SC_PINNED_RG") or "/pinned-ripgrep-required/rg"),
    )
    parser.add_argument(
        "--composition-gate",
        type=Path,
        default=Path(__file__).resolve().parent / "check-android-product-compositions.sh",
    )
    _exact_cli(parser, argv)
    return parser.parse_args(argv)


def main(argv: Sequence[str]) -> int:
    args = parse_args(argv)
    try:
        manifest, message = bind_android_release_manifest_v3(
            args.base_draft,
            args.standard_apk,
            args.output,
            OfficialAndroidArtifactVerifier(
                android_home=args.android_home,
                java_home=args.java_home,
                apksigner=args.apksigner,
                aapt2=args.aapt2,
                dexdump=args.dexdump,
                llvm_nm=args.llvm_nm,
                ripgrep=args.ripgrep,
                expected_ripgrep_sha256=pinned_ripgrep_sha256(
                    ROOT / "release/TOOLCHAINS.lock.json"
                ),
                composition_gate=args.composition_gate,
                expected_signer_sha256=args.expected_signer_sha256,
            ),
        )
    except (
        AndroidReleaseArtifactError,
        ReleaseSourceProvenanceError,
        ReleaseManifestError,
        OSError,
    ) as error:
        code = getattr(error, "code", "io")
        detail = getattr(error, "detail", str(error))
        print("android-release-manifest-v3-invalid code=%s detail=%s" % (
            code, detail
        ), file=sys.stderr)
        return 1
    print(message)
    print("android-release-manifest-v3-valid release=%s artifacts=%d output=%s" % (
        manifest["release"]["id"], len(manifest["artifacts"]), args.output
    ))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
