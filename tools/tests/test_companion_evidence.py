#!/usr/bin/env python3
"""Failure-injection tests for typed Mac companion launch evidence."""

from __future__ import annotations

import copy
import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "tools"))

from storefront_evidence import (  # noqa: E402
    StorefrontEvidenceError,
    validate_artifact_dossier,
    validate_dossier,
)
from storefront_readiness import (  # noqa: E402
    StorefrontReadinessError,
    validate_companion_dossier,
)
from tools.tests.test_storefront_evidence import EvidenceFixture  # noqa: E402


CATEGORIES = {
    "developer-id-application-certificate",
    "notarytool-profile",
    "production-commercial-trust-anchor",
    "signed-grant-cache-and-restore",
    "signed-device-acceptance",
    "public-download-and-update-channel",
}
CONTRACT = "superconnect.mac-companion-evidence.v1"


def write_json(path: Path, value: object) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


class CompanionEvidenceTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-companion-evidence-")
        self.addCleanup(self.temporary.cleanup)
        root = Path(self.temporary.name)
        store = EvidenceFixture(root / "store")
        store_binding = validate_dossier(
            store.dossier_path.name,
            store.root,
            store.identity,
            store.required,
            expected_storefront="appgallery",
            commercial_authority=store.authority,
        )
        self.store_binding = store_binding
        self.binding = store_binding.mac_companion
        self.root = root / "companion"
        self.root.mkdir()
        self.identity = {
            "id": "developer-id-macos-companion",
            "platform": "macos",
            "packageIdentity": {
                "packageId": "com.superconnect.mac",
                "publisherId": None,
                "storeProductId": None,
            },
            "listingId": None,
            "salesModel": "licensed-companion",
        }
        self.dossier = {
            "contract": CONTRACT,
            "identity": copy.deepcopy(self.identity),
            "receipts": [self.receipt(kind) for kind in sorted(CATEGORIES)],
        }
        self.path = self.root / "companion.json"
        self.save()

    @staticmethod
    def attestation(receipt: dict) -> dict:
        producer = receipt["producer"]
        return {
            "contract": "superconnect.storefront-attestation.v1",
            "attestationId": producer["attestationId"],
            "authority": {
                key: value for key, value in producer.items()
                if key != "attestationSha256"
            },
            **{
                key: copy.deepcopy(receipt[key]) for key in (
                    "kind", "platform", "listingId", "packageIdentity", "sourceSha",
                    "releaseManifestSha256", "artifactSha256", "signerSha256",
                    "version", "build", "observedAtUtc", "transaction", "result",
                )
            },
        }

    def receipt(self, kind: str) -> dict:
        producer = {
            "type": "independent-reviewer",
            "name": "Fixture Reviewer",
            "organization": "Fixture Audit",
            "attestationId": "attest-" + kind,
            "attestationSha256": "0" * 64,
        }
        receipt = {
            "contract": "superconnect.storefront-evidence-receipt.v3",
            "kind": kind,
            "platform": "macos",
            "listingId": None,
            "packageIdentity": copy.deepcopy(self.identity["packageIdentity"]),
            "sourceSha": self.binding.source_sha,
            "releaseManifestSha256": self.binding.release_manifest_sha256,
            "artifactSha256": self.binding.artifact_sha256,
            "signerSha256": self.binding.signer_sha256,
            "version": self.binding.version,
            "build": self.binding.build,
            "observedAtUtc": "2026-08-28T00:00:00Z",
            "producer": producer,
            "rawLogs": [{"role": kind, "path": "raw/" + kind + ".json", "sha256": "0" * 64}],
            "transaction": None,
            "result": {"status": "PASS", "code": kind + "-verified"},
        }
        raw = self.root / receipt["rawLogs"][0]["path"]
        write_json(raw, self.attestation(receipt))
        raw_digest = digest(raw)
        producer["attestationSha256"] = raw_digest
        receipt["rawLogs"][0]["sha256"] = raw_digest
        return receipt

    def refresh_attestation(self, receipt: dict) -> None:
        raw = self.root / receipt["rawLogs"][0]["path"]
        write_json(raw, self.attestation(receipt))
        raw_digest = digest(raw)
        receipt["producer"]["attestationSha256"] = raw_digest
        receipt["rawLogs"][0]["sha256"] = raw_digest

    def save(self) -> None:
        write_json(self.path, self.dossier)

    def validate(self) -> None:
        self.save()
        validate_artifact_dossier(
            self.path.name,
            self.root,
            self.identity,
            self.binding,
            CATEGORIES,
            dossier_contract=CONTRACT,
        )

    def assert_rejected(self, code: str) -> None:
        with self.assertRaises(StorefrontEvidenceError) as raised:
            self.validate()
        self.assertIn(code, raised.exception.code)

    def test_valid_companion_dossier_binds_release_artifact(self) -> None:
        self.validate()

    def test_missing_duplicate_and_unsorted_categories_fail_closed(self) -> None:
        original = copy.deepcopy(self.dossier["receipts"])
        self.dossier["receipts"].pop()
        self.assert_rejected("category-set")
        self.dossier["receipts"] = copy.deepcopy(original)
        self.dossier["receipts"][1]["kind"] = self.dossier["receipts"][0]["kind"]
        self.assert_rejected("duplicate-category")
        self.dossier["receipts"] = list(reversed(original))
        self.assert_rejected("category-order")

    def test_identity_and_artifact_drift_fail_closed(self) -> None:
        self.dossier["identity"]["salesModel"] = "paid-download"
        self.assert_rejected("dossier-identity")
        self.dossier["identity"] = copy.deepcopy(self.identity)
        self.dossier["receipts"][0]["artifactSha256"] = "f" * 64
        self.refresh_attestation(self.dossier["receipts"][0])
        self.assert_rejected("receipt-binding")

    def test_changed_raw_attestation_fails_closed(self) -> None:
        raw = self.root / self.dossier["receipts"][0]["rawLogs"][0]["path"]
        raw.write_bytes(raw.read_bytes() + b"changed")
        self.assert_rejected("content")

    def test_schema_reuses_typed_storefront_receipts(self) -> None:
        schema = json.loads((
            ROOT / "qa/contracts/mac-companion-evidence-v1.schema.json"
        ).read_text(encoding="utf-8"))
        self.assertEqual(CONTRACT, schema["properties"]["contract"]["const"])
        self.assertEqual(
            "storefront-evidence-v3.schema.json#/$defs/receipt",
            schema["properties"]["receipts"]["items"]["$ref"],
        )

    def test_readiness_requires_one_validated_storefront_binding(self) -> None:
        companion = {
            "id": "developer-id-macos-companion",
            "platform": "macos",
            "packageId": "com.superconnect.mac",
            "salesModel": "licensed-companion",
        }
        validate_companion_dossier(
            companion, self.path.name, self.root, CATEGORIES, [self.store_binding]
        )
        with self.assertRaises(StorefrontReadinessError) as raised:
            validate_companion_dossier(
                companion, self.path.name, self.root, CATEGORIES, []
            )
        self.assertEqual("companion-storefront-binding", raised.exception.code)


if __name__ == "__main__":
    unittest.main()
