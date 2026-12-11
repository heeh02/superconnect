#!/usr/bin/env python3
"""Release-set fixtures for the Mac to iPadOS v3 binder."""

from __future__ import annotations

import contextlib
import hashlib
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from ipados_release_manifest_v3 import (  # noqa: E402
    CAPABILITIES,
    PRODUCT_MARKERS,
    ROLES,
    bind_ipados_release_manifest_v3,
    parse_args,
)
from mac_release_manifest_v3 import bind_mac_release_base_v3  # noqa: E402
from release_manifest import ReleaseManifestError, hash_artifact  # noqa: E402
from release_source_provenance import _ReleaseSourceFixture  # noqa: E402


class FakeMacVerifier:
    def inspect(self, app: Path, source_git_sha: str, *, canonical_name: bool) -> dict:
        return {
            "sha256": hash_artifact(app)[1],
            "bundleId": "com.superconnect.mac",
            "version": "1.0.0",
            "build": "1",
            "signerSha256": "b" * 64,
        }


class FakeIPadVerifier:
    def __init__(self, *, mutate_bound: bool = False, signer_drift: bool = False) -> None:
        self.mutate_bound = mutate_bound
        self.signer_drift = signer_drift
        self.calls: list[Path] = []

    def inspect(self, ipa: Path) -> dict[str, str]:
        self.calls.append(ipa)
        if self.mutate_bound and "ipados" in ipa.parts:
            ipa.write_bytes(b"mutated iPadOS artifact\n")
        certificate = "c" * 64 if self.signer_drift and len(self.calls) > 1 else "a" * 64
        return {
            "bundleId": "com.superconnect.ipad",
            "version": "1.0.0",
            "build": "42",
            "certificateSha256": certificate,
            "teamId": "TEAM123456",
        }


class IPadReleaseManifestV3Tests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-ipados-release-v3-")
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
        self.empty = self.release_set / "empty-v3.json"
        self.empty.write_text(json.dumps({
            "release": {
                "id": "fixture-ipados-release-1",
                "gitSha": "4" * 40,
                "dirty": False,
                "createdAtUtc": "2026-08-27T00:00:00Z",
                "version": "1.0.0",
                "build": "1",
            },
            "commercial": {
                "contractId": "SC-COMMERCIAL-OFFERINGS-v1",
                "edition": "standard",
                "storefront": "app-store",
                "platform": "ipados",
                "offerId": "supporter-6",
                "grant": "supporter",
                "salesModel": "one-time-digital-grant",
                "currency": "CNY",
                "priceMinor": 2800,
                "priceObservationSha256": "b" * 64,
                "productId": "com.superconnect.commercial.supporter6.v1",
                "listingId": "superconnect-cn-ipados",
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
            _source_fixture=_ReleaseSourceFixture("4" * 40),
        )
        self.ipa = self.root / "SuperconnectIPad.ipa"
        self.ipa.write_bytes(b"signed iPadOS fixture\n")
        self.output = self.release_set / "release-manifest-v3.json"

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def bind(self, verifier=None, authority=None):
        return bind_ipados_release_manifest_v3(
            self.mac_base,
            self.ipa,
            self.output,
            FakeIPadVerifier() if verifier is None else verifier,
            commercial_authority=self.authority if authority is None else authority,
            _source_fixture=_ReleaseSourceFixture("4" * 40),
        )

    def test_ipados_v3_binds_native_build_receipt_and_core_identity(self) -> None:
        verifier = FakeIPadVerifier()
        manifest, message = self.bind(verifier)
        ipad = manifest["artifacts"][0]
        self.assertEqual("ipados", ipad["platform"])
        self.assertEqual("42", ipad["build"])
        self.assertEqual("1", ipad["releaseBuild"])
        self.assertEqual(ROLES, ipad["roles"])
        self.assertEqual(CAPABILITIES, ipad["capabilities"])
        self.assertEqual(PRODUCT_MARKERS, ipad["productMarkers"])
        self.assertEqual("aarch64-apple-ios", ipad["coreAbis"][0]["target"])
        receipt_path = self.release_set / ipad["signing"]["inspectionReceipt"]
        receipt_raw = receipt_path.read_bytes()
        receipt = json.loads(receipt_raw)
        self.assertEqual(
            receipt_raw,
            (json.dumps(receipt, sort_keys=True, separators=(",", ":")) + "\n").encode(),
        )
        self.assertEqual(hashlib.sha256(receipt_raw).hexdigest(),
                         ipad["signing"]["inspectionReceiptSha256"])
        self.assertEqual("TEAM123456", receipt["signing"]["teamId"])
        self.assertEqual(3, len(verifier.calls))
        self.assertIn("release-manifest-v3-created", message)

    def test_real_unverified_price_blocks_ipados_binding(self) -> None:
        current = json.loads(
            (ROOT / "architecture/commercial-offerings-v1.json").read_text(encoding="utf-8")
        )
        with self.assertRaises(ReleaseManifestError) as raised:
            self.bind(authority=current)
        self.assertEqual("store-price-unverified", raised.exception.code)

    def test_mutated_bound_ipa_and_signer_drift_roll_back(self) -> None:
        for verifier in (FakeIPadVerifier(mutate_bound=True), FakeIPadVerifier(signer_drift=True)):
            with self.subTest(verifier=type(verifier).__name__):
                with self.assertRaises((ReleaseManifestError, ValueError)):
                    self.bind(verifier)
                self.assertFalse(self.output.exists())
                artifacts = self.release_set / "artifacts/ipados"
                self.assertEqual([], list(artifacts.glob("*.ipa")) if artifacts.exists() else [])

    def test_tampered_mac_receipt_is_rejected_before_ipados_publication(self) -> None:
        base = json.loads(self.mac_base.read_text(encoding="utf-8"))
        receipt = self.release_set / base["artifacts"][0]["signing"]["inspectionReceipt"]
        receipt.write_bytes(b"tampered\n")
        with self.assertRaises(ReleaseManifestError) as raised:
            self.bind()
        self.assertEqual("base-draft", raised.exception.code)
        self.assertFalse(self.output.exists())

    def test_crash_retry_reuses_exact_ipa_and_receipt(self) -> None:
        first, _ = self.bind()
        ipad = first["artifacts"][0]
        artifact = self.release_set / ipad["file"]
        receipt = self.release_set / ipad["signing"]["inspectionReceipt"]
        before = (artifact.read_bytes(), receipt.read_bytes())
        self.output.unlink()
        second, _ = self.bind()
        self.assertEqual(first, second)
        self.assertEqual(before, (artifact.read_bytes(), receipt.read_bytes()))

    def test_cli_is_exact_and_keeps_ipa_identity_explicit(self) -> None:
        parsed = parse_args([
            "--base-draft", "base.json",
            "--standard-ipa", "SuperconnectIPad.ipa",
            "--output", "manifest.json",
            "--expected-team-id", "TEAM123456",
            "--expected-version", "1.0.0",
            "--expected-build", "42",
            "--expected-certificate-sha256", "a" * 64,
        ])
        self.assertEqual(Path("SuperconnectIPad.ipa"), parsed.standard_ipa)
        with contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit):
                parse_args(["--base", "base.json"])


if __name__ == "__main__":
    unittest.main()
