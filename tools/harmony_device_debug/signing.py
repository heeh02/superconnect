"""Official Harmony debug signing and compiled Standard/Core artifact inspection."""

from __future__ import annotations

import os
import stat
import subprocess
import tempfile
import time
from pathlib import Path

from harmony_release_archive import (
    CAPABILITY_INTENT_CODEC_CALLS,
    COMMON_MODULE_EVIDENCE,
    EXPECTED_MODULE,
    FORBIDDEN_CAPABILITY_INTENT_CODEC_TOKENS,
    HARMONY_AUTHENTICATED_RECORD_MARKER,
    HARMONY_RETIRED_PRODUCT_MARKERS,
    HARMONY_PRODUCT_MARKER,
    MAX_JSON_BYTES,
    MAX_LIBRARY_BYTES,
    MAX_MODULE_BYTES,
    NATIVE_LIBRARY,
    RECORD_NAPI_CALLS,
    REQUIRED_NATIVE_SYMBOLS,
    OfficialLlvmNmSymbolInspector,
    STANDARD_MODULE_EVIDENCE,
    _contains_token,
    _inspect_native_library,
    _load_json_bytes,
    _open_archive,
    _read_entry,
)
from harmony_release_artifact import HarmonyReleaseArtifactError, OfficialHapSignVerifier
from harmony_release_metadata import hap_metadata, pack_metadata, same, same_app

from harmony_device_debug.contracts import (
    BUNDLE_ID,
    DEBUG_CAPABILITIES,
    DEBUG_ROLES,
    DebugBuildError,
    certificate_text_leaf_sha256,
    hash_file,
    reject,
    strict_json_bytes,
)


MAX_VERIFIER_JSON_BYTES = 16 * 1024 * 1024
DEBUG_SOURCE_MODULE_EVIDENCE = (
    b"SourceConnectionOwner", b"SourceCapabilityDriver", b"SourceCredentialStore",
    b"SourceSessionHandshakeEffects", b"SourceSharePanel", b"SourceTcpSocketOwner",
    b"SourceVideoWorkQueue", b"startSourceCapture", b"stopSourceCapture",
)
DEBUG_SECURE_MODULE_EVIDENCE = (
    b"CoreSecureConnectionRuntime", b"SecureRecordMaterialOwner",
    b"coreSecureConnectionAbiVersion", b"coreSecureConnectionNew",
    b"coreSecureConnectionObserveRecordVersion",
    b"coreSecureConnectionRecordMaterialPrepared", b"coreSecureConnectionRecordsActivated",
    b"coreSecureConnectionSealFrame", b"coreSecureConnectionSealVideoAsync",
    b"coreSecureConnectionPush", b"coreSecureConnectionDrainEffects",
    b"coreSecureConnectionFree",
)
DEBUG_SECURE_NATIVE_EVIDENCE = DEBUG_SECURE_MODULE_EVIDENCE[2:]
DEBUG_REQUIRED_NATIVE_SYMBOLS = (
    REQUIRED_NATIVE_SYMBOLS - {"sc_harmony_authenticated_records_active_marker_v1"}
) | {
    "sc_harmony_secure_connection_active_marker_v1",
    "sc_commercial_grant_verify_v1",
}
DEBUG_SOURCE_NATIVE_EVIDENCE = (
    b"coreEncodeVideoMeta", b"coreSecureConnectionSealVideoAsync",
    b"startSourceCapture", b"stopSourceCapture",
)


def _inspect_debug_module(module: bytes) -> None:
    missing = [
        value.decode("ascii") for value in COMMON_MODULE_EVIDENCE
        if not _contains_token(module, value, b"AO")
    ]
    if missing:
        reject("artifact-identity-binding")
    missing = [
        value.decode("ascii") for value in CAPABILITY_INTENT_CODEC_CALLS
        if not _contains_token(module, value, b"AO")
    ]
    leaked = [
        value.decode("ascii") for value in FORBIDDEN_CAPABILITY_INTENT_CODEC_TOKENS
        if value in module
    ]
    if missing or leaked:
        reject("artifact-identity-binding")
    if any(not _contains_token(module, value, b"AO") for value in DEBUG_SECURE_MODULE_EVIDENCE):
        reject("artifact-identity-binding")
    if any(_contains_token(module, value, b"AO") for value in RECORD_NAPI_CALLS):
        reject("artifact-identity-binding")
    if not _contains_token(module, HARMONY_PRODUCT_MARKER):
        reject("artifact-identity-binding")
    if not _contains_token(module, HARMONY_AUTHENTICATED_RECORD_MARKER):
        reject("artifact-identity-binding")
    if any(value in module for value in HARMONY_RETIRED_PRODUCT_MARKERS):
        reject("artifact-identity-binding")
    if any(not _contains_token(module, value, b"AO") for value in STANDARD_MODULE_EVIDENCE):
        reject("artifact-identity-binding")
    if any(not _contains_token(module, value, b"AO") for value in DEBUG_SOURCE_MODULE_EVIDENCE):
        reject("artifact-identity-binding")


def _inspect_debug_native_source(native: bytes) -> None:
    required = tuple(dict.fromkeys(
        (*DEBUG_SOURCE_NATIVE_EVIDENCE, *DEBUG_SECURE_NATIVE_EVIDENCE)
    ))
    if any(not _contains_token(native, value) for value in required):
        reject("artifact-identity-binding")
    if any(_contains_token(native, value) for value in RECORD_NAPI_CALLS):
        reject("artifact-identity-binding")


def _environment(root: Path) -> dict[str, str]:
    return {
        "HOME": str(root),
        "TMPDIR": str(root),
        "LANG": "C",
        "LC_ALL": "C",
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
    }


class OfficialDebugProfileVerifier:
    """Verify a debug profile while intentionally dropping its device-id list."""

    def __init__(self, java: Path, provision_sign_tool: Path) -> None:
        self.java = java
        self.provision_sign_tool = provision_sign_tool
        self.private_redactions: tuple[str, ...] = ()

    def verify(
        self,
        profile: Path,
        expected_bundle: str,
        expected_certificate_sha256: str,
    ) -> dict[str, object]:
        with tempfile.TemporaryDirectory(prefix="sc-harmony-debug-profile-") as directory:
            root, output = Path(directory), Path(directory) / "verified.json"
            root.chmod(0o700)
            try:
                completed = subprocess.run(
                    [
                        str(self.java), "-jar", str(self.provision_sign_tool), "verify",
                        "--in", str(profile), "--out", str(output),
                    ],
                    check=False,
                    capture_output=True,
                    text=True,
                    timeout=30,
                    env=_environment(root),
                )
            except (OSError, subprocess.TimeoutExpired):
                reject("official-profile-verifier-failed")
            if completed.returncode != 0:
                reject("official-profile-verifier-failed")
            try:
                status = output.lstat()
            except OSError:
                reject("official-profile-verifier-failed")
            if (
                output.is_symlink()
                or not stat.S_ISREG(status.st_mode)
                or status.st_size < 2
                or status.st_size > MAX_VERIFIER_JSON_BYTES
            ):
                reject("official-profile-verifier-failed")
            document = strict_json_bytes(
                output.read_bytes(), "official-profile-verifier-failed"
            )
        if document.get("verifiedPassed") is not True:
            reject("official-profile-verifier-failed")
        content = document.get("content")
        if not isinstance(content, dict):
            reject("official-profile-verifier-failed")
        if content.get("type") != "debug" or content.get("issuer") != "app_gallery":
            reject("official-profile-verifier-failed")
        bundle = content.get("bundle-info")
        if not isinstance(bundle, dict) or bundle.get("bundle-name") != expected_bundle:
            reject("official-profile-verifier-failed")
        embedded = bundle.get("development-certificate")
        if (
            not isinstance(embedded, str)
            or certificate_text_leaf_sha256(embedded) != expected_certificate_sha256
        ):
            reject("official-profile-verifier-failed")
        validity = content.get("validity")
        if not isinstance(validity, dict):
            reject("official-profile-verifier-failed")
        not_before, not_after, now = (
            validity.get("not-before"), validity.get("not-after"), int(time.time())
        )
        if (
            type(not_before) is not int
            or type(not_after) is not int
            or not_before > now
            or now >= not_after
        ):
            reject("official-profile-verifier-failed")
        debug_info = content.get("debug-info")
        device_ids = debug_info.get("device-ids") if isinstance(debug_info, dict) else None
        if (
            not isinstance(device_ids, list)
            or not device_ids
            or any(not isinstance(item, str) or not item for item in device_ids)
        ):
            reject("official-profile-verifier-failed")
        self.private_redactions = tuple(device_ids)
        # The caller receives no device id, raw certificate, profile field or verifier output.
        return {
            "bundleId": expected_bundle,
            "certificateSha256": expected_certificate_sha256,
            "profileType": "debug",
            "status": "OFFICIAL_VERIFY_PROFILE_PASS",
        }


def _inspect_debug_hap(
    hap: Path,
    signer_sha256: str,
    symbol_inspector: OfficialLlvmNmSymbolInspector,
) -> dict[str, object]:
    before = hash_file(hap)
    archive, entries = _open_archive(hap)
    with archive:
        pack = _load_json_bytes(
            _read_entry(archive, entries, "pack.info", MAX_JSON_BYTES), "HAP pack.info"
        )
        module = _load_json_bytes(
            _read_entry(archive, entries, "module.json", MAX_JSON_BYTES),
            "HAP module.json",
        )
        module_bytes = _read_entry(archive, entries, "ets/modules.abc", MAX_MODULE_BYTES)
        native_bytes = _read_entry(archive, entries, NATIVE_LIBRARY, MAX_LIBRARY_BYTES)
        _inspect_native_library(
            archive,
            entries,
            symbol_inspector,
            record_descriptors=(),
            required_symbols=DEBUG_REQUIRED_NATIVE_SYMBOLS,
        )
    pack_data, hap_data = pack_metadata(pack, "HAP pack.info"), hap_metadata(module)
    same_app(pack_data["app"], hap_data["app"], "pack/module app")
    same(pack_data["module"], hap_data["module"], "pack/module")
    if hap_data["app"]["debug"] is not True or pack_data["app"]["debug"] not in (None, True):
        reject("artifact-identity-binding")
    if pack_data["module"] != EXPECTED_MODULE:
        reject("artifact-identity-binding")
    if pack_data["app"]["bundleId"] != BUNDLE_ID:
        reject("artifact-identity-binding")
    _inspect_debug_module(module_bytes)
    _inspect_debug_native_source(native_bytes)
    if hash_file(hap) != before:
        reject("artifact-changed")
    return {
        "bundleId": BUNDLE_ID,
        "version": pack_data["app"]["version"],
        "build": pack_data["app"]["build"],
        "versionCode": pack_data["app"]["versionCode"],
        "debug": True,
        "module": {
            "name": "entry", "type": "entry", "deviceTypes": ["phone", "tablet"],
            "deliveryWithInstall": True,
        },
        "capabilities": list(DEBUG_CAPABILITIES),
        "roles": list(DEBUG_ROLES),
        "productMarkers": [HARMONY_PRODUCT_MARKER.decode("ascii")],
        "coreAbiComposition": "VERIFIED",
        "sha256": before,
        "signerSha256": signer_sha256,
    }


class OfficialDebugHapVerifier:
    """Run verify-app, bind the embedded profile, then inspect the debug HAP."""

    def __init__(
        self,
        java: Path,
        hap_sign_tool: Path,
        llvm_nm: Path,
        expected_profile_sha256: str,
    ) -> None:
        self.java = java
        self.hap_sign_tool = hap_sign_tool
        self.symbol_inspector = OfficialLlvmNmSymbolInspector(llvm_nm)
        self.expected_profile_sha256 = expected_profile_sha256

    def verify(self, hap: Path, expected_signer_sha256: str) -> dict[str, object]:
        official = OfficialHapSignVerifier(
            self.java, self.hap_sign_tool, expected_signer_sha256
        )
        try:
            with tempfile.TemporaryDirectory(prefix="sc-harmony-debug-hap-") as directory:
                root = Path(directory)
                root.chmod(0o700)
                cert_chain, profile = root / "cert-chain.cer", root / "profile.p7b"
                completed = subprocess.run(
                    [
                        str(self.java), "-jar", str(self.hap_sign_tool), "verify-app",
                        "-inFile", str(hap), "-outCertChain", str(cert_chain),
                        "-outProfile", str(profile),
                    ],
                    check=False,
                    capture_output=True,
                    text=True,
                    timeout=60,
                    env=_environment(root),
                )
                combined = completed.stdout + "\n" + completed.stderr
                if completed.returncode != 0 or "verify success" not in combined.lower():
                    reject("official-hap-verifier-failed")
                signer = official._leaf_signer_sha256(cert_chain)
                if signer != expected_signer_sha256:
                    reject("official-hap-verifier-failed")
                if hash_file(profile) != self.expected_profile_sha256:
                    reject("official-hap-verifier-failed")
            return _inspect_debug_hap(hap, signer, self.symbol_inspector)
        except (OSError, subprocess.TimeoutExpired, HarmonyReleaseArtifactError):
            reject("official-hap-verifier-failed")


__all__ = [
    "DEBUG_REQUIRED_NATIVE_SYMBOLS", "DEBUG_SECURE_MODULE_EVIDENCE",
    "DEBUG_SECURE_NATIVE_EVIDENCE",
    "DEBUG_SOURCE_MODULE_EVIDENCE",
    "DEBUG_SOURCE_NATIVE_EVIDENCE",
    "OfficialDebugHapVerifier", "OfficialDebugProfileVerifier",
]
