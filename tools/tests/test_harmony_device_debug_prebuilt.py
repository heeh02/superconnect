#!/usr/bin/env python3
"""Commercial prebuilt identity tests for the Harmony debug builder."""

from __future__ import annotations

import hashlib
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from harmony_device_debug.contracts import DebugBuildError  # noqa: E402
from harmony_device_debug.prebuilt import commercial_archive_evidence  # noqa: E402


class HarmonyDeviceDebugPrebuiltTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-harmony-prebuilt-")
        self.root = Path(self.temporary.name)
        self.archive = self._write("libsuperconnect_commercial.a", b"archive")
        self.manifest = self._write("Cargo.toml", b"manifest")
        self.lock = self._write("Cargo.lock", b"lock")
        self.script = self._write("build-commercial-ffi.sh", b"script")
        self.header = self._write("superconnect_commercial.h", b"header")
        self.toolchain = self._write("rust-toolchain.toml", b"toolchain")
        self.symbol_tool = self._write("llvm-nm", b"symbol-tool")

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def _write(self, name: str, value: bytes) -> Path:
        path = self.root / name
        path.write_bytes(value)
        return path

    def _evidence(self, symbols: str = "sc_commercial_grant_verify_v1\n"):
        return commercial_archive_evidence(
            self.archive,
            source_sha="1" * 40,
            source_tree="2" * 40,
            symbols_stdout=symbols,
            cargo_manifest=self.manifest,
            cargo_lock=self.lock,
            build_script=self.script,
            public_header=self.header,
            rust_toolchain=self.toolchain,
            symbol_tool=self.symbol_tool,
        )

    def test_archive_hash_source_and_inputs_are_bound(self) -> None:
        evidence = self._evidence("_sc_commercial_grant_verify_v1\n")
        self.assertEqual("VERIFIED", evidence["receiptStatus"])
        self.assertEqual("aarch64-unknown-linux-ohos", evidence["target"])
        self.assertEqual("ffi-release", evidence["profile"])
        self.assertEqual(
            hashlib.sha256(b"archive").hexdigest(), evidence["archiveSha256"]
        )
        self.assertEqual(
            hashlib.sha256(b"manifest").hexdigest(),
            evidence["inputs"]["cargoManifestSha256"],
        )
        self.assertEqual(
            hashlib.sha256(b"symbol-tool").hexdigest(), evidence["symbolToolSha256"]
        )

    def test_symbol_contract_and_archive_safety_fail_closed(self) -> None:
        for symbols, error in (
            ("", "commercial-verify-symbol"),
            (
                "sc_commercial_grant_verify_v1\nsc_commercial_grant_verify_v1\n",
                "commercial-verify-symbol",
            ),
            (
                "sc_commercial_grant_verify_v1\nsc_record_seal_v1\n",
                "commercial-core-symbol-leak",
            ),
        ):
            with self.subTest(error=error, symbols=symbols):
                with self.assertRaisesRegex(DebugBuildError, error):
                    self._evidence(symbols)
        self.archive.unlink()
        self.archive.symlink_to(self.manifest)
        with self.assertRaisesRegex(DebugBuildError, "commercial-archive-unsafe"):
            self._evidence()


if __name__ == "__main__":
    unittest.main()
