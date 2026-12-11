#!/usr/bin/env python3
"""Anchored, no-replace publication for final-product behavior sidecars."""

from __future__ import annotations

import ctypes
import hashlib
import os
import secrets
import stat
from pathlib import Path
from typing import NoReturn, Optional, Sequence

from core_abi_product_paths import (
    ComponentIdentity,
    ProductPathError,
    capture_components,
    verify_component_objects,
)
from core_abi_product_posix import (
    TEMP_PREFIX,
    ProductPosixError,
    clone_noreplace,
    create_anonymous_staging,
)


class ProductPublishError(Exception):
    def __init__(self, code: str, path: str, detail: str) -> None:
        super().__init__(f"{code}: {path}: {detail}")
        self.code = code
        self.path = path
        self.detail = detail


def reject(code: str, path: str, detail: str) -> NoReturn:
    raise ProductPublishError(code, path, detail)


def _dispose_windows_handle(kernel, handle) -> None:
    class FileDispositionInfo(ctypes.Structure):
        _fields_ = [("delete_file", ctypes.c_ubyte)]

    dispose = kernel.SetFileInformationByHandle
    dispose.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32]
    dispose.restype = ctypes.c_int
    details = FileDispositionInfo(1)
    if not dispose(handle, 4, ctypes.byref(details), ctypes.sizeof(details)):
        raise OSError(ctypes.get_last_error(), "FileDispositionInfo cleanup failed")


class _WindowsComponentGuard:
    def __init__(self, components: Sequence[ComponentIdentity]) -> None:
        self.handles = []
        kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        create = kernel.CreateFileW
        create.argtypes = [
            ctypes.c_wchar_p, ctypes.c_uint, ctypes.c_uint, ctypes.c_void_p,
            ctypes.c_uint, ctypes.c_uint, ctypes.c_void_p,
        ]
        create.restype = ctypes.c_void_p
        info = kernel.GetFileInformationByHandle
        info.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
        info.restype = ctypes.c_int
        file_id_info = kernel.GetFileInformationByHandleEx
        file_id_info.argtypes = [
            ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32,
        ]
        file_id_info.restype = ctypes.c_int
        close = kernel.CloseHandle
        close.argtypes = [ctypes.c_void_p]
        close.restype = ctypes.c_int
        invalid = ctypes.c_void_p(-1).value
        self.kernel = kernel

        class ByHandleFileInformation(ctypes.Structure):
            _fields_ = [
                ("attributes", ctypes.c_uint), ("creation_low", ctypes.c_uint),
                ("creation_high", ctypes.c_uint), ("access_low", ctypes.c_uint),
                ("access_high", ctypes.c_uint), ("write_low", ctypes.c_uint),
                ("write_high", ctypes.c_uint), ("volume", ctypes.c_uint),
                ("size_high", ctypes.c_uint), ("size_low", ctypes.c_uint),
                ("links", ctypes.c_uint), ("index_high", ctypes.c_uint),
                ("index_low", ctypes.c_uint),
            ]

        class FileIdInfo(ctypes.Structure):
            _fields_ = [
                ("volume", ctypes.c_uint64),
                ("identifier", ctypes.c_ubyte * 16),
            ]

        try:
            for component in components:
                handle = create(
                    str(component.path), 0x20 | 0x80, 0x1 | 0x2, None, 3,
                    0x00200000 | 0x02000000, None,
                )
                if handle == invalid:
                    reject(
                        "output-anchor", "$output",
                        f"CreateFileW failed: {ctypes.get_last_error()}",
                    )
                details = ByHandleFileInformation()
                if not info(handle, ctypes.byref(details)):
                    number = ctypes.get_last_error()
                    close(handle)
                    reject(
                        "output-anchor", "$output",
                        f"GetFileInformationByHandle failed: {number}",
                    )
                if details.attributes & 0x400:
                    close(handle)
                    reject("output-link", "$output", "reparse component is forbidden")
                identity = FileIdInfo()
                if not file_id_info(
                    handle, 18, ctypes.byref(identity), ctypes.sizeof(identity)
                ):
                    number = ctypes.get_last_error()
                    close(handle)
                    reject(
                        "output-anchor", "$output",
                        f"GetFileInformationByHandleEx(FileIdInfo) failed: {number}",
                    )
                file_index = int.from_bytes(bytes(identity.identifier), "little")
                expected = component.identity
                if identity.volume != expected.device or file_index != expected.inode:
                    close(handle)
                    reject(
                        "output-anchor", "$output",
                        f"opened component differs from captured path: {component.path}",
                    )
                self.handles.append(handle)
        except Exception:
            self.close()
            raise

    def close(self) -> None:
        if not self.handles:
            return
        for handle in reversed(self.handles):
            self.kernel.CloseHandle(handle)
        self.handles = []

    @property
    def parent_handle(self):
        return self.handles[-1]


def _write_all(descriptor: int, data: bytes) -> None:
    offset = 0
    while offset < len(data):
        written = os.write(descriptor, data[offset:])
        if written < 1:
            reject("output-write", "$output", "short write")
        offset += written


def _read_all(descriptor: int, expected_size: int) -> bytes:
    os.lseek(descriptor, 0, os.SEEK_SET)
    data = bytearray()
    while len(data) <= expected_size:
        chunk = os.read(descriptor, min(1024 * 1024, expected_size + 1 - len(data)))
        if not chunk:
            break
        data.extend(chunk)
    if len(data) != expected_size:
        reject("output-write", "$output", "temporary bytes differ in size")
    return bytes(data)


class PreparedPublication:
    """A validated temp inode plus an anchored parent; publish is the final mutation."""

    def __init__(self, output: Path, encoded: bytes) -> None:
        self.output = Path(output).absolute()
        self.encoded = encoded
        self.parent_components = ()
        self.parent_fd: Optional[int] = None
        self.windows_guard: Optional[_WindowsComponentGuard] = None
        self.temp_name = TEMP_PREFIX + secrets.token_hex(16) + ".json"
        self.temp_fd: Optional[int] = None
        self.published = False

    def __enter__(self):
        try:
            if (self.output.name in {"", ".", ".."}
                    or self.output.name.startswith(TEMP_PREFIX)):
                reject("output-location", "$output", "invalid output filename")
            self.parent_components = capture_components(
                self.output.parent, code="output-link"
            )
            if self.output.exists() or self.output.is_symlink():
                reject("output-exists", "$output", "output must start absent")
            if not stat.S_ISDIR(self.parent_components[-1].identity.mode):
                reject("output-directory", "$output", "output parent is not a directory")
            if os.name == "nt":
                self.windows_guard = _WindowsComponentGuard(self.parent_components)
                verify_component_objects(self.parent_components, "output-anchor")
                self._check_quarantine_windows()
                self._create_windows_temp()
            else:
                expected = self.parent_components[-1].identity
                self.parent_fd, self.temp_fd = create_anonymous_staging(
                    self.output.parent, expected.device, expected.inode
                )
            self._write_and_validate_temp()
            return self
        except ProductPathError as error:
            self._close_resources()
            reject(error.code, error.path, error.detail)
        except ProductPublishError as error:
            self._abort_and_close(error)
            raise
        except FileExistsError as error:
            failure = ProductPublishError(
                "output-quarantine", "$output", f"temporary reservation raced: {error}"
            )
            self._abort_and_close(failure)
            raise failure
        except ProductPosixError as error:
            failure = ProductPublishError(error.code, "$output", error.detail)
            self._abort_and_close(failure)
            raise failure
        except OSError as error:
            failure = ProductPublishError("output-write", "$output", str(error))
            self._abort_and_close(failure)
            raise failure
        except BaseException as error:
            self._abort_and_close(error)
            raise

    def _check_quarantine_windows(self) -> None:
        if any(item.name.startswith(TEMP_PREFIX) for item in self.output.parent.iterdir()):
            reject(
                "output-quarantine", "$output",
                f"manual cleanup required for {TEMP_PREFIX}* in locked output parent",
            )

    def _create_windows_temp(self) -> None:
        import msvcrt

        path = self.output.parent / self.temp_name
        kernel = self.windows_guard.kernel
        create = kernel.CreateFileW
        # FileRenameInfo requires DELETE on this handle; share=0 keeps the
        # validated temp exclusive until its handle-relative rename or disposal.
        handle = create(
            str(path), 0x80000000 | 0x40000000 | 0x00010000,
            0, None, 1, 0x00000080, None,
        )
        if handle == ctypes.c_void_p(-1).value:
            number = ctypes.get_last_error()
            if number in {80, 183}:
                raise FileExistsError(number, "temporary name exists", path)
            reject("output-write", "$output", f"CreateFileW temporary failed: {number}")
        try:
            self.temp_fd = msvcrt.open_osfhandle(
                handle, os.O_RDWR | getattr(os, "O_BINARY", 0)
            )
        except Exception:
            try:
                _dispose_windows_handle(kernel, handle)
            finally:
                kernel.CloseHandle(handle)
            raise

    def _write_and_validate_temp(self) -> None:
        if self.temp_fd is None:
            reject("output-write", "$output", "temporary descriptor is unavailable")
        if hasattr(os, "fchmod"):
            os.fchmod(self.temp_fd, 0o600)
        os.ftruncate(self.temp_fd, 0)
        os.lseek(self.temp_fd, 0, os.SEEK_SET)
        _write_all(self.temp_fd, self.encoded)
        self._flush_temp()
        self._validate_temp()

    def _flush_temp(self) -> None:
        if os.name != "nt":
            os.fsync(self.temp_fd)
            return
        import msvcrt

        kernel = self.windows_guard.kernel
        flush = kernel.FlushFileBuffers
        flush.argtypes = [ctypes.c_void_p]
        flush.restype = ctypes.c_int
        if not flush(msvcrt.get_osfhandle(self.temp_fd)):
            reject(
                "output-write", "$output",
                f"FlushFileBuffers failed: {ctypes.get_last_error()}",
            )

    def _validate_temp(self) -> None:
        if self.temp_fd is None:
            reject("output-write", "$output", "temporary descriptor is unavailable")
        value = os.fstat(self.temp_fd)
        if not stat.S_ISREG(value.st_mode) or value.st_size != len(self.encoded):
            reject("output-write", "$output", "temporary is not the expected regular file")
        if os.name != "nt" and stat.S_IMODE(value.st_mode) != 0o600:
            reject("output-mode", "$output", "temporary mode must be 0600")
        observed = _read_all(self.temp_fd, len(self.encoded))
        if not hashlib.sha256(observed).digest() == hashlib.sha256(self.encoded).digest():
            reject("output-write", "$output", "temporary bytes differ")

    def publish(self) -> None:
        if self.temp_fd is None:
            reject("output-write", "$output", "publication was not prepared")
        self._validate_temp()
        try:
            verify_component_objects(self.parent_components, "output-anchor")
        except ProductPathError as error:
            reject(error.code, error.path, error.detail)
        try:
            if os.name == "nt":
                self._publish_windows()
                self.published = True
            else:
                clone_noreplace(self.temp_fd, self.parent_fd, self.output.name)
                self.published = True
                os.fsync(self.parent_fd)
                self._verify_posix_publication()
        except FileExistsError:
            reject("output-exists", "$output", "output appeared before publication")
        except OSError as error:
            reject("output-write", "$output", str(error))
        except ProductPosixError as error:
            reject(error.code, "$output", error.detail)

    def _verify_posix_publication(self) -> None:
        anchored_fd = None
        lexical_fd = None
        try:
            verify_component_objects(self.parent_components, "output-anchor")
            flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
            anchored_fd = os.open(self.output.name, flags, dir_fd=self.parent_fd)
            lexical_fd = os.open(self.output, flags)
            anchored = os.fstat(anchored_fd)
            lexical = os.fstat(lexical_fd)
            if ((anchored.st_dev, anchored.st_ino)
                    != (lexical.st_dev, lexical.st_ino)):
                reject(
                    "output-anchor", "$output",
                    "lexical output differs from anchored published object",
                )
            if not stat.S_ISREG(anchored.st_mode):
                reject("output-write", "$output", "published output is not regular")
            if stat.S_IMODE(anchored.st_mode) != 0o600:
                reject("output-mode", "$output", "published output mode must be 0600")
            observed = _read_all(anchored_fd, len(self.encoded))
            if hashlib.sha256(observed).digest() != hashlib.sha256(self.encoded).digest():
                reject("output-write", "$output", "published output bytes differ")
        except ProductPathError as error:
            reject(error.code, error.path, error.detail)
        except OSError as error:
            reject("output-anchor", "$output", str(error))
        finally:
            if anchored_fd is not None:
                os.close(anchored_fd)
            if lexical_fd is not None:
                os.close(lexical_fd)

    def _publish_windows(self) -> None:
        import msvcrt

        class RenameHeader(ctypes.Structure):
            _fields_ = [
                ("flags", ctypes.c_uint32),
                ("root_directory", ctypes.c_void_p),
                ("file_name_length", ctypes.c_uint32),
            ]

        encoded_name = self.output.name.encode("utf-16-le")
        name_offset = RenameHeader.file_name_length.offset + ctypes.sizeof(ctypes.c_uint32)
        alignment = ctypes.alignment(RenameHeader)
        structure_size = (name_offset + 2 + alignment - 1) & ~(alignment - 1)
        buffer = ctypes.create_string_buffer(structure_size + len(encoded_name) + 2)
        header = RenameHeader.from_buffer(buffer)
        header.flags = 0  # FileRenameInfo union: ReplaceIfExists == FALSE.
        header.root_directory = self.windows_guard.parent_handle
        header.file_name_length = len(encoded_name)
        ctypes.memmove(ctypes.addressof(buffer) + name_offset, encoded_name, len(encoded_name))
        kernel = self.windows_guard.kernel
        rename = kernel.SetFileInformationByHandle
        rename.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32]
        rename.restype = ctypes.c_int
        handle = msvcrt.get_osfhandle(self.temp_fd)
        if not rename(handle, 3, ctypes.byref(buffer), len(buffer)):
            number = ctypes.get_last_error()
            if number in {80, 183}:
                raise FileExistsError(number, "output exists", self.output)
            reject(
                "output-write", "$output",
                f"SetFileInformationByHandle(FileRenameInfo) failed: {number}",
            )

    def _invalidate_temp(self) -> Optional[str]:
        if self.temp_fd is None:
            return None
        scrub_error = None
        try:
            os.ftruncate(self.temp_fd, 0)
            os.lseek(self.temp_fd, 0, os.SEEK_SET)
            self._flush_temp()
            if os.fstat(self.temp_fd).st_size != 0:
                raise OSError("temporary quarantine could not be invalidated")
        except Exception as error:
            scrub_error = error
        if os.name == "nt":
            try:
                self._delete_windows_temp_handle()
                return None
            except Exception as error:
                detail = scrub_error or error
                return f"temporary handle cleanup failed: {detail}; delete error: {error}"
        if scrub_error is None:
            return None
        return (
            f"anonymous temporary invalidation failed ({scrub_error}); "
            "closing its descriptor still removes it"
        )

    def _delete_windows_temp_handle(self) -> None:
        import msvcrt

        _dispose_windows_handle(
            self.windows_guard.kernel, msvcrt.get_osfhandle(self.temp_fd)
        )

    @staticmethod
    def _append_detail(error, note: Optional[str]) -> None:
        if note is None or not hasattr(error, "detail"):
            return
        error.detail = f"{error.detail}; {note}"
        error.args = (f"{error.code}: {error.path}: {error.detail}",)

    def _close_resources(self) -> None:
        if self.temp_fd is not None:
            try:
                os.close(self.temp_fd)
            except OSError:
                pass
            self.temp_fd = None
        if self.parent_fd is not None:
            try:
                os.close(self.parent_fd)
            except OSError:
                pass
            self.parent_fd = None
        if self.windows_guard is not None:
            try:
                self.windows_guard.close()
            except OSError:
                pass
            self.windows_guard = None

    def _abort_and_close(self, error) -> None:
        self._append_detail(error, self._invalidate_temp())
        self._close_resources()

    def __exit__(self, exc_type, exc_value, traceback) -> None:
        if not self.published:
            note = self._invalidate_temp()
            if exc_value is None:
                failure = ProductPublishError(
                    "output-write", "$output",
                    "publication context exited without final publication",
                )
                self._append_detail(failure, note)
                self._close_resources()
                raise failure
            self._append_detail(exc_value, note)
        self._close_resources()
