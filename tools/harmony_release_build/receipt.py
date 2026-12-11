"""Independent, read-only verification for a published Harmony release dossier."""

from __future__ import annotations

import hashlib
import json
import os
import re
import stat
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path, PurePosixPath
from typing import Any, NoReturn, Sequence
from harmony_release_build.authority import AUTHORITY_FILES


CONTRACT = {"name": "superconnect.harmony-release-build-receipt", "version": 1}
CLASSIFICATION = ["LOCAL_BOUND", "NOT_CLEAN_ROOM", "NOT_STORE_EVIDENCE"]
TARGET, CORE_PROFILE, CORE_VARIANT = "aarch64-unknown-linux-ohos", "ffi-release", "full"
BUNDLE_ID = "com.superconnect.pad"
RECEIPT_NAME, LOG_NAME = "release-build-receipt-v1.json", "build.sanitized.log"
MAX_RECEIPT_BYTES, MAX_LOG_BYTES = 4 * 1024 * 1024, 16 * 1024 * 1024
MAX_ARTIFACT_BYTES = 8 * 1024 * 1024 * 1024
SHA1, SHA256 = re.compile(r"^[0-9a-f]{40}$"), re.compile(r"^[0-9a-f]{64}$")
UTC_SECONDS = re.compile(r"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")

TOOL_FILE_KEYS = set(
    "bash clang clangxx cmake env file git hap_sign_tool hvigor java jdkModules jdkRelease "
    "lld llvmAr llvmObjdump llvm_nm nativePackage ninja node provision_sign_tool python "
    "rustup tar toolchainPackage xcrun zsh".split()
)
UNBOUND_TOOLS = ["host-kernel", "python-stdlib-and-dynamic-libraries",
                 "os-userland-tools-outside-selected-files",
                 "DevEco-SDK-files-outside-selected-tools"]
IDENTITY_CAPABILITIES = ["authenticated-records", "tcp-receiver", "udp-receiver"]
IDENTITY_MARKERS, IDENTITY_ROLES = ["sc_harmony_standard_composition_v1"], ["receiver"]


class ReceiptVerificationError(Exception):
    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


def reject(code: str) -> NoReturn:
    raise ReceiptVerificationError(code)


@dataclass(frozen=True)
class VerificationSummary:
    source_sha: str
    receipt_sha256: str
    artifact_sha256: str
    artifact_size: int
    log_sha256: str
    log_size: int
    classification: tuple[str, ...]
    assurance: str


@dataclass(frozen=True)
class _OpenedFile:
    descriptor: int
    status: os.stat_result
    name: str

def _exact_object(value: Any, keys: set[str]) -> dict[str, Any]:
    if not isinstance(value, dict) or set(value) != keys: reject("receipt-schema")
    return value


def _hash(value: Any) -> str:
    if not isinstance(value, str) or not SHA256.fullmatch(value): reject("receipt-schema")
    return value

def _positive(value: Any) -> int:
    if isinstance(value, bool) or not isinstance(value, int) or value < 1: reject("receipt-schema")
    return value

def _text(value: Any) -> str:
    if not isinstance(value, str) or not value or value != value.strip(): reject("receipt-schema")
    return value

def _tree(value: Any) -> dict[str, Any]:
    tree = _exact_object(value, {"treeSha256", "fileCount", "entryCount"})
    _hash(tree["treeSha256"])
    files, entries = _positive(tree["fileCount"]), _positive(tree["entryCount"])
    if entries < files: reject("receipt-schema")
    return tree


def _strict_receipt(raw: bytes) -> dict[str, Any]:
    def unique(pairs: Sequence[tuple[str, Any]]) -> dict[str, Any]:
        result: dict[str, Any] = {}
        for key, value in pairs:
            if key in result:
                reject("receipt-json")
            result[key] = value
        return result

    try:
        document = json.loads(
            raw.decode("utf-8"), object_pairs_hook=unique,
            parse_constant=lambda _value: reject("receipt-json"),
        )
    except ReceiptVerificationError:
        raise
    except (UnicodeError, json.JSONDecodeError, ValueError):
        reject("receipt-json")
    if not isinstance(document, dict): reject("receipt-json")
    try:
        canonical = (json.dumps(
            document, ensure_ascii=True, allow_nan=False, sort_keys=True, separators=(",", ":")
        ) + "\n").encode("utf-8")
    except (TypeError, ValueError):
        reject("receipt-json")
    if raw != canonical: reject("receipt-canonical")
    return document


def _authority_path(value: Any) -> str:
    if not isinstance(value, str) or not value or "\\" in value or any(
        ord(character) < 0x20 for character in value
    ):
        reject("receipt-schema")
    path = PurePosixPath(value)
    if path.is_absolute() or path.as_posix() != value or any(
        part in ("", ".", "..") for part in path.parts
    ):
        reject("receipt-schema")
    return value


def _validate_source(value: Any) -> dict[str, Any]:
    source = _exact_object(value, {
        "gitSha", "gitTree", "dirty", "archiveSha256", "sourceManifestSha256",
        "sourceFileCount", "authorityFiles",
    })
    if any(not isinstance(source[name], str) or not SHA1.fullmatch(source[name])
           for name in ("gitSha", "gitTree")):
        reject("receipt-schema")
    if source["dirty"] is not False: reject("receipt-schema")
    for name in ("archiveSha256", "sourceManifestSha256"):
        _hash(source[name])
    count = _positive(source["sourceFileCount"])
    authority = source["authorityFiles"]
    if (not isinstance(authority, dict) or set(authority) != set(AUTHORITY_FILES)
            or len(authority) > count): reject("receipt-schema")
    for name, digest in authority.items():
        _authority_path(name)
        _hash(digest)
    return source


def _validate_dependencies(value: Any) -> None:
    dependencies = _exact_object(value, {
        "root", "entry", "hvigor", "rootLockSha256", "entryLockSha256",
        "cacheLockSha256", "hvigorToolchainLockSha256", "status", "networkIsolation",
    })
    for label in ("root", "entry", "hvigor"):
        pair = _exact_object(dependencies[label], {"sourceTree", "stagedTree"})
        _tree(pair["sourceTree"])
        _tree(pair["stagedTree"])
    for name in ("rootLockSha256", "entryLockSha256", "cacheLockSha256",
                 "hvigorToolchainLockSha256"):
        _hash(dependencies[name])
    if (
        dependencies["status"] != "LOCAL_LOCK_BOUND_NO_SYMLINK_STAGE"
        or dependencies["networkIsolation"] != "NOT_ENFORCED_LOCAL_BOUND"
    ):
        reject("receipt-schema")


def _validate_tools(value: Any) -> None:
    tools = _exact_object(value, {"status", "evidence"})
    if tools["status"] != "LOCAL_HASH_BOUND_EXTERNAL_DEVECO": reject("receipt-schema")
    evidence = _exact_object(
        tools["evidence"], {"files", "trees", "rustToolchain", "scope", "unbound"}
    )
    files = _exact_object(evidence["files"], TOOL_FILE_KEYS)
    for digest in files.values():
        _hash(digest)
    trees = _exact_object(evidence["trees"], {"hvigor", "hvigorOhosPlugin"})
    _tree(trees["hvigor"])
    _tree(trees["hvigorOhosPlugin"])
    rust = _exact_object(evidence["rustToolchain"], {"cargo", "rustc", "rustdoc"})
    for digest in rust.values():
        _hash(digest)
    if (evidence["scope"] != "SELECTED_TRANSITIVE_INPUTS_LOCAL_HASH_BOUND"
            or evidence["unbound"] != UNBOUND_TOOLS):
        reject("receipt-schema")


def _validate_core(value: Any, source: dict[str, Any]) -> None:
    core = _exact_object(value, {
        "archiveSha256", "abiManifestSha256", "receiptSha256", "receiptStatus",
        "sourceGitSha", "target", "profile", "variant", "entryBuildProfileSha256",
    })
    for name in ("archiveSha256", "abiManifestSha256", "receiptSha256",
                 "entryBuildProfileSha256"):
        _hash(core[name])
    if (
        core["receiptStatus"] != "VERIFIED"
        or core["sourceGitSha"] != source["gitSha"]
        or core["target"] != TARGET
        or core["profile"] != CORE_PROFILE
        or core["variant"] != CORE_VARIANT
    ):
        reject("receipt-binding")


def _validate_materials(value: Any) -> dict[str, Any]:
    materials = _exact_object(value, {
        "certificateLeafSha256", "certificateRawSha256", "provisionSha256",
        "provisionSemanticSha256", "pkcs12CertificateLeafSha256", "certificateSize",
        "provisionSize", "status",
    })
    for name in ("certificateLeafSha256", "certificateRawSha256", "provisionSha256",
                 "provisionSemanticSha256", "pkcs12CertificateLeafSha256"):
        _hash(materials[name])
    _positive(materials["certificateSize"])
    _positive(materials["provisionSize"])
    if (
        materials["status"] != "SNAPSHOTTED_AND_MATCHED"
        or materials["certificateLeafSha256"] != materials["pkcs12CertificateLeafSha256"]
    ):
        reject("receipt-binding")
    return materials


def _validate_profile(value: Any, created_at: Any) -> None:
    profile = _exact_object(value, {"preflightEpoch", "completionEpoch", "status"})
    before, completion = _positive(profile["preflightEpoch"]), _positive(profile["completionEpoch"])
    if before > completion or profile["status"] != "VALID_AT_BUILD_COMPLETION":
        reject("receipt-schema")
    if not isinstance(created_at, str) or not UTC_SECONDS.fullmatch(created_at):
        reject("receipt-schema")
    try:
        created_epoch = int(datetime.strptime(created_at, "%Y-%m-%dT%H:%M:%SZ")
                            .replace(tzinfo=timezone.utc).timestamp())
    except ValueError:
        reject("receipt-schema")
    if created_epoch < completion:
        reject("receipt-binding")


def _validate_identity(value: Any) -> dict[str, Any]:
    identity = _exact_object(value, {
        "bundleId", "version", "build", "versionCode", "capabilities", "productMarkers",
        "roles", "sha256", "signerSha256", "embeddedProfileSha256",
        "embeddedProfileSemanticSha256",
    })
    if identity["bundleId"] != BUNDLE_ID: reject("receipt-binding")
    _text(identity["version"])
    _text(identity["build"])
    version_code = _text(identity["versionCode"])
    if not version_code.isdecimal() or version_code.startswith("0"): reject("receipt-schema")
    if (
        identity["capabilities"] != IDENTITY_CAPABILITIES
        or identity["productMarkers"] != IDENTITY_MARKERS
        or identity["roles"] != IDENTITY_ROLES
    ):
        reject("receipt-binding")
    for name in ("sha256", "signerSha256", "embeddedProfileSha256",
                 "embeddedProfileSemanticSha256"):
        _hash(identity[name])
    return identity


def _validate_artifact(value: Any, source: dict[str, Any], materials: dict[str, Any]) -> dict[str, Any]:
    artifact = _exact_object(value, {
        "file", "sha256", "size", "signerSha256", "embeddedProfileSha256",
        "embeddedProfileSemanticSha256", "identity",
    })
    expected_name = "superconnect-standard-%s.app" % source["gitSha"][:12]
    if artifact["file"] != expected_name or Path(artifact["file"]).name != artifact["file"]:
        reject("artifact-name")
    _hash(artifact["sha256"])
    _positive(artifact["size"])
    for name in ("signerSha256", "embeddedProfileSha256",
                 "embeddedProfileSemanticSha256"):
        _hash(artifact[name])
    identity = _validate_identity(artifact["identity"])
    bindings = (
        (artifact["sha256"], identity["sha256"]),
        (artifact["signerSha256"], identity["signerSha256"]),
        (artifact["signerSha256"], materials["certificateLeafSha256"]),
        (artifact["embeddedProfileSha256"], identity["embeddedProfileSha256"]),
        (artifact["embeddedProfileSha256"], materials["provisionSha256"]),
        (artifact["embeddedProfileSemanticSha256"], identity["embeddedProfileSemanticSha256"]),
        (artifact["embeddedProfileSemanticSha256"], materials["provisionSemanticSha256"]),
    )
    if any(left != right for left, right in bindings): reject("receipt-binding")
    return artifact


def _validate_receipt(document: dict[str, Any]) -> tuple[dict[str, Any], dict[str, Any]]:
    receipt = _exact_object(document, {
        "contract", "classification", "source", "dependencies", "tools", "core",
        "materials", "profileValidation", "artifact", "logSha256", "createdAtUtc",
    })
    if receipt["contract"] != CONTRACT or receipt["classification"] != CLASSIFICATION:
        reject("receipt-contract")
    source = _validate_source(receipt["source"])
    _validate_dependencies(receipt["dependencies"])
    _validate_tools(receipt["tools"])
    _validate_core(receipt["core"], source)
    materials = _validate_materials(receipt["materials"])
    _validate_profile(receipt["profileValidation"], receipt["createdAtUtc"])
    artifact = _validate_artifact(receipt["artifact"], source, materials)
    _hash(receipt["logSha256"])
    return source, artifact


def _open_parent(path: Path) -> tuple[int, str]:
    if not path.is_absolute() or path.name in ("", ".", "..") or ".." in path.parts:
        reject("dossier-path")
    descriptor = os.open("/", os.O_RDONLY | getattr(os, "O_DIRECTORY", 0))
    try:
        for component in path.parent.parts[1:]:
            next_descriptor = os.open(
                component,
                os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0),
                dir_fd=descriptor,
            )
            os.close(descriptor)
            descriptor = next_descriptor
        return descriptor, path.name
    except OSError:
        os.close(descriptor)
        reject("dossier-path")


def _open_dossier(path: Path) -> tuple[int, int, os.stat_result, str]:
    parent, name = _open_parent(path)
    descriptor = -1
    try:
        descriptor = os.open(
            name, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0),
            dir_fd=parent,
        )
        status = os.fstat(descriptor)
    except OSError:
        if descriptor >= 0:
            os.close(descriptor)
        os.close(parent)
        reject("dossier-path")
    if (
        not stat.S_ISDIR(status.st_mode) or status.st_uid != os.geteuid()
        or stat.S_IMODE(status.st_mode) & 0o077
    ):
        os.close(descriptor)
        os.close(parent)
        reject("dossier-private")
    return parent, descriptor, status, name


def _open_file(parent: int, name: str, maximum: int) -> _OpenedFile:
    descriptor = -1
    try:
        descriptor = os.open(
            name, os.O_RDONLY | getattr(os, "O_CLOEXEC", 0) | getattr(os, "O_NOFOLLOW", 0),
            dir_fd=parent,
        )
        status = os.fstat(descriptor)
    except OSError:
        if descriptor >= 0:
            os.close(descriptor)
        reject("dossier-file")
    if (not stat.S_ISREG(status.st_mode) or status.st_uid != os.geteuid()
            or stat.S_IMODE(status.st_mode) & 0o077 or status.st_nlink != 1
            or status.st_size < 1 or status.st_size > maximum):
        os.close(descriptor)
        reject("dossier-file")
    return _OpenedFile(descriptor, status, name)


def _same_status(left: os.stat_result, right: os.stat_result) -> bool:
    return all(getattr(left, name) == getattr(right, name) for name in (
        "st_dev", "st_ino", "st_mode", "st_uid", "st_nlink", "st_size", "st_mtime_ns",
        "st_ctime_ns"))


def _read(opened: _OpenedFile) -> bytes:
    try:
        os.lseek(opened.descriptor, 0, os.SEEK_SET)
        chunks, remaining = [], opened.status.st_size
        while remaining:
            raw = os.read(opened.descriptor, min(1024 * 1024, remaining))
            if not raw:
                reject("dossier-file")
            chunks.append(raw)
            remaining -= len(raw)
        after = os.fstat(opened.descriptor)
    except OSError:
        reject("dossier-file")
    if not _same_status(opened.status, after):
        reject("dossier-file-changed")
    return b"".join(chunks)


def _digest(opened: _OpenedFile) -> str:
    digest = hashlib.sha256()
    try:
        os.lseek(opened.descriptor, 0, os.SEEK_SET)
        while True:
            raw = os.read(opened.descriptor, 1024 * 1024)
            if not raw:
                break
            digest.update(raw)
        after = os.fstat(opened.descriptor)
    except OSError:
        reject("dossier-file")
    if not _same_status(opened.status, after):
        reject("dossier-file-changed")
    return digest.hexdigest()


def _validate_log(raw: bytes) -> str:
    try:
        text = raw.decode("utf-8")
    except UnicodeError:
        reject("log-binding")
    lines = text.splitlines()
    if (
        not raw.endswith(b"\n")
        or lines.count("classification=LOCAL_BOUND") != 1
        or lines.count("embedded-profile=HASH_AND_SEMANTIC_BOUND") != 1
        or "storePassword" in text or "keyPassword" in text or "\x00" in text
    ):
        reject("log-binding")
    return hashlib.sha256(raw).hexdigest()

def _name_status(directory: int, opened: _OpenedFile) -> bool:
    try:
        status = os.stat(opened.name, dir_fd=directory, follow_symlinks=False)
    except OSError:
        return False
    return _same_status(opened.status, status)

def verify_release_dossier(
    path: Path, *, expected_receipt_sha256: str | None = None,
) -> VerificationSummary:
    if (expected_receipt_sha256 is not None
            and (not isinstance(expected_receipt_sha256, str)
                 or not SHA256.fullmatch(expected_receipt_sha256))):
        reject("receipt-anchor")
    parent, directory, directory_status, directory_name = _open_dossier(path)
    opened: list[_OpenedFile] = []
    try:
        try:
            names = os.listdir(directory)
        except OSError:
            reject("dossier-files")
        artifact_names = [name for name in names if name.endswith(".app")]
        if (
            len(names) != 3 or len(set(names)) != 3
            or RECEIPT_NAME not in names or LOG_NAME not in names or len(artifact_names) != 1
        ):
            reject("dossier-files")
        receipt_file = _open_file(directory, RECEIPT_NAME, MAX_RECEIPT_BYTES)
        opened.append(receipt_file)
        log_file = _open_file(directory, LOG_NAME, MAX_LOG_BYTES)
        opened.append(log_file)
        artifact_file = _open_file(directory, artifact_names[0], MAX_ARTIFACT_BYTES)
        opened.append(artifact_file)
        receipt_raw, log_raw = _read(receipt_file), _read(log_file)
        receipt_sha = hashlib.sha256(receipt_raw).hexdigest()
        if expected_receipt_sha256 is not None and receipt_sha != expected_receipt_sha256: reject("receipt-anchor")
        document = _strict_receipt(receipt_raw)
        source, artifact = _validate_receipt(document)
        if artifact["file"] != artifact_file.name: reject("artifact-name")
        log_sha = _validate_log(log_raw)
        if log_sha != document["logSha256"]: reject("log-binding")
        artifact_sha = _digest(artifact_file)
        if artifact_sha != artifact["sha256"] or artifact_file.status.st_size != artifact["size"]: reject("artifact-binding")
        try:
            final_names = os.listdir(directory)
            current_directory = os.stat(directory_name, dir_fd=parent, follow_symlinks=False)
        except OSError:
            reject("dossier-file-changed")
        if (
            sorted(final_names) != sorted(names)
            or not _same_status(directory_status, current_directory)
            or any(not _name_status(directory, item) for item in opened)
        ):
            reject("dossier-file-changed")
        return VerificationSummary(
            source_sha=source["gitSha"], receipt_sha256=receipt_sha,
            artifact_sha256=artifact_sha,
            artifact_size=artifact_file.status.st_size, log_sha256=log_sha,
            log_size=log_file.status.st_size, classification=tuple(CLASSIFICATION),
            assurance=("EXTERNAL_RECEIPT_SHA256_BOUND" if expected_receipt_sha256
                       else "INTERNAL_CONSISTENCY"),
        )
    finally:
        for item in opened:
            os.close(item.descriptor)
        os.close(directory)
        os.close(parent)
