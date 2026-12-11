#!/usr/bin/env python3
"""Reinspect one final signed Android Standard APK with fixed release tools."""

from __future__ import annotations

import hashlib
import json
import os
import platform
import re
import subprocess
from pathlib import Path
from typing import Any, Callable, Mapping, Optional, Protocol, Sequence

from android_core_abi_apk import AndroidCoreAbiApkInspector


PACKAGE_ID = "com.superconnect.receiver"
ROLES = ["receiver", "sender"]
CAPABILITIES = [
    "authenticated-records",
    "connection-recovery",
    "media-projection-source",
    "tcp-receiver",
    "tcp-source",
    "view-only-source",
]
PRODUCT_MARKERS = ["sc_android_standard_composition_v1"]
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
PACKAGE_RE = re.compile(
    r"^package: name='([^']+)' versionCode='([1-9][0-9]*)' versionName='([^']+)'(?: .*)?$",
    re.MULTILINE,
)
SIGNER_RE = re.compile(
    r"^Signer #[0-9]+ certificate SHA-256 digest: ([0-9A-Fa-f:]{64,95})$",
    re.MULTILINE,
)
MAX_APK_BYTES = 512 * 1024 * 1024


class AndroidReleaseArtifactError(Exception):
    def __init__(self, code: str, detail: str) -> None:
        super().__init__(detail)
        self.code = code
        self.detail = detail


def reject(code: str, detail: str) -> None:
    raise AndroidReleaseArtifactError(code, detail)


def pinned_ripgrep_sha256(toolchain_lock: Path) -> str:
    target = {
        ("Darwin", "arm64"): "aarch64-apple-darwin",
        ("Darwin", "x86_64"): "x86_64-apple-darwin",
    }.get((platform.system(), platform.machine()))
    try:
        lock = json.loads(toolchain_lock.read_text(encoding="utf-8"))
        digest = lock["components"]["ripgrep"]["assets"][target]["binarySha256"]
    except (KeyError, OSError, TypeError, json.JSONDecodeError):
        reject("toolchain-lock", "pinned ripgrep identity is unavailable")
    if not isinstance(digest, str) or SHA256_RE.fullmatch(digest) is None:
        reject("toolchain-lock", "pinned ripgrep identity is invalid")
    return digest


Command = Callable[[Sequence[str], Mapping[str, str]], subprocess.CompletedProcess[str]]


def _command(arguments: Sequence[str], environment: Mapping[str, str]) -> subprocess.CompletedProcess[str]:
    try:
        return subprocess.run(
            list(arguments),
            check=False,
            capture_output=True,
            text=True,
            encoding="utf-8",
            env=dict(environment),
            timeout=900,
        )
    except (OSError, subprocess.TimeoutExpired, UnicodeError) as error:
        reject("tool-execution", str(error))


def _tool(path: Path, name: str) -> Path:
    value = path.absolute()
    if value.is_symlink() or not value.is_file() or not os.access(value, os.X_OK):
        reject("tool", "%s is unavailable or unsafe" % name)
    return value


def _snapshot(path: Path) -> tuple[bytes, str, tuple[int, int, int, int]]:
    value = path.absolute()
    if value.is_symlink() or not value.is_file() or value.suffix.lower() != ".apk":
        reject("apk", "expected one non-symlink APK")
    before = value.stat()
    if before.st_size < 1 or before.st_size > MAX_APK_BYTES:
        reject("apk", "APK size is outside the release bound")
    raw = value.read_bytes()
    after = value.stat()
    identity = (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns)
    if identity != (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns) or len(raw) != before.st_size:
        reject("apk-mutated", "APK changed during snapshot")
    return raw, hashlib.sha256(raw).hexdigest(), identity


class CoreInspector(Protocol):
    def inspect_standard(self, apk: Path) -> dict[str, Any]: ...


class AndroidArtifactVerifier(Protocol):
    def inspect(self, apk: Path) -> dict[str, Any]: ...


class OfficialAndroidArtifactVerifier:
    def __init__(
        self,
        *,
        android_home: Path,
        java_home: Path,
        apksigner: Path,
        aapt2: Path,
        dexdump: Path,
        llvm_nm: Path,
        ripgrep: Path,
        expected_ripgrep_sha256: str,
        composition_gate: Path,
        expected_signer_sha256: str,
        command: Optional[Command] = None,
        core_inspector: Optional[CoreInspector] = None,
    ) -> None:
        if not SHA256_RE.fullmatch(expected_signer_sha256):
            reject("signer-pin", "expected signer must be lowercase SHA-256")
        self.android_home = android_home.absolute()
        if self.android_home.is_symlink() or not self.android_home.is_dir():
            reject("android-sdk", "Android SDK root is unavailable or linked")
        self.java_home = java_home.absolute()
        self.java = _tool(self.java_home / "bin/java", "java")
        self.apksigner = _tool(apksigner, "apksigner")
        self.aapt2 = _tool(aapt2, "aapt2")
        self.dexdump = _tool(dexdump, "dexdump")
        self.llvm_nm = _tool(llvm_nm, "llvm-nm")
        self.ripgrep = _tool(ripgrep, "ripgrep")
        if self.ripgrep.name != "rg":
            reject("tool", "ripgrep executable must be named rg")
        if (SHA256_RE.fullmatch(expected_ripgrep_sha256) is None or
                hashlib.sha256(self.ripgrep.read_bytes()).hexdigest() != expected_ripgrep_sha256):
            reject("tool", "ripgrep differs from the toolchain lock")
        self.composition_gate = _tool(composition_gate, "composition-gate")
        self.expected_signer = expected_signer_sha256
        self.command = command or _command
        self.core = core_inspector or AndroidCoreAbiApkInspector(self.llvm_nm)

    def _environment(self) -> dict[str, str]:
        return {
            "HOME": os.environ.get("HOME", "/tmp"),
            "TMPDIR": os.environ.get("TMPDIR", "/tmp"),
            "LANG": "C",
            "LC_ALL": "C",
            "PATH": "%s:%s:/usr/bin:/bin:/usr/sbin:/sbin" % (
                self.ripgrep.parent, self.java.parent),
            "ANDROID_HOME": str(self.android_home),
            "JAVA_HOME": str(self.java_home),
            "SC_ANDROID_AAPT2": str(self.aapt2),
            "SC_ANDROID_DEXDUMP": str(self.dexdump),
            "SC_ANDROID_NM": str(self.llvm_nm),
        }

    def _run(self, arguments: Sequence[str], code: str) -> str:
        result = self.command(arguments, self._environment())
        if result.returncode != 0:
            reject(code, "release tool rejected the APK")
        if result.stderr.strip():
            reject(code, "release tool produced unexpected stderr")
        return result.stdout

    def _signature(self, apk: Path) -> str:
        output = self._run(
            (str(self.apksigner), "verify", "--verbose", "--print-certs", str(apk)),
            "apk-signature",
        )
        schemes = re.findall(
            r"^Verified using v([23]) scheme \([^\n]+\): true$", output, re.MULTILINE
        )
        signers = {
            value.replace(":", "").lower() for value in SIGNER_RE.findall(output)
        }
        if not schemes or len(signers) != 1:
            reject("apk-signature", "APK requires one v2/v3 release signer")
        signer = next(iter(signers))
        if not SHA256_RE.fullmatch(signer) or signer != self.expected_signer:
            reject("signer-pin", "APK signer differs from the external pin")
        return signer

    def _metadata(self, apk: Path) -> tuple[str, str]:
        output = self._run((str(self.aapt2), "dump", "badging", str(apk)), "apk-metadata")
        match = PACKAGE_RE.search(output)
        if (
            match is None
            or match.group(1) != PACKAGE_ID
            or "application-debuggable" in output
            or "application-label:'Superconnect'" not in output
        ):
            reject("apk-metadata", "package, version, label or debuggable state differs")
        return match.group(3), match.group(2)

    def inspect(self, apk: Path) -> dict[str, Any]:
        apk = apk.absolute()
        _, digest, identity = _snapshot(apk)
        signer = self._signature(apk)
        version, build = self._metadata(apk)
        gate = self._run(("/bin/zsh", str(self.composition_gate), str(apk)), "apk-composition")
        if "ok: Android Standard APK contains one Rust-backed receiver/source composition" not in gate:
            reject("apk-composition", "composition gate success marker is absent")
        core = self.core.inspect_standard(apk)
        descriptors = core.get("artifacts") if isinstance(core, dict) else None
        if (
            not isinstance(descriptors, list)
            or len(descriptors) != 1
            or descriptors[0].get("outerSha256") != digest
            or descriptors[0].get("architecture") != "arm64"
        ):
            reject("core-abi", "APK Core ABI descriptor differs")
        _, final_digest, final_identity = _snapshot(apk)
        if (final_digest, final_identity) != (digest, identity):
            reject("apk-mutated", "APK changed during inspection")
        return {
            "sha256": digest,
            "bundleId": PACKAGE_ID,
            "version": version,
            "build": build,
            "signerSha256": signer,
            "roles": ROLES,
            "capabilities": CAPABILITIES,
            "productMarkers": PRODUCT_MARKERS,
            "coreMemberSha256": descriptors[0]["memberSha256"],
        }
