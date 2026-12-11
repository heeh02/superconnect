#!/usr/bin/env python3
"""Adversarial checks for the exact Android Core ABI native member descriptor."""

from __future__ import annotations

import hashlib
import os
import struct
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from types import SimpleNamespace
from typing import Sequence
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from android_core_abi_apk import (  # noqa: E402
    CANONICAL_SYMBOLS,
    CONTRACT,
    OBSERVER_SYMBOL,
    WIRE_ENTRY,
    AndroidCoreAbiApkError,
    AndroidCoreAbiApkInspector,
    manifest_android_standard,
)


def elf64_arm64(tag: bytes = b"") -> bytes:
    ident = b"\x7fELF\x02\x01\x01\x00" + b"\x00" * 8
    header = struct.pack(
        "<16sHHIQQQIHHHHHH",
        ident,
        3,
        183,
        1,
        0,
        0,
        0,
        0,
        64,
        0,
        0,
        0,
        0,
        0,
    )
    return header + tag


class Fixture:
    def __init__(self) -> None:
        build_root = ROOT / ".build"
        build_root.mkdir(exist_ok=True)
        self.temporary = tempfile.TemporaryDirectory(
            prefix="sc-android-core-abi-apk-", dir=build_root
        )
        self.root = Path(self.temporary.name)
        self.nm = self.root / "llvm-nm"
        self.nm.write_text("#!/bin/sh\nexit 99\n", encoding="utf-8")
        self.nm.chmod(0o755)
        self.standard = self.root / "standard.apk"
        self.symbols: Sequence[str] = (*CANONICAL_SYMBOLS, OBSERVER_SYMBOL)
        self.write_apk(self.standard, elf64_arm64(b"standard"), extra=b"standard")

    def close(self) -> None:
        self.temporary.cleanup()

    @staticmethod
    def write_apk(
        path: Path,
        member: bytes,
        *,
        extra: bytes = b"",
        member_path: str = WIRE_ENTRY,
    ) -> None:
        with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            archive.writestr(member_path, member)
            archive.writestr("assets/edition", extra)

    def command(self, arguments: Sequence[str], stage: str) -> str:
        self.last_arguments = list(arguments)
        self.last_stage = stage
        return "".join(f"{symbol} T 0 1\n" for symbol in self.symbols)

    def inspector(self) -> AndroidCoreAbiApkInspector:
        return AndroidCoreAbiApkInspector(self.nm, _command=self.command)


class AndroidCoreAbiApkTests(unittest.TestCase):
    def setUp(self) -> None:
        self.fixture = Fixture()

    def tearDown(self) -> None:
        self.fixture.close()

    def assert_code(self, code: str, callback) -> None:
        with self.assertRaises(AndroidCoreAbiApkError) as caught:
            callback()
        self.assertEqual(code, caught.exception.code)

    def test_descriptor_is_exact_member_fact_not_behavior_claim(self) -> None:
        document = self.fixture.inspector().inspect_standard(self.fixture.standard)
        self.assertEqual(
            {"name": "superconnect.android-core-abi-native-member", "version": 1},
            CONTRACT,
        )
        self.assertEqual(CONTRACT, document["contract"])
        self.assertEqual(["standard"], [item["edition"] for item in document["artifacts"]])
        for descriptor in document["artifacts"]:
            self.assertEqual(
                {
                    "platform",
                    "edition",
                    "outerSha256",
                    "memberPath",
                    "memberSha256",
                    "architecture",
                    "observerSymbol",
                    "canonicalSymbols",
                },
                set(descriptor),
            )
            self.assertEqual("android", descriptor["platform"])
            self.assertEqual("standard", descriptor["edition"])
            self.assertEqual("arm64", descriptor["architecture"])
            self.assertEqual(WIRE_ENTRY, descriptor["memberPath"])
            self.assertEqual(OBSERVER_SYMBOL, descriptor["observerSymbol"])
            self.assertEqual(list(CANONICAL_SYMBOLS), descriptor["canonicalSymbols"])
            self.assertEqual(hashlib.sha256(self.fixture.standard.read_bytes()).hexdigest(), descriptor["outerSha256"])
            self.assertNotIn("observation", str(descriptor).lower())
        self.assertEqual(
            [str(self.fixture.nm), "-D", "--defined-only", "--format=posix", self.fixture.last_arguments[-1]],
            self.fixture.last_arguments,
        )

    def test_extraction_preserves_exact_member_bytes(self) -> None:
        extracted = self.fixture.root / "private"
        extracted.mkdir(mode=0o700)
        document = self.fixture.inspector().inspect_standard(
            self.fixture.standard, extract_directory=extracted
        )
        for descriptor in document["artifacts"]:
            member = extracted / f"{descriptor['edition']}-libsuperconnect_wire.so"
            self.assertEqual(descriptor["memberSha256"], hashlib.sha256(member.read_bytes()).hexdigest())
            self.assertEqual(0o600, member.stat().st_mode & 0o777)

    def test_rejects_duplicate_or_noncanonical_native_member(self) -> None:
        with zipfile.ZipFile(self.fixture.standard, "a") as archive:
            archive.writestr(WIRE_ENTRY, elf64_arm64(b"duplicate"))
        self.assert_code(
            "native-member-count",
            lambda: self.fixture.inspector().inspect_standard(self.fixture.standard),
        )
        self.fixture.write_apk(
            self.fixture.standard,
            elf64_arm64(b"standard"),
            member_path="lib/x86_64/libsuperconnect_wire.so",
        )
        self.assert_code(
            "native-member-path",
            lambda: self.fixture.inspector().inspect_standard(self.fixture.standard),
        )

    def test_rejects_wrong_elf_descriptor(self) -> None:
        wrong = bytearray(elf64_arm64(b"standard"))
        wrong[18:20] = (62).to_bytes(2, "little")
        self.fixture.write_apk(self.fixture.standard, bytes(wrong), extra=b"standard")
        self.assert_code(
            "elf-descriptor",
            lambda: self.fixture.inspector().inspect_standard(self.fixture.standard),
        )

    def test_rejects_zip_symlink_native_member(self) -> None:
        with zipfile.ZipFile(self.fixture.standard, "w") as archive:
            info = zipfile.ZipInfo(WIRE_ENTRY)
            info.create_system = 3
            info.external_attr = (0o120777 << 16)
            archive.writestr(info, elf64_arm64(b"standard"))
            archive.writestr("assets/edition", b"standard")
        self.assert_code(
            "native-member",
            lambda: self.fixture.inspector().inspect_standard(self.fixture.standard),
        )

    def test_requires_each_observer_and_canonical_export_exactly_once(self) -> None:
        self.fixture.symbols = tuple(symbol for symbol in self.fixture.symbols if symbol != OBSERVER_SYMBOL)
        self.assert_code(
            "native-export",
            lambda: self.fixture.inspector().inspect_standard(self.fixture.standard),
        )
        self.fixture.symbols = (*CANONICAL_SYMBOLS, OBSERVER_SYMBOL, OBSERVER_SYMBOL)
        self.assert_code(
            "native-export-count",
            lambda: self.fixture.inspector().inspect_standard(self.fixture.standard),
        )

    def test_rejects_symlink_apk_and_nonprivate_extraction_directory(self) -> None:
        link = self.fixture.root / "standard-link.apk"
        os.symlink(self.fixture.standard, link)
        self.assert_code(
            "apk-file",
            lambda: self.fixture.inspector().inspect_standard(link),
        )
        extracted = self.fixture.root / "public"
        extracted.mkdir(mode=0o755)
        self.assert_code(
            "extract-directory",
            lambda: self.fixture.inspector().inspect_standard(
                self.fixture.standard, extract_directory=extracted
            ),
        )

    def test_manifest_requires_content_addressed_exact_android_paths(self) -> None:
        manifest_path = self.fixture.root / "release-manifest-v2.json"
        manifest_path.write_text("{}", encoding="utf-8")
        digest = "1" * 64
        relative = f"artifacts/android/superconnect-standard-{digest}.apk"
        path = self.fixture.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(b"apk")
        artifacts = [{
            "platform": "android", "edition": "standard", "kind": "file",
            "file": relative, "sha256": digest,
        }]
        snapshot = SimpleNamespace(path=manifest_path, document={})
        with mock.patch("android_core_abi_apk.read_json_snapshot", return_value=snapshot), mock.patch(
            "android_core_abi_apk.validate_manifest", return_value={"artifacts": artifacts}
        ):
            _, _, artifact, selected = manifest_android_standard(manifest_path)
            self.assertEqual(artifacts[0], artifact)
            self.assertEqual(self.fixture.root / artifacts[0]["file"], selected)
            artifacts[0]["file"] = "artifacts/android/standard.apk"
            self.assert_code(
                "manifest-artifacts", lambda: manifest_android_standard(manifest_path)
            )

    def test_module_has_no_orphan_descriptor_cli_surface(self) -> None:
        source = (ROOT / "tools" / "android_core_abi_apk.py").read_text(encoding="utf-8")
        forbidden = (
            "import argparse", "import json", "import sys",
            "verify_byte_snapshot", "PreparedPublication", "ProductPublishError",
            "def inspect_manifest(", "def _descriptor_bytes(",
            "def _publish_manifest_descriptor(", "def parse_args(", "def main(",
            "__main__",
        )
        self.assertEqual([], [item for item in forbidden if item in source])

if __name__ == "__main__":
    unittest.main()
