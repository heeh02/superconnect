#!/usr/bin/env python3
"""Fail-closed tests for signed Android Standard APK reinspection."""

from __future__ import annotations

import hashlib
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from android_standard_release_inspector import (  # noqa: E402
    CAPABILITIES,
    PRODUCT_MARKERS,
    ROLES,
    AndroidReleaseArtifactError,
    OfficialAndroidArtifactVerifier,
)


class FakeCore:
    def __init__(self, digest: str, architecture: str = "arm64") -> None:
        self.digest = digest
        self.architecture = architecture

    def inspect_standard(self, apk: Path) -> dict:
        return {
            "artifacts": [{
                "outerSha256": self.digest,
                "architecture": self.architecture,
                "memberSha256": "c" * 64,
            }]
        }


class AndroidReleaseArtifactTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-android-release-artifact-")
        self.root = Path(self.temporary.name)
        self.sdk = self.root / "sdk"
        self.sdk.mkdir()
        self.java_home = self.root / "jbr"
        (self.java_home / "bin").mkdir(parents=True)
        java = self.java_home / "bin/java"
        java.write_text("#!/bin/sh\nexit 99\n", encoding="utf-8")
        java.chmod(0o700)
        self.tools = {}
        for name in ("apksigner", "aapt2", "dexdump", "llvm-nm", "rg", "composition"):
            path = self.root / name
            path.write_text("#!/bin/sh\nexit 99\n", encoding="utf-8")
            path.chmod(0o700)
            self.tools[name] = path
        self.apk = self.root / "standard.apk"
        self.apk.write_bytes(b"signed APK fixture\n")
        self.digest = hashlib.sha256(self.apk.read_bytes()).hexdigest()
        self.signer = "a" * 64
        self.signature_output = (
            "Verified using v1 scheme (JAR signing): true\n"
            "Verified using v2 scheme (APK Signature Scheme v2): true\n"
            "Signer #1 certificate SHA-256 digest: %s\n" % self.signer
        )
        self.badging = (
            "package: name='com.superconnect.receiver' versionCode='1000003' "
            "versionName='1.0.0' platformBuildVersionName='35'\n"
            "application-label:'Superconnect'\n"
        )
        self.composition = (
            "ok: Android Standard APK contains one Rust-backed receiver/source composition\n"
        )

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def command(self, arguments, environment):
        executable = Path(arguments[0]).name
        if executable == "apksigner":
            output = self.signature_output
        elif executable == "aapt2":
            output = self.badging
        elif executable == "zsh":
            output = self.composition
        else:
            raise AssertionError(arguments)
        self.last_environment = dict(environment)
        return subprocess.CompletedProcess(arguments, 0, stdout=output, stderr="")

    def verifier(self, core=None, signer=None, ripgrep_digest=None) -> OfficialAndroidArtifactVerifier:
        pinned = hashlib.sha256(self.tools["rg"].read_bytes()).hexdigest()
        return OfficialAndroidArtifactVerifier(
            android_home=self.sdk,
            java_home=self.java_home,
            apksigner=self.tools["apksigner"],
            aapt2=self.tools["aapt2"],
            dexdump=self.tools["dexdump"],
            llvm_nm=self.tools["llvm-nm"],
            ripgrep=self.tools["rg"],
            expected_ripgrep_sha256=pinned if ripgrep_digest is None else ripgrep_digest,
            composition_gate=self.tools["composition"],
            expected_signer_sha256=self.signer if signer is None else signer,
            command=self.command,
            core_inspector=FakeCore(self.digest) if core is None else core,
        )

    def assert_code(self, code: str, callback) -> None:
        with self.assertRaises(AndroidReleaseArtifactError) as raised:
            callback()
        self.assertEqual(code, raised.exception.code)

    def test_signed_release_identity_and_source_receiver_product_are_bound(self) -> None:
        identity = self.verifier().inspect(self.apk)
        self.assertEqual(self.digest, identity["sha256"])
        self.assertEqual("com.superconnect.receiver", identity["bundleId"])
        self.assertEqual("1.0.0", identity["version"])
        self.assertEqual("1000003", identity["build"])
        self.assertEqual(self.signer, identity["signerSha256"])
        self.assertEqual(ROLES, identity["roles"])
        self.assertEqual(CAPABILITIES, identity["capabilities"])
        self.assertEqual(PRODUCT_MARKERS, identity["productMarkers"])
        self.assertEqual(str(self.sdk), self.last_environment["ANDROID_HOME"])
        self.assertEqual(str(self.java_home), self.last_environment["JAVA_HOME"])
        self.assertEqual(str(self.tools["rg"].parent), self.last_environment["PATH"].split(":")[0])
        self.assertNotIn("PYTHONPATH", self.last_environment)

    def test_signer_pin_and_v2_or_v3_signature_are_required(self) -> None:
        self.assert_code("signer-pin", lambda: self.verifier(signer="b" * 64).inspect(self.apk))
        self.signature_output = (
            "Verified using v1 scheme (JAR signing): true\n"
            "Signer #1 certificate SHA-256 digest: %s\n" % self.signer
        )
        self.assert_code("apk-signature", lambda: self.verifier().inspect(self.apk))
        self.signature_output += "Signer #2 certificate SHA-256 digest: %s\n" % ("d" * 64)
        self.assert_code("apk-signature", lambda: self.verifier().inspect(self.apk))

    def test_debug_wrong_package_label_and_version_fail_closed(self) -> None:
        for mutation in (
            self.badging + "application-debuggable\n",
            self.badging.replace("com.superconnect.receiver", "com.attacker.receiver"),
            self.badging.replace("application-label:'Superconnect'", "application-label:'Other'"),
            self.badging.replace("versionCode='1000003'", "versionCode='0'"),
        ):
            self.badging = mutation
            self.assert_code("apk-metadata", lambda: self.verifier().inspect(self.apk))
            self.badging = (
                "package: name='com.superconnect.receiver' versionCode='1000003' "
                "versionName='1.0.0' platformBuildVersionName='35'\n"
                "application-label:'Superconnect'\n"
            )

    def test_composition_and_core_descriptor_must_match_exact_apk(self) -> None:
        self.composition = "renamed success\n"
        self.assert_code("apk-composition", lambda: self.verifier().inspect(self.apk))
        self.composition = (
            "ok: Android Standard APK contains one Rust-backed receiver/source composition\n"
        )
        self.assert_code(
            "core-abi",
            lambda: self.verifier(FakeCore("b" * 64)).inspect(self.apk),
        )
        self.assert_code(
            "core-abi",
            lambda: self.verifier(FakeCore(self.digest, "x86_64")).inspect(self.apk),
        )

    def test_symlink_apk_or_tool_is_rejected(self) -> None:
        self.assert_code("tool", lambda: self.verifier(ripgrep_digest="0" * 64))
        link = self.root / "linked.apk"
        link.symlink_to(self.apk)
        self.assert_code("apk", lambda: self.verifier().inspect(link))
        linked_tool = self.root / "linked-apksigner"
        linked_tool.symlink_to(self.tools["apksigner"])
        self.assert_code(
            "tool",
            lambda: OfficialAndroidArtifactVerifier(
                android_home=self.sdk,
                java_home=self.java_home,
                apksigner=linked_tool,
                aapt2=self.tools["aapt2"],
                dexdump=self.tools["dexdump"],
                llvm_nm=self.tools["llvm-nm"],
                ripgrep=self.tools["rg"],
                expected_ripgrep_sha256=hashlib.sha256(
                    self.tools["rg"].read_bytes()
                ).hexdigest(),
                composition_gate=self.tools["composition"],
                expected_signer_sha256=self.signer,
            ),
        )


if __name__ == "__main__":
    unittest.main()
