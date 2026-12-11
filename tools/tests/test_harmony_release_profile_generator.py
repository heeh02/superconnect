#!/usr/bin/env python3
"""Ephemeral, no-oracle Harmony release overlay tests."""

from __future__ import annotations

import base64
import copy
import hashlib
import io
import json
import stat
import sys
import tempfile
import unittest
from contextlib import redirect_stderr
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from harmony_release_build.workspace import wipe_secret_file  # noqa: E402
from harmony_release_profile_generator import (  # noqa: E402
    ReleaseOverlayError, ReleaseOverlayRequest, generate_ephemeral_overlay, main,
)


FIXTURE = ROOT / "tools/tests/fixtures/harmony-profile/app-gallery-release-verified.json"
NOW = 2_000_000_000


class StaticProfileVerifier:
    def __init__(self, evidence):
        self.evidence = evidence

    def verify(self, _profile):
        return copy.deepcopy(self.evidence)


class StaticPkcs12Verifier:
    def __init__(self, digest, fail=False):
        self.digest, self.fail = digest, fail
        self.observed = None

    def verify_bytes(self, _store, _alias, store_password, key_password):
        self.observed = (bytes(store_password), bytes(key_password))
        if self.fail:
            raise RuntimeError("PKCS12 rejected")
        return self.digest


class HarmonyReleaseProfileGeneratorTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-ephemeral-overlay-")
        self.root = Path(self.temporary.name).resolve()
        self.materials = self.root / "materials"
        self.ephemeral = self.root / "ephemeral"
        self.materials.mkdir(mode=0o700)
        self.ephemeral.mkdir(mode=0o700)
        self.evidence = json.loads(FIXTURE.read_text(encoding="utf-8"))
        pem = self.evidence["content"]["bundle-info"]["distribution-certificate"]
        self.certificate = self.materials / "release.cer"
        self.profile = self.materials / "release.p7b"
        self.store = self.materials / "release.p12"
        self.certificate.write_text(pem, encoding="ascii")
        self.profile.write_bytes(b"profile fixture")
        self.store.write_bytes(b"store fixture")
        self.profile.chmod(0o600)
        self.store.chmod(0o600)
        body = "".join(line for line in pem.splitlines() if not line.startswith("-----"))
        self.leaf = hashlib.sha256(base64.b64decode(body, validate=True)).hexdigest()
        self.request = ReleaseOverlayRequest(
            certificate=self.certificate, profile=self.profile, store=self.store,
            alias="superconnect-release", expected_leaf_sha256=self.leaf,
        )
        self.store_secret = bytearray(b"store-secret-never-log")
        self.key_secret = bytearray(b"key-secret-never-log")

    def tearDown(self):
        for value in (self.store_secret, self.key_secret):
            for index in range(len(value)):
                value[index] = 0
        self.temporary.cleanup()

    def generate(self, request=None, evidence=None, pkcs=None):
        return generate_ephemeral_overlay(
            ROOT / "harmony/build-profile.json5", self.ephemeral,
            request or self.request,
            store_password=self.store_secret, key_password=self.key_secret,
            profile_verifier=StaticProfileVerifier(evidence or self.evidence),
            pkcs12_verifier=pkcs or StaticPkcs12Verifier(self.leaf), now=NOW,
        )

    def test_overlay_exists_only_in_ephemeral_root_and_returns_no_hash_or_oracle(self):
        pkcs = StaticPkcs12Verifier(self.leaf)
        result = self.generate(pkcs=pkcs)
        self.assertEqual(self.ephemeral, result["path"].parent)
        self.assertNotIn("sha256", result)
        self.assertEqual(0o600, stat.S_IMODE(result["path"].stat().st_mode))
        raw = result["path"].read_bytes()
        self.assertIn(bytes(self.store_secret), raw)
        self.assertIn(bytes(self.key_secret), raw)
        self.assertEqual(
            (b"store-secret-never-log", b"key-secret-never-log"), pkcs.observed
        )
        wipe_secret_file(result["path"])
        self.assertFalse(result["path"].exists())
        stderr = io.StringIO()
        with redirect_stderr(stderr):
            self.assertEqual(64, main(["--anything"]))
        self.assertNotIn("sha256", stderr.getvalue().lower())

    def test_debug_alias_wrong_profile_and_pkcs_failure_never_publish_overlay(self):
        debug = copy.copy(self.request)
        object.__setattr__(debug, "alias", "debug-key")
        bad_profile = copy.deepcopy(self.evidence)
        bad_profile["content"]["issuer"] = "other"
        for kwargs in (
            {"request": debug}, {"evidence": bad_profile},
            {"pkcs": StaticPkcs12Verifier(self.leaf, fail=True)},
        ):
            with self.subTest(kwargs=kwargs):
                with self.assertRaises(Exception):
                    self.generate(**kwargs)
                self.assertEqual([], list(self.ephemeral.iterdir()))

    def test_partial_write_is_zeroized_and_removed(self):
        real_write = __import__("os").write
        calls = 0

        def write(descriptor, value):
            nonlocal calls
            calls += 1
            if calls == 2:
                raise OSError("injected")
            return min(real_write(descriptor, value), 8)

        with mock.patch("harmony_release_profile_generator.os.write", side_effect=write):
            with self.assertRaises(ReleaseOverlayError):
                self.generate()
        self.assertEqual([], list(self.ephemeral.iterdir()))

    def test_ephemeral_parent_must_be_private_and_owned(self):
        self.ephemeral.chmod(0o755)
        with self.assertRaises(ReleaseOverlayError):
            self.generate()
        self.assertEqual([], list(self.ephemeral.iterdir()))


if __name__ == "__main__":
    unittest.main()
