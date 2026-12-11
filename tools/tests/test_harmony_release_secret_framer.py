#!/usr/bin/env python3
"""Inherited-FD release secret framing tests."""

import os
import importlib.util
import subprocess
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TOOL = ROOT / "tools/frame-harmony-release-secrets.py"
SPEC = importlib.util.spec_from_file_location("harmony_release_secret_framer", TOOL)
assert SPEC is not None and SPEC.loader is not None
FRAMER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(FRAMER)


class HarmonyReleaseSecretFramerTests(unittest.TestCase):
    def test_two_inherited_pipes_are_framed_without_argv_or_stderr_secret(self):
        store_read, store_write = os.pipe()
        key_read, key_write = os.pipe()
        try:
            os.write(store_write, b"store-secret\n"); os.close(store_write)
            os.write(key_write, b"key-secret\n"); os.close(key_write)
            result = subprocess.run(
                [sys.executable, str(TOOL), "--store-fd", str(store_read),
                 "--key-fd", str(key_read)],
                pass_fds=(store_read, key_read), capture_output=True, check=False,
            )
        finally:
            os.close(store_read); os.close(key_read)
        self.assertEqual(0, result.returncode, result.stderr)
        store_length = int.from_bytes(result.stdout[:4], "big")
        offset = 4 + store_length
        key_length = int.from_bytes(result.stdout[offset:offset + 4], "big")
        self.assertEqual(b"store-secret", result.stdout[4:offset])
        self.assertEqual(b"key-secret", result.stdout[offset + 4:offset + 4 + key_length])
        self.assertNotIn(b"store-secret", result.stderr)
        self.assertNotIn(b"key-secret", result.stderr)

    def test_invalid_second_secret_zeroizes_both_accumulated_owners_and_closes_fds(self):
        store_read, store_write = os.pipe()
        key_read, key_write = os.pipe()
        os.write(store_write, b"store-secret\n"); os.close(store_write)
        os.write(key_write, b"invalid key\n"); os.close(key_write)
        observed = []
        real_zeroize = FRAMER.zeroize

        def observe(value):
            observed.append(value)
            real_zeroize(value)

        from unittest import mock
        with mock.patch.object(FRAMER, "zeroize", side_effect=observe):
            self.assertEqual(
                1,
                FRAMER.main(["--store-fd", str(store_read), "--key-fd", str(key_read)]),
            )
        self.assertTrue(any(len(value) == len(b"store-secret") for value in observed))
        self.assertTrue(any(len(value) == len(b"invalid key") for value in observed))
        self.assertTrue(all(not value or set(value) == {0} for value in observed))
        for descriptor in (store_read, key_read):
            with self.assertRaises(OSError):
                os.fstat(descriptor)


if __name__ == "__main__":
    unittest.main()
