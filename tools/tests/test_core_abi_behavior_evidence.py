#!/usr/bin/env python3
"""Strict canonical Core ABI probe and shared observer tests."""

from __future__ import annotations

import copy
import json
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
TOOLS = ROOT / "tools"
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))

from core_abi_behavior_evidence import (  # noqa: E402
    CoreAbiBehaviorEvidenceError,
    load_json,
    main,
    validate_probe_document,
)
from release_compatibility_abi import CORE_COMPATIBILITY_ABI_SYMBOLS  # noqa: E402


VECTOR_PATH = ROOT / "qa/contracts/core-abi-behavior-v1.vector.json"
SCHEMA_PATH = ROOT / "qa/contracts/core-abi-behavior-v1.schema.json"
OBSERVER_HEADER = ROOT / "core/include/superconnect_core_abi_observer_v1.h"
TARGET_PROBE = ROOT / "tools/target_core_abi_probe.c"


def canonical_probe(platform: str = "macos", architecture: str = "arm64") -> dict:
    vector = load_json(VECTOR_PATH)
    return {
        "contract": copy.deepcopy(vector["probeContract"]),
        "platform": platform,
        "architecture": architecture,
        "observations": copy.deepcopy(vector["observations"]),
    }


class SharedObserverContractTests(unittest.TestCase):
    def test_dynamic_loader_is_only_a_six_symbol_observer_shell(self) -> None:
        observer = OBSERVER_HEADER.read_text(encoding="utf-8")
        wrapper = TARGET_PROBE.read_text(encoding="utf-8")
        expected_symbols = {
            "sc_core_abi_version_v1",
            "sc_core_abi_identity_v1",
            "sc_input_encode_v1",
            "sc_input_decode_v1",
            "sc_input_sequenced_encode_v1",
            "sc_input_sequenced_decode_v1",
        }
        loaded = set(re.findall(r'assign_symbol\([^;]+?"(sc_[a-z0-9_]+)"', wrapper, re.S))
        self.assertEqual(expected_symbols, loaded)
        self.assertIn("ScCoreAbiObserverFunctionsV1", wrapper)
        self.assertEqual(1, wrapper.count("sc_core_abi_observer_write_json_v1("))
        self.assertEqual(1, wrapper.count("stdout"))
        for token in (
            "observations",
            "inputSizeQuery",
            "observer_input_event_v1(",
            "SC_CORE_ABI_OBSERVER_PLATFORM",
            "SC_CORE_ABI_OBSERVER_ARCHITECTURE",
        ):
            self.assertNotIn(token, wrapper)
            self.assertIn(token, observer)

    @unittest.skipUnless(shutil.which("clang"), "clang is required")
    def test_header_is_c11_cxx17_and_windows_macro_syntax_clean(self) -> None:
        with tempfile.TemporaryDirectory(prefix="sc-core-observer-header-") as temporary:
            source = Path(temporary) / "observer_header_compile.c"
            source.write_text(
                '#include "superconnect_core_abi_observer_v1.h"\n'
                "int main(void) { ScCoreAbiObserverFunctionsV1 f; "
                "memset(&f, 0, sizeof(f)); "
                "return sc_core_abi_observer_write_json_v1(stdout, &f); }\n",
                encoding="utf-8",
            )
            common = [
                "-Wall", "-Wextra", "-Werror", "-pedantic", "-fsyntax-only",
                "-I", str(ROOT / "core/include"), str(source),
            ]
            for command in (
                ["clang", "-std=c11", *common],
                ["clang++", "-x", "c++", "-std=c++17", *common],
                ["clang", "-std=c11", "-D_WIN32", "-D_M_X64", *common],
                ["clang++", "-x", "c++", "-std=c++17", "-D_WIN32", "-D_M_X64", *common],
            ):
                subprocess.run(command, check=True, capture_output=True, text=True)


class CoreAbiBehaviorProbeTests(unittest.TestCase):
    def assert_code(self, code: str, document: object, **expected) -> None:
        with self.assertRaises(CoreAbiBehaviorEvidenceError) as caught:
            validate_probe_document(document, **expected)
        self.assertEqual(code, caught.exception.code, caught.exception)

    def test_schema_vector_and_all_platform_probe_forms_are_exact(self) -> None:
        schema = load_json(SCHEMA_PATH)
        self.assertFalse(schema["additionalProperties"])
        self.assertEqual(
            ["contract", "platform", "architecture", "observations"],
            schema["required"],
        )
        self.assertNotIn("artifacts", schema["properties"])
        self.assertEqual(47, len(CORE_COMPATIBILITY_ABI_SYMBOLS))
        for platform in ("macos", "android", "harmonyos", "windows", "linux"):
            document = canonical_probe(platform)
            self.assertEqual(
                document["observations"],
                validate_probe_document(
                    document,
                    expected_platform=platform,
                    expected_architecture="arm64",
                ),
            )

    def test_contract_fields_platform_architecture_and_values_fail_closed(self) -> None:
        extra = canonical_probe()
        extra["extra"] = True
        self.assert_code("probe-fields", extra)
        wrong_contract = canonical_probe()
        wrong_contract["contract"]["version"] = 2
        self.assert_code("probe-value", wrong_contract)
        self.assert_code("platform", canonical_probe("ios"))
        self.assert_code("architecture", canonical_probe(architecture="ppc64"))
        self.assert_code(
            "probe-platform", canonical_probe(), expected_platform="windows"
        )
        self.assert_code(
            "probe-architecture", canonical_probe(), expected_architecture="x86_64"
        )
        wrong_value = canonical_probe()
        wrong_value["observations"]["abiVersion"] = True
        self.assert_code("probe-value", wrong_value)
        malformed_identity = canonical_probe()
        malformed_identity["observations"]["abiIdentity"] = "ABC"
        self.assert_code("probe-value", malformed_identity)
        self.assert_code(
            "probe-identity",
            canonical_probe(),
            expected_abi_identity="0123456789abcdef",
        )
        wrong_nested = canonical_probe()
        del wrong_nested["observations"]["inputDecode"]
        self.assert_code("probe-fields", wrong_nested)

    def test_json_is_duplicate_key_and_nonfinite_strict(self) -> None:
        with tempfile.TemporaryDirectory(prefix="sc-core-probe-json-") as directory:
            path = Path(directory) / "probe.json"
            path.write_text('{"x":1,"x":1}\n', encoding="utf-8")
            with self.assertRaises(CoreAbiBehaviorEvidenceError) as duplicate:
                load_json(path)
            self.assertEqual("duplicate-key", duplicate.exception.code)
            path.write_text('{"x":NaN}\n', encoding="utf-8")
            with self.assertRaises(CoreAbiBehaviorEvidenceError) as nonfinite:
                load_json(path)
            self.assertEqual("json-unreadable", nonfinite.exception.code)

    def test_cli_exposes_verify_probe_only(self) -> None:
        with tempfile.TemporaryDirectory(prefix="sc-core-probe-cli-") as directory:
            path = Path(directory) / "probe.json"
            path.write_text(json.dumps(canonical_probe()) + "\n", encoding="utf-8")
            arguments = [
                "verify-probe", "--probe-output", str(path),
                "--platform", "macos", "--architecture", "arm64",
            ]
            self.assertEqual(0, main(arguments))
            with self.assertRaises(SystemExit):
                main(["create", *arguments[1:]])


@unittest.skipUnless(shutil.which("clang") and shutil.which("nm"), "clang and nm are required")
class LegacyDynamicProbeTests(unittest.TestCase):
    def test_symbol_complete_grafted_identity_is_rejected_by_behavior(self) -> None:
        with tempfile.TemporaryDirectory(prefix="sc-core-abi-legacy-") as temporary:
            root = Path(temporary)
            suffix = ".dylib" if sys.platform == "darwin" else ".so"
            library = root / ("legacy-a" + suffix)
            probe = root / "target-core-abi-probe"
            shared_flags = ["-dynamiclib"] if sys.platform == "darwin" else ["-shared", "-fPIC"]
            subprocess.run(
                [
                    "clang", "-std=c11", "-Wall", "-Wextra", "-Werror", *shared_flags,
                    str(ROOT / "core/tests/legacy_a_input_archive_fixture.c"),
                    "-o", str(library),
                ],
                check=True,
            )
            command = [
                "clang", "-std=c11", "-Wall", "-Wextra", "-Werror",
                "-I", str(ROOT / "core/include"),
                str(ROOT / "tools/target_core_abi_probe.c"), "-o", str(probe),
            ]
            if sys.platform != "darwin":
                command.append("-ldl")
            subprocess.run(command, check=True)
            symbols = {
                line.split()[-1].removeprefix("_")
                for line in subprocess.check_output(
                    ["nm", "-gU", str(library)] if sys.platform == "darwin" else
                    ["nm", "-D", "--defined-only", str(library)],
                    text=True,
                ).splitlines()
                if line.split()
            }
            self.assertTrue(CORE_COMPATIBILITY_ABI_SYMBOLS.issubset(symbols))
            result = subprocess.run([str(probe), str(library)], text=True, capture_output=True)
            self.assertEqual(0, result.returncode, result.stderr)
            document = json.loads(result.stdout)
            with self.assertRaises(CoreAbiBehaviorEvidenceError) as rejected:
                validate_probe_document(document)
            self.assertEqual("probe-value", rejected.exception.code)


if __name__ == "__main__":
    unittest.main()
