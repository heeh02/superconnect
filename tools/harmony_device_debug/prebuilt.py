"""Receipt binding for exact-source Core and commercial prebuilt archives."""

from __future__ import annotations

import hashlib
import os
import stat
import subprocess
from pathlib import Path

from harmony_device_debug.contracts import (
    CORE_PROFILE,
    CORE_VARIANT,
    TARGET,
    canonical,
    hash_file,
    reject,
    strict_json_bytes,
)


def pinned_rust_llvm_nm(
    worktree: Path, environment: dict[str, str]
) -> Path:
    wrapper = worktree / "tools/with-rust-toolchain.sh"

    def output(*arguments: str) -> str:
        try:
            result = subprocess.run(
                [str(wrapper), *arguments],
                cwd=worktree,
                env=environment,
                check=False,
                capture_output=True,
                text=True,
                timeout=60,
            )
        except (OSError, subprocess.TimeoutExpired):
            reject("commercial-symbol-tool-failed")
        if result.returncode != 0:
            reject("commercial-symbol-tool-failed")
        return result.stdout.rstrip("\r\n")

    sysroot_value = output("rustc", "--print", "sysroot")
    version = output("rustc", "-vV")
    hosts = [
        line.removeprefix("host: ") for line in version.splitlines()
        if line.startswith("host: ")
    ]
    sysroot = Path(sysroot_value)
    if not sysroot.is_absolute() or len(hosts) != 1 or not hosts[0]:
        reject("commercial-symbol-tool-identity")
    tool = sysroot / "lib/rustlib" / hosts[0] / "bin/llvm-nm"
    try:
        status_value = tool.lstat()
    except OSError:
        reject("commercial-symbol-tool-missing")
    if (
        tool.is_symlink()
        or not stat.S_ISREG(status_value.st_mode)
        or status_value.st_size < 1
        or not os.access(tool, os.X_OK)
    ):
        reject("commercial-symbol-tool-unsafe")
    return tool


def core_receipt(
    receipt_path: Path,
    archive: Path,
    manifest: Path,
    *,
    source_sha: str,
    source_tree: str,
) -> dict[str, object]:
    try:
        raw = receipt_path.read_bytes()
    except OSError:
        reject("core-receipt-missing")
    document = strict_json_bytes(raw, "core-receipt-json")
    if raw != canonical(document):
        reject("core-receipt-not-canonical")
    if document.get("contract") != {
        "name": "superconnect.core-ffi-receipt", "version": 1,
    }:
        reject("core-receipt-contract")
    source, build, artifact = (
        document.get("source"), document.get("build"), document.get("artifact")
    )
    if (
        not isinstance(source, dict)
        or source.get("gitSha") != source_sha
        or source.get("gitTree") != source_tree
        or source.get("dirty") is not False
    ):
        reject("core-receipt-source-binding")
    if (
        not isinstance(build, dict)
        or build.get("target") != TARGET
        or build.get("profile") != CORE_PROFILE
        or build.get("variant") != CORE_VARIANT
        or build.get("rustVersion") != "1.97.1"
    ):
        reject("core-receipt-build-binding")
    if (
        not isinstance(artifact, dict)
        or artifact.get("file") != archive.name
        or artifact.get("sha256") != hash_file(archive)
        or artifact.get("size") != archive.stat().st_size
    ):
        reject("core-receipt-artifact-binding")
    manifest_sha256 = hash_file(manifest)
    inputs = document.get("inputs")
    if not isinstance(inputs, dict) or inputs.get("abiManifestSha256") != manifest_sha256:
        reject("core-receipt-manifest-binding")
    return {
        "archiveSha256": artifact["sha256"],
        "abiManifestSha256": manifest_sha256,
        "receiptSha256": hashlib.sha256(raw).hexdigest(),
        "receiptStatus": "VERIFIED",
        "sourceGitSha": source_sha,
        "target": TARGET,
        "profile": CORE_PROFILE,
        "variant": CORE_VARIANT,
    }


def commercial_archive_evidence(
    archive: Path,
    *,
    source_sha: str,
    source_tree: str,
    symbols_stdout: str,
    cargo_manifest: Path,
    cargo_lock: Path,
    build_script: Path,
    public_header: Path,
    rust_toolchain: Path,
    symbol_tool: Path,
) -> dict[str, object]:
    if archive.name != "libsuperconnect_commercial.a":
        reject("commercial-archive-name")
    try:
        archive_status = archive.lstat()
    except OSError:
        reject("commercial-archive-missing")
    if (
        archive.is_symlink()
        or not stat.S_ISREG(archive_status.st_mode)
        or archive_status.st_size < 1
    ):
        reject("commercial-archive-unsafe")
    archive_sha256 = hash_file(archive)
    symbols = [line.strip() for line in symbols_stdout.splitlines() if line.strip()]
    normalized = [
        symbol[1:] if symbol.startswith("_sc_") else symbol for symbol in symbols
    ]
    required = "sc_commercial_grant_verify_v1"
    if normalized.count(required) != 1:
        reject("commercial-verify-symbol")
    forbidden = (
        "sc_record_", "sc_session_", "sc_secure_connection_",
        "sc_capability_", "sc_frame_",
    )
    if any(symbol.startswith(forbidden) for symbol in normalized):
        reject("commercial-core-symbol-leak")
    return {
        "archiveSha256": archive_sha256,
        "archiveSize": archive.stat().st_size,
        "archiveFile": archive.name,
        "receiptStatus": "VERIFIED",
        "sourceGitSha": source_sha,
        "sourceGitTree": source_tree,
        "target": TARGET,
        "profile": CORE_PROFILE,
        "verifySymbol": required,
        "symbolToolSha256": hash_file(symbol_tool),
        "coreSymbolLeak": False,
        "inputs": {
            "cargoManifestSha256": hash_file(cargo_manifest),
            "cargoLockSha256": hash_file(cargo_lock),
            "buildScriptSha256": hash_file(build_script),
            "publicHeaderSha256": hash_file(public_header),
            "rustToolchainSha256": hash_file(rust_toolchain),
        },
    }


__all__ = ["commercial_archive_evidence", "core_receipt", "pinned_rust_llvm_nm"]
