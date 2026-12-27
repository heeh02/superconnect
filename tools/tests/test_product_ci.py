#!/usr/bin/env python3
"""Regression coverage for the public build recipe's permission and failure boundaries."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("toolchain_lock", ROOT / "tools/check-toolchain-lock.py")
POLICY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(POLICY)


class ProductCIPolicyTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.workflow = (ROOT / ".github/workflows/product-ci.yml").read_text()
        cls.pins = json.loads((ROOT / "release/TOOLCHAINS.lock.json").read_text())["components"]["githubActions"]["actions"]

    def reject(self, text):
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            POLICY.validate_product_workflow(text, self.pins)

    def test_public_build_recipe_is_accepted(self):
        POLICY.validate_product_workflow(self.workflow, self.pins)

    def test_write_permissions_are_rejected(self):
        self.reject(self.workflow.replace("contents: read", "contents: write"))

    def test_job_permission_override_is_rejected(self):
        self.reject(self.workflow.replace("  portable:\n", "  portable:\n    permissions:\n      contents: write\n"))

    def test_untrusted_privileged_trigger_is_rejected(self):
        self.reject(self.workflow.replace("  workflow_dispatch:\n", "  pull_request_target:\n"))

    def test_automatic_execution_is_rejected(self):
        for event in ("push", "pull_request", "schedule"):
            with self.subTest(event=event):
                self.reject(self.workflow.replace("  workflow_dispatch:\n", f"  workflow_dispatch:\n  {event}:\n"))

    def test_credential_persistence_is_rejected(self):
        self.reject(self.workflow.replace("persist-credentials: false", "persist-credentials: true", 1))

    def test_mutable_action_reference_is_rejected(self):
        self.reject(self.workflow.replace(self.pins["actions/checkout"], "v4", 1))

    def test_ignored_test_failure_is_rejected(self):
        self.reject(self.workflow.replace("  portable:\n", "  portable:\n    continue-on-error: true\n"))

    def test_production_secret_or_owned_runner_is_rejected(self):
        self.reject(self.workflow + "\n# metadata\nenv:\n  KEY: ${{ secrets.RELEASE_KEY }}\n")
        self.reject(self.workflow.replace("runs-on: ubuntu-24.04", "runs-on: self-hosted", 1))

    def test_unlisted_runner_and_event_are_rejected(self):
        self.reject(self.workflow.replace("runs-on: windows-2022", "runs-on: custom-runner"))
        self.reject(self.workflow.replace("  workflow_dispatch:\n", "  workflow_dispatch:\n  repository_dispatch:\n"))

    def test_extra_top_level_permission_is_rejected(self):
        self.reject(self.workflow.replace("  contents: read\n", "  contents: read\n  checks: write\n"))


if __name__ == "__main__":
    unittest.main()
