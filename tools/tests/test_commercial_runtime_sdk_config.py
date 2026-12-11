"""G2 C1-L2 SDK 1.3 configuration successor checks."""

import base64
import copy
import importlib.util
import json
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "sdk_builder_config", ROOT / "tools/commercial_runtime_sdk.py"
)
SDK = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SDK)


class RuntimeConfigSuccessorTests(unittest.TestCase):
    def setUp(self):
        self.pin = json.loads(SDK.PIN.read_text())
        self.package_set = json.loads(SDK.PACKAGE_SET.read_text())
        self.config = json.loads(SDK.CONFIG_SUCCESSOR.read_text())

    def validate(self, config=None, package_set=None, pin=None):
        return SDK.validate_config_successor(
            config or self.config, pin or self.pin, package_set or self.package_set
        )

    def operator(self, platform="macos", environment="production"):
        entry = next(
            item for item in self.config["directLicenseV2"]
            if item["platform"] == platform
        )
        return entry["operatorConfigs"][environment]

    def test_successor_selects_only_mac_android_and_keeps_release_locked(self):
        summary = self.validate()
        self.assertEqual(summary, {
            "direct": ["android", "macos"],
            "environments": ["production", "sandbox"],
            "deferred": ["windows", "harmonyos", "ipados", "linux"],
            "productionReleaseEligibleDirections": [],
            "status": "SOURCE_ADOPTION_ONLY_NOT_RELEASE_CONFIGURATION",
        })
        encoded = json.dumps(self.config["directLicenseV2"])
        self.assertNotIn('"device"', encoded)
        self.assertNotIn("/v1/grants/refresh", encoded)
        self.assertEqual(
            self.config["productionAvailability"]["releaseEligibleDirections"], []
        )

    def test_direct_license_requires_sdk_1_3_and_sc_license_v2(self):
        config = copy.deepcopy(self.config)
        config["directLicenseV2"][0]["operatorConfigs"]["production"]["sdk"]["version"] = "1.1.0"
        with self.assertRaisesRegex(ValueError, "config-macos-production-value"):
            self.validate(config=config)
        config = copy.deepcopy(self.config)
        config["directLicenseV2"][1]["operatorConfigs"]["sandbox"]["licenseV2Trust"][
            "tokenType"
        ] = "SC-LICENSE-v1"
        with self.assertRaisesRegex(ValueError, "config-android-sandbox-value"):
            self.validate(config=config)

    def test_static_operator_rejects_injected_or_missing_device_boundary(self):
        config = copy.deepcopy(self.config)
        self.operator_from(config, "android", "production")["device"] = {
            "installationId": "inspection-placeholder"
        }
        with self.assertRaisesRegex(ValueError, "config-android-production-keys"):
            self.validate(config=config)

    def test_production_and_sandbox_trust_are_exactly_isolated(self):
        config = copy.deepcopy(self.config)
        production = self.operator_from(config, "macos", "production")
        production["licenseV2Trust"] = copy.deepcopy(
            self.operator("macos", "sandbox")["licenseV2Trust"]
        )
        with self.assertRaisesRegex(ValueError, "config-macos-production-value"):
            self.validate(config=config)
        config = copy.deepcopy(self.config)
        self.operator_from(config, "android", "sandbox")["serviceOrigin"] = (
            "https://commercial.geminihe.org"
        )
        with self.assertRaisesRegex(ValueError, "config-android-sandbox-value"):
            self.validate(config=config)

    def test_public_key_is_exact_not_shape_only(self):
        config = copy.deepcopy(self.config)
        replacement = base64.urlsafe_b64encode(b"\x04" + b"\x00" * 64).decode().rstrip("=")
        self.operator_from(config, "macos", "production")["licenseV2Trust"][
            "verificationKeys"
        ][0]["publicKeySec1Base64Url"] = replacement
        with self.assertRaisesRegex(ValueError, "config-macos-production-value"):
            self.validate(config=config)

    def test_policy_audience_and_inspection_window_cannot_drift(self):
        config = copy.deepcopy(self.config)
        trust = self.operator_from(config, "android", "production")["licenseV2Trust"]
        trust["audience"] = "com.superconnect.mac"
        with self.assertRaisesRegex(ValueError, "config-android-production-value"):
            self.validate(config=config)
        config = copy.deepcopy(self.config)
        config["verificationKeyWindow"]["status"] = "APPROVED_FOR_RELEASE"
        with self.assertRaisesRegex(ValueError, "config-key-window-value"):
            self.validate(config=config)

    def test_production_availability_cannot_use_internal_evidence(self):
        config = copy.deepcopy(self.config)
        config["productionAvailability"]["releaseEligibleDirections"] = ["android>macos"]
        config["productionAvailability"]["result"] = "AVAILABLE"
        with self.assertRaisesRegex(ValueError, "config-production-availability-value"):
            self.validate(config=config)

    def test_deferred_platform_cannot_gain_a_package_silently(self):
        package_set = copy.deepcopy(self.package_set)
        package_set["packages"].append(copy.deepcopy(package_set["packages"][0]))
        package_set["packages"][-1]["id"] = "windows-x64"
        package_set["packages"][-1]["platform"] = "windows"
        with self.assertRaisesRegex(ValueError, "config-package-scope"):
            self.validate(package_set=package_set)

    def test_source_pin_authority_fields_are_bound_to_the_successor(self):
        fields = (
            "sourceGitSha",
            "sourceTreeSha",
            "authorityGitSha",
            "authorityTreeSha",
            "directionContractPath",
            "directionContractSha256",
            "packageEvidencePath",
            "packageEvidenceSha256",
            "inspectionReceiptSha256",
        )
        for field in fields:
            with self.subTest(field=field):
                pin = copy.deepcopy(self.pin)
                pin[field] = (
                    "different/path.json"
                    if field.endswith("Path")
                    else ("0" * len(pin[field]))
                )
                with self.assertRaisesRegex(ValueError, "config-pin-authority"):
                    self.validate(pin=pin)

    @staticmethod
    def operator_from(config, platform, environment):
        entry = next(
            item for item in config["directLicenseV2"]
            if item["platform"] == platform
        )
        return entry["operatorConfigs"][environment]


if __name__ == "__main__":
    unittest.main()
