#!/usr/bin/env python3
"""Fail-closed tests for exact Harmony native-member ABI observations."""

from __future__ import annotations

import hashlib
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from harmony_core_abi_member import (  # noqa: E402
    CORE_OBSERVER_SYMBOL,
    HarmonyCoreAbiMemberError,
    exact_native_member,
)
import harmony_exact_outer_snapshot as outer_snapshot  # noqa: E402


CANONICAL_SIX = {
    "sc_core_abi_version_v1",
    "sc_core_abi_identity_v1",
    "sc_input_encode_v1",
    "sc_input_decode_v1",
    "sc_input_sequenced_encode_v1",
    "sc_input_sequenced_decode_v1",
}


class TextSymbolInspector:
    def symbols(self, library_path: Path) -> set[str]:
        return set(library_path.read_text(encoding="utf-8").splitlines())


class HarmonyCoreAbiMemberTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(
            prefix="sc-harmony-core-member-", dir=ROOT / ".build"
        )
        self.root = Path(self.temporary.name)
        self.symbols = CANONICAL_SIX | {CORE_OBSERVER_SYMBOL, "product_export"}
        self.standard = self.write_hap("standard", b"standard-composition")

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def write_hap(
        self,
        edition: str,
        composition: bytes,
        *,
        symbols: set[str] | None = None,
        member_name: str = "libs/arm64-v8a/libsuperconnect.so",
        filename: str | None = None,
    ) -> Path:
        path = self.root / (filename or ("superconnect-%s.hap" % edition))
        with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("ets/modules.abc", composition)
            archive.writestr(
                member_name,
                "\n".join(sorted(self.symbols if symbols is None else symbols)) + "\n",
            )
        return path

    def write_app(self, edition: str, hap: Path) -> Path:
        path = self.root / ("superconnect-%s.app" % edition)
        with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("pack.info", "{}")
            archive.write(hap, "entry-%s.hap" % edition)
        return path

    def assert_code(self, expected: str, action) -> None:
        with self.assertRaises(HarmonyCoreAbiMemberError) as caught:
            action()
        self.assertEqual(expected, caught.exception.code, caught.exception)

    def test_hap_and_app_bind_the_exact_standard_member(self) -> None:
        standard_app = self.write_app("standard", self.standard)
        cases = (
            (
                self.standard,
                "libs/arm64-v8a/libsuperconnect.so",
                "harmony-hap-native-library",
            ),
            (
                standard_app,
                "entry-standard.hap!/libs/arm64-v8a/libsuperconnect.so",
                "harmony-app-hap-native-library",
            ),
        )
        for artifact, expected_path, expected_kind in cases:
            with self.subTest(artifact=artifact.suffix), exact_native_member(
                artifact, TextSymbolInspector()
            ) as member:
                self.assertEqual("standard", member.edition)
                self.assertEqual(expected_path, member.member_path)
                self.assertEqual(expected_kind, member.membership_kind)
                self.assertEqual("harmonyos", member.platform)
                self.assertEqual("arm64", member.architecture)
                self.assertEqual(CORE_OBSERVER_SYMBOL, member.observer_symbol)
                self.assertEqual(
                    hashlib.sha256(member.extracted_path.read_bytes()).hexdigest(),
                    member.member_sha256,
                )
                self.assertEqual(self.symbols, member.exports)

    def test_product_fd_wrapper_is_direct_shared_observer_and_keeps_caller_fd(self) -> None:
        source = (
            ROOT / "harmony/entry/src/main/cpp/CoreAbiObserverV1.cpp"
        ).read_text(encoding="utf-8")
        self.assertEqual(1, source.count("sc_core_abi_observer_write_json_v1("))
        for symbol in sorted(CANONICAL_SIX):
            self.assertEqual(1, source.count(symbol + ","), symbol)
        for forbidden in ("getenv(", "napi_", "dlopen(", "dlsym("):
            self.assertNotIn(forbidden, source)
        self.assertIn("dup(output_fd)", source)
        self.assertIn("fflush(output)", source)
        self.assertIn("fclose(output)", source)

        compiler = shutil.which("clang++")
        if compiler is None:
            self.skipTest("clang++ is required")
        harness = self.root / "wrapper_harness.cpp"
        harness.write_text(
            r'''
#include "superconnect_core.h"
#include "CoreAbiObserverV1.h"
#include <cstdio>
#include <cstring>
#include <unistd.h>

extern "C" uint32_t sc_core_abi_version_v1(void) { return 1; }
extern "C" uint64_t sc_core_abi_identity_v1(void) { return 0; }
extern "C" ScStatus sc_input_encode_v1(
    const ScInputEventV1*, uint8_t* out, size_t length, size_t* needed) {
  if (needed) *needed = SC_INPUT_RECORD_V1_SIZE;
  if (out && length >= SC_INPUT_RECORD_V1_SIZE) std::memset(out, 0, SC_INPUT_RECORD_V1_SIZE);
  return out && length < SC_INPUT_RECORD_V1_SIZE ? SC_BUFFER_TOO_SMALL : SC_OK;
}
extern "C" ScStatus sc_input_decode_v1(
    const uint8_t*, size_t length, ScInputEventV1* out) {
  if (length != SC_INPUT_RECORD_V1_SIZE) return SC_INVALID_ARGUMENT;
  if (out) { std::memset(out, 0, sizeof(*out)); out->struct_size = sizeof(*out); out->api_version = 1; }
  return SC_OK;
}
extern "C" ScStatus sc_input_sequenced_encode_v1(
    const ScInputEventV1*, uint64_t, uint8_t* out, size_t length, size_t* needed) {
  if (needed) *needed = SC_INPUT_SEQUENCED_RECORD_V1_SIZE;
  if (out && length >= SC_INPUT_SEQUENCED_RECORD_V1_SIZE) std::memset(out, 0, SC_INPUT_SEQUENCED_RECORD_V1_SIZE);
  return out && length < SC_INPUT_SEQUENCED_RECORD_V1_SIZE ? SC_BUFFER_TOO_SMALL : SC_OK;
}
extern "C" ScStatus sc_input_sequenced_decode_v1(
    const uint8_t*, size_t length, ScInputEventV1* out, uint64_t* sequence) {
  if (length != SC_INPUT_SEQUENCED_RECORD_V1_SIZE) return SC_INVALID_ARGUMENT;
  if (out) { std::memset(out, 0, sizeof(*out)); out->struct_size = sizeof(*out); out->api_version = 1; }
  if (sequence) *sequence = 0;
  return SC_OK;
}
int main(void) {
  FILE* file = tmpfile();
  if (file == nullptr) return 1;
  const int fd = fileno(file);
  if (sc_harmony_core_abi_observe_fd_v1(fd) != 0) return 2;
  if (write(fd, "x", 1) != 1) return 3;
  if (sc_harmony_core_abi_observe_fd_v1(-1) == 0) return 4;
  return fclose(file) == 0 ? 0 : 5;
}
''',
            encoding="utf-8",
        )
        executable = self.root / "wrapper_harness"
        subprocess.run(
            [
                compiler,
                "-std=c++17",
                "-Wall",
                "-Wextra",
                "-Werror",
                "-D__OHOS__",
                "-D__aarch64__",
                "-I",
                str(ROOT / "core/include"),
                "-I",
                str(ROOT / "harmony/entry/src/main/cpp"),
                str(ROOT / "harmony/entry/src/main/cpp/CoreAbiObserverV1.cpp"),
                str(harness),
                "-o",
                str(executable),
            ],
            check=True,
            capture_output=True,
            text=True,
        )
        subprocess.run([str(executable)], check=True, capture_output=True)

    def test_member_rejects_missing_or_aliased_observer_symbols(self) -> None:
        missing = self.write_hap(
            "standard",
            b"missing",
            symbols=self.symbols - {"sc_input_decode_v1"},
            filename="missing.hap",
        )
        self.assert_code(
            "native-symbols",
            lambda: exact_native_member(missing, TextSymbolInspector()).__enter__(),
        )
        aliased = self.write_hap(
            "standard",
            b"aliased",
            symbols=self.symbols | {CORE_OBSERVER_SYMBOL + "_v2"},
            filename="aliased.hap",
        )
        self.assert_code(
            "native-symbols",
            lambda: exact_native_member(aliased, TextSymbolInspector()).__enter__(),
        )

    def test_member_rejects_restored_path_swap_before_exact_outer_copy(self) -> None:
        original_sha256 = hashlib.sha256(self.standard.read_bytes()).hexdigest()
        attacker = self.write_hap(
            "standard",
            b"attacker-composition",
            symbols=self.symbols | {"attacker_export"},
            filename="attacker.hap",
        )
        saved = self.root / "saved-standard.hap"
        original_open = os.open
        swapped = False

        def swap_for_open(path, flags, *args, **kwargs):
            nonlocal swapped
            candidate = Path(path)
            if candidate == self.standard and not swapped:
                swapped = True
                self.standard.rename(saved)
                attacker.rename(self.standard)
                try:
                    descriptor = original_open(path, flags, *args, **kwargs)
                finally:
                    self.standard.rename(attacker)
                    saved.rename(self.standard)
                return descriptor
            return original_open(path, flags, *args, **kwargs)

        with mock.patch.object(outer_snapshot.os, "open", side_effect=swap_for_open):
            self.assert_code(
                "artifact-mutated",
                lambda: exact_native_member(
                    self.standard, TextSymbolInspector()
                ).__enter__(),
            )
        self.assertTrue(swapped)
        self.assertTrue(self.standard.is_file())
        self.assertEqual(original_sha256, hashlib.sha256(self.standard.read_bytes()).hexdigest())

    def test_archive_rejects_duplicate_wrong_or_symlink_native_member(self) -> None:
        duplicate = self.write_hap("standard", b"duplicate", filename="duplicate.hap")
        with zipfile.ZipFile(duplicate, "a") as archive:
            archive.writestr("libs/arm64-v8a/libsuperconnect.so", b"second")
        self.assert_code(
            "archive-duplicate-entry",
            lambda: exact_native_member(duplicate, TextSymbolInspector()).__enter__(),
        )

        wrong = self.write_hap(
            "standard", b"wrong", member_name="lib/arm64-v8a/libsuperconnect.so",
            filename="wrong.hap",
        )
        self.assert_code(
            "native-library",
            lambda: exact_native_member(wrong, TextSymbolInspector()).__enter__(),
        )

        symlink = self.root / "symlink.hap"
        with zipfile.ZipFile(symlink, "w") as archive:
            info = zipfile.ZipInfo("libs/arm64-v8a/libsuperconnect.so")
            info.create_system = 3
            info.external_attr = (0o120777 << 16)
            archive.writestr(info, b"target")
        self.assert_code(
            "archive-symlink",
            lambda: exact_native_member(symlink, TextSymbolInspector()).__enter__(),
        )

if __name__ == "__main__":
    unittest.main()
