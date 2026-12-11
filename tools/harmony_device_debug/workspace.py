"""Deterministic dependency staging, HAP selection, and atomic publication."""

from __future__ import annotations

import ctypes
import errno
import hashlib
import json
import os
import shutil
import stat
import sys
import tempfile
from pathlib import Path, PurePosixPath
from typing import Any, Sequence

from harmony_device_debug.contracts import canonical, directory, hash_file, reject


EXPECTED_SIGNED_HAP = "superconnect-standard.hap"
EXPECTED_UNSIGNED_HAP = "superconnect-standard-unsigned.hap"


def _inside(root: Path, candidate: Path) -> bool:
    try:
        candidate.relative_to(root)
    except ValueError:
        return False
    return True


def _tree_rows(root: Path) -> tuple[list[bytes], int]:
    directory(root, "dependency-cache-missing")
    root = root.resolve()
    rows: list[bytes] = []
    file_count = 0
    for path in sorted(root.rglob("*"), key=lambda item: item.relative_to(root).as_posix()):
        relative = path.relative_to(root).as_posix()
        candidate = PurePosixPath(relative)
        if candidate.is_absolute() or ".." in candidate.parts or not relative:
            reject("dependency-cache-path")
        try:
            status = path.lstat()
        except OSError:
            reject("dependency-cache-file")
        mode = stat.S_IMODE(status.st_mode)
        if stat.S_ISLNK(status.st_mode):
            target = os.readlink(path)
            if not target or os.path.isabs(target):
                reject("dependency-cache-symlink")
            resolved = (path.parent / target).resolve()
            if not _inside(root, resolved) or not resolved.exists():
                reject("dependency-cache-symlink")
            row = ["L", relative, oct(mode), target]
        elif stat.S_ISDIR(status.st_mode):
            row = ["D", relative, oct(mode)]
        elif stat.S_ISREG(status.st_mode):
            if mode & 0o022:
                reject("dependency-cache-writable")
            file_count += 1
            try:
                file_sha256 = hashlib.sha256(path.read_bytes()).hexdigest()
            except OSError:
                reject("dependency-cache-file")
            row = ["F", relative, oct(mode), str(status.st_size), file_sha256]
        else:
            reject("dependency-cache-file")
        rows.append(("\0".join(row) + "\n").encode("utf-8"))
    if file_count < 1:
        reject("dependency-cache-empty")
    return rows, file_count


def tree_identity(root: Path) -> dict[str, object]:
    rows, file_count = _tree_rows(root)
    digest = hashlib.sha256()
    for row in rows:
        digest.update(row)
    return {
        "treeSha256": digest.hexdigest(),
        "fileCount": file_count,
        "entryCount": len(rows),
    }


def _strict_json(path: Path, code: str) -> dict[str, Any]:
    def unique(pairs: Sequence[tuple[str, Any]]) -> dict[str, Any]:
        result: dict[str, Any] = {}
        for key, value in pairs:
            if key in result:
                reject(code)
            result[key] = value
        return result

    try:
        value = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique)
    except (OSError, UnicodeError, json.JSONDecodeError):
        reject(code)
    if not isinstance(value, dict):
        reject(code)
    return value


def _registry_integrities(lock: dict[str, Any], code: str) -> dict[str, str]:
    packages = lock.get("packages")
    if not isinstance(packages, dict):
        reject(code)
    result: dict[str, str] = {}
    for name, value in packages.items():
        if not isinstance(name, str) or not isinstance(value, dict):
            reject(code)
        if not name.startswith("@ohos/"):
            continue
        integrity = value.get("integrity")
        if not isinstance(integrity, str) or not integrity.startswith("sha512-"):
            reject(code)
        result[name] = integrity
    return result


def stage_dependency_tree(live_root: Path, worktree: Path) -> dict[str, object]:
    """Copy an ignored canonical cache and bind it to the exact source lockfiles."""

    source = live_root / "harmony/oh_modules"
    destination = worktree / "harmony/oh_modules"
    if destination.exists() or destination.is_symlink():
        reject("dependency-destination-not-new")
    source_identity = tree_identity(source)
    cache_lock = _strict_json(source / ".ohpm/lock.json5", "dependency-cache-lock")
    source_lock_path = worktree / "harmony/oh-package-lock.json5"
    entry_lock_path = worktree / "harmony/entry/oh-package-lock.json5"
    source_lock = _strict_json(source_lock_path, "dependency-source-lock")
    if _registry_integrities(cache_lock, "dependency-cache-lock") != _registry_integrities(
        source_lock, "dependency-source-lock"
    ):
        reject("dependency-lock-binding")
    try:
        shutil.copytree(source, destination, symlinks=True, copy_function=shutil.copy2)
    except OSError:
        reject("dependency-copy-failed")
    copied_identity = tree_identity(destination)
    if copied_identity != source_identity:
        reject("dependency-copy-binding")
    return {
        "source": "LOCAL_CANONICAL_CACHE_COPY",
        "treeSha256": source_identity["treeSha256"],
        "fileCount": source_identity["fileCount"],
        "entryCount": source_identity["entryCount"],
        "rootLockSha256": hash_file(source_lock_path),
        "entryLockSha256": hash_file(entry_lock_path),
        "status": "STAGED_AND_LOCK_BOUND",
    }


def verify_dependency_tree(worktree: Path, evidence: dict[str, object]) -> None:
    observed = tree_identity(worktree / "harmony/oh_modules")
    if any(
        observed[key] != evidence[key] for key in ("treeSha256", "fileCount", "entryCount")
    ):
        reject("dependency-tree-changed")


def select_signed_hap(output_root: Path) -> tuple[Path, dict[str, object]]:
    candidates = sorted(output_root.rglob("*.hap")) if output_root.exists() else []
    for path in candidates:
        try:
            status = path.lstat()
        except OSError:
            reject("debug-hap-file")
        if path.is_symlink() or not stat.S_ISREG(status.st_mode) or status.st_size < 1:
            reject("debug-hap-file")
    by_name = {path.name: path for path in candidates}
    if len(by_name) != len(candidates):
        reject("debug-hap-duplicate-name")
    if EXPECTED_SIGNED_HAP not in by_name:
        reject("signed-debug-hap-missing")
    allowed = {EXPECTED_SIGNED_HAP, EXPECTED_UNSIGNED_HAP}
    if set(by_name) - allowed:
        reject("unexpected-debug-hap")
    signed = by_name[EXPECTED_SIGNED_HAP]
    unsigned = by_name.get(EXPECTED_UNSIGNED_HAP)
    evidence: dict[str, object] = {
        "signedFile": signed.name,
        "signedSha256": hash_file(signed),
        "unsignedCompanion": "ABSENT",
    }
    if unsigned is not None:
        evidence["unsignedCompanion"] = {
            "file": unsigned.name,
            "sha256": hash_file(unsigned),
            "size": unsigned.stat().st_size,
            "status": "ACCOUNTED_NOT_PUBLISHED",
        }
    return signed, evidence


def _write_new(path: Path, raw: bytes) -> None:
    descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(descriptor, "wb") as target:
        target.write(raw)
        target.flush()
        os.fsync(target.fileno())


def _rename_no_replace(source: Path, destination: Path) -> None:
    libc = ctypes.CDLL(None, use_errno=True)
    encoded_source, encoded_destination = os.fsencode(source), os.fsencode(destination)
    if sys.platform == "darwin" and hasattr(libc, "renameatx_np"):
        operation = libc.renameatx_np
        operation.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
        result = operation(-2, encoded_source, -2, encoded_destination, 0x00000004)
    elif hasattr(libc, "renameat2"):
        operation = libc.renameat2
        operation.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
        result = operation(-100, encoded_source, -100, encoded_destination, 0x1)
    else:
        reject("atomic-no-replace-unavailable")
    if result != 0:
        error = ctypes.get_errno()
        reject("output-must-be-new" if error in (errno.EEXIST, errno.ENOTEMPTY) else "atomic-publish-failed")


def publish_complete_output(
    output: Path,
    artifact_name: str,
    artifact_raw: bytes,
    log_raw: bytes,
    receipt: dict[str, object],
) -> None:
    if not output.is_absolute():
        reject("output-absolute-path")
    directory(output.parent, "output-parent")
    if output.exists() or output.is_symlink():
        reject("output-must-be-new")
    stage = Path(tempfile.mkdtemp(prefix=".superconnect-harmony-debug-output.", dir=output.parent))
    stage.chmod(0o700)
    published = False
    try:
        _write_new(stage / artifact_name, artifact_raw)
        _write_new(stage / "build.raw.log", log_raw)
        _write_new(stage / "build-receipt-v1.json", canonical(receipt))
        descriptor = os.open(stage, os.O_RDONLY)
        try:
            os.fsync(descriptor)
        finally:
            os.close(descriptor)
        _rename_no_replace(stage, output)
        published = True
        parent_descriptor = os.open(output.parent, os.O_RDONLY)
        try:
            os.fsync(parent_descriptor)
        finally:
            os.close(parent_descriptor)
    except OSError:
        reject("output-publish-failed")
    finally:
        if not published:
            shutil.rmtree(stage, ignore_errors=True)


__all__ = [
    "publish_complete_output",
    "select_signed_hap",
    "stage_dependency_tree",
    "tree_identity",
    "verify_dependency_tree",
]
