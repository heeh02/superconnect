#!/usr/bin/env python3

from __future__ import annotations

import datetime as dt
import hashlib
import sys
import unittest
from copy import deepcopy
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
from ipados_release_identity import (  # noqa: E402
    IPadReleaseIdentityError,
    REQUIRED_CORE_SYMBOLS,
    validate_app_info,
    validate_architectures,
    validate_core_symbols,
    validate_entitlements,
    validate_product_bytes,
    validate_profile,
)


TEAM = "TEAM123456"
BUNDLE = "com.superconnect.ipad"
CERTIFICATE = b"fixture-apple-distribution-certificate"
CERTIFICATE_SHA256 = hashlib.sha256(CERTIFICATE).hexdigest()
NOW = dt.datetime(2026, 8, 17, tzinfo=dt.timezone.utc)


def entitlements() -> dict[str, object]:
    return {
        "application-identifier": f"{TEAM}.{BUNDLE}",
        "com.apple.developer.team-identifier": TEAM,
        "get-task-allow": False,
    }


def profile() -> dict[str, object]:
    return {
        "TeamIdentifier": [TEAM],
        "Entitlements": entitlements(),
        "ExpirationDate": NOW + dt.timedelta(days=30),
        "DeveloperCertificates": [CERTIFICATE],
        "UUID": "12345678-1234-1234-1234-123456789abc",
    }


class IPadReleaseIdentityTests(unittest.TestCase):
    def assert_rejected(self, code: str, action) -> None:  # type: ignore[no-untyped-def]
        with self.assertRaises(IPadReleaseIdentityError) as raised:
            action()
        self.assertEqual(code, raised.exception.code)

    def test_accepts_app_store_distribution_profile(self) -> None:
        validate_app_info({"CFBundleIdentifier": BUNDLE,
                           "CFBundleShortVersionString": "1.0.0",
                           "CFBundleVersion": "1"}, BUNDLE, "1.0.0", "1")
        validate_entitlements(entitlements(), TEAM, BUNDLE)
        validate_profile(profile(), TEAM, BUNDLE, CERTIFICATE_SHA256, now=NOW)

    def test_rejects_bundle_or_version_drift(self) -> None:
        canonical = {"CFBundleIdentifier": BUNDLE,
                     "CFBundleShortVersionString": "1.0.0", "CFBundleVersion": "1"}
        for key, value, code in (
            ("CFBundleIdentifier", "com.example.other", "bundle-identifier"),
            ("CFBundleShortVersionString", "2.0.0", "version-build"),
            ("CFBundleVersion", "2", "version-build"),
        ):
            mutated = dict(canonical)
            mutated[key] = value
            self.assert_rejected(code, lambda value=mutated: validate_app_info(
                value, BUNDLE, "1.0.0", "1"))

    def test_rejects_debug_or_wrong_identity_entitlements(self) -> None:
        for key, value, code in (
            ("get-task-allow", True, "get-task-allow"),
            ("application-identifier", TEAM + ".other", "application-identifier"),
            ("com.apple.developer.team-identifier", "OTHER12345", "team-entitlement"),
        ):
            mutated = entitlements()
            mutated[key] = value
            self.assert_rejected(code, lambda value=mutated: validate_entitlements(value, TEAM, BUNDLE))

    def test_rejects_development_and_enterprise_profiles(self) -> None:
        devices = profile()
        devices["ProvisionedDevices"] = ["device-udid"]
        self.assert_rejected(
            "profile-not-app-store",
            lambda: validate_profile(devices, TEAM, BUNDLE, CERTIFICATE_SHA256, now=NOW),
        )
        enterprise = profile()
        enterprise["ProvisionsAllDevices"] = True
        self.assert_rejected(
            "profile-not-app-store",
            lambda: validate_profile(enterprise, TEAM, BUNDLE, CERTIFICATE_SHA256, now=NOW),
        )

    def test_rejects_expired_profile(self) -> None:
        expired = profile()
        expired["ExpirationDate"] = NOW - dt.timedelta(seconds=1)
        self.assert_rejected(
            "profile-expired",
            lambda: validate_profile(expired, TEAM, BUNDLE, CERTIFICATE_SHA256, now=NOW),
        )

    def test_rejects_profile_certificate_or_team_drift(self) -> None:
        wrong_certificate = profile()
        wrong_certificate["DeveloperCertificates"] = [b"other"]
        self.assert_rejected(
            "profile-certificate",
            lambda: validate_profile(
                wrong_certificate, TEAM, BUNDLE, CERTIFICATE_SHA256, now=NOW
            ),
        )
        wrong_team = deepcopy(profile())
        wrong_team["TeamIdentifier"] = ["OTHER12345"]
        self.assert_rejected(
            "profile-team",
            lambda: validate_profile(wrong_team, TEAM, BUNDLE, CERTIFICATE_SHA256, now=NOW),
        )

    def test_requires_thin_device_binary_and_canonical_core_symbols(self) -> None:
        validate_architectures("arm64\n")
        validate_core_symbols("\n".join("000 T _" + value for value in REQUIRED_CORE_SYMBOLS))
        for invalid in ("x86_64", "arm64 x86_64", ""):
            self.assert_rejected(
                "executable-architecture", lambda value=invalid: validate_architectures(value))
        missing = sorted(REQUIRED_CORE_SYMBOLS)[1:]
        self.assert_rejected(
            "core-symbols", lambda: validate_core_symbols(
                "\n".join("000 T _" + value for value in missing)))

    def test_rejects_unfinished_or_retired_product_tokens(self) -> None:
        validate_product_bytes(b"MachO SuperconnectIPad standard")
        for token in (b"IPadScreenCaptureSource", b"IPadBonjourDiscovery", b"PaywallCard",
                      b"SC_FREE_GUI_COMPOSITION", b"vip_composition"):
            self.assert_rejected(
                "forbidden-product-token", lambda value=token: validate_product_bytes(value))


if __name__ == "__main__":
    unittest.main()
