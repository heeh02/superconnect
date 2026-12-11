#!/usr/bin/env python3
"""Focused certificate-chain identity fixture for the Harmony debug builder."""

import base64
import hashlib
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
from harmony_device_debug.contracts import DebugBuildError, certificate_leaf_sha256  # noqa: E402
from harmony_device_debug.workspace import publish_complete_output  # noqa: E402
from harmony_release_archive import _contains_token  # noqa: E402


class HarmonyDeviceDebugSecurityTests(unittest.TestCase):
    def test_ark_uleb_string_prefix_is_not_mistaken_for_an_identifier(self) -> None:
        token = b"coreMediaRecoveryWireEncode"
        ark_length = bytes(((len(token) << 1) | 1,))
        self.assertTrue(_contains_token(b"previous\0" + ark_length + token + b"\0", token))
        self.assertFalse(_contains_token(ark_length + token + b"Spoof\0", token))

    def test_failed_publication_never_exposes_a_partial_destination(self) -> None:
        with tempfile.TemporaryDirectory(prefix="sc-harmony-debug-publish-") as directory:
            output = Path(directory) / "result"
            with mock.patch(
                "harmony_device_debug.workspace._write_new", side_effect=OSError("fixture")
            ):
                with self.assertRaisesRegex(DebugBuildError, "output-publish-failed"):
                    publish_complete_output(
                        output, "debug.hap", b"hap", b"log", {"receipt": "fixture"}
                    )
            self.assertFalse(output.exists())
            self.assertFalse(
                any(Path(directory).glob(".superconnect-harmony-debug-output.*"))
            )

    def test_certificate_chain_identity_is_the_unique_leaf_not_first_pem(self) -> None:
        leaf = base64.b64decode(
            "MCwwJQIBATAAMAwMCkRlYnVnIFJvb3QwADAMDApEZWJ1ZyBMZWFmMAAwAAMBAA=="
        )
        root = base64.b64decode(
            "MCwwJQIBAjAAMAwMCkRlYnVnIFJvb3QwADAMDApEZWJ1ZyBSb290MAAwAAMBAA=="
        )
        with tempfile.TemporaryDirectory(prefix="sc-harmony-debug-chain-") as directory:
            chain = Path(directory) / "debug-chain.cer"
            chain.write_text(
                "".join(
                    "-----BEGIN CERTIFICATE-----\n%s\n-----END CERTIFICATE-----\n"
                    % base64.b64encode(item).decode("ascii")
                    for item in (root, leaf)
                ),
                encoding="ascii",
            )
            chain.chmod(0o600)
            self.assertEqual(
                hashlib.sha256(leaf).hexdigest(), certificate_leaf_sha256(chain)
            )


if __name__ == "__main__":
    unittest.main()
