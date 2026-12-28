#!/usr/bin/env python3
from __future__ import annotations

import contextlib
import copy
import hashlib
import importlib.util
import json
import os
import shutil
import struct
import subprocess
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("core_ffi_receipt", ROOT / "tools/core_ffi_receipt.py")
assert SPEC and SPEC.loader
RECEIPT = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(RECEIPT)


class CoreFfiReceiptTests(unittest.TestCase):
    TARGET = "aarch64-apple-ios"
    BUILD_INPUT_SHA256 = "a" * 64

    def test_pinned_llvm_nm_uses_the_native_executable_name(self):
        self.assertEqual(RECEIPT.llvm_nm_executable_name("posix"), "llvm-nm")
        self.assertEqual(RECEIPT.llvm_nm_executable_name("nt"), "llvm-nm.exe")
        candidates = RECEIPT.windows_git_bash_candidates(
            Path("C:/Program Files/Git/cmd/git.exe")
        )
        self.assertEqual(
            [path.as_posix() for path in candidates],
            [
                "C:/Program Files/Git/bin/bash.exe",
                "C:/Program Files/Git/usr/bin/bash.exe",
            ],
        )

    @classmethod
    def setUpClass(cls):
        cls.full_manifest = RECEIPT.repository_manifest_bytes(cls.TARGET, "full")
        cls.minimal_manifest = RECEIPT.repository_manifest_bytes(cls.TARGET, "minimal")

    def args(self, **values):
        defaults = dict(
            target=self.TARGET,
            profile="ffi-release",
            variant="full",
            replace=False,
            require_clean=False,
        )
        defaults.update(values)
        return types.SimpleNamespace(**defaults)

    @contextlib.contextmanager
    def patched_external_verifiers(self):
        def symbol_result(_archive, manifest):
            names = [item["name"] for item in manifest["symbols"]]
            raw = ("\n".join(names) + "\n").encode("ascii")
            return len(names), hashlib.sha256(raw).hexdigest()

        with (
            mock.patch.object(RECEIPT, "ensure_repository_abi_set_current"),
            mock.patch.object(RECEIPT, "verify_archive_architecture"),
            mock.patch.object(RECEIPT, "verify_archive_symbols", side_effect=symbol_result),
            mock.patch.object(
                RECEIPT,
                "source_identity",
                return_value={"gitSha": "1" * 40, "gitTree": "2" * 40, "dirty": False},
            ),
            mock.patch.object(
                RECEIPT,
                "current_build_input_identity",
                return_value=self.BUILD_INPUT_SHA256,
            ),
        ):
            yield

    @staticmethod
    def write_manifest(path: Path, raw: bytes) -> None:
        path.write_bytes(raw)

    @staticmethod
    def ar_member(payload: bytes, name: str = "marker.o/") -> bytes:
        name_field = name.encode("ascii").ljust(16, b" ")
        header = b"".join(
            [
                name_field,
                b"0".ljust(12, b" "),
                b"0".ljust(6, b" "),
                b"0".ljust(6, b" "),
                b"100644".ljust(8, b" "),
                str(len(payload)).encode("ascii").ljust(10, b" "),
                b"`\n",
            ]
        )
        assert len(header) == 60
        return header + payload + (b"\n" if len(payload) % 2 else b"")

    def marker(self, manifest_raw: bytes, *, variant: str = "full", target: str | None = None) -> bytes:
        return RECEIPT.marker_bytes(
            manifest_sha256=hashlib.sha256(manifest_raw).hexdigest(),
            target=target or self.TARGET,
            variant=variant,
            profile="ffi-release",
            git_sha="1" * 40,
            git_tree="2" * 40,
            build_input_sha256=self.BUILD_INPUT_SHA256,
            clean=True,
        )

    def write_archive(
        self,
        path: Path,
        manifest_raw: bytes,
        *,
        variant: str = "full",
        target: str | None = None,
        markers: list[bytes] | None = None,
    ) -> None:
        selected = markers if markers is not None else [
            self.marker(manifest_raw, variant=variant, target=target)
        ]
        # Mach-O 64-bit arm64 magic/cputype followed by private marker bytes.
        payload = b"\xcf\xfa\xed\xfe\x0c\x00\x00\x01" + b"fixture\0" + b"".join(selected)
        path.write_bytes(RECEIPT.AR_MAGIC + self.ar_member(payload))

    def test_create_verify_and_archive_mutation_binding(self):
        with tempfile.TemporaryDirectory(prefix="sc-core-receipt-test-") as directory:
            root = Path(directory)
            archive = root / "libsuperconnect_core.a"
            manifest = root / "core-abi-manifest-v1.json"
            output = root / "core-ffi-receipt-v1.json"
            self.write_manifest(manifest, self.full_manifest)
            self.write_archive(archive, self.full_manifest)
            with self.patched_external_verifiers():
                created = RECEIPT.create(self.args(
                    archive=archive, abi_manifest=manifest, output=output,
                ))
                self.assertEqual(created, RECEIPT.verify(self.args(
                    archive=archive, abi_manifest=manifest, receipt=output,
                )))
                self.assertEqual(output.read_bytes(), RECEIPT.canonical(created))
                raw = bytearray(archive.read_bytes())
                raw[RECEIPT.AR_HEADER_SIZE + len(RECEIPT.AR_MAGIC) + 8] ^= 1
                archive.write_bytes(raw)
                with self.assertRaisesRegex(RECEIPT.ReceiptError, "artifact-binding"):
                    RECEIPT.verify(self.args(
                        archive=archive, abi_manifest=manifest, receipt=output,
                    ))

    def test_empty_manifest_and_arbitrary_archive_are_rejected(self):
        with tempfile.TemporaryDirectory(prefix="sc-core-receipt-test-") as directory:
            root = Path(directory)
            archive = root / "libsuperconnect_core.a"
            manifest = root / "core-abi-manifest-v1.json"
            output = root / "receipt.json"
            archive.write_bytes(b"arbitrary archive")
            manifest.write_text('{"schemaVersion":1}\n', encoding="utf-8")
            with self.assertRaisesRegex(RECEIPT.ReceiptError, "abi-manifest-fields"):
                RECEIPT.create(self.args(
                    archive=archive, abi_manifest=manifest, output=output,
                ))

    def test_full_claim_rejects_minimal_manifest_and_archive(self):
        with tempfile.TemporaryDirectory(prefix="sc-core-receipt-test-") as directory:
            root = Path(directory)
            archive = root / "libsuperconnect_core.a"
            manifest = root / "core-abi-manifest-v1.json"
            output = root / "receipt.json"
            self.write_manifest(manifest, self.minimal_manifest)
            self.write_archive(archive, self.minimal_manifest, variant="minimal")
            with self.patched_external_verifiers(), self.assertRaisesRegex(
                RECEIPT.ReceiptError, "abi-manifest-variant-binding"
            ):
                RECEIPT.create(self.args(
                    archive=archive, abi_manifest=manifest, output=output,
                ))

            self.write_manifest(manifest, self.full_manifest)
            # Keep the minimal archive marker but supply the canonical full manifest.
            with self.patched_external_verifiers(), self.assertRaisesRegex(
                RECEIPT.ReceiptError, "abi-marker-binding"
            ):
                RECEIPT.create(self.args(
                    archive=archive, abi_manifest=manifest, output=output,
                ))

    def test_old_same_arch_manifest_is_rejected_even_with_matching_marker(self):
        with tempfile.TemporaryDirectory(prefix="sc-core-receipt-test-") as directory:
            root = Path(directory)
            archive = root / "libsuperconnect_core.a"
            manifest = root / "core-abi-manifest-v1.json"
            output = root / "receipt.json"
            old = copy.deepcopy(json.loads(self.full_manifest))
            old["symbols"][0]["signature"] += " /* old */"
            old_raw = RECEIPT.canonical(old)
            self.write_manifest(manifest, old_raw)
            self.write_archive(archive, old_raw)
            with self.patched_external_verifiers(), self.assertRaisesRegex(
                RECEIPT.ReceiptError, "abi-manifest-current-binding"
            ):
                RECEIPT.create(self.args(
                    archive=archive, abi_manifest=manifest, output=output,
                ))

    def test_old_source_same_abi_archive_is_rejected(self):
        with tempfile.TemporaryDirectory(prefix="sc-core-receipt-test-") as directory:
            root = Path(directory)
            archive = root / "libsuperconnect_core.a"
            manifest = root / "core-abi-manifest-v1.json"
            output = root / "receipt.json"
            self.write_manifest(manifest, self.full_manifest)
            stale_marker = RECEIPT.marker_bytes(
                manifest_sha256=hashlib.sha256(self.full_manifest).hexdigest(),
                target=self.TARGET,
                variant="full",
                profile="ffi-release",
                git_sha="0" * 40,
                git_tree="1" * 40,
                build_input_sha256=self.BUILD_INPUT_SHA256,
                clean=True,
            )
            self.write_archive(archive, self.full_manifest, markers=[stale_marker])
            with self.patched_external_verifiers(), self.assertRaisesRegex(
                RECEIPT.ReceiptError, "abi-marker-binding"
            ):
                RECEIPT.create(self.args(
                    archive=archive, abi_manifest=manifest, output=output,
                ))

    def test_dirty_built_archive_cannot_be_relabelled_after_source_is_clean(self):
        with tempfile.TemporaryDirectory(prefix="sc-core-receipt-test-") as directory:
            root = Path(directory)
            archive = root / "libsuperconnect_core.a"
            manifest = root / "core-abi-manifest-v1.json"
            output = root / "receipt.json"
            self.write_manifest(manifest, self.full_manifest)
            dirty_marker = self.marker(self.full_manifest).replace(b"|clean=1|", b"|clean=0|")
            self.write_archive(archive, self.full_manifest, markers=[dirty_marker])
            with self.patched_external_verifiers(), self.assertRaisesRegex(
                RECEIPT.ReceiptError, "abi-marker-binding"
            ):
                RECEIPT.create(self.args(
                    archive=archive, abi_manifest=manifest, output=output,
                ))

    def test_receipt_create_rejects_dirty_source_even_for_clean_marker(self):
        with tempfile.TemporaryDirectory(prefix="sc-core-receipt-test-") as directory:
            root = Path(directory)
            archive = root / "libsuperconnect_core.a"
            manifest = root / "core-abi-manifest-v1.json"
            output = root / "receipt.json"
            self.write_manifest(manifest, self.full_manifest)
            self.write_archive(archive, self.full_manifest)
            with self.patched_external_verifiers(), mock.patch.object(
                RECEIPT,
                "source_identity",
                return_value={"gitSha": "1" * 40, "gitTree": "2" * 40, "dirty": True},
            ), self.assertRaisesRegex(RECEIPT.ReceiptError, "source-not-clean"):
                RECEIPT.create(self.args(
                    archive=archive, abi_manifest=manifest, output=output,
                ))

    def test_target_field_tamper_is_rejected(self):
        with tempfile.TemporaryDirectory(prefix="sc-core-receipt-test-") as directory:
            root = Path(directory)
            archive = root / "libsuperconnect_core.a"
            manifest = root / "core-abi-manifest-v1.json"
            output = root / "receipt.json"
            tampered = copy.deepcopy(json.loads(self.full_manifest))
            tampered["target"] = "aarch64-apple-darwin"
            tampered_raw = RECEIPT.canonical(tampered)
            self.write_manifest(manifest, tampered_raw)
            self.write_archive(archive, tampered_raw, target="aarch64-apple-darwin")
            with self.patched_external_verifiers(), self.assertRaisesRegex(
                RECEIPT.ReceiptError, "abi-manifest-target-binding"
            ):
                RECEIPT.create(self.args(
                    archive=archive, abi_manifest=manifest, output=output,
                ))

    def test_duplicate_fake_and_appended_markers_are_rejected(self):
        with tempfile.TemporaryDirectory(prefix="sc-core-receipt-test-") as directory:
            root = Path(directory)
            archive = root / "libsuperconnect_core.a"
            manifest = root / "core-abi-manifest-v1.json"
            output = root / "receipt.json"
            self.write_manifest(manifest, self.full_manifest)
            expected = self.marker(self.full_manifest)
            self.write_archive(archive, self.full_manifest, markers=[expected, expected])
            with self.patched_external_verifiers(), self.assertRaisesRegex(
                RECEIPT.ReceiptError, "abi-marker-duplicate"
            ):
                RECEIPT.create(self.args(
                    archive=archive, abi_manifest=manifest, output=output,
                ))

            fake = expected.replace(b"sha256=", b"sha256=" + b"0" * 64 + b"ignored=", 1)
            self.write_archive(archive, self.full_manifest, markers=[fake])
            with self.patched_external_verifiers(), self.assertRaisesRegex(
                RECEIPT.ReceiptError, "abi-marker-binding"
            ):
                RECEIPT.create(self.args(
                    archive=archive, abi_manifest=manifest, output=output,
                ))

            self.write_archive(archive, self.full_manifest)
            archive.write_bytes(archive.read_bytes() + expected)
            with self.patched_external_verifiers(), self.assertRaisesRegex(
                RECEIPT.ReceiptError, "archive-(trailing-bytes|member-header)"
            ):
                RECEIPT.create(self.args(
                    archive=archive, abi_manifest=manifest, output=output,
                ))

    def test_manifest_mutation_after_receipt_is_rejected(self):
        with tempfile.TemporaryDirectory(prefix="sc-core-receipt-test-") as directory:
            root = Path(directory)
            archive = root / "libsuperconnect_core.a"
            manifest = root / "core-abi-manifest-v1.json"
            output = root / "receipt.json"
            self.write_manifest(manifest, self.full_manifest)
            self.write_archive(archive, self.full_manifest)
            with self.patched_external_verifiers():
                RECEIPT.create(self.args(
                    archive=archive, abi_manifest=manifest, output=output,
                ))
                mutated = copy.deepcopy(json.loads(self.full_manifest))
                mutated["typedefs"][0]["type"]["spelled"] += " "
                manifest.write_bytes(RECEIPT.canonical(mutated))
                with self.assertRaisesRegex(RECEIPT.ReceiptError, "abi-manifest-current-binding"):
                    RECEIPT.verify(self.args(
                        archive=archive, abi_manifest=manifest, receipt=output,
                    ))

    def test_receipt_rejects_noncanonical_duplicate_keys_and_source_tamper(self):
        with tempfile.TemporaryDirectory(prefix="sc-core-receipt-test-") as directory:
            root = Path(directory)
            archive = root / "libsuperconnect_core.a"
            manifest = root / "core-abi-manifest-v1.json"
            output = root / "receipt.json"
            self.write_manifest(manifest, self.full_manifest)
            self.write_archive(archive, self.full_manifest)
            with self.patched_external_verifiers():
                value = RECEIPT.create(self.args(
                    archive=archive, abi_manifest=manifest, output=output,
                ))
                value["source"]["gitSha"] = "0" * 40
                output.write_bytes(RECEIPT.canonical(value))
                with self.assertRaisesRegex(RECEIPT.ReceiptError, "artifact-marker-metadata"):
                    RECEIPT.verify(self.args(
                        archive=archive, abi_manifest=manifest, receipt=output,
                    ))
                output.write_text(json.dumps(value, indent=2), encoding="utf-8")
                with self.assertRaisesRegex(RECEIPT.ReceiptError, "receipt-not-canonical"):
                    RECEIPT.load(output)
                output.write_text('{"contract":{},"contract":{}}\n', encoding="utf-8")
                with self.assertRaisesRegex(RECEIPT.ReceiptError, "json-duplicate-key"):
                    RECEIPT.load(output)

    def test_dev_ffi_is_not_receiptable(self):
        with tempfile.TemporaryDirectory(prefix="sc-core-receipt-test-") as directory:
            root = Path(directory)
            with self.assertRaisesRegex(RECEIPT.ReceiptError, "build-profile-not-receiptable"):
                RECEIPT.create(self.args(
                    archive=root / "archive.a",
                    abi_manifest=root / "manifest.json",
                    output=root / "receipt.json",
                    profile="dev-ffi",
                ))

    def test_dev_builder_removes_owned_stale_receipt(self):
        with tempfile.TemporaryDirectory(prefix="sc-core-dev-builder-") as directory:
            root = Path(directory)
            tools = root / "tools"
            tools.mkdir()
            # A minimal ELF64 ET_REL with a section-zero header in a normal ar.
            elf = struct.pack(
                "<16sHHIQQQIHHHHHH", bytes.fromhex("7f454c46020101"),
                1, 183, 1, 0, 0, 64, 0, 64, 0, 0, 64, 1, 0,
            ) + bytes(64)
            (tools / "fixture.a").write_bytes(b"!<arch>\n" + self.ar_member(elf))
            cargo = tools / "cargo"
            cargo.write_text(
                """#!/usr/bin/env python3
import pathlib
import sys
if sys.argv[1:] == ["--version"]:
    print("cargo 1.97.1 (fixture)")
    raise SystemExit(0)
args = sys.argv[1:]
target = args[args.index("--target") + 1]
profile = args[args.index("--profile") + 1]
target_dir = pathlib.Path(args[args.index("--target-dir") + 1])
archive = target_dir / target / profile / "libsuperconnect_core.a"
archive.parent.mkdir(parents=True, exist_ok=True)
archive.write_bytes(pathlib.Path(__file__).with_name("fixture.a").read_bytes())
""",
                encoding="utf-8",
            )
            rustc = tools / "rustc"
            rustc.write_text('#!/bin/sh\necho "rustc 1.97.1 (fixture)"\n', encoding="utf-8")
            rustdoc = tools / "rustdoc"
            rustdoc.write_text('#!/bin/sh\necho "rustdoc 1.97.1 (fixture)"\n', encoding="utf-8")
            for executable in (cargo, rustc, rustdoc):
                executable.chmod(0o755)
            output_root = root / "output"
            stale = output_root / "aarch64-linux-android/dev-ffi/core-ffi-receipt-v1.json"
            stale.parent.mkdir(parents=True)
            stale.write_text("stale receipt", encoding="utf-8")
            environment = os.environ.copy()
            environment.update(
                {
                    "PYTHONDONTWRITEBYTECODE": "1",
                    "SC_CORE_CARGO_BIN": str(cargo),
                    "SC_CORE_RUSTC_BIN": str(rustc),
                    "SC_CORE_RUSTDOC_BIN": str(rustdoc),
                    "SC_CORE_FFI_OUTPUT_ROOT": str(output_root),
                    "SC_CORE_CARGO_TARGET_DIR": str(root / "cargo-target"),
                }
            )
            result = subprocess.run(
                [
                    "bash", str(ROOT / "tools/build-core-ffi.sh"),
                    "--target", "aarch64-linux-android",
                    "--profile", "dev-ffi",
                    "--variant", "full",
                ],
                check=False,
                capture_output=True,
                text=True,
                env=environment,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse(stale.exists())
            self.assertIn("core_ffi_diagnostic_built_no_receipt", result.stdout)

    def test_header_drift_fails_manifest_set_check(self):
        with tempfile.TemporaryDirectory(prefix="sc-core-header-drift-") as directory:
            include_dir = Path(directory) / "include"
            shutil.copytree(ROOT / "core/include", include_dir)
            umbrella = include_dir / "superconnect_core.h"
            umbrella.write_text(
                umbrella.read_text(encoding="utf-8")
                + "\nScStatus sc_receipt_header_drift_fixture_v1(void);\n",
                encoding="utf-8",
            )
            result = subprocess.run(
                [
                    "python3", str(ROOT / "tools/core_abi_manifest.py"),
                    "generate-set", "--check", "--include-dir", str(include_dir),
                ],
                check=False,
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("public function declarations differ", result.stderr)


if __name__ == "__main__":
    unittest.main()
