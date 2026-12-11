#!/usr/bin/env python3
"""Mutation tests for the portable CONTROL binding manifest."""

from __future__ import annotations

import copy
import json
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
GENERATOR = ROOT / "tools/generate-control-envelope-bindings.py"
MANIFEST = ROOT / "proto/control-envelope-types-v1.json"


class ControlEnvelopeBindingsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))

    def assert_manifest_rejected(self, mutate, expected: str) -> None:
        document = copy.deepcopy(self.manifest)
        mutate(document)
        with tempfile.TemporaryDirectory(prefix="sc-control-manifest-") as temporary:
            source = Path(temporary) / "manifest.json"
            source.write_text(json.dumps(document), encoding="utf-8")
            result = subprocess.run(
                [
                    "python3",
                    str(GENERATOR),
                    "--source",
                    str(source),
                    "--check",
                ],
                cwd=ROOT,
                text=True,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                check=False,
            )
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn(expected, result.stdout)

    def test_active_and_legacy_wire_types_must_not_overlap(self) -> None:
        self.assert_manifest_rejected(
            lambda value: value["legacyWireTypes"].append(value["types"][0]["wireType"]),
            "active and legacy control wire types overlap",
        )

    def test_each_bit_table_is_unique_and_portably_in_range(self) -> None:
        for table in ("eventFields", "capsFields", "capsValues"):
            with self.subTest(table=table, mutation="duplicate"):
                self.assert_manifest_rejected(
                    lambda value, table=table: value[table].append(
                        {"bit": value[table][0]["bit"], "name": "FreshField"}
                    ),
                    f"{table} bits must be unique",
                )
            for bit in (-1, 31):
                with self.subTest(table=table, bit=bit):
                    self.assert_manifest_rejected(
                        lambda value, table=table, bit=bit: value[table][0].update(
                            bit=bit
                        ),
                        f"{table} bit must be in range 0..30",
                    )

    def test_error_reason_identity_is_unique_and_zero_is_reserved(self) -> None:
        mutations = (
            ("kind", lambda value: value["errorReasons"][1].update(kind=1)),
            ("name", lambda value: value["errorReasons"][1].update(name="VersionMismatch")),
            ("wire", lambda value: value["errorReasons"][1].update(wire="version_mismatch")),
        )
        for identity, mutate in mutations:
            with self.subTest(identity=identity):
                self.assert_manifest_rejected(
                    mutate,
                    f"control error reason {identity}s must be unique",
                )
        self.assert_manifest_rejected(
            lambda value: value["errorReasons"][0].update(kind=0),
            "control error reason kind must be in range 1..2147483647",
        )

    def test_generated_identifiers_and_wire_strings_are_injection_safe(self) -> None:
        cases = (
            (
                "type name",
                lambda value: value["types"][0].update(name='Hello\"}; injected'),
                "control type name is not a safe UpperCamel identifier",
            ),
            (
                "field name",
                lambda value: value["eventFields"][0].update(name="not_upper_camel"),
                "eventFields name is not a safe UpperCamel identifier",
            ),
            (
                "active wire",
                lambda value: value["types"][0].update(wireType='hello\"\nmalicious'),
                "control type wireType is not a safe wire token",
            ),
            (
                "generated identifier collision",
                lambda value: (
                    value["types"][0].update(name="ABc"),
                    value["types"][1].update(name="Abc"),
                ),
                "control type names must generate unique identifiers",
            ),
            (
                "legacy wire",
                lambda value: value["legacyWireTypes"].append("legacy\\nmalicious"),
                "legacy control wire type is not a safe wire token",
            ),
            (
                "error wire",
                lambda value: value["errorReasons"][0].update(wire="bad-wire"),
                "control error reason wire is not a safe wire token",
            ),
            (
                "reserved error name",
                lambda value: value["errorReasons"][0].update(name="UNKNOWN"),
                "control error reason name Unknown is reserved",
            ),
        )
        for label, mutate, expected in cases:
            with self.subTest(label=label):
                self.assert_manifest_rejected(mutate, expected)


if __name__ == "__main__":
    unittest.main()
