#!/usr/bin/env python3
"""Failure-injection tests for the offline Mac companion submission contract."""

from __future__ import annotations

import copy
import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from mac_harmony_companion_submission import (  # noqa: E402
    SubmissionError,
    verify_submission,
)


class FakeInspector:
    def __init__(self, *, bundle_id: str = "com.superconnect.mac", signer: str = "a" * 64) -> None:
        self.bundle_id = bundle_id
        self.signer = signer
        self.calls: list[tuple[Path, str, str]] = []

    def inspect(self, archive: Path, source_sha: str, signer_sha256: str):
        self.calls.append((archive, source_sha, signer_sha256))
        return {
            "bundleId": self.bundle_id,
            "version": "1.2.3",
            "build": "42",
            "signerSha256": self.signer,
        }


class MacHarmonyCompanionSubmissionTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-mac-companion-pack-")
        self.root = Path(self.temporary.name)
        self.signer = "a" * 64
        self.source_sha = "b" * 40
        self.archive_bytes = b"fixture notarized companion zip\n"
        self.archive_sha = hashlib.sha256(self.archive_bytes).hexdigest()
        self.archive_name = "superconnect-standard-%s.zip" % self.archive_sha
        (self.root / self.archive_name).write_bytes(self.archive_bytes)
        self.download_url = "https://downloads.superconnect.cn/releases/%s" % self.archive_name
        self.metadata = {
            "schemaVersion": 1,
            "channel": "stable",
            "bundleId": "com.superconnect.mac",
            "version": "1.2.3",
            "build": "42",
            "sourceGitSha": self.source_sha,
            "zipSha256": self.archive_sha,
            "zipSizeBytes": len(self.archive_bytes),
            "developerIdLeafSha256": self.signer,
            "downloadUrl": self.download_url,
        }
        metadata_bytes = (json.dumps(self.metadata, indent=2, sort_keys=True) + "\n").encode()
        self.metadata_sha = hashlib.sha256(metadata_bytes).hexdigest()
        self.metadata_name = "superconnect-mac-update-%s.json" % self.metadata_sha
        (self.root / self.metadata_name).write_bytes(metadata_bytes)
        self.pack = {
            "$schema": "schema-v1.json",
            "schemaVersion": 1,
            "kind": "superconnect.mac-harmony.mac-companion-submission",
            "status": "OFFLINE_READY",
            "source": {"gitSha": self.source_sha},
            "app": {"bundleId": "com.superconnect.mac", "version": "1.2.3", "build": "42"},
            "artifact": {
                "zipFile": self.archive_name,
                "sha256": self.archive_sha,
                "sizeBytes": len(self.archive_bytes),
                "developerIdLeafSha256": self.signer,
                "notary": {
                    "status": "Accepted",
                    "submissionId": "123e4567-e89b-42d3-a456-426614174000",
                },
                "stapled": True,
                "gatekeeperAccepted": True,
            },
            "distribution": {
                "downloadUrl": self.download_url,
                "privacyUrl": "https://www.superconnect.cn/privacy",
                "supportUrl": "https://www.superconnect.cn/support",
                "publicationPolicy": {
                    "mode": "create-only",
                    "objectKey": "releases/" + self.archive_name,
                    "replaceExisting": False,
                    "onConflict": "fail-closed",
                },
                "update": {
                    "channel": "stable",
                    "publicationMode": "create-only",
                    "replaceExisting": False,
                    "onConflict": "fail-closed",
                    "metadataFile": self.metadata_name,
                    "metadataSha256": self.metadata_sha,
                    "metadataSizeBytes": len(metadata_bytes),
                    "metadataUrl": "https://downloads.superconnect.cn/updates/" + self.metadata_name,
                },
                "rollback": {
                    "strategy": "withdraw-current-release",
                    "trigger": "integrity-signing-or-compatibility-failure",
                    "replaceExisting": False,
                    "retainFailedArtifact": True,
                    "previous": None,
                },
                "externalEvidence": {
                    "downloadReachability": "NOT_EXECUTED",
                    "privacyReachability": "NOT_EXECUTED",
                    "supportReachability": "NOT_EXECUTED",
                    "updateReachability": "NOT_EXECUTED",
                    "createOnlyProviderReceipt": "NOT_EXECUTED",
                    "rollbackDrill": "NOT_EXECUTED",
                },
            },
        }
        self.pack_path = self.root / "submission.json"
        self.write_pack()

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def write_pack(self, value=None) -> None:
        self.pack_path.write_text(
            json.dumps(self.pack if value is None else value, indent=2, sort_keys=True) + "\n",
            encoding="utf-8",
        )

    def verify(self, value=None, inspector=None) -> str:
        self.write_pack(self.pack if value is None else value)
        return verify_submission(
            self.pack_path,
            expected_signer_sha256=self.signer,
            expected_source_sha=self.source_sha,
            require_offline_ready=True,
            _inspector=FakeInspector() if inspector is None else inspector,
        )

    def expect_code(self, code: str, mutate) -> None:
        value = copy.deepcopy(self.pack)
        mutate(value)
        with self.assertRaises(SubmissionError) as raised:
            self.verify(value)
        self.assertEqual(code, raised.exception.code)

    def test_repository_template_is_claim_free_and_not_ready(self) -> None:
        template = ROOT / "release/submission/mac-harmony/mac-companion/template-v1.json"
        self.assertEqual("TEMPLATE", verify_submission(template))
        with self.assertRaises(SubmissionError) as raised:
            verify_submission(template, require_offline_ready=True)
        self.assertEqual("not-offline-ready", raised.exception.code)
        value = json.loads(template.read_text(encoding="utf-8"))
        value["distribution"]["downloadUrl"] = self.download_url
        path = self.root / "lying-template.json"
        path.write_text(json.dumps(value), encoding="utf-8")
        with self.assertRaises(SubmissionError) as raised:
            verify_submission(path)
        self.assertEqual("template-claims", raised.exception.code)

    def test_ready_pack_closes_artifact_metadata_identity_and_urls(self) -> None:
        inspector = FakeInspector()
        self.assertEqual("OFFLINE_READY", self.verify(inspector=inspector))
        self.assertEqual(
            [(self.root / self.archive_name, self.source_sha, self.signer)], inspector.calls
        )

    def test_mutable_and_non_https_urls_are_rejected(self) -> None:
        self.expect_code("mutable-url", lambda value: (
            value["distribution"].__setitem__(
                "downloadUrl", "https://downloads.superconnect.cn/latest/" + self.archive_name
            ),
            value["distribution"]["publicationPolicy"].__setitem__(
                "objectKey", "latest/" + self.archive_name
            ),
        ))
        self.expect_code("https", lambda value: value["distribution"].__setitem__(
            "downloadUrl", "http://downloads.superconnect.cn/releases/" + self.archive_name
        ))

    def test_noncanonical_and_browser_numeric_alias_hosts_are_rejected(self) -> None:
        for host in (
            "0177.0.0.1",
            "127.1",
            "0x7f.0.0.1",
            "-bad.superconnect.cn",
            "bad_.superconnect.cn",
            "foo..superconnect.cn",
        ):
            with self.subTest(host=host):
                self.expect_code("real-url", lambda value, host=host:
                                 value["distribution"].__setitem__(
                                     "privacyUrl", "https://%s/privacy" % host
                                 ))

    def test_hash_size_and_signer_drift_are_rejected(self) -> None:
        (self.root / self.archive_name).write_bytes(self.archive_bytes + b"mutated")
        with self.assertRaises(SubmissionError) as raised:
            self.verify()
        self.assertEqual("artifact-closure", raised.exception.code)
        (self.root / self.archive_name).write_bytes(self.archive_bytes)
        self.expect_code("artifact-closure", lambda value: value["artifact"].__setitem__(
            "sizeBytes", len(self.archive_bytes) + 1
        ))
        self.expect_code("signer-drift", lambda value: value["artifact"].__setitem__(
            "developerIdLeafSha256", "c" * 64
        ))
        with self.assertRaises(SubmissionError) as raised:
            self.verify(inspector=FakeInspector(signer="d" * 64))
        self.assertEqual("artifact-identity", raised.exception.code)

    def test_notary_replace_update_and_rollback_fail_closed(self) -> None:
        self.expect_code("notarization", lambda value: value["artifact"]["notary"].__setitem__(
            "status", "In Progress"
        ))
        self.expect_code("notarization", lambda value: value["artifact"].__setitem__(
            "stapled", False
        ))
        self.expect_code("notarization", lambda value: value["artifact"].__setitem__(
            "gatekeeperAccepted", False
        ))
        self.expect_code("no-replace", lambda value: value["distribution"]["publicationPolicy"].__setitem__(
            "replaceExisting", True
        ))
        self.expect_code("no-replace", lambda value: value["distribution"]["update"].__setitem__(
            "replaceExisting", True
        ))
        self.expect_code("fields", lambda value: value["distribution"]["rollback"].pop("trigger"))
        (self.root / self.metadata_name).write_bytes(b"drift")
        with self.assertRaises(SubmissionError) as raised:
            self.verify()
        self.assertEqual("update-closure", raised.exception.code)

    def test_retired_tiers_and_paywall_language_are_rejected(self) -> None:
        for token in ("Free", "VIP", "paywall"):
            with self.subTest(token=token):
                self.expect_code("retired-product", lambda value, token=token:
                                 value["distribution"].__setitem__(
                                     "supportUrl", "https://www.superconnect.cn/support/" + token
                                 ))

    def test_offline_ready_requires_external_pins_and_real_identity(self) -> None:
        self.write_pack()
        with self.assertRaises(SubmissionError) as raised:
            verify_submission(
                self.pack_path,
                expected_source_sha=self.source_sha,
                require_offline_ready=True,
                _inspector=FakeInspector(),
            )
        self.assertEqual("signer-pin", raised.exception.code)
        with self.assertRaises(SubmissionError) as raised:
            verify_submission(
                self.pack_path,
                expected_signer_sha256=self.signer,
                require_offline_ready=True,
                _inspector=FakeInspector(),
            )
        self.assertEqual("source-pin", raised.exception.code)
        with self.assertRaises(SubmissionError) as raised:
            verify_submission(
                self.pack_path,
                expected_signer_sha256=self.signer,
                expected_source_sha="c" * 40,
                require_offline_ready=True,
                _inspector=FakeInspector(),
            )
        self.assertEqual("source-drift", raised.exception.code)
        with self.assertRaises(SubmissionError) as raised:
            self.verify(inspector=FakeInspector(bundle_id="com.attacker.mac"))
        self.assertEqual("artifact-identity", raised.exception.code)

    def test_external_ready_is_unreachable_from_offline_pack(self) -> None:
        self.write_pack()
        with self.assertRaises(SubmissionError) as raised:
            verify_submission(
                self.pack_path,
                expected_signer_sha256=self.signer,
                expected_source_sha=self.source_sha,
                require_ready=True,
                _inspector=FakeInspector(),
            )
        self.assertEqual("external-evidence-required", raised.exception.code)

    def test_reserved_subdomains_secret_urls_and_extra_files_fail(self) -> None:
        self.expect_code("real-url", lambda value: (
            value["distribution"].__setitem__(
                "downloadUrl", "https://files.placeholder.example.com/releases/" + self.archive_name
            ),
            value["distribution"]["publicationPolicy"].__setitem__(
                "objectKey", "releases/" + self.archive_name
            ),
            self.metadata.__setitem__(
                "downloadUrl", "https://files.placeholder.example.com/releases/" + self.archive_name
            ),
        ))
        self.expect_code("secret-token", lambda value: value["distribution"].__setitem__(
            "supportUrl", "https://www.superconnect.cn/support/ghs_ABCDEFGHIJKLMNOPQRSTUVWXYZ"
        ))
        (self.root / "release-signing-key.p12").write_bytes(b"not a real key")
        with self.assertRaises(SubmissionError) as raised:
            self.verify()
        self.assertEqual("pack-exact-set", raised.exception.code)


if __name__ == "__main__":
    unittest.main()
