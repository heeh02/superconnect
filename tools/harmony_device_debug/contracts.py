"""Contracts and privacy-safe input validation for Harmony device-debug builds."""

from __future__ import annotations

import copy
import hashlib
import json
import os
import re
import stat
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any, NoReturn, Protocol, Sequence

from harmony_product_profile import (
    MAX_PROFILE_BYTES,
    ProductProfileError,
    _strip_comments,
    _strip_trailing_commas,
    _unique_object,
)
from harmony_release_artifact import (
    HarmonyReleaseArtifactError,
    OfficialHapSignVerifier,
)


SOURCE_SHA = re.compile(r"^[0-9a-f]{40}$")
SHA256 = re.compile(r"^[0-9a-f]{64}$")
TARGET = "aarch64-unknown-linux-ohos"
CORE_PROFILE = "ffi-release"
CORE_VARIANT = "full"
BUILD_MODE = "debug"
BUNDLE_ID = "com.superconnect.pad"
CLASSIFICATION = ["DEBUG_SIDELOAD_ONLY", "NOT_STORE_EVIDENCE"]
PRODUCT_MARKER = "sc_harmony_standard_composition_v1"
DEBUG_ROLES = ("receiver", "sender")
DEBUG_CAPABILITIES = (
    "authenticated-records", "tcp-receiver", "udp-receiver",
    "tcp-source", "view-only-source",
)
OUTPUT_HAP_PREFIX = "superconnect-standard-debug-"
MAX_CERTIFICATE_BYTES = 1024 * 1024
PRIVATE_LOG_KEYS = (
    "storePassword", "keyPassword", "certpath", "storeFile", "profile",
    "device-id", "deviceIds", "debug-info", "developer-id",
)
SOURCE_BOUND_HELPERS = (
    "tools/build-harmony-device-debug.py",
    "tools/build-commercial-ffi.sh",
    "tools/with-rust-toolchain.sh",
    "tools/lib/rust-toolchain.sh",
    "rust-toolchain.toml",
    "tools/harmony_device_debug/__init__.py",
    "tools/harmony_device_debug/contracts.py",
    "tools/harmony_device_debug/signing.py",
    "tools/harmony_device_debug/orchestrator.py",
    "tools/harmony_device_debug/prebuilt.py",
    "tools/harmony_device_debug/workspace.py",
    "tools/harmony_product_profile.py",
    "tools/harmony_release_archive.py",
    "tools/harmony_release_artifact.py",
    "tools/harmony_release_metadata.py",
    "tools/harmony_elf_dynamic.py",
    "tools/release_compatibility_abi.py",
)


class DebugBuildError(Exception):
    """One stable error code that cannot disclose private signing material."""


def reject(code: str) -> NoReturn:
    raise DebugBuildError(code)


class ProfileVerifier(Protocol):
    def verify(
        self, profile: Path, expected_bundle: str, expected_certificate_sha256: str
    ) -> dict[str, object]:
        ...


class ArtifactVerifier(Protocol):
    def verify(self, hap: Path, expected_signer_sha256: str) -> dict[str, object]:
        ...


@dataclass(frozen=True)
class BuildRequest:
    source_sha: str
    private_build_profile: Path
    output_dir: Path
    deveco: Path
    hvigor_user_home: Path


@dataclass(frozen=True)
class BuildDependencies:
    profile_verifier: ProfileVerifier | None = None
    artifact_verifier: ArtifactVerifier | None = None
    enforce_source_tool_binding: bool = False


@dataclass(frozen=True)
class ToolPaths:
    hvigor: Path
    node: Path
    java: Path
    provision_sign_tool: Path
    hap_sign_tool: Path
    llvm_nm: Path


@dataclass(frozen=True)
class DebugSigningProfile:
    certificate: Path
    profile: Path
    store: Path
    certificate_sha256: str
    profile_sha256: str
    overlay_bytes: bytes
    redactions: tuple[str, ...]


def hash_file(path: Path) -> str:
    try:
        status = path.lstat()
    except OSError:
        reject("file-missing")
    if path.is_symlink() or not stat.S_ISREG(status.st_mode) or status.st_size < 1:
        reject("file-not-regular")
    digest = hashlib.sha256()
    try:
        with path.open("rb") as source:
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(chunk)
    except OSError:
        reject("file-read-failed")
    return digest.hexdigest()


def canonical(value: Any) -> bytes:
    try:
        encoded = json.dumps(
            value,
            ensure_ascii=True,
            allow_nan=False,
            sort_keys=True,
            separators=(",", ":"),
        )
    except (TypeError, ValueError):
        reject("receipt-json")
    return (encoded + "\n").encode("utf-8")


def strict_json_bytes(raw: bytes, code: str) -> dict[str, Any]:
    def unique(pairs: Sequence[tuple[str, Any]]) -> dict[str, Any]:
        result: dict[str, Any] = {}
        for key, value in pairs:
            if key in result:
                reject(code)
            result[key] = value
        return result

    try:
        parsed = json.loads(raw.decode("utf-8"), object_pairs_hook=unique)
    except (UnicodeError, json.JSONDecodeError):
        reject(code)
    if not isinstance(parsed, dict):
        reject(code)
    return parsed


def load_json5(path: Path, *, private: bool, code: str) -> dict[str, Any]:
    try:
        status = path.lstat()
    except OSError:
        reject(code)
    if path.is_symlink() or not stat.S_ISREG(status.st_mode):
        reject(code)
    if status.st_size < 1 or status.st_size > MAX_PROFILE_BYTES:
        reject(code)
    if private and stat.S_IMODE(status.st_mode) & 0o077:
        reject("private-profile-permissions")
    try:
        document = json.loads(
            _strip_trailing_commas(_strip_comments(path.read_text(encoding="utf-8"))),
            object_pairs_hook=_unique_object,
        )
    except (OSError, UnicodeError, json.JSONDecodeError, ProductProfileError):
        reject(code)
    if not isinstance(document, dict):
        reject(code)
    return document


def trimmed(value: Any, code: str) -> str:
    if (
        not isinstance(value, str)
        or not value
        or value != value.strip()
        or "\n" in value
        or "\r" in value
    ):
        reject(code)
    return value


def private_material(value: Any, suffix: str) -> Path:
    path = Path(trimmed(value, "private-material-path"))
    if not path.is_absolute() or path.suffix.lower() != suffix:
        reject("private-material-path")
    try:
        status = path.lstat()
    except OSError:
        reject("private-material-file")
    if (
        path.is_symlink()
        or not stat.S_ISREG(status.st_mode)
        or status.st_size < 1
        or status.st_size > MAX_PROFILE_BYTES
    ):
        reject("private-material-file")
    if stat.S_IMODE(status.st_mode) & 0o077:
        reject("private-material-permissions")
    return path


def _der_item(data: bytes, offset: int = 0) -> tuple[int, int, int]:
    if offset < 0 or offset + 2 > len(data):
        reject("certificate-invalid")
    tag, first = data[offset], data[offset + 1]
    if first < 0x80:
        content, length = offset + 2, first
    else:
        octets = first & 0x7F
        if octets == 0 or octets > 4 or offset + 2 + octets > len(data):
            reject("certificate-invalid")
        encoded = data[offset + 2:offset + 2 + octets]
        if encoded[0] == 0:
            reject("certificate-invalid")
        length, content = int.from_bytes(encoded, "big"), offset + 2 + octets
        if length < 0x80:
            reject("certificate-invalid")
    end = content + length
    if end > len(data):
        reject("certificate-invalid")
    return tag, content, end


def certificate_leaf_sha256(path: Path) -> str:
    """Hash the unique leaf from a PEM chain; accept one canonical DER cert too."""

    try:
        raw = path.read_bytes()
    except OSError:
        reject("certificate-invalid")
    if len(raw) < 2 or len(raw) > MAX_CERTIFICATE_BYTES:
        reject("certificate-invalid")
    if b"-----BEGIN CERTIFICATE-----" in raw:
        try:
            return OfficialHapSignVerifier._leaf_signer_sha256(path)
        except HarmonyReleaseArtifactError:
            reject("certificate-invalid")
    tag, _content, end = _der_item(raw)
    if tag != 0x30 or end != len(raw):
        reject("certificate-invalid")
    return hashlib.sha256(raw).hexdigest()


def certificate_text_leaf_sha256(value: str) -> str:
    """Validate an official-verifier PEM value without retaining it on disk."""

    try:
        raw = value.encode("ascii", "strict")
    except UnicodeError:
        reject("certificate-invalid")
    with tempfile.NamedTemporaryFile(prefix="sc-harmony-debug-cert-", delete=False) as handle:
        path = Path(handle.name)
        handle.write(raw)
    try:
        return certificate_leaf_sha256(path)
    finally:
        try:
            path.unlink()
        except OSError:
            pass


def validate_debug_profile(base_path: Path, private_path: Path) -> DebugSigningProfile:
    if not private_path.is_absolute():
        reject("private-profile-absolute-path")
    base = load_json5(base_path, private=False, code="base-profile-invalid")
    private = load_json5(private_path, private=True, code="private-profile-invalid")
    base_app, private_app = base.get("app"), private.get("app")
    if not isinstance(base_app, dict) or not isinstance(private_app, dict):
        reject("debug-profile-shape")
    if base_app.get("signingConfigs") != []:
        reject("checked-in-signing-config-not-empty")
    signing_configs = private_app.get("signingConfigs")
    base_products, private_products = base_app.get("products"), private_app.get("products")
    if (
        not isinstance(base_products, list)
        or not isinstance(private_products, list)
        or len(base_products) != 1
        or len(private_products) != 1
        or not isinstance(private_products[0], dict)
    ):
        reject("debug-profile-product")
    if (
        private_products[0].get("name") != "default"
        or private_products[0].get("signingConfig") != "debug"
    ):
        reject("debug-profile-product-signing")
    if not isinstance(signing_configs, list) or len(signing_configs) != 1:
        reject("debug-profile-signing-count")
    signing = signing_configs[0]
    if not isinstance(signing, dict) or set(signing) != {"name", "type", "material"}:
        reject("debug-profile-signing-shape")
    if signing.get("name") != "debug" or signing.get("type") != "HarmonyOS":
        reject("debug-profile-signing-identity")
    material = signing.get("material")
    material_fields = {
        "certpath", "storePassword", "keyAlias", "keyPassword", "profile",
        "signAlg", "storeFile",
    }
    if not isinstance(material, dict) or set(material) != material_fields:
        reject("debug-profile-material-shape")
    if material.get("signAlg") != "SHA256withECDSA":
        reject("debug-profile-signing-algorithm")
    store_password = trimmed(material.get("storePassword"), "debug-store-password")
    key_password = trimmed(material.get("keyPassword"), "debug-key-password")
    alias = trimmed(material.get("keyAlias"), "debug-key-alias")
    certificate = private_material(material.get("certpath"), ".cer")
    profile = private_material(material.get("profile"), ".p7b")
    store = private_material(material.get("storeFile"), ".p12")
    if len({certificate.resolve(), profile.resolve(), store.resolve()}) != 3:
        reject("debug-profile-material-distinct")
    overlay = copy.deepcopy(base)
    overlay_app = overlay["app"]
    overlay_app["signingConfigs"] = copy.deepcopy(signing_configs)
    overlay_app["products"][0]["signingConfig"] = "debug"
    return DebugSigningProfile(
        certificate=certificate,
        profile=profile,
        store=store,
        certificate_sha256=certificate_leaf_sha256(certificate),
        profile_sha256=hash_file(profile),
        overlay_bytes=canonical(overlay),
        redactions=(
            str(private_path), str(certificate), str(profile), str(store),
            store_password, key_password, alias,
        ),
    )


def _regular_tool(path: Path, executable: bool) -> None:
    try:
        status = path.lstat()
    except OSError:
        reject("tool-missing")
    if path.is_symlink() or not stat.S_ISREG(status.st_mode) or status.st_size < 1:
        reject("tool-not-regular")
    if executable and not os.access(path, os.X_OK):
        reject("tool-not-executable")


def tool_paths(deveco: Path) -> ToolPaths:
    directory(deveco, "deveco-not-directory")
    paths = ToolPaths(
        hvigor=deveco / "tools/hvigor/bin/hvigorw",
        node=deveco / "tools/node/bin/node",
        java=deveco / "jbr/Contents/Home/bin/java",
        provision_sign_tool=deveco / "sdk/default/hms/toolchains/lib/Provisionsigntool.jar",
        hap_sign_tool=deveco / "sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar",
        llvm_nm=deveco / "sdk/default/openharmony/native/llvm/bin/llvm-nm",
    )
    for path in (paths.hvigor, paths.node, paths.java, paths.llvm_nm):
        _regular_tool(path, True)
    for path in (paths.provision_sign_tool, paths.hap_sign_tool):
        _regular_tool(path, False)
    return paths


def directory(path: Path, code: str) -> None:
    try:
        status = path.lstat()
    except OSError:
        reject(code)
    if path.is_symlink() or not stat.S_ISDIR(status.st_mode):
        reject(code)


def source_product(worktree: Path) -> dict[str, object]:
    app = load_json5(
        worktree / "harmony/AppScope/app.json5", private=False,
        code="source-app-profile-invalid",
    ).get("app")
    module = load_json5(
        worktree / "harmony/entry/src/main/module.json5", private=False,
        code="source-module-profile-invalid",
    ).get("module")
    if not isinstance(app, dict) or not isinstance(module, dict):
        reject("source-product-identity")
    version, build, version_code = (
        app.get("versionName"), app.get("buildVersion"), app.get("versionCode")
    )
    if (
        app.get("bundleName") != BUNDLE_ID
        or not isinstance(version, str) or not version
        or not isinstance(build, str) or not build
        or type(version_code) is not int or version_code < 1
    ):
        reject("source-product-identity")
    expected_module = {
        "name": "entry", "type": "entry", "deviceTypes": ["phone", "tablet"],
        "deliveryWithInstall": True,
    }
    if {key: module.get(key) for key in expected_module} != expected_module:
        reject("source-product-identity")
    return {
        "bundleId": BUNDLE_ID, "version": version, "build": build,
        "versionCode": str(version_code), "module": expected_module,
        "roles": list(DEBUG_ROLES), "capabilities": list(DEBUG_CAPABILITIES),
    }
