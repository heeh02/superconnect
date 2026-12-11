#!/usr/bin/env python3
"""Bind one verified App Store iPadOS IPA to the paid Standard release manifest."""

from __future__ import annotations

import argparse
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path, PurePosixPath
from typing import Any, Dict, NoReturn, Optional, Protocol, Sequence, Tuple

from ipados_release_identity import inspect as inspect_app
from release_manifest import ReleaseManifestError, hash_artifact, load_json, manifest_sha256
from release_manifest_v2 import create_manifest, load_and_validate_manifest
from release_source_provenance import (
    ReleaseSourceProvenanceError,
    _ReleaseSourceFixture,
    verify_standard_release_source,
)


class IPadReleaseBindingError(Exception):
    def __init__(self, code: str, detail: str) -> None:
        super().__init__(detail)
        self.code = code
        self.detail = detail


def reject(code: str, detail: str) -> NoReturn:
    raise IPadReleaseBindingError(code, detail)


class IPadArtifactVerifier(Protocol):
    def inspect(self, ipa: Path) -> Dict[str, str]: ...


def _preflight_ipa(ipa: Path) -> str:
    try:
        with zipfile.ZipFile(ipa) as archive:
            infos = archive.infolist()
            if not infos or len(infos) > 8192:
                reject("ipa-members", "IPA member count is invalid")
            names: set[str] = set()
            canonical_names: set[str] = set()
            app_names: set[str] = set()
            total = 0
            for info in infos:
                name = info.filename
                path = PurePosixPath(name)
                canonical = path.as_posix()
                if (
                    not name or "\0" in name or "\\" in name or path.is_absolute()
                    or ".." in path.parts or name in names or canonical in canonical_names
                    or info.flag_bits & 0x1
                ):
                    reject("ipa-member", "IPA contains an unsafe or duplicate member")
                names.add(name)
                canonical_names.add(canonical)
                mode = (info.external_attr >> 16) & 0xFFFF
                if stat.S_ISLNK(mode):
                    reject("ipa-symlink", "IPA contains a symbolic link")
                if stat.S_IFMT(mode) not in (0, stat.S_IFREG, stat.S_IFDIR):
                    reject("ipa-member", "IPA contains a non-file member")
                total += info.file_size
                if total > 1024 * 1024 * 1024:
                    reject("ipa-size", "IPA expands beyond the one-gigabyte bound")
                if len(path.parts) >= 2 and path.parts[0] == "Payload" \
                        and path.parts[1].endswith(".app"):
                    app_names.add(path.parts[1])
    except IPadReleaseBindingError:
        raise
    except (OSError, zipfile.BadZipFile) as error:
        reject("ipa-archive", str(error))
    if app_names != {"SuperconnectIPad.app"}:
        reject("ipa-app", "IPA must contain exactly Payload/SuperconnectIPad.app")
    return "SuperconnectIPad.app"


class OfficialIPadArtifactVerifier:
    def __init__(
        self, team: str, bundle: str, version: str, build: str, certificate_sha256: str
    ) -> None:
        self.team = team
        self.bundle = bundle
        self.version = version
        self.build = build
        self.certificate_sha256 = certificate_sha256

    def inspect(self, ipa: Path) -> Dict[str, str]:
        app_name = _preflight_ipa(ipa)
        with tempfile.TemporaryDirectory(prefix="sc-ipados-release-inspect-") as directory:
            result = subprocess.run(
                ("/usr/bin/ditto", "-x", "-k", str(ipa), directory),
                check=False, capture_output=True,
            )
            if result.returncode != 0:
                reject("ipa-extract", "ditto could not extract the IPA")
            app = Path(directory) / "Payload" / app_name
            try:
                app.resolve(strict=True).relative_to(Path(directory).resolve())
            except (OSError, ValueError):
                reject("ipa-app", "extracted app escaped the private inspection root")
            return inspect_app(
                app, self.team, self.bundle, self.version, self.build,
                self.certificate_sha256,
            )


def _load_base(path: Path) -> Dict[str, Any]:
    value = load_json(path, missing_code="base-draft-missing")
    if not isinstance(value, dict) or set(value) != {
        "release", "commercial", "compatibility", "artifacts"
    }:
        reject("base-draft", "expected an exact v2 base draft")
    commercial = value.get("commercial")
    if not isinstance(commercial, dict) or commercial.get("storefront") != "app-store":
        reject("base-draft", "iPadOS binding requires the app-store commercial record")
    artifacts = value.get("artifacts")
    if not isinstance(artifacts, list) or len(artifacts) != 1:
        reject("base-draft", "base must contain exactly one Mac Standard companion")
    mac = artifacts[0]
    signing = mac.get("signing") if isinstance(mac, dict) else None
    if (
        not isinstance(mac, dict) or mac.get("platform") != "macos"
        or mac.get("roles") != ["sender"] or mac.get("edition") != "standard"
        or mac.get("productMarkers") != ["sc_mac_standard_composition_v1"]
        or not isinstance(signing, dict) or signing.get("scheme") != "codesign"
        or signing.get("verified") is not True
    ):
        reject("base-draft", "base Mac companion is not the verified Standard sender")
    return value


def _hash_ipa(path: Path) -> str:
    try:
        kind, digest = hash_artifact(path)
    except ReleaseManifestError as error:
        reject(error.code, error.detail)
    if kind != "file":
        reject("artifact-kind", "iPadOS release artifact must be one file")
    return digest


def _copy_content_addressed(source: Path, parent: Path, digest: str) -> Tuple[Path, bool]:
    relative = Path("artifacts/ipados") / ("superconnect-standard-%s.ipa" % digest)
    destination = parent / relative
    destination.parent.mkdir(parents=True, exist_ok=True)
    if destination.exists() or destination.is_symlink():
        if destination.is_symlink() or _hash_ipa(destination) != digest:
            reject("bound-artifact", "existing iPadOS artifact differs")
        return relative, False
    temporary = ""
    try:
        with tempfile.NamedTemporaryFile(
            mode="wb", dir=destination.parent, prefix=".superconnect-ipados.", delete=False
        ) as output:
            temporary = output.name
            with source.open("rb") as input_file:
                shutil.copyfileobj(input_file, output, length=1024 * 1024)
            output.flush()
            os.fsync(output.fileno())
        if _hash_ipa(Path(temporary)) != digest:
            reject("bound-artifact", "copied iPadOS artifact changed")
        try:
            os.link(temporary, destination)
        except FileExistsError:
            if destination.is_symlink() or _hash_ipa(destination) != digest:
                reject("bound-artifact", "concurrent iPadOS artifact differs")
            return relative, False
        return relative, True
    except OSError as error:
        reject("bound-artifact", str(error))
    finally:
        if temporary and Path(temporary).exists():
            Path(temporary).unlink()


def bind_ipados_release_manifest(
    base_path: Path,
    standard_ipa: Path,
    output_path: Path,
    verifier: IPadArtifactVerifier,
    *,
    _source_fixture: Optional[_ReleaseSourceFixture] = None,
) -> Tuple[Dict[str, Any], str]:
    base_path = base_path.resolve()
    standard_ipa = standard_ipa.absolute()
    output_path = output_path.absolute()
    if output_path.exists() or output_path.is_symlink() or output_path.parent.resolve() != base_path.parent:
        reject("output-path", "output must be a new file beside the Mac base")
    if standard_ipa.suffix.lower() != ".ipa":
        reject("artifact-kind", "iPadOS release artifact must use the .ipa suffix")
    repository_root = Path(__file__).resolve().parent.parent
    verify_standard_release_source(
        base_path, "ipados", repository_root, require_mac_companion=True,
        _fixture=_source_fixture,
    )
    base = _load_base(base_path)
    identity = verifier.inspect(standard_ipa)
    release = base["release"]
    if identity.get("version") != release.get("version") or identity.get("build") != release.get("build"):
        reject("version-build", "iPadOS app differs from release version/build")
    digest = _hash_ipa(standard_ipa)
    relative: Optional[Path] = None
    created = False
    draft_name = ""
    candidate: Optional[Path] = None
    try:
        relative, created = _copy_content_addressed(standard_ipa, output_path.parent, digest)
        destination = output_path.parent / relative
        if verifier.inspect(destination) != identity or _hash_ipa(destination) != digest:
            reject("bound-artifact", "bound iPadOS identity changed")
        base["artifacts"].append({
            "name": "ipados-standard",
            "file": relative.as_posix(),
            "platform": "ipados",
            "roles": ["receiver"],
            "edition": "standard",
            "bundleId": identity["bundleId"],
            "version": identity["version"],
            "build": identity["build"],
            "capabilities": ["authenticated-records", "h264-receiver", "receiver-progress", "tcp"],
            "productMarkers": ["sc_ipados_standard_composition_v1"],
            "signing": {
                "scheme": "codesign",
                "certificateSha256": identity["certificateSha256"],
                "verified": True,
            },
        })
        with tempfile.NamedTemporaryFile(
            mode="w", encoding="utf-8", dir=base_path.parent,
            prefix=".ipados-standard-v2.", suffix=".json", delete=False,
        ) as draft:
            draft_name = draft.name
            json.dump(base, draft, ensure_ascii=False, indent=2, sort_keys=True)
            draft.write("\n"); draft.flush(); os.fsync(draft.fileno())
        with tempfile.NamedTemporaryFile(
            dir=output_path.parent, prefix=".release-manifest-v2.", suffix=".json", delete=False
        ) as temporary:
            candidate = Path(temporary.name)
        candidate.unlink()
        manifest = create_manifest(Path(draft_name), candidate)
        if verifier.inspect(destination) != identity or _hash_ipa(destination) != digest:
            reject("bound-artifact", "final iPadOS artifact changed")
        verify_standard_release_source(
            base_path, "ipados", repository_root, require_mac_companion=True,
            _fixture=_source_fixture,
        )
        os.replace(candidate, output_path)
        candidate = None
        manifest = load_and_validate_manifest(output_path)
        return manifest, (
            "ipados-release-manifest-v2-created release=%s artifacts=%d sha256=%s"
            % (manifest["release"]["id"], len(manifest["artifacts"]), manifest_sha256(output_path))
        )
    except Exception:
        if created and relative is not None:
            try: (output_path.parent / relative).unlink()
            except FileNotFoundError: pass
        raise
    finally:
        if draft_name and Path(draft_name).exists(): Path(draft_name).unlink()
        if candidate is not None and candidate.exists(): candidate.unlink()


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
        index = 0
        while index < len(argv):
            option = argv[index]
            if option not in allowed or option in seen or index + 1 >= len(argv) \
                    or argv[index + 1].startswith("--"):
                parser.error("options must be exact, unique, and carry one value")
            seen.add(option)
            index += 2
    return parser.parse_args(argv)


def main(argv: Sequence[str]) -> int:
    args = parse_args(argv)
    try:
        manifest, message = bind_ipados_release_manifest(
            args.base_draft, args.standard_ipa, args.output,
            OfficialIPadArtifactVerifier(
                args.expected_team_id, args.expected_bundle_id, args.expected_version,
                args.expected_build, args.expected_certificate_sha256,
            ),
        )
    except (IPadReleaseBindingError, ReleaseSourceProvenanceError,
            ReleaseManifestError, OSError) as error:
        if isinstance(error, (IPadReleaseBindingError, ReleaseSourceProvenanceError)):
            code, detail = error.code, error.detail
        elif isinstance(error, ReleaseManifestError):
            code, detail = error.code, "%s: %s" % (error.path, error.detail)
        else:
            code, detail = "io", str(error)
        print("ipados-release-manifest-v2-invalid code=%s detail=%s" % (code, detail), file=sys.stderr)
        return 1
    print(message)
    print("ipados-release-manifest-v2-valid release=%s output=%s" %
          (manifest["release"]["id"], args.output))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
