"""Validate Store product identity and price-observation state transitions."""

from __future__ import annotations

import re
from collections.abc import Callable
from typing import Any


def validate_planned_products(
    products: Any,
    expected_platforms: set[str],
    require: Callable[[bool, str], None],
) -> None:
    require(isinstance(products, list), "planned-products")
    require(
        {product.get("platform") for product in products} == expected_platforms,
        "planned-platform-set",
    )
    require(len(products) == len(expected_platforms), "planned-platform-duplicate")
    for product in products:
        require(
            set(product)
            == {
                "platform",
                "storefront",
                "supporterProductId",
                "allDeviceProductId",
                "supporterPriceObservationSha256",
                "allDevicePriceObservationSha256",
                "pricePointStatus",
            },
            "planned-product-keys",
        )
        require(product.get("pricePointStatus") in {"UNVERIFIED", "VERIFIED"}, "price-status")
        for key in ("supporterProductId", "allDeviceProductId"):
            product_id = product.get(key)
            require(isinstance(product_id, str) and product_id, f"product-id:{key}")
            require("free" not in product_id.lower(), f"free-product-id:{key}")
            require("vip" not in product_id.lower(), f"vip-product-id:{key}")
            require("666" not in product_id, f"custom-service-store-product:{key}")
        observations = (
            product.get("supporterPriceObservationSha256"),
            product.get("allDevicePriceObservationSha256"),
        )
        valid_observations = all(
            isinstance(digest, str)
            and re.fullmatch(r"[0-9a-f]{64}", digest)
            and digest != "0" * 64
            for digest in observations
        )
        if product["pricePointStatus"] == "VERIFIED":
            require(valid_observations, "verified-price-observation")
        else:
            require(observations == (None, None), "unverified-price-observation")
