#!/usr/bin/env python3
"""Narrow source-config contract for the iPadOS production composition."""

import base64
import hashlib
import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
CONFIG_PATH = ROOT / "ipados/App/commercial-license-config.json"
CONFIGURATION_SOURCE = (
    ROOT / "ipados/Sources/SuperconnectIPadAdapter/IPadCommercialLicenseConfiguration.swift"
)
ACCESS_SOURCE = ROOT / "ipados/App/IPadCommercialAccess.swift"

ISSUER = "https://license-superconnect.geminihe.org"
PUBLIC_KEY = (
    "BKi7lXkWEqjWnqhkkN4b8xmrTOXIEgbjlNcClcghnvd2AXPj7HWak8e2BLavCtncqd0-EAPoDQJUxrpxxnCpGWY"
)

# This is deliberately not a second copy of the production configuration.
UNCONFIGURED_FAIL_LOCKED_FIXTURE = {
    "contract": "superconnect.ipados-commercial-license-config.v1",
    "environment": "UNCONFIGURED",
    "issuer": None,
    "audience": "com.superconnect.ipad",
    "grantExchangeUrl": None,
    "storeVerificationUrl": None,
    "emailCodeUrl": None,
    "emailSessionUrl": None,
    "supporterProductId": "com.superconnect.commercial.supporter6.v1",
    "allDeviceProductId": "com.superconnect.commercial.all-device66.v1",
    "verificationKeys": [],
}


class IPadCommercialLicenseConfigTest(unittest.TestCase):
    def test_production_json_is_exact_non_secret_composition(self) -> None:
        value = json.loads(CONFIG_PATH.read_text())
        self.assertEqual(set(value), {
            "contract",
            "environment",
            "issuer",
            "audience",
            "grantExchangeUrl",
            "storeVerificationUrl",
            "emailCodeUrl",
            "emailSessionUrl",
            "supporterProductId",
            "allDeviceProductId",
            "verificationKeys",
        })
        self.assertEqual(value["contract"], "superconnect.ipados-commercial-license-config.v1")
        self.assertEqual(value["environment"], "PRODUCTION")
        self.assertEqual(value["issuer"], ISSUER)
        self.assertEqual(value["audience"], "com.superconnect.ipad")
        self.assertEqual(value["grantExchangeUrl"], f"{ISSUER}/v1/grants/refresh")
        self.assertEqual(value["storeVerificationUrl"], f"{ISSUER}/v1/store/verify")
        self.assertEqual(value["emailCodeUrl"], f"{ISSUER}/v1/account/email/code")
        self.assertEqual(value["emailSessionUrl"], f"{ISSUER}/v1/account/email/session")
        self.assertEqual(
            value["supporterProductId"], "com.superconnect.commercial.supporter6.v1"
        )
        self.assertEqual(
            value["allDeviceProductId"], "com.superconnect.commercial.all-device66.v1"
        )
        self.assertEqual(value["verificationKeys"], [{
            "kid": "license-key-v1",
            "publicKeySEC1Base64URL": PUBLIC_KEY,
        }])
        decoded = base64.urlsafe_b64decode(PUBLIC_KEY + "=" * (-len(PUBLIC_KEY) % 4))
        self.assertEqual(len(decoded), 65)
        self.assertEqual(decoded[0], 4)
        self.assertEqual(
            hashlib.sha256(decoded).hexdigest(),
            "82fc3b3b7fafaa727ee4d12d113c718ecd585bc4892f8b880bef0fa03e361ecf",
        )

    def test_inline_unconfigured_fixture_remains_fail_locked(self) -> None:
        fixture = UNCONFIGURED_FAIL_LOCKED_FIXTURE
        self.assertEqual(fixture["environment"], "UNCONFIGURED")
        self.assertIsNone(fixture["issuer"])
        self.assertIsNone(fixture["grantExchangeUrl"])
        self.assertIsNone(fixture["storeVerificationUrl"])
        self.assertIsNone(fixture["emailCodeUrl"])
        self.assertIsNone(fixture["emailSessionUrl"])
        self.assertEqual(fixture["verificationKeys"], [])
        self.assertNotEqual(fixture["environment"], "PRODUCTION")

        configuration_source = CONFIGURATION_SOURCE.read_text()
        access_source = ACCESS_SOURCE.read_text()
        self.assertIn("case .unconfigured:", configuration_source)
        self.assertIn("value.verificationKeys.isEmpty else", configuration_source)
        self.assertIn("configuration.environment != .unconfigured", access_source)


if __name__ == "__main__":
    unittest.main()
