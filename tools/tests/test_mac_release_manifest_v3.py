#!/usr/bin/env python3
"""Fail-closed tests for the Mac commercial v3 release-base binder."""

from __future__ import annotations

import copy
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

from mac_release_manifest import CAPABILITIES  # noqa: E402
from mac_release_manifest_v3 import (  # noqa: E402
    bind_mac_release_base_v3,
    parse_args,
)
from release_manifest import ReleaseManifestError, hash_artifact  # noqa: E402
from release_source_provenance import _ReleaseSourceFixture  # noqa: E402


class FakeVerifier:
    def __init__(self, mutate_bound: bool = False) -> None:
        self.mutate_bound = mutate_bound
        self.calls: list[tuple[Path, bool]] = []

    def inspect(self, app: Path, source_git_sha: str, *, canonical_name: bool) -> dict:
        self.calls.append((app, canonical_name))
        if self.mutate_bound and not canonical_name:
            (app / "Contents/mutation").write_text("changed\n", encoding="utf-8")
        return {
            "sha256": hash_artifact(app)[1],
            "bundleId": "com.superconnect.mac",
            "version": "1.0.0",
            "build": "1",
            "signerSha256": "a" * 64,
        }


class MacReleaseManifestV3Tests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-mac-release-v3-")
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
        self.base = {
            "release": {
                "id": "fixture-standard-release-1",
                "gitSha": "1" * 40,
                "dirty": False,
                "createdAtUtc": "2026-08-27T00:00:00Z",
                "version": "1.0.0",
                "build": "1",
            },
            "commercial": {
                "contractId": "SC-COMMERCIAL-OFFERINGS-v1",
                "edition": "standard",
                "storefront": "appgallery",
                "platform": "harmonyos",
                "offerId": "supporter-6",
                "grant": "supporter",
                "salesModel": "one-time-digital-grant",
                "currency": "CNY",
                "priceMinor": 2800,
                "priceObservationSha256": "b" * 64,
                "productId": "com.superconnect.commercial.supporter6.v1",
                "listingId": "superconnect-cn-harmony",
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
        }
        self.original_base = copy.deepcopy(self.base)
        self.base_path = self.release_set / "empty-base-v3.json"
        self.output = self.release_set / "mac-standard-base-v3.json"
        self.write_base()
        self.app = self.root / "Superconnect.app"
        executable = self.app / "Contents/MacOS/superconnect"
        executable.parent.mkdir(parents=True)
        executable.write_bytes(b"fixture executable\n")
        executable.chmod(0o755)

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def write_base(self) -> None:
        self.base_path.write_text(
            json.dumps(self.base, indent=2, sort_keys=True) + "\n", encoding="utf-8"
        )

    def bind(self, verifier: FakeVerifier | None = None, authority: dict | None = None):
        return bind_mac_release_base_v3(
            self.base_path,
            self.app,
            self.output,
            FakeVerifier() if verifier is None else verifier,
            commercial_authority=self.authority if authority is None else authority,
            _source_fixture=_ReleaseSourceFixture("1" * 40),
        )

    def test_mac_base_binds_artifact_receipt_core_abi_and_commercial_product(self) -> None:
        verifier = FakeVerifier()
        document, message = self.bind(verifier)
        artifact = document["artifacts"][0]
        bound = self.release_set / artifact["file"]
        receipt = self.release_set / artifact["signing"]["inspectionReceipt"]
        self.assertEqual([(self.app, True), (bound, False)], verifier.calls)
        self.assertEqual("standard", artifact["edition"])
        self.assertEqual(CAPABILITIES, artifact["capabilities"])
        self.assertEqual({"aarch64-apple-darwin", "x86_64-apple-darwin"}, {
            item["target"] for item in artifact["coreAbis"]
        })
        self.assertEqual(
            artifact["signing"]["inspectionReceiptSha256"],
            hashlib.sha256(receipt.read_bytes()).hexdigest(),
        )
        inspection = json.loads(receipt.read_text(encoding="utf-8"))
        self.assertEqual("superconnect.mac-release-inspection", inspection["contract"]["name"])
        self.assertEqual(artifact["sha256"], inspection["artifact"]["sha256"])
        self.assertEqual("supporter", document["commercial"]["grant"])
        self.assertIn("mac-release-base-v3-created", message)
        self.assertEqual(document, json.loads(self.output.read_text(encoding="utf-8")))

    def test_unverified_real_price_authority_blocks_binding(self) -> None:
        with self.assertRaises(ReleaseManifestError) as raised:
            self.bind(authority=json.loads(
                (ROOT / "architecture/commercial-offerings-v1.json").read_text(encoding="utf-8")
            ))
        self.assertEqual("store-price-unverified", raised.exception.code)
        self.assertFalse(self.output.exists())

    def test_product_platform_and_version_cannot_be_relabelled(self) -> None:
        for field, value, code in (
            ("productId", "com.superconnect.commercial.all-device66.v1", "store-product-id"),
            ("platform", "ipados", "commercial"),
        ):
            with self.subTest(field=field):
                self.base["commercial"][field] = value
                self.write_base()
                with self.assertRaises(ReleaseManifestError) as raised:
                    self.bind()
                self.assertEqual(code, raised.exception.code)
                self.base = copy.deepcopy(self.original_base)
        self.base["release"]["build"] = "2"
        self.write_base()
        with self.assertRaises(ReleaseManifestError) as raised:
            self.bind()
        self.assertEqual("version-build-mismatch", raised.exception.code)

    def test_mutated_bound_copy_rolls_back_artifact_and_receipt(self) -> None:
        with self.assertRaises(ReleaseManifestError) as raised:
            self.bind(FakeVerifier(mutate_bound=True))
        self.assertEqual("bound-artifact", raised.exception.code)
        self.assertFalse(self.output.exists())
        self.assertEqual([], list(self.release_set.glob("inspections/**/*.json")))
        self.assertEqual([], list(self.release_set.glob("artifacts/macos/*.app")))

    def test_output_and_symlink_inputs_are_rejected_without_replacement(self) -> None:
        self.bind()
        original = self.output.read_bytes()
        with self.assertRaises(ReleaseManifestError) as raised:
            self.bind()
        self.assertEqual("output-path", raised.exception.code)
        self.assertEqual(original, self.output.read_bytes())

        linked = self.root / "linked-base.json"
        linked.symlink_to(self.base_path)
        fresh = self.release_set / "other-base-v3.json"
        with self.assertRaises(ReleaseManifestError) as raised:
            bind_mac_release_base_v3(
                linked,
                self.app,
                fresh,
                FakeVerifier(),
                commercial_authority=self.authority,
                _source_fixture=_ReleaseSourceFixture("1" * 40),
            )
        self.assertEqual("input-symlink", raised.exception.code)

    def test_crash_retry_reuses_exact_content_addressed_artifact_and_receipt(self) -> None:
        first, _ = self.bind()
        artifact = first["artifacts"][0]
        receipt = self.release_set / artifact["signing"]["inspectionReceipt"]
        artifact_path = self.release_set / artifact["file"]
        receipt_before = receipt.read_bytes()
        artifact_before = hash_artifact(artifact_path)
        self.output.unlink()
        second, _ = self.bind()
        self.assertEqual(first, second)
        self.assertEqual(receipt_before, receipt.read_bytes())
        self.assertEqual(artifact_before, hash_artifact(artifact_path))

    def test_cli_rejects_retired_or_duplicate_options(self) -> None:
        base = [
            "--base-draft", "base.json", "--standard-app", "Superconnect.app",
            "--output", "release.json", "--expected-signer-sha256", "a" * 64,
        ]
        self.assertEqual(Path("Superconnect.app"), parse_args(base).standard_app)
        for mutation in (
            base + ["--vip-app", "Vip.app"],
            ["--standard-app=Superconnect.app"] + base,
            base + ["--standard-app", "Other.app"],
        ):
            with contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit):
                    parse_args(mutation)


if __name__ == "__main__":
    unittest.main()
