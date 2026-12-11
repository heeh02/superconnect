#!/usr/bin/env python3
"""Darwin anonymous staging and fd-based no-replace publication."""

from __future__ import annotations

import ctypes
import errno
import os
import secrets
import stat
import sys
from pathlib import Path
from typing import NoReturn, Tuple


TEMP_PREFIX = ".core-abi-product-behavior."


class ProductPosixError(Exception):
    def __init__(self, code: str, detail: str) -> None:
        super().__init__(f"{code}: {detail}")
        self.code = code
        self.detail = detail


def reject(code: str, detail: str) -> NoReturn:
    raise ProductPosixError(code, detail)


def _close(descriptor: int | None) -> None:
    if descriptor is None:
        return
    try:
        os.close(descriptor)
    except OSError:
        pass


def create_anonymous_staging(
    parent: Path, expected_device: int, expected_inode: int
) -> Tuple[int, int]:
    """Return anchored parent and anonymous 0600 file descriptors on Darwin."""
    if sys.platform != "darwin":
        reject("platform-host", "POSIX product publication is supported only on macOS")
    parent_fd = None
    stage_fd = None
    temp_fd = None
    stage_name = TEMP_PREFIX + secrets.token_hex(16)
    try:
        flags = os.O_RDONLY | os.O_DIRECTORY | getattr(os, "O_NOFOLLOW", 0)
        parent_fd = os.open(parent, flags)
        opened = os.fstat(parent_fd)
        if (opened.st_dev, opened.st_ino) != (expected_device, expected_inode):
            reject("output-anchor", "opened parent differs from captured parent")
        if any(name.startswith(TEMP_PREFIX) for name in os.listdir(parent_fd)):
            reject(
                "output-quarantine",
                f"manual cleanup required for {TEMP_PREFIX}* in anchored output parent",
            )
        os.mkdir(stage_name, mode=0o700, dir_fd=parent_fd)
        stage_fd = os.open(stage_name, flags, dir_fd=parent_fd)
        os.fchmod(stage_fd, 0o700)
        lexical = os.stat(stage_name, dir_fd=parent_fd, follow_symlinks=False)
        staged = os.fstat(stage_fd)
        if ((lexical.st_dev, lexical.st_ino) != (staged.st_dev, staged.st_ino)
                or not stat.S_ISDIR(staged.st_mode)):
            reject("output-anchor", "private staging directory identity changed")
        temp_fd = os.open(
            "payload", os.O_RDWR | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=stage_fd
        )
        os.fchmod(temp_fd, 0o600)
        os.unlink("payload", dir_fd=stage_fd)
        if os.fstat(temp_fd).st_nlink != 0:
            reject("output-anchor", "temporary payload did not become anonymous")
        os.rmdir(stage_name, dir_fd=parent_fd)
        _close(stage_fd)
        return parent_fd, temp_fd
    except ProductPosixError as error:
        retained = False
        if parent_fd is not None:
            try:
                retained = stage_name in os.listdir(parent_fd)
            except OSError:
                retained = True
        _close(temp_fd)
        _close(stage_fd)
        _close(parent_fd)
        if retained and error.code != "output-quarantine":
            reject(
                "output-quarantine",
                f"{error.detail}; {stage_name} requires manual removal",
            )
        raise
    except OSError as error:
        retained = False
        if parent_fd is not None:
            try:
                retained = stage_name in os.listdir(parent_fd)
            except OSError:
                retained = True
        _close(temp_fd)
        _close(stage_fd)
        _close(parent_fd)
        if retained:
            reject(
                "output-quarantine",
                f"private staging failed and {stage_name} requires manual removal: {error}",
            )
        reject("output-write", str(error))


def clone_noreplace(source_fd: int, parent_fd: int, destination: str) -> None:
    """Atomically clone the validated anonymous fd; destination must be absent."""
    if sys.platform != "darwin":
        reject("platform-host", "fclonefileat publication requires macOS")
    library = ctypes.CDLL(None, use_errno=True)
    clone = library.fclonefileat
    clone.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint32]
    clone.restype = ctypes.c_int
    if clone(source_fd, parent_fd, os.fsencode(destination), 0) == 0:
        return
    number = ctypes.get_errno()
    if number == errno.EEXIST:
        raise FileExistsError(number, os.strerror(number), destination)
    raise OSError(number, os.strerror(number), destination)
