import json
import os
import plistlib
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TOOL = ROOT / "tools" / "mac_optical_evidence_config.py"


class MacOpticalEvidenceConfigTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        lexical = Path(self.temp.name)
        self.root = Path(os.path.realpath(lexical))
        os.chmod(self.root, 0o700)
        self.app = self.root / "Superconnect.app"
        executable_dir = self.app / "Contents" / "MacOS"
        executable_dir.mkdir(parents=True)
        self.executable = executable_dir / "superconnect"
        self.executable.write_bytes(b"formal-executable")
        info = {
            "CFBundleExecutable": "superconnect",
            "CFBundleIdentifier": "com.superconnect.standard",
            "SuperconnectBuildGitCommit": "1" * 40,
            "SuperconnectBuildGitDirty": False,
        }
        with (self.app / "Contents" / "Info.plist").open("wb") as stream:
            plistlib.dump(info, stream)
        self.peer = self.root / "peer.txt"
        self.peer.write_text("harmony-peer-qa", encoding="utf-8")
        os.chmod(self.peer, 0o600)
        self.output = self.root / "session.json"

    def tearDown(self):
        self.temp.cleanup()

    def command(self, *extra):
        return [
            sys.executable, str(TOOL), "--app", str(self.app), "--output", str(self.output),
            "--session-id-sha256", "3" * 64, "--receiver-generation", "7",
            "--peer-identity-file", str(self.peer), *extra,
        ]

    def test_creates_strict_bound_mode_0600_contract(self):
        result = subprocess.run(self.command(), text=True, capture_output=True, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        document = json.loads(self.output.read_text(encoding="utf-8"))
        self.assertEqual(document["contract"], "superconnect.mac-optical-evidence-launch.v1")
        self.assertEqual(document["sourceSha"], "1" * 40)
        self.assertEqual(document["sessionIdSha256"], "3" * 64)
        self.assertEqual(document["receiverGeneration"], 7)
        self.assertEqual(document["expectedHostConnectionGeneration"], 2)
        self.assertEqual(
            document["expectedPeerIdentityHashSha256"],
            "ed77b6b7bb82aecd7e0e828f7df9a05c595c3fa0599cd16b61100163244741a1",
        )
        self.assertEqual(self.output.stat().st_mode & 0o777, 0o600)

    def test_refuses_long_expiry_and_existing_output(self):
        result = subprocess.run(
            self.command("--valid-for-seconds", "601"), text=True, capture_output=True, check=False
        )
        self.assertNotEqual(result.returncode, 0)
        self.output.write_text("owned", encoding="utf-8")
        os.chmod(self.output, 0o600)
        result = subprocess.run(self.command(), text=True, capture_output=True, check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.output.read_text(encoding="utf-8"), "owned")

    def test_refuses_peer_symlink_and_public_parent(self):
        real_peer = self.peer
        link = self.root / "peer-link.txt"
        link.symlink_to(real_peer)
        result = subprocess.run(
            self.command("--peer-identity-file", str(link)), text=True, capture_output=True, check=False
        )
        self.assertNotEqual(result.returncode, 0)
        os.chmod(self.root, 0o755)
        result = subprocess.run(self.command(), text=True, capture_output=True, check=False)
        self.assertNotEqual(result.returncode, 0)


if __name__ == "__main__":
    unittest.main()
