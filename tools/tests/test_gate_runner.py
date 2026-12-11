#!/usr/bin/env python3
"""Compatibility smoke tests for the stable gate-runner facade."""

from __future__ import annotations

import inspect
from pathlib import Path
import unittest

from gate_runner_test_support import RUNNER


class GateRunnerApiTests(unittest.TestCase):
    def test_verify_receipt_requires_keyword_target(self) -> None:
        signature = inspect.signature(RUNNER.verify_receipt)
        target = signature.parameters["expected_target"]
        self.assertEqual(inspect.Parameter.KEYWORD_ONLY, target.kind)
        self.assertIs(inspect.Parameter.empty, target.default)
        with self.assertRaises(TypeError):
            RUNNER.verify_receipt(Path("repo"), Path("result.json"))

    def test_cli_entrypoint_exports_remain_available(self) -> None:
        for name in (
            "build_parser",
            "load_manifest",
            "main",
            "run_gates",
            "verify_receipt",
        ):
            self.assertTrue(callable(getattr(RUNNER, name)))


if __name__ == "__main__":
    unittest.main()
