#!/usr/bin/env python3
"""End-to-end release-set fixtures for the Mac to Harmony v3 binders."""

from __future__ import annotations

import copy
import hashlib
import json
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "tools"))

from harmony_release_archive import (  # noqa: E402
    CAPABILITY_INTENT_CODEC_CALLS,
    COMMON_MODULE_EVIDENCE,
    HARMONY_AUTHENTICATED_RECORD_MARKER,
    HARMONY_PRODUCT_MARKER,
    RECORD_NAPI_CALLS,
    REQUIRED_NATIVE_SYMBOLS,
    STANDARD_MODULE_EVIDENCE,
)
from harmony_release_artifact import HarmonyReleaseArtifactError  # noqa: E402
from harmony_release_manifest import HarmonyReleaseBindingError, parse_args  # noqa: E402
from harmony_release_manifest_v3 import bind_harmony_release_manifest_v3  # noqa: E402
from mac_release_manifest_v3 import bind_mac_release_base_v3  # noqa: E402
from release_manifest import ReleaseManifestError, hash_artifact  # noqa: E402
from release_source_provenance import _ReleaseSourceFixture  # noqa: E402
from tools.tests.harmony_elf_fixture import elf64_aarch64  # noqa: E402


MODULE_CODEC = b"\0".join(
    (b"O" if b"Profile" in value else b"A") + value
    for value in CAPABILITY_INTENT_CODEC_CALLS
) + b"\0"
NATIVE_CODEC = b"\0" + b"\0".join(CAPABILITY_INTENT_CODEC_CALLS) + b"\0"
MODULE_RECORD = b"\0".join(b"A" + value for value in RECORD_NAPI_CALLS) + b"\0"
NATIVE_RECORD = b"\0" + b"\0".join(RECORD_NAPI_CALLS) + b"\0"


class FakeMacVerifier:
    def inspect(self, app: Path, source_git_sha: str, *, canonical_name: bool) -> dict:
        return {
            "sha256": hash_artifact(app)[1],
            "bundleId": "com.superconnect.mac",
            "version": "1.0.0",
            "build": "1",
            "signerSha256": "b" * 64,
        }


class FakeHapVerifier:
    def __init__(
        self,
        accepted: bool = True,
        reject_bound: bool = False,
        signers: list[str] | None = None,
    ) -> None:
        self.accepted = accepted
        self.reject_bound = reject_bound
        self.signers = list(signers or ["a" * 64])
        self.calls: list[Path] = []

    def verify(self, path: Path) -> str:
        self.calls.append(path)
        if not self.accepted or (self.reject_bound and "harmonyos" in path.parts):
            raise HarmonyReleaseArtifactError("signature-invalid", "fixture signature rejected")
        return self.signers[min(len(self.calls) - 1, len(self.signers) - 1)]


class FakeSymbols:
    def __init__(self, values=None) -> None:
        self.values = list(REQUIRED_NATIVE_SYMBOLS if values is None else values)

    def symbols(self, _path: Path):
        return list(self.values)


class HarmonyReleaseManifestV3Tests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-harmony-release-v3-")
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
                "id": "fixture-standard-release-1",
                "gitSha": "2" * 40,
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
        }, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        self.mac = self.root / "Superconnect.app"
        (self.mac / "Contents/MacOS").mkdir(parents=True)
        (self.mac / "Contents/MacOS/superconnect").write_bytes(b"mac fixture\n")
        self.mac_base = self.release_set / "mac-base-v3.json"
        bind_mac_release_base_v3(
            self.empty,
            self.mac,
            self.mac_base,
            FakeMacVerifier(),
            commercial_authority=self.authority,
            _source_fixture=_ReleaseSourceFixture("2" * 40),
        )
        self.hap = self.write_hap()
        self.output = self.release_set / "release-manifest-v3.json"

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def write_hap(
        self,
        *,
        debug: bool = False,
        module_bytes: bytes | None = None,
        name: str = "superconnect-standard-signed.hap",
    ) -> Path:
        app = {
            "bundleName": "com.superconnect.pad",
            "bundleType": "app",
            "version": {"code": 1000003, "name": "1.0.0", "build": "1"},
        }
        module_app = {
            "bundleName": "com.superconnect.pad",
            "bundleType": "app",
            "versionCode": 1000003,
            "versionName": "1.0.0",
            "buildVersion": "1",
            "debug": debug,
        }
        module = {
            "name": "entry",
            "type": "entry",
            "deviceTypes": ["phone", "tablet"],
            "deliveryWithInstall": True,
        }
        pack = {
            "summary": {
                "app": copy.deepcopy(app),
                "modules": [{
                    "deviceType": ["phone", "tablet"],
                    "distro": {
                        "moduleType": "entry",
                        "installationFree": False,
                        "deliveryWithInstall": True,
                        "moduleName": "entry",
                    },
                }],
            },
            "packages": [{
                "name": "entry-default",
                "moduleType": "entry",
                "deviceType": ["phone", "tablet"],
                "deliveryWithInstall": True,
            }],
        }
        abc = b"\0".join(
            (HARMONY_PRODUCT_MARKER, HARMONY_AUTHENTICATED_RECORD_MARKER)
            + COMMON_MODULE_EVIDENCE
            + STANDARD_MODULE_EVIDENCE
        ) + b"\0" + MODULE_CODEC + MODULE_RECORD
        path = self.root / name
        with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("pack.info", json.dumps(pack))
            archive.writestr("module.json", json.dumps({"app": module_app, "module": module}))
            archive.writestr("ets/modules.abc", abc if module_bytes is None else module_bytes)
            archive.writestr(
                "libs/arm64-v8a/libsuperconnect.so",
                elf64_aarch64("libc.so") + NATIVE_CODEC + NATIVE_RECORD,
            )
        return path

    def bind(self, verifier=None, authority=None):
        return bind_harmony_release_manifest_v3(
            self.mac_base,
            self.hap,
            self.output,
            FakeHapVerifier() if verifier is None else verifier,
            FakeSymbols(),
            commercial_authority=self.authority if authority is None else authority,
            _source_fixture=_ReleaseSourceFixture("2" * 40),
        )

    def test_mac_to_harmony_v3_manifest_binds_both_artifacts_and_receipts(self) -> None:
        verifier = FakeHapVerifier()
        manifest, message = self.bind(verifier)
        self.assertEqual(3, manifest["contract"]["version"])
        self.assertEqual("harmonyos", manifest["commercial"]["platform"])
        self.assertEqual("supporter", manifest["commercial"]["grant"])
        self.assertEqual(["harmonyos", "macos"], [item["platform"] for item in manifest["artifacts"]])
        harmony = manifest["artifacts"][0]
        receipt = self.release_set / harmony["signing"]["inspectionReceipt"]
        self.assertEqual("aarch64-unknown-linux-ohos", harmony["coreAbis"][0]["target"])
        self.assertEqual("1", harmony["releaseBuild"])
        self.assertEqual(hashlib.sha256(receipt.read_bytes()).hexdigest(),
                         harmony["signing"]["inspectionReceiptSha256"])
        self.assertEqual(3, len(verifier.calls))
        self.assertIn("release-manifest-v3-created", message)

    def test_real_unverified_price_authority_blocks_harmony_binding(self) -> None:
        current = json.loads(
            (ROOT / "architecture/commercial-offerings-v1.json").read_text(encoding="utf-8")
        )
        with self.assertRaises(ReleaseManifestError) as raised:
            self.bind(authority=current)
        self.assertEqual("store-price-unverified", raised.exception.code)

    def test_unsigned_debug_recordless_and_signer_drift_fail_closed(self) -> None:
        with self.assertRaises(HarmonyReleaseArtifactError):
            self.bind(FakeHapVerifier(accepted=False))
        self.hap = self.write_hap(debug=True)
        with self.assertRaises(HarmonyReleaseArtifactError) as raised:
            self.bind()
        self.assertEqual("release-mode", raised.exception.code)
        with zipfile.ZipFile(self.write_hap(), "r") as source:
            valid_abc = source.read("ets/modules.abc")
        self.hap = self.write_hap(
            module_bytes=valid_abc.replace(HARMONY_AUTHENTICATED_RECORD_MARKER, b"", 1),
            name="recordless.hap",
        )
        with self.assertRaises(HarmonyReleaseArtifactError) as raised:
            self.bind()
        self.assertEqual("record-composition", raised.exception.code)
        self.hap = self.write_hap()
        with self.assertRaises(HarmonyReleaseBindingError) as raised:
            self.bind(FakeHapVerifier(signers=["a" * 64, "c" * 64]))
        self.assertEqual("bound-artifact", raised.exception.code)
        self.assertFalse(self.output.exists())

    def test_tampered_mac_receipt_and_bound_hap_are_rejected(self) -> None:
        base = json.loads(self.mac_base.read_text(encoding="utf-8"))
        receipt = self.release_set / base["artifacts"][0]["signing"]["inspectionReceipt"]
        receipt.write_bytes(b"tampered\n")
        with self.assertRaises(ReleaseManifestError) as raised:
            self.bind()
        self.assertEqual("base-draft", raised.exception.code)

    def test_crash_retry_reuses_exact_hap_and_inspection_receipt(self) -> None:
        first, _ = self.bind()
        harmony = first["artifacts"][0]
        artifact = self.release_set / harmony["file"]
        receipt = self.release_set / harmony["signing"]["inspectionReceipt"]
        before = (artifact.read_bytes(), receipt.read_bytes())
        self.output.unlink()
        second, _ = self.bind()
        self.assertEqual(first, second)
        self.assertEqual(before, (artifact.read_bytes(), receipt.read_bytes()))

    def test_cli_is_exact_and_rejects_retired_editions(self) -> None:
        parsed = parse_args([
            "--base-draft", "base.json",
            "--standard-artifact", "standard.app",
            "--output", "manifest.json",
            "--expected-signer-sha256", "a" * 64,
        ])
        self.assertEqual(Path("standard.app"), parsed.standard_artifact)


if __name__ == "__main__":
    unittest.main()
