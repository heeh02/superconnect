#!/usr/bin/env python3

import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from tools.no_transform_static_server import NoTransformHandler


class NoTransformStaticServerTests(unittest.TestCase):
    def test_handler_owns_required_security_headers(self) -> None:
        source = __import__("inspect").getsource(NoTransformHandler.end_headers)
        for value in ("no-transform", "nosniff", "no-referrer"):
            self.assertIn(value, source)


if __name__ == "__main__": unittest.main()
