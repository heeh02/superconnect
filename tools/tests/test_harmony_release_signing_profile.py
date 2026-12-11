#!/usr/bin/env python3
"""Tests for the private Harmony release signing profile boundary."""

from __future__ import annotations

import copy
import base64
import hashlib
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

from harmony_release_signing_profile import (  # noqa: E402
    OfficialPkcs12Verifier,
    OfficialProfileVerifier,
    SigningProfileError,
    _load,
    validate_release_profile,
)
from harmony_pkcs12_verifier import PKCS12_PROBE_SOURCE  # noqa: E402

FIXTURE = (
    ROOT / "tools" / "tests" / "fixtures" / "harmony-profile"
    / "app-gallery-release-verified.json"
)
NOW = 2_000_000_000


class StaticProfileVerifier:
    def __init__(self, evidence: dict[str, object]) -> None:
        self.evidence = evidence
        self.calls: list[Path] = []

    def verify(self, profile: Path) -> dict[str, object]:
        self.calls.append(profile)
        return copy.deepcopy(self.evidence)


class StaticPkcs12Verifier:
    def __init__(self, certificate_sha256: str) -> None:
        self.certificate_sha256 = certificate_sha256
        self.calls: list[tuple[Path, str]] = []

    def verify(
        self,
        store: Path,
        alias: str,
        store_password: str,
        key_password: str,
    ) -> str:
        self.calls.append((store, alias))
        return self.certificate_sha256


class HarmonyReleaseSigningProfileTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-harmony-signing-profile-")
        self.root = Path(self.temporary.name)
        self.base = ROOT / "harmony" / "build-profile.json5"
        self.certificate = self.root / "release.cer"
        self.profile = self.root / "release.p7b"
        self.store = self.root / "release.p12"
        self.verified = json.loads(FIXTURE.read_text(encoding="utf-8"))
        certificate_pem = self.verified["content"]["bundle-info"][
            "distribution-certificate"
        ]
        self.certificate.write_text(certificate_pem, encoding="ascii")
        self.profile.write_bytes(b"not a signed profile")
        self.store.write_bytes(b"not a PKCS12 store")
        self.profile.chmod(0o600)
        self.store.chmod(0o600)
        payload = "".join(
            line for line in certificate_pem.splitlines()
            if not line.startswith("-----")
        )
        self.certificate_sha256 = hashlib.sha256(
            base64.b64decode(payload, validate=True)
        ).hexdigest()
        self.release = self.root / "private-build-profile.json5"
        self.document = _load(self.base, False)
        self.document["app"]["signingConfigs"] = [{
            "name": "release",
            "type": "HarmonyOS",
            "material": {
                "certpath": str(self.certificate),
                "storePassword": "encrypted-store-password",
                "keyAlias": "superconnect-release",
                "keyPassword": "encrypted-key-password",
                "profile": str(self.profile),
                "signAlg": "SHA256withECDSA",
                "storeFile": str(self.store),
            },
        }]
        self.document["app"]["products"][0]["signingConfig"] = "release"
        self._write()

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def _write(self, mode: int = 0o600) -> None:
        self.release.write_text(json.dumps(self.document), encoding="utf-8")
        self.release.chmod(mode)

    def test_shape_only_fake_material_is_rejected(self) -> None:
        with mock.patch.dict(
            os.environ, {"SC_HARMONY_RELEASE_EXPECTED_CERT_SHA256": ""}
        ):
            with self.assertRaises(SigningProfileError):
                validate_release_profile(self.base, self.release)

    def test_verified_release_profile_and_pkcs12_are_bound_to_pinned_leaf(self) -> None:
        profile_verifier = StaticProfileVerifier(self.verified)
        store_verifier = StaticPkcs12Verifier(self.certificate_sha256)
        result = validate_release_profile(
            self.base,
            self.release,
            expected_leaf_sha256=self.certificate_sha256,
            profile_verifier=profile_verifier,
            pkcs12_verifier=store_verifier,
            now=NOW,
        )
        self.assertEqual("release", result["signingConfig"])
        self.assertEqual("superconnect-release", result["keyAlias"])
        self.assertEqual(self.certificate_sha256, result["certificateSha256"])
        self.assertEqual([self.profile], profile_verifier.calls)
        self.assertEqual([(self.store, "superconnect-release")], store_verifier.calls)

    def test_official_profile_result_must_be_verified_release_app_gallery_bundle(self) -> None:
        mutations = {
            "signature": lambda value: value.__setitem__("verifiedPassed", False),
            "type": lambda value: value["content"].__setitem__("type", "debug"),
            "distribution": lambda value: value["content"].__setitem__(
                "app-distribution-type", "enterprise"
            ),
            "bundle": lambda value: value["content"]["bundle-info"].__setitem__(
                "bundle-name", "com.example.other"
            ),
            "issuer": lambda value: value["content"].__setitem__(
                "issuer", "pki_internal"
            ),
        }
        for label, mutate in mutations.items():
            with self.subTest(label=label):
                evidence = copy.deepcopy(self.verified)
                mutate(evidence)
                with self.assertRaises(SigningProfileError):
                    validate_release_profile(
                        self.base,
                        self.release,
                        expected_leaf_sha256=self.certificate_sha256,
                        profile_verifier=StaticProfileVerifier(evidence),
                        pkcs12_verifier=StaticPkcs12Verifier(self.certificate_sha256),
                        now=NOW,
                    )

    def test_profile_must_be_current(self) -> None:
        for label, before, after in (
            ("not-yet-valid", NOW + 1, NOW + 100),
            ("expired", NOW - 100, NOW),
            ("reversed", NOW + 1, NOW - 1),
        ):
            with self.subTest(label=label):
                evidence = copy.deepcopy(self.verified)
                evidence["content"]["validity"] = {
                    "not-before": before,
                    "not-after": after,
                }
                with self.assertRaises(SigningProfileError):
                    validate_release_profile(
                        self.base,
                        self.release,
                        expected_leaf_sha256=self.certificate_sha256,
                        profile_verifier=StaticProfileVerifier(evidence),
                        pkcs12_verifier=StaticPkcs12Verifier(self.certificate_sha256),
                        now=NOW,
                    )

    def test_arbitrary_cer_is_rejected_after_profile_verification(self) -> None:
        self.certificate.write_bytes(b"not an X.509 certificate")
        with self.assertRaises(SigningProfileError):
            validate_release_profile(
                self.base,
                self.release,
                expected_leaf_sha256=self.certificate_sha256,
                profile_verifier=StaticProfileVerifier(self.verified),
                pkcs12_verifier=StaticPkcs12Verifier(self.certificate_sha256),
                now=NOW,
            )

    def test_certificate_profile_store_and_pin_must_name_same_leaf(self) -> None:
        evidence = copy.deepcopy(self.verified)
        evidence["content"]["bundle-info"]["distribution-certificate"] = (
            "not a certificate"
        )
        cases = (
            (
                "embedded",
                self.certificate_sha256,
                StaticProfileVerifier(evidence),
                StaticPkcs12Verifier(self.certificate_sha256),
            ),
            (
                "store",
                self.certificate_sha256,
                StaticProfileVerifier(self.verified),
                StaticPkcs12Verifier("0" * 64),
            ),
            (
                "pin",
                "0" * 64,
                StaticProfileVerifier(self.verified),
                StaticPkcs12Verifier(self.certificate_sha256),
            ),
        )
        for label, pin, profile_verifier, store_verifier in cases:
            with self.subTest(label=label):
                with self.assertRaises(SigningProfileError):
                    validate_release_profile(
                        self.base,
                        self.release,
                        expected_leaf_sha256=pin,
                        profile_verifier=profile_verifier,
                        pkcs12_verifier=store_verifier,
                        now=NOW,
                    )

    def test_official_verify_profile_command_is_output_file_only(self) -> None:
        java, tool = self.root / "java", self.root / "Provisionsigntool.jar"
        java.write_bytes(b"java fixture")
        java.chmod(0o700)
        tool.write_bytes(b"tool fixture")

        def run(command: list[str], **kwargs: object) -> subprocess.CompletedProcess[str]:
            output = Path(command[command.index("--out") + 1])
            output.write_text(json.dumps(self.verified), encoding="utf-8")
            return subprocess.CompletedProcess(command, 0, "", "")

        with mock.patch(
            "harmony_release_signing_profile.subprocess.run", side_effect=run
        ) as runner:
            result = OfficialProfileVerifier(java, tool).verify(self.profile)
        self.assertTrue(result["verifiedPassed"])
        command = runner.call_args.args[0]
        self.assertEqual(
            [str(java), "-jar", str(tool), "verify", "--in", str(self.profile)],
            command[:6],
        )
        self.assertIn("--out", command)
        self.assertNotIn("encrypted-store-password", " ".join(command))
        self.assertNotIn("encrypted-key-password", " ".join(command))

    def test_official_pkcs12_probe_keeps_passwords_out_of_argv_and_output(self) -> None:
        java = self.root / "java"
        java.write_bytes(b"java fixture")
        java.chmod(0o700)
        completed = subprocess.CompletedProcess(
            [str(java)], 0, (self.certificate_sha256 + "\n").encode(), b""
        )
        captured_environment: dict[str, str] = {}
        captured_input = b""

        def run(command: list[str], **kwargs: object) -> subprocess.CompletedProcess[bytes]:
            nonlocal captured_input
            captured_environment.update(kwargs["env"])
            captured_input = bytes(kwargs["input"])
            kwargs["stdout"].write(self.certificate_sha256.encode("ascii"))
            kwargs["stdout"].flush()
            return completed

        with mock.patch(
            "harmony_pkcs12_verifier.subprocess.run", side_effect=run
        ) as runner:
            store_secret = bytearray(b"encrypted-store-password")
            key_secret = bytearray(b"encrypted-key-password")
            try:
                digest = OfficialPkcs12Verifier(java).verify_bytes(
                    self.store, "superconnect-release", store_secret, key_secret
                )
            finally:
                for value in (store_secret, key_secret):
                    for index in range(len(value)):
                        value[index] = 0
        self.assertEqual(self.certificate_sha256, digest)
        command = runner.call_args.args[0]
        rendered = " ".join(command)
        self.assertNotIn("encrypted-store-password", rendered)
        self.assertNotIn("encrypted-key-password", rendered)
        self.assertNotIn("SC_STORE_PASSWORD", captured_environment)
        self.assertNotIn("SC_KEY_PASSWORD", captured_environment)
        store_length = int.from_bytes(captured_input[:4], "big")
        store_end = 4 + store_length
        key_length = int.from_bytes(captured_input[store_end:store_end + 4], "big")
        self.assertEqual(b"encrypted-store-password", captured_input[4:store_end])
        self.assertEqual(
            b"encrypted-key-password",
            captured_input[store_end + 4:store_end + 4 + key_length],
        )
        self.assertIn("char[] storePassword = null", PKCS12_PROBE_SOURCE)
        self.assertIn("char[] keyPassword = null", PKCS12_PROBE_SOURCE)
        self.assertIn("if (storePassword != null) Arrays.fill", PKCS12_PROBE_SOURCE)
        self.assertIn("if (keyPassword != null) Arrays.fill", PKCS12_PROBE_SOURCE)
        self.assertNotIn("new String(", PKCS12_PROBE_SOURCE)

    def test_product_or_build_graph_changes_are_rejected(self) -> None:
        self.document["app"]["products"][0]["bundleName"] = "com.example.renamed"
        self._write()
        with self.assertRaises(SigningProfileError) as caught:
            validate_release_profile(self.base, self.release)
        self.assertIn("may change only", str(caught.exception))

    def test_missing_binding_or_extra_signing_config_is_rejected(self) -> None:
        del self.document["app"]["products"][0]["signingConfig"]
        self.document["app"]["signingConfigs"].append(
            copy.deepcopy(self.document["app"]["signingConfigs"][0])
        )
        self._write()
        with self.assertRaises(SigningProfileError):
            validate_release_profile(self.base, self.release)

    def test_debug_alias_or_material_is_rejected(self) -> None:
        self.document["app"]["signingConfigs"][0]["material"]["keyAlias"] = "debugKey"
        self._write()
        with self.assertRaises(SigningProfileError) as caught:
            validate_release_profile(self.base, self.release)
        self.assertIn("debug", str(caught.exception))

    def test_profile_and_store_modes_are_private(self) -> None:
        self._write(0o644)
        with self.assertRaises(SigningProfileError) as caught:
            validate_release_profile(self.base, self.release)
        self.assertIn("0400 or 0600", str(caught.exception))
        self._write()
        self.profile.chmod(0o644)
        with self.assertRaises(SigningProfileError) as caught:
            validate_release_profile(self.base, self.release)
        self.assertIn("profile mode", str(caught.exception))
        self.profile.chmod(0o600)
        self.store.chmod(0o644)
        with self.assertRaises(SigningProfileError) as caught:
            validate_release_profile(self.base, self.release)
        self.assertIn("storeFile mode", str(caught.exception))

    def test_material_owner_must_match_effective_user(self) -> None:
        with mock.patch(
            "harmony_release_signing_profile.os.geteuid", return_value=os.geteuid() + 1
        ):
            with self.assertRaises(SigningProfileError) as caught:
                validate_release_profile(self.base, self.release)
        self.assertIn("owned by the current user", str(caught.exception))

    def test_relative_or_symlinked_material_is_rejected(self) -> None:
        self.document["app"]["signingConfigs"][0]["material"]["certpath"] = "release.cer"
        self._write()
        with self.assertRaises(SigningProfileError):
            validate_release_profile(self.base, self.release)
        link = self.root / "linked.cer"
        link.symlink_to(self.certificate)
        self.document["app"]["signingConfigs"][0]["material"]["certpath"] = str(link)
        self._write()
        with self.assertRaises(SigningProfileError):
            validate_release_profile(self.base, self.release)

    def test_checked_in_unsigned_profile_is_not_a_release_profile(self) -> None:
        unsigned = self.root / "unsigned.json5"
        unsigned.write_bytes(self.base.read_bytes())
        unsigned.chmod(0o600)
        with self.assertRaises(SigningProfileError):
            validate_release_profile(self.base, unsigned)


if __name__ == "__main__":
    unittest.main()
