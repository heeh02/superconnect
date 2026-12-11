"""No-follow stable-file snapshots for Direct v4 release inspection."""

from __future__ import annotations

import hashlib
import os
import stat
from pathlib import Path, PurePosixPath
from typing import Any, Mapping, Optional

from release_manifest import reject, require_string


MAX_ARTIFACT_BYTES = 2 * 1024 * 1024 * 1024
MAX_INSPECTOR_BYTES = 64 * 1024 * 1024
MAX_RECEIPT_BYTES = 4 * 1024 * 1024


def reject_symlink_ancestors(path: Path, code: str) -> None:
    current = path.absolute()
    while True:
        if current.is_symlink():
            reject(code, str(path), "path cannot traverse a symlink")
        if current.parent == current:
            return
        current = current.parent


def safe_bound_path(root: Path, value: Any, path: str) -> Path:
    relative = require_string(value, path)
    candidate = PurePosixPath(relative)
    if candidate.is_absolute() or relative != candidate.as_posix() or any(
        part in {"", ".", ".."} for part in candidate.parts
    ):
        reject(
            "artifact-path",
            path,
            "path must be normalized, relative, and traversal-free",
        )
    base = root.absolute()
    reject_symlink_ancestors(base, "path-symlink")
    current = base
    for part in candidate.parts:
        current /= part
        if current.is_symlink():
            reject("path-symlink", path, "release inputs cannot traverse a symlink")
    try:
        current.absolute().relative_to(base)
    except ValueError:
        reject("artifact-path", path, "release input escapes its set")
    return current


def _identity(value: os.stat_result) -> tuple[int, int, int, int]:
    return value.st_dev, value.st_ino, value.st_size, value.st_mtime_ns


def stable_file(
    path: Path,
    code: str,
    maximum_bytes: Optional[int] = None,
) -> tuple[str, int]:
    reject_symlink_ancestors(path, code)
    try:
        before = path.stat(follow_symlinks=False)
    except OSError as error:
        reject(code, str(path), str(error))
    if (
        not stat.S_ISREG(before.st_mode)
        or before.st_size < 1
        or (maximum_bytes is not None and before.st_size > maximum_bytes)
    ):
        reject(code, str(path), "file type or size is outside the accepted bound")
    flags = (
        os.O_RDONLY
        | getattr(os, "O_CLOEXEC", 0)
        | getattr(os, "O_NOFOLLOW", 0)
    )
    try:
        descriptor = os.open(path, flags)
    except OSError as error:
        reject(code, str(path), str(error))
    digest = hashlib.sha256()
    try:
        opened = os.fstat(descriptor)
        if _identity(opened) != _identity(before) or not stat.S_ISREG(
            opened.st_mode
        ):
            reject(code, str(path), "file identity changed before hashing")
        while True:
            chunk = os.read(descriptor, 1024 * 1024)
            if not chunk:
                break
            digest.update(chunk)
        after_open = os.fstat(descriptor)
    finally:
        os.close(descriptor)
    try:
        after_path = path.stat(follow_symlinks=False)
    except OSError as error:
        reject(code, str(path), str(error))
    if (
        _identity(after_open) != _identity(before)
        or _identity(after_path) != _identity(before)
    ):
        reject(code, str(path), "file changed while it was hashed")
    return digest.hexdigest(), before.st_size


def hash_bound_file(
    root: Path,
    item: Mapping[str, Any],
    path: str,
    maximum_bytes: int,
    code: str = "artifact-hash",
) -> Path:
    candidate = safe_bound_path(root, item["file"], path + ".file")
    digest, size = stable_file(candidate, code, maximum_bytes)
    if (
        item["kind"] != "file"
        or digest != item["sha256"]
        or size != item["sizeBytes"]
    ):
        reject(code, path, "bound bytes or size changed")
    return candidate


def stable_small_bytes(
    path: Path,
    code: str,
    maximum_bytes: int,
) -> tuple[bytes, str, int]:
    """Read one bounded file from the same no-follow descriptor that is hashed."""
    reject_symlink_ancestors(path, code)
    try:
        before = path.stat(follow_symlinks=False)
    except OSError as error:
        reject(code, str(path), str(error))
    if (
        not stat.S_ISREG(before.st_mode)
        or before.st_size < 1
        or before.st_size > maximum_bytes
    ):
        reject(code, str(path), "file type or size is outside the accepted bound")
    flags = os.O_RDONLY | getattr(os, "O_CLOEXEC", 0) | getattr(os, "O_NOFOLLOW", 0)
    try:
        descriptor = os.open(path, flags)
    except OSError as error:
        reject(code, str(path), str(error))
    raw = bytearray()
    try:
        opened = os.fstat(descriptor)
        if _identity(opened) != _identity(before) or not stat.S_ISREG(opened.st_mode):
            reject(code, str(path), "file identity changed before reading")
        while True:
            chunk = os.read(descriptor, min(1024 * 1024, maximum_bytes + 1))
            if not chunk:
                break
            raw.extend(chunk)
            if len(raw) > maximum_bytes:
                reject(code, str(path), "file grew beyond the accepted bound")
        after_open = os.fstat(descriptor)
    finally:
        os.close(descriptor)
    try:
        after_path = path.stat(follow_symlinks=False)
    except OSError as error:
        reject(code, str(path), str(error))
    if (
        _identity(after_open) != _identity(before)
        or _identity(after_path) != _identity(before)
        or len(raw) != before.st_size
    ):
        reject(code, str(path), "file changed while it was read")
    value = bytes(raw)
    return value, hashlib.sha256(value).hexdigest(), len(value)


def snapshot_file(
    source: Path,
    destination: Path,
    code: str,
    maximum_bytes: int,
    *,
    executable: bool = False,
) -> tuple[str, int]:
    expected_digest, expected_size = stable_file(source, code, maximum_bytes)
    flags = (
        os.O_RDONLY
        | getattr(os, "O_CLOEXEC", 0)
        | getattr(os, "O_NOFOLLOW", 0)
    )
    source_fd = -1
    destination_fd = -1
    try:
        source_fd = os.open(source, flags)
        destination_fd = os.open(
            destination,
            os.O_WRONLY
            | os.O_CREAT
            | os.O_EXCL
            | getattr(os, "O_CLOEXEC", 0),
            0o700 if executable else 0o600,
        )
        digest = hashlib.sha256()
        size = 0
        while True:
            chunk = os.read(source_fd, 1024 * 1024)
            if not chunk:
                break
            digest.update(chunk)
            size += len(chunk)
            view = memoryview(chunk)
            while view:
                written = os.write(destination_fd, view)
                if written <= 0:
                    reject(
                        code,
                        str(destination),
                        "stable snapshot write did not advance",
                    )
                view = view[written:]
        os.fsync(destination_fd)
    except OSError as error:
        reject(code, str(source), str(error))
    finally:
        if source_fd >= 0:
            os.close(source_fd)
        if destination_fd >= 0:
            os.close(destination_fd)
    if (digest.hexdigest(), size) != (expected_digest, expected_size):
        reject(
            code,
            str(source),
            "source changed while its stable snapshot was copied",
        )
    if stable_file(source, code, maximum_bytes) != (
        expected_digest,
        expected_size,
    ):
        reject(
            code,
            str(source),
            "source changed after its stable snapshot was copied",
        )
    if stable_file(destination, code, maximum_bytes) != (
        expected_digest,
        expected_size,
    ):
        reject(
            code,
            str(destination),
            "private stable snapshot differs from source",
        )
    return expected_digest, expected_size
