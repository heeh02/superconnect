#!/usr/bin/env python3
"""Fail-closed canonical Android SDK discovery for Core ABI collection."""

from __future__ import annotations

import os
import platform
import stat
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import NoReturn

from core_abi_product_paths import ProductPathError, artifact_state, capture_components


NDK_VERSION = "27.2.12479018"


class AndroidCoreAbiCollectorError(Exception):
    def __init__(self, code: str, detail: str) -> None:
        super().__init__(detail)
        self.code = code
        self.detail = detail


class AwaitingAndroidCoreAbiDevice(Exception):
    def __init__(self, code: str, detail: str = "") -> None:
        super().__init__(detail)
        self.code = code
        self.detail = detail


def reject(code: str, detail: str) -> NoReturn:
    raise AndroidCoreAbiCollectorError(code, detail)


def awaiting(code: str, detail: str = "") -> NoReturn:
    raise AwaitingAndroidCoreAbiDevice(code, detail)


@dataclass(frozen=True)
class AndroidCoreAbiTools:
    adb: Path
    clang: Path
    llvm_nm: Path


def _canonical_home() -> Path:
    if os.name != "posix":
        awaiting("android-host-unsupported", "trusted SDK discovery requires POSIX")
    try:
        import pwd

        raw = pwd.getpwuid(os.getuid()).pw_dir
    except (ImportError, KeyError, OSError) as error:
        awaiting("android-host-unsupported", f"account home unavailable: {error}")
    home = Path(raw)
    if not home.is_absolute():
        awaiting("android-host-unsupported", "account home is not absolute")
    return home


def _canonical_sdk_roots() -> tuple[Path, ...]:
    home = _canonical_home()
    if sys.platform == "darwin":
        return (home / "Library/Android/sdk",)
    awaiting("android-host-unsupported", f"unsupported platform: {sys.platform}")


def _host_tag() -> str:
    machine = platform.machine().lower()
    if sys.platform == "darwin" and machine in {"arm64", "aarch64", "x86_64", "amd64"}:
        return "darwin-x86_64"
    awaiting(
        "android-host-unsupported",
        f"pinned NDK has no supported host tools for {sys.platform}/{machine}",
    )


def _tools_at(root: Path) -> AndroidCoreAbiTools:
    binary = (
        root
        / "ndk"
        / NDK_VERSION
        / "toolchains/llvm/prebuilt"
        / _host_tag()
        / "bin"
    )
    return AndroidCoreAbiTools(
        root / "platform-tools/adb",
        binary / "aarch64-linux-android24-clang",
        binary / "llvm-nm",
    )


def _candidate_complete(tools: AndroidCoreAbiTools) -> bool:
    for path in (tools.adb, tools.clang, tools.llvm_nm):
        try:
            components = capture_components(path, code="android-sdk-link")
        except ProductPathError as error:
            if error.code == "path-missing":
                return False
            reject("android-sdk-link", error.detail)
        if (
            not stat.S_ISREG(components[-1].identity.mode)
            or not os.access(path, os.X_OK)
        ):
            return False
    return True


def _tool(path: Path, code: str):
    try:
        state = artifact_state(Path(path), code)
    except ProductPathError as error:
        reject(code, error.detail)
    if state.kind != "file" or not os.access(state.path, os.X_OK):
        reject(code, "expected executable regular file")
    return state


def _locate_tools() -> AndroidCoreAbiTools:
    candidates = [
        tools
        for tools in (_tools_at(root) for root in _canonical_sdk_roots())
        if _candidate_complete(tools)
    ]
    if not candidates:
        awaiting("android-toolchain-unavailable")
    if len(candidates) != 1:
        reject("android-sdk-ambiguous", "multiple complete pinned SDK roots")
    tools = candidates[0]
    try:
        for path, code in (
            (tools.adb, "adb"),
            (tools.clang, "ndk-clang"),
            (tools.llvm_nm, "llvm-nm"),
        ):
            _tool(path, code)
    except AndroidCoreAbiCollectorError as error:
        reject("android-toolchain-mutated", f"{error.code}: {error.detail}")
    return tools


__all__ = [
    "AndroidCoreAbiCollectorError",
    "AndroidCoreAbiTools",
    "AwaitingAndroidCoreAbiDevice",
    "_canonical_home",
    "_canonical_sdk_roots",
    "_locate_tools",
    "_tool",
    "awaiting",
    "reject",
]
