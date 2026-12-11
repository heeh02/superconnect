#!/usr/bin/env python3
"""Validate direct-distribution and SC-EMAIL-ACTIVATION-v1 authority."""

from __future__ import annotations

from typing import Any, Callable


Require = Callable[[bool, str], None]


def validate_acquisition_and_activation(value: dict[str, Any], require: Require) -> None:
    acquisition = value.get("acquisition")
    require(isinstance(acquisition, dict), "acquisition")
    require(
        acquisition.get("storeApps") == "zero-capability-acquisition-shell",
        "store-acquisition-model",
    )
    require(
        acquisition.get("macos") == "developer-id-notarized-direct-download",
        "mac-acquisition-model",
    )
    require(
        acquisition.get("windows") == "trusted-signed-direct-download",
        "windows-acquisition-model",
    )
    require(
        acquisition.get("directPlatforms") == ["macos", "windows", "android"],
        "direct-platforms",
    )
    require(
        acquisition.get("androidDirectDistribution")
        == "explicit-direct-apk-only-store-build-remains-appgallery-only",
        "android-direct-distribution",
    )
    require(
        acquisition.get("directCheckout") == "approved-provider-server-verification",
        "direct-checkout-authority",
    )
    require(
        acquisition.get("accountActivation") == "SC-EMAIL-ACTIVATION-v1",
        "email-activation-contract",
    )

    activation = value.get("accountActivation")
    require(isinstance(activation, dict), "account-activation")
    require(
        set(activation) == {
            "contract",
            "requestCodeRoute",
            "verifyCodeRoute",
            "authorizationScheme",
            "codeFormat",
            "codeLifetimeSeconds",
            "sessionLifetimeSeconds",
            "maximumVerificationAttempts",
            "minimumResendSeconds",
            "genericRequestResponse",
            "accountSubject",
            "unlockRule",
            "portableBoundary",
            "authority",
        },
        "account-activation-keys",
    )
    expected = {
        "contract": "SC-EMAIL-ACTIVATION-v1",
        "requestCodeRoute": "/v1/account/email/code",
        "verifyCodeRoute": "/v1/account/email/session",
        "authorizationScheme": "Bearer",
        "codeFormat": "six-digit-decimal",
        "codeLifetimeSeconds": 600,
        "sessionLifetimeSeconds": 900,
        "maximumVerificationAttempts": 5,
        "minimumResendSeconds": 60,
        "genericRequestResponse": True,
        "accountSubject": "deployment-keyed-opaque-email-subject",
        "unlockRule": (
            "email-session-plus-provider-verified-payment-plus-device-proof-plus-signed-grant"
        ),
        "portableBoundary": (
            "email-code-address-session-payment-and-order-facts-forbidden-from-core-proto-and-"
            "peer-capabilities"
        ),
        "authority": "commercial/EMAIL-ACTIVATION-SPEC.md",
    }
    for key, expected_value in expected.items():
        require(activation.get(key) == expected_value, f"account-activation:{key}")
