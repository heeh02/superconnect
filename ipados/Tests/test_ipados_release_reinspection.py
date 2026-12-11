#!/usr/bin/env python3
"""Platform-local fixture for the iPadOS real-IPA reinspection entry."""

from __future__ import annotations

import importlib.util
import plistlib
import subprocess
import tempfile
import unittest
from pathlib import Path
from types import ModuleType
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
ENTRY = ROOT / "ipados/reinspect-app-store-artifact.sh"
HOST_FIXTURE = ROOT / "tools/check-ipados-xcode-integration.sh"
IDENTITY_CHECKER = ROOT / "tools/ipados_release_identity.py"
TEAM = "ABCDE12345"
CERTIFICATE = "a" * 64


def load_identity_checker() -> ModuleType:
    spec = importlib.util.spec_from_file_location("ipados_release_identity_fixture", IDENTITY_CHECKER)
    if spec is None or spec.loader is None:
        raise RuntimeError("fixture could not load the iPad identity checker")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class IPadReleaseReinspectionFixture(unittest.TestCase):
    def test_disabled_signing_host_fixture_is_rejected_before_any_release_work(self) -> None:
        self.assertTrue(ENTRY.is_file())
        self.assertIn(
            "CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO",
            HOST_FIXTURE.read_text(encoding="utf-8"),
        )
        with tempfile.TemporaryDirectory(prefix="sc-ipados-reinspection-fixture-") as temporary:
            root = Path(temporary)
            result = subprocess.run(
                [
                    "/bin/zsh", str(ENTRY),
                    "--base-draft", str(root / "base.json"),
                    "--standard-ipa", str(HOST_FIXTURE),
                    "--output", str(root / "release-manifest-v3.json"),
                    "--export-options", str(root / "ExportOptions.plist"),
                    "--core-archive", str(root / "core.a"),
                    "--core-receipt", str(root / "core-receipt.json"),
                    "--core-abi-manifest", str(root / "core-abi.json"),
                    "--commercial-archive", str(root / "commercial.a"),
                    "--expected-team-id", TEAM,
                    "--expected-version", "1.0.0",
                    "--expected-build", "1",
                    "--expected-certificate-sha256", CERTIFICATE,
                ],
                text=True,
                capture_output=True,
                check=False,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("ipados_reinspection_unsigned_host_fixture_rejected", result.stderr)
            self.assertNotIn("ipados_reinspection_valid_manifest", result.stdout + result.stderr)
            self.assertFalse((root / "release-manifest-v3.json").exists())

    def test_apple_development_and_adhoc_signatures_are_not_distribution_identities(self) -> None:
        identity = load_identity_checker()
        with tempfile.TemporaryDirectory(prefix="sc-ipados-identity-fixture-") as temporary:
            app = Path(temporary) / "SuperconnectIPad.app"
            app.mkdir()
            (app / "Info.plist").write_bytes(plistlib.dumps({
                "CFBundleIdentifier": "com.superconnect.ipad",
                "CFBundleShortVersionString": "1.0.0",
                "CFBundleVersion": "1",
                "CFBundleExecutable": "SuperconnectIPad",
            }))
            (app / "SuperconnectIPad").write_bytes(b"fixture executable")

            for details in (
                b"Authority=Apple Development: Fixture\nTeamIdentifier=ABCDE12345\n",
                b"Signature=adhoc\nTeamIdentifier=ABCDE12345\n",
            ):
                def fake_run(command: tuple[str, ...], code: str, *, _details: bytes = details):
                    if command[0] == "/usr/bin/lipo":
                        return subprocess.CompletedProcess(command, 0, b"arm64\n", b"")
                    if command[0] == "/usr/bin/nm":
                        symbols = b"\n".join(
                            ("_" + name).encode() for name in identity.REQUIRED_CORE_SYMBOLS
                        )
                        return subprocess.CompletedProcess(command, 0, symbols + b"\n", b"")
                    if command[:3] == ("/usr/bin/codesign", "--verify", "--deep"):
                        return subprocess.CompletedProcess(command, 0, b"", b"")
                    if command[:3] == ("/usr/bin/codesign", "-d", "--verbose=4"):
                        return subprocess.CompletedProcess(command, 0, b"", _details)
                    raise AssertionError((command, code))

                with patch.object(identity, "_run", side_effect=fake_run):
                    with self.assertRaises(identity.IPadReleaseIdentityError) as rejected:
                        identity.inspect(
                            app, TEAM, "com.superconnect.ipad", "1.0.0", "1", CERTIFICATE
                        )
                self.assertEqual(rejected.exception.code, "distribution-authority")


if __name__ == "__main__":
    unittest.main()
