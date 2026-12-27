#!/usr/bin/env python3
"""Mutation and completeness tests for the generated canonical Core ABI manifest."""

from __future__ import annotations

import shutil
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
TOOLS = ROOT / "tools"
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))

from core_abi_manifest import (  # noqa: E402
    canonical_bytes,
    generate_manifest,
    identity_hex,
    materialize_manifest,
)
from core_abi_extract import _visibility_value, declared_function_symbols  # noqa: E402
from core_abi_model import CoreAbiManifestError  # noqa: E402


TARGET = "x86_64-unknown-linux-gnu"


def find_enum(document: dict, constant: str) -> dict:
    for enum in document["enums"]:
        for value in enum["values"]:
            if value["name"] == constant:
                return value
    raise AssertionError("enum constant is absent: " + constant)


def find_struct(document: dict, name: str) -> dict:
    return next(value for value in document["structs"] if value["name"] == name)


class VisibilityAttributeTests(unittest.TestCase):
    def test_legacy_clang_requires_a_unique_literal_at_the_reported_offsets(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            header = root / "superconnect_core.h"
            name = "sc_example"
            for spelling, expected in (
                ('visibility("hidden")', "hidden"),
                ('__visibility__( "protected" )', "protected"),
                ('visibility("default")', "default"),
                ("visibility(MODE)", None),
                ('visibility("unrecognized")', None),
            ):
                with self.subTest(spelling=spelling):
                    source = f"/* Ω */ __attribute__(({spelling})) int {name}(void);".encode()
                    header.write_bytes(source)
                    start = source.index(spelling.encode())
                    function = {
                        "name": name,
                        "loc": {"offset": source.index(name.encode()), "tokLen": len(name)},
                    }
                    attribute = {
                        "range": {
                            "begin": {"offset": start},
                            "end": {"offset": start + len(spelling) - 1, "tokLen": 1},
                        }
                    }
                    if expected is None:
                        with self.assertRaises(CoreAbiManifestError):
                            _visibility_value(function, attribute, root)
                    else:
                        self.assertEqual(expected, _visibility_value(function, attribute, root))
                        copy = root / "duplicate.h"
                        copy.write_bytes(source)
                        with self.assertRaisesRegex(CoreAbiManifestError, "unique"):
                            _visibility_value(function, attribute, root)
                        copy.unlink()

    def test_missing_ranges_and_unknown_clang_values_fail_closed(self) -> None:
        function = {"name": "sc_example"}
        for attribute in ({}, {"range": {"begin": {"offset": -1}}}, {"visibility": "unknown"}):
            with self.assertRaises(CoreAbiManifestError):
                _visibility_value(function, attribute, ROOT)
        self.assertEqual("hidden", _visibility_value(function, {"visibility": "hidden"}, ROOT))


@unittest.skipUnless(shutil.which("clang"), "clang is required")
class CoreAbiManifestTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.expected_symbols = set(
            (ROOT / "qa/baselines/product-symbols/core-abi.txt")
            .read_text(encoding="utf-8")
            .splitlines()
        )
        cls.baseline = generate_manifest(target=TARGET, variant="full")
        cls.baseline_identity = identity_hex(canonical_bytes(cls.baseline))

    def mutated_manifest(self, relative: str, before: str, after: str) -> dict:
        with tempfile.TemporaryDirectory(prefix="sc-core-abi-mutation-") as temporary:
            include_dir = Path(temporary) / "include"
            shutil.copytree(ROOT / "core/include", include_dir)
            path = include_dir / relative
            source = path.read_text(encoding="utf-8")
            self.assertEqual(1, source.count(before), (relative, before))
            path.write_text(source.replace(before, after), encoding="utf-8")
            return generate_manifest(
                target=TARGET,
                variant="full",
                include_dir=include_dir,
            )

    def assert_identity_changed(self, document: dict) -> None:
        self.assertNotEqual(
            self.baseline_identity,
            identity_hex(canonical_bytes(document)),
        )

    def test_manifest_covers_complete_public_surface(self) -> None:
        manifest = self.baseline
        self.assertEqual(1, manifest["schemaVersion"])
        self.assertEqual(TARGET, manifest["target"])
        self.assertEqual("full", manifest["variant"])
        self.assertEqual(
            self.expected_symbols,
            {value["name"] for value in manifest["symbols"]},
        )
        self.assertGreaterEqual(len(manifest["enums"]), 100)
        self.assertGreaterEqual(len(manifest["structs"]), 80)
        self.assertGreaterEqual(len(manifest["typedefs"]), 100)
        symbols = {value["name"]: value for value in manifest["symbols"]}
        input_decode = symbols["sc_input_decode_v1"]
        self.assertEqual("C/default-for-target", input_decode["callingConvention"])
        self.assertEqual("default", input_decode["visibility"])
        self.assertEqual("external", input_decode["linkage"])
        self.assertEqual(
            "ScStatus (const uint8_t *, size_t, ScInputEventV1 *)",
            input_decode["signature"],
        )
        self.assertEqual(9, find_enum(manifest, "SC_DECODER_POISONED")["value"])
        input_event = find_struct(manifest, "ScInputEventV1")
        self.assertEqual((56, 8), (input_event["sizeBytes"], input_event["alignmentBytes"]))
        self.assertEqual(
            16,
            next(field for field in input_event["fields"] if field["name"] == "timestamp_ms")[
                "offsetBytes"
            ],
        )
        self.assertEqual(
            canonical_bytes(manifest),
            canonical_bytes(materialize_manifest(target=TARGET, variant="full")),
        )

    def test_symbol_baseline_is_generated_from_the_umbrella_header(self) -> None:
        declared = declared_function_symbols(
            target=TARGET,
            include_dir=ROOT / "core/include",
        )
        self.assertEqual(sorted(self.expected_symbols), declared)
        self.assertTrue(
            {
                "sc_secure_connection_new_v1",
                "sc_secure_connection_apply_session_v1",
                "sc_secure_connection_seal_frame_v1",
                "sc_secure_connection_push_v1",
            }.issubset(declared)
        )

    def test_function_signature_mutation_changes_identity(self) -> None:
        mutated = self.mutated_manifest(
            "superconnect_core.h",
            "ScStatus sc_input_decode_v1(\n    const uint8_t* bytes,\n    size_t length,",
            "ScStatus sc_input_decode_v1(\n    const uint8_t* bytes,\n    uint64_t length,",
        )
        signature = next(
            value["signature"]
            for value in mutated["symbols"]
            if value["name"] == "sc_input_decode_v1"
        )
        self.assertIn("uint64_t", signature)
        self.assert_identity_changed(mutated)

    def test_exported_symbol_mutation_changes_identity(self) -> None:
        with tempfile.TemporaryDirectory(prefix="sc-core-abi-symbol-mutation-") as temporary:
            root = Path(temporary)
            include_dir = root / "include"
            shutil.copytree(ROOT / "core/include", include_dir)
            header = include_dir / "superconnect_core.h"
            source = header.read_text(encoding="utf-8")
            marker = (
                "\n#ifdef __cplusplus\n}\n#endif\n\n"
                '#include "superconnect_admission.h"'
            )
            self.assertEqual(1, source.count(marker))
            header.write_text(
                source.replace(
                    marker,
                    "\nuint32_t sc_abi_manifest_mutation_v1(void);\n" + marker,
                ),
                encoding="utf-8",
            )
            symbols = (
                ROOT / "qa/baselines/product-symbols/core-abi.txt"
            ).read_text(encoding="utf-8").splitlines()
            symbols.append("sc_abi_manifest_mutation_v1")
            baseline = root / "symbols.txt"
            baseline.write_text("\n".join(sorted(symbols)) + "\n", encoding="utf-8")
            mutated = generate_manifest(
                target=TARGET,
                variant="full",
                include_dir=include_dir,
                symbol_baseline=baseline,
            )
        self.assertEqual(len(self.expected_symbols) + 1, len(mutated["symbols"]))
        self.assertIn(
            "sc_abi_manifest_mutation_v1",
            {value["name"] for value in mutated["symbols"]},
        )
        self.assert_identity_changed(mutated)

    def test_enum_value_mutation_changes_identity(self) -> None:
        mutated = self.mutated_manifest(
            "superconnect_ffi_types.h",
            "SC_DECODER_POISONED = 9,",
            "SC_DECODER_POISONED = 10,",
        )
        self.assertEqual(10, find_enum(mutated, "SC_DECODER_POISONED")["value"])
        self.assert_identity_changed(mutated)

    def test_visibility_mutation_changes_identity(self) -> None:
        mutated = self.mutated_manifest(
            "superconnect_core.h",
            "uint32_t sc_core_abi_version_v1(void);",
            '__attribute__((visibility("hidden"))) uint32_t sc_core_abi_version_v1(void);',
        )
        declaration = next(
            value
            for value in mutated["symbols"]
            if value["name"] == "sc_core_abi_version_v1"
        )
        self.assertEqual("hidden", declaration["visibility"])
        self.assert_identity_changed(mutated)

    def test_struct_layout_mutation_changes_identity(self) -> None:
        mutated = self.mutated_manifest(
            "superconnect_core.h",
            "    uint32_t reserved;\n    uint64_t timestamp_ms;",
            "    uint64_t reserved;\n    uint64_t timestamp_ms;",
        )
        before = find_struct(self.baseline, "ScInputEventV1")
        after = find_struct(mutated, "ScInputEventV1")
        self.assertNotEqual(before, after)
        self.assert_identity_changed(mutated)

    def test_target_and_variant_are_identity_qualified(self) -> None:
        minimal = generate_manifest(target=TARGET, variant="minimal")
        windows = generate_manifest(target="x86_64-pc-windows-msvc", variant="full")
        full_symbols = {value["name"] for value in self.baseline["symbols"]}
        minimal_symbols = {value["name"] for value in minimal["symbols"]}
        self.assertEqual(self.expected_symbols, full_symbols)
        self.assertEqual(len(self.expected_symbols) - 4, len(minimal_symbols))
        self.assertEqual(
            {
                "sc_connection_recovery_apply_v1",
                "sc_connection_recovery_free_v1",
                "sc_connection_recovery_new_v1",
                "sc_connection_recovery_snapshot_v1",
            },
            full_symbols - minimal_symbols,
        )
        identities = {
            self.baseline_identity,
            identity_hex(canonical_bytes(minimal)),
            identity_hex(canonical_bytes(windows)),
        }
        self.assertEqual(3, len(identities))


if __name__ == "__main__":
    unittest.main()
