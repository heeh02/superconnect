#!/usr/bin/env python3
"""Inspect one notarized Mac Standard app and create the paid v2 release base."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import plistlib
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any, Dict, NoReturn, Optional, Protocol, Sequence, Tuple

from release_manifest import ReleaseManifestError, _release, hash_artifact, load_json
from release_manifest_v2 import _commercial, _compatibility
from release_source_provenance import (
    ReleaseSourceProvenanceError,
    _ReleaseSourceFixture,
    verify_standard_release_source,
)


IDENTITY_KEYS = {
    "SC_MAC_RELEASE_SHORT_VERSION",
    "SC_MAC_RELEASE_BUILD_VERSION",
    "SC_MAC_STANDARD_APP_NAME",
    "SC_MAC_STANDARD_DISPLAY_NAME",
    "SC_MAC_STANDARD_EXECUTABLE_NAME",
    "SC_MAC_STANDARD_BUNDLE_ID",
}
PORTABLE_VALUE_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._+-]*$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
ROLES = ["sender"]
CAPABILITIES = [
    "authenticated-records",
    "input-return",
    "projection-extend",
    "projection-mirror",
    "projection-primary",
    "tcp-source",
    "udp-video",
]
PRODUCT_MARKERS = ["sc_mac_standard_composition_v1"]


class MacReleaseManifestError(Exception):
    def __init__(self, code: str, detail: str) -> None:
        super().__init__(detail)
        self.code = code
        self.detail = detail


def reject(code: str, detail: str) -> NoReturn:
    raise MacReleaseManifestError(code, detail)


def load_product_identities(path: Path) -> Dict[str, str]:
    if path.is_symlink() or not path.is_file():
        reject("product-identities", "product identity source must be a regular file")
    values: Dict[str, str] = {}
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except (OSError, UnicodeError) as error:
        reject("product-identities", str(error))
    for number, raw in enumerate(lines, start=1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if "$" in line or "`" in line:
            reject("product-identities", "dynamic shell syntax is forbidden")
        try:
            tokens = shlex.split(line, comments=False, posix=True)
        except ValueError:
            reject("product-identities", "invalid quoting at line %d" % number)
        if len(tokens) != 1 or "=" not in tokens[0]:
            reject("product-identities", "expected one assignment at line %d" % number)
        key, value = tokens[0].split("=", 1)
        if key not in IDENTITY_KEYS or key in values or not value:
            reject("product-identities", "unknown, duplicate or empty key at line %d" % number)
        values[key] = value
    if set(values) != IDENTITY_KEYS:
        reject("product-identities", "canonical Standard identity keys are incomplete")
    for key, value in values.items():
        if key != "SC_MAC_STANDARD_DISPLAY_NAME" and not PORTABLE_VALUE_RE.fullmatch(value):
            reject("product-identities", "%s is not portable" % key)
    return values


def _run(command: Sequence[str], code: str) -> subprocess.CompletedProcess[str]:
    try:
        result = subprocess.run(command, check=False, capture_output=True, text=True)
    except OSError as error:
        reject(code, str(error))
    if result.returncode != 0:
        reject(code, "formal Mac verification command failed")
    return result


def _tree_digest(path: Path) -> str:
    try:
        kind, digest = hash_artifact(path)
    except ReleaseManifestError as error:
        reject(error.code, error.detail)
    if kind != "directory":
        reject("app-bundle", "Mac Standard artifact must be a directory tree")
    return digest


class MacArtifactVerifier(Protocol):
    def inspect(
        self, app: Path, source_git_sha: str, *, canonical_name: bool
    ) -> Dict[str, Any]: ...


class OfficialMacArtifactVerifier:
    def __init__(
        self,
        identities: Dict[str, str],
        identity_checker: Path,
        codesign: Path,
        spctl: Path,
        stapler: Path,
        expected_signer_sha256: str,
    ) -> None:
        if not SHA256_RE.fullmatch(expected_signer_sha256):
            reject("signer-pin", "expected signer must be lowercase SHA-256")
        self.identities = identities
        self.identity_checker = identity_checker
        self.codesign = codesign
        self.spctl = spctl
        self.stapler = stapler
        self.expected_signer_sha256 = expected_signer_sha256

    def _signature(self, app: Path) -> str:
        _run((str(self.codesign), "--verify", "--deep", "--strict", str(app)), "codesign")
        details = _run(
            (str(self.codesign), "-d", "--verbose=4", str(app)), "codesign-details"
        )
        combined = details.stdout + details.stderr
        if "Signature=adhoc" in combined or "Authority=Developer ID Application:" not in combined:
            reject("developer-id", "formal Mac app requires a Developer ID Application signature")
        if not re.search(r"^TeamIdentifier=[A-Z0-9]+$", combined, re.MULTILINE):
            reject("developer-id", "formal Mac app is missing its Apple Team identifier")
        if not re.search(r"^CodeDirectory .*flags=.*\(runtime\)", combined, re.MULTILINE):
            reject("developer-id", "formal Mac app requires the hardened runtime")
        if not re.search(r"^Timestamp=.+$", combined, re.MULTILINE):
            reject("developer-id", "formal Mac app requires a secure signing timestamp")
        with tempfile.TemporaryDirectory(prefix="sc-mac-cert-") as temporary:
            prefix = Path(temporary) / "cert"
            _run(
                (
                    str(self.codesign),
                    "-d",
                    "--extract-certificates",
                    str(prefix),
                    str(app),
                ),
                "certificate-extract",
            )
            leaf = Path(str(prefix) + "0")
            if leaf.is_symlink() or not leaf.is_file():
                reject("certificate-extract", "codesign did not emit the leaf certificate")
            fingerprint = hashlib.sha256(leaf.read_bytes()).hexdigest()
        if fingerprint != self.expected_signer_sha256:
            reject("signer-pin", "Mac signing certificate differs from the pinned release signer")
        _run(
            (str(self.spctl), "--assess", "--type", "execute", "--verbose=4", str(app)),
            "gatekeeper",
        )
        _run((str(self.stapler), "validate", str(app)), "notarization")
        return fingerprint

    def inspect(
        self, app: Path, source_git_sha: str, *, canonical_name: bool
    ) -> Dict[str, Any]:
        app = app.absolute()
        if app.is_symlink() or not app.is_dir():
            reject("app-bundle", "Mac Standard app must be a non-symlink directory")
        expected_name = self.identities["SC_MAC_STANDARD_APP_NAME"] + ".app"
        if canonical_name and app.name != expected_name:
            reject("app-identity", "source app must use the canonical Standard name")
        plist_path = app / "Contents" / "Info.plist"
        if plist_path.is_symlink() or not plist_path.is_file():
            reject("app-identity", "Mac Standard Info.plist is missing or linked")
        try:
            with plist_path.open("rb") as source:
                info = plistlib.load(source)
        except (OSError, plistlib.InvalidFileException) as error:
            reject("app-identity", str(error))
        expected = {
            "CFBundleName": self.identities["SC_MAC_STANDARD_APP_NAME"],
            "CFBundleDisplayName": self.identities["SC_MAC_STANDARD_DISPLAY_NAME"],
            "CFBundleExecutable": self.identities["SC_MAC_STANDARD_EXECUTABLE_NAME"],
            "CFBundleIdentifier": self.identities["SC_MAC_STANDARD_BUNDLE_ID"],
            "CFBundleShortVersionString": self.identities["SC_MAC_RELEASE_SHORT_VERSION"],
            "CFBundleVersion": self.identities["SC_MAC_RELEASE_BUILD_VERSION"],
            "SuperconnectEdition": "standard",
            "SuperconnectReleaseRoles": ROLES,
            "SuperconnectReleaseCapabilities": CAPABILITIES,
            "SuperconnectReleasePrivateMarkers": [],
            "SuperconnectBuildGitCommit": source_git_sha,
            "SuperconnectBuildGitDirty": False,
        }
        if not isinstance(info, dict) or any(info.get(key) != value for key, value in expected.items()):
            reject("app-metadata", "Mac Standard plist differs from the release contract")
        executable = app / "Contents" / "MacOS" / expected["CFBundleExecutable"]
        if executable.is_symlink() or not executable.is_file() or not os.access(executable, os.X_OK):
            reject("app-executable", "Mac Standard executable is missing or linked")
        digest_before = _tree_digest(app)
        _run(
            (
                str(self.identity_checker),
                "--single" if canonical_name else "--single-bound",
                str(app),
                "standard",
            ),
            "identity-checker",
        )
        signer = self._signature(app)
        if _tree_digest(app) != digest_before:
            reject("artifact-changed", "Mac app changed during final inspection")
        return {
            "sha256": digest_before,
            "bundleId": expected["CFBundleIdentifier"],
            "version": expected["CFBundleShortVersionString"],
            "build": expected["CFBundleVersion"],
            "signerSha256": signer,
        }


def _load_empty_base(path: Path) -> Dict[str, Any]:
    document = load_json(path, missing_code="base-draft-missing")
    if not isinstance(document, dict) or set(document) != {
        "release", "commercial", "compatibility", "artifacts"
    }:
        reject("base-draft", "v2 base keys must be exactly artifacts,commercial,compatibility,release")
    release = _release(document["release"])
    commercial = _commercial(document["commercial"])
    compatibility = _compatibility(document["compatibility"])
    if document["artifacts"] != []:
        reject("base-contains-platform", "Mac binding starts from an empty artifact set")
    return {
        "release": release,
        "commercial": commercial,
        "compatibility": compatibility,
        "artifacts": [],
    }


def _copy_content_addressed(source: Path, parent: Path, digest: str) -> Tuple[Path, bool]:
    relative = Path("artifacts/macos") / ("superconnect-standard-%s.app" % digest)
    destination = parent / relative
    destination.parent.mkdir(parents=True, exist_ok=True)
    if destination.exists() or destination.is_symlink():
        if _tree_digest(destination) != digest:
            reject("bound-artifact", "existing Mac content-addressed app differs")
        return relative, False
    temporary = Path(tempfile.mkdtemp(prefix=".superconnect-standard.", dir=destination.parent))
    try:
        temporary.rmdir()
        shutil.copytree(source, temporary, symlinks=False)
        if _tree_digest(temporary) != digest:
            reject("bound-artifact", "copied Mac app differs from inspected bytes")
        try:
            os.rename(temporary, destination)
        except FileExistsError:
            if _tree_digest(destination) != digest:
                reject("bound-artifact", "concurrent Mac content-addressed app differs")
            shutil.rmtree(temporary)
            return relative, False
        return relative, True
    except Exception:
        if temporary.exists():
            shutil.rmtree(temporary)
        raise


def bind_mac_release_base(
    base_path: Path,
    standard_app: Path,
    output_path: Path,
    verifier: MacArtifactVerifier,
    *,
    _source_fixture: Optional[_ReleaseSourceFixture] = None,
) -> Tuple[Dict[str, Any], str]:
    base_path = base_path.resolve()
    output_path = output_path.absolute()
    if output_path.parent.resolve() != base_path.parent or output_path.exists() or output_path.is_symlink():
        reject("output-path", "output must be a new file beside the empty v2 base")
    repository_root = Path(__file__).resolve().parent.parent
    source_sha = verify_standard_release_source(
        base_path,
        "macos",
        repository_root,
        require_mac_companion=False,
        _fixture=_source_fixture,
    )
    base = _load_empty_base(base_path)
    identity = verifier.inspect(standard_app, source_sha, canonical_name=True)
    release = base["release"]
    if identity["version"] != release["version"] or identity["build"] != release["build"]:
        reject("version-build-mismatch", "Mac app version/build differs from the release draft")
    relative: Optional[Path] = None
    created = False
    temporary = ""
    try:
        relative, created = _copy_content_addressed(
            standard_app.absolute(), output_path.parent, identity["sha256"]
        )
        bound = output_path.parent / relative
        rebound = verifier.inspect(bound, source_sha, canonical_name=False)
        if rebound != identity:
            reject("bound-artifact", "bound Mac app identity changed")
        base["artifacts"] = [{
            "name": "mac-standard",
            "file": relative.as_posix(),
            "platform": "macos",
            "roles": ROLES,
            "edition": "standard",
            "bundleId": identity["bundleId"],
            "version": identity["version"],
            "build": identity["build"],
            "capabilities": CAPABILITIES,
            "productMarkers": PRODUCT_MARKERS,
            "signing": {
                "scheme": "codesign",
                "certificateSha256": identity["signerSha256"],
                "verified": True,
            },
        }]
        verify_standard_release_source(
            base_path,
            "macos",
            repository_root,
            require_mac_companion=False,
            _fixture=_source_fixture,
        )
        encoded = (json.dumps(base, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode()
        with tempfile.NamedTemporaryFile(
            mode="wb", dir=output_path.parent, prefix=".mac-standard-v2.", delete=False
        ) as candidate:
            temporary = candidate.name
            candidate.write(encoded)
            candidate.flush()
            os.fsync(candidate.fileno())
        try:
            os.link(temporary, output_path)
        except FileExistsError:
            reject("output-path", "release base appeared during publication")
        Path(temporary).unlink()
        temporary = ""
        return base, "mac-standard-release-base-created sha256=%s" % identity["sha256"]
    except Exception:
        if created and relative is not None:
            shutil.rmtree(output_path.parent / relative, ignore_errors=True)
        raise
    finally:
        if temporary and Path(temporary).exists():
            Path(temporary).unlink()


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
    root = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--base-draft", required=True, type=Path)
    parser.add_argument("--standard-app", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--expected-signer-sha256", required=True)
    parser.add_argument("--identity-checker", type=Path, default=root / "tools/check-mac-release-identities.sh")
    parser.add_argument("--product-identities", type=Path, default=root / "mac/app/product-identities.conf")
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
    temporary_wrapper: Optional[Path] = None
    try:
        identities = load_product_identities(args.product_identities)
        stapler = args.stapler
        if stapler.name == "xcrun":
            directory = Path(tempfile.mkdtemp(prefix="sc-stapler-wrapper-"))
            temporary_wrapper = directory / "stapler"
            temporary_wrapper.write_text(
                "#!/bin/sh\nexec /usr/bin/xcrun stapler \"$@\"\n", encoding="utf-8"
            )
            temporary_wrapper.chmod(0o755)
            stapler = temporary_wrapper
        manifest, output = bind_mac_release_base(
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
        if isinstance(error, (MacReleaseManifestError, ReleaseSourceProvenanceError)):
            code, detail = error.code, error.detail
        elif isinstance(error, ReleaseManifestError):
            code, detail = error.code, "%s: %s" % (error.path, error.detail)
        else:
            code, detail = "io", str(error)
        print("mac-release-manifest-v2-invalid code=%s detail=%s" % (code, detail), file=sys.stderr)
        return 1
    finally:
        if temporary_wrapper is not None:
            shutil.rmtree(temporary_wrapper.parent, ignore_errors=True)
    print(output)
    print("mac-release-manifest-v2-valid artifacts=%d output=%s" % (len(manifest["artifacts"]), args.output))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
