#!/usr/bin/env python3
from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
from json_schema_structure import SchemaStructureError, load, validate  # noqa: E402


class JsonSchemaStructureTests(unittest.TestCase):
    def test_repository_mobile_schema_is_valid(self):
        validate(ROOT / "qa/contracts/mobile-core-abi-product-behavior-v2.schema.json")

    def test_mac_harmony_submission_schemas_are_valid(self):
        base = ROOT / "release/submission/mac-harmony"
        validate(base / "mac-companion/schema-v1.json")
        validate(base / "harmony/schema-v1.json")

    def test_unknown_keyword_dangling_ref_and_invalid_pattern_fail(self):
        base = {
            "$schema": "https://json-schema.org/draft/2020-12/schema",
            "$id": "https://superconnect.local/fixture.json",
            "type": "object",
            "$defs": {"value": {"type": "string"}},
            "properties": {"value": {"$ref": "#/$defs/value"}},
            "required": ["value"],
        }
        with tempfile.TemporaryDirectory(prefix="sc-schema-structure-") as directory:
            path = Path(directory) / "fixture.json"
            for code, mutate in (
                ("unknown-keyword", lambda value: value.update({"future": True})),
                ("dangling-local-ref", lambda value: value["properties"]["value"].update(
                    {"$ref": "#/$defs/missing"}
                )),
                ("pattern-invalid", lambda value: value["$defs"]["value"].update(
                    {"pattern": "["}
                )),
            ):
                value = json.loads(json.dumps(base))
                mutate(value)
                path.write_text(json.dumps(value), encoding="utf-8")
                with self.subTest(code=code), self.assertRaisesRegex(
                    SchemaStructureError, code
                ):
                    validate(path)

    def test_duplicate_keys_fail_before_schema_walk(self):
        with tempfile.TemporaryDirectory(prefix="sc-schema-duplicate-") as directory:
            path = Path(directory) / "duplicate.json"
            path.write_text('{"$schema":"a","$schema":"b"}', encoding="utf-8")
            with self.assertRaisesRegex(SchemaStructureError, "duplicate-key"):
                load(path)


if __name__ == "__main__":
    unittest.main()
