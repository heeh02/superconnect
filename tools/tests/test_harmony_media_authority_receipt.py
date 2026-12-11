#!/usr/bin/env python3
"""Failure injection for independently reviewed Harmony listing media authority."""

from __future__ import annotations

import copy
import hashlib
import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from harmony_media_authority_receipt import (  # noqa: E402
    AuthorityReceiptError,
    validate_authority_receipt,
)

CHECKER_SPEC = importlib.util.spec_from_file_location(
    "harmony_listing_submission_checker",
    ROOT / "tools/check-harmony-listing-submission.py",
)
assert CHECKER_SPEC is not None and CHECKER_SPEC.loader is not None
CHECKER = importlib.util.module_from_spec(CHECKER_SPEC)
CHECKER_SPEC.loader.exec_module(CHECKER)


def write_json(path: Path, value: object) -> None:
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def canonical_digest(value: object) -> str:
    return hashlib.sha256(json.dumps(
        value, sort_keys=True, separators=(",", ":")
    ).encode("utf-8")).hexdigest()


class HarmonyMediaAuthorityReceiptTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-harmony-authority-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.sources = [
            {
                "url": "https://developer.huawei.com/consumer/en/doc/app/visual-assets",
                "title": "Visual assets",
                "lastUpdated": "2026-08-01",
                "observation": "EXACT_RULE_TABLE",
                "supports": "Current screenshot and icon constraints.",
            },
            {
                "url": "https://developer.huawei.com/consumer/en/doc/app/release-harmony",
                "title": "Release Harmony app",
                "lastUpdated": "2026-08-01",
                "observation": "RELEASE_WORKFLOW",
                "supports": "Current listing workflow and localized media fields.",
            },
        ]
        self.exact = {
            "status": "VERIFIED",
            "reasonCode": None,
            "screenshots": {
                "minimumCount": 5,
                "maximumCount": 5,
                "allowedDimensionsPixels": [[1920, 1080]],
                "allowedFormats": ["PNG"],
                "maximumBytes": 10_000_000,
            },
            "icon": {
                "required": True,
                "allowedDimensionsPixels": [[512, 512]],
                "allowedFormats": ["PNG"],
                "maximumBytes": 1_000_000,
            },
        }
        self.authority = {
            "contract": "superconnect.harmony-listing-media-authority.v1",
            "schemaVersion": 1,
            "status": "VERIFIED",
            "scope": "appgallery-harmonyos-listing-media",
            "accessedAtUtc": "2026-08-28T00:00:00Z",
            "officialSources": copy.deepcopy(self.sources),
            "exactSpecifications": copy.deepcopy(self.exact),
            "prohibitedFallbacks": [
                "third-party-size-summary", "historical-console-memory",
                "guessed-dimensions", "scaled-placeholder-media",
            ],
        }
        self.authority_path = self.root / "media-spec-authority-v1.json"
        write_json(self.authority_path, self.authority)
        snapshots = []
        for index, source in enumerate(self.sources):
            content = ("official snapshot %d\n" % index).encode()
            content_digest = hashlib.sha256(content).hexdigest()
            name = "official-source-%d-%s.html" % (index, content_digest)
            (self.root / name).write_bytes(content)
            snapshots.append({
                "url": source["url"],
                "file": name,
                "sha256": content_digest,
                "observedAtUtc": "2026-08-28T00:00:00Z",
            })
        producer = {
            "type": "independent-reviewer",
            "name": "Fixture Reviewer",
            "organization": "Fixture Audit",
            "attestationId": "harmony-media-review-1",
            "attestationSha256": "0" * 64,
        }
        self.receipt = {
            "contract": "superconnect.harmony-media-authority-receipt.v1",
            "schemaVersion": 1,
            "status": "VERIFIED",
            "authoritySha256": digest(self.authority_path),
            "reasonCode": None,
            "snapshots": snapshots,
            "review": {
                "reviewedAtUtc": "2026-08-28T00:10:00Z",
                "producer": producer,
                "rawAttestation": {
                    "file": "harmony-media-review-1.json",
                    "sha256": "0" * 64,
                },
            },
        }
        self.refresh_review()

    def review_attestation(self) -> dict:
        review = self.receipt["review"]
        producer = review["producer"]
        return {
            "contract": "superconnect.harmony-media-authority-review.v1",
            "attestationId": producer["attestationId"],
            "authority": {
                key: value for key, value in producer.items()
                if key != "attestationSha256"
            },
            "authoritySha256": self.receipt["authoritySha256"],
            "snapshotBindings": [
                {"url": item["url"], "sha256": item["sha256"]}
                for item in self.receipt["snapshots"]
            ],
            "exactSpecificationsSha256": canonical_digest(self.exact),
            "reviewedAtUtc": review["reviewedAtUtc"],
            "result": {"status": "PASS", "code": "official-media-rules-reviewed"},
        }

    def refresh_review(self) -> None:
        review = self.receipt["review"]
        path = self.root / review["rawAttestation"]["file"]
        write_json(path, self.review_attestation())
        value = digest(path)
        review["producer"]["attestationSha256"] = value
        review["rawAttestation"]["sha256"] = value

    def validate(self) -> set[str]:
        return validate_authority_receipt(
            self.authority,
            self.authority_path,
            self.receipt,
            self.root,
        )

    def assert_rejected(self, code: str) -> None:
        with self.assertRaises(AuthorityReceiptError) as raised:
            self.validate()
        self.assertIn(code, raised.exception.code)

    def test_verified_receipt_binds_snapshots_and_review(self) -> None:
        files = self.validate()
        self.assertEqual(
            {item["file"] for item in self.receipt["snapshots"]}
            | {self.receipt["review"]["rawAttestation"]["file"]},
            files,
        )

    def test_listing_checker_accepts_only_reviewed_verified_authority(self) -> None:
        rules = CHECKER.validate_authority(
            self.authority,
            authority_path=self.authority_path,
            receipt_document=self.receipt,
            pack_dir=self.root,
        )
        self.assertEqual(5, rules["minimumCount"])
        self.assertEqual(
            sorted(self.validate()), rules["_evidenceFiles"]
        )

    def test_authority_snapshot_and_review_hash_drift_reject(self) -> None:
        self.receipt["authoritySha256"] = "f" * 64
        self.assert_rejected("authority-binding")

        self.setUp()
        snapshot = self.receipt["snapshots"][0]
        (self.root / snapshot["file"]).write_bytes(b"changed")
        self.assert_rejected("snapshot-content")

        self.setUp()
        review = self.receipt["review"]["rawAttestation"]
        (self.root / review["file"]).write_bytes(b"changed")
        self.assert_rejected("review-content")

    def test_self_review_and_source_url_drift_reject(self) -> None:
        self.receipt["review"]["producer"]["type"] = "independent-collector"
        self.assert_rejected("review-authority")

        self.setUp()
        self.receipt["snapshots"][0]["url"] = self.sources[1]["url"]
        self.refresh_review()
        self.assert_rejected("snapshot-binding")

    def test_blocked_receipt_cannot_claim_snapshot_or_review(self) -> None:
        blocked_authority = copy.deepcopy(self.authority)
        blocked_authority["status"] = "BLOCKED"
        blocked_authority["exactSpecifications"] = {
            "status": "BLOCKED",
            "reasonCode": "official-exact-media-specification-not-publicly-verifiable",
            "screenshots": {key: None for key in self.exact["screenshots"]},
            "icon": {key: None for key in self.exact["icon"]},
        }
        write_json(self.authority_path, blocked_authority)
        receipt = {
            "contract": "superconnect.harmony-media-authority-receipt.v1",
            "schemaVersion": 1,
            "status": "BLOCKED",
            "authoritySha256": digest(self.authority_path),
            "reasonCode": "official-exact-media-specification-not-publicly-verifiable",
            "snapshots": [],
            "review": None,
        }
        self.assertEqual(set(), validate_authority_receipt(
            blocked_authority, self.authority_path, receipt, self.root
        ))
        receipt["snapshots"] = copy.deepcopy(self.receipt["snapshots"])
        with self.assertRaises(AuthorityReceiptError) as raised:
            validate_authority_receipt(blocked_authority, self.authority_path, receipt, self.root)
        self.assertEqual("blocked-claims", raised.exception.code)

    def test_schema_requires_independent_reviewer_for_verified_rules(self) -> None:
        schema = json.loads((
            ROOT / "qa/contracts/harmony-media-authority-receipt-v1.schema.json"
        ).read_text(encoding="utf-8"))
        self.assertEqual(
            "independent-reviewer",
            schema["$defs"]["producer"]["properties"]["type"]["const"],
        )
        self.assertEqual(
            2, schema["allOf"][0]["else"]["properties"]["snapshots"]["minItems"]
        )

    def test_committed_blocked_receipt_is_generator_owned(self) -> None:
        pack = ROOT / "release/submission/mac-harmony/harmony"
        output = self.root / "generated-blocked-receipt.json"
        authority = self.root / "blocked-authority.json"
        authority.write_bytes((pack / "media-spec-authority-v1.json").read_bytes())
        generated = subprocess.run(
            [
                sys.executable,
                str(ROOT / "tools/harmony_media_authority_receipt.py"),
                "blocked", "--authority", str(authority), "--output", str(output),
            ],
            check=False, capture_output=True, text=True,
        )
        self.assertEqual(0, generated.returncode, generated.stdout + generated.stderr)
        self.assertEqual(
            json.loads((pack / "media-spec-authority-receipt-v1.json").read_text()),
            json.loads(output.read_text()),
        )


if __name__ == "__main__":
    unittest.main()
