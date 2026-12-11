#!/usr/bin/env python3
# Toolchain authority: release/TOOLCHAINS.lock.json
"""Create and verify the Windows-native signed MSIX inspection receipt."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sys
from pathlib import Path
from typing import Any, Optional, Sequence

from release_core_abi import ReleaseCoreAbiError, expected_core_abis


CONTRACT = {"name": "superconnect.windows-release-inspection", "version": 1}
PROBE_CONTRACT = {"name": "superconnect.core-abi-behavior-probe", "version": 1}
SHA256 = re.compile(r"^[0-9a-f]{64}$")
SHA1 = re.compile(r"^[0-9a-f]{40}([0-9a-f]{24})?$")
THUMBPRINT = re.compile(r"^[0-9a-f]{40}$")
IDENTITY = re.compile(r"^[0-9a-f]{16}$")
VERSION = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+$")
BUILD = re.compile(r"^[1-9][0-9]*$")
PACKAGE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9.-]{2,49}$")
ARCH_TARGET = {"x64": "x86_64-pc-windows-msvc", "arm64": "aarch64-pc-windows-msvc"}
MAX_FILE = 2 * 1024 * 1024 * 1024
MAX_JSON = 4 * 1024 * 1024


class WindowsReleaseReceiptError(ValueError):
    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


def reject(code: str) -> None:
    raise WindowsReleaseReceiptError(code)


def _read_json(path: Path, code: str) -> tuple[dict[str, Any], bytes]:
    if path.is_symlink() or not path.is_file() or path.stat().st_size > MAX_JSON:
        reject(code)
    raw = path.read_bytes()

    def unique(pairs):
        value = {}
        for key, item in pairs:
            if key in value:
                reject(code + "-duplicate-key")
            value[key] = item
        return value

    try:
        value = json.loads(raw.decode("utf-8"), object_pairs_hook=unique)
    except (UnicodeError, json.JSONDecodeError):
        reject(code)
    if not isinstance(value, dict):
        reject(code)
    return value, raw


def _file(path: Path, code: str) -> tuple[str, int]:
    if path.is_symlink() or not path.is_file():
        reject(code)
    before = path.stat()
    if before.st_size < 1 or before.st_size > MAX_FILE:
        reject(code)
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    after = path.stat()
    if (
        before.st_dev,
        before.st_ino,
        before.st_size,
        before.st_mtime_ns,
    ) != (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns):
        reject(code + "-mutated")
    return digest.hexdigest(), before.st_size


def _text(value: Any, code: str) -> str:
    if not isinstance(value, str) or not value or value != value.strip():
        reject(code)
    return value


def _exact(value: Any, keys: set[str], code: str) -> dict[str, Any]:
    if not isinstance(value, dict) or set(value) != keys:
        reject(code)
    return value


def _core_observation(path: Path, architecture: str) -> tuple[str, str]:
    value, raw = _read_json(path, "core-observation")
    contract = _exact(value.get("contract"), {"name", "version"}, "core-contract")
    observations = value.get("observations")
    if contract != PROBE_CONTRACT or not isinstance(observations, dict):
        reject("core-contract")
    identity = observations.get("abiIdentity")
    if observations.get("abiVersion") != 1 or not isinstance(identity, str) \
            or not IDENTITY.fullmatch(identity):
        reject("core-identity")
    try:
        expected = expected_core_abis("windows")[ARCH_TARGET[architecture]]
    except (KeyError, ReleaseCoreAbiError):
        reject("core-authority")
    if identity != expected:
        reject("core-identity")
    return identity, hashlib.sha256(raw).hexdigest()


def create(
    *,
    source_sha: str,
    msix: Path,
    artifact_name: str,
    executable: Path,
    package_name: str,
    publisher: str,
    version: str,
    build: str,
    architecture: str,
    certificate_sha256: str,
    certificate_thumbprint: str,
    timestamped: bool,
    core_observation: Path,
    output: Path,
) -> dict[str, Any]:
    if not SHA1.fullmatch(source_sha) or architecture not in ARCH_TARGET:
        reject("source-or-architecture")
    if not PACKAGE.fullmatch(package_name) or not publisher.strip() or publisher != publisher.strip():
        reject("package-identity")
    if not VERSION.fullmatch(version) or not BUILD.fullmatch(build):
        reject("version-build")
    if not SHA256.fullmatch(certificate_sha256) or not THUMBPRINT.fullmatch(certificate_thumbprint):
        reject("signer")
    if not isinstance(timestamped, bool):
        reject("timestamp")
    if Path(artifact_name).name != artifact_name or not artifact_name.endswith(".msix"):
        reject("artifact-name")
    artifact_sha, artifact_size = _file(msix, "msix")
    executable_sha, executable_size = _file(executable, "executable")
    abi_identity, observation_sha = _core_observation(core_observation, architecture)
    document = {
        "contract": dict(CONTRACT),
        "sourceGitSha": source_sha,
        "artifact": {
            "file": artifact_name,
            "sha256": artifact_sha,
            "sizeBytes": artifact_size,
            "packageName": package_name,
            "publisher": publisher,
            "version": version,
            "build": build,
            "msixVersion": "%s.%s" % (version, build),
            "architecture": architecture,
        },
        "executable": {
            "file": "superconnect.exe",
            "sha256": executable_sha,
            "sizeBytes": executable_size,
        },
        "signing": {
            "scheme": "authenticode",
            "certificateSha256": certificate_sha256,
            "certificateThumbprintSha1": certificate_thumbprint,
            "valid": True,
            "timestamped": timestamped,
        },
        "core": {
            "target": ARCH_TARGET[architecture],
            "variant": "full",
            "abiIdentity": abi_identity,
            "observationSha256": observation_sha,
            "observationVerified": True,
        },
        "checks": {
            "peProductGate": True,
            "msixSignature": True,
            "unpackedExecutableMatch": True,
            "storeIdentity": True,
        },
    }
    raw = (json.dumps(document, sort_keys=True, separators=(",", ":")) + "\n").encode()
    if output.exists() or output.is_symlink() or output.parent.is_symlink():
        reject("output-exists")
    output.parent.mkdir(parents=True, exist_ok=True)
    descriptor = os.open(output, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        os.write(descriptor, raw)
        os.fsync(descriptor)
    finally:
        os.close(descriptor)
    return document


def verify(
    receipt: Path,
    msix: Path,
    *,
    source_sha: str,
    certificate_sha256: str,
    require_timestamp: bool,
    artifact_name: Optional[str] = None,
) -> dict[str, Any]:
    value, raw = _read_json(receipt, "receipt")
    canonical = (json.dumps(value, sort_keys=True, separators=(",", ":")) + "\n").encode()
    if raw != canonical:
        reject("receipt-canonical")
    keys = {"contract", "sourceGitSha", "artifact", "executable", "signing", "core", "checks"}
    _exact(value, keys, "receipt-fields")
    if value["contract"] != CONTRACT or value["sourceGitSha"] != source_sha:
        reject("receipt-binding")
    artifact = _exact(
        value["artifact"],
        {"file", "sha256", "sizeBytes", "packageName", "publisher", "version", "build", "msixVersion", "architecture"},
        "artifact-fields",
    )
    signing = _exact(
        value["signing"],
        {"scheme", "certificateSha256", "certificateThumbprintSha1", "valid", "timestamped"},
        "signing-fields",
    )
    core = _exact(
        value["core"], {"target", "variant", "abiIdentity", "observationSha256", "observationVerified"},
        "core-fields",
    )
    checks = _exact(
        value["checks"], {"peProductGate", "msixSignature", "unpackedExecutableMatch", "storeIdentity"},
        "check-fields",
    )
    executable = _exact(
        value["executable"], {"file", "sha256", "sizeBytes"}, "executable-fields"
    )
    digest, size = _file(msix, "msix")
    if (
        artifact["sha256"] != digest
        or artifact["sizeBytes"] != size
        or artifact["file"] != (msix.name if artifact_name is None else artifact_name)
        or not PACKAGE.fullmatch(str(artifact["packageName"]))
        or not isinstance(artifact["publisher"], str)
        or not artifact["publisher"].strip()
        or artifact["publisher"] != artifact["publisher"].strip()
        or not VERSION.fullmatch(str(artifact["version"]))
        or not BUILD.fullmatch(str(artifact["build"]))
        or artifact["msixVersion"] != "%s.%s" % (artifact["version"], artifact["build"])
        or artifact["architecture"] not in ARCH_TARGET
        or executable["file"] != "superconnect.exe"
        or not SHA256.fullmatch(str(executable["sha256"]))
        or not isinstance(executable["sizeBytes"], int)
        or isinstance(executable["sizeBytes"], bool)
        or executable["sizeBytes"] < 1
        or signing["scheme"] != "authenticode"
        or signing["certificateSha256"] != certificate_sha256
        or not THUMBPRINT.fullmatch(str(signing["certificateThumbprintSha1"]))
        or signing["valid"] is not True
        or (require_timestamp and signing["timestamped"] is not True)
        or core["variant"] != "full"
        or core["observationVerified"] is not True
        or not IDENTITY.fullmatch(str(core["abiIdentity"]))
        or not SHA256.fullmatch(str(core["observationSha256"]))
        or any(item is not True for item in checks.values())
    ):
        reject("receipt-binding")
    expected_target = ARCH_TARGET.get(artifact["architecture"])
    try:
        expected_identity = expected_core_abis("windows")[expected_target]
    except (KeyError, ReleaseCoreAbiError):
        reject("core-authority")
    if core["target"] != expected_target or core["abiIdentity"] != expected_identity:
        reject("core-identity")
    return value


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    create_parser = commands.add_parser("create")
    for name in (
        "source-sha", "msix", "artifact-name", "executable", "package-name", "publisher",
        "version", "build", "architecture", "certificate-sha256", "certificate-thumbprint",
        "core-observation", "output",
    ):
        create_parser.add_argument("--" + name, required=True)
    create_parser.add_argument("--timestamped", choices=("true", "false"), required=True)
    verify_parser = commands.add_parser("verify")
    verify_parser.add_argument("--receipt", required=True)
    verify_parser.add_argument("--msix", required=True)
    verify_parser.add_argument("--source-sha", required=True)
    verify_parser.add_argument("--certificate-sha256", required=True)
    verify_parser.add_argument("--require-timestamp", action="store_true")
    return parser.parse_args(argv)


def main(argv: Sequence[str]) -> int:
    args = parse_args(argv)
    try:
        if args.command == "create":
            document = create(
                source_sha=args.source_sha,
                msix=Path(args.msix),
                artifact_name=args.artifact_name,
                executable=Path(args.executable),
                package_name=args.package_name,
                publisher=args.publisher,
                version=args.version,
                build=args.build,
                architecture=args.architecture,
                certificate_sha256=args.certificate_sha256,
                certificate_thumbprint=args.certificate_thumbprint.lower(),
                timestamped=args.timestamped == "true",
                core_observation=Path(args.core_observation),
                output=Path(args.output),
            )
        else:
            document = verify(
                Path(args.receipt),
                Path(args.msix),
                source_sha=args.source_sha,
                certificate_sha256=args.certificate_sha256,
                require_timestamp=args.require_timestamp,
            )
    except (OSError, WindowsReleaseReceiptError) as error:
        print("windows-release-receipt-invalid:%s" % getattr(error, "code", "io"), file=sys.stderr)
        return 1
    print("windows-release-receipt-valid sha256=%s" % hashlib.sha256(
        (json.dumps(document, sort_keys=True, separators=(",", ":")) + "\n").encode()
    ).hexdigest())
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
