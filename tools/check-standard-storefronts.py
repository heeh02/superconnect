#!/usr/bin/env python3
"""Validate the current 28/68 Store plan and separate 666 service without inflating evidence."""

from __future__ import annotations

import argparse
import json
import plistlib
import re
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

from storefront_evidence import (
    StorefrontEvidenceError,
    require_common_mac_companion,
)
from storefront_readiness import (
    StorefrontReadinessError,
    require_common_target,
    validate_commercial_contract,
    validate_companion_dossier,
    validate_grant_dossier,
    validate_requirement_service_policy,
)
from storefront_publication import validate as validate_publication


ROOT = Path(__file__).resolve().parents[1]
POLICY = ROOT / "qa/storefronts/commercial-v2.json"
COMMERCIAL = ROOT / "architecture/commercial-offerings-v1.json"
EXPECTED = {
    "appgallery-harmony": (
        "harmonyos", "com.superconnect.pad", "signed-app-pack",
        "harmony/store/review-notes-zh-Hans.md",
    ),
    "appgallery-android": (
        "android", "com.superconnect.receiver", "release-signed-apk",
        "android/store/review-notes-zh-Hans.md",
    ),
    "appstore-ipados": (
        "ipados", "com.superconnect.ipad", "app-store-connect-ipa",
        "ipados/store/review-notes-zh-Hans.md",
    ),
    "microsoft-store-windows": (
        "windows", None, "signed-msix", "windows/store/review-notes-zh-Hans.md",
    ),
}
LISTING_PATHS = {
    "harmonyos": ROOT / "harmony/store/zh-Hans.json",
    "android": ROOT / "android/store/zh-Hans.json",
    "ipados": ROOT / "ipados/store/zh-Hans.json",
    "windows": ROOT / "windows/store/zh-Hans.json",
}
COMMON_EVIDENCE = {
    "listing-and-product-ids",
    "exact-cny-28-and-cny-68-price-points",
    "privacy-and-support-urls",
    "account-deletion-in-app-and-web",
    "localized-listing-media",
    "review-notes-entered-in-store",
    "license-service-server-validation",
    "signed-device-acceptance",
    "supporter-purchase-restore-refund-revoke",
    "all-device-direction-evidence",
    "all-device-purchase-restore-refund-revoke",
    "install-and-upgrade",
}
PLATFORM_EVIDENCE = {
    "appgallery-harmony": {
        "merchant-and-iap-agreement", "release-certificate-and-profile",
        "app-filing-or-review-qualification",
    },
    "appgallery-android": {
        "merchant-and-iap-agreement", "upload-key-and-app-signing-key-policy",
    },
    "appstore-ipados": {
        "apple-developer-membership-and-paid-apps-agreement",
        "distribution-certificate-and-profile", "china-mainland-filing-determination",
        "xcode-archive-export-and-testflight",
    },
    "microsoft-store-windows": {
        "partner-center-account-and-payout-profile", "reserved-store-identity",
        "publisher-certificate-and-msix-packaging", "windows-device-acceptance",
        "store-package-flight",
    },
}
ALL_DEVICE_ONLY = {
    "all-device-direction-evidence",
    "all-device-purchase-restore-refund-revoke",
}
COMPANION_EVIDENCE = {
    "developer-id-application-certificate", "notarytool-profile",
    "production-commercial-trust-anchor", "signed-grant-cache-and-restore",
    "account-deletion-in-app-and-web",
    "signed-device-acceptance", "public-download-and-update-channel",
}
CUSTOM_SERVICE_EVIDENCE = {
    "owner-approved-service-terms", "refund-and-cancellation-policy",
    "privacy-and-retention-policy", "requirement-intake-workflow",
    "public-checkout-and-support-owner",
}


def reject(code: str) -> None:
    raise SystemExit("standard_storefronts:" + code)


def load(path: Path) -> dict[str, Any]:
    def pairs(items: list[tuple[str, Any]]) -> dict[str, Any]:
        result: dict[str, Any] = {}
        for key, value in items:
            if key in result:
                reject("duplicate-json-key:" + key)
            result[key] = value
        return result

    try:
        value = json.loads(
            path.read_text(encoding="utf-8"),
            object_pairs_hook=pairs,
            parse_constant=lambda value: reject("nonfinite-number:" + value),
        )
    except (OSError, UnicodeError, json.JSONDecodeError):
        reject("json-unreadable:" + path.name)
    if not isinstance(value, dict):
        reject("root")
    return value


def exact_keys(value: dict[str, Any], expected: set[str], owner: str) -> None:
    if set(value) != expected:
        reject(owner + "-keys")


def text(value: Any, owner: str, nullable: bool = False) -> str | None:
    if nullable and value is None:
        return None
    if not isinstance(value, str) or not value or value.strip() != value:
        reject(owner)
    return value


def public_url(value: Any, owner: str, nullable: bool = True) -> str | None:
    raw = text(value, owner, nullable=nullable)
    if raw is None:
        return None
    parsed = urlsplit(raw)
    if (
        parsed.scheme != "https"
        or not parsed.hostname
        or parsed.username is not None
        or parsed.password is not None
        or parsed.fragment
    ):
        reject(owner)
    return raw


def actual_identities() -> dict[str, str]:
    harmony = (ROOT / "harmony/AppScope/app.json5").read_text(encoding="utf-8")
    android = (ROOT / "android/app/build.gradle.kts").read_text(encoding="utf-8")
    mac = (ROOT / "mac/app/product-identities.conf").read_text(encoding="utf-8")
    with (ROOT / "ipados/App/Info.plist").open("rb") as handle:
        ipad = plistlib.load(handle)
    patterns = {
        "harmonyos": (harmony, r'"bundleName"\s*:\s*"([^"]+)"'),
        "android": (android, r'applicationId\s*=\s*"([^"]+)"'),
        "macos": (mac, r'^SC_MAC_STANDARD_BUNDLE_ID=([^\s]+)$'),
    }
    result = {"ipados": ipad.get("CFBundleIdentifier")}
    for platform, (source, pattern) in patterns.items():
        match = re.search(pattern, source, re.MULTILINE)
        if not match:
            reject("missing-source-identity:" + platform)
        result[platform] = match.group(1)
    if not all(isinstance(value, str) and value for value in result.values()):
        reject("source-identities")
    return result  # type: ignore[return-value]


def expected_price() -> dict[str, Any]:
    return {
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
    }


def validate_listing_copy(platform: str, pending: list[str], ready: bool) -> None:
    listing = load(LISTING_PATHS[platform])
    exact_keys(
        listing,
        {"name", "subtitle", "description", "keywords", "supportUrl",
         "privacyPolicyUrl", "accountDeletionUrl", "price", "claims"},
        "listing-copy:" + platform,
    )
    for key, limit in (("name", 50), ("subtitle", 80), ("description", 4000), ("keywords", 100)):
        value = text(listing[key], f"listing-copy:{platform}:{key}")
        assert value is not None
        if len(value) > limit:
            reject(f"listing-copy:{platform}:{key}-length")
    joined = " ".join(str(listing[key]) for key in ("name", "subtitle", "description"))
    if re.search(r"(?i)(?:\bfree\b|\bvip\b|免费版|月付|年付|终身订阅)", joined):
        reject("listing-copy:%s:retired-or-periodic-model" % platform)
    if listing["price"] != expected_price():
        reject("listing-copy:%s:price" % platform)
    claims = listing["claims"]
    if not isinstance(claims, dict):
        reject("listing-copy:%s:claims" % platform)
    exact_keys(
        claims,
        {"ultraLowLatency", "physicalDeviceValidated", "signedArchiveValidated",
         "allDeviceDirectionsValidated"},
        "listing-copy:%s:claims" % platform,
    )
    if any(not isinstance(value, bool) for value in claims.values()):
        reject("listing-copy:%s:claim-type" % platform)
    if claims["ultraLowLatency"] and not claims["physicalDeviceValidated"]:
        reject("listing-copy:%s:latency-evidence" % platform)
    if not claims["ultraLowLatency"] and re.search(
        r"(?i)(?:ultra[ -]?low latency|low latency|超低延迟|低延迟)", joined
    ):
        reject("listing-copy:%s:unsupported-latency-copy" % platform)
    support = public_url(listing["supportUrl"], f"listing-copy:{platform}:support-url")
    privacy = public_url(listing["privacyPolicyUrl"], f"listing-copy:{platform}:privacy-url")
    deletion = public_url(
        listing["accountDeletionUrl"], f"listing-copy:{platform}:account-deletion-url"
    )
    urls_pending = "privacy-and-support-urls" in pending
    if urls_pending != (support is None and privacy is None):
        reject("listing-copy:%s:url-readiness" % platform)
    deletion_pending = "account-deletion-in-app-and-web" in pending
    if deletion_pending != (deletion is None):
        reject("listing-copy:%s:account-deletion-readiness" % platform)
    if ready and not (claims["physicalDeviceValidated"] and claims["signedArchiveValidated"]):
        reject("listing-copy:%s:readiness-evidence" % platform)


def validate_review_notes(relative: Any, expected: str, platform: str, ready: bool) -> None:
    value = text(relative, f"review-notes:{platform}:path")
    if value != expected or Path(value).is_absolute() or ".." in Path(value).parts:
        reject("review-notes:%s:path" % platform)
    path = ROOT / value
    if not path.is_file() or path.is_symlink():
        reject("review-notes:%s:file" % platform)
    body = path.read_text(encoding="utf-8")
    required = ["一次性", "没有免费投屏档", "提交前", "删除账号"]
    # Harmony is the active price-copy migration consumer. Other unready Store drafts retain
    # their native-owner WIP, but must adopt the same current boundary before becoming ready.
    if platform == "harmonyos" or ready:
        required.extend([
            "CNY 28.00", "CNY 68.00", "目标价格", "尚未取得独立核验", "新购买保持关闭",
            "历史购买",
        ])
    if len(body) > 7000 or any(token not in body for token in required):
        reject("review-notes:%s:contract" % platform)


def validate(
    require_ready: bool,
    evidence_root: Path | None,
    require_service_ready: bool = False,
) -> int:
    data = load(POLICY)
    exact_keys(
        data,
        {"contract", "commercialContract", "product", "publicPublication", "storefronts", "companions",
         "customRequestService"},
        "root",
    )
    if data["contract"] != "superconnect.standard-storefronts.v2" or data[
        "commercialContract"
    ] != "architecture/commercial-offerings-v1.json":
        reject("contract")
    product = data["product"]
    if not isinstance(product, dict):
        reject("product")
    exact_keys(
        product,
        {"edition", "acquisitionModel", "currency", "freeTier", "purchaseRestore",
         "offers", "externalService"},
        "product",
    )
    if (
        product["edition"] != "standard"
        or product["acquisitionModel"] != "zero-capability-acquisition-shell"
        or product["currency"] != "CNY"
        or product["freeTier"] is not False
        or product["purchaseRestore"] != "commercial-license-service"
        or product["offers"] != [
            {"id": "supporter-6", "priceMinor": 2800, "runtimeGrant": "supporter",
             "purchaseType": "one-time"},
            {"id": "all-device-66", "priceMinor": 6800, "runtimeGrant": "all-device",
             "purchaseType": "one-time"},
        ]
    ):
        reject("product-policy")
    validate_publication(data["publicPublication"], ROOT, exact_keys, reject)
    commercial = load(COMMERCIAL)
    try:
        validate_commercial_contract(product, commercial)
    except StorefrontReadinessError as error:
        reject(error.code)

    identities = actual_identities()
    storefronts = data["storefronts"]
    if not isinstance(storefronts, list) or len(storefronts) != len(EXPECTED):
        reject("storefronts")
    store_pending_count = 0
    validated_bindings = []
    seen: set[str] = set()
    for item in storefronts:
        if not isinstance(item, dict):
            reject("storefront")
        exact_keys(
            item,
            {"id", "platform", "packageId", "publisherId", "storePackageId",
             "productIds", "artifact", "reviewNotes", "listingId",
             "supporterEvidenceDossier", "allDeviceEvidenceDossier",
             "submissionReady", "allDeviceSaleReady", "pendingEvidence"},
            "storefront",
        )
        identifier = text(item["id"], "storefront-id")
        if identifier in seen or identifier not in EXPECTED:
            reject("storefront-identity")
        seen.add(identifier)
        platform, expected_package, artifact, review_notes = EXPECTED[identifier]
        if (item["platform"], item["artifact"], item["reviewNotes"]) != (
            platform, artifact, review_notes
        ):
            reject("storefront-shape:" + identifier)
        package = text(item["packageId"], "package-id:" + identifier, nullable=True)
        publisher = text(item["publisherId"], "publisher-id:" + identifier, nullable=True)
        store_package = text(
            item["storePackageId"], "store-package-id:" + identifier, nullable=True
        )
        if platform != "windows" and store_package is not None:
            reject("store-package-id:" + identifier)
        if expected_package is not None and package != expected_package:
            reject("storefront-shape:" + identifier)
        if expected_package is not None and identities[platform] != package:
            reject("source-package-mismatch:" + identifier)
        product_ids = item["productIds"]
        if not isinstance(product_ids, dict):
            reject("product-ids:" + identifier)
        exact_keys(product_ids, {"supporter6", "allDevice66"}, "product-ids:" + identifier)
        supporter_id = text(product_ids["supporter6"], "supporter-product-id", nullable=True)
        all_device_id = text(product_ids["allDevice66"], "all-device-product-id", nullable=True)
        if supporter_id and ("free" in supporter_id.lower() or "vip" in supporter_id.lower()):
            reject("retired-supporter-product-id")
        if all_device_id and ("free" in all_device_id.lower() or "vip" in all_device_id.lower()):
            reject("retired-all-device-product-id")
        listing_id = text(item["listingId"], "listing-id", nullable=True)
        supporter_dossier = text(
            item["supporterEvidenceDossier"], "supporter-evidence-dossier", nullable=True
        )
        all_device_dossier = text(
            item["allDeviceEvidenceDossier"], "all-device-evidence-dossier", nullable=True
        )
        pending = item["pendingEvidence"]
        allowed = COMMON_EVIDENCE | PLATFORM_EVIDENCE[identifier]
        if (
            not isinstance(pending, list)
            or len(pending) != len(set(pending))
            or not set(pending).issubset(allowed)
        ):
            reject("pending-evidence:" + identifier)
        supporter_pending = set(pending) - ALL_DEVICE_ONLY
        windows_identity = platform != "windows" or all(
            value is not None for value in (package, publisher, store_package)
        )
        supporter_ready = (
            listing_id is not None
            and supporter_id is not None
            and supporter_dossier is not None
            and not supporter_pending
            and windows_identity
        )
        all_device_ready = (
            supporter_ready
            and all_device_id is not None
            and all_device_dossier is not None
            and not pending
        )
        if item["submissionReady"] is not supporter_ready:
            reject("supporter-readiness:" + identifier)
        if item["allDeviceSaleReady"] is not all_device_ready:
            reject("all-device-readiness:" + identifier)
        if supporter_dossier is not None and not supporter_ready:
            reject("premature-supporter-evidence-dossier:" + identifier)
        if all_device_dossier is not None and not all_device_ready:
            reject("premature-all-device-evidence-dossier:" + identifier)
        store_bindings = []
        try:
            if supporter_ready:
                assert supporter_dossier is not None
                store_bindings.append(validate_grant_dossier(
                    item, "supporter", supporter_dossier, evidence_root, allowed, commercial
                ))
            if all_device_ready:
                assert all_device_dossier is not None
                store_bindings.append(validate_grant_dossier(
                    item, "all-device", all_device_dossier, evidence_root, allowed, commercial
                ))
            if len(store_bindings) == 2:
                require_common_target(store_bindings)
                require_common_mac_companion(store_bindings, expected_count=2)
        except (StorefrontEvidenceError, StorefrontReadinessError) as error:
            reject("evidence:%s:%s" % (identifier, error.code))
        validated_bindings.extend(store_bindings)
        store_pending_count += int(not all_device_ready)
        validate_listing_copy(platform, pending, supporter_ready)
        validate_review_notes(item["reviewNotes"], review_notes, platform, supporter_ready)

    try:
        require_common_mac_companion(validated_bindings)
    except StorefrontEvidenceError as error:
        reject("evidence:cross-storefront:" + error.code)

    companions = data["companions"]
    if not isinstance(companions, list) or len(companions) != 1:
        reject("companions")
    companion = companions[0]
    if not isinstance(companion, dict):
        reject("companion")
    exact_keys(
        companion,
        {"id", "platform", "packageId", "artifact", "salesModel", "evidenceDossier",
         "submissionReady", "pendingEvidence"},
        "companion",
    )
    if (
        companion["id"], companion["platform"], companion["packageId"],
        companion["artifact"], companion["salesModel"],
    ) != (
        "developer-id-macos-companion", "macos", identities["macos"],
        "developer-id-notarized-app", "licensed-companion",
    ):
        reject("companion-shape")
    companion_pending = companion["pendingEvidence"]
    if (
        not isinstance(companion_pending, list)
        or len(companion_pending) != len(set(companion_pending))
        or not set(companion_pending).issubset(COMPANION_EVIDENCE)
    ):
        reject("companion-pending")
    companion_dossier = text(companion["evidenceDossier"], "companion-dossier", nullable=True)
    companion_ready = not companion_pending and companion_dossier is not None
    if companion["submissionReady"] is not companion_ready:
        reject("companion-readiness")
    if companion_ready:
        assert companion_dossier is not None
        try:
            validate_companion_dossier(
                companion, companion_dossier, evidence_root,
                COMPANION_EVIDENCE, validated_bindings,
            )
        except (StorefrontEvidenceError, StorefrontReadinessError) as error:
            reject("evidence:mac-companion:" + error.code)
    store_pending_count += int(not companion_ready)

    service = data["customRequestService"]
    if not isinstance(service, dict):
        reject("custom-service")
    try:
        custom_ready = validate_requirement_service_policy(
            service, evidence_root, CUSTOM_SERVICE_EVIDENCE
        )
    except StorefrontReadinessError as error:
        reject("custom-service:" + error.code)

    if require_ready and store_pending_count:
        reject("external-store-evidence-incomplete")
    if require_service_ready and not custom_ready:
        reject("external-service-evidence-incomplete")
    print("standard_storefronts:PASS:28-68-grants:666-service:no-free:external-evidence-pending")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--require-ready", action="store_true")
    parser.add_argument("--require-service-ready", action="store_true")
    parser.add_argument("--evidence-root", type=Path)
    args = parser.parse_args()
    return validate(args.require_ready, args.evidence_root, args.require_service_ready)


if __name__ == "__main__":
    raise SystemExit(main())
