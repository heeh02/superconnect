#!/usr/bin/env python3
"""Framed-stdin password ownership and terminal zeroization tests."""

from __future__ import annotations

import io
import os
import sys
import tempfile
import subprocess
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from harmony_release_build.contracts import ReleaseBuildError  # noqa: E402
from harmony_release_build.secretio import frame_for_test, read_secret_pair  # noqa: E402


class HarmonyReleaseSecretIoTests(unittest.TestCase):
    def _descriptor(self, raw: bytearray):
        file = tempfile.TemporaryFile()
        file.write(raw)
        file.seek(0)
        return file

    def test_reads_two_frames_and_owner_zeroizes_terminal_buffers(self):
        raw = frame_for_test(b"store-secret", b"key-secret")
        with self._descriptor(raw) as source:
            pair = read_secret_pair(source.fileno())
        self.assertEqual(bytearray(b"store-secret"), pair.store)
        self.assertEqual(bytearray(b"key-secret"), pair.key)
        pair.zeroize()
        self.assertEqual({0}, set(pair.store))
        self.assertEqual({0}, set(pair.key))

    def test_validation_failure_zeroizes_both_already_read_frames(self):
        observed = []

        def validate(value):
            observed.append(value)
            if len(observed) == 2:
                raise ReleaseBuildError("injected-validation")

        raw = frame_for_test(b"store-secret", b"key-secret")
        with self._descriptor(raw) as source, mock.patch(
            "harmony_release_build.secretio._validate", side_effect=validate
        ):
            with self.assertRaises(ReleaseBuildError):
                read_secret_pair(source.fileno())
        self.assertEqual(2, len(observed))
        self.assertEqual({0}, set(observed[0]))
        self.assertEqual({0}, set(observed[1]))

    def test_trailing_data_is_rejected_without_echoing_secret(self):
        secret = b"never-print-this-secret"
        raw = frame_for_test(secret, b"key")
        raw.extend(b"x")
        with self._descriptor(raw) as source:
            with self.assertRaises(ReleaseBuildError) as caught:
                read_secret_pair(source.fileno())
        self.assertNotIn(secret.decode(), str(caught.exception))

    def test_cli_rejects_password_argv_env_and_malformed_stdin_without_traceback(self):
        tool = ROOT / "tools/build-harmony-release.py"
        secret = "never-echo-cli-secret"
        argv = [sys.executable, str(tool), "--store-password", secret]
        result = subprocess.run(argv, capture_output=True, text=True, check=False)
        self.assertEqual(64, result.returncode)
        self.assertNotIn(secret, result.stdout + result.stderr)
        environment = dict(os.environ)
        environment["SC_HARMONY_STORE_PASSWORD"] = secret
        environment["SC_HARMONY_KEY_PASSWORD"] = secret
        result = subprocess.run(
            [sys.executable, str(tool)], env=environment,
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(64, result.returncode)
        self.assertNotIn(secret, result.stdout + result.stderr)
        required = [
            "--repository", "/tmp/repo", "--source-sha", "1" * 40,
            "--output-dir", "/tmp/output", "--certificate", "/tmp/a.cer",
            "--provision", "/tmp/a.p7b", "--store", "/tmp/a.p12",
            "--alias", "release", "--expected-leaf-sha256", "a" * 64,
            "--deveco", "/tmp/deveco", "--dependency-cache", "/tmp/deps",
            "--hvigor-cache", "/tmp/hvigor",
        ]
        result = subprocess.run(
            [sys.executable, str(tool), *required], input=b"\0\0\0\x05xx",
            capture_output=True, check=False,
        )
        self.assertEqual(1, result.returncode)
        self.assertNotIn(b"Traceback", result.stderr)


if __name__ == "__main__":
    unittest.main()
