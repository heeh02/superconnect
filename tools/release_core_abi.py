"""Resolve release artifact Core ABI identities from the generated authority header."""

from __future__ import annotations

import re
from pathlib import Path
from typing import Dict


ROOT = Path(__file__).resolve().parents[1]
IDENTITY_HEADER = ROOT / "core" / "include" / "superconnect_core_abi_identity_v1.h"
TARGET_BY_MACRO = {
    "AARCH64_APPLE_DARWIN": "aarch64-apple-darwin",
    "X86_64_APPLE_DARWIN": "x86_64-apple-darwin",
    "AARCH64_APPLE_IOS": "aarch64-apple-ios",
    "AARCH64_LINUX_ANDROID": "aarch64-linux-android",
    "AARCH64_UNKNOWN_LINUX_OHOS": "aarch64-unknown-linux-ohos",
    "AARCH64_PC_WINDOWS_MSVC": "aarch64-pc-windows-msvc",
    "X86_64_PC_WINDOWS_MSVC": "x86_64-pc-windows-msvc",
}
TARGETS_BY_PLATFORM = {
    "macos": {"aarch64-apple-darwin", "x86_64-apple-darwin"},
    "harmonyos": {"aarch64-unknown-linux-ohos"},
    "android": {"aarch64-linux-android"},
    "windows": {"aarch64-pc-windows-msvc", "x86_64-pc-windows-msvc"},
    "ipados": {"aarch64-apple-ios"},
}
FULL_ID = re.compile(
    r"^#define SC_CORE_ABI_ID_([A-Z0-9_]+)_FULL_V1 UINT64_C\(0x([0-9a-f]{16})\)$"
)


class ReleaseCoreAbiError(ValueError):
    pass


def all_full_identities(path: Path = IDENTITY_HEADER) -> Dict[str, str]:
    if path.is_symlink() or not path.is_file():
        raise ReleaseCoreAbiError("core-abi-header")
    result: Dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        match = FULL_ID.fullmatch(line)
        if match is None or match.group(1) not in TARGET_BY_MACRO:
            continue
        target = TARGET_BY_MACRO[match.group(1)]
        if target in result:
            raise ReleaseCoreAbiError("core-abi-duplicate")
        result[target] = match.group(2)
    if set(result) != set(TARGET_BY_MACRO.values()):
        raise ReleaseCoreAbiError("core-abi-incomplete")
    return result


def expected_core_abis(platform: str) -> Dict[str, str]:
    targets = TARGETS_BY_PLATFORM.get(platform)
    if targets is None:
        raise ReleaseCoreAbiError("core-abi-platform")
    identities = all_full_identities()
    return {target: identities[target] for target in sorted(targets)}
