"""Typed contracts, canonical receipts, and secret-safe build logging."""

from __future__ import annotations

import hashlib
import json
import os
import re
import stat
from dataclasses import dataclass
from pathlib import Path
from typing import Any, NoReturn, Sequence


SHA1 = re.compile(r"^[0-9a-f]{40}$")
SHA256 = re.compile(r"^[0-9a-f]{64}$")
TARGET = "aarch64-unknown-linux-ohos"
CORE_PROFILE = "ffi-release"
CORE_VARIANT = "full"
BUNDLE_ID = "com.superconnect.pad"
CLASSIFICATION = ["LOCAL_BOUND", "NOT_CLEAN_ROOM", "NOT_STORE_EVIDENCE"]


class ReleaseBuildError(Exception):
    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


class ReleaseBuildBlocked(ReleaseBuildError):
    pass


def reject(code: str) -> NoReturn:
    raise ReleaseBuildError(code)


def blocked(code: str) -> NoReturn:
    raise ReleaseBuildBlocked(code)


@dataclass(frozen=True)
class BuildRequest:
    source_sha: str
    output_dir: Path
    certificate: Path
    provision: Path
    store: Path
    alias: str
    expected_leaf_sha256: str
    deveco: Path
    dependency_cache: Path
    hvigor_cache: Path


@dataclass(frozen=True)
class ToolPaths:
    hvigor: Path
    node: Path
    java: Path
    provision_sign_tool: Path
    hap_sign_tool: Path
    llvm_nm: Path


def tools(deveco: Path) -> ToolPaths:
    result = ToolPaths(
        hvigor=deveco / "tools/hvigor/bin/hvigorw",
        node=deveco / "tools/node/bin/node",
        java=deveco / "jbr/Contents/Home/bin/java",
        provision_sign_tool=deveco / "sdk/default/hms/toolchains/lib/Provisionsigntool.jar",
        hap_sign_tool=deveco / "sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar",
        llvm_nm=deveco / "sdk/default/openharmony/native/llvm/bin/llvm-nm",
    )
    for path in result.__dict__.values():
        try:
            status = path.lstat()
        except OSError:
            reject("release-tool-missing")
        if path.is_symlink() or not stat.S_ISREG(status.st_mode) or status.st_size < 1:
            reject("release-tool-unsafe")
    for path in (result.hvigor, result.node, result.java, result.llvm_nm):
        if not os.access(path, os.X_OK):
            reject("release-tool-not-executable")
    return result


def hash_file(path: Path) -> str:
    try:
        status = path.lstat()
    except OSError:
        reject("file-missing")
    if path.is_symlink() or not stat.S_ISREG(status.st_mode) or status.st_size < 1:
        reject("file-unsafe")
    digest = hashlib.sha256()
    try:
        with path.open("rb") as source:
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(chunk)
    except OSError:
        reject("file-read")
    return digest.hexdigest()


def canonical(value: Any) -> bytes:
    try:
        raw = json.dumps(
            value, ensure_ascii=True, allow_nan=False, sort_keys=True, separators=(",", ":")
        )
    except (TypeError, ValueError):
        reject("receipt-json")
    return (raw + "\n").encode("utf-8")


class SanitizedLog:
    def __init__(self, redactions: Sequence[str]) -> None:
        self.redactions = tuple(sorted({value for value in redactions if value}, key=len, reverse=True))
        self.parts: list[str] = []

    def clean(self, value: str) -> str:
        for secret in self.redactions:
            value = value.replace(secret, "<redacted>")
        return "\n".join(
            "<private-signing-line-redacted>"
            if "storePassword" in line or "keyPassword" in line else line
            for line in value.splitlines()
        )

    def record(self, phase: str, returncode: int, stdout: str, stderr: str) -> None:
        self.parts.append("phase=%s exit=%d" % (phase, returncode))
        if stdout:
            self.parts.append("stdout:\n" + self.clean(stdout))
        if stderr:
            self.parts.append("stderr:\n" + self.clean(stderr))

    def marker(self, value: str) -> None:
        self.parts.append(value)

    def bytes(self) -> bytes:
        return ("\n".join(self.parts).rstrip() + "\n").encode("utf-8")
