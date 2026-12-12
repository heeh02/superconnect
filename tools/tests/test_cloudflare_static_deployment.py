#!/usr/bin/env python3
"""Checks for the reproducible Cloudflare static-site upload directory."""

from __future__ import annotations

import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from cloudflare_static_deployment import (  # noqa: E402
    DeploymentError,
    generate,
    validate_deployment,
)
from privacy_support_pack import generate_pack  # noqa: E402


class CloudflareStaticDeploymentTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-cloudflare-static.")
        self.root = Path(self.temporary.name)
        self.pack = self.root / "pack"
        generate_pack(
            self.pack,
            "https://superconnect.geminihe.org/",
            "support@superconnect.geminihe.org",
        )

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def test_generate_and_validate_exact_upload_directory(self) -> None:
        deployment = self.root / "deployment"
        generated = generate(self.pack, deployment)
        self.assertEqual(generated, validate_deployment(deployment, self.pack))
        headers = (deployment / "_headers").read_text(encoding="utf-8")
        self.assertIn("X-Content-Type-Options: nosniff", headers)
        self.assertIn("X-Robots-Tag: noindex, nofollow, noarchive", headers)
        self.assertNotIn("_headers", (self.pack / "site-manifest.json").read_text())

    def test_tampered_asset_or_headers_fail(self) -> None:
        asset = self.root / "asset-drift"
        generate(self.pack, asset)
        (asset / "index.html").write_text("changed\n", encoding="utf-8")
        with self.assertRaisesRegex(DeploymentError, "deployment:pack-drift:index.html"):
            validate_deployment(asset, self.pack)

        headers = self.root / "header-drift"
        generate(self.pack, headers)
        (headers / "_headers").write_text("/*\n", encoding="utf-8")
        with self.assertRaisesRegex(DeploymentError, "deployment:headers-drift"):
            validate_deployment(headers, self.pack)

    def test_extra_directory_and_symlink_are_rejected(self) -> None:
        deployment = self.root / "exact"
        generate(self.pack, deployment)
        (deployment / "unexpected").mkdir()
        with self.assertRaisesRegex(DeploymentError, "deployment:exact-set"):
            validate_deployment(deployment, self.pack)
        (deployment / "unexpected").rmdir()
        (deployment / "redirect").symlink_to(self.pack)
        with self.assertRaisesRegex(DeploymentError, "deployment:exact-set"):
            validate_deployment(deployment, self.pack)

    def test_existing_output_is_not_replaced(self) -> None:
        output = self.root / "existing"
        output.mkdir()
        with self.assertRaisesRegex(DeploymentError, "output:exists"):
            generate(self.pack, output)


if __name__ == "__main__":
    unittest.main()
