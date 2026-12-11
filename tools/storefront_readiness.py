#!/usr/bin/env python3
"""Grant-specific readiness composition for paid Standard storefronts."""

from __future__ import annotations

from pathlib import Path
from typing import Any, Mapping, NoReturn

from service_evidence import (
    ServiceEvidenceError,
    public_url as validate_service_public_url,
    validate_service_dossier,
)
from storefront_evidence import (
    DossierBinding,
    require_common_mac_companion,
    validate_artifact_dossier,
    validate_dossier,
)


STOREFRONTS = {
    "harmonyos": "appgallery",
    "android": "appgallery",
    "ipados": "app-store",
    "windows": "microsoft-store",
}
TRANSACTION_EVIDENCE = {
    "paid-test-purchase",
    "paid-test-restore",
    "paid-test-refund",
    "paid-test-revoke",
    "paid-test-install",
    "paid-test-upgrade",
}
POLICY_LIFECYCLE_EVIDENCE = {
    "supporter-purchase-restore-refund-revoke",
    "all-device-purchase-restore-refund-revoke",
    "install-and-upgrade",
}


class StorefrontReadinessError(Exception):
    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


def fail(code: str) -> NoReturn:
    raise StorefrontReadinessError(code)


def validate_commercial_contract(
    product: Mapping[str, Any], commercial: Mapping[str, Any]
) -> None:
    if commercial.get("contractId") != "SC-COMMERCIAL-OFFERINGS-v1":
        fail("commercial-contract")
    offers = {offer.get("id"): offer for offer in commercial.get("offerings", [])}
    if [
        (offer["id"], offer["priceMinor"], offer["runtimeGrant"])
        for offer in product["offers"]
    ] != [
        ("supporter-6", offers.get("supporter-6", {}).get("priceMinor"), "supporter"),
        ("all-device-66", offers.get("all-device-66", {}).get("priceMinor"), "all-device"),
    ]:
        fail("commercial-offer-drift")
    service = product["externalService"]
    source = offers.get("custom-request-666", {})
    if (
        service.get("id") != "custom-request-666"
        or service.get("priceMinor") != source.get("priceMinor")
        or service.get("runtimeGrant") is not None
        or service.get("saleChannel") != "separate-service-contract"
    ):
        fail("custom-service-drift")


def required_categories(allowed: set[str], grant: str) -> set[str]:
    required = set(allowed) - POLICY_LIFECYCLE_EVIDENCE
    if grant == "supporter":
        required -= {
            "all-device-direction-evidence",
            "all-device-purchase-restore-refund-revoke",
        }
    elif grant == "all-device":
        required.discard("supporter-purchase-restore-refund-revoke")
    else:
        fail("grant")
    return required | TRANSACTION_EVIDENCE


def _planned_product(
    authority: Mapping[str, Any], platform: str, storefront: str
) -> Mapping[str, Any]:
    products = authority.get("plannedStoreProducts")
    if not isinstance(products, list):
        fail("commercial-products")
    matches = [
        product for product in products
        if isinstance(product, dict)
        and product.get("platform") == platform
        and product.get("storefront") == storefront
    ]
    if len(matches) != 1:
        fail("commercial-product")
    product = matches[0]
    if product.get("pricePointStatus") != "VERIFIED":
        fail("price-point-unverified")
    return product


def expected_identity(
    item: Mapping[str, Any], grant: str, authority: Mapping[str, Any]
) -> dict[str, Any]:
    platform = item["platform"]
    storefront = STOREFRONTS.get(platform)
    if storefront is None:
        fail("platform")
    product = _planned_product(authority, platform, storefront)
    if grant == "supporter":
        offer_id = "supporter-6"
        price_minor = 2800
        product_field = "supporterProductId"
        observation_field = "supporterPriceObservationSha256"
        policy_product_field = "supporter6"
    elif grant == "all-device":
        offer_id = "all-device-66"
        price_minor = 6800
        product_field = "allDeviceProductId"
        observation_field = "allDevicePriceObservationSha256"
        policy_product_field = "allDevice66"
    else:
        fail("grant")
    product_id = product.get(product_field)
    observation = product.get(observation_field)
    if item["productIds"].get(policy_product_field) != product_id:
        fail("product-authority")
    return {
        "id": item["id"] + "-" + grant,
        "platform": platform,
        "packageIdentity": {
            "packageId": item["packageId"],
            "publisherId": item["publisherId"],
            "storeProductId": item["storePackageId"],
        },
        "listingId": item["listingId"],
        "storefront": storefront,
        "contractId": "SC-COMMERCIAL-OFFERINGS-v1",
        "offerId": offer_id,
        "grant": grant,
        "salesModel": "one-time-digital-grant",
        "currency": "CNY",
        "priceMinor": price_minor,
        "priceObservationSha256": observation,
        "productId": product_id,
    }


def validate_grant_dossier(
    item: Mapping[str, Any],
    grant: str,
    dossier_path: str,
    evidence_root: Path | None,
    allowed_categories: set[str],
    commercial_authority: Mapping[str, Any],
) -> DossierBinding:
    if evidence_root is None:
        fail("evidence-root-required")
    return validate_dossier(
        dossier_path,
        evidence_root,
        expected_identity(item, grant, commercial_authority),
        required_categories(allowed_categories, grant),
        expected_storefront=STOREFRONTS[item["platform"]],
        commercial_authority=commercial_authority,
    )


def require_common_target(bindings: list[DossierBinding]) -> None:
    common = {
        (
            binding.target.source_sha,
            binding.target.artifact_sha256,
            binding.target.signer_sha256,
            binding.target.version,
            binding.target.build,
            binding.target.package_id,
        )
        for binding in bindings
    }
    if len(common) > 1:
        fail("target-artifact-binding")


def validate_companion_dossier(
    companion: Mapping[str, Any],
    dossier_path: str,
    evidence_root: Path | None,
    required_categories: set[str],
    storefront_bindings: list[DossierBinding],
) -> None:
    if evidence_root is None:
        fail("evidence-root-required")
    if not storefront_bindings:
        fail("companion-storefront-binding")
    require_common_mac_companion(storefront_bindings)
    identity = {
        "id": companion["id"],
        "platform": companion["platform"],
        "packageIdentity": {
            "packageId": companion["packageId"],
            "publisherId": None,
            "storeProductId": None,
        },
        "listingId": None,
        "salesModel": companion["salesModel"],
    }
    validate_artifact_dossier(
        dossier_path,
        evidence_root,
        identity,
        storefront_bindings[0].mac_companion,
        required_categories,
        dossier_contract="superconnect.mac-companion-evidence.v1",
    )


def validate_requirement_service_policy(
    service: Mapping[str, Any],
    evidence_root: Path | None,
    required_categories: set[str],
) -> bool:
    fields = {
        "id", "priceMinor", "currency", "serviceModel", "saleChannel", "runtimeGrant",
        "publicCheckoutUrl", "publicSupportUrl", "evidenceDossier", "submissionReady",
        "pendingEvidence",
    }
    if set(service) != fields:
        fail("service-fields")
    if (
        service["id"] != "custom-request-666"
        or service["priceMinor"] != 66600
        or service["currency"] != "CNY"
        or service["serviceModel"] != "one-time-feasibility-review"
        or service["saleChannel"] != "separate-service-contract"
        or service["runtimeGrant"] is not None
    ):
        fail("service-policy")
    pending = service["pendingEvidence"]
    if (
        not isinstance(pending, list)
        or len(pending) != len(set(pending))
        or not set(pending).issubset(required_categories)
    ):
        fail("service-pending")

    def optional_text(value: Any, code: str) -> str | None:
        if value is None:
            return None
        if not isinstance(value, str) or not value or value.strip() != value:
            fail(code)
        return value

    checkout = optional_text(service["publicCheckoutUrl"], "service-checkout")
    support = optional_text(service["publicSupportUrl"], "service-support")
    dossier = optional_text(service["evidenceDossier"], "service-dossier")
    try:
        if checkout is not None:
            validate_service_public_url(checkout)
        if support is not None:
            validate_service_public_url(support)
    except ServiceEvidenceError as error:
        fail("service-evidence:" + error.code)
    ready = checkout is not None and support is not None and dossier is not None and not pending
    if service["submissionReady"] is not ready:
        fail("service-readiness")
    if dossier is not None and not ready:
        fail("premature-service-dossier")
    if ready:
        if evidence_root is None:
            fail("evidence-root-required")
        identity = {
            key: service[key] for key in (
                "id", "currency", "priceMinor", "serviceModel", "saleChannel",
                "runtimeGrant", "publicCheckoutUrl", "publicSupportUrl",
            )
        }
        try:
            validate_service_dossier(dossier, evidence_root, identity, required_categories)
        except ServiceEvidenceError as error:
            fail("service-evidence:" + error.code)
    return ready
