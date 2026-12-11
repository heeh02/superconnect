#!/usr/bin/env python3

import hashlib
import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

SPEC = importlib.util.spec_from_file_location(
    "check_production_launch_inputs", ROOT / "tools/check-production-launch-inputs.py"
)
if SPEC is None or SPEC.loader is None:
    raise RuntimeError("production launch checker import failed")
CHECKER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CHECKER)


class ProductionLaunchInputsTests(unittest.TestCase):
    CURRENT_EVIDENCE = (
        "release/provider-evidence/direct-license-service-production-v1.json",
        "release/provider-evidence/paddle-live-domain-submissions-v1.json",
        "release/provider-evidence/resend-production-v1.json",
    )

    def current_evidence_fixture(self):
        temporary = tempfile.TemporaryDirectory(prefix="sc-production-boundary-")
        root = Path(temporary.name)
        for relative in self.CURRENT_EVIDENCE:
            target = root / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes((ROOT / relative).read_bytes())
        patches = (
            mock.patch.object(CHECKER, "ROOT", root),
            mock.patch.object(
                CHECKER, "PADDLE_DOMAIN_EVIDENCE",
                root / "release/provider-evidence/paddle-live-domain-submissions-v1.json",
            ),
        )
        return temporary, patches

    def test_current_boundary_validators_reject_provider_overclaims(self) -> None:
        validators = (
            CHECKER.validate_direct_service_evidence,
            CHECKER.validate_paddle_domain_evidence,
            CHECKER.validate_resend_evidence,
        )
        temporary, patches = self.current_evidence_fixture()
        with temporary, patches[0], patches[1]:
            for validator in validators:
                validator()

        cases = (
            (
                self.CURRENT_EVIDENCE[0], CHECKER.validate_direct_service_evidence,
                lambda value: value["service"].update(lockedBootstrap=False),
                "direct-service-evidence",
            ),
            (
                self.CURRENT_EVIDENCE[0], CHECKER.validate_direct_service_evidence,
                lambda value: value["paddle"]["supporter"].update(unitPriceMinor=600),
                "direct-service-evidence",
            ),
            (
                self.CURRENT_EVIDENCE[0], CHECKER.validate_direct_service_evidence,
                lambda value: value["service"]["configuredOffers"][0].update(priceMinor=600),
                "direct-service-evidence",
            ),
            (
                self.CURRENT_EVIDENCE[0], CHECKER.validate_direct_service_evidence,
                lambda value: value["paddle"]["clientToken"].update(
                    localFileStatus="PRESENT"
                ),
                "direct-service-evidence",
            ),
            (
                self.CURRENT_EVIDENCE[1], CHECKER.validate_paddle_domain_evidence,
                lambda value: value["domains"][0].update(reviewStatus="approved"),
                "paddle-domain-evidence",
            ),
            (
                self.CURRENT_EVIDENCE[1], CHECKER.validate_paddle_domain_evidence,
                lambda value: value.update(
                    defaultPaymentLinkStatus="SAVED_CLOSED_PAGE",
                    defaultPaymentLink="https://commercial.geminihe.org/v1/checkout/paddle",
                ),
                "paddle-domain-evidence",
            ),
            (
                self.CURRENT_EVIDENCE[2], CHECKER.validate_resend_evidence,
                lambda value: value["delivery"].update(
                    postMigrationProductionMailbox="DELIVERED"
                ),
                "resend-evidence",
            ),
        )
        for relative, validator, mutate, code in cases:
            with self.subTest(relative=relative, rejection=code):
                temporary, patches = self.current_evidence_fixture()
                with temporary, patches[0], patches[1]:
                    path = Path(temporary.name) / relative
                    value = json.loads(path.read_text(encoding="utf-8"))
                    mutate(value)
                    path.write_text(
                        json.dumps(value, ensure_ascii=True, sort_keys=True),
                        encoding="utf-8",
                    )
                    with self.assertRaisesRegex(SystemExit, code):
                        validator()

    def test_current_boundary_does_not_relabel_historical_launch_inputs(self) -> None:
        authority = json.loads(
            (ROOT / "release/production-launch-inputs-v1.json").read_text()
        )
        statuses = {item["id"]: item["status"] for item in authority["inputs"]}
        self.assertEqual("MISSING", statuses["paddle-public-client-token"])

        direct = json.loads(
            (ROOT / "release/provider-evidence/direct-license-service-production-v1.json").read_text()
        )
        self.assertEqual("https://commercial.geminihe.org", direct["service"]["origin"])
        self.assertTrue(direct["service"]["lockedBootstrap"])
        self.assertFalse(direct["service"]["paddleConfigured"])
        self.assertEqual(0, direct["service"]["activeCatalogCount"])
        self.assertEqual(
            "8c2d158ddfac3c857c44491b7d3d24bb40a8d69e89c877e198a28c4d7a8bec3f",
            direct["service"]["configurationSha256"],
        )
        self.assertEqual(
            [2800, 6800],
            [item["priceMinor"] for item in direct["service"]["configuredOffers"]],
        )
        self.assertEqual(2800, direct["paddle"]["supporter"]["unitPriceMinor"])
        self.assertEqual(6800, direct["paddle"]["allDevice"]["unitPriceMinor"])
        self.assertEqual("ACTIVE", direct["paddle"]["clientToken"]["dashboardStatus"])
        self.assertEqual("ABSENT", direct["paddle"]["clientToken"]["localFileStatus"])
        self.assertEqual("PRODUCTION_HOLD", direct["acceptanceStatus"])

        domains = json.loads(
            (ROOT / "release/provider-evidence/paddle-live-domain-submissions-v1.json").read_text()
        )
        self.assertIn(
            "commercial.geminihe.org", [item["domain"] for item in domains["domains"]]
        )
        self.assertEqual("EMPTY", domains["defaultPaymentLinkStatus"])
        self.assertIsNone(domains["defaultPaymentLink"])

        resend = json.loads(
            (ROOT / "release/provider-evidence/resend-production-v1.json").read_text()
        )
        self.assertEqual("sending_access", resend["apiKey"]["permission"])
        self.assertEqual(
            "58b98c67547615b390f02207bec1da4b999e3f5691383ef4d566be41fcf69ba5", hashlib.sha256(resend["apiKey"]["id"].encode()).hexdigest()
        )
        self.assertTrue(resend["apiKey"]["productionAndSandboxBytesEqual"])
        self.assertEqual("NOT_EXECUTED", resend["delivery"]["postMigrationProductionMailbox"])
        self.assertEqual("PRODUCTION_HOLD", resend["acceptanceStatus"])

    def test_authority_contains_no_secret_material_and_verified_resend_evidence(self) -> None:
        raw = (ROOT / "release/production-launch-inputs-v1.json").read_text()
        value = json.loads(raw)
        verified = {item["id"] for item in value["inputs"] if item["status"] == "VERIFIED"}
        self.assertEqual({
            "public-legal-base-url", "public-license-origin", "paddle-supporter-price-id",
            "paddle-all-device-price-id", "paddle-api-key",
            "resend-api-key", "responsive-support-email", "email-activation-key", "license-signing-key",
            "tls-certificate-chain", "tls-private-key",
            "android-release-signing",
        }, verified)
        self.assertEqual(6, sum(item["status"] == "MISSING" for item in value["inputs"]))
        client_token = next(
            item for item in value["inputs"] if item["id"] == "paddle-public-client-token"
        )
        self.assertEqual("MISSING", client_token["status"])
        notification = next(item for item in value["inputs"] if item["id"] == "paddle-notification-secret")
        self.assertEqual("secret:paddle-notification-secret", notification["target"])
        evidence = json.loads(
            (ROOT / "release/provider-evidence/resend-production-v1.json").read_text()
        )
        self.assertEqual("SC-RESEND-PRODUCTION-EVIDENCE-SUMMARY-v1", evidence["contract"])
        self.assertEqual("PRODUCTION_HOLD", evidence["acceptanceStatus"])
        self.assertEqual("sending_access", evidence["apiKey"]["permission"])
        self.assertEqual(
            "NOT_EXECUTED", evidence["delivery"]["postMigrationProductionMailbox"]
        )
        raw += json.dumps(evidence, sort_keys=True)
        direct = json.loads(
            (ROOT / "release/provider-evidence/direct-license-service-production-v1.json").read_text()
        )
        self.assertEqual("PRODUCTION_HOLD", direct["acceptanceStatus"])
        self.assertEqual(2800, direct["paddle"]["supporter"]["unitPriceMinor"])
        self.assertEqual(6800, direct["paddle"]["allDevice"]["unitPriceMinor"])
        self.assertEqual("pending", direct["paddle"]["domainReviewStatus"])
        self.assertEqual("ACTIVE", direct["paddle"]["clientToken"]["dashboardStatus"])
        self.assertEqual("ABSENT", direct["paddle"]["clientToken"]["localFileStatus"])
        self.assertEqual(200, direct["service"]["rootStatus"])
        self.assertEqual(200, direct["service"]["checkoutStatus"])
        self.assertEqual(204, direct["service"]["healthzStatus"])
        self.assertTrue(direct["service"]["lockedBootstrap"])
        self.assertFalse(direct["service"]["paddleConfigured"])
        self.assertEqual("PASS_CURRENT_PUBLIC_READBACK", direct["service"]["legalLinksStatus"])
        self.assertEqual(direct["sourceSha"], direct["service"]["binarySourceSha"])
        self.assertEqual(8, len(direct["secretInputs"]))
        raw += json.dumps(direct, sort_keys=True)
        support = json.loads(
            (ROOT / "release/provider-evidence/cloudflare-support-routing-v1.json").read_text()
        )
        self.assertEqual("support@superconnect.geminihe.org", support["publicSupportAddress"])
        self.assertFalse(support["destination"]["addressRecorded"])
        raw += json.dumps(support, sort_keys=True)
        paddle_domains = json.loads(
            (ROOT / "release/provider-evidence/paddle-live-domain-submissions-v1.json").read_text()
        )
        self.assertEqual(
            [
                "commercial.geminihe.org", "superconnect.geminihe.org",
                "license-superconnect.geminihe.org",
            ],
            [item["domain"] for item in paddle_domains["domains"]],
        )
        self.assertTrue(all(item["reviewStatus"] == "pending" for item in paddle_domains["domains"]))
        self.assertEqual(
            "PRODUCTION_HOLD",
            paddle_domains["acceptanceStatus"],
        )
        self.assertEqual("EMPTY", paddle_domains["defaultPaymentLinkStatus"])
        self.assertIsNone(paddle_domains["defaultPaymentLink"])
        self.assertFalse(paddle_domains["authorityEvidence"]["secretValuesRecorded"])
        self.assertEqual(
            64, len(paddle_domains["authorityEvidence"]["readiness"]["sha256"])
        )
        self.assertEqual(
            64, len(paddle_domains["authorityEvidence"]["policySurface"]["sha256"])
        )
        raw += json.dumps(paddle_domains, sort_keys=True)
        email_session = json.loads(
            (ROOT / "release/provider-evidence/email-account-session-production-v1.json").read_text()
        )
        self.assertEqual("PASS_ACCOUNT_SESSION_ONLY", email_session["acceptanceStatus"])
        self.assertEqual(202, email_session["requestCode"]["status"])
        self.assertEqual(200, email_session["sessionExchange"]["status"])
        self.assertEqual(200, email_session["authenticatedChallenge"]["status"])
        self.assertFalse(email_session["delivery"]["emailAddressRecorded"])
        self.assertFalse(email_session["delivery"]["codeRecorded"])
        self.assertFalse(email_session["sessionExchange"]["sessionTokenRecorded"])
        raw += json.dumps(email_session, sort_keys=True)
        android = json.loads(
            (ROOT / "release/provider-evidence/android-signed-artifact-v1.json").read_text()
        )
        self.assertEqual("a2359a4f9fe51f67b9cc329a6c8c555ea8382821", android["sourceSha"])
        self.assertEqual("2026-09-04T05:52:52Z", android["observedAt"])
        self.assertEqual("LOCAL_EXECUTED", android["executionTrust"])
        self.assertEqual("approved-direct-apk", android["artifact"]["purchaseChannel"])
        self.assertEqual(
            "39dc496d9f9ad4edb9293c8a73f861d60acbc861ad1a11c0e4945a9377de7a95",
            android["artifact"]["sha256"],
        )
        self.assertEqual("appgallery-store", android["storeArtifact"]["purchaseChannel"])
        self.assertFalse(android["storeArtifact"]["directCheckoutCallbackPresent"])
        self.assertEqual(64, len(android["storeArtifact"]["privateReceiptSha256"]))
        self.assertEqual("NOT_EXECUTED", android["signing"]["offMachineBackupStatus"])
        self.assertEqual(
            "609658e2380398090367ebd501a4dbb7b43182c575741fcfaf25ac1a2cb77e8b",
            android["privateEvidence"]["receiptSha256"],
        )
        self.assertIn("physical-android-device", android["notExecuted"])
        self.assertFalse(android["signing"]["secretValueRecorded"])
        raw += json.dumps(android, sort_keys=True)
        for forbidden in ("BEGIN PRIVATE KEY", "pdl_", "live_", "sk_live_", "re_", "password"):
            self.assertNotIn(forbidden, raw)

    def test_checker_passes_current_mixed_input_contract(self) -> None:
        completed = subprocess.run(
            ["python3", str(ROOT / "tools/check-production-launch-inputs.py")],
            cwd=ROOT, capture_output=True, text=True, check=False,
        )
        self.assertEqual(0, completed.returncode, completed.stdout + completed.stderr)
        self.assertIn("12-verified:6-missing:production-hold:no-secrets", completed.stdout)


if __name__ == "__main__": unittest.main()
