"""Dirfd-bound material snapshots, stream secret scans, redaction, and zeroization."""

from __future__ import annotations

import hashlib
import io
import os
import stat
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Sequence

from harmony_release_build.contracts import ReleaseBuildBlocked, ReleaseBuildError, blocked, reject
from harmony_release_build.securefs import open_parent, open_regular_at, unlink_identity


MAX_RAW_LOG_BYTES = 16 * 1024 * 1024
MAX_MATERIAL_BYTES = 16 * 1024 * 1024


@dataclass(frozen=True)
class MaterialSnapshot:
    original: Path
    snapshot: Path
    raw_sha256: str
    size: int
    device: int
    inode: int
    mtime_ns: int
    ctime_ns: int
    source_uid: int
    source_mode: int
    source_nlink: int
    suffix: str
    private: bool
    source_parent_fd: int
    source_name: str
    snapshot_fd: int
    snapshot_parent_fd: int
    snapshot_name: str
    snapshot_device: int
    snapshot_inode: int
    snapshot_mtime_ns: int
    snapshot_ctime_ns: int
    snapshot_uid: int
    snapshot_mode: int
    snapshot_nlink: int


def _copy_hash(source: int, destination: int | None = None) -> tuple[str, int]:
    digest, total = hashlib.sha256(), 0
    buffer = bytearray(1024 * 1024)
    reader = io.FileIO(source, "rb", closefd=False)
    try:
        while True:
            count = reader.readinto(buffer)
            if not count:
                break
            view = memoryview(buffer)[:count]
            digest.update(view)
            total += count
            if destination is not None:
                while view:
                    written = os.write(destination, view)
                    if written < 1:
                        reject("material-copy")
                    view = view[written:]
    except OSError:
        reject("material-copy")
    finally:
        for index in range(len(buffer)):
            buffer[index] = 0
    return digest.hexdigest(), total


def _open_material(source: Path, suffix: str, private: bool) -> tuple[int, int, os.stat_result]:
    if not source.is_absolute() or source.suffix.lower() != suffix:
        reject("material-path")
    parent = descriptor = -1
    try:
        parent, name = open_parent(source, private=private)
        descriptor, status = open_regular_at(parent, name, os.O_RDONLY)
        if (
            status.st_size < 1 or status.st_size > MAX_MATERIAL_BYTES
            or status.st_uid != os.geteuid()
            or private and status.st_nlink != 1
            or private and stat.S_IMODE(status.st_mode) & 0o077
        ):
            reject("material-file")
        return parent, descriptor, status
    except OSError:
        reject("material-path")
    finally:
        if sys.exc_info()[0] is not None:
            if descriptor >= 0:
                os.close(descriptor)
            if parent >= 0:
                os.close(parent)


def _rollback_partial(parent: int, name: str, descriptor: int) -> bool:
    try:
        status = os.fstat(descriptor)
        os.lseek(descriptor, 0, os.SEEK_SET)
        zeros = bytearray(min(1024 * 1024, max(1, status.st_size)))
        remaining = status.st_size
        while remaining:
            written = os.write(descriptor, memoryview(zeros)[:min(len(zeros), remaining)])
            if written < 1:
                return False
            remaining -= written
        os.fsync(descriptor)
        unlink_identity(parent, name, (status.st_dev, status.st_ino))
        for index in range(len(zeros)):
            zeros[index] = 0
        return True
    except Exception:
        return False


def snapshot_material(source: Path, destination: Path, suffix: str, private: bool) -> MaterialSnapshot:
    source_parent, source_fd, before = _open_material(source, suffix, private)
    destination_parent = output = -1
    destination_name = destination.name
    success = False
    try:
        destination_parent, destination_name = open_parent(destination, private=True)
        output = os.open(
            destination_name,
            os.O_RDWR | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0),
            0o600, dir_fd=destination_parent,
        )
        digest, size = _copy_hash(source_fd, output)
        after = os.fstat(source_fd)
        if (
            size != before.st_size or after.st_size != before.st_size
            or after.st_dev != before.st_dev or after.st_ino != before.st_ino
            or after.st_mtime_ns != before.st_mtime_ns
        ):
            reject("material-source-changed-during-snapshot")
        os.fsync(output)
        os.fsync(destination_parent)
        snapshot_status = os.fstat(output)
        if (
            not stat.S_ISREG(snapshot_status.st_mode)
            or snapshot_status.st_uid != os.geteuid()
            or stat.S_IMODE(snapshot_status.st_mode) & 0o077
            or snapshot_status.st_nlink != 1
            or snapshot_status.st_size != size
        ):
            reject("material-snapshot-identity")
        success = True
        return MaterialSnapshot(
            original=source, snapshot=destination, raw_sha256=digest, size=size,
            device=before.st_dev, inode=before.st_ino, mtime_ns=before.st_mtime_ns,
            ctime_ns=before.st_ctime_ns, source_uid=before.st_uid,
            source_mode=stat.S_IMODE(before.st_mode), source_nlink=before.st_nlink,
            suffix=suffix, private=private, source_parent_fd=source_parent,
            source_name=source.name, snapshot_fd=output,
            snapshot_parent_fd=destination_parent, snapshot_name=destination_name,
            snapshot_device=snapshot_status.st_dev, snapshot_inode=snapshot_status.st_ino,
            snapshot_mtime_ns=snapshot_status.st_mtime_ns,
            snapshot_ctime_ns=snapshot_status.st_ctime_ns, snapshot_uid=snapshot_status.st_uid,
            snapshot_mode=stat.S_IMODE(snapshot_status.st_mode),
            snapshot_nlink=snapshot_status.st_nlink,
        )
    finally:
        os.close(source_fd)
        rollback_failed = False
        if not success and output >= 0 and destination_parent >= 0:
            rollback_failed = not _rollback_partial(
                destination_parent, destination_name, output
            )
        if output >= 0 and not success:
            os.close(output)
        if destination_parent >= 0 and not success:
            os.close(destination_parent)
        if not success:
            os.close(source_parent)
        if rollback_failed:
            blocked("material-snapshot-rollback")


def verify_original_material(value: MaterialSnapshot) -> None:
    descriptor = -1
    try:
        descriptor, status = open_regular_at(
            value.source_parent_fd, value.source_name, os.O_RDONLY
        )
        digest, size = _copy_hash(descriptor)
        after = os.fstat(descriptor)
    finally:
        if descriptor >= 0:
            os.close(descriptor)
    expected = (
        value.device, value.inode, value.size, value.mtime_ns, value.ctime_ns,
        value.source_uid, value.source_mode, value.source_nlink,
    )
    observed = [(
        item.st_dev, item.st_ino, item.st_size, item.st_mtime_ns, item.st_ctime_ns,
        item.st_uid, stat.S_IMODE(item.st_mode), item.st_nlink,
    ) for item in (status, after)]
    if digest != value.raw_sha256 or size != value.size or any(item != expected for item in observed):
        reject("material-source-changed")


def verify_material_snapshot(value: MaterialSnapshot) -> None:
    descriptor = -1
    try:
        descriptor, before = open_regular_at(
            value.snapshot_parent_fd, value.snapshot_name, os.O_RDONLY
        )
        named = before
        retained_before = os.fstat(value.snapshot_fd)
        position = os.lseek(value.snapshot_fd, 0, os.SEEK_CUR)
        os.lseek(value.snapshot_fd, 0, os.SEEK_SET)
        try:
            digest, size = _copy_hash(value.snapshot_fd)
        finally:
            os.lseek(value.snapshot_fd, position, os.SEEK_SET)
        retained_after = os.fstat(value.snapshot_fd)
    except OSError:
        reject("material-snapshot-changed")
    finally:
        if descriptor >= 0:
            os.close(descriptor)
    expected = (
        value.snapshot_device, value.snapshot_inode, value.size,
        value.snapshot_mtime_ns, value.snapshot_ctime_ns, value.snapshot_uid,
        value.snapshot_mode, value.snapshot_nlink,
    )
    for observed in (named, retained_before, retained_after):
        actual = (
            observed.st_dev, observed.st_ino, observed.st_size,
            observed.st_mtime_ns, observed.st_ctime_ns, observed.st_uid,
            stat.S_IMODE(observed.st_mode), observed.st_nlink,
        )
        if not stat.S_ISREG(observed.st_mode) or actual != expected:
            reject("material-snapshot-changed")
    if digest != value.raw_sha256 or size != value.size:
        reject("material-snapshot-changed")


def close_material(value: MaterialSnapshot) -> None:
    failed = False
    for descriptor in (
        value.source_parent_fd, value.snapshot_parent_fd, value.snapshot_fd,
    ):
        try:
            os.close(descriptor)
        except OSError:
            failed = True
    if failed:
        blocked("material-parent-close")


def wipe_material_snapshot(value: MaterialSnapshot) -> None:
    """Wipe the retained snapshot inode even if its private directory name was replaced."""
    name_binding_failed = False
    suspicious_links = False
    metadata_tampered = False
    try:
        status = os.fstat(value.snapshot_fd)
        actual = (
            status.st_dev, status.st_ino, status.st_size,
            status.st_mtime_ns, status.st_ctime_ns, status.st_uid,
            stat.S_IMODE(status.st_mode), status.st_nlink,
        )
        expected = (
            value.snapshot_device, value.snapshot_inode, value.size,
            value.snapshot_mtime_ns, value.snapshot_ctime_ns, value.snapshot_uid,
            value.snapshot_mode, value.snapshot_nlink,
        )
        if (
            not stat.S_ISREG(status.st_mode)
            or (status.st_dev, status.st_ino)
            != (value.snapshot_device, value.snapshot_inode)
        ):
            blocked("material-snapshot-identity")
        metadata_tampered = actual != expected
        suspicious_links = status.st_nlink != value.snapshot_nlink
        named = -1
        try:
            named, named_status = open_regular_at(
                value.snapshot_parent_fd, value.snapshot_name, os.O_RDONLY
            )
            if (
                (named_status.st_dev, named_status.st_ino)
                == (value.snapshot_device, value.snapshot_inode)
            ):
                unlink_identity(
                    value.snapshot_parent_fd, value.snapshot_name,
                    (value.snapshot_device, value.snapshot_inode),
                )
            else:
                name_binding_failed = True
        except (OSError, ReleaseBuildError):
            name_binding_failed = True
        finally:
            if named >= 0:
                os.close(named)
        wipe_length = max(value.size, min(status.st_size, MAX_MATERIAL_BYTES))
        os.ftruncate(value.snapshot_fd, wipe_length)
        os.lseek(value.snapshot_fd, 0, os.SEEK_SET)
        zeros = bytearray(min(1024 * 1024, max(1, wipe_length)))
        remaining = wipe_length
        try:
            while remaining:
                written = os.write(
                    value.snapshot_fd, memoryview(zeros)[:min(len(zeros), remaining)]
                )
                if written < 1:
                    blocked("material-snapshot-cleanup")
                remaining -= written
            os.fsync(value.snapshot_fd)
        finally:
            for index in range(len(zeros)):
                zeros[index] = 0
    except ReleaseBuildBlocked:
        raise
    except OSError:
        blocked("material-snapshot-cleanup")
    if name_binding_failed:
        blocked("material-snapshot-name-binding")
    if suspicious_links:
        blocked("material-snapshot-link-count")
    if metadata_tampered:
        blocked("material-snapshot-metadata")


def wipe_secret_file(path: Path) -> None:
    parent = descriptor = -1
    try:
        parent, name = open_parent(path, private=True)
        try:
            descriptor, status = open_regular_at(parent, name, os.O_WRONLY)
        except FileNotFoundError:
            return
        identity = status.st_dev, status.st_ino
        remaining = status.st_size
        zeros = bytearray(min(1024 * 1024, max(1, remaining)))
        while remaining:
            written = os.write(descriptor, memoryview(zeros)[:min(len(zeros), remaining)])
            if written < 1:
                blocked("secret-cleanup-write")
            remaining -= written
        os.fsync(descriptor)
        unlink_identity(parent, name, identity)
        for index in range(len(zeros)):
            zeros[index] = 0
    except ReleaseBuildBlocked:
        raise
    except OSError:
        blocked("secret-cleanup-failed")
    finally:
        if descriptor >= 0:
            os.close(descriptor)
        if parent >= 0:
            os.close(parent)


def _escaped_secret_patterns(
    secrets: Sequence[bytearray],
) -> tuple[list[bytearray], list[bytearray]]:
    patterns, derived = list(secrets), []
    for secret in secrets:
        escaped = bytearray()
        for byte in secret:
            if byte in (0x22, 0x5C):
                escaped.append(0x5C)
            escaped.append(byte)
        if escaped != secret:
            patterns.append(escaped)
            derived.append(escaped)
        else:
            for index in range(len(escaped)):
                escaped[index] = 0
    return patterns, derived


def _contains_secret(path: Path, secrets: Sequence[bytearray]) -> bool:
    parent = descriptor = -1
    try:
        parent, name = open_parent(path, private=False)
        descriptor, _status = open_regular_at(parent, name, os.O_RDONLY)
        maximum = max((len(value) for value in secrets), default=1)
        buffer = bytearray(1024 * 1024 + maximum - 1)
        reader = io.FileIO(descriptor, "rb", closefd=False)
        carry = 0
        while True:
            count = reader.readinto(memoryview(buffer)[carry:])
            if not count:
                return False
            total = carry + count
            if any(buffer.find(secret, 0, total) >= 0 for secret in secrets if secret):
                return True
            carry = min(maximum - 1, total)
            if carry:
                buffer[:carry] = buffer[total - carry:total]
    finally:
        if "buffer" in locals():
            for index in range(len(buffer)):
                buffer[index] = 0
        if descriptor >= 0:
            os.close(descriptor)
        if parent >= 0:
            os.close(parent)


def sanitize_raw_log(path: Path, secrets: Sequence[bytearray], redactions: Sequence[str]) -> str:
    parent = descriptor = -1
    try:
        parent, name = open_parent(path, private=True)
        descriptor, status = open_regular_at(parent, name, os.O_RDONLY)
        if status.st_size > MAX_RAW_LOG_BYTES:
            reject("raw-log-too-large")
        buffer = bytearray(status.st_size)
        reader = io.FileIO(descriptor, "rb", closefd=False)
        offset = 0
        while offset < len(buffer):
            count = reader.readinto(memoryview(buffer)[offset:])
            if not count:
                break
            offset += count
        if offset != len(buffer):
            blocked("raw-log-read")
    finally:
        if descriptor >= 0:
            os.close(descriptor)
        if parent >= 0:
            os.close(parent)
    patterns, derived = _escaped_secret_patterns(tuple(value for value in secrets if value))
    extras = [bytearray(value.encode()) for value in redactions if value]
    patterns.extend(extras)
    try:
        for pattern in patterns:
            start = 0
            while pattern:
                index = buffer.find(pattern, start)
                if index < 0:
                    break
                buffer[index:index + len(pattern)] = bytearray(b"*" * len(pattern))
                start = index + len(pattern)
        return buffer.decode("utf-8", errors="replace")
    finally:
        for pattern in (*derived, *extras):
            for index in range(len(pattern)):
                pattern[index] = 0
        for index in range(len(buffer)):
            buffer[index] = 0
        wipe_secret_file(path)


def remove_secret_copies(
    root: Path, secrets: Sequence[bytearray], owned: Sequence[Path], *, fail_on_found: bool = True
) -> None:
    patterns, derived = _escaped_secret_patterns(tuple(value for value in secrets if value))
    try:
        found = []
        for path in root.rglob("*"):
            if path.is_symlink() or not path.is_file():
                continue
            if _contains_secret(path, patterns):
                found.append(path)
        for path in sorted(set(found) | set(owned)):
            wipe_secret_file(path)
        for path in root.rglob("*"):
            if path.is_symlink() or not path.is_file():
                continue
            if _contains_secret(path, patterns):
                blocked("secret-copy-remains")
        if found and fail_on_found:
            reject("secret-copy-detected")
    finally:
        for value in derived:
            for index in range(len(value)):
                value[index] = 0
