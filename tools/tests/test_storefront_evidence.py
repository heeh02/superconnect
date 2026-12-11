#!/usr/bin/env python3
"""Fail-closed tests for typed paid-store evidence dossiers."""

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

from storefront_evidence import (  # noqa: E402
    BOUND_RELEASE_CATEGORIES,
    StorefrontEvidenceError,
    validate_dossier,
)
from release_core_abi import expected_core_abis  # noqa: E402
from release_manifest_v3 import create_manifest  # noqa: E402


def write_json(path: Path, value: object) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


class EvidenceFixture:
    required = {
        "merchant-agreement",
        "paid-test-purchase",
        "paid-test-restore",
        "paid-test-refund",
        "paid-test-revoke",
        "paid-test-install",
        "paid-test-upgrade",
    }

    def __init__(self, root: Path, grant: str = "supporter") -> None:
        self.root = root
        self.source_sha = "2" * 40
        self.signer = "b" * 64
        self.mac_signer = "a" * 64
        commercial = {
            "supporter": {
                "offerId": "supporter-6",
                "priceMinor": 2800,
                "priceObservationSha256": "b" * 64,
                "productId": "com.superconnect.commercial.supporter6.v1",
            },
            "all-device": {
                "offerId": "all-device-66",
                "priceMinor": 6800,
                "priceObservationSha256": "c" * 64,
                "productId": "com.superconnect.commercial.all-device66.v1",
            },
        }.get(grant)
        if commercial is None:
            raise ValueError("unsupported fixture grant")
        self.required = set(type(self).required)
        if grant == "all-device":
            self.required.add("all-device-direction-evidence")
        self.identity = {
            "id": "appgallery-harmony-" + grant,
            "platform": "harmonyos",
            "packageIdentity": {
                "packageId": "com.superconnect.pad",
                "publisherId": None,
                "storeProductId": None,
            },
            "listingId": "harmony-paid-cn",
            "storefront": "appgallery",
            "contractId": "SC-COMMERCIAL-OFFERINGS-v1",
            "offerId": commercial["offerId"],
            "grant": grant,
            "salesModel": "one-time-digital-grant",
            "currency": "CNY",
            "priceMinor": commercial["priceMinor"],
            "priceObservationSha256": commercial["priceObservationSha256"],
            "productId": commercial["productId"],
        }
        self.artifacts = root / "release" / "artifacts"
        self.artifacts.mkdir(parents=True)
        self.target = self.artifacts / "harmony.hap"
        self.mac = self.artifacts / "mac.app.zip"
        self.target.write_bytes(b"signed harmony artifact\n")
        self.mac.write_bytes(b"signed mac companion\n")
        self.inspections = root / "release" / "inspections"
        self.inspections.mkdir()
        for name in ("harmony-standard", "mac-standard"):
            (self.inspections / (name + ".json")).write_text(
                name + " inspection\n", encoding="utf-8"
            )
        self.authority = json.loads(
            (ROOT / "architecture/commercial-offerings-v1.json").read_text(encoding="utf-8")
        )
        for product in self.authority["plannedStoreProducts"]:
            product["pricePointStatus"] = "VERIFIED"
            product["supporterPriceObservationSha256"] = "b" * 64
            product["allDevicePriceObservationSha256"] = "c" * 64
        self.manifest_path = root / "release" / "release-manifest-v3.json"
        draft = {
            "release": {
                "id": "fixture-standard-1",
                "gitSha": self.source_sha,
                "dirty": False,
                "createdAtUtc": "2026-08-24T00:00:00Z",
                "version": "1.0.0",
                "build": "1",
            },
            "commercial": {
                "contractId": "SC-COMMERCIAL-OFFERINGS-v1",
                "edition": "standard",
                "storefront": "appgallery",
                "platform": "harmonyos",
                "offerId": self.identity["offerId"],
                "grant": self.identity["grant"],
                "salesModel": "one-time-digital-grant",
                "currency": "CNY",
                "priceMinor": self.identity["priceMinor"],
                "priceObservationSha256": self.identity["priceObservationSha256"],
                "productId": self.identity["productId"],
                "listingId": self.identity["listingId"],
            },
            "compatibility": {
                "companionCompatibilityId": "sc-core1-frame1-auth1-record1-cap1",
                "coreAbi": 1,
                "secureConnection": "SC-SECURE-CONNECTION-v1",
                "protocol": {
                    "frame": 1,
                    "auth": "SC-AUTH-v1",
                    "record": "SC-RECORD-v1",
                    "capability": 1,
                },
            },
            "artifacts": [
                self.artifact(
                    "harmony-standard", "artifacts/harmony.hap", "harmonyos",
                    "com.superconnect.pad", digest(self.target), self.signer, ["receiver"],
                ),
                self.artifact(
                    "mac-standard", "artifacts/mac.app.zip", "macos",
                    "com.superconnect.mac", digest(self.mac), self.mac_signer, ["sender"],
                ),
            ],
        }
        draft_path = root / "release" / "draft-v3.json"
        write_json(draft_path, draft)
        self.manifest = create_manifest(draft_path, self.manifest_path, self.authority)
        self.release_sha = digest(self.manifest_path)
        self.dossier = self.make_dossier()
        self.dossier_path = root / "dossier.json"
        self.save()

    def artifact(
        self,
        name: str,
        path: str,
        platform: str,
        bundle: str,
        sha256: str,
        signer: str,
        roles: list[str],
    ) -> dict:
        marker = {"harmonyos": "harmony", "macos": "mac"}[platform]
        scheme = {"harmonyos": "harmony-profile", "macos": "codesign"}[platform]
        receipt = self.inspections / (name + ".json")
        return {
            "name": name,
            "file": path,
            "kind": "file",
            "sha256": sha256,
            "platform": platform,
            "roles": roles,
            "edition": "standard",
            "bundleId": bundle,
            "version": "1.0.0",
            "build": "1",
            "releaseBuild": "1",
            "capabilities": ["authenticated-records", "tcp"],
            "productMarkers": [f"sc_{marker}_standard_composition_v1"],
            "coreAbis": [
                {"target": target, "variant": "full", "identity": identity}
                for target, identity in expected_core_abis(platform).items()
            ],
            "signing": {
                "scheme": scheme,
                "certificateSha256": signer,
                "inspectionReceipt": "inspections/" + name + ".json",
                "inspectionReceiptSha256": digest(receipt),
                "verified": True,
            },
        }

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
                    "releaseManifestSha256", "artifactSha256", "signerSha256", "version",
                    "build", "observedAtUtc", "transaction", "result",
                )
            },
        }

    def refresh_attestation(self, kind: str) -> None:
        receipt = self.receipt(kind)
        raw = self.root / receipt["rawLogs"][0]["path"]
        write_json(raw, self.attestation(receipt))
        updated = digest(raw)
        receipt["rawLogs"][0]["sha256"] = updated
        receipt["producer"]["attestationSha256"] = updated

    def make_receipt(self, kind: str) -> dict:
        if kind == "release-manifest-v3":
            raw_path = "release/release-manifest-v3.json"
        else:
            raw_path = f"raw/{kind}.json"
        operation = {
            "paid-test-purchase": "purchase",
            "paid-test-restore": "restore",
            "paid-test-refund": "refund",
            "paid-test-revoke": "revoke",
            "paid-test-install": "install",
            "paid-test-upgrade": "upgrade",
        }.get(kind)
        transaction = None
        if operation is not None:
            transaction = {
                "id": f"tx-{operation}",
                "operation": operation,
                "startedAtUtc": "2026-08-24T00:00:00Z",
                "completedAtUtc": "2026-08-24T00:01:00Z",
            }
        producer_type = "independent-reviewer"
        producer = {
            "type": producer_type,
            "name": "Fixture Reviewer",
            "organization": "Fixture Audit",
            "attestationId": f"attest-{kind}",
            "attestationSha256": "0" * 64,
        }
        if kind == "release-manifest-v3":
            producer_type = "release-tool"
        elif kind == "store-returned-artifact" or operation is not None:
            producer_type = "store-api"
        if producer_type != "independent-reviewer":
            producer = {
                "type": producer_type,
                "name": (
                    "superconnect-release-manifest-v3"
                    if producer_type == "release-tool" else "fixture-authority"
                ),
                "version": "3" if producer_type == "release-tool" else "1.0",
                "attestationId": f"attest-{kind}",
                "attestationSha256": "0" * 64,
            }
        if kind == "release-manifest-v3":
            producer["attestationId"] = "release-manifest-" + self.release_sha
        result_code = {
            "release-manifest-v3": "release-manifest-validated",
            "store-returned-artifact": "store-returned-artifact-matched",
            "paid-test-purchase": "paid-purchase-succeeded",
            "paid-test-restore": "paid-restore-succeeded",
            "paid-test-refund": "paid-refund-succeeded",
            "paid-test-revoke": "paid-revoke-succeeded",
            "paid-test-install": "paid-install-succeeded",
            "paid-test-upgrade": "paid-upgrade-succeeded",
        }.get(kind, f"{kind}-verified")
        receipt = {
            "contract": "superconnect.storefront-evidence-receipt.v3",
            "kind": kind,
            "platform": "harmonyos",
            "listingId": self.identity["listingId"],
            "packageIdentity": copy.deepcopy(self.identity["packageIdentity"]),
            "sourceSha": self.source_sha,
            "releaseManifestSha256": self.release_sha,
            "artifactSha256": digest(self.target),
            "signerSha256": self.signer,
            "version": "1.0.0",
            "build": "1",
            "observedAtUtc": "2026-08-24T00:02:00Z",
            "producer": producer,
            "rawLogs": [{"role": kind, "path": raw_path, "sha256": "0" * 64}],
            "transaction": transaction,
            "result": {"status": "PASS", "code": result_code},
        }
        if kind != "release-manifest-v3":
            write_json(self.root / raw_path, self.attestation(receipt))
        raw_sha256 = digest(self.root / raw_path)
        producer["attestationSha256"] = raw_sha256
        receipt["rawLogs"][0]["sha256"] = raw_sha256
        return receipt

    def make_dossier(self) -> dict:
        kinds = self.required | BOUND_RELEASE_CATEGORIES
        return {
            "contract": "superconnect.storefront-evidence.v3",
            "identity": copy.deepcopy(self.identity),
            "receipts": [self.make_receipt(kind) for kind in sorted(kinds)],
        }

    def save(self) -> None:
        write_json(self.dossier_path, self.dossier)

    def receipt(self, kind: str) -> dict:
        return next(item for item in self.dossier["receipts"] if item["kind"] == kind)

class StorefrontEvidenceV3Tests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-store-evidence-v3-")
        self.addCleanup(self.temporary.cleanup)
        self.fixture = EvidenceFixture(Path(self.temporary.name))

    def validate(self):
        self.fixture.save()
        return validate_dossier(
            self.fixture.dossier_path.name,
            self.fixture.root,
            self.fixture.identity,
            self.fixture.required,
            expected_storefront="appgallery",
            commercial_authority=self.fixture.authority,
        )

    def assert_rejected(self, code: str) -> None:
        with self.assertRaises(StorefrontEvidenceError) as raised:
            self.validate()
        self.assertIn(code, raised.exception.code)

    def set_all(self, field: str, value: object) -> None:
        for receipt in self.fixture.dossier["receipts"]:
            receipt[field] = copy.deepcopy(value)

    def test_typed_dossier_binds_manifest_target_and_mac_companion(self) -> None:
        binding = self.validate()
        self.assertEqual(digest(self.fixture.target), binding.target.artifact_sha256)
        self.assertEqual(digest(self.fixture.mac), binding.mac_companion.artifact_sha256)
        self.assertEqual(self.fixture.mac_signer, binding.mac_companion.signer_sha256)

    def test_v2_file_refs_and_nonempty_garbage_json_are_not_evidence(self) -> None:
        self.fixture.dossier = {
            "contract": "superconnect.storefront-evidence.v2",
            "identity": self.fixture.identity,
            "evidence": {"merchant-agreement": {"path": "raw/garbage.json", "sha256": "0" * 64}},
        }
        write_json(self.fixture.root / "raw/garbage.json", {"anything": "nonempty"})
        self.assert_rejected("dossier-fields")

    def test_wrong_kind_platform_listing_package_and_binding_fail_closed(self) -> None:
        mutations = {
            "kind": lambda: self.fixture.dossier["receipts"][0].update(kind="invented-proof"),
            "platform": lambda: self.set_all("platform", "android"),
            "listing": lambda: self.set_all("listingId", "other-listing"),
            "package": lambda: self.set_all("packageIdentity", {
                "packageId": "other.package", "publisherId": None, "storeProductId": None,
            }),
            "source": lambda: self.set_all("sourceSha", "3" * 40),
            "artifact": lambda: self.set_all("artifactSha256", "c" * 64),
            "signer": lambda: self.set_all("signerSha256", "d" * 64),
        }
        expected = {
            "kind": "category-set",
            "platform": "platform",
            "listing": "listing",
            "package": "package",
            "source": "manifest",
            "artifact": "manifest",
            "signer": "manifest",
        }
        for name, mutate in mutations.items():
            with self.subTest(name=name):
                original = copy.deepcopy(self.fixture.dossier)
                try:
                    mutate()
                    if name in {"source", "artifact", "signer"}:
                        for category in (
                            set(item["kind"] for item in self.fixture.dossier["receipts"])
                            - {"release-manifest-v3"}
                        ):
                            self.fixture.refresh_attestation(category)
                    self.assert_rejected(expected[name])
                finally:
                    self.fixture.dossier = original

    def test_duplicate_missing_and_combined_transaction_categories_are_rejected(self) -> None:
        original = copy.deepcopy(self.fixture.dossier)
        self.fixture.dossier["receipts"][1]["kind"] = self.fixture.dossier["receipts"][0]["kind"]
        self.assert_rejected("duplicate-category")
        self.fixture.dossier = copy.deepcopy(original)
        self.fixture.dossier["receipts"].pop()
        self.assert_rejected("category-set")
        self.fixture.dossier = copy.deepcopy(original)
        purchase = self.fixture.receipt("paid-test-purchase")
        purchase["kind"] = "paid-test-purchase-install-upgrade"
        self.assert_rejected("category-set")

    def test_transaction_operation_and_ids_are_separate(self) -> None:
        install = self.fixture.receipt("paid-test-install")
        install["transaction"]["operation"] = "purchase"
        self.fixture.refresh_attestation("paid-test-install")
        self.assert_rejected("transaction-operation")
        self.fixture.dossier = self.fixture.make_dossier()
        shared = "tx-shared"
        for kind in (
            "paid-test-purchase", "paid-test-restore", "paid-test-refund",
            "paid-test-revoke", "paid-test-install", "paid-test-upgrade",
        ):
            self.fixture.receipt(kind)["transaction"]["id"] = shared
            self.fixture.refresh_attestation(kind)
        self.assert_rejected("transaction-duplicate")

    def test_changed_bytes_symlink_escape_and_duplicate_json_key_are_rejected(self) -> None:
        merchant = self.fixture.receipt("merchant-agreement")["rawLogs"][0]
        (self.fixture.root / merchant["path"]).write_bytes(b"changed")
        self.assert_rejected("content")

        self.fixture = EvidenceFixture(self.fixture.root / "symlink-case")
        merchant = self.fixture.receipt("merchant-agreement")["rawLogs"][0]
        original = self.fixture.root / merchant["path"]
        target = self.fixture.root / "outside.json"
        target.write_bytes(original.read_bytes())
        original.unlink()
        original.symlink_to(target)
        self.assert_rejected("symlink")

        self.fixture = EvidenceFixture(self.fixture.root / "escape-case")
        merchant = self.fixture.receipt("merchant-agreement")["rawLogs"][0]
        merchant["path"] = "../outside.json"
        self.assert_rejected("path")

        self.fixture = EvidenceFixture(self.fixture.root / "duplicate-case")
        body = self.fixture.dossier_path.read_text(encoding="utf-8")
        self.fixture.dossier_path.write_text(body.replace(
            '"contract": "superconnect.storefront-evidence.v3",',
            '"contract": "superconnect.storefront-evidence.v3",\n  "contract": "duplicate",',
            1,
        ), encoding="utf-8")
        with self.assertRaises(StorefrontEvidenceError) as raised:
            validate_dossier(
                self.fixture.dossier_path.name, self.fixture.root,
                self.fixture.identity, self.fixture.required, expected_storefront="appgallery",
                commercial_authority=self.fixture.authority,
            )
        self.assertIn("duplicate-json-key", raised.exception.code)

    def test_attestation_reviewer_identity_and_result_code_are_bound(self) -> None:
        merchant = self.fixture.receipt("merchant-agreement")
        merchant["producer"]["attestationSha256"] = "f" * 64
        self.assert_rejected("attestation-binding")

        self.fixture.dossier = self.fixture.make_dossier()
        del self.fixture.receipt("merchant-agreement")["producer"]["organization"]
        self.assert_rejected("producer-fields")

        self.fixture.dossier = self.fixture.make_dossier()
        self.fixture.receipt("merchant-agreement")["producer"]["name"] = "Different Reviewer"
        self.assert_rejected("attestation-content-binding")

        self.fixture.dossier = self.fixture.make_dossier()
        self.fixture.receipt("release-manifest-v3")["producer"]["attestationId"] = "other"
        self.assert_rejected("release-attestation-id")

        self.fixture.dossier = self.fixture.make_dossier()
        merchant = self.fixture.receipt("merchant-agreement")
        merchant["result"]["code"] = "looks-good"
        self.fixture.refresh_attestation("merchant-agreement")
        self.assert_rejected("result-code")

if __name__ == "__main__":
    unittest.main()
