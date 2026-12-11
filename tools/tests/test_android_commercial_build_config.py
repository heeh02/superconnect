#!/usr/bin/env python3
"""Static contract for Android non-secret production commercial resource injection."""

from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[2]
GRADLE = ROOT / "android/app/build.gradle.kts"
BUILDER = ROOT / "android/build-apk.sh"


class AndroidCommercialBuildConfigTests(unittest.TestCase):
    def test_three_facts_are_atomic_and_bound_to_resources(self) -> None:
        gradle = GRADLE.read_text(encoding="utf-8")
        for value in (
            "scCommercialServiceOrigin", "scCommercialLicenseIssuer",
            "scCommercialLicensePublicKey", "sc_commercial_service_origin",
            "sc_commercial_license_issuer", "sc_commercial_license_public_key",
        ):
            self.assertIn(value, gradle)
        self.assertIn("commercialValues.all { it == null }", gradle)
        self.assertIn("commercialValues.all { !it.isNullOrBlank() }", gradle)
        self.assertRegex(gradle, re.compile(r"https://\[A-Za-z0-9\.\-\]"))
        self.assertIn("[A-Za-z0-9_-]{87}", gradle)
        self.assertIn('commercialEnvironment in setOf("staging", "production")', gradle)
        self.assertIn('configuredPurchaseChannel in setOf("appgallery-store", "approved-direct-apk")', gradle)
        self.assertIn('configuredPurchaseChannel == "approved-direct-apk"', gradle)
        self.assertIn('"sc-store-no-external-checkout"', gradle)
        self.assertNotIn(
            "production direct checkout configuration cannot enter the AppGallery channel", gradle
        )

    def test_builder_maps_only_non_secret_public_facts(self) -> None:
        builder = BUILDER.read_text(encoding="utf-8")
        for variable in (
            "SC_COMMERCIAL_SERVICE_ORIGIN", "SC_COMMERCIAL_LICENSE_ISSUER",
            "SC_COMMERCIAL_LICENSE_PUBLIC_KEY",
            "SC_COMMERCIAL_ENVIRONMENT",
        ):
            self.assertIn(variable, builder)
        for forbidden in ("PADDLE_API_KEY", "RESEND_API_KEY", "LICENSE_SIGNING_SCALAR"):
            self.assertNotIn(forbidden, builder)

    def test_configured_runtime_projects_account_ready_lock_reason(self) -> None:
        runtime = (ROOT / "android/app/src/main/kotlin/com/superconnect/receiver/CommercialAuthorizationRuntime.kt").read_text()
        view = (ROOT / "android/app/src/main/kotlin/com/superconnect/receiver/CommercialAccessGate.kt").read_text()
        self.assertIn("CommercialActivationLockReason.AwaitingAccount", runtime)
        self.assertIn("等待账号验证：请输入邮箱获取验证码", view)


if __name__ == "__main__":
    unittest.main()
