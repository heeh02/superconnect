#!/usr/bin/env python3
"""Exercise codec-only and full Mac wire-source closure through the real CLI."""

import argparse
import hashlib
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


SOURCE_ROOT = Path(__file__).resolve().parents[2]
CHECKER = "tools/check-mac-wire-source-closure.py"
CHECKER_HELPERS = (
    "tools/mac_production_source_seal.py",
    "tools/mac_record_route_authority.py",
    "tools/mac_session_control_route_authority.py",
)


class MacWireSourceClosureModes(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-mac-wire-closure-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        shutil.copytree(SOURCE_ROOT / "mac/Sources", self.root / "mac/Sources")
        (self.root / "tools").mkdir()
        for relative in (CHECKER, *CHECKER_HELPERS):
            shutil.copyfile(SOURCE_ROOT / relative, self.root / relative)

    def run_checker(self, *arguments):
        return subprocess.run(
            ["python3", str(self.root / CHECKER), *arguments],
            capture_output=True,
            text=True,
        )

    def replace(self, relative, old, new):
        target = self.root / relative
        text = target.read_text(encoding="utf-8")
        self.assertIn(old, text)
        target.write_text(text.replace(old, new, 1), encoding="utf-8")

    def production_seal(self):
        values = {
            str(path.relative_to(self.root)): path.read_bytes()
            for path in (self.root / "mac/Sources").rglob("*.swift")
        }
        payload = b"".join(
            name.encode() + b"\0" + values[name] + b"\0" for name in sorted(values)
        )
        return hashlib.sha256(payload).hexdigest()

    def bind_checker_to_current_sources(self):
        checker = self.root / CHECKER
        text = checker.read_text(encoding="utf-8")
        text, replacements = re.subn(
            r'expected_seal = "[0-9a-f]{64}"',
            f'expected_seal = "{self.production_seal()}"',
            text,
            count=1,
        )
        self.assertEqual(replacements, 1)
        checker.write_text(text, encoding="utf-8")

    def test_codec_only_ignores_unrelated_production_source_seal(self):
        dashboard = self.root / "mac/Sources/superconnect-app/Views/DashboardView.swift"
        dashboard.write_text(
            dashboard.read_text(encoding="utf-8") + "\n// unrelated window-only change\n",
            encoding="utf-8",
        )

        result = self.run_checker("--codec-only")

        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("six canonical Rust ABIs", result.stdout)

    def test_codec_only_rejects_a_real_codec_call_removal(self):
        self.replace(
            "mac/Sources/SuperconnectCore/PortableCapabilityIntentFFICodec.swift",
            "sc_capability_intent_wire_encode_v2(",
            "removed_capability_intent_wire_encode_v2(",
        )

        result = self.run_checker("--codec-only")

        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(
            "mac_capability_codec_call_authority_mismatch: "
            "sc_capability_intent_wire_encode_v2",
            result.stdout + result.stderr,
        )

    def test_full_mode_still_checks_the_complete_production_seal(self):
        dashboard = self.root / "mac/Sources/superconnect-app/Views/DashboardView.swift"
        dashboard.write_text(
            dashboard.read_text(encoding="utf-8") + "\n// unrelated window-only change\n",
            encoding="utf-8",
        )

        result = self.run_checker()

        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("mac_swift_production_source_seal_mismatch", result.stdout + result.stderr)

    def test_full_mode_rejects_trusting_tcp_forwarders(self):
        self.replace(
            "mac/Sources/SuperconnectCore/Session+RustActive.swift",
            "trustedLocal: isInMemoryFixture,",
            "trustedLocal: true,",
        )
        self.bind_checker_to_current_sources()
        result = self.run_checker()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("mac_record_route_authority_mismatch", result.stdout + result.stderr)

    def test_full_mode_rejects_unsealed_cli_video(self):
        self.replace(
            "mac/Sources/superconnect-mac/main.swift",
            "transport.send(frame)",
            "transport.send(payload)",
        )
        self.bind_checker_to_current_sources()
        result = self.run_checker()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("mac_record_route_authority_mismatch", result.stdout + result.stderr)

    def test_full_mode_still_checks_record_security_authority(self):
        self.replace(
            "mac/Sources/SuperconnectCore/PortableRecordRuntime.swift",
            "sc_record_seal_v1(",
            "removed_record_seal_v1(",
        )
        self.bind_checker_to_current_sources()

        result = self.run_checker()

        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(
            "mac_record_core_abi_authority_mismatch: sc_record_seal_v1",
            result.stdout + result.stderr,
        )


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=SOURCE_ROOT)
    arguments, rest = parser.parse_known_args()
    SOURCE_ROOT = arguments.root.resolve()
    unittest.main(argv=[__file__, *rest])
