"""Private, atomic, no-replace publication for device-install evidence."""

from __future__ import annotations

import ctypes
import errno
import os
import shutil
import stat
import sys
import tempfile
from pathlib import Path

from harmony_device_install.contracts import canonical, reject


RECEIPT_NAME = "device-install-receipt-v1.json"
LOG_NAME = "device-install.raw.log"


def require_new_output(output: Path) -> None:
    if not output.is_absolute():
        reject("output-absolute-path")
    try:
        parent = output.parent.lstat()
    except OSError:
        reject("output-parent")
    if output.parent.is_symlink() or not stat.S_ISDIR(parent.st_mode):
        reject("output-parent")
    if output.exists() or output.is_symlink():
        reject("output-must-be-new")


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
        operation.argtypes = [
            ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint,
        ]
        result = operation(-2, encoded_source, -2, encoded_destination, 0x00000004)
    elif hasattr(libc, "renameat2"):
        operation = libc.renameat2
        operation.argtypes = [
            ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint,
        ]
        result = operation(-100, encoded_source, -100, encoded_destination, 0x1)
    else:
        reject("atomic-no-replace-unavailable")
    if result != 0:
        error = ctypes.get_errno()
        if error in (errno.EEXIST, errno.ENOTEMPTY):
            reject("output-must-be-new")
        reject("atomic-publish-failed")


def publish(output: Path, log_raw: bytes, receipt: dict[str, object]) -> None:
    require_new_output(output)
    try:
        stage = Path(tempfile.mkdtemp(prefix=".sc-harmony-install.", dir=output.parent))
        stage.chmod(0o700)
    except OSError:
        reject("output-stage")
    published = False
    try:
        _write_new(stage / LOG_NAME, log_raw)
        _write_new(stage / RECEIPT_NAME, canonical(receipt))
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


__all__ = ["LOG_NAME", "RECEIPT_NAME", "publish", "require_new_output"]
