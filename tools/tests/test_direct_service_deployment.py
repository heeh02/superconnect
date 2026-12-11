#!/usr/bin/env python3
"""Deployment bundle contract for the direct paid licence service."""

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
DEPLOY = ROOT / "services/licensing/deploy"


class DirectServiceDeploymentTests(unittest.TestCase):
    def test_template_has_all_public_contract_fields_and_no_secret_values(self) -> None:
        value = json.loads((DEPLOY / "direct-service.production.template.json").read_text())
        self.assertEqual("SC-DIRECT-SERVICE-PRODUCTION-v1", value["contract"])
        self.assertEqual({
            "com.superconnect.mac",
            "com.superconnect.receiver",
            "com.superconnect.windows",
            "com.superconnect.ipad",
            "com.superconnect.harmony",
        }, set(value["allowedAudiences"]))
        self.assertTrue(value["supporterPriceId"].startswith("REPLACE_WITH"))
        self.assertTrue(value["allDevicePriceId"].startswith("REPLACE_WITH"))
        for forbidden in ("paddleApiKey", "resendApiKey", "licenseSigningScalar", "tlsPrivateKey"):
            self.assertNotIn(forbidden, value)

    def test_prepare_creates_only_owner_private_empty_secret_slots(self) -> None:
        with tempfile.TemporaryDirectory(prefix="sc-direct-deploy-") as directory:
            root = Path(directory)
            config, secrets = root / "direct.json", root / "secrets"
            completed = subprocess.run(
                ["bash", str(DEPLOY / "prepare-direct-service.sh"),
                 str(DEPLOY / "direct-service.production.template.json"), str(config), str(secrets)],
                capture_output=True, text=True, check=False,
            )
            self.assertEqual(0, completed.returncode, completed.stderr)
            self.assertEqual(0o700, secrets.stat().st_mode & 0o777)
            self.assertEqual(0o600, config.stat().st_mode & 0o777)
            files = list(secrets.iterdir())
            self.assertEqual(7, len(files))
            self.assertIn("paddle-notification-secret", {path.name for path in files})
            self.assertTrue(all(path.stat().st_size == 0 and path.stat().st_mode & 0o777 == 0o600 for path in files))

    def test_systemd_unit_runs_check_before_start_and_limits_writes(self) -> None:
        unit = (DEPLOY / "superconnect-license-service.service").read_text()
        self.assertIn("ExecStartPre=", unit)
        self.assertIn(" --check ", unit)
        self.assertIn("ProtectSystem=strict", unit)
        self.assertIn("ReadWritePaths=/var/lib/superconnect", unit)
        self.assertNotIn("Environment=", unit)


if __name__ == "__main__": unittest.main()
