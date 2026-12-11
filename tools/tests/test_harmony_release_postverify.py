#!/usr/bin/env python3
"""Post-sign embedded profile raw/semantic rebinding tests."""

from __future__ import annotations

import base64
import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from harmony_release_build.contracts import ReleaseBuildError, ToolPaths  # noqa: E402
from harmony_release_build.postverify import profile_semantic, verify_release_artifact  # noqa: E402

FIXTURE = ROOT / "tools/tests/fixtures/harmony-profile/app-gallery-release-verified.json"
NOW = 2_000_000_000


class HarmonyReleasePostverifyTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-harmony-postverify-")
        self.root = Path(self.temporary.name)
        self.evidence = json.loads(FIXTURE.read_text(encoding="utf-8"))
        pem = self.evidence["content"]["bundle-info"]["distribution-certificate"]
        body = "".join(line for line in pem.splitlines() if not line.startswith("-----"))
        self.leaf = hashlib.sha256(base64.b64decode(body, validate=True)).hexdigest()
        self.certificate = self.root / "release.cer"
        self.certificate.write_text(pem, encoding="ascii")
        self.artifact = self.root / "standard.app"
        self.artifact.write_bytes(b"artifact")
        dummy = self.root / "tool"
        dummy.write_bytes(b"tool")
        dummy.chmod(0o700)
        self.tools = ToolPaths(dummy, dummy, dummy, dummy, dummy, dummy)
        self.profile_raw = b"profile bytes"

    def tearDown(self):
        self.temporary.cleanup()

    def test_embedded_profile_must_match_raw_hash_and_official_semantics(self):
        semantic = profile_semantic(self.evidence, self.certificate, self.leaf, NOW)

        class Hap:
            def __init__(inner, *_args): pass
            def verify_with_profile(inner, _artifact):
                return self.leaf, self.profile_raw

        class Profile:
            def __init__(inner, *_args): pass
            def verify(inner, _profile): return json.loads(json.dumps(self.evidence))

        def inspect(artifact, verifier, _symbols):
            signer = verifier.verify(artifact)
            return {
                "sha256": hashlib.sha256(artifact.read_bytes()).hexdigest(),
                "signerSha256": signer,
            }

        patches = (
            mock.patch("harmony_release_build.postverify.OfficialHapSignVerifier", Hap),
            mock.patch("harmony_release_build.postverify.OfficialProfileVerifier", Profile),
            mock.patch("harmony_release_build.postverify.inspect_harmony_release_artifact", side_effect=inspect),
        )
        with patches[0], patches[1], patches[2]:
            identity = verify_release_artifact(
                self.artifact, self.tools, expected_leaf=self.leaf,
                expected_profile_sha256=hashlib.sha256(self.profile_raw).hexdigest(),
                expected_profile_semantic_sha256=semantic["sha256"],
                certificate=self.certificate, now=NOW,
            )
            self.assertEqual(hashlib.sha256(self.profile_raw).hexdigest(), identity["embeddedProfileSha256"])
            with self.assertRaises(ReleaseBuildError):
                verify_release_artifact(
                    self.artifact, self.tools, expected_leaf=self.leaf,
                    expected_profile_sha256="0" * 64,
                    expected_profile_semantic_sha256=semantic["sha256"],
                    certificate=self.certificate, now=NOW,
                )


if __name__ == "__main__":
    unittest.main()
