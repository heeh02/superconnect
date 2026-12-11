#!/usr/bin/env python3
"""Fail-closed Harmony archive and compiled-module inspection primitives."""
from __future__ import annotations
import json
import os
import shutil
import stat
import subprocess
import tempfile
import zipfile
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path, PurePosixPath
from typing import Any, Dict, Iterator, Protocol, Sequence, Set, Tuple

from harmony_elf_dynamic import HarmonyElfError, needed_libraries
from harmony_release_metadata import (
    HarmonyReleaseArtifactError,
    hap_metadata,
    pack_metadata,
    reject,
    same,
    same_app,
)
from release_compatibility_abi import (
    CORE_COMPATIBILITY_ABI_SYMBOLS,
    FORBIDDEN_CORE_ABI_SYMBOLS,
)
HARMONY_BUNDLE_ID = "com.superconnect.pad"
HARMONY_CAPABILITIES = ["tcp-receiver", "udp-receiver"]
HARMONY_PRODUCT_MARKER = b"sc_harmony_standard_composition_v1"
HARMONY_AUTHENTICATED_RECORD_MARKER = b"sc_harmony_authenticated_records_v1"
HARMONY_RETIRED_PRODUCT_MARKERS = (
    b"sc_harmony_free_composition_v1", b"sc_harmony_vip_composition_v1",
)
COMMON_MODULE_EVIDENCE = (b"TcpServerTransport", b"ReceiverProgress", b"coreReceiverProgressWireEncode", b"coreReceiverProgressWireDecode", b"coreMediaRecoveryWireEncode", b"coreMediaRecoveryWireDecode", b"coreKeyframeRequestWireEncode", b"coreKeyframeRequestWireDecode", b"coreVideoConfigWireEncode", b"coreVideoConfigWireDecode", b"coreInputResetWireEncode", b"coreInputResetWireDecode", b"coreSessionControlWireEncode", b"coreSessionControlWireDecode", b"coreSessionHelloWireEncode", b"coreSessionHelloWireDecode", b"coreCapabilityWireEncode", b"coreCapabilityWireDecode", b"coreAuthWireEncode", b"coreAuthWireDecode")
CAPABILITY_INTENT_CODEC_CALLS = (
    b"coreCapabilityIntentV2WireEncode",
    b"coreCapabilityIntentV2WireDecode",
    b"coreCapabilityIntentV2ProfileWireEncode",
    b"coreCapabilityIntentV2ProfileWireDecode",
)
RECORD_NAPI_CALLS = (
    b"coreRecordAbiVersion", b"coreRecordContextDerive", b"coreRecordSealerNew",
    b"coreRecordOpenerNew", b"coreRecordSeal", b"coreRecordOpen",
    b"coreRecordSealerFree", b"coreRecordOpenerFree",
)
FORBIDDEN_CAPABILITY_INTENT_CODEC_TOKENS = (
    b"FlatIntentObjectParser", b"FlatProfileObjectParser", b"ProfileScalar",
)
STANDARD_MODULE_EVIDENCE = (
    b"WorkerUdpVideoReceiver", b"UdpVideoReceiver", b"UdpVideoWorker",
)
REQUIRED_NATIVE_SYMBOLS = set(CORE_COMPATIBILITY_ABI_SYMBOLS) | {
    "sc_harmony_core_abi_observe_fd_v1",
    "sc_harmony_wire_active_marker_v1",
    "sc_harmony_auth_active_marker_v1",
    "sc_harmony_session_active_marker_v1",
    "sc_harmony_admission_active_marker_v1",
    "sc_harmony_capability_active_marker_v1",
    "sc_harmony_capability_intent_v2_active_marker_v2",
    "sc_harmony_authenticated_records_active_marker_v1",
    "sc_record_context_derive_v1",
    "sc_record_sealer_new_v1",
    "sc_record_sealer_free_v1",
    "sc_record_opener_new_v1",
    "sc_record_opener_free_v1",
    "sc_record_seal_v1",
    "sc_record_open_v1",
    "sc_receiver_progress_new_v1", "sc_receiver_progress_apply_v1",
    "sc_receiver_progress_snapshot_v1", "sc_receiver_progress_free_v1",
    "sc_receiver_progress_wire_encode_v1", "sc_receiver_progress_wire_decode_v1",
    "sc_media_recovery_wire_encode_v1", "sc_media_recovery_wire_decode_v1", "sc_keyframe_request_wire_encode_v1", "sc_keyframe_request_wire_decode_v1", "sc_video_config_wire_encode_v1", "sc_video_config_wire_decode_v1", "sc_input_reset_wire_encode_v1", "sc_input_reset_wire_decode_v1", "sc_session_control_wire_encode_v1", "sc_session_control_wire_decode_v1", "sc_session_hello_wire_encode_v1", "sc_session_hello_wire_decode_v1", "sc_capability_wire_encode_v1", "sc_capability_wire_decode_v1", "sc_auth_wire_encode_v1", "sc_auth_wire_decode_v1",
}
HARMONY_FORBIDDEN_NATIVE_SYMBOL_TOKENS = (
    "RunCorePolicySmokeFixture", "sc_harmony_core_bridge_smoke",
    "sc_harmony_core_policy_smoke",
)
MAX_JSON_BYTES = 16 * 1024 * 1024
MAX_MODULE_BYTES = 512 * 1024 * 1024
MAX_LIBRARY_BYTES = 1024 * 1024 * 1024
MAX_HAP_BYTES = 4 * 1024 * 1024 * 1024
NATIVE_LIBRARY = "libs/arm64-v8a/libsuperconnect.so"
FORBIDDEN_SHARED_RUNTIME = "libs/arm64-v8a/libc++_shared.so"

class NativeSymbolInspector(Protocol):
    def symbols(self, library_path: Path) -> Sequence[str]:
        ...
class OfficialLlvmNmSymbolInspector:
    def __init__(self, llvm_nm: Path) -> None:
        self.llvm_nm = llvm_nm

    def symbols(self, library_path: Path) -> Sequence[str]:
        if self.llvm_nm.is_symlink() or not self.llvm_nm.is_file():
            reject("native-tool", "llvm-nm must be a regular non-symlink file")
        if not os.access(self.llvm_nm, os.X_OK):
            reject("native-tool", "llvm-nm must be executable")
        try:
            result = subprocess.run(
                [str(self.llvm_nm), "-D", "--defined-only", str(library_path)],
                check=False,
                capture_output=True,
                text=True,
            )
        except OSError as error:
            reject("native-tool", str(error))
        if result.returncode != 0:
            reject("native-tool", "llvm-nm rejected libsuperconnect.so")
        return [
            line.split()[-1]
            for line in result.stdout.splitlines()
            if line.split()
        ]

def _safe_archive_entries(archive: zipfile.ZipFile) -> Dict[str, zipfile.ZipInfo]:
    entries: Dict[str, zipfile.ZipInfo] = {}
    for info in archive.infolist():
        name = info.filename
        candidate = PurePosixPath(name)
        normalized = candidate.as_posix()
        expected_name = normalized + "/" if info.is_dir() else normalized
        if (
            candidate.is_absolute()
            or name != expected_name
            or ".." in candidate.parts
            or any(part in ("", ".") for part in candidate.parts)
        ):
            reject("archive-path", "artifact contains a non-normalized archive path")
        if name in entries:
            reject("archive-duplicate-entry", "artifact contains duplicate archive entries")
        mode = info.external_attr >> 16
        if mode and stat.S_IFMT(mode) == stat.S_IFLNK:
            reject("archive-symlink", "artifact archives cannot contain symlinks")
        entries[name] = info
    return entries

def _open_archive(path: Path) -> Tuple[zipfile.ZipFile, Dict[str, zipfile.ZipInfo]]:
    try:
        archive = zipfile.ZipFile(path, "r")
        try:
            return archive, _safe_archive_entries(archive)
        except Exception:
            archive.close()
            raise
    except HarmonyReleaseArtifactError:
        raise
    except (OSError, zipfile.BadZipFile, zipfile.LargeZipFile) as error:
        reject("archive-invalid", str(error))

def _entry(
    entries: Dict[str, zipfile.ZipInfo], name: str, maximum: int
) -> zipfile.ZipInfo:
    info = entries.get(name)
    if info is None or info.is_dir():
        reject("archive-entry", "required archive entry is missing: %s" % name)
    if info.file_size < 1 or info.file_size > maximum:
        reject("archive-entry", "archive entry has invalid size: %s" % name)
    return info

def _read_entry(
    archive: zipfile.ZipFile,
    entries: Dict[str, zipfile.ZipInfo],
    name: str,
    maximum: int,
) -> bytes:
    info = _entry(entries, name, maximum)
    try:
        value = archive.read(info)
    except (OSError, RuntimeError, zipfile.BadZipFile) as error:
        reject("archive-invalid", str(error))
    if len(value) != info.file_size:
        reject("archive-invalid", "archive entry size changed while reading")
    return value

def _copy_entry(
    archive: zipfile.ZipFile, info: zipfile.ZipInfo, target: Any
) -> None:
    try:
        with archive.open(info, "r") as source:
            shutil.copyfileobj(source, target, length=1024 * 1024)
    except (OSError, RuntimeError, zipfile.BadZipFile) as error:
        reject("archive-invalid", str(error))
    target.flush()
    os.fsync(target.fileno())
    if target.tell() != info.file_size:
        reject("archive-invalid", "archive entry size changed while reading")

def _load_json_bytes(raw: bytes, label: str) -> Dict[str, Any]:
    def unique_object(pairs: Sequence[Tuple[str, Any]]) -> Dict[str, Any]:
        value: Dict[str, Any] = {}
        for key, item in pairs:
            if key in value:
                reject("metadata-duplicate-key", "%s contains duplicate JSON key" % label)
            value[key] = item
        return value

    try:
        parsed = json.loads(raw.decode("utf-8"), object_pairs_hook=unique_object)
    except HarmonyReleaseArtifactError:
        raise
    except (UnicodeError, json.JSONDecodeError) as error:
        reject("metadata-invalid", "%s is not UTF-8 JSON: %s" % (label, error))
    if not isinstance(parsed, dict):
        reject("metadata-invalid", "%s must be a JSON object" % label)
    return parsed

_IDENTIFIER_BYTES = frozenset(
    b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_"
)

def _canonical_uleb128(value: int) -> bytes:
    encoded = bytearray()
    while True:
        byte = value & 0x7F
        value >>= 7
        encoded.append(byte | (0x80 if value else 0))
        if not value:
            return bytes(encoded)

def _has_noncanonical_uleb_prefix(raw: bytes, start: int) -> bool:
    if start < 1:
        return False
    if raw[start - 1] & 0x80:
        return True
    return start >= 2 and bool(raw[start - 2] & 0x80)

def _variant_has_boundary(raw: bytes, start: int, variant: bytes) -> bool:
    encoded_length = _canonical_uleb128((len(variant) << 1) | 1)
    encoded_start = start - len(encoded_length)
    if encoded_start >= 0 and raw[encoded_start:start] == encoded_length:
        if encoded_start == 0:
            return True
        if (raw[encoded_start - 1] not in _IDENTIFIER_BYTES
                and not _has_noncanonical_uleb_prefix(raw, encoded_start)):
            return True
    if start == 0:
        return True
    if raw[start - 1] in _IDENTIFIER_BYTES or _has_noncanonical_uleb_prefix(raw, start):
        return False
    return True

def _contains_token(raw: bytes, token: bytes, prefixes: bytes = b"") -> bool:
    cursor = 0
    while True:
        index = raw.find(token, cursor)
        if index < 0:
            return False
        end = index + len(token)
        suffix_ok = end == len(raw) or raw[end] not in _IDENTIFIER_BYTES
        variants = [(index, token)]
        if prefixes and index > 0 and raw[index - 1] in prefixes:
            variants.append((index - 1, raw[index - 1:index] + token))
        if suffix_ok and any(_variant_has_boundary(raw, start, value)
                             for start, value in variants):
            return True
        cursor = index + 1

def _inspect_module_bytes(module_bytes: bytes) -> None:
    missing = [value.decode("ascii") for value in COMMON_MODULE_EVIDENCE
               if not _contains_token(module_bytes, value, b"AO")]
    if missing:
        reject("edition-composition", "module omitted receiver evidence: %s" % ",".join(missing))
    missing_codec = [value.decode("ascii") for value in CAPABILITY_INTENT_CODEC_CALLS
                     if not _contains_token(module_bytes, value, b"AO")]
    leaked_codec = [value.decode("ascii") for value in FORBIDDEN_CAPABILITY_INTENT_CODEC_TOKENS
                    if value in module_bytes]
    if missing_codec or leaked_codec:
        reject("edition-composition", "invalid canonical codec evidence: missing=%s leaked=%s" %
               (",".join(missing_codec), ",".join(leaked_codec)))
    missing_record_calls = [value.decode("ascii") for value in RECORD_NAPI_CALLS
                            if not _contains_token(module_bytes, value, b"AO")]
    if missing_record_calls:
        reject("record-composition", "module omitted record NAPI calls: %s" %
               ",".join(missing_record_calls))
    if not _contains_token(module_bytes, HARMONY_PRODUCT_MARKER):
        reject("product-composition", "module omitted the exact standard marker")
    if not _contains_token(module_bytes, HARMONY_AUTHENTICATED_RECORD_MARKER):
        reject("record-composition", "module omitted authenticated record routing")
    retired = [value.decode("ascii") for value in HARMONY_RETIRED_PRODUCT_MARKERS
               if value in module_bytes]
    if retired:
        reject("product-composition", "module retained retired product markers: %s" %
               ",".join(retired))
    missing = [value.decode("ascii") for value in STANDARD_MODULE_EVIDENCE
               if not _contains_token(module_bytes, value, b"AO")]
    if missing:
        reject("product-composition", "standard module omitted capabilities: %s" %
               ",".join(missing))

def _inspect_native_library(
    archive: zipfile.ZipFile,
    entries: Dict[str, zipfile.ZipInfo],
    symbol_inspector: NativeSymbolInspector,
    *,
    record_descriptors: Sequence[bytes] = RECORD_NAPI_CALLS,
    required_symbols: Set[str] = REQUIRED_NATIVE_SYMBOLS,
) -> None:
    if FORBIDDEN_SHARED_RUNTIME in entries:
        reject("native-runtime", "HAP must not package libc++_shared.so")
    libraries = sorted(
        name for name, info in entries.items()
        if not info.is_dir() and PurePosixPath(name).name == "libsuperconnect.so"
    )
    if libraries != [NATIVE_LIBRARY]:
        reject("native-library", "expected one arm64 libsuperconnect.so")
    info = _entry(entries, NATIVE_LIBRARY, MAX_LIBRARY_BYTES)
    temporary_path: Path | None = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="wb", prefix="sc-harmony-native-", suffix=".so", delete=False
        ) as target:
            temporary_path = Path(target.name)
            _copy_entry(archive, info, target)
        try:
            dependencies = needed_libraries(temporary_path)
        except HarmonyElfError as error:
            reject("native-elf", str(error))
        if "libc++_shared.so" in dependencies:
            reject(
                "native-runtime",
                "libsuperconnect.so must not DT_NEEDED libc++_shared.so",
            )
        try:
            native_bytes = temporary_path.read_bytes()
        except OSError as error:
            reject("native-elf", str(error))
        missing_descriptors = [value.decode("ascii") for value in CAPABILITY_INTENT_CODEC_CALLS
                               if not _contains_token(native_bytes, value)]
        if missing_descriptors:
            reject("edition-composition", "native omitted codec descriptors: %s" %
                   ",".join(missing_descriptors))
        missing_record_descriptors = [value.decode("ascii") for value in record_descriptors
                                      if not _contains_token(native_bytes, value)]
        if missing_record_descriptors:
            reject("record-composition", "native omitted record descriptors: %s" %
                   ",".join(missing_record_descriptors))
        symbol_rows = list(symbol_inspector.symbols(temporary_path))
        observer_surface = [
            value for value in symbol_rows
            if value.startswith("sc_harmony_core_abi_observe")
        ]
        if observer_surface != ["sc_harmony_core_abi_observe_fd_v1"]:
            reject("core-symbols", "Harmony core ABI observer export surface is not exact")
        missing = sorted(required_symbols - set(symbol_rows))
        if missing:
            reject("core-symbols", "libsuperconnect.so omitted: %s" % ",".join(missing))
        forbidden = sorted(
            symbol for symbol in symbol_rows
            if symbol in FORBIDDEN_CORE_ABI_SYMBOLS
            or any(token in symbol for token in HARMONY_FORBIDDEN_NATIVE_SYMBOL_TOKENS)
        )
        if forbidden:
            reject("core-symbols", "libsuperconnect.so leaked: %s" % ",".join(forbidden))
    finally:
        if temporary_path is not None:
            try:
                temporary_path.unlink()
            except FileNotFoundError:
                pass

EXPECTED_MODULE = {
    "name": "entry",
    "type": "entry",
    "deviceTypes": ("phone", "tablet"),
    "deliveryWithInstall": True,
}

def inspect_verified_hap(
    hap_path: Path, symbol_inspector: NativeSymbolInspector
) -> Dict[str, Any]:
    archive, entries = _open_archive(hap_path)
    with archive:
        pack = _load_json_bytes(
            _read_entry(archive, entries, "pack.info", MAX_JSON_BYTES), "HAP pack.info"
        )
        module = _load_json_bytes(
            _read_entry(archive, entries, "module.json", MAX_JSON_BYTES), "HAP module.json"
        )
        module_bytes = _read_entry(archive, entries, "ets/modules.abc", MAX_MODULE_BYTES)
        _inspect_native_library(archive, entries, symbol_inspector)
    pack_data, hap_data = pack_metadata(pack, "HAP pack.info"), hap_metadata(module)
    same_app(pack_data["app"], hap_data["app"], "pack/module app")
    same(pack_data["module"], hap_data["module"], "pack/module")
    if pack_data["app"]["debug"] is True or hap_data["app"]["debug"]:
        reject("release-mode", "debug HAP cannot enter a release manifest")
    if pack_data["module"] != EXPECTED_MODULE:
        reject("module-identity", "expected the entry phone+tablet module")
    if pack_data["app"]["bundleId"] != HARMONY_BUNDLE_ID:
        reject("bundle-identity", "standard bundle must be %s" % HARMONY_BUNDLE_ID)
    _inspect_module_bytes(module_bytes)
    return {
        "bundleId": HARMONY_BUNDLE_ID,
        "version": pack_data["app"]["version"],
        "build": pack_data["app"]["build"],
        "versionCode": pack_data["app"]["versionCode"],
        "capabilities": ["authenticated-records", *HARMONY_CAPABILITIES],
        "productMarkers": [HARMONY_PRODUCT_MARKER.decode("ascii")],
        "roles": ["receiver"],
    }

@dataclass(frozen=True)
class ExtractedAppHap:
    path: Path
    archive_name: str
    pack_info: bytes

@contextmanager
def extracted_app_hap(app_path: Path) -> Iterator[ExtractedAppHap]:
    temporary_path: Path | None = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="wb", prefix="sc-harmony-app-hap-", suffix=".hap", delete=False
        ) as target:
            temporary_path = Path(target.name)
            archive, entries = _open_archive(app_path)
            with archive:
                hap_names = sorted(
                    name for name, info in entries.items()
                    if not info.is_dir() and name.lower().endswith(".hap")
                )
                if len(hap_names) != 1:
                    reject("app-hap-count", "App Pack must contain exactly one HAP")
                pack_info = _read_entry(archive, entries, "pack.info", MAX_JSON_BYTES)
                _copy_entry(archive, _entry(entries, hap_names[0], MAX_HAP_BYTES), target)
        yield ExtractedAppHap(temporary_path, hap_names[0], pack_info)
    finally:
        if temporary_path is not None:
            try:
                temporary_path.unlink()
            except FileNotFoundError:
                pass

def verify_app_pack_metadata(
    raw_pack_info: bytes, archive_name: str, identity: Dict[str, Any]
) -> None:
    outer = pack_metadata(
        _load_json_bytes(raw_pack_info, "App Pack pack.info"), "App Pack pack.info"
    )
    if PurePosixPath(archive_name).stem != outer["package"]["name"]:
        reject("metadata-mismatch", "App Pack package name differs from contained HAP")
    expected_app = {
        "bundleId": identity["bundleId"],
        "version": identity["version"],
        "versionCode": identity["versionCode"],
        "build": identity["build"],
        "debug": False,
    }
    same_app(outer["app"], expected_app, "App Pack/HAP app")
    if outer["module"] != EXPECTED_MODULE:
        reject("module-identity", "App Pack did not retain the entry phone+tablet module")
