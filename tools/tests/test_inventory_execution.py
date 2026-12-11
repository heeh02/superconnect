#!/usr/bin/env python3

from __future__ import annotations

import sys
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from inventory_execution import _contains_path_token  # noqa: E402


class InventoryExecutionTokenTests(unittest.TestCase):
    def test_complete_repository_path_boundaries_match_without_prefix_collision(self) -> None:
        candidate = "commercial/tests/abi_smoke.c"
        for line in (
            'clang "$ROOT/commercial/tests/abi_smoke.c"',
            "commercial/tests/abi_smoke.c",
            "(commercial/tests/abi_smoke.c)",
            "X=commercial/tests/abi_smoke.c; run",
        ):
            with self.subTest(line=line):
                self.assertTrue(_contains_path_token(line, candidate))
        for line in (
            "commercial/tests/abi_smoke.cpp",
            "prefixcommercial/tests/abi_smoke.c",
            ".commercial/tests/abi_smoke.c",
            "commercial/tests/abi_smoke.c/suffix",
            "commercial/tests/abi_smoke.c_suffix",
        ):
            with self.subTest(line=line):
                self.assertFalse(_contains_path_token(line, candidate))

    def test_repeated_invalid_occurrence_does_not_hide_later_complete_token(self) -> None:
        candidate = "tools/check-core-layout.sh"
        line = "x/tools/check-core-layout.sh; tools/check-core-layout.sh"
        self.assertTrue(_contains_path_token(line, candidate))


if __name__ == "__main__":
    unittest.main()
