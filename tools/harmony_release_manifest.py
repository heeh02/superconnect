#!/usr/bin/env python3
"""Bind one verified Harmony standard artifact into release-manifest v2."""

from __future__ import annotations

import argparse
import json
import os
import shutil
import sys
import tempfile
from pathlib import Path
from typing import Any, Dict, NoReturn, Optional, Sequence, Tuple

from harmony_release_archive import NativeSymbolInspector, OfficialLlvmNmSymbolInspector
from harmony_release_artifact import (
    HapSignatureVerifier,
    HarmonyReleaseArtifactError,
    OfficialHapSignVerifier,
    inspect_harmony_release_artifact,
)
from release_manifest import ReleaseManifestError, hash_artifact, load_json, manifest_sha256
from release_manifest_v2 import create_manifest, load_and_validate_manifest
from release_source_provenance import (
    ReleaseSourceProvenanceError,
    _ReleaseSourceFixture,
    verify_standard_release_source,
)


class HarmonyReleaseBindingError(Exception):
    def __init__(self, code: str, detail: str) -> None:
        super().__init__(detail)
        self.code = code
        self.detail = detail


def reject(code: str, detail: str) -> NoReturn:
    raise HarmonyReleaseBindingError(code, detail)


def _load_base(path: Path) -> Dict[str, Any]:
    document = load_json(path, missing_code="base-draft-missing")
    if not isinstance(document, dict) or set(document) != {
        "release", "commercial", "compatibility", "artifacts"
    }:
        reject(
            "base-draft",
            "v2 base keys must be exactly artifacts,commercial,compatibility,release",
        )
    artifacts = document["artifacts"]
    if not isinstance(artifacts, list) or len(artifacts) != 1:
        reject("base-draft", "base must contain the signed macOS standard companion")
    mac = artifacts[0]
    signing = mac.get("signing") if isinstance(mac, dict) else None
    if not isinstance(mac, dict) or (
        mac.get("platform") != "macos"
        or mac.get("edition") != "standard"
        or mac.get("roles") != ["sender"]
        or mac.get("productMarkers") != ["sc_mac_standard_composition_v1"]
        or not isinstance(signing, dict)
        or signing.get("scheme") != "codesign"
        or signing.get("verified") is not True
    ):
        reject("base-draft", "base must contain exactly one verified Mac Standard sender")
    return document


def _hash_file(path: Path) -> str:
    try:
        kind, digest = hash_artifact(path)
    except ReleaseManifestError as error:
        reject(error.code, "%s: %s" % (path, error.detail))
    if kind != "file":
        reject("artifact-kind", "Harmony release artifact must be one file")
    return digest


def _verify_copy(path: Path, digest: str) -> None:
    if _hash_file(path) != digest:
        reject("bound-artifact", "content-addressed Harmony copy changed")


def _copy_content_addressed(
    source: Path, output_parent: Path, digest: str
) -> Tuple[Path, bool]:
    suffix = source.suffix.lower()
    if suffix not in (".hap", ".app"):
        reject("artifact-format", "Harmony release artifact must be .hap or .app")
    relative = Path("artifacts") / "harmonyos" / (
        "superconnect-standard-%s%s" % (digest, suffix)
    )
    destination = output_parent / relative
    destination.parent.mkdir(parents=True, exist_ok=True)
    if destination.exists() or destination.is_symlink():
        _verify_copy(destination, digest)
        return relative, False
    temporary = ""
    try:
        with tempfile.NamedTemporaryFile(
            mode="wb",
            dir=destination.parent,
            prefix=".superconnect-standard.",
            delete=False,
        ) as target:
            temporary = target.name
            with source.open("rb") as original:
                shutil.copyfileobj(original, target, length=1024 * 1024)
            target.flush()
            os.fsync(target.fileno())
        _verify_copy(Path(temporary), digest)
        try:
            os.link(temporary, destination)
        except FileExistsError:
            _verify_copy(destination, digest)
            return relative, False
        _verify_copy(destination, digest)
        return relative, True
    except OSError as error:
        reject("bound-artifact", str(error))
    finally:
        if temporary and Path(temporary).exists():
            Path(temporary).unlink()


def _metadata(identity: Dict[str, Any], signer: str) -> Dict[str, Any]:
    return {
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
            "certificateSha256": signer,
            "verified": True,
        },
    }


def _same_identity(
    expected: Dict[str, Any], actual: Dict[str, Any], expected_digest: str
) -> None:
    if actual["sha256"] != expected_digest:
        reject("bound-artifact", "bound Harmony artifact hash changed")
    if _metadata(actual, actual["signerSha256"]) != expected:
        reject("bound-artifact", "bound Harmony artifact identity changed")


def bind_harmony_release_manifest(
    base_path: Path,
    standard_artifact: Path,
    output_path: Path,
    verifier: HapSignatureVerifier,
    symbol_inspector: NativeSymbolInspector,
    *,
    _source_fixture: Optional[_ReleaseSourceFixture] = None,
) -> Tuple[Dict[str, Any], str]:
    base_path = base_path.resolve()
    output_path = output_path.absolute()
    standard_artifact = standard_artifact.absolute()
    if output_path.parent.resolve() != base_path.parent:
        reject("output-directory", "output must share the v2 base release-set directory")
    if output_path.resolve() == base_path:
        reject("output-path", "output cannot replace the base draft")
    repository_root = Path(__file__).resolve().parent.parent
    verify_standard_release_source(
        base_path,
        "harmonyos",
        repository_root,
        require_mac_companion=True,
        _fixture=_source_fixture,
    )
    base = _load_base(base_path)
    identity = inspect_harmony_release_artifact(
        standard_artifact, verifier, symbol_inspector
    )
    digest = identity["sha256"]
    metadata = _metadata(identity, identity["signerSha256"])
    relative: Optional[Path] = None
    created = False
    draft_name = ""
    manifest_candidate: Optional[Path] = None
    try:
        relative, created = _copy_content_addressed(
            standard_artifact, output_path.parent, digest
        )
        destination = output_path.parent / relative
        rebound = inspect_harmony_release_artifact(destination, verifier, symbol_inspector)
        _same_identity(metadata, rebound, digest)
        artifact = dict(metadata)
        artifact["file"] = relative.as_posix()
        base["artifacts"].append(artifact)
        with tempfile.NamedTemporaryFile(
            mode="w",
            encoding="utf-8",
            dir=base_path.parent,
            prefix=".harmony-standard-v2.",
            suffix=".json",
            delete=False,
        ) as draft:
            draft_name = draft.name
            json.dump(base, draft, ensure_ascii=False, indent=2, sort_keys=True)
            draft.write("\n")
            draft.flush()
            os.fsync(draft.fileno())
        with tempfile.NamedTemporaryFile(
            dir=output_path.parent,
            prefix=".release-manifest-v2.",
            suffix=".json",
            delete=False,
        ) as candidate:
            manifest_candidate = Path(candidate.name)
        manifest_candidate.unlink()
        manifest = create_manifest(Path(draft_name), manifest_candidate)
        manifest = load_and_validate_manifest(manifest_candidate)
        harmony = [
            item for item in manifest["artifacts"]
            if item["platform"] == "harmonyos"
        ]
        if len(harmony) != 1 or harmony[0]["sha256"] != digest:
            reject("manifest-artifact", "v2 manifest did not bind the inspected Harmony file")
        final_rebound = inspect_harmony_release_artifact(
            destination, verifier, symbol_inspector
        )
        _same_identity(metadata, final_rebound, digest)
        verify_standard_release_source(
            base_path,
            "harmonyos",
            repository_root,
            require_mac_companion=True,
            _fixture=_source_fixture,
        )
        os.replace(manifest_candidate, output_path)
        manifest_candidate = None
        return load_and_validate_manifest(output_path), (
            "release-manifest-v2-created release=%s artifacts=%d sha256=%s"
            % (
                manifest["release"]["id"],
                len(manifest["artifacts"]),
                manifest_sha256(output_path),
            )
        )
    except Exception:
        if created and relative is not None:
            try:
                (output_path.parent / relative).unlink()
            except FileNotFoundError:
                pass
        raise
    finally:
        if draft_name and Path(draft_name).exists():
            Path(draft_name).unlink()
        if manifest_candidate is not None and manifest_candidate.exists():
            manifest_candidate.unlink()


def _validate_exact_cli(
    parser: argparse.ArgumentParser, argv: Sequence[str], options: Sequence[str]
) -> None:
    if list(argv) in (["-h"], ["--help"]):
        return
    allowed, seen = set(options), set()
    index = 0
    while index < len(argv):
        option = argv[index]
        if option not in allowed:
            parser.error("unknown or inexact option: %s" % option)
        if option in seen:
            parser.error("duplicate option: %s" % option)
        if index + 1 >= len(argv) or argv[index + 1].startswith("--"):
            parser.error("option requires one value: %s" % option)
        seen.add(option)
        index += 2


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    deveco = Path(
        os.environ.get("SC_DEVECO_HOME", "/Applications/DevEco-Studio.app/Contents")
    )
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--base-draft", required=True, type=Path)
    parser.add_argument("--standard-artifact", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument(
        "--java",
        type=Path,
        default=deveco / "jbr" / "Contents" / "Home" / "bin" / "java",
    )
    parser.add_argument(
        "--hap-sign-tool",
        type=Path,
        default=deveco / "sdk" / "default" / "openharmony" / "toolchains" / "lib"
        / "hap-sign-tool.jar",
    )
    parser.add_argument(
        "--llvm-nm",
        type=Path,
        default=deveco / "sdk" / "default" / "openharmony" / "native" / "llvm"
        / "bin" / "llvm-nm",
    )
    parser.add_argument("--expected-signer-sha256", required=True)
    _validate_exact_cli(
        parser,
        argv,
        (
            "--base-draft",
            "--standard-artifact",
            "--output",
            "--java",
            "--hap-sign-tool",
            "--llvm-nm",
            "--expected-signer-sha256",
        ),
    )
    return parser.parse_args(argv)


def main(argv: Sequence[str]) -> int:
    args = parse_args(argv)
    try:
        manifest, create_output = bind_harmony_release_manifest(
            args.base_draft,
            args.standard_artifact,
            args.output,
            OfficialHapSignVerifier(
                args.java, args.hap_sign_tool, args.expected_signer_sha256
            ),
            OfficialLlvmNmSymbolInspector(args.llvm_nm),
        )
    except (
        HarmonyReleaseArtifactError,
        HarmonyReleaseBindingError,
        ReleaseSourceProvenanceError,
        ReleaseManifestError,
        OSError,
    ) as error:
        if isinstance(
            error,
            (
                HarmonyReleaseArtifactError,
                HarmonyReleaseBindingError,
                ReleaseSourceProvenanceError,
            ),
        ):
            code, detail = error.code, error.detail
        elif isinstance(error, ReleaseManifestError):
            code, detail = error.code, "%s: %s" % (error.path, error.detail)
        else:
            code, detail = "io", str(error)
        print(
            "harmony-release-manifest-v2-invalid code=%s detail=%s" % (code, detail),
            file=sys.stderr,
        )
        return 1
    print(create_output)
    print(
        "harmony-release-manifest-v2-valid release=%s artifacts=%d output=%s"
        % (manifest["release"]["id"], len(manifest["artifacts"]), args.output)
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
