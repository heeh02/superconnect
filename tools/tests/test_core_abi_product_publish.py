#!/usr/bin/env python3
"""Portable ABI fixtures for the Windows handle-based publication boundary."""

from __future__ import annotations

import ctypes
import os
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]
TOOLS = ROOT / "tools"
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))

import core_abi_product_publish as product_publish  # noqa: E402
import core_abi_product_posix as product_posix  # noqa: E402
from core_abi_product_publish import (  # noqa: E402
    PreparedPublication,
    ProductPublishError,
    TEMP_PREFIX,
    _WindowsComponentGuard,
)
from core_abi_product_paths import ComponentIdentity, PathIdentity  # noqa: E402


class FakeFunction:
    def __init__(self, result):
        self.result = result
        self.calls = []

    def __call__(self, *args):
        self.calls.append(args)
        return self.result


class WindowsPublicationAbiTests(unittest.TestCase):
    def test_temp_handle_is_delete_capable_exclusive_and_not_closed_for_validation(self):
        create = FakeFunction(0x1234)
        close = FakeFunction(1)
        kernel = SimpleNamespace(CreateFileW=create, CloseHandle=close)
        guard = SimpleNamespace(kernel=kernel, parent_handle=0xCAFE)
        publication = PreparedPublication(Path("C:/evidence.json"), b"{}\n")
        publication.windows_guard = guard
        fake_msvcrt = SimpleNamespace(open_osfhandle=FakeFunction(77))
        with mock.patch.dict(sys.modules, {"msvcrt": fake_msvcrt}):
            publication._create_windows_temp()
        self.assertEqual(77, publication.temp_fd)
        desired_access, sharing = create.calls[0][1:3]
        self.assertTrue(desired_access & 0x00010000)
        self.assertEqual(0, sharing)
        self.assertEqual(1, create.calls[0][4])
        self.assertFalse(close.calls)

    def test_file_rename_info_uses_same_temp_handle_parent_handle_and_no_replace(self):
        rename = FakeFunction(1)
        kernel = SimpleNamespace(SetFileInformationByHandle=rename)
        publication = PreparedPublication(Path("C:/evidence.json"), b"{}\n")
        publication.windows_guard = SimpleNamespace(
            kernel=kernel, parent_handle=0xCAFE
        )
        publication.temp_fd = 77
        fake_msvcrt = SimpleNamespace(get_osfhandle=lambda descriptor: 0x1234)
        with mock.patch.dict(sys.modules, {"msvcrt": fake_msvcrt}):
            publication._publish_windows()
        handle, information_class, pointer, size = rename.calls[0]
        raw = ctypes.string_at(pointer, size)
        pointer_size = ctypes.sizeof(ctypes.c_void_p)
        root_offset = (4 + pointer_size - 1) & ~(pointer_size - 1)
        length_offset = root_offset + pointer_size
        name_offset = length_offset + 4
        self.assertEqual(0x1234, handle)
        self.assertEqual(3, information_class)
        self.assertEqual(0, int.from_bytes(raw[:4], sys.byteorder))
        self.assertEqual(
            0xCAFE,
            int.from_bytes(raw[root_offset:root_offset + pointer_size], sys.byteorder),
        )
        name_size = int.from_bytes(raw[length_offset:name_offset], sys.byteorder)
        self.assertEqual("evidence.json".encode("utf-16-le"), raw[name_offset:name_offset + name_size])
        alignment = ctypes.alignment(ctypes.c_void_p)
        structure_size = (name_offset + 2 + alignment - 1) & ~(alignment - 1)
        self.assertGreaterEqual(size, structure_size + name_size + 2)

    def test_windows_abort_marks_the_same_temp_handle_for_deletion(self):
        dispose = FakeFunction(1)
        publication = PreparedPublication(Path("C:/evidence.json"), b"{}\n")
        publication.windows_guard = SimpleNamespace(
            kernel=SimpleNamespace(SetFileInformationByHandle=dispose)
        )
        publication.temp_fd = 77
        fake_msvcrt = SimpleNamespace(get_osfhandle=lambda descriptor: 0x1234)
        with mock.patch.dict(sys.modules, {"msvcrt": fake_msvcrt}):
            publication._delete_windows_temp_handle()
        handle, information_class, pointer, size = dispose.calls[0]
        self.assertEqual((0x1234, 4), (handle, information_class))
        self.assertEqual(1, size)
        self.assertEqual(1, int.from_bytes(ctypes.string_at(pointer, size), sys.byteorder))

    def test_component_guard_rejects_handle_for_replaced_then_restored_path(self):
        create = FakeFunction(0x1234)
        close = FakeFunction(1)

        class GetInformation(FakeFunction):
            def __call__(self, handle, pointer):
                details = pointer._obj
                details.attributes = 0
                return 1

        class GetFileId(FakeFunction):
            def __init__(self, volume, inode):
                super().__init__(1)
                self.volume = volume
                self.inode = inode

            def __call__(self, handle, information_class, pointer, size):
                details = pointer._obj
                details.volume = self.volume
                encoded = self.inode.to_bytes(16, "little")
                for index, value in enumerate(encoded):
                    details.identifier[index] = value
                return 1

        kernel = SimpleNamespace(
            CreateFileW=create,
            GetFileInformationByHandle=GetInformation(1),
            GetFileInformationByHandleEx=GetFileId(8, 22),
            CloseHandle=close,
        )
        old = ComponentIdentity(
            Path("C:/anchored"), PathIdentity(7, 11, 0o40700, 0, 0, 0)
        )
        with mock.patch.object(ctypes, "WinDLL", return_value=kernel, create=True):
            with self.assertRaises(ProductPublishError) as caught:
                _WindowsComponentGuard((old,))
        self.assertEqual("output-anchor", caught.exception.code)
        self.assertEqual([(0x1234,)], close.calls)

        large_device = (1 << 48) + 7
        large_inode = (1 << 100) + 11
        matching_kernel = SimpleNamespace(
            CreateFileW=FakeFunction(0x5678),
            GetFileInformationByHandle=GetInformation(1),
            GetFileInformationByHandleEx=GetFileId(large_device, large_inode),
            CloseHandle=FakeFunction(1),
        )
        matching = ComponentIdentity(
            Path("C:/anchored"),
            PathIdentity(large_device, large_inode, 0o40700, 0, 0, 0),
        )
        with mock.patch.object(
            ctypes, "WinDLL", return_value=matching_kernel, create=True
        ):
            guard = _WindowsComponentGuard((matching,))
        guard.close()


class PublicationEntryCleanupTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "Darwin anonymous staging boundary")
    def test_enter_failure_closes_anonymous_resources_without_named_temp(self):
        with tempfile.TemporaryDirectory(prefix="sc-publish-enter-") as raw:
            root = Path(raw).resolve()
            publication = PreparedPublication(root / "evidence.json", b"{}\n")
            with mock.patch.object(
                product_publish, "_write_all", side_effect=OSError("injected")
            ):
                with self.assertRaises(ProductPublishError) as caught:
                    publication.__enter__()
            self.assertIn("injected", caught.exception.detail)
            self.assertIsNone(publication.temp_fd)
            self.assertIsNone(publication.parent_fd)
            self.assertFalse([
                item for item in root.iterdir() if item.name.startswith(TEMP_PREFIX)
            ])

    @unittest.skipUnless(sys.platform == "darwin", "Darwin quarantine boundary")
    def test_anonymization_failure_leaves_one_quarantine_and_repeat_refuses(self):
        with tempfile.TemporaryDirectory(prefix="sc-publish-quarantine-") as raw:
            root = Path(raw).resolve()
            first = PreparedPublication(root / "evidence.json", b"{}\n")
            with mock.patch.object(
                product_posix.os, "rmdir", side_effect=OSError("injected")
            ):
                with self.assertRaises(ProductPublishError) as caught:
                    first.__enter__()
            self.assertEqual("output-quarantine", caught.exception.code)
            quarantines = [item for item in root.iterdir() if item.name.startswith(TEMP_PREFIX)]
            self.assertEqual(1, len(quarantines))
            self.assertTrue(quarantines[0].is_dir())

            second = PreparedPublication(root / "evidence.json", b"{}\n")
            with self.assertRaises(ProductPublishError) as repeated:
                second.__enter__()
            self.assertEqual("output-quarantine", repeated.exception.code)
            self.assertEqual(quarantines, [
                item for item in root.iterdir() if item.name.startswith(TEMP_PREFIX)
            ])

    @unittest.skipUnless(sys.platform == "darwin", "Darwin fclonefileat boundary")
    def test_publication_uses_anonymous_fd_not_replaceable_source_name(self):
        with tempfile.TemporaryDirectory(prefix="sc-publish-fd-") as raw:
            root = Path(raw).resolve()
            output = root / "evidence.json"
            encoded = b'{"bound":true}\n'
            with PreparedPublication(output, encoded) as publication:
                self.assertEqual(0, os.fstat(publication.temp_fd).st_nlink)
                self.assertFalse([
                    name for name in os.listdir(publication.parent_fd)
                    if name.startswith(TEMP_PREFIX)
                ])
                attacker = root / (TEMP_PREFIX + "attacker")
                attacker.write_bytes(b"ATTACKER")
                publication.publish()
            self.assertEqual(encoded, output.read_bytes())
            self.assertEqual(0o600, output.stat().st_mode & 0o777)


if __name__ == "__main__":
    unittest.main()
