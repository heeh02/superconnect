"""Directory-fd based no-follow file operations for private release state."""

from __future__ import annotations

import ctypes
import errno
import os
import stat
import sys
from pathlib import Path

from harmony_release_build.contracts import blocked, reject


def open_parent(path: Path, *, private: bool) -> tuple[int, str]:
    if not path.is_absolute() or path.name in ("", ".", ".."):
        reject("secure-path-absolute")
    descriptor = os.open("/", os.O_RDONLY | getattr(os, "O_DIRECTORY", 0))
    try:
        for component in path.parent.parts[1:]:
            next_descriptor = os.open(
                component,
                os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0),
                dir_fd=descriptor,
            )
            os.close(descriptor)
            descriptor = next_descriptor
        status = os.fstat(descriptor)
        if not stat.S_ISDIR(status.st_mode):
            reject("secure-parent-directory")
        if private and (
            status.st_uid != os.geteuid() or stat.S_IMODE(status.st_mode) & 0o077
        ):
            reject("secure-parent-private")
        return descriptor, path.name
    except Exception:
        os.close(descriptor)
        raise


def open_regular_at(parent: int, name: str, flags: int) -> tuple[int, os.stat_result]:
    descriptor = os.open(
        name, flags | getattr(os, "O_CLOEXEC", 0) | getattr(os, "O_NOFOLLOW", 0),
        dir_fd=parent,
    )
    status = os.fstat(descriptor)
    if not stat.S_ISREG(status.st_mode):
        os.close(descriptor)
        reject("secure-file-regular")
    return descriptor, status


def unlink_identity(parent: int, name: str, identity: tuple[int, int]) -> None:
    descriptor, status = open_regular_at(parent, name, os.O_RDONLY)
    os.close(descriptor)
    if (status.st_dev, status.st_ino) != identity:
        blocked("secure-unlink-identity")
    try:
        os.unlink(name, dir_fd=parent)
        os.fsync(parent)
    except OSError:
        blocked("secure-unlink-failed")


def rename_no_replace(
    source_parent: int, source_name: str, destination_parent: int, destination_name: str
) -> None:
    libc = ctypes.CDLL(None, use_errno=True)
    source, destination = os.fsencode(source_name), os.fsencode(destination_name)
    if sys.platform == "darwin" and hasattr(libc, "renameatx_np"):
        operation = libc.renameatx_np
        operation.argtypes = [
            ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint,
        ]
        result = operation(source_parent, source, destination_parent, destination, 0x4)
    elif hasattr(libc, "renameat2"):
        operation = libc.renameat2
        operation.argtypes = [
            ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint,
        ]
        result = operation(source_parent, source, destination_parent, destination, 0x1)
    else:
        blocked("atomic-no-replace-unavailable")
    if result != 0:
        code = ctypes.get_errno()
        reject("output-must-be-new" if code in (errno.EEXIST, errno.ENOTEMPTY)
               else "atomic-publish-failed")
