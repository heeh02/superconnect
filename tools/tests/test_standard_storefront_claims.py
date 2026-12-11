#!/usr/bin/env python3
"""Store-readiness tests that keep optional marketing claims separate from release evidence."""

from __future__ import annotations

import importlib.util
import hashlib
import json
import subprocess
import sys
import tempfile
import unittest
from email.message import Message
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
SPEC = importlib.util.spec_from_file_location(
    "check_standard_storefronts", ROOT / "tools/check-standard-storefronts.py"
)
assert SPEC is not None and SPEC.loader is not None
storefronts = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(storefronts)
from storefront_publication import _expected_files, validate as validate_publication, verify_remote


class StandardStorefrontClaimTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-storefront-claims-")
        self.addCleanup(self.temporary.cleanup)
        self.listing_path = Path(self.temporary.name) / "listing.json"

    def listing(self, claims: dict[str, bool], description: str = "安全投屏") -> dict:
        return {
            "name": "Superconnect",
            "subtitle": "安全投屏",
            "description": description,
            "keywords": "投屏,安全",
            "supportUrl": "https://example.com/support",
            "privacyPolicyUrl": "https://example.com/privacy",
            "accountDeletionUrl": "https://example.com/account/delete",
            "price": {
                "currency": "CNY",
                "acquisitionModel": "zero-capability-acquisition-shell",
                "oneTimeProducts": [
                    {"id": "supporter-6", "minorUnits": 2800},
                    {"id": "all-device-66", "minorUnits": 6800},
                ],
                "customRequestService": {
                    "id": "custom-request-666",
                    "minorUnits": 66600,
                    "inApp": False,
                },
            },
            "claims": claims,
        }

    def validate(self, document: dict, *, ready: bool = True) -> None:
        self.listing_path.write_text(
            json.dumps(document, ensure_ascii=False), encoding="utf-8"
        )
        with mock.patch.dict(
            storefronts.LISTING_PATHS, {"fixture": self.listing_path}, clear=False
        ):
            storefronts.validate_listing_copy("fixture", [], ready)

    def test_ready_listing_may_honestly_omit_ultra_low_latency_claim(self) -> None:
        self.validate(self.listing({
            "ultraLowLatency": False,
            "physicalDeviceValidated": True,
            "signedArchiveValidated": True,
            "allDeviceDirectionsValidated": False,
        }))

    def test_ready_listing_requires_device_and_signed_archive_evidence(self) -> None:
        for missing in ("physicalDeviceValidated", "signedArchiveValidated"):
            with self.subTest(missing=missing):
                claims = {
                    "ultraLowLatency": False,
                    "physicalDeviceValidated": True,
                    "signedArchiveValidated": True,
                    "allDeviceDirectionsValidated": False,
                }
                claims[missing] = False
                with self.assertRaisesRegex(SystemExit, "readiness-evidence"):
                    self.validate(self.listing(claims))

    def test_omitted_latency_claim_forbids_latency_marketing_copy(self) -> None:
        with self.assertRaisesRegex(SystemExit, "unsupported-latency-copy"):
            self.validate(self.listing({
                "ultraLowLatency": False,
                "physicalDeviceValidated": True,
                "signedArchiveValidated": True,
                "allDeviceDirectionsValidated": False,
            }, description="超低延迟安全投屏"))

    def test_rejects_periodic_interpretation_or_nearby_price(self) -> None:
        document = self.listing({
            "ultraLowLatency": False,
            "physicalDeviceValidated": True,
            "signedArchiveValidated": True,
            "allDeviceDirectionsValidated": False,
        })
        document["price"]["oneTimeProducts"][0]["minorUnits"] = 599
        with self.assertRaisesRegex(SystemExit, "price"):
            self.validate(document)

    def test_current_listing_rejects_historical_prices(self) -> None:
        for index, historical in ((0, 600), (1, 6600)):
            with self.subTest(index=index):
                document = self.listing({
                    "ultraLowLatency": False,
                    "physicalDeviceValidated": False,
                    "signedArchiveValidated": False,
                    "allDeviceDirectionsValidated": False,
                })
                document["price"]["oneTimeProducts"][index]["minorUnits"] = historical
                with self.assertRaisesRegex(SystemExit, "price"):
                    self.validate(document, ready=False)

    def test_current_policy_matches_authority_without_claiming_store_readiness(self) -> None:
        from storefront_readiness import StorefrontReadinessError, validate_commercial_contract
        policy = json.loads(storefronts.POLICY.read_text())
        authority = json.loads(storefronts.COMMERCIAL.read_text())
        validate_commercial_contract(policy["product"], authority)
        for index, historical in ((0, 600), (1, 6600)):
            policy["product"]["offers"][index]["priceMinor"] = historical
            with self.assertRaisesRegex(StorefrontReadinessError, "commercial-offer-drift"):
                validate_commercial_contract(policy["product"], authority)
            policy = json.loads(storefronts.POLICY.read_text())

    def test_current_pending_price_evidence_keeps_legacy_id_fields(self) -> None:
        policy = json.loads(storefronts.POLICY.read_text())
        authority = json.loads(storefronts.COMMERCIAL.read_text())
        planned = {
            product["platform"]: product for product in authority["plannedStoreProducts"]
        }
        for target in policy["storefronts"]:
            self.assertIn("exact-cny-28-and-cny-68-price-points", target["pendingEvidence"])
            self.assertNotIn("exact-cny-6-and-cny-66-price-points", target["pendingEvidence"])
            self.assertEqual({"supporter6", "allDevice66"}, set(target["productIds"]))
            self.assertIsNone(target["productIds"]["supporter6"])
            self.assertIsNone(target["productIds"]["allDevice66"])
            self.assertIsNone(target["listingId"])
            self.assertFalse(target["submissionReady"])
            product = planned[target["platform"]]
            self.assertEqual("UNVERIFIED", product["pricePointStatus"])
            self.assertIsNone(product["supporterPriceObservationSha256"])
            self.assertIsNone(product["allDevicePriceObservationSha256"])

    def test_store_and_separate_service_readiness_are_independent(self) -> None:
        # Isolate the Store/service readiness axes from the separately tested stale
        # historical publication dossier; the production CLI still enforces that hold.
        with mock.patch.object(storefronts, "validate_publication"):
            with self.assertRaisesRegex(SystemExit, "external-store-evidence-incomplete"):
                storefronts.validate(True, None)
            with self.assertRaisesRegex(SystemExit, "external-service-evidence-incomplete"):
                storefronts.validate(False, None, True)

    def test_publication_evidence_binds_live_pack_and_rejects_hash_drift(self) -> None:
        historical = json.loads((ROOT / "qa/storefronts/commercial-v2.json").read_text())[
            "publicPublication"
        ]
        with self.assertRaisesRegex(SystemExit, "public-publication:manifest"):
            validate_publication(historical, ROOT, storefronts.exact_keys, storefronts.reject)

        with tempfile.TemporaryDirectory(prefix="sc-publication-evidence-") as temporary:
            root = Path(temporary)
            authority, document = self.workers_evidence(root)
            validate_publication(authority, root, storefronts.exact_keys, storefronts.reject)
            evidence = root / authority["evidence"]
            document["files"][0]["sha256"] = "0" * 64
            evidence.write_text(json.dumps(document), encoding="utf-8")
            with self.assertRaisesRegex(SystemExit, "file-evidence"):
                validate_publication(authority, root, storefronts.exact_keys, storefronts.reject)

    def workers_evidence(self, root: Path) -> tuple[dict, dict]:
        from privacy_support_pack import generate_pack, manifest_sha256

        authority = json.loads((ROOT / "qa/storefronts/commercial-v2.json").read_text())[
            "publicPublication"
        ]
        evidence = root / authority["evidence"]
        evidence.parent.mkdir(parents=True)
        document = json.loads((ROOT / authority["evidence"]).read_text())
        document["contract"] = "superconnect.public-publication-evidence.v2"
        document["contentSourceSha"] = subprocess.check_output(
            ["git", "rev-parse", "HEAD"], cwd=ROOT, text=True
        ).strip()
        document.pop("tunnelId")
        headers = ROOT / (
            "release/submission/mac-harmony/privacy-support/hosting/"
            "cloudflare-workers/_headers"
        )
        document["hosting"] = {
            "deploymentUrl": "https://superconnect-site.905125650.workers.dev/",
            "headersSha256": hashlib.sha256(headers.read_bytes()).hexdigest(),
            "provider": "cloudflare-workers-static-assets",
            "serviceName": "superconnect-site",
        }
        pack = root / "current-pack"
        generate_pack(
            pack, document["baseUrl"], document["supportEmail"],
            document["licenseServiceOrigin"],
        )
        document["manifestSha256"] = manifest_sha256(pack)
        document["files"] = _expected_files(pack, document)
        authority["manifestSha256"] = document["manifestSha256"]
        evidence.write_text(json.dumps(document), encoding="utf-8")
        return authority, document

    def test_workers_publication_binds_service_url_and_header_authority(self) -> None:
        with tempfile.TemporaryDirectory(prefix="sc-workers-publication-") as temporary:
            root = Path(temporary)
            authority, document = self.workers_evidence(root)
            validate_publication(authority, root, storefronts.exact_keys, storefronts.reject)
            document["hosting"]["deploymentUrl"] = "https://other.905125650.workers.dev/"
            (root / authority["evidence"]).write_text(json.dumps(document), encoding="utf-8")
            with self.assertRaisesRegex(SystemExit, "hosting-url"):
                validate_publication(authority, root, storefronts.exact_keys, storefronts.reject)

    def test_workers_preview_requires_exact_bytes_headers_and_noindex(self) -> None:
        with tempfile.TemporaryDirectory(prefix="sc-workers-preview-") as temporary:
            root = Path(temporary)
            _authority, document = self.workers_evidence(root)
            pack = root / "pack"
            from privacy_support_pack import generate_pack
            generate_pack(
                pack, document["baseUrl"], document["supportEmail"],
                document["licenseServiceOrigin"],
            )
            preview = document["hosting"]["deploymentUrl"]
            routes: dict[str, bytes] = {}
            for item in document["files"]:
                relative = item["path"]
                suffix = "" if relative == "index.html" else (
                    relative[:-len("index.html")] if relative.endswith("/index.html") else relative
                )
                routes[item["url"]] = (pack / relative).read_bytes()
                routes[preview + suffix] = (pack / relative).read_bytes()
            preview_noindex = [True]

            class Response:
                status = 200

                def __init__(self, url: str) -> None:
                    self.body = routes[url]
                    self.headers = Message()
                    self.headers["Cache-Control"] = "no-transform, public, max-age=300"
                    self.headers["Referrer-Policy"] = "no-referrer"
                    self.headers["X-Content-Type-Options"] = "nosniff"
                    if url.startswith(preview) and preview_noindex[0]:
                        self.headers["X-Robots-Tag"] = "noindex, nofollow, noarchive"

                def __enter__(self):
                    return self

                def __exit__(self, *_args) -> None:
                    return None

                def read(self) -> bytes:
                    return self.body

            opener = lambda request, timeout: Response(request.full_url)
            verify_remote(document, opener)
            preview_noindex[0] = False
            with self.assertRaisesRegex(ValueError, "public-preview-indexing:index.html"):
                verify_remote(document, opener)


if __name__ == "__main__":
    unittest.main()
