#!/usr/bin/env python3
"""Failure injection for the separate CNY 666 requirement-review service evidence."""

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

from service_evidence import ServiceEvidenceError, validate_service_dossier  # noqa: E402
from storefront_readiness import (  # noqa: E402
    StorefrontReadinessError,
    validate_requirement_service_policy,
)


CONTRACT = "superconnect.requirement-review-service-evidence.v1"
CATEGORIES = {
    "owner-approved-service-terms",
    "refund-and-cancellation-policy",
    "privacy-and-retention-policy",
    "requirement-intake-workflow",
    "public-checkout-and-support-owner",
}


def canonical_digest(value: object) -> str:
    return hashlib.sha256(json.dumps(
        value, ensure_ascii=False, sort_keys=True, separators=(",", ":")
    ).encode("utf-8")).hexdigest()


def write_json(path: Path, value: object) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(
        json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


class RequirementReviewServiceEvidenceTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-service-evidence-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.identity = {
            "id": "custom-request-666",
            "currency": "CNY",
            "priceMinor": 66600,
            "serviceModel": "one-time-feasibility-review",
            "saleChannel": "separate-service-contract",
            "runtimeGrant": None,
            "publicCheckoutUrl": "https://service.superconnect.cn/requirement-review",
            "publicSupportUrl": "https://service.superconnect.cn/support",
        }
        self.identity_digest = canonical_digest(self.identity)
        self.dossier = {
            "contract": CONTRACT,
            "identity": copy.deepcopy(self.identity),
            "receipts": [self.receipt(kind) for kind in sorted(CATEGORIES)],
        }
        self.path = self.root / "service.json"
        self.save()

    @staticmethod
    def attestation(receipt: dict) -> dict:
        producer = receipt["producer"]
        return {
            "contract": "superconnect.requirement-review-service-attestation.v1",
            "attestationId": producer["attestationId"],
            "authority": {
                key: value for key, value in producer.items()
                if key != "attestationSha256"
            },
            "identitySha256": receipt["identitySha256"],
            "kind": receipt["kind"],
            "observedAtUtc": receipt["observedAtUtc"],
            "result": copy.deepcopy(receipt["result"]),
        }

    def receipt(self, kind: str) -> dict:
        if kind == "public-checkout-and-support-owner":
            producer = {
                "type": "independent-collector",
                "name": "fixture-https-collector",
                "version": "1.0",
                "attestationId": "attest-" + kind,
                "attestationSha256": "0" * 64,
            }
        else:
            producer = {
                "type": "independent-reviewer",
                "name": "Fixture Reviewer",
                "organization": "Fixture Audit",
                "attestationId": "attest-" + kind,
                "attestationSha256": "0" * 64,
            }
        receipt = {
            "contract": "superconnect.requirement-review-service-evidence-receipt.v1",
            "kind": kind,
            "identitySha256": self.identity_digest,
            "observedAtUtc": "2026-08-28T00:00:00Z",
            "producer": producer,
            "rawLogs": [{"role": kind, "path": "raw/" + kind + ".json", "sha256": "0" * 64}],
            "result": {"status": "PASS", "code": kind + "-verified"},
        }
        raw = self.root / receipt["rawLogs"][0]["path"]
        write_json(raw, self.attestation(receipt))
        raw_digest = digest(raw)
        producer["attestationSha256"] = raw_digest
        receipt["rawLogs"][0]["sha256"] = raw_digest
        return receipt

    def refresh(self, receipt: dict) -> None:
        raw = self.root / receipt["rawLogs"][0]["path"]
        write_json(raw, self.attestation(receipt))
        raw_digest = digest(raw)
        receipt["producer"]["attestationSha256"] = raw_digest
        receipt["rawLogs"][0]["sha256"] = raw_digest

    def save(self) -> None:
        write_json(self.path, self.dossier)

    def validate(self) -> None:
        self.save()
        validate_service_dossier(
            self.path.name, self.root, self.identity, CATEGORIES
        )

    def assert_rejected(self, code: str) -> None:
        with self.assertRaises(ServiceEvidenceError) as raised:
            self.validate()
        self.assertIn(code, raised.exception.code)

    def test_valid_typed_service_dossier(self) -> None:
        self.validate()

    def test_runtime_grant_periodic_model_and_nearby_price_reject(self) -> None:
        for field, value in (
            ("runtimeGrant", "all-device"),
            ("serviceModel", "monthly-subscription"),
            ("priceMinor", 66599),
        ):
            with self.subTest(field=field):
                original = copy.deepcopy(self.dossier)
                original_identity = copy.deepcopy(self.identity)
                self.identity[field] = value
                self.dossier["identity"][field] = value
                self.assert_rejected("service-identity")
                self.identity = original_identity
                self.dossier = original

    def test_http_credentials_fragment_and_wrong_host_fail_closed(self) -> None:
        for value in (
            "http://service.superconnect.cn/requirement-review",
            "https://user:pass@service.superconnect.cn/requirement-review",
            "https://service.superconnect.cn/requirement-review#token",
            "https://127.0.0.1/requirement-review",
            "https://service.superconnect.cn:99999/requirement-review",
            "https://service.superconnect.cn:abc/requirement-review",
        ):
            with self.subTest(value=value):
                original = copy.deepcopy(self.dossier)
                original_identity = copy.deepcopy(self.identity)
                self.identity["publicCheckoutUrl"] = value
                self.dossier["identity"]["publicCheckoutUrl"] = value
                self.assert_rejected("public-url")
                self.identity = original_identity
                self.dossier = original

    def test_missing_duplicate_unsorted_and_identity_hash_drift_reject(self) -> None:
        original = copy.deepcopy(self.dossier["receipts"])
        self.dossier["receipts"].pop()
        self.assert_rejected("category-set")
        self.dossier["receipts"] = copy.deepcopy(original)
        self.dossier["receipts"][1]["kind"] = self.dossier["receipts"][0]["kind"]
        self.assert_rejected("duplicate-category")
        self.dossier["receipts"] = list(reversed(original))
        self.assert_rejected("category-order")
        self.dossier["receipts"] = copy.deepcopy(original)
        self.dossier["receipts"][0]["identitySha256"] = "f" * 64
        self.refresh(self.dossier["receipts"][0])
        self.assert_rejected("identity-binding")

    def test_policy_receipts_require_human_owner_review(self) -> None:
        receipt = next(
            item for item in self.dossier["receipts"]
            if item["kind"] == "owner-approved-service-terms"
        )
        receipt["producer"] = {
            "type": "independent-collector",
            "name": "self-reporter",
            "version": "1.0",
            "attestationId": "self-report",
            "attestationSha256": "0" * 64,
        }
        self.refresh(receipt)
        self.assert_rejected("authority")

    def test_changed_raw_log_symlink_and_parent_escape_reject(self) -> None:
        receipt = self.dossier["receipts"][0]
        raw = self.root / receipt["rawLogs"][0]["path"]
        raw.write_bytes(raw.read_bytes() + b"changed")
        self.assert_rejected("content")

        self.dossier = {
            "contract": CONTRACT,
            "identity": copy.deepcopy(self.identity),
            "receipts": [self.receipt(kind) for kind in sorted(CATEGORIES)],
        }
        receipt = self.dossier["receipts"][0]
        receipt["rawLogs"][0]["path"] = "../outside.json"
        self.assert_rejected("path")

    def test_schema_forbids_runtime_grant_and_periodic_service(self) -> None:
        schema = json.loads((
            ROOT / "qa/contracts/requirement-review-service-evidence-v1.schema.json"
        ).read_text(encoding="utf-8"))
        identity = schema["$defs"]["identity"]["properties"]
        self.assertEqual(66600, identity["priceMinor"]["const"])
        self.assertEqual("one-time-feasibility-review", identity["serviceModel"]["const"])
        self.assertEqual({"type": "null"}, identity["runtimeGrant"])

    def test_storefront_policy_uses_separate_typed_service_readiness(self) -> None:
        service = {
            **copy.deepcopy(self.identity),
            "evidenceDossier": self.path.name,
            "submissionReady": True,
            "pendingEvidence": [],
        }
        self.assertTrue(validate_requirement_service_policy(
            service, self.root, CATEGORIES
        ))
        service["submissionReady"] = False
        with self.assertRaises(StorefrontReadinessError) as raised:
            validate_requirement_service_policy(service, self.root, CATEGORIES)
        self.assertEqual("service-readiness", raised.exception.code)


if __name__ == "__main__":
    unittest.main()
