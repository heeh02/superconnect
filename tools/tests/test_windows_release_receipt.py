#!/usr/bin/env python3
"""Fail-closed tests for the Windows-native MSIX inspection receipt."""

from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from release_core_abi import expected_core_abis  # noqa: E402
from windows_release_receipt import (  # noqa: E402
    WindowsReleaseReceiptError,
    create,
    verify,
)


class WindowsReleaseReceiptTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-windows-release-receipt-")
        self.root = Path(self.temporary.name)
        self.msix = self.root / "Superconnect.Standard.msix"
        self.exe = self.root / "superconnect.exe"
        self.msix.write_bytes(b"signed msix fixture\n")
        self.exe.write_bytes(b"signed exe fixture\n")
        self.source_sha = "1" * 40
        self.signer = "a" * 64
        self.observation = self.root / "core-observation.json"
        self.write_observation(expected_core_abis("windows")["x86_64-pc-windows-msvc"])
        self.receipt = self.root / "inspection.json"

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def write_observation(self, identity: str) -> None:
        self.observation.write_text(json.dumps({
            "contract": {"name": "superconnect.core-abi-behavior-probe", "version": 1},
            "observations": {"abiVersion": 1, "abiIdentity": identity, "other": True},
        }), encoding="utf-8")

    def create(self, timestamped: bool = True):
        return create(
            source_sha=self.source_sha,
            msix=self.msix,
            artifact_name=self.msix.name,
            executable=self.exe,
            package_name="Superconnect.Standard",
            publisher="CN=Superconnect Publisher",
            version="1.0.0",
            build="1",
            architecture="x64",
            certificate_sha256=self.signer,
            certificate_thumbprint="b" * 40,
            timestamped=timestamped,
            core_observation=self.observation,
            output=self.receipt,
        )

    def assert_code(self, code: str, callback) -> None:
        with self.assertRaises(WindowsReleaseReceiptError) as raised:
            callback()
        self.assertEqual(code, raised.exception.code)

    def test_create_and_verify_bind_signed_msix_exe_store_and_core_identity(self) -> None:
        document = self.create()
        verified = verify(
            self.receipt,
            self.msix,
            source_sha=self.source_sha,
            certificate_sha256=self.signer,
            require_timestamp=True,
        )
        self.assertEqual(document, verified)
        self.assertEqual("Superconnect.Standard", verified["artifact"]["packageName"])
        self.assertEqual("x64", verified["artifact"]["architecture"])
        self.assertEqual("x86_64-pc-windows-msvc", verified["core"]["target"])
        self.assertEqual("1.0.0.1", verified["artifact"]["msixVersion"])
        raw = self.receipt.read_bytes()
        self.assertEqual(raw, (json.dumps(document, sort_keys=True, separators=(",", ":")) + "\n").encode())

    def test_timestamp_signer_source_and_msix_tamper_fail_closed(self) -> None:
        self.create(timestamped=False)
        self.assert_code(
            "receipt-binding",
            lambda: verify(
                self.receipt, self.msix, source_sha=self.source_sha,
                certificate_sha256=self.signer, require_timestamp=True,
            ),
        )
        self.assert_code(
            "receipt-binding",
            lambda: verify(
                self.receipt, self.msix, source_sha="2" * 40,
                certificate_sha256=self.signer, require_timestamp=False,
            ),
        )
        self.assert_code(
            "receipt-binding",
            lambda: verify(
                self.receipt, self.msix, source_sha=self.source_sha,
                certificate_sha256="c" * 64, require_timestamp=False,
            ),
        )
        self.msix.write_bytes(b"tampered msix\n")
        self.assert_code(
            "receipt-binding",
            lambda: verify(
                self.receipt, self.msix, source_sha=self.source_sha,
                certificate_sha256=self.signer, require_timestamp=False,
            ),
        )

    def test_wrong_core_identity_and_architecture_are_rejected(self) -> None:
        self.write_observation("f" * 16)
        self.assert_code("core-identity", self.create)
        self.write_observation(expected_core_abis("windows")["x86_64-pc-windows-msvc"])
        self.assert_code(
            "core-identity",
            lambda: create(
                source_sha=self.source_sha, msix=self.msix, artifact_name=self.msix.name,
                executable=self.exe, package_name="Superconnect.Standard",
                publisher="CN=Publisher", version="1.0.0", build="1",
                architecture="arm64", certificate_sha256=self.signer,
                certificate_thumbprint="b" * 40, timestamped=True,
                core_observation=self.observation, output=self.receipt,
            ),
        )

    def test_receipt_is_publish_once_canonical_and_duplicate_key_safe(self) -> None:
        self.create()
        before = self.receipt.read_bytes()
        self.assert_code("output-exists", self.create)
        self.assertEqual(before, self.receipt.read_bytes())
        value = json.loads(before)
        self.receipt.write_text(json.dumps(value, indent=2), encoding="utf-8")
        self.assert_code(
            "receipt-canonical",
            lambda: verify(
                self.receipt, self.msix, source_sha=self.source_sha,
                certificate_sha256=self.signer, require_timestamp=True,
            ),
        )
        self.receipt.write_text('{"contract":{},"contract":{}}', encoding="utf-8")
        self.assert_code(
            "receipt-duplicate-key",
            lambda: verify(
                self.receipt, self.msix, source_sha=self.source_sha,
                certificate_sha256=self.signer, require_timestamp=True,
            ),
        )

    def test_canonical_metadata_rewrite_cannot_relabel_package_version_or_executable(self) -> None:
        self.create()
        for owner, field, value in (
            ("artifact", "packageName", "bad package"),
            ("artifact", "publisher", ""),
            ("artifact", "version", "1.0"),
            ("artifact", "build", "0"),
            ("artifact", "msixVersion", "9.9.9.9"),
            ("executable", "file", "renamed.exe"),
            ("executable", "sha256", "bad"),
            ("signing", "certificateThumbprintSha1", "bad"),
        ):
            with self.subTest(owner=owner, field=field):
                document = json.loads(self.receipt.read_text(encoding="utf-8"))
                document[owner][field] = value
                self.receipt.write_text(
                    json.dumps(document, sort_keys=True, separators=(",", ":")) + "\n",
                    encoding="utf-8",
                )
                self.assert_code(
                    "receipt-binding",
                    lambda: verify(
                        self.receipt, self.msix, source_sha=self.source_sha,
                        certificate_sha256=self.signer, require_timestamp=True,
                    ),
                )
                self.receipt.unlink()
                self.create()

    def test_symlink_inputs_are_rejected(self) -> None:
        linked = self.root / "linked.msix"
        linked.symlink_to(self.msix)
        self.assert_code(
            "msix",
            lambda: create(
                source_sha=self.source_sha, msix=linked, artifact_name=linked.name,
                executable=self.exe, package_name="Superconnect.Standard",
                publisher="CN=Publisher", version="1.0.0", build="1",
                architecture="x64", certificate_sha256=self.signer,
                certificate_thumbprint="b" * 40, timestamped=True,
                core_observation=self.observation, output=self.receipt,
            ),
        )

    def test_windows_builder_and_ci_fixture_require_the_receipt_closure(self) -> None:
        builder = (ROOT / "windows/build-store-msix.ps1").read_text(encoding="utf-8")
        fixture = (ROOT / "windows/tests/build_store_msix_fixture.ps1").read_text(
            encoding="utf-8"
        )
        observer = (ROOT / "windows/tests/check_core_abi_observer_products.ps1").read_text(
            encoding="utf-8"
        )
        for token in (
            "SourceGitSha", "InspectionReceiptOutput", "windows_release_receipt.py",
            "-ObservationOutput $coreObservation", "--core-observation $coreObservation",
            '"verify", "--receipt"', "$publishedMsix", "$publishedReceipt",
        ):
            self.assertIn(token, builder)
        for token in ("-SourceGitSha", "-InspectionReceiptOutput", "$receiptBefore", "$badReceipt"):
            self.assertIn(token, fixture)
        self.assertIn("ObservationOutput", observer)
        self.assertIn("[IO.File]::Copy($standardOutput, $observationPath, $false)", observer)


if __name__ == "__main__":
    unittest.main()
