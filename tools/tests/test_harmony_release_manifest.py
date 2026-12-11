#!/usr/bin/env python3
"""Release-set fixtures for the one signed Harmony standard v2 binder."""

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
from harmony_release_manifest import (  # noqa: E402
    HarmonyReleaseBindingError,
    bind_harmony_release_manifest,
    parse_args,
)
from release_manifest import ReleaseManifestError, hash_artifact  # noqa: E402
from release_source_provenance import (  # noqa: E402
    ReleaseSourceProvenanceError,
    _ReleaseSourceFixture,
)
from tools.tests.harmony_elf_fixture import elf64_aarch64  # noqa: E402

MODULE_CODEC_EVIDENCE = b"\0".join(
    (b"O" if b"Profile" in value else b"A") + value
    for value in CAPABILITY_INTENT_CODEC_CALLS
) + b"\0"
NATIVE_CODEC_EVIDENCE = b"\0" + b"\0".join(CAPABILITY_INTENT_CODEC_CALLS) + b"\0"
MODULE_RECORD_EVIDENCE = b"\0".join(b"A" + value for value in RECORD_NAPI_CALLS) + b"\0"
NATIVE_RECORD_EVIDENCE = b"\0" + b"\0".join(RECORD_NAPI_CALLS) + b"\0"


class FakeVerifier:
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

    def verify(self, hap_path: Path) -> str:
        self.calls.append(hap_path)
        if not self.accepted:
            raise HarmonyReleaseArtifactError("signature-invalid", "fixture unsigned HAP")
        if self.reject_bound and "harmonyos" in hap_path.parts:
            raise HarmonyReleaseArtifactError("signature-invalid", "fixture bound HAP rejected")
        return self.signers[min(len(self.calls) - 1, len(self.signers) - 1)]


class FakeSymbolInspector:
    def __init__(self, symbols=None) -> None:
        self.expected = list(REQUIRED_NATIVE_SYMBOLS if symbols is None else symbols)

    def symbols(self, _library_path: Path):
        return list(self.expected)


class HarmonyReleaseManifestTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-harmony-release-manifest-v2-")
        self.root = Path(self.temporary.name)
        self.release_set = self.root / "release-set"
        artifacts = self.release_set / "artifacts" / "macos"
        seed = artifacts / "mac-standard-seed.app"
        seed.mkdir(parents=True)
        (seed / "Contents.txt").write_bytes(b"mac-standard\n")
        digest = hash_artifact(seed)[1]
        self.mac_relative = "artifacts/macos/superconnect-standard-%s.app" % digest
        seed.rename(self.release_set / self.mac_relative)
        self.base = {
            "release": {
                "id": "fixture-standard-release-1",
                "gitSha": "2" * 40,
                "dirty": False,
                "createdAtUtc": "2026-08-16T00:00:00Z",
                "version": "1.0.0",
                "build": "1",
            },
            "commercial": {
                "edition": "standard",
                "storefront": "appgallery",
                "salesModel": "paid-download",
                "currency": "CNY",
                "priceMinor": 600,
                "listingId": "superconnect-cn-standard",
            },
            "compatibility": {
                "companionCompatibilityId": "sc-core1-frame1-auth1-record1-cap1",
                "coreAbi": 1,
                "protocol": {
                    "frame": 1,
                    "auth": "SC-AUTH-v1",
                    "record": "SC-RECORD-v1",
                    "capability": 1,
                },
            },
            "artifacts": [
                {
                    "name": "mac-standard",
                    "file": self.mac_relative,
                    "platform": "macos",
                    "roles": ["sender"],
                    "edition": "standard",
                    "bundleId": "com.superconnect.mac",
                    "version": "1.0.0",
                    "build": "1",
                    "capabilities": ["authenticated-records", "tcp-source"],
                    "productMarkers": ["sc_mac_standard_composition_v1"],
                    "signing": {
                        "scheme": "codesign",
                        "certificateSha256": "b" * 64,
                        "verified": True,
                    },
                }
            ],
        }
        self.base_path = self.release_set / "base-draft-v2.json"
        self.write_base()
        self.standard = self.write_hap()
        self.output = self.release_set / "release-manifest-v2.json"

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def write_base(self) -> None:
        self.base_path.write_text(
            json.dumps(self.base, indent=2, sort_keys=True) + "\n", encoding="utf-8"
        )

    def write_hap(
        self,
        *,
        debug: bool = False,
        module_bytes: bytes | None = None,
        name: str = "superconnect-standard-signed.hap",
    ) -> Path:
        pack_app = {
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
        module_summary = {
            "deviceType": ["phone", "tablet"],
            "distro": {
                "moduleType": "entry",
                "installationFree": False,
                "deliveryWithInstall": True,
                "moduleName": "entry",
            },
        }
        module_manifest = {
            "name": "entry",
            "type": "entry",
            "deviceTypes": ["phone", "tablet"],
            "deliveryWithInstall": True,
        }
        pack = {
            "summary": {
                "app": copy.deepcopy(pack_app),
                "modules": [copy.deepcopy(module_summary)],
            },
            "packages": [
                {
                    "name": "entry-default",
                    "moduleType": "entry",
                    "deviceType": ["phone", "tablet"],
                    "deliveryWithInstall": True,
                }
            ],
        }
        abc = b"\0".join(
            (
                HARMONY_PRODUCT_MARKER,
                HARMONY_AUTHENTICATED_RECORD_MARKER,
            )
            + COMMON_MODULE_EVIDENCE
            + STANDARD_MODULE_EVIDENCE
        ) + b"\0" + MODULE_CODEC_EVIDENCE + MODULE_RECORD_EVIDENCE
        path = self.root / name
        with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("pack.info", json.dumps(pack))
            archive.writestr(
                "module.json",
                json.dumps({"app": module_app, "module": module_manifest}),
            )
            archive.writestr("ets/modules.abc", abc if module_bytes is None else module_bytes)
            archive.writestr(
                "libs/arm64-v8a/libsuperconnect.so",
                elf64_aarch64("libc.so") + NATIVE_CODEC_EVIDENCE + NATIVE_RECORD_EVIDENCE,
            )
        return path

    def bind(self, verifier=None, symbol_inspector=None):
        return bind_harmony_release_manifest(
            self.base_path,
            self.standard,
            self.output,
            FakeVerifier() if verifier is None else verifier,
            FakeSymbolInspector() if symbol_inspector is None else symbol_inspector,
            _source_fixture=_ReleaseSourceFixture("2" * 40),
        )

    def test_standard_artifact_is_content_addressed_and_reinspected(self) -> None:
        verifier = FakeVerifier()
        manifest, _ = self.bind(verifier)
        self.assertEqual(3, len(verifier.calls))
        harmony = [
            artifact for artifact in manifest["artifacts"]
            if artifact["platform"] == "harmonyos"
        ]
        self.assertEqual(1, len(harmony))
        artifact = harmony[0]
        digest = hashlib.sha256(self.standard.read_bytes()).hexdigest()
        self.assertEqual("standard", artifact["edition"])
        self.assertEqual("com.superconnect.pad", artifact["bundleId"])
        self.assertEqual(
            ["authenticated-records", "tcp-receiver", "udp-receiver"],
            artifact["capabilities"],
        )
        self.assertEqual(["sc_harmony_standard_composition_v1"], artifact["productMarkers"])
        self.assertEqual("a" * 64, artifact["signing"]["certificateSha256"])
        self.assertEqual(digest, artifact["sha256"])
        self.assertEqual(
            self.standard.read_bytes(),
            (self.release_set / artifact["file"]).read_bytes(),
        )

    def test_unsigned_debug_or_recordless_artifact_never_replaces_manifest(self) -> None:
        self.output.write_text("sentinel\n", encoding="utf-8")
        with self.assertRaises(HarmonyReleaseArtifactError) as unsigned:
            self.bind(FakeVerifier(accepted=False))
        self.assertEqual("signature-invalid", unsigned.exception.code)
        self.standard = self.write_hap(debug=True)
        with self.assertRaises(HarmonyReleaseArtifactError) as debug:
            self.bind()
        self.assertEqual("release-mode", debug.exception.code)
        recordless = self.write_hap(
            module_bytes=self.write_hap().read_bytes()[:0],
            name="recordless.hap",
        )
        # Build a valid module missing only the formal record marker.
        with zipfile.ZipFile(self.write_hap(), "r") as source:
            abc = source.read("ets/modules.abc")
        self.standard = self.write_hap(
            module_bytes=abc.replace(HARMONY_AUTHENTICATED_RECORD_MARKER, b"", 1),
            name=recordless.name,
        )
        with self.assertRaises(HarmonyReleaseArtifactError) as missing:
            self.bind()
        self.assertEqual("record-composition", missing.exception.code)
        self.assertEqual("sentinel\n", self.output.read_text(encoding="utf-8"))

    def test_missing_record_export_or_bound_signature_rolls_back(self) -> None:
        record_symbol = "sc_harmony_authenticated_records_active_marker_v1"
        self.assertIn(record_symbol, REQUIRED_NATIVE_SYMBOLS)
        with self.assertRaises(HarmonyReleaseArtifactError) as missing:
            self.bind(symbol_inspector=FakeSymbolInspector(
                set(REQUIRED_NATIVE_SYMBOLS) - {record_symbol}
            ))
        self.assertEqual("core-symbols", missing.exception.code)
        self.output.write_text("sentinel\n", encoding="utf-8")
        verifier = FakeVerifier(reject_bound=True)
        with self.assertRaises(HarmonyReleaseArtifactError) as rebound:
            self.bind(verifier)
        self.assertEqual("signature-invalid", rebound.exception.code)
        self.assertEqual(2, len(verifier.calls))
        self.assertEqual("sentinel\n", self.output.read_text(encoding="utf-8"))
        bound = self.release_set / "artifacts" / "harmonyos"
        self.assertEqual([], list(bound.glob("*")) if bound.exists() else [])

    def test_recomputed_signer_mismatch_rolls_back(self) -> None:
        self.output.write_text("sentinel\n", encoding="utf-8")
        verifier = FakeVerifier(signers=["a" * 64, "c" * 64])
        with self.assertRaises(HarmonyReleaseBindingError) as mismatch:
            self.bind(verifier)
        self.assertEqual("bound-artifact", mismatch.exception.code)
        self.assertEqual("sentinel\n", self.output.read_text(encoding="utf-8"))
        bound = self.release_set / "artifacts" / "harmonyos"
        self.assertEqual([], list(bound.glob("*")) if bound.exists() else [])

    def test_stale_base_price_or_version_mismatch_fails_closed(self) -> None:
        stale = copy.deepcopy(self.base["artifacts"][0])
        stale.update(platform="harmonyos", name="harmony-stale")
        self.base["artifacts"].append(stale)
        self.write_base()
        with self.assertRaises(ReleaseSourceProvenanceError) as stale_error:
            self.bind()
        self.assertEqual("companion-artifact", stale_error.exception.code)
        self.base["artifacts"].pop()
        self.base["commercial"]["priceMinor"] = 601
        self.write_base()
        with self.assertRaises(ReleaseManifestError) as price_error:
            self.bind()
        self.assertEqual("commercial", price_error.exception.code)
        self.base["commercial"]["priceMinor"] = 600
        self.base["release"]["build"] = "4"
        self.write_base()
        with self.assertRaises(ReleaseManifestError) as version_error:
            self.bind()
        self.assertEqual("artifact-version", version_error.exception.code)

    def test_cli_is_exact_and_has_no_retired_edition_arguments(self) -> None:
        parsed = parse_args(
            [
                "--base-draft", "base.json",
                "--standard-artifact", "standard.app",
                "--output", "manifest.json",
                "--expected-signer-sha256", "a" * 64,
            ]
        )
        self.assertEqual(Path("standard.app"), parsed.standard_artifact)
        for argv in (
            ["--free-artifact", "free.app"],
            ["--vip-artifact", "vip.app"],
            ["--standard-artifact=standard.app"],
            ["--standard-artifact", "a", "--standard-artifact", "b"],
        ):
            with self.subTest(argv=argv), self.assertRaises(SystemExit):
                parse_args(argv)


if __name__ == "__main__":
    unittest.main()
