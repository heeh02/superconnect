#!/usr/bin/env python3
"""Independent mutation tests for the published Harmony release dossier receipt."""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "tools"))

from harmony_release_build.receipt import (  # noqa: E402
    ReceiptVerificationError, TOOL_FILE_KEYS, UNBOUND_TOOLS, verify_release_dossier,
)
from harmony_release_build.authority import AUTHORITY_FILES  # noqa: E402
from harmony_release_build.orchestrator import build_harmony_release  # noqa: E402
from harmony_release_build.secretio import SecretPair  # noqa: E402
import tools.tests.test_harmony_app_store_builder as builder_fixture  # noqa: E402


SOURCE_SHA = "1" * 40
SOURCE_TREE = "2" * 40
ARTIFACT_NAME = "superconnect-standard-%s.app" % SOURCE_SHA[:12]
ARTIFACT_RAW = b"signed Harmony App Pack fixture"
LOG_RAW = (
    b"phase=core-build exit=0\n"
    b"classification=LOCAL_BOUND\n"
    b"embedded-profile=HASH_AND_SEMANTIC_BOUND\n"
)


def digest(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def hexadecimal(value: str) -> str:
    return value * 64


def tree(value: str) -> dict:
    return {"treeSha256": hexadecimal(value), "fileCount": 2, "entryCount": 3}


def canonical(value: dict) -> bytes:
    return (json.dumps(
        value, ensure_ascii=True, allow_nan=False, sort_keys=True, separators=(",", ":")
    ) + "\n").encode("utf-8")


def valid_receipt() -> dict:
    leaf, profile, semantic = hexadecimal("3"), hexadecimal("4"), hexadecimal("5")
    identity = {
        "bundleId": "com.superconnect.pad", "version": "1.0.0", "build": "1",
        "versionCode": "1",
        "capabilities": ["authenticated-records", "tcp-receiver", "udp-receiver"],
        "productMarkers": ["sc_harmony_standard_composition_v1"], "roles": ["receiver"],
        "sha256": digest(ARTIFACT_RAW), "signerSha256": leaf,
        "embeddedProfileSha256": profile,
        "embeddedProfileSemanticSha256": semantic,
    }
    dependency_pair = {"sourceTree": tree("6"), "stagedTree": tree("7")}
    return {
        "contract": {"name": "superconnect.harmony-release-build-receipt", "version": 1},
        "classification": ["LOCAL_BOUND", "NOT_CLEAN_ROOM", "NOT_STORE_EVIDENCE"],
        "source": {
            "gitSha": SOURCE_SHA, "gitTree": SOURCE_TREE, "dirty": False,
            "archiveSha256": hexadecimal("7"),
            "sourceManifestSha256": hexadecimal("8"),
            "sourceFileCount": len(AUTHORITY_FILES) + 1,
            "authorityFiles": {name: hexadecimal("9") for name in AUTHORITY_FILES},
        },
        "dependencies": {
            "root": dependency_pair, "entry": dependency_pair, "hvigor": dependency_pair,
            "rootLockSha256": hexadecimal("a"), "entryLockSha256": hexadecimal("b"),
            "cacheLockSha256": hexadecimal("c"),
            "hvigorToolchainLockSha256": hexadecimal("d"),
            "status": "LOCAL_LOCK_BOUND_NO_SYMLINK_STAGE",
            "networkIsolation": "NOT_ENFORCED_LOCAL_BOUND",
        },
        "tools": {
            "status": "LOCAL_HASH_BOUND_EXTERNAL_DEVECO",
            "evidence": {
                "files": {name: hexadecimal("e") for name in TOOL_FILE_KEYS},
                "trees": {"hvigor": tree("a"), "hvigorOhosPlugin": tree("b")},
                "rustToolchain": {
                    "cargo": hexadecimal("c"), "rustc": hexadecimal("d"),
                    "rustdoc": hexadecimal("e"),
                },
                "scope": "SELECTED_TRANSITIVE_INPUTS_LOCAL_HASH_BOUND",
                "unbound": list(UNBOUND_TOOLS),
            },
        },
        "core": {
            "archiveSha256": hexadecimal("1"), "abiManifestSha256": hexadecimal("2"),
            "receiptSha256": hexadecimal("3"), "receiptStatus": "VERIFIED",
            "sourceGitSha": SOURCE_SHA, "target": "aarch64-unknown-linux-ohos",
            "profile": "ffi-release", "variant": "full",
            "entryBuildProfileSha256": hexadecimal("4"),
        },
        "materials": {
            "certificateLeafSha256": leaf, "certificateRawSha256": hexadecimal("6"),
            "provisionSha256": profile, "provisionSemanticSha256": semantic,
            "pkcs12CertificateLeafSha256": leaf, "certificateSize": 1024,
            "provisionSize": 2048, "status": "SNAPSHOTTED_AND_MATCHED",
        },
        "profileValidation": {
            "preflightEpoch": 1_700_000_000, "completionEpoch": 1_700_000_001,
            "status": "VALID_AT_BUILD_COMPLETION",
        },
        "artifact": {
            "file": ARTIFACT_NAME, "sha256": digest(ARTIFACT_RAW),
            "size": len(ARTIFACT_RAW), "signerSha256": leaf,
            "embeddedProfileSha256": profile,
            "embeddedProfileSemanticSha256": semantic, "identity": identity,
        },
        "logSha256": digest(LOG_RAW), "createdAtUtc": "2026-08-25T00:00:00Z",
    }


def formal_tool_evidence() -> dict:
    return {
        "files": {name: hexadecimal("a") for name in TOOL_FILE_KEYS},
        "trees": {"hvigor": tree("b"), "hvigorOhosPlugin": tree("c")},
        "rustToolchain": {
            "cargo": hexadecimal("d"), "rustc": hexadecimal("e"),
            "rustdoc": hexadecimal("f"),
        },
        "scope": "SELECTED_TRANSITIVE_INPUTS_LOCAL_HASH_BOUND",
        "unbound": list(UNBOUND_TOOLS),
    }


class FormalArtifactVerifier:
    def verify(self, artifact, _tools, **expected):
        return {
            "sha256": digest(artifact.read_bytes()),
            "signerSha256": expected["expected_leaf"],
            "embeddedProfileSha256": expected["expected_profile_sha256"],
            "embeddedProfileSemanticSha256": expected[
                "expected_profile_semantic_sha256"
            ],
            "bundleId": "com.superconnect.pad", "version": "1.0.0", "build": "1",
            "versionCode": "1",
            "capabilities": ["authenticated-records", "tcp-receiver", "udp-receiver"],
            "productMarkers": ["sc_harmony_standard_composition_v1"],
            "roles": ["receiver"],
        }


class HarmonyReleaseReceiptTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-harmony-receipt-")
        self.root = Path(self.temporary.name).resolve()
        self.root.chmod(0o700)
        self.dossier = self.root / "private-dossier"
        self.write_dossier(self.dossier)

    def tearDown(self) -> None:
        self.temporary.cleanup()

    @staticmethod
    def write_private(path: Path, raw: bytes) -> None:
        path.write_bytes(raw)
        path.chmod(0o600)

    def write_dossier(self, path: Path, receipt: dict | None = None) -> None:
        path.mkdir(mode=0o700)
        self.write_private(path / ARTIFACT_NAME, ARTIFACT_RAW)
        self.write_private(path / "build.sanitized.log", LOG_RAW)
        self.write_private(
            path / "release-build-receipt-v1.json", canonical(receipt or valid_receipt())
        )

    def clone(self, name: str) -> Path:
        destination = self.root / name
        shutil.copytree(self.dossier, destination)
        destination.chmod(0o700)
        for path in destination.iterdir():
            path.chmod(0o600)
        return destination

    @staticmethod
    def receipt_path(dossier: Path) -> Path:
        return dossier / "release-build-receipt-v1.json"

    def mutate_receipt(self, dossier: Path, mutation) -> None:
        path = self.receipt_path(dossier)
        value = json.loads(path.read_text(encoding="utf-8"))
        mutation(value)
        self.write_private(path, canonical(value))

    def assert_invalid(self, dossier: Path, code: str | None = None) -> None:
        with self.assertRaises(ReceiptVerificationError) as caught:
            verify_release_dossier(dossier)
        if code is not None:
            self.assertEqual(code, caught.exception.code)

    def test_valid_dossier_binds_actual_artifact_and_log_hashes_and_sizes(self) -> None:
        summary = verify_release_dossier(self.dossier)
        self.assertEqual(SOURCE_SHA, summary.source_sha)
        self.assertEqual(digest(self.receipt_path(self.dossier).read_bytes()), summary.receipt_sha256)
        self.assertEqual("INTERNAL_CONSISTENCY", summary.assurance)
        self.assertEqual(digest(ARTIFACT_RAW), summary.artifact_sha256)
        self.assertEqual(len(ARTIFACT_RAW), summary.artifact_size)
        self.assertEqual(digest(LOG_RAW), summary.log_sha256)
        self.assertEqual(len(LOG_RAW), summary.log_size)
        self.assertEqual(
            ("LOCAL_BOUND", "NOT_CLEAN_ROOM", "NOT_STORE_EVIDENCE"),
            summary.classification,
        )

    def test_dependency_identities_are_independent_and_optional_anchor_detects_rewrites(self) -> None:
        original = verify_release_dossier(self.dossier).receipt_sha256
        for label in ("root", "entry", "hvigor"):
            for side in ("sourceTree", "stagedTree"):
                name = "%s-%s" % (label, side)
                malformed = self.clone("malformed-" + name)
                self.mutate_receipt(
                    malformed,
                    lambda value, label=label, side=side: value["dependencies"][label][
                        side
                    ].update(treeSha256="f" * 63),
                )
                self.assert_invalid(malformed, "receipt-schema")

                reforged = self.clone("reforged-" + name)
                self.mutate_receipt(
                    reforged,
                    lambda value, label=label, side=side: value["dependencies"][label][
                        side
                    ].update(treeSha256=hexadecimal("f")),
                )
                self.assertEqual(
                    "INTERNAL_CONSISTENCY", verify_release_dossier(reforged).assurance
                )
                with self.assertRaises(ReceiptVerificationError) as caught:
                    verify_release_dossier(reforged, expected_receipt_sha256=original)
                self.assertEqual("receipt-anchor", caught.exception.code)

    def test_duplicate_keys_noncanonical_json_and_schema_extensions_fail_closed(self) -> None:
        duplicate = self.clone("duplicate")
        path = self.receipt_path(duplicate)
        raw = path.read_bytes()
        self.write_private(path, b'{"contract":{"name":"duplicate","version":1},' + raw[1:])
        self.assert_invalid(duplicate, "receipt-json")

        noncanonical = self.clone("noncanonical")
        path = self.receipt_path(noncanonical)
        self.write_private(path, json.dumps(json.loads(path.read_bytes()), indent=2).encode())
        self.assert_invalid(noncanonical, "receipt-canonical")

        extended = self.clone("extended")
        self.mutate_receipt(extended, lambda value: value.update({"unreviewed": True}))
        self.assert_invalid(extended, "receipt-schema")

    def test_contract_and_all_cross_bindings_are_fail_closed(self) -> None:
        mutations = {
            "classification": lambda value: value["classification"].append("FREE"),
            "source-core": lambda value: value["core"].update(sourceGitSha="f" * 40),
            "certificate-store": lambda value: value["materials"].update(
                pkcs12CertificateLeafSha256=hexadecimal("f")
            ),
            "artifact-signer": lambda value: value["artifact"].update(
                signerSha256=hexadecimal("f")
            ),
            "identity-hash": lambda value: value["artifact"]["identity"].update(
                sha256=hexadecimal("f")
            ),
            "artifact-size": lambda value: value["artifact"].update(
                size=len(ARTIFACT_RAW) + 1
            ),
            "log-hash": lambda value: value.update(logSha256=hexadecimal("f")),
            "profile-semantic": lambda value: value["artifact"]["identity"].update(
                embeddedProfileSemanticSha256=hexadecimal("f")
            ),
            "product-marker": lambda value: value["artifact"]["identity"].update(
                productMarkers=["sc_harmony_free_composition"]
            ),
            "completion-time": lambda value: value["profileValidation"].update(
                completionEpoch=2_000_000_000
            ),
        }
        for name, mutation in mutations.items():
            with self.subTest(name=name):
                dossier = self.clone("binding-" + name)
                self.mutate_receipt(dossier, mutation)
                self.assert_invalid(dossier)

    def test_tampering_extra_files_and_unsafe_files_fail_closed(self) -> None:
        artifact = self.clone("artifact-tamper")
        self.write_private(artifact / ARTIFACT_NAME, ARTIFACT_RAW + b"tamper")
        self.assert_invalid(artifact, "artifact-binding")

        log = self.clone("log-tamper")
        self.write_private(log / "build.sanitized.log", LOG_RAW + b"tamper\n")
        self.assert_invalid(log, "log-binding")

        extra = self.clone("extra")
        self.write_private(extra / "unreviewed.txt", b"extra")
        self.assert_invalid(extra, "dossier-files")

        linked = self.clone("linked")
        outside = self.root / "outside.log"
        self.write_private(outside, LOG_RAW)
        (linked / "build.sanitized.log").unlink()
        (linked / "build.sanitized.log").symlink_to(outside)
        self.assert_invalid(linked, "dossier-file")

        hardlinked = self.clone("hardlinked")
        (hardlinked / "build.sanitized.log").unlink()
        os.link(outside, hardlinked / "build.sanitized.log")
        self.assert_invalid(hardlinked, "dossier-file")

    def test_private_directory_modes_and_symlinked_paths_are_rejected(self) -> None:
        public = self.clone("public")
        public.chmod(0o755)
        self.assert_invalid(public, "dossier-private")

        public_file = self.clone("public-file")
        (public_file / ARTIFACT_NAME).chmod(0o644)
        self.assert_invalid(public_file, "dossier-file")

        dossier_link = self.root / "private-marker-dossier-link"
        dossier_link.symlink_to(self.dossier, target_is_directory=True)
        self.assert_invalid(dossier_link, "dossier-path")

        parent_link = self.root / "private-marker-parent-link"
        parent_link.symlink_to(self.root, target_is_directory=True)
        self.assert_invalid(parent_link / self.dossier.name, "dossier-path")

    def test_receipt_artifact_and_authority_paths_cannot_escape(self) -> None:
        artifact = self.clone("artifact-escape")
        self.mutate_receipt(
            artifact, lambda value: value["artifact"].update(file="../outside.app")
        )
        self.assert_invalid(artifact, "artifact-name")

        authority = self.clone("authority-escape")
        self.mutate_receipt(
            authority,
            lambda value: value["source"].update(
                authorityFiles={"../private-authority": hexadecimal("a")}
            ),
        )
        self.assert_invalid(authority, "receipt-schema")

    def test_authority_manifest_key_set_is_exact(self) -> None:
        missing = self.clone("authority-missing")
        self.mutate_receipt(
            missing,
            lambda value: value["source"]["authorityFiles"].pop(AUTHORITY_FILES[0]),
        )
        self.assert_invalid(missing, "receipt-schema")

        extra = self.clone("authority-extra")
        self.mutate_receipt(
            extra,
            lambda value: value["source"]["authorityFiles"].update(
                {"tools/unreviewed-authority.py": hexadecimal("a")}
            ),
        )
        self.assert_invalid(extra, "receipt-schema")

    def test_real_builder_publisher_receipt_accepts_dereferenced_symlink_tree(self) -> None:
        fixture = builder_fixture.HarmonyAppStoreBuilderFixtureTests(
            "test_clean_archive_build_publishes_local_bound_receipt_with_no_secret_or_overlay_oracle"
        )
        fixture.setUp()
        try:
            for relative in AUTHORITY_FILES:
                path = fixture.repo / relative
                if not path.exists():
                    fixture._write(relative, "authority fixture\n")
            fixture._git_commit()
            now = int(time.time())
            validity = fixture.evidence["content"]["validity"]
            validity["not-before"], validity["not-after"] = now - 60, now + 3600
            environment = {
                "PATH": str(fixture.fake_bin) + ":/usr/bin:/bin:/usr/sbin:/sbin"
            }
            with mock.patch(
                "harmony_release_build.orchestrator._tool_evidence",
                return_value=formal_tool_evidence(),
            ):
                receipt = build_harmony_release(
                    fixture.repo, fixture.request(),
                    SecretPair(fixture.store_secret, fixture.key_secret),
                    environment=environment,
                    dependencies=fixture.dependencies(
                        now=now, artifact_verifier=FormalArtifactVerifier()
                    ),
                )
            root = receipt["dependencies"]["root"]
            self.assertTrue((fixture.cache / "@ohos/example").is_symlink())
            self.assertNotEqual(root["sourceTree"], root["stagedTree"])
            summary = verify_release_dossier(fixture.output)
            self.assertEqual(receipt["source"]["gitSha"], summary.source_sha)
            self.assertEqual("INTERNAL_CONSISTENCY", summary.assurance)
        finally:
            fixture.tearDown()

    def test_cli_emits_only_generic_code_or_path_free_success_summary(self) -> None:
        command = [
            sys.executable, str(ROOT / "tools/verify-harmony-release-dossier.py"),
            "--dossier", str(self.dossier),
        ]
        result = subprocess.run(command, check=False, capture_output=True, text=True)
        self.assertEqual(0, result.returncode, result.stderr)
        self.assertIn("harmony_release_dossier_valid", result.stdout)
        self.assertIn("receiptSha256=", result.stdout)
        self.assertIn("assurance=INTERNAL_CONSISTENCY", result.stdout)
        self.assertNotIn(str(self.dossier), result.stdout + result.stderr)

        receipt_sha = digest(self.receipt_path(self.dossier).read_bytes())
        anchored = subprocess.run(
            command + ["--expected-receipt-sha256", receipt_sha],
            check=False, capture_output=True, text=True,
        )
        self.assertEqual(0, anchored.returncode, anchored.stderr)
        self.assertIn("assurance=EXTERNAL_RECEIPT_SHA256_BOUND", anchored.stdout)

        private_marker = self.clone("private-marker-invalid")
        private_marker.chmod(0o755)
        command[-1] = str(private_marker)
        result = subprocess.run(command, check=False, capture_output=True, text=True)
        self.assertEqual(1, result.returncode)
        self.assertEqual(
            "harmony_release_dossier_invalid: dossier-private\n", result.stderr
        )
        self.assertNotIn(str(private_marker), result.stdout + result.stderr)

        result = subprocess.run(
            command + ["--private-marker=" + str(private_marker)],
            check=False, capture_output=True, text=True,
        )
        self.assertEqual(64, result.returncode)
        self.assertEqual("harmony_release_dossier_invalid: arguments\n", result.stderr)
        self.assertNotIn(str(private_marker), result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
