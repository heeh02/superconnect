#!/usr/bin/env python3
"""Describe the exact Core ABI native member in the final Android Standard APK."""

from __future__ import annotations

import hashlib
import io
import os
import stat
import struct
import subprocess
import tempfile
import zipfile
from dataclasses import dataclass
from pathlib import Path, PurePosixPath
from typing import Any, Callable, Dict, NoReturn, Optional, Sequence, Tuple

from core_abi_product_paths import (
    ComponentIdentity,
    MAX_MANIFEST_BYTES,
    PathIdentity,
    ProductPathError,
    artifact_state,
    capture_components,
    lexical_contained_path,
    read_json_snapshot,
    verify_artifact_state,
    verify_component_objects,
)
from release_manifest import ReleaseManifestError
from release_manifest_v2 import validate_manifest


CONTRACT = {"name": "superconnect.android-core-abi-native-member", "version": 1}
EVIDENCE_SCOPE = "tool-assisted-artifact-descriptor/non-device-evidence"
WIRE_ENTRY = "lib/arm64-v8a/libsuperconnect_wire.so"
OBSERVER_SYMBOL = "sc_android_core_abi_observe_fd_v1"
CANONICAL_SYMBOLS = (
    "sc_core_abi_version_v1",
    "sc_core_abi_identity_v1",
    "sc_input_encode_v1",
    "sc_input_decode_v1",
    "sc_input_sequenced_encode_v1",
    "sc_input_sequenced_decode_v1",
)
MAX_APK_BYTES = 512 * 1024 * 1024
MAX_MEMBER_BYTES = 128 * 1024 * 1024


class AndroidCoreAbiApkError(Exception):
    def __init__(self, code: str, detail: str) -> None:
        super().__init__(detail)
        self.code = code
        self.detail = detail


def reject(code: str, detail: str) -> NoReturn:
    raise AndroidCoreAbiApkError(code, detail)


def _identity(value: os.stat_result) -> PathIdentity:
    return PathIdentity(
        value.st_dev,
        value.st_ino,
        value.st_mode,
        value.st_size,
        getattr(value, "st_mtime_ns", int(value.st_mtime * 1_000_000_000)),
        getattr(value, "st_ctime_ns", int(value.st_ctime * 1_000_000_000)),
    )


@dataclass(frozen=True)
class ApkSnapshot:
    path: Path
    data: bytes
    sha256: str
    identity: PathIdentity
    components: Tuple[ComponentIdentity, ...]
    member: bytes


def _read_apk(path: Path, edition: str) -> ApkSnapshot:
    candidate = Path(path) if Path(path).is_absolute() else Path.cwd() / path
    try:
        components = capture_components(candidate, code="apk-file")
    except ProductPathError as error:
        reject("apk-file", f"{edition}: {error.detail}")
    lexical = components[-1].identity
    if not stat.S_ISREG(lexical.mode) or lexical.size < 1 or lexical.size > MAX_APK_BYTES:
        reject("apk-file", f"{edition}: expected bounded regular APK")
    flags = os.O_RDONLY | getattr(os, "O_BINARY", 0) | getattr(os, "O_NOFOLLOW", 0)
    descriptor = -1
    try:
        descriptor = os.open(candidate, flags)
        opened = _identity(os.fstat(descriptor))
        if opened != lexical:
            reject("apk-file", f"{edition}: opened object differs from lexical APK")
        chunks = []
        remaining = opened.size
        while remaining:
            chunk = os.read(descriptor, min(1024 * 1024, remaining))
            if not chunk:
                reject("apk-mutated", f"{edition}: APK truncated during snapshot")
            chunks.append(chunk)
            remaining -= len(chunk)
        if os.read(descriptor, 1):
            reject("apk-mutated", f"{edition}: APK grew during snapshot")
        after = _identity(os.fstat(descriptor))
    except AndroidCoreAbiApkError:
        raise
    except OSError as error:
        reject("apk-file", f"{edition}: {error}")
    finally:
        if descriptor >= 0:
            os.close(descriptor)
    if after != opened:
        reject("apk-mutated", f"{edition}: APK changed during single-open snapshot")
    try:
        verify_component_objects(components, "apk-mutated")
    except ProductPathError as error:
        reject("apk-mutated", f"{edition}: {error.detail}")
    data = b"".join(chunks)
    member = _read_member(data, edition)
    return ApkSnapshot(
        candidate,
        data,
        hashlib.sha256(data).hexdigest(),
        opened,
        components,
        member,
    )


def _read_member(apk: bytes, edition: str) -> bytes:
    try:
        with zipfile.ZipFile(io.BytesIO(apk), "r") as archive:
            entries = archive.infolist()
            names = [entry.filename for entry in entries]
            if len(names) != len(set(names)):
                reject("native-member-count", f"{edition}: duplicate ZIP entry name")
            candidates = [
                entry for entry in entries
                if PurePosixPath(entry.filename).name == "libsuperconnect_wire.so"
            ]
            if len(candidates) != 1:
                reject("native-member-count", f"{edition}: expected one wire native member")
            entry = candidates[0]
            if entry.filename != WIRE_ENTRY:
                reject("native-member-path", f"{edition}: wire member path is noncanonical")
            if (
                entry.is_dir()
                or entry.flag_bits & 0x1
                or entry.file_size < 1
                or entry.file_size > MAX_MEMBER_BYTES
                or entry.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED)
            ):
                reject("native-member", f"{edition}: wire member metadata is invalid")
            unix_mode = (entry.external_attr >> 16) & 0xFFFF
            file_type = stat.S_IFMT(unix_mode)
            if file_type and file_type != stat.S_IFREG:
                reject("native-member", f"{edition}: wire member is not a regular ZIP file")
            member = archive.read(entry)
    except AndroidCoreAbiApkError:
        raise
    except (OSError, RuntimeError, zipfile.BadZipFile, zipfile.LargeZipFile) as error:
        reject("apk-archive", f"{edition}: {error}")
    if len(member) != entry.file_size:
        reject("native-member", f"{edition}: wire member size differs")
    _validate_elf(member, edition)
    return member


def _validate_elf(member: bytes, edition: str) -> None:
    if len(member) < 64:
        reject("elf-descriptor", f"{edition}: ELF header is truncated")
    try:
        values = struct.unpack("<16sHHIQQQIHHHHHH", member[:64])
    except struct.error as error:
        reject("elf-descriptor", f"{edition}: {error}")
    ident, elf_type, machine, version = values[:4]
    valid_ident = (
        ident[:4] == b"\x7fELF"
        and ident[4] == 2
        and ident[5] == 1
        and ident[6] == 1
        and ident[7] in (0, 3)
    )
    if not valid_ident or elf_type != 3 or machine != 183 or version != 1 or values[8] != 64:
        reject("elf-descriptor", f"{edition}: expected ELF64 little-endian AArch64 ET_DYN")


Command = Callable[[Sequence[str], str], str]


def _command(arguments: Sequence[str], stage: str) -> str:
    environment = {
        "PATH": "/usr/bin:/bin",
        "LANG": "C",
        "LC_ALL": "C",
    }
    try:
        result = subprocess.run(
            list(arguments),
            capture_output=True,
            text=True,
            encoding="utf-8",
            env=environment,
            timeout=30,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired, UnicodeError) as error:
        reject(stage, str(error))
    if result.returncode != 0 or result.stderr:
        reject(stage, f"tool failed with exit {result.returncode}")
    if not result.stdout:
        reject(stage, "tool returned empty output")
    return result.stdout


class AndroidCoreAbiApkInspector:
    def __init__(self, llvm_nm: Path, *, _command: Optional[Command] = None) -> None:
        try:
            self.tool_state = artifact_state(Path(llvm_nm), "llvm-nm")
        except ProductPathError as error:
            reject("llvm-nm", error.detail)
        if self.tool_state.kind != "file" or not os.access(self.tool_state.path, os.X_OK):
            reject("llvm-nm", "expected executable regular llvm-nm")
        self.llvm_nm = self.tool_state.path
        self.command = _command or globals()["_command"]

    def _exports(self, member: bytes, edition: str) -> None:
        with tempfile.TemporaryDirectory(prefix="sc-android-core-abi-nm-") as directory:
            root = Path(directory)
            root.chmod(0o700)
            library = root / "libsuperconnect_wire.so"
            with library.open("xb") as output:
                os.fchmod(output.fileno(), 0o600)
                output.write(member)
                output.flush()
                os.fsync(output.fileno())
            output = self.command(
                [str(self.llvm_nm), "-D", "--defined-only", "--format=posix", str(library)],
                f"{edition}-native-exports",
            )
        symbols = [line.split()[0] for line in output.splitlines() if line.split()]
        for symbol in (*CANONICAL_SYMBOLS, OBSERVER_SYMBOL):
            count = symbols.count(symbol)
            if count == 0:
                reject("native-export", f"{edition}: missing {symbol}")
            if count != 1:
                reject("native-export-count", f"{edition}: {symbol} appears {count} times")
        observer_like = [name for name in symbols if name.startswith("sc_android_core_abi_observe")]
        if observer_like != [OBSERVER_SYMBOL]:
            reject("native-export-count", f"{edition}: observer export surface is not exact")

    @staticmethod
    def _extract(directory: Path, edition: str, member: bytes) -> None:
        target = directory / f"{edition}-libsuperconnect_wire.so"
        try:
            with target.open("xb") as output:
                os.fchmod(output.fileno(), 0o600)
                output.write(member)
                output.flush()
                os.fsync(output.fileno())
        except OSError as error:
            reject("extract-member", f"{edition}: {error}")

    def inspect_standard(
        self,
        apk: Path,
        *,
        extract_directory: Optional[Path] = None,
    ) -> Dict[str, Any]:
        snapshot = _read_apk(Path(apk), "standard")
        member_hash = hashlib.sha256(snapshot.member).hexdigest()
        extraction = None
        if extract_directory is not None:
            extraction = Path(extract_directory)
            try:
                components = capture_components(extraction, code="extract-directory")
            except ProductPathError as error:
                reject("extract-directory", error.detail)
            mode = components[-1].identity.mode
            if not stat.S_ISDIR(mode) or stat.S_IMODE(mode) != 0o700:
                reject("extract-directory", "expected private mode-0700 directory")
        self._exports(snapshot.member, "standard")
        if extraction is not None:
            self._extract(extraction, "standard", snapshot.member)
        artifact = {
            "platform": "android",
            "edition": "standard",
            "outerSha256": snapshot.sha256,
            "memberPath": WIRE_ENTRY,
            "memberSha256": member_hash,
            "architecture": "arm64",
            "observerSymbol": OBSERVER_SYMBOL,
            "canonicalSymbols": list(CANONICAL_SYMBOLS),
        }
        after = _read_apk(snapshot.path, "standard")
        if after.identity != snapshot.identity or after.sha256 != snapshot.sha256:
            reject("apk-mutated", "standard: APK changed during inspection")
        try:
            verify_artifact_state(self.tool_state)
        except ProductPathError as error:
            reject("llvm-nm-mutated", error.detail)
        return {
            "contract": dict(CONTRACT),
            "evidenceScope": EVIDENCE_SCOPE,
            "toolSha256": self.tool_state.sha256,
            "artifacts": [artifact],
        }


def manifest_android_standard(
    manifest_path: Path,
) -> tuple[Any, Dict[str, Any], Dict[str, Any], Path]:
    try:
        snapshot = read_json_snapshot(Path(manifest_path), MAX_MANIFEST_BYTES, "manifest-missing")
        manifest = validate_manifest(snapshot.document, snapshot.path, verify_artifacts=False)
    except (ProductPathError, ReleaseManifestError) as error:
        detail = getattr(error, "detail", str(error))
        reject("release-manifest", detail)
    selected = [item for item in manifest["artifacts"] if item["platform"] == "android"]
    if len(selected) != 1 or selected[0]["edition"] != "standard":
        reject("manifest-artifacts", "release manifest must bind one Android Standard APK")
    item = selected[0]
    expected_file = f"artifacts/android/superconnect-standard-{item['sha256']}.apk"
    if item["kind"] != "file" or item["file"] != expected_file:
        reject("manifest-artifacts", "standard: expected content-addressed APK file artifact")
    try:
        path = lexical_contained_path(
            snapshot.path.parent, item["file"], "manifest-artifact-path"
        )
    except ProductPathError as error:
        reject("manifest-artifact-path", error.detail)
    return snapshot, manifest, item, path
