#!/usr/bin/env python3
"""Release-set fixtures for the Mac to Windows v3 binder."""

from __future__ import annotations

import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from mac_release_manifest_v3 import bind_mac_release_base_v3  # noqa: E402
from release_core_abi import expected_core_abis  # noqa: E402
from release_manifest import ReleaseManifestError, hash_artifact  # noqa: E402
from release_source_provenance import _ReleaseSourceFixture  # noqa: E402
from windows_release_manifest_v3 import (  # noqa: E402
    CAPABILITIES,
    PRODUCT_MARKERS,
    ROLES,
    bind_windows_release_manifest_v3,
)
from windows_release_receipt import WindowsReleaseReceiptError, create  # noqa: E402


class FakeMacVerifier:
    def inspect(self, app: Path, source_git_sha: str, *, canonical_name: bool) -> dict:
        return {
            "sha256": hash_artifact(app)[1],
            "bundleId": "com.superconnect.mac",
            "version": "1.0.0",
            "build": "1",
            "signerSha256": "b" * 64,
        }


class WindowsReleaseManifestV3Tests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-windows-release-v3-")
        self.root = Path(self.temporary.name)
        self.release_set = self.root / "release-set"
        self.release_set.mkdir()
        self.authority = json.loads(
            (ROOT / "architecture/commercial-offerings-v1.json").read_text(encoding="utf-8")
        )
        for product in self.authority["plannedStoreProducts"]:
            product["pricePointStatus"] = "VERIFIED"
            product["supporterPriceObservationSha256"] = "b" * 64
            product["allDevicePriceObservationSha256"] = "c" * 64
        self.source_sha = "4" * 40
        self.signer = "a" * 64
        self.empty = self.release_set / "empty-v3.json"
        self.empty.write_text(json.dumps({
            "release": {
                "id": "fixture-windows-release-1",
                "gitSha": self.source_sha,
                "dirty": False,
                "createdAtUtc": "2026-08-27T00:00:00Z",
                "version": "1.0.0",
                "build": "1",
            },
            "commercial": {
                "contractId": "SC-COMMERCIAL-OFFERINGS-v1",
                "edition": "standard",
                "storefront": "microsoft-store",
                "platform": "windows",
                "offerId": "supporter-6",
                "grant": "supporter",
                "salesModel": "one-time-digital-grant",
                "currency": "CNY",
                "priceMinor": 2800,
                "priceObservationSha256": "b" * 64,
                "productId": "superconnect-supporter-6-v1",
                "listingId": "superconnect-windows-cn",
            },
            "compatibility": {
                "companionCompatibilityId": "sc-core1-frame1-auth1-record1-cap1",
                "coreAbi": 1,
                "secureConnection": "SC-SECURE-CONNECTION-v1",
                "protocol": {
                    "frame": 1,
                    "auth": "SC-AUTH-v1",
                    "record": "SC-RECORD-v1",
                    "capability": 1,
                },
            },
            "artifacts": [],
        }, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        self.mac = self.root / "Superconnect.app"
        (self.mac / "Contents").mkdir(parents=True)
        (self.mac / "Contents/executable").write_bytes(b"mac\n")
        self.mac_base = self.release_set / "mac-base-v3.json"
        bind_mac_release_base_v3(
            self.empty,
            self.mac,
            self.mac_base,
            FakeMacVerifier(),
            commercial_authority=self.authority,
            _source_fixture=_ReleaseSourceFixture(self.source_sha),
        )
        self.msix = self.root / "Superconnect.Standard.msix"
        self.exe = self.root / "superconnect.exe"
        self.msix.write_bytes(b"signed windows msix\n")
        self.exe.write_bytes(b"signed windows exe\n")
        self.observation = self.root / "core.json"
        self.observation.write_text(json.dumps({
            "contract": {"name": "superconnect.core-abi-behavior-probe", "version": 1},
            "observations": {
                "abiVersion": 1,
                "abiIdentity": expected_core_abis("windows")["x86_64-pc-windows-msvc"],
            },
        }), encoding="utf-8")
        self.receipt = self.root / "inspection.json"
        self.write_receipt(timestamped=True)
        self.output = self.release_set / "release-manifest-v3.json"

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def write_receipt(self, *, timestamped: bool) -> None:
        self.receipt.unlink(missing_ok=True)
        create(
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
            certificate_thumbprint="c" * 40,
            timestamped=timestamped,
            core_observation=self.observation,
            output=self.receipt,
        )

    def bind(self, authority=None, signer=None):
        return bind_windows_release_manifest_v3(
            self.mac_base,
            self.msix,
            self.receipt,
            self.output,
            expected_signer_sha256=self.signer if signer is None else signer,
            commercial_authority=self.authority if authority is None else authority,
            _source_fixture=_ReleaseSourceFixture(self.source_sha),
        )

    def test_windows_manifest_binds_msix_receipt_core_signer_and_receiver_contract(self) -> None:
        manifest, message = self.bind()
        windows = manifest["artifacts"][1]
        self.assertEqual("windows", windows["platform"])
        self.assertEqual("Superconnect.Standard", windows["bundleId"])
        self.assertEqual("1", windows["build"])
        self.assertEqual("1", windows["releaseBuild"])
        self.assertEqual(ROLES, windows["roles"])
        self.assertEqual(CAPABILITIES, windows["capabilities"])
        self.assertEqual(PRODUCT_MARKERS, windows["productMarkers"])
        self.assertEqual("x86_64-pc-windows-msvc", windows["coreAbis"][0]["target"])
        copied = self.release_set / windows["signing"]["inspectionReceipt"]
        self.assertEqual(hashlib.sha256(copied.read_bytes()).hexdigest(),
                         windows["signing"]["inspectionReceiptSha256"])
        self.assertIn("release-manifest-v3-created", message)

    def test_unverified_price_timestamp_and_signer_fail_closed(self) -> None:
        current = json.loads(
            (ROOT / "architecture/commercial-offerings-v1.json").read_text(encoding="utf-8")
        )
        with self.assertRaises(ReleaseManifestError) as raised:
            self.bind(authority=current)
        self.assertEqual("store-price-unverified", raised.exception.code)
        self.write_receipt(timestamped=False)
        with self.assertRaises(WindowsReleaseReceiptError) as raised:
            self.bind()
        self.assertEqual("receipt-binding", raised.exception.code)
        self.write_receipt(timestamped=True)
        with self.assertRaises(WindowsReleaseReceiptError) as raised:
            self.bind(signer="d" * 64)
        self.assertEqual("receipt-binding", raised.exception.code)

    def test_msix_or_mac_receipt_tamper_is_rejected_before_publish(self) -> None:
        self.msix.write_bytes(b"tampered msix\n")
        with self.assertRaises(WindowsReleaseReceiptError):
            self.bind()
        self.assertFalse(self.output.exists())
        self.msix.write_bytes(b"signed windows msix\n")
        self.write_receipt(timestamped=True)
        base = json.loads(self.mac_base.read_text(encoding="utf-8"))
        mac_receipt = self.release_set / base["artifacts"][0]["signing"]["inspectionReceipt"]
        mac_receipt.write_bytes(b"tampered mac receipt\n")
        with self.assertRaises(ReleaseManifestError) as raised:
            self.bind()
        self.assertEqual("base-draft", raised.exception.code)

    def test_crash_retry_reuses_exact_msix_and_receipt(self) -> None:
        first, _ = self.bind()
        windows = first["artifacts"][1]
        artifact = self.release_set / windows["file"]
        receipt = self.release_set / windows["signing"]["inspectionReceipt"]
        before = (artifact.read_bytes(), receipt.read_bytes())
        self.output.unlink()
        second, _ = self.bind()
        self.assertEqual(first, second)
        self.assertEqual(before, (artifact.read_bytes(), receipt.read_bytes()))


if __name__ == "__main__":
    unittest.main()
