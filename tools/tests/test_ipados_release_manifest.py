#!/usr/bin/env python3

from __future__ import annotations

import copy
import contextlib
import io
import json
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from ipados_release_manifest import (  # noqa: E402
    IPadReleaseBindingError,
    _preflight_ipa,
    bind_ipados_release_manifest,
    parse_args,
)
from release_source_provenance import _ReleaseSourceFixture  # noqa: E402


class FakeVerifier:
    def __init__(self, version: str = "1.0.0") -> None:
        self.version = version
        self.calls: list[Path] = []

    def inspect(self, ipa: Path) -> dict[str, str]:
        if ipa.read_bytes() != b"signed-ipados-standard\n":
            raise IPadReleaseBindingError("fixture-identity", "unexpected IPA bytes")
        self.calls.append(ipa)
        return {
            "bundleId": "com.superconnect.ipad",
            "version": self.version,
            "build": "1",
            "certificateSha256": "b" * 64,
            "teamId": "TEAM123456",
        }


class IPadReleaseManifestTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-ipados-release-manifest-")
        self.root = Path(self.temporary.name)
        mac = self.root / "artifacts/macos" / ("superconnect-standard-%s.app" % ("a" * 64))
        mac.mkdir(parents=True)
        (mac / "Contents.txt").write_text("signed mac\n", encoding="utf-8")
        self.ipa = self.root / "SuperconnectIPad.ipa"
        self.ipa.write_bytes(b"signed-ipados-standard\n")
        self.base = self.root / "mac-base.json"
        self.output = self.root / "release-manifest-v2.json"
        self.document = {
            "release": {
                "id": "superconnect-ipados-1", "gitSha": "1" * 40, "dirty": False,
                "createdAtUtc": "2026-08-17T00:00:00Z", "version": "1.0.0", "build": "1",
            },
            "commercial": {
                "edition": "standard", "storefront": "app-store",
                "salesModel": "paid-download", "currency": "CNY", "priceMinor": 600,
                "listingId": "superconnect-ipados-cn",
            },
            "compatibility": {
                "companionCompatibilityId": "sc-core1-frame1-auth1-record1-cap1", "coreAbi": 1,
                "protocol": {"frame": 1, "auth": "SC-AUTH-v1", "record": "SC-RECORD-v1",
                             "capability": 1},
            },
            "artifacts": [{
                "name": "mac-standard", "file": mac.relative_to(self.root).as_posix(),
                "platform": "macos", "roles": ["sender"], "edition": "standard",
                "bundleId": "com.superconnect.mac", "version": "1.0.0", "build": "1",
                "capabilities": ["authenticated-records", "tcp"],
                "productMarkers": ["sc_mac_standard_composition_v1"],
                "signing": {"scheme": "codesign", "certificateSha256": "a" * 64,
                            "verified": True},
            }],
        }
        self._write_base(self.document)
        self.source = _ReleaseSourceFixture(git_sha="1" * 40)

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def _write_base(self, value: dict[str, object]) -> None:
        self.base.write_text(json.dumps(value), encoding="utf-8")

    def test_binds_reopens_and_hashes_one_ipados_standard_artifact(self) -> None:
        verifier = FakeVerifier()
        manifest, message = bind_ipados_release_manifest(
            self.base, self.ipa, self.output, verifier, _source_fixture=self.source
        )
        self.assertEqual("app-store", manifest["commercial"]["storefront"])
        ipad = next(item for item in manifest["artifacts"] if item["platform"] == "ipados")
        self.assertEqual(["receiver"], ipad["roles"])
        self.assertEqual(["sc_ipados_standard_composition_v1"], ipad["productMarkers"])
        self.assertEqual("codesign", ipad["signing"]["scheme"])
        self.assertEqual(3, len(verifier.calls))
        self.assertTrue((self.root / ipad["file"]).is_file())
        self.assertIn("ipados-release-manifest-v2-created", message)

    def test_wrong_storefront_and_version_fail_before_publication(self) -> None:
        wrong = copy.deepcopy(self.document)
        wrong["commercial"]["storefront"] = "appgallery"  # type: ignore[index]
        self._write_base(wrong)
        with self.assertRaises(IPadReleaseBindingError) as raised:
            bind_ipados_release_manifest(
                self.base, self.ipa, self.output, FakeVerifier(), _source_fixture=self.source
            )
        self.assertEqual("base-draft", raised.exception.code)
        self._write_base(self.document)
        with self.assertRaises(IPadReleaseBindingError) as raised:
            bind_ipados_release_manifest(
                self.base, self.ipa, self.output, FakeVerifier("2.0.0"),
                _source_fixture=self.source,
            )
        self.assertEqual("version-build", raised.exception.code)
        self.assertFalse(self.output.exists())

    def test_ipa_preflight_rejects_traversal_and_symlink(self) -> None:
        valid = self.root / "valid.ipa"
        with zipfile.ZipFile(valid, "w") as archive:
            archive.writestr("Payload/SuperconnectIPad.app/Info.plist", b"plist")
        self.assertEqual("SuperconnectIPad.app", _preflight_ipa(valid))

        traversal = self.root / "traversal.ipa"
        with zipfile.ZipFile(traversal, "w") as archive:
            archive.writestr("Payload/SuperconnectIPad.app/Info.plist", b"plist")
            archive.writestr("../escape", b"bad")
        with self.assertRaises(IPadReleaseBindingError) as raised:
            _preflight_ipa(traversal)
        self.assertEqual("ipa-member", raised.exception.code)

        symlink = self.root / "symlink.ipa"
        link = zipfile.ZipInfo("Payload/SuperconnectIPad.app/link")
        link.create_system = 3
        link.external_attr = 0o120777 << 16
        with zipfile.ZipFile(symlink, "w") as archive:
            archive.writestr("Payload/SuperconnectIPad.app/Info.plist", b"plist")
            archive.writestr(link, b"target")
        with self.assertRaises(IPadReleaseBindingError) as raised:
            _preflight_ipa(symlink)
        self.assertEqual("ipa-symlink", raised.exception.code)

        duplicate = self.root / "normalized-duplicate.ipa"
        with zipfile.ZipFile(duplicate, "w") as archive:
            archive.writestr("Payload/SuperconnectIPad.app/Info.plist", b"plist")
            archive.writestr("Payload//SuperconnectIPad.app/Info.plist", b"other")
        with self.assertRaises(IPadReleaseBindingError) as raised:
            _preflight_ipa(duplicate)
        self.assertEqual("ipa-member", raised.exception.code)

    def test_cli_rejects_duplicate_or_abbreviated_options(self) -> None:
        with contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit):
                parse_args(["--base", "draft.json"])
            with self.assertRaises(SystemExit):
                parse_args(["--base-draft", "a", "--base-draft", "b"])


if __name__ == "__main__":
    unittest.main()
