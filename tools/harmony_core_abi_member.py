#!/usr/bin/env python3
"""Bind Harmony Core ABI runs to the exact final native package member."""

from __future__ import annotations

import hashlib
import tempfile
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import Iterator, Protocol, Set

from core_abi_product_paths import (
    ArtifactState,
    ProductPathError,
    artifact_state,
    verify_artifact_state,
)
from harmony_exact_outer_snapshot import copy_exact_outer
from harmony_release_archive import (
    HarmonyReleaseArtifactError,
    MAX_LIBRARY_BYTES,
    NATIVE_LIBRARY,
    _copy_entry,
    _entry,
    _open_archive,
    extracted_app_hap,
    reject,
)


CORE_OBSERVER_SYMBOL = "sc_harmony_core_abi_observe_fd_v1"
CANONICAL_OBSERVER_SYMBOLS = frozenset(
    {
        "sc_core_abi_version_v1",
        "sc_core_abi_identity_v1",
        "sc_input_encode_v1",
        "sc_input_decode_v1",
        "sc_input_sequenced_encode_v1",
        "sc_input_sequenced_decode_v1",
    }
)


class NativeSymbolInspector(Protocol):
    def symbols(self, library_path: Path) -> Set[str]:
        ...


@dataclass(frozen=True)
class ExactNativeMember:
    platform: str
    edition: str
    outer_sha256: str
    member_path: str
    membership_kind: str
    member_sha256: str
    architecture: str
    observer_symbol: str
    exports_sha256: str
    exports: Set[str]
    extracted_path: Path


def _hash_file(path: Path, code: str) -> str:
    candidate = Path(path)
    if candidate.is_symlink() or not candidate.is_file():
        reject(code, "expected a regular non-symlink file")
    digest = hashlib.sha256()
    try:
        with candidate.open("rb") as source:
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(chunk)
    except OSError as error:
        reject(code, str(error))
    return digest.hexdigest()


def _exports_digest(symbols: Set[str]) -> str:
    encoded = "".join("%s\n" % value for value in sorted(symbols)).encode("ascii")
    return hashlib.sha256(encoded).hexdigest()


def _validate_symbols(symbols: Set[str]) -> None:
    if not symbols or any(
        not isinstance(value, str)
        or not value
        or not value.isascii()
        or any(character.isspace() for character in value)
        for value in symbols
    ):
        reject("native-symbols", "dynamic exports must be canonical ASCII names")
    missing = sorted((CANONICAL_OBSERVER_SYMBOLS | {CORE_OBSERVER_SYMBOL}) - symbols)
    if missing:
        reject("native-symbols", "native member omitted required observer symbols")
    observer_exports = sorted(
        value for value in symbols if value.startswith("sc_harmony_core_abi_observe_fd_")
    )
    if observer_exports != [CORE_OBSERVER_SYMBOL]:
        reject("native-symbols", "native member must expose exactly observer fd ABI v1")


@contextmanager
def _hap_for_artifact(artifact: Path) -> Iterator[tuple[Path, str, str]]:
    suffix = artifact.suffix.lower()
    if suffix == ".hap":
        yield artifact, NATIVE_LIBRARY, "harmony-hap-native-library"
        return
    if suffix == ".app":
        with extracted_app_hap(artifact) as extracted:
            if "!" in extracted.archive_name:
                reject("app-hap-path", "App Pack HAP path contains reserved delimiter")
            yield (
                extracted.path,
                "%s!/%s" % (extracted.archive_name, NATIVE_LIBRARY),
                "harmony-app-hap-native-library",
            )
        return
    reject("artifact-format", "Harmony artifact must be final .hap or .app")


def _extract_member(
    outer_state: ArtifactState,
    private_outer: Path,
    edition: str,
    inspector: NativeSymbolInspector,
    temporary_root: Path,
) -> ExactNativeMember:
    outer_sha256 = outer_state.sha256
    extracted_path = temporary_root / ("%s-libsuperconnect.so" % edition)
    with _hap_for_artifact(private_outer) as hap_details:
        hap_path, member_path, membership_kind = hap_details
        archive, entries = _open_archive(hap_path)
        with archive:
            libraries = sorted(
                name
                for name, info in entries.items()
                if not info.is_dir() and Path(name).name == "libsuperconnect.so"
            )
            if libraries != [NATIVE_LIBRARY]:
                reject("native-library", "expected exact unique arm64 libsuperconnect.so")
            info = _entry(entries, NATIVE_LIBRARY, MAX_LIBRARY_BYTES)
            try:
                with extracted_path.open("xb") as target:
                    _copy_entry(archive, info, target)
            except OSError as error:
                reject("native-member-copy", str(error))
    member_sha256 = _hash_file(extracted_path, "native-member-file")
    symbols = set(inspector.symbols(extracted_path))
    _validate_symbols(symbols)
    return ExactNativeMember(
        platform="harmonyos",
        edition=edition,
        outer_sha256=outer_sha256,
        member_path=member_path,
        membership_kind=membership_kind,
        member_sha256=member_sha256,
        architecture="arm64",
        observer_symbol=CORE_OBSERVER_SYMBOL,
        exports_sha256=_exports_digest(symbols),
        exports=symbols,
        extracted_path=extracted_path,
    )


@contextmanager
def exact_native_member(
    artifact: Path,
    symbol_inspector: NativeSymbolInspector,
) -> Iterator[ExactNativeMember]:
    """Yield one private exact-member copy from the Standard final artifact."""

    path = Path(artifact).absolute()
    try:
        state = artifact_state(path)
    except ProductPathError as error:
        reject(error.code, error.detail)
    with tempfile.TemporaryDirectory(prefix="sc-harmony-core-member-") as directory:
        root = Path(directory)
        try:
            root.chmod(0o700)
        except OSError as error:
            reject("outer-snapshot", str(error))
        suffix = path.suffix.lower()
        if suffix not in (".hap", ".app"):
            reject("artifact-format", "Harmony artifact must be final .hap or .app")
        private_outer = copy_exact_outer(state, root / ("standard-outer" + suffix))
        member = _extract_member(state, private_outer, "standard", symbol_inspector, root)
        try:
            verify_artifact_state(state)
        except ProductPathError as error:
            reject(error.code, error.detail)
        yield member
        if _hash_file(member.extracted_path, "native-member-file") != member.member_sha256:
            reject("native-member-mutated", "private exact member changed during use")
        try:
            verify_artifact_state(state)
        except ProductPathError as error:
            reject(error.code, error.detail)


__all__ = [
    "CORE_OBSERVER_SYMBOL",
    "ExactNativeMember",
    "HarmonyCoreAbiMemberError",
    "exact_native_member",
]


HarmonyCoreAbiMemberError = HarmonyReleaseArtifactError
