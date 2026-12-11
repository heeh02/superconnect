#!/usr/bin/env python3
"""Release-set fixtures for the Mac to Android v3 binders."""

from __future__ import annotations

import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from android_standard_release_inspector import CAPABILITIES, PRODUCT_MARKERS, ROLES  # noqa: E402
from android_release_manifest_v3 import bind_android_release_manifest_v3, parse_args  # noqa: E402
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


class FakeAndroidVerifier:
    def __init__(self, mutate_bound: bool = False, signer_drift: bool = False) -> None:
        self.mutate_bound = mutate_bound
        self.signer_drift = signer_drift
        self.calls: list[Path] = []

    def inspect(self, apk: Path) -> dict:
        self.calls.append(apk)
        if self.mutate_bound and "android" in apk.parts:
            apk.write_bytes(b"mutated bound APK\n")
        signer = "c" * 64 if self.signer_drift and len(self.calls) > 1 else "a" * 64
        return {
            "sha256": hashlib.sha256(apk.read_bytes()).hexdigest(),
            "bundleId": "com.superconnect.receiver",
            "version": "1.0.0",
            "build": "1000003",
            "signerSha256": signer,
            "roles": ROLES,
            "capabilities": CAPABILITIES,
            "productMarkers": PRODUCT_MARKERS,
            "coreMemberSha256": "d" * 64,
        }


class AndroidReleaseManifestV3Tests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-android-release-v3-")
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
                "id": "fixture-android-release-1",
                "gitSha": "3" * 40,
                "dirty": False,
                "createdAtUtc": "2026-08-27T00:00:00Z",
                "version": "1.0.0",
                "build": "1",
            },
            "commercial": {
                "contractId": "SC-COMMERCIAL-OFFERINGS-v1",
                "edition": "standard",
                "storefront": "appgallery",
                "platform": "android",
                "offerId": "supporter-6",
                "grant": "supporter",
                "salesModel": "one-time-digital-grant",
                "currency": "CNY",
                "priceMinor": 2800,
                "priceObservationSha256": "b" * 64,
                "productId": "com.superconnect.commercial.supporter6.v1",
                "listingId": "superconnect-cn-android",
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
            _source_fixture=_ReleaseSourceFixture("3" * 40),
        )
        self.apk = self.root / "superconnect-standard-release.apk"
        self.apk.write_bytes(b"signed Android release fixture\n")
        self.output = self.release_set / "release-manifest-v3.json"

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def bind(self, verifier=None, authority=None):
        return bind_android_release_manifest_v3(
            self.mac_base,
            self.apk,
            self.output,
            FakeAndroidVerifier() if verifier is None else verifier,
            commercial_authority=self.authority if authority is None else authority,
            _source_fixture=_ReleaseSourceFixture("3" * 40),
        )

    def test_android_native_build_and_release_build_remain_distinct(self) -> None:
        verifier = FakeAndroidVerifier()
        manifest, message = self.bind(verifier)
        android = manifest["artifacts"][0]
        self.assertEqual("android", android["platform"])
        self.assertEqual("1000003", android["build"])
        self.assertEqual("1", android["releaseBuild"])
        self.assertEqual(ROLES, android["roles"])
        self.assertEqual(CAPABILITIES, android["capabilities"])
        self.assertEqual("aarch64-linux-android", android["coreAbis"][0]["target"])
        receipt = self.release_set / android["signing"]["inspectionReceipt"]
        self.assertEqual(hashlib.sha256(receipt.read_bytes()).hexdigest(),
                         android["signing"]["inspectionReceiptSha256"])
        self.assertEqual(3, len(verifier.calls))
        self.assertIn("release-manifest-v3-created", message)

    def test_real_unverified_price_blocks_android_binding(self) -> None:
        current = json.loads(
            (ROOT / "architecture/commercial-offerings-v1.json").read_text(encoding="utf-8")
        )
        with self.assertRaises(ReleaseManifestError) as raised:
            self.bind(authority=current)
        self.assertEqual("store-price-unverified", raised.exception.code)

    def test_mutated_copy_and_signer_drift_roll_back(self) -> None:
        for verifier in (FakeAndroidVerifier(mutate_bound=True), FakeAndroidVerifier(signer_drift=True)):
            with self.assertRaises(ReleaseManifestError) as raised:
                self.bind(verifier)
            self.assertEqual("bound-artifact", raised.exception.code)
            self.assertFalse(self.output.exists())
            self.assertEqual([], list(self.release_set.glob("inspections/android/*.json")))
            self.assertEqual([], list(self.release_set.glob("artifacts/android/*.apk")))

    def test_mac_receipt_tamper_is_rejected_before_apk_copy(self) -> None:
        base = json.loads(self.mac_base.read_text(encoding="utf-8"))
        receipt = self.release_set / base["artifacts"][0]["signing"]["inspectionReceipt"]
        receipt.write_bytes(b"tampered\n")
        with self.assertRaises(ReleaseManifestError) as raised:
            self.bind()
        self.assertEqual("base-draft", raised.exception.code)
        self.assertEqual([], list(self.release_set.glob("artifacts/android/*.apk")))

    def test_crash_retry_reuses_exact_apk_and_receipt(self) -> None:
        first, _ = self.bind()
        android = first["artifacts"][0]
        artifact = self.release_set / android["file"]
        receipt = self.release_set / android["signing"]["inspectionReceipt"]
        before = (artifact.read_bytes(), receipt.read_bytes())
        self.output.unlink()
        second, _ = self.bind()
        self.assertEqual(first, second)
        self.assertEqual(before, (artifact.read_bytes(), receipt.read_bytes()))

    def test_product_version_and_cli_are_exact(self) -> None:
        data = json.loads(self.mac_base.read_text(encoding="utf-8"))
        data["commercial"]["platform"] = "harmonyos"
        self.mac_base.write_text(json.dumps(data), encoding="utf-8")
        with self.assertRaises(ReleaseManifestError) as raised:
            self.bind()
        self.assertEqual("base-commercial", raised.exception.code)
        parsed = parse_args([
            "--base-draft", "base.json",
            "--standard-apk", "standard.apk",
            "--output", "manifest.json",
            "--expected-signer-sha256", "a" * 64,
        ])
        self.assertEqual(Path("standard.apk"), parsed.standard_apk)


if __name__ == "__main__":
    unittest.main()
