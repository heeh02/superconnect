#!/usr/bin/env python3
"""Structural tests for bounded Harmony ELF DT_NEEDED parsing."""

from __future__ import annotations

import struct
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "tools"))

from harmony_elf_dynamic import HarmonyElfError, needed_libraries  # noqa: E402
from tools.tests.harmony_elf_fixture import elf64_aarch64  # noqa: E402


class HarmonyElfDynamicTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-harmony-elf-")
        self.path = Path(self.temporary.name) / "libsuperconnect.so"

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def parse(self, raw: bytes):
        self.path.write_bytes(raw)
        return needed_libraries(self.path)

    def test_reads_exact_file_backed_needed_names_without_sections(self) -> None:
        self.assertEqual(
            frozenset({"libc.so", "libace_napi.z.so"}),
            self.parse(elf64_aarch64("libc.so", "libace_napi.z.so")),
        )

    def test_rejects_malformed_headers_segments_dynamic_table_and_names(self) -> None:
        valid = elf64_aarch64("libc.so")
        variants = {}

        wrong_class = bytearray(valid)
        wrong_class[4] = 1
        variants["class"] = bytes(wrong_class)

        wrong_machine = bytearray(valid)
        struct.pack_into("<H", wrong_machine, 18, 62)
        variants["machine"] = bytes(wrong_machine)

        bad_program_offset = bytearray(valid)
        struct.pack_into("<Q", bad_program_offset, 32, len(valid) + 1)
        variants["program-offset"] = bytes(bad_program_offset)

        bad_dynamic_size = bytearray(valid)
        struct.pack_into("<Q", bad_dynamic_size, 64 + 56 + 32, 15)
        variants["dynamic-size"] = bytes(bad_dynamic_size)

        unmapped_dynamic = bytearray(valid)
        struct.pack_into("<Q", unmapped_dynamic, 64 + 56 + 16, 0xFFFFFFFFFFFFF000)
        variants["dynamic-mapping"] = bytes(unmapped_dynamic)

        missing_null = bytearray(valid)
        struct.pack_into("<q", missing_null, 0x130, 1)
        variants["dynamic-null"] = bytes(missing_null)

        bad_string_address = bytearray(valid)
        struct.pack_into("<Q", bad_string_address, 0x108, 0xFFFFFFFFFFFFFFFF)
        variants["string-address"] = bytes(bad_string_address)

        bad_needed_offset = bytearray(valid)
        struct.pack_into("<Q", bad_needed_offset, 0x128, 0xFFFF)
        variants["needed-offset"] = bytes(bad_needed_offset)

        for label, raw in variants.items():
            with self.subTest(label=label), self.assertRaises(HarmonyElfError):
                self.parse(raw)


if __name__ == "__main__":
    unittest.main()
