"""Commercial identity primitives for typed storefront evidence v3."""

from __future__ import annotations

import re
from typing import Any, Iterable, NoReturn


PLATFORMS = {"harmonyos", "android", "ipados", "windows"}
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
IDENTIFIER_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:+-]*$")


class StorefrontEvidenceError(Exception):
    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


def fail(code: str) -> NoReturn:
    raise StorefrontEvidenceError(code)


def keys(value: dict[str, Any], expected: Iterable[str], code: str) -> None:
    if set(value) != set(expected):
        fail(code)


def text(value: Any, code: str, *, identifier: bool = False) -> str:
    if not isinstance(value, str) or not value or value.strip() != value:
        fail(code)
    if identifier and not IDENTIFIER_RE.fullmatch(value):
        fail(code)
    return value


def nullable_text(value: Any, code: str, *, identifier: bool = False) -> str | None:
    if value is None:
        return None
    return text(value, code, identifier=identifier)


def sha256(value: Any, code: str) -> str:
    result = text(value, code)
    if not SHA256_RE.fullmatch(result):
        fail(code)
    return result


def package_identity(value: Any, code: str) -> dict[str, str | None]:
    if not isinstance(value, dict):
        fail(code)
    keys(value, ("packageId", "publisherId", "storeProductId"), code + "-fields")
    return {
        "packageId": nullable_text(value["packageId"], code + ":package-id"),
        "publisherId": nullable_text(value["publisherId"], code + ":publisher-id"),
        "storeProductId": nullable_text(value["storeProductId"], code + ":store-product-id"),
    }


def validate_ready_identity(identity: Any) -> dict[str, Any]:
    if not isinstance(identity, dict):
        fail("identity")
    keys(
        identity,
        (
            "id", "platform", "packageIdentity", "listingId", "storefront", "contractId",
            "offerId", "grant", "salesModel", "currency", "priceMinor",
            "priceObservationSha256", "productId",
        ),
        "identity-fields",
    )
    identifier = text(identity["id"], "identity-id", identifier=True)
    platform = text(identity["platform"], "platform", identifier=True)
    if platform not in PLATFORMS:
        fail("platform")
    package = package_identity(identity["packageIdentity"], "package")
    listing = text(identity["listingId"], "listing", identifier=True)
    storefront = text(identity["storefront"], "storefront", identifier=True)
    expected_storefront = {
        "harmonyos": "appgallery",
        "android": "appgallery",
        "ipados": "app-store",
        "windows": "microsoft-store",
    }[platform]
    if storefront != expected_storefront or identity["contractId"] != "SC-COMMERCIAL-OFFERINGS-v1":
        fail("commercial-identity")
    offer = text(identity["offerId"], "offer-id", identifier=True)
    grant = text(identity["grant"], "grant", identifier=True)
    sales_model = text(identity["salesModel"], "sales-model", identifier=True)
    expected_offer = {
        # Historical receipts remain readable; current release readiness separately
        # binds the observed amount to the current commercial authority.
        "supporter": ("supporter-6", (600, 2800)),
        "all-device": ("all-device-66", (6600, 6800)),
    }.get(grant)
    if (
        expected_offer is None
        or offer != expected_offer[0]
        or sales_model != "one-time-digital-grant"
        or identity["currency"] != "CNY"
        or identity["priceMinor"] not in expected_offer[1]
    ):
        fail("commercial-identity")
    price_observation = sha256(identity["priceObservationSha256"], "price-observation")
    if price_observation == "0" * 64:
        fail("price-observation")
    product_id = text(identity["productId"], "product-id", identifier=True)
    if package["packageId"] is None:
        fail("windows-package-identity" if platform == "windows" else "package-id")
    if platform == "windows" and any(
        package[field] is None for field in ("publisherId", "storeProductId")
    ):
        fail("windows-package-identity")
    return {
        "id": identifier,
        "platform": platform,
        "packageIdentity": package,
        "listingId": listing,
        "storefront": storefront,
        "contractId": identity["contractId"],
        "offerId": offer,
        "grant": grant,
        "salesModel": sales_model,
        "currency": identity["currency"],
        "priceMinor": identity["priceMinor"],
        "priceObservationSha256": price_observation,
        "productId": product_id,
    }


def validate_companion_identity(identity: Any) -> dict[str, Any]:
    if not isinstance(identity, dict):
        fail("companion-identity")
    keys(
        identity,
        ("id", "platform", "packageIdentity", "listingId", "salesModel"),
        "companion-identity-fields",
    )
    package = package_identity(identity["packageIdentity"], "companion-package")
    if (
        identity["id"] != "developer-id-macos-companion"
        or identity["platform"] != "macos"
        or identity["listingId"] is not None
        or identity["salesModel"] != "licensed-companion"
        or package["packageId"] is None
        or package["publisherId"] is not None
        or package["storeProductId"] is not None
    ):
        fail("companion-identity")
    return {
        "id": identity["id"],
        "platform": identity["platform"],
        "packageIdentity": package,
        "listingId": None,
        "salesModel": identity["salesModel"],
    }
