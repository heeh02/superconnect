#!/usr/bin/env python3
"""Validate the handoff contract for real paid-launch external inputs."""

import hashlib
import json
from pathlib import Path

from storefront_publication import validate as validate_publication


ROOT = Path(__file__).resolve().parents[1]
AUTHORITY = ROOT / "release/production-launch-inputs-v1.json"
PADDLE_DOMAIN_EVIDENCE = ROOT / "release/provider-evidence/paddle-live-domain-submissions-v1.json"
HISTORICAL_EMAIL_SESSION_EVIDENCE = (
    ROOT / "release/provider-evidence/email-account-session-production-v1.json"
)
EXPECTED_SECRETS = {
    "secret:paddle-api-key", "secret:paddle-notification-secret", "secret:resend-api-key",
    "secret:email-binding-key.hex", "secret:issuer-private-scalar.hex",
    "secret:tls-certificate-chain.pem", "secret:tls-private-key.pem",
}
VERIFIED_INPUTS = {
    "public-legal-base-url": ("release/publication/superconnect-geminihe-org-v1.json", False),
    "resend-api-key": ("release/provider-evidence/resend-production-v1.json", True),
    "responsive-support-email": ("release/provider-evidence/cloudflare-support-routing-v1.json", False),
    "public-license-origin": ("release/provider-evidence/direct-license-service-production-v1.json", False),
    "paddle-supporter-price-id": ("release/provider-evidence/direct-license-service-production-v1.json", False),
    "paddle-all-device-price-id": ("release/provider-evidence/direct-license-service-production-v1.json", False),
    "paddle-api-key": ("release/provider-evidence/direct-license-service-production-v1.json", True),
    "email-activation-key": ("release/provider-evidence/direct-license-service-production-v1.json", True),
    "license-signing-key": ("release/provider-evidence/direct-license-service-production-v1.json", True),
    "tls-certificate-chain": ("release/provider-evidence/direct-license-service-production-v1.json", False),
    "tls-private-key": ("release/provider-evidence/direct-license-service-production-v1.json", True),
    "android-release-signing": ("release/provider-evidence/android-signed-artifact-v1.json", True),
}


def fail(code: str) -> None:
    raise SystemExit("production_launch_inputs:" + code)


def exact_keys(value: object, expected: set[str], owner: str) -> None:
    if not isinstance(value, dict) or set(value) != expected:
        fail(owner + "-keys")


def _pin(value: str) -> str:
    return hashlib.sha256(value.encode()).hexdigest()


def main() -> int:
    if not AUTHORITY.is_file():
        fail("operator-inputs-required")
    value = json.loads(AUTHORITY.read_text(encoding="utf-8"))
    if set(value) != {"contract", "sourcePolicy", "inputs"} \
            or value["contract"] != "superconnect.production-launch-inputs.v1" \
            or value["sourcePolicy"] != "exact-clean-private-sha":
        fail("contract")
    inputs = value["inputs"]
    if not isinstance(inputs, list) or len(inputs) != 18:
        fail("input-count")
    ids, targets = set(), set()
    for item in inputs:
        if set(item) != {"id", "owner", "secret", "status", "target", "verification"}:
            fail("shape")
        if item["id"] in ids or item["target"] in targets or item["status"] not in {"MISSING", "VERIFIED"} \
                or not isinstance(item["secret"], bool):
            fail("identity-or-status")
        expected = VERIFIED_INPUTS.get(item["id"])
        if (item["status"] == "VERIFIED") != (expected is not None):
            fail("verified-set")
        if expected is not None:
            expected_evidence, expected_secret = expected
            if item["secret"] != expected_secret or item["verification"] != expected_evidence \
                    or not (ROOT / expected_evidence).is_file():
                fail("verified-evidence")
        ids.add(item["id"]); targets.add(item["target"])
    if not EXPECTED_SECRETS <= targets:
        fail("direct-service-secret-slots")
    template = (ROOT / "services/licensing/deploy/direct-service.production.template.json").read_text()
    for token in ("supporterPriceId", "allDevicePriceId", "paddleClientToken", "issuer"):
        if token not in template:
            fail("template:" + token)
    storefront = json.loads((ROOT / "qa/storefronts/commercial-v2.json").read_text())
    validate_publication(storefront["publicPublication"], ROOT, exact_keys, fail)
    validate_resend_evidence()
    validate_support_routing_evidence()
    validate_direct_service_evidence()
    validate_paddle_domain_evidence()
    validate_historical_email_account_session_evidence()
    validate_android_signed_artifact_evidence()
    offers = storefront["product"]["offers"]
    if [(item["priceMinor"], item["purchaseType"]) for item in offers] != [
        (2800, "one-time"), (6800, "one-time")
    ]:
        fail("offers")
    if storefront["publicPublication"]["evidence"] != VERIFIED_INPUTS["public-legal-base-url"][0]:
        fail("publication-evidence")
    print("production_launch_inputs:PASS:18-inputs:12-verified:6-missing:production-hold:no-secrets")
    return 0


def validate_android_signed_artifact_evidence() -> None:
    path = ROOT / VERIFIED_INPUTS["android-release-signing"][0]
    value = json.loads(path.read_text(encoding="utf-8"))
    exact_keys(value, {
        "contract", "sourceSha", "observedAt", "executionTrust", "executionIsolation",
        "artifact", "storeArtifact", "signing", "privateEvidence", "notExecuted",
        "acceptanceStatus",
    }, "android-signed")
    artifact = value["artifact"]
    store_artifact = value["storeArtifact"]
    signing, private = value["signing"], value["privateEvidence"]
    exact_keys(artifact, {
        "bundleId", "version", "versionCode", "bytes", "sha256", "roles",
        "purchaseChannel", "commercialEnvironment",
    }, "android-signed:artifact")
    exact_keys(store_artifact, {
        "sourceSha", "bundleId", "version", "versionCode", "bytes", "sha256", "roles",
        "purchaseChannel", "commercialEnvironment", "directCheckoutCallbackPresent",
        "privateReceiptSha256", "emulatorReceiptSha256",
    }, "android-signed:store-artifact")
    exact_keys(signing, {
        "certificateSha256", "signatureScheme", "privateKeyStoredOutsideGit",
        "secretValueRecorded", "offMachineBackupStatus",
    }, "android-signed:signing")
    exact_keys(private, {
        "recordedOutsideGit", "receiptSha256", "artifactRecordedOutsideGit",
    }, "android-signed:private")
    if value["contract"] != "SC-ANDROID-SIGNED-ARTIFACT-EVIDENCE-SUMMARY-v1" \
            or value["sourceSha"] != "a2359a4f9fe51f67b9cc329a6c8c555ea8382821" \
            or value["observedAt"] != "2026-09-04T05:52:52Z" \
            or value["executionTrust"] != "LOCAL_EXECUTED" \
            or value["executionIsolation"] != "CLEAN_WORKTREE_NO_BUILD_CACHE_RERUN_TASKS" \
            or artifact != {
                "bundleId": "com.superconnect.receiver", "version": "1.0.0",
                "versionCode": "1000003", "bytes": 4268871,
                "sha256": "39dc496d9f9ad4edb9293c8a73f861d60acbc861ad1a11c0e4945a9377de7a95",
                "roles": ["receiver", "sender"], "purchaseChannel": "approved-direct-apk",
                "commercialEnvironment": "production",
            } \
            or store_artifact != {
                "sourceSha": "d39b67e055f12bd534e7b80a5aa92ffe3779b179",
                "bundleId": "com.superconnect.receiver", "version": "1.0.0",
                "versionCode": "1000003", "bytes": 4252427,
                "sha256": "7ffd78e19e3610d4b2256d317054687452e339cd9c7a57298e3cce2f09b3e524",
                "roles": ["receiver", "sender"], "purchaseChannel": "appgallery-store",
                "commercialEnvironment": "production", "directCheckoutCallbackPresent": False,
                "privateReceiptSha256": "43d796b7364128c886a2f26635a36b8abe7d8b5a3b9e7df452fa344c3efa5017",
                "emulatorReceiptSha256": "d5cccca75f5e8f439a28f508f0ecb2d12b5bfc252bebb78ff01a32aff92fe5cb",
            } \
            or signing["certificateSha256"] != \
            "de9ab34c5e8f05d05fcc39071e01cea4e2f28a63d8b518e1ed5e5ffe9b339b80" \
            or signing["signatureScheme"] != "v2" \
            or not signing["privateKeyStoredOutsideGit"] or signing["secretValueRecorded"] \
            or signing["offMachineBackupStatus"] != "NOT_EXECUTED" \
            or private["recordedOutsideGit"] is not True \
            or private["artifactRecordedOutsideGit"] is not True \
            or private["receiptSha256"] != \
            "609658e2380398090367ebd501a4dbb7b43182c575741fcfaf25ac1a2cb77e8b" \
            or value["notExecuted"] != [
                "physical-android-device", "live-paddle-payment-and-grant",
                "appgallery-review-and-purchase", "public-download",
            ] \
            or value["acceptanceStatus"] != \
            "SIGNED_DIRECT_AND_STORE_ARTIFACTS_LOCAL_REINSPECTED_DEVICE_AND_PROVIDER_NOT_EXECUTED":
        fail("android-signed-evidence")


def validate_resend_evidence() -> None:
    path = ROOT / VERIFIED_INPUTS["resend-api-key"][0]
    raw = path.read_bytes()
    value = json.loads(raw.decode("utf-8"))
    exact_keys(value, {
        "contract", "sourceSha", "observedAt", "executionTrust", "authority",
        "consoleEvidence", "domain", "service", "apiKey", "delivery", "notExecuted",
        "acceptanceStatus",
    }, "resend")
    key, domain, delivery = value["apiKey"], value["domain"], value["delivery"]
    if hashlib.sha256(raw).hexdigest() != \
            "4304388f23676dcf9133e06154bb9803914dc63f5d59ba32deef5ce76c21f289" \
            or value["contract"] != "SC-RESEND-PRODUCTION-EVIDENCE-SUMMARY-v1" \
            or value["executionTrust"] != "COMMERCIAL_OWNER_VERIFIED_CURRENT_BOUNDARY" \
            or value["acceptanceStatus"] != "PRODUCTION_HOLD" \
            or (domain["name"], domain["status"], domain["currentProviderReadback"]) != \
            ("superconnect.geminihe.org", "VERIFIED", "PASS") \
            or (_pin(key["id"]), _pin(key["name"]), key["permission"], key["domainRestriction"]) != (
                "58b98c67547615b390f02207bec1da4b999e3f5691383ef4d566be41fcf69ba5",
                "542f4b12b8d83b903554428582c776d9fa545baade676295c07c930bbd391cb4", "sending_access",
                "superconnect.geminihe.org",
            ) \
            or key["dashboardKeyCount"] != 1 \
            or key["secretValueRecorded"] or key["maskedPrefixRecorded"] \
            or not key["productionAndSandboxBytesEqual"] \
            or delivery["postMigrationProductionMailbox"] != "NOT_EXECUTED":
        fail("resend-evidence")


def validate_support_routing_evidence() -> None:
    path = ROOT / VERIFIED_INPUTS["responsive-support-email"][0]
    value = json.loads(path.read_text(encoding="utf-8"))
    exact_keys(value, {
        "contract", "sourceSha", "observedAt", "executionTrust", "zone", "mailDomain",
        "publicSupportAddress", "destination", "dns", "routing", "acceptanceStatus",
    }, "support-routing")
    if value["contract"] != "SC-CLOUDFLARE-SUPPORT-ROUTING-EVIDENCE-v1" \
            or len(value["sourceSha"]) != 40 \
            or value["executionTrust"] != "LOCAL_EXECUTED" \
            or value["zone"] != "geminihe.org" \
            or value["mailDomain"] != "superconnect.geminihe.org" \
            or value["publicSupportAddress"] != "support@superconnect.geminihe.org" \
            or value["destination"] != {
                "provider": "outlook.com", "verified": True, "addressRecorded": False
            } \
            or value["routing"] != {
                "exactAddressOnly": True, "catchAllEnabled": False, "status": "active"
            } \
            or value["acceptanceStatus"] != "PASS":
        fail("support-routing-evidence")


def validate_direct_service_evidence() -> None:
    path = ROOT / VERIFIED_INPUTS["public-license-origin"][0]
    value = json.loads(path.read_text(encoding="utf-8"))
    exact_keys(value, {
        "contract", "sourceSha", "observedAt", "executionTrust", "authority", "service",
        "paddle", "secretInputs", "notExecuted", "acceptanceStatus",
    }, "direct-service")
    service, paddle = value["service"], value["paddle"]
    supporter, all_device = paddle["supporter"], paddle["allDevice"]
    exact_keys(service, {
        "origin", "rootUrl", "rootStatus", "checkoutUrl", "checkoutStatus", "healthzUrl",
        "healthzStatus", "rootAndCheckoutBytes", "rootAndCheckoutBodySha256",
        "rootAndCheckoutBytesEqual", "cacheControl", "legalRouteCount", "legalLinksStatus",
        "baseProductionSha", "binarySourceSha", "binarySha256", "configurationSha256",
        "configurationAuthority", "configuredOffers",
        "serviceOrder666UnchangedAndStillHasNoProvider", "launchdPlistSha256",
        "lockedBootstrap", "paddleConfigured", "activeCatalogCount", "billingFactCount",
        "licenseGrantCount", "livePayment",
    }, "direct-service:service")
    exact_keys(paddle, {
        "environment", "domain", "domainSubmissionStatus", "domainReviewStatus",
        "defaultPaymentLink", "supporter", "allDevice", "priceObservation", "clientToken",
        "notificationSecret", "notificationDestination", "apiKey", "legacyApiKey",
        "liveTransaction",
    }, "direct-service:paddle")
    offer_keys = {
        "productId", "priceId", "currencyCode", "unitPriceMinor", "purchaseType", "status",
    }
    exact_keys(supporter, offer_keys, "direct-service:paddle:supporter")
    exact_keys(all_device, offer_keys, "direct-service:paddle:all-device")
    exact_keys(paddle["priceObservation"], {"sourceSha", "path", "sha256"},
               "direct-service:paddle:price-observation")
    exact_keys(paddle["clientToken"], {
        "dashboardName", "dashboardStatus", "localFileStatus", "storedOutsideGit",
        "valueRecorded",
    }, "direct-service:paddle:clientToken")
    exact_keys(paddle["notificationSecret"], {
        "status", "storedOutsideGit", "valueRecorded",
    }, "direct-service:paddle:notificationSecret")
    exact_keys(paddle["apiKey"], {
        "dashboardName", "status", "permissions", "localFileStatus",
        "localPrefixMatchesDashboard", "usedByProduction", "secretValueRecorded",
    }, "direct-service:paddle:api-key")
    exact_keys(paddle["legacyApiKey"], {
        "dashboardName", "status", "distinctFromCurrentRuntimeKey", "providerRevocation",
        "secretValueRecorded",
    }, "direct-service:paddle:legacy-api-key")
    configured_offers = service["configuredOffers"]
    for offer in configured_offers:
        exact_keys(offer, {"productId", "offerId", "priceVersionId", "priceMinor"}, "direct-service:configured-offer")
    configured_offer_identity = [
        (item["productId"], item["offerId"], item["priceVersionId"], item["priceMinor"]) for item in configured_offers
    ]
    authority = {"sourceSha": "bc4b860052af6940d80e28746a8eb6b27e02996b",
                 "path": "evidence/paddle-live-readiness-readback-20260913.json",
                 "sha256": "1053cdfa2e61974fc23409dc1f52a1b955d75941b30924e2b0c1c1b291dae76f"}
    service_identity = (
        service["origin"], service["rootStatus"], service["checkoutStatus"],
        service["healthzStatus"], service["rootAndCheckoutBytes"],
        service["rootAndCheckoutBodySha256"], service["rootAndCheckoutBytesEqual"],
        service["cacheControl"], service["legalRouteCount"], service["legalLinksStatus"],
    )
    production_state = (
        service["lockedBootstrap"], service["paddleConfigured"],
        service["activeCatalogCount"], service["billingFactCount"],
        service["licenseGrantCount"], service["livePayment"],
    )
    if value["contract"] != "SC-DIRECT-LICENSE-SERVICE-PRODUCTION-EVIDENCE-SUMMARY-v1" \
            or value["sourceSha"] != "3a6459c7f39bf8bc70b013382b5a1728c12897f7" \
            or value["observedAt"] != "2026-09-13T14:42:58Z" \
            or value["executionTrust"] != "COMMERCIAL_OWNER_VERIFIED_CURRENT_BOUNDARY" \
            or value["authority"] != authority \
            or value["acceptanceStatus"] != "PRODUCTION_HOLD" \
            or service_identity != (
                "https://commercial.geminihe.org", 200, 200, 204, 2104,
                "2a1820beb456b91d7542109030e75c3aafc4cb447d4a5a5a0c9db449f0bd45f8",
                True, "no-store, no-transform", 6, "PASS_CURRENT_PUBLIC_READBACK",
            ) \
            or production_state != (True, False, 0, 0, 0, "DISABLED") \
            or service["rootUrl"] != "https://commercial.geminihe.org/" \
            or service["checkoutUrl"] != "https://commercial.geminihe.org/v1/checkout/paddle" \
            or service["healthzUrl"] != "https://commercial.geminihe.org/healthz" \
            or service["baseProductionSha"] != "0260c3d45742097ab473db81e33405e168dbcdc0" \
            or service["binarySourceSha"] != value["sourceSha"] \
            or service["binarySha256"] != "e3d88cf3848887f4ccea2398fe8770f4bddd66f6bd2c5cb296ffaa8c30063d05" \
            or service["configurationSha256"] != "8c2d158ddfac3c857c44491b7d3d24bb40a8d69e89c877e198a28c4d7a8bec3f" \
            or service["configurationAuthority"] != {
                "sourceSha": "c2b76d9befee0dedf847d1e5ea28dfc39dd4cae8",
                "path": "evidence/production-locked-price-alignment-20260913.json",
                "sha256": "b555cb899c772e20bf66e20469d42d552728488012c4a670a199f41ba2d06251",
            } \
            or configured_offer_identity != [
                ("com.superconnect.commercial.supporter6.v1", "supporter_28",
                 "superconnect.supporter.cny.v2", 2800),
                ("com.superconnect.commercial.all-device66.v1", "all_device_68",
                 "superconnect.all-device.cny.v2", 6800),
            ] \
            or service["serviceOrder666UnchangedAndStillHasNoProvider"] is not True \
            or service["launchdPlistSha256"] != "3eabf8272c709dabc191474950ed1e04bc027f3da1923a3cbfdd1c7483fc5783" \
            or paddle["environment"] != "live" \
            or paddle["domain"] != "commercial.geminihe.org" \
            or paddle["domainSubmissionStatus"] != "submitted" \
            or paddle["domainReviewStatus"] != "pending" \
            or paddle["defaultPaymentLink"] is not None \
            or (supporter["currencyCode"], supporter["unitPriceMinor"], supporter["purchaseType"], supporter["status"]) != ("CNY", 2800, "one-time", "active") \
            or (all_device["currencyCode"], all_device["unitPriceMinor"], all_device["purchaseType"], all_device["status"]) != ("CNY", 6800, "one-time", "active") \
            or _pin(supporter["productId"]) != "60789f8c9004bbef151aeebd28c37113bd43a9d3917a481d52257bbf0825139e" \
            or _pin(supporter["priceId"]) != "3923ad7987c4bd80289bdca55e0efd7d78141a6b741a4435a894f73b7b52e022" \
            or _pin(all_device["productId"]) != "79dd082472a58b16df7481d9891e8f4a6826b35e2ce8ac697dbcd4d7e36565e2" \
            or _pin(all_device["priceId"]) != "0864e207f5cda4fd9aa7435951b9bb95ed95647a06f4301f9bf5a867d5d5b4d9" \
            or paddle["priceObservation"] != {
                "sourceSha": "a2a2e421fbecd772a0988a200879515d2f483f86",
                "path": "evidence/paddle-price-update-20260910.json",
                "sha256": "26a4deb160976c85820109f299c9e4f5e9d77652e4c4e78b590b82a35f629b20",
            } \
            or {**paddle["clientToken"], "dashboardName": _pin(paddle["clientToken"]["dashboardName"])} != {
                "dashboardName": "ca9bd13d9179857f48d540f81e309aac40da23b6d03103c909b015163e36d79b",
                "dashboardStatus": "ACTIVE", "localFileStatus": "ABSENT",
                "storedOutsideGit": True, "valueRecorded": False,
            } \
            or paddle["notificationSecret"] != {
                "status": "ABSENT", "storedOutsideGit": False, "valueRecorded": False,
            } \
            or paddle["notificationDestination"] != "NOT_CONFIGURED" \
            or _pin(paddle["apiKey"]["dashboardName"]) != "807406bc1dee8710922843ed212d34225fdcea5af84c9520f98fa6713142611d" \
            or paddle["apiKey"]["status"] != "ACTIVE" \
            or paddle["apiKey"]["permissions"] != [
                "adjustment.read", "adjustment.write", "customer.read", "price.read",
                "product.read", "transaction.read",
            ] \
            or paddle["apiKey"]["localFileStatus"] != "VERIFIED_PRESENT_0600" \
            or paddle["apiKey"]["localPrefixMatchesDashboard"] is not True \
            or paddle["apiKey"]["usedByProduction"] is not False \
            or paddle["apiKey"]["secretValueRecorded"] is not False \
            or {**paddle["legacyApiKey"], "dashboardName": _pin(paddle["legacyApiKey"]["dashboardName"])} != {
                "dashboardName": "6f946df20871b974ebd65836bdfd3d529f95db2169b1a20d53cee0ee5ce0e818", "status": "ACTIVE",
                "distinctFromCurrentRuntimeKey": True, "providerRevocation": "NOT_EXECUTED",
                "secretValueRecorded": False,
            } \
            or paddle["liveTransaction"] != "NOT_EXECUTED" \
            or value["secretInputs"] != {
                "paddleApiKey": "VERIFIED_PRESENT_0600_UNUSED",
                "paddleClientToken": "DASHBOARD_ACTIVE_LOCAL_FILE_ABSENT",
                "paddleNotificationSecret": "ABSENT",
                "resendApiKey": "VERIFIED_PRESENT_0600_DELIVERY_NOT_EXECUTED",
                "emailBindingKey": "VERIFIED_PRESENT_0600",
                "issuerPrivateScalar": "VERIFIED_PRESENT_0600",
                "tlsCertificateChain": "VERIFIED_PRESENT_0600",
                "tlsPrivateKey": "VERIFIED_PRESENT_0600",
            } \
            or value["notExecuted"] != [
                "paddle-domain-final-approval", "paddle-business-verification",
                "paddle-payout-configuration", "paddle-production-client-token-selection",
                "paddle-production-notification-secret",
                "paddle-production-notification-destination", "real-live-payment",
                "refund-and-chargeback", "post-migration-production-email-delivery",
                "signed-device-grant", "casting-after-payment", "real-huawei-agc",
            ]:
        fail("direct-service-evidence")


def validate_paddle_domain_evidence() -> None:
    value = json.loads(PADDLE_DOMAIN_EVIDENCE.read_text(encoding="utf-8"))
    exact_keys(value, {
        "contract", "sourceSha", "observedAt", "executionTrust", "environment", "domains",
        "defaultPaymentLinkStatus", "defaultPaymentLink", "productionProviderStatus",
        "businessVerificationStatus", "payoutConfigurationStatus", "authorityEvidence",
        "notExecuted", "acceptanceStatus",
    }, "paddle-domains")
    if value["contract"] != "SC-PADDLE-LIVE-DOMAIN-SUBMISSIONS-v1" \
            or value["sourceSha"] != "bc4b860052af6940d80e28746a8eb6b27e02996b" \
            or value["observedAt"] != "2026-09-13T14:49:56Z" \
            or value["executionTrust"] != "COMMERCIAL_OWNER_VERIFIED_CURRENT_BOUNDARY" \
            or value["environment"] != "live" \
            or value["domains"] != [
                {
                    "domain": "commercial.geminihe.org",
                    "role": "current-closed-checkout-origin",
                    "submissionStatus": "submitted",
                    "reviewStatus": "pending",
                },
                {
                    "domain": "superconnect.geminihe.org",
                    "role": "product-legal-support-site",
                    "submissionStatus": "submitted",
                    "reviewStatus": "pending",
                },
                {
                    "domain": "license-superconnect.geminihe.org",
                    "role": "retired-legacy-origin",
                    "submissionStatus": "submitted",
                    "reviewStatus": "pending",
                },
            ] \
            or value["defaultPaymentLinkStatus"] != "EMPTY" \
            or value["defaultPaymentLink"] is not None \
            or value["productionProviderStatus"] != "DISABLED" \
            or value["businessVerificationStatus"] != "NOT_STARTED" \
            or value["payoutConfigurationStatus"] != "NOT_EXECUTED" \
            or value["authorityEvidence"] != {
                "readiness": {
                    "sourceSha": "bc4b860052af6940d80e28746a8eb6b27e02996b",
                    "path": "evidence/paddle-live-readiness-readback-20260913.json",
                    "sha256": "1053cdfa2e61974fc23409dc1f52a1b955d75941b30924e2b0c1c1b291dae76f",
                },
                "policySurface": {
                    "sourceSha": "32bb071cc610d92bb42312255f744860d59478d3",
                    "path": "evidence/paddle-domain-policy-surface-20260913.json",
                    "sha256": "d79560d09465683984065cefd11d97620d97cde34faf9a722264e773ed3f0b10",
                },
                "secretValuesRecorded": False, "dashboardScreenshotRecorded": False,
            } \
            or value["notExecuted"] != [
                "domain-final-approval", "merchant-final-approval",
                "production-client-token-selection", "production-notification-secret",
                "production-notification-destination", "live-checkout", "live-transaction",
            ] \
            or value["acceptanceStatus"] != "PRODUCTION_HOLD":
        fail("paddle-domain-evidence")


def validate_historical_email_account_session_evidence() -> None:
    """Preserve the retired service receipt without treating it as current delivery."""
    value = json.loads(HISTORICAL_EMAIL_SESSION_EVIDENCE.read_text(encoding="utf-8"))
    exact_keys(value, {
        "contract", "sourceSha", "observedAt", "executionTrust", "environment", "origin",
        "requestCode", "delivery", "sessionExchange", "authenticatedChallenge",
        "privateEvidenceSha256", "notExecuted", "acceptanceStatus",
    }, "email-session")
    if value["contract"] != "SC-EMAIL-ACCOUNT-SESSION-PRODUCTION-EVIDENCE-v1" \
            or value["sourceSha"] != "29eb08a527e43f26fdf7f845be48caf5ae6c4a56" \
            or value["executionTrust"] != "LOCAL_EXECUTED" \
            or value["environment"] != "live" \
            or value["origin"] != "https://license-superconnect.geminihe.org" \
            or value["requestCode"] != {
                "status": 202,
                "responseBytes": 147,
                "responseSha256": "af714b992e5bffba9d52e87f9fb6afd34f08f0320a0b02c67c392960c9beab4e",
            } \
            or value["delivery"] != {
                "senderDomain": "superconnect.geminihe.org",
                "recipientDomain": "outlook.com",
                "observedInMailbox": True,
                "emailAddressRecorded": False,
                "codeRecorded": False,
            } \
            or {**value["sessionExchange"], "sessionTokenSha256": _pin(value["sessionExchange"]["sessionTokenSha256"])} != {
                "status": 200,
                "contract": "SC-EMAIL-ACTIVATION-v1",
                "responseBytes": 419,
                "responseSha256": "1bfb048c9c2be21afe9361a748a65c6488df3b1e16c401432867a52a6cb6c97a",
                "sessionTokenBytes": 330,
                "sessionTokenSha256": "89f071b743cd08b9dc7382fbb99a75b79c62990c89fa734086fd0f35966101a9",
                "sessionTokenRecorded": False,
            } \
            or value["authenticatedChallenge"] != {
                "status": 200,
                "contract": "SC-LICENSE-HTTP-v1",
                "operation": "enroll",
                "audience": "com.superconnect.mac",
                "responseBytes": 275,
                "responseSha256": "5d66fe59a13aaaa226151aa66ca2c0d96d9e83f6d43b77354a4d7bc25fcead0b",
                "challengeValuesRecorded": False,
            } \
            or value["privateEvidenceSha256"] != \
            "75092819b6a46969fccff25861d87f36ba2e4579f0f53522f2daecc89b1b56d9" \
            or value["notExecuted"] != [
                "provider-payment-verification", "device-proof-submission",
                "signed-license-grant", "casting-after-payment",
            ] \
            or value["acceptanceStatus"] != "PASS_ACCOUNT_SESSION_ONLY":
        fail("email-session-evidence")


if __name__ == "__main__":
    raise SystemExit(main())
