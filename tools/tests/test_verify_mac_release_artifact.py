#!/usr/bin/env python3
"""Unit tests for the fixed-tool Mac signed-artifact reinspection wrapper."""

from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
MODULE_PATH = ROOT / "tools/verify-mac-release-artifact.py"
SPEC = importlib.util.spec_from_file_location("verify_mac_release_artifact", MODULE_PATH)
assert SPEC and SPEC.loader
VERIFY_MAC = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(VERIFY_MAC)


class FakeInspector:
    def __init__(self) -> None:
        self.calls = []

    def inspect(self, app: Path, source_git_sha: str, *, canonical_name: bool):
        self.calls.append((app, source_git_sha, canonical_name))
        return {
            "sha256": "1" * 64,
            "bundleId": "com.superconnect.mac",
            "version": "1.0.0",
            "build": "1",
            "signerSha256": "a" * 64,
        }


class VerifyMacReleaseArtifactTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-mac-reinspection-")
        self.root = Path(self.temporary.name)
        self.artifact = self.root / ("superconnect-standard-" + "1" * 64 + ".app")
        cleared = {name: "" for name in VERIFY_MAC.FORBIDDEN_ENVIRONMENT}
        cleared.update({
            name: "" for name in os.environ if name.startswith(("DYLD_", "LD_"))
        })
        self.clean_environment = mock.patch.dict(os.environ, cleared, clear=False)
        self.clean_environment.start()

    def tearDown(self) -> None:
        self.clean_environment.stop()
        self.temporary.cleanup()

    def arguments(self) -> list[str]:
        return [
            "--artifact",
            str(self.artifact),
            "--source-sha",
            "2" * 40,
            "--expected-signer-sha256",
            "a" * 64,
        ]

    def test_injected_inspector_receives_bound_noncanonical_app(self) -> None:
        inspector = FakeInspector()
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            status = VERIFY_MAC.main(self.arguments(), inspector=inspector)
        self.assertEqual(0, status)
        self.assertEqual([(self.artifact, "2" * 40, False)], inspector.calls)
        self.assertEqual("1" * 64, json.loads(output.getvalue())["sha256"])

    def test_bound_app_name_must_match_inspected_tree_digest(self) -> None:
        inspector = FakeInspector()
        arguments = self.arguments()
        arguments[1] = str(self.root / "not-content-addressed.app")
        error = io.StringIO()
        with contextlib.redirect_stderr(error):
            status = VERIFY_MAC.main(arguments, inspector=inspector)
        self.assertEqual(1, status)
        self.assertIn("code=bound-artifact", error.getvalue())

    def test_fixed_stapler_adapter_invokes_xcrun_stapler_validate_exactly(self) -> None:
        xcrun = self.root / "xcrun"
        log = self.root / "argv.log"
        xcrun.write_text(
            "#!/bin/sh\nset -eu\nprintf '%s\\n' \"$@\" > \"$SC_XCRUN_ARGV_LOG\"\n",
            encoding="utf-8",
        )
        xcrun.chmod(0o700)
        with VERIFY_MAC.fixed_stapler_adapter(xcrun) as adapter:
            completed = subprocess.run(
                [str(adapter), "validate", str(self.artifact)],
                check=False,
                env={**os.environ, "SC_XCRUN_ARGV_LOG": str(log)},
            )
        self.assertEqual(0, completed.returncode)
        self.assertEqual(["stapler", "validate", str(self.artifact)], log.read_text().splitlines())
        self.assertEqual(Path("/usr/bin/xcrun"), VERIFY_MAC.SYSTEM_XCRUN)

    def test_official_inspector_binds_only_fixed_system_tools_and_checker(self) -> None:
        sentinel = FakeInspector()
        adapter = self.root / "stapler"
        with mock.patch.object(
            VERIFY_MAC, "OfficialMacArtifactVerifier", return_value=sentinel
        ) as factory:
            self.assertIs(sentinel, VERIFY_MAC.official_inspector("a" * 64, adapter))
        arguments = factory.call_args.args
        self.assertEqual(ROOT / "tools/check-mac-release-identities.sh", arguments[1])
        self.assertEqual(Path("/usr/bin/codesign"), arguments[2])
        self.assertEqual(Path("/usr/sbin/spctl"), arguments[3])
        self.assertEqual(adapter, arguments[4])
        self.assertEqual("a" * 64, arguments[5])

    def test_environment_tool_override_fails_before_injected_inspector(self) -> None:
        inspector = FakeInspector()
        error = io.StringIO()
        with mock.patch.dict(os.environ, {"PYTHONPATH": str(self.root)}, clear=False):
            with contextlib.redirect_stderr(error):
                status = VERIFY_MAC.main(self.arguments(), inspector=inspector)
        self.assertEqual(1, status)
        self.assertEqual([], inspector.calls)
        self.assertIn("code=environment", error.getvalue())

    def test_cli_exposes_no_tool_override(self) -> None:
        with contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit):
                VERIFY_MAC.parse_args(
                    self.arguments() + ["--codesign", str(self.root / "fake")]
                )


if __name__ == "__main__":
    unittest.main()
