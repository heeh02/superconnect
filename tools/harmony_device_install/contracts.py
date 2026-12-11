"""Strict input and privacy contracts for Harmony debug-device installation."""

from __future__ import annotations

import hashlib
import json
import os
import re
import stat
import subprocess
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from typing import Any, NoReturn, Protocol, Sequence


BUNDLE_ID = "com.superconnect.pad"
VERSION_NAME = "1.0.0"
VERSION_CODE = 1_000_004
BUILD_VERSION = "2"
ENTRY_ABILITY = "EntryAbility"
PORT = 8888
CLASSIFICATION = [
    "DEBUG_SIDELOAD_ONLY", "NOT_STORE_EVIDENCE", "NOT_CASTING_EVIDENCE",
]
SOURCE_SHA = re.compile(r"^[0-9a-f]{40}$")
SHA256 = re.compile(r"^[0-9a-f]{64}$")
TARGET = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:%+\-\[\]]{0,255}$")
MAX_RECEIPT_BYTES = 2 * 1024 * 1024
MAX_LOG_BYTES = 32 * 1024 * 1024
MAX_HAP_BYTES = 512 * 1024 * 1024


class InstallError(Exception):
    """Stable error code which never embeds HDC output or a device identifier."""


def reject(code: str) -> NoReturn:
    raise InstallError(code)


@dataclass(frozen=True)
class InstallRequest:
    build_receipt: Path
    target: str
    output_dir: Path
    deveco: Path
    allow_downgrade: bool = False


class ArtifactVerifier(Protocol):
    def verify(self, hap: Path, build: dict[str, object]) -> dict[str, object]:
        ...


@dataclass(frozen=True)
class InstallDependencies:
    artifact_verifier: ArtifactVerifier | None = None
    hdc_path: Path | None = None


@dataclass(frozen=True)
class BuildEvidence:
    path: Path
    raw: bytes
    document: dict[str, object]
    artifact: Path
    log: Path


def canonical(value: Any) -> bytes:
    try:
        encoded = json.dumps(
            value, ensure_ascii=True, allow_nan=False, sort_keys=True,
            separators=(",", ":"),
        )
    except (TypeError, ValueError):
        reject("receipt-json")
    return (encoded + "\n").encode("utf-8")


def hash_file(path: Path, *, maximum: int, code: str) -> str:
    try:
        status = path.lstat()
    except OSError:
        reject(code)
    if (
        path.is_symlink() or not stat.S_ISREG(status.st_mode)
        or status.st_size < 1 or status.st_size > maximum
    ):
        reject(code)
    digest = hashlib.sha256()
    try:
        with path.open("rb") as source:
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(chunk)
    except OSError:
        reject(code)
    return digest.hexdigest()


def regular_tool(path: Path, code: str) -> None:
    try:
        status = path.lstat()
    except OSError:
        reject(code)
    if (
        path.is_symlink() or not stat.S_ISREG(status.st_mode)
        or status.st_size < 1 or not os.access(path, os.X_OK)
    ):
        reject(code)


def _strict_document(raw: bytes) -> dict[str, object]:
    def unique(pairs: Sequence[tuple[str, Any]]) -> dict[str, Any]:
        result: dict[str, Any] = {}
        for key, value in pairs:
            if key in result:
                reject("build-receipt-json")
            result[key] = value
        return result

    try:
        value = json.loads(raw.decode("utf-8"), object_pairs_hook=unique)
    except (UnicodeError, json.JSONDecodeError):
        reject("build-receipt-json")
    if not isinstance(value, dict):
        reject("build-receipt-json")
    return value


def _object(value: Any, fields: Sequence[str], code: str) -> dict[str, Any]:
    if not isinstance(value, dict) or set(value) != set(fields):
        reject(code)
    return value


def _digest(value: Any, code: str) -> str:
    if not isinstance(value, str) or not SHA256.fullmatch(value):
        reject(code)
    return value


def _positive(value: Any, code: str) -> int:
    if type(value) is not int or value < 1:
        reject(code)
    return value


def _git(repo: Path, *arguments: str, binary: bool = False) -> str | bytes:
    try:
        result = subprocess.run(
            ["/usr/bin/git", "-C", str(repo), *arguments], check=False,
            capture_output=True, timeout=30,
            env={"HOME": "/tmp", "LANG": "C", "LC_ALL": "C",
                 "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"},
        )
    except (OSError, subprocess.TimeoutExpired):
        reject("source-git")
    if result.returncode != 0:
        reject("source-git")
    if binary:
        return result.stdout
    try:
        return result.stdout.decode("utf-8", "strict").rstrip("\r\n")
    except UnicodeError:
        reject("source-git")


def _validate_source(repo: Path, source: dict[str, Any], tools: dict[str, Any]) -> None:
    git_sha, git_tree = source.get("gitSha"), source.get("gitTree")
    if (
        not isinstance(git_sha, str) or not SOURCE_SHA.fullmatch(git_sha)
        or not isinstance(git_tree, str) or not SOURCE_SHA.fullmatch(git_tree)
        or source.get("dirty") is not False
        or source.get("checkout") != "DETACHED_EXACT_SHA"
    ):
        reject("build-source")
    if _git(repo, "rev-parse", "--verify", git_sha + "^{commit}") != git_sha:
        reject("build-source")
    if _git(repo, "rev-parse", git_sha + "^{tree}") != git_tree:
        reject("build-source")
    builder = _git(
        repo, "show", git_sha + ":tools/build-harmony-device-debug.py", binary=True
    )
    assert isinstance(builder, bytes)
    if hashlib.sha256(builder).hexdigest() != tools["builderSha256"]:
        reject("build-source-builder")


def _validate_product(value: Any) -> dict[str, Any]:
    product = _object(
        value,
        ("edition", "bundleId", "version", "build", "versionCode", "buildMode",
         "moduleDebug", "module", "deviceTypes", "roles", "productMarkers"),
        "build-product",
    )
    expected = {
        "edition": "standard", "bundleId": BUNDLE_ID, "version": VERSION_NAME,
        "build": BUILD_VERSION, "versionCode": str(VERSION_CODE),
        "buildMode": "debug", "moduleDebug": True, "module": "entry",
        "deviceTypes": ["phone", "tablet"], "roles": ["receiver", "sender"],
        "productMarkers": ["sc_harmony_standard_composition_v1"],
    }
    if product != expected:
        reject("build-product")
    return product


def _validate_dependencies(value: Any) -> None:
    item = _object(
        value,
        ("source", "treeSha256", "fileCount", "entryCount", "rootLockSha256",
         "entryLockSha256", "status"),
        "build-dependencies",
    )
    if item["source"] != "LOCAL_CANONICAL_CACHE_COPY" or item["status"] != "STAGED_AND_LOCK_BOUND":
        reject("build-dependencies")
    for field in ("treeSha256", "rootLockSha256", "entryLockSha256"):
        _digest(item[field], "build-dependencies")
    _positive(item["fileCount"], "build-dependencies")
    _positive(item["entryCount"], "build-dependencies")


def _validate_core(value: Any, source_sha: str) -> None:
    core = _object(
        value,
        ("archiveSha256", "abiManifestSha256", "receiptSha256", "receiptStatus",
         "sourceGitSha", "target", "profile", "variant"),
        "build-core",
    )
    for field in ("archiveSha256", "abiManifestSha256", "receiptSha256"):
        _digest(core[field], "build-core")
    if core != {
        **{field: core[field] for field in ("archiveSha256", "abiManifestSha256", "receiptSha256")},
        "receiptStatus": "VERIFIED", "sourceGitSha": source_sha,
        "target": "aarch64-unknown-linux-ohos", "profile": "ffi-release",
        "variant": "full",
    }:
        reject("build-core")


def _validate_signing(value: Any) -> dict[str, Any]:
    signing = _object(
        value,
        ("scheme", "certificateSha256", "profileSha256", "profileStatus",
         "artifactStatus"),
        "build-signing",
    )
    _digest(signing["certificateSha256"], "build-signing")
    _digest(signing["profileSha256"], "build-signing")
    if (
        signing["scheme"] != "HarmonyOS-debug"
        or signing["profileStatus"] != "OFFICIAL_VERIFY_PROFILE_PASS"
        or signing["artifactStatus"] != "OFFICIAL_VERIFY_APP_PASS"
    ):
        reject("build-signing")
    return signing


def _validate_tools(value: Any) -> dict[str, Any]:
    tools = _object(
        value,
        ("builderSha256", "hvigorSha256", "nodeSha256", "javaSha256",
         "provisionVerifierSha256", "hapVerifierSha256", "llvmNmSha256",
         "commercialLlvmNmSha256"),
        "build-tools",
    )
    for digest in tools.values():
        _digest(digest, "build-tools")
    return tools


def _validate_commercial(
    repo: Path,
    value: Any,
    source: dict[str, Any],
    tools: dict[str, Any],
) -> None:
    commercial = _object(
        value,
        ("archiveFile", "archiveSha256", "archiveSize", "coreSymbolLeak", "inputs",
         "profile", "receiptStatus", "sourceGitSha", "sourceGitTree",
         "symbolToolSha256", "target", "verifySymbol"),
        "build-commercial",
    )
    inputs = _object(
        commercial["inputs"],
        ("buildScriptSha256", "cargoLockSha256", "cargoManifestSha256",
         "publicHeaderSha256", "rustToolchainSha256"),
        "build-commercial-inputs",
    )
    for field in ("archiveSha256", "symbolToolSha256"):
        _digest(commercial[field], "build-commercial")
    for value_digest in inputs.values():
        _digest(value_digest, "build-commercial-inputs")
    _positive(commercial["archiveSize"], "build-commercial")
    if (
        commercial["archiveFile"] != "libsuperconnect_commercial.a"
        or commercial["coreSymbolLeak"] is not False
        or commercial["profile"] != "ffi-release"
        or commercial["receiptStatus"] != "VERIFIED"
        or commercial["sourceGitSha"] != source["gitSha"]
        or commercial["sourceGitTree"] != source["gitTree"]
        or commercial["target"] != "aarch64-unknown-linux-ohos"
        or commercial["verifySymbol"] != "sc_commercial_grant_verify_v1"
        or commercial["symbolToolSha256"] != tools["commercialLlvmNmSha256"]
    ):
        reject("build-commercial")
    input_paths = {
        "buildScriptSha256": "tools/build-commercial-ffi.sh",
        "cargoLockSha256": "commercial/rust/Cargo.lock",
        "cargoManifestSha256": "commercial/rust/Cargo.toml",
        "publicHeaderSha256": "commercial/include/superconnect_commercial.h",
        "rustToolchainSha256": "rust-toolchain.toml",
    }
    for field, relative in input_paths.items():
        raw = _git(repo, "show", source["gitSha"] + ":" + relative, binary=True)
        assert isinstance(raw, bytes)
        if hashlib.sha256(raw).hexdigest() != inputs[field]:
            reject("build-commercial-inputs")


def _validate_log(directory: Path, value: Any) -> Path:
    log_info = _object(value, ("file", "sha256", "privacy"), "build-log")
    if (
        log_info["file"] != "build.raw.log"
        or log_info["privacy"] != "PRIVATE_VALUES_AND_PATHS_REDACTED"
    ):
        reject("build-log")
    _digest(log_info["sha256"], "build-log")
    log = directory / "build.raw.log"
    if hash_file(log, maximum=MAX_LOG_BYTES, code="build-log-file") != log_info["sha256"]:
        reject("build-log-hash")
    try:
        raw = log.read_bytes()
    except OSError:
        reject("build-log-file")
    for marker in (
        b"official-profile=OFFICIAL_VERIFY_PROFILE_PASS",
        b"official-hap=OFFICIAL_VERIFY_APP_PASS",
        b"composition=STANDARD_CORE_ABI_PASS",
    ):
        if raw.count(marker) != 1:
            reject("build-log-markers")
    lowered = raw.lower()
    for token in (
        b"storepassword", b"keypassword", b"certpath", b"storefile",
        b"device-ids", b"deviceids", b"debug-info", b"developer-id",
    ):
        if token in lowered:
            reject("build-log-private-material")
    return log


def load_build_evidence(repo: Path, path: Path) -> BuildEvidence:
    if not path.is_absolute() or path.name != "build-receipt-v1.json":
        reject("build-receipt-path")
    digest = hash_file(path, maximum=MAX_RECEIPT_BYTES, code="build-receipt-file")
    try:
        raw = path.read_bytes()
    except OSError:
        reject("build-receipt-file")
    document = _strict_document(raw)
    if raw != canonical(document):
        reject("build-receipt-canonical")
    _object(
        document,
        ("contract", "classification", "source", "product", "dependencies", "core",
         "commercial", "signing", "artifact", "tools", "log", "createdAtUtc"),
        "build-receipt-fields",
    )
    if document["contract"] != {
        "name": "superconnect.harmony-device-debug-build-receipt", "version": 1,
    } or document["classification"] != ["DEBUG_SIDELOAD_ONLY", "NOT_STORE_EVIDENCE"]:
        reject("build-receipt-contract")
    source = _object(
        document["source"], ("gitSha", "gitTree", "dirty", "checkout"), "build-source"
    )
    product = _validate_product(document["product"])
    _validate_dependencies(document["dependencies"])
    _validate_core(document["core"], source.get("gitSha", ""))
    _validate_signing(document["signing"])
    tools = _validate_tools(document["tools"])
    _validate_source(repo, source, tools)
    _validate_commercial(repo, document["commercial"], source, tools)
    artifact_info = _object(
        document["artifact"],
        ("file", "sha256", "size", "composition", "hvigorOutputSet"),
        "build-artifact",
    )
    expected_name = "superconnect-standard-debug-" + source["gitSha"][:12] + ".hap"
    if (
        artifact_info["file"] != expected_name
        or artifact_info["composition"] != "STANDARD_CORE_ABI_PASS"
    ):
        reject("build-artifact")
    _digest(artifact_info["sha256"], "build-artifact")
    _positive(artifact_info["size"], "build-artifact")
    output_set = _object(
        artifact_info["hvigorOutputSet"],
        ("signedFile", "signedSha256", "unsignedCompanion"), "build-artifact-set",
    )
    if (
        output_set["signedFile"] != "superconnect-standard.hap"
        or output_set["signedSha256"] != artifact_info["sha256"]
    ):
        reject("build-artifact-set")
    _digest(output_set["signedSha256"], "build-artifact-set")
    unsigned = _object(
        output_set["unsignedCompanion"],
        ("file", "sha256", "size", "status"), "build-artifact-set",
    )
    if unsigned["file"] != "superconnect-standard-unsigned.hap" or unsigned["status"] != "ACCOUNTED_NOT_PUBLISHED":
        reject("build-artifact-set")
    _digest(unsigned["sha256"], "build-artifact-set")
    _positive(unsigned["size"], "build-artifact-set")
    artifact = path.parent / expected_name
    artifact_digest = hash_file(artifact, maximum=MAX_HAP_BYTES, code="build-artifact-file")
    if artifact_digest != artifact_info["sha256"] or artifact.stat().st_size != artifact_info["size"]:
        reject("build-artifact-hash")
    log = _validate_log(path.parent, document["log"])
    if {item.name for item in path.parent.iterdir()} != {path.name, artifact.name, log.name}:
        reject("build-directory-contents")
    timestamp = document["createdAtUtc"]
    try:
        if not isinstance(timestamp, str):
            raise ValueError
        datetime.strptime(timestamp, "%Y-%m-%dT%H:%M:%SZ")
    except ValueError:
        reject("build-created-at")
    assert product["bundleId"] == BUNDLE_ID
    assert hashlib.sha256(raw).hexdigest() == digest
    return BuildEvidence(path=path, raw=raw, document=document, artifact=artifact, log=log)


def target_digest(target: str) -> str:
    if not isinstance(target, str) or not TARGET.fullmatch(target):
        reject("target")
    raw = target.encode("utf-8", "strict")
    return hashlib.sha256(b"superconnect-harmony-target-v1\0" + raw).hexdigest()


__all__ = [
    "ArtifactVerifier", "BUILD_VERSION", "BUNDLE_ID", "BuildEvidence", "CLASSIFICATION",
    "ENTRY_ABILITY", "InstallDependencies", "InstallError", "InstallRequest", "PORT",
    "SHA256", "VERSION_CODE", "VERSION_NAME", "canonical", "hash_file",
    "load_build_evidence", "regular_tool", "reject", "target_digest",
]
