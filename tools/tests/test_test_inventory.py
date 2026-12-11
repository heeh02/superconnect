#!/usr/bin/env python3
"""Failure-injection tests for the static test inventory."""

from __future__ import annotations

import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
INVENTORY_TOOL = ROOT / "tools/test_inventory.py"


class TestInventoryFailureInjectionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.template_temporary = tempfile.TemporaryDirectory(
            prefix="sc-test-inventory-template."
        )
        template = Path(cls.template_temporary.name)
        cls.template_fixture = template / "repo"
        cls.template_fixture.mkdir()
        cls._populate_fixture(cls.template_fixture)
        cls.template_baselines = template / "baselines"
        generated = subprocess.run(
            [
                sys.executable,
                str(INVENTORY_TOOL),
                "generate",
                "--root",
                str(cls.template_fixture),
                "--output",
                str(cls.template_baselines),
            ],
            check=False,
            capture_output=True,
            text=True,
        )
        if generated.returncode != 0:
            cls.template_temporary.cleanup()
            raise RuntimeError(generated.stderr)

    @classmethod
    def tearDownClass(cls) -> None:
        cls.template_temporary.cleanup()

    @staticmethod
    def _populate_fixture(fixture: Path) -> None:
        directories = (
            ".github/workflows",
            "commercial/rust/examples",
            "commercial/rust/tests",
            "commercial/test-vectors",
            "commercial/tests",
            "proto",
            "shared/lifecycle",
            "shared/wire",
            "tools",
            "qa/contracts",
            "qa/gates",
            "qa/storefronts",
            "release",
            "services/licensing/examples",
            "services/licensing/tests",
            "windows/tests",
            "linux/src",
            "linux/examples",
            "linux/native",
            "transport/src",
            "transport/tests",
            "android/app/src/testFixtures",
            "android/app/src/androidTest",
            "android/core-wire/tests",
            "android/protocol/src/testFixtures",
            "android/tools/tests",
            "harmony/entry/src/test",
            "ipados/Tests",
        )
        for relative in directories:
            source = ROOT / relative
            destination = fixture / relative
            if source.is_dir():
                shutil.copytree(
                    source,
                    destination,
                    ignore=shutil.ignore_patterns("__pycache__", "*.pyc"),
                )

        files = (
            "windows/CMakeLists.txt",
            "windows/build-store-msix.ps1",
            "android/app/build.gradle.kts",
            "android/build.gradle.kts",
            "android/settings.gradle.kts",
            "android/build-apk.sh",
            "harmony/build-app-store.sh",
            "ipados/build-app-store.sh",
            "ipados/build-wave-email-gui-tests.sh",
            "mac/test-core-active.sh",
        )
        for relative in files:
            source = ROOT / relative
            if source.is_file():
                destination = fixture / relative
                destination.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(source, destination)

    def test_new_linux_and_transport_test_sources_require_inventory_refresh(self) -> None:
        for crate in ("linux", "transport"):
            with self.subTest(crate=crate):
                temporary, fixture, baselines = self.make_fixture()
                try:
                    source = fixture / crate / "src" / "added_test.rs"
                    source.write_text("#[test]\\nfn newly_added_case() {}\\n", encoding="utf-8")
                    self.assert_verification_fails(fixture, baselines, f"{crate}-tests.txt")
                finally:
                    temporary.cleanup()

    def make_fixture(self) -> tuple[tempfile.TemporaryDirectory[str], Path, Path]:
        temporary = tempfile.TemporaryDirectory(prefix="sc-test-inventory-fixture.")
        temporary_path = Path(temporary.name)
        fixture = temporary_path / "repo"
        baselines = temporary_path / "baselines"
        shutil.copytree(
            self.template_fixture,
            fixture,
            ignore=shutil.ignore_patterns("__pycache__", "*.pyc"),
        )
        shutil.copytree(self.template_baselines, baselines)
        return temporary, fixture, baselines

    def assert_verification_fails(self, fixture: Path, baselines: Path, inventory: str) -> None:
        verified = subprocess.run(
            [
                sys.executable,
                str(INVENTORY_TOOL),
                "verify",
                "--root",
                str(fixture),
                "--baselines",
                str(baselines),
            ],
            check=False,
            capture_output=True,
            text=True,
        )
        self.assertNotEqual(verified.returncode, 0, verified.stdout)
        self.assertIn(f"test_inventory_static_mismatch:{inventory}", verified.stderr)

    def assert_verification_passes(self, fixture: Path, baselines: Path) -> None:
        verified = subprocess.run(
            [
                sys.executable,
                str(INVENTORY_TOOL),
                "verify",
                "--root",
                str(fixture),
                "--baselines",
                str(baselines),
            ],
            check=False,
            capture_output=True,
            text=True,
        )
        self.assertEqual(verified.returncode, 0, verified.stderr)

    def assert_generation_rejected(self, fixture: Path, baselines: Path, marker: str) -> None:
        verified = subprocess.run(
            [
                sys.executable,
                str(INVENTORY_TOOL),
                "verify",
                "--root",
                str(fixture),
                "--baselines",
                str(baselines),
            ],
            check=False,
            capture_output=True,
            text=True,
        )
        self.assertEqual(verified.returncode, 70, verified.stderr)
        self.assertIn(marker, verified.stderr)

    def test_deleting_android_instrumentation_fails_source_inventory(self) -> None:
        temporary, fixture, baselines = self.make_fixture()
        with temporary:
            runner = fixture / (
                "android/app/src/androidTest/kotlin/com/superconnect/receiver/"
                "SecureMediaLabInstrumentation.kt"
            )
            self.assertTrue(runner.is_file())
            runner.unlink()
            self.assert_verification_fails(fixture, baselines, "android-tests.txt")

    def test_deleting_authoritative_vector_case_fails(self) -> None:
        temporary, fixture, baselines = self.make_fixture()
        self.addCleanup(temporary.cleanup)
        vectors_path = fixture / "proto/vectors.json"
        vectors = json.loads(vectors_path.read_text(encoding="utf-8"))
        del vectors["vectors"][0]
        vectors_path.write_text(json.dumps(vectors), encoding="utf-8")
        self.assert_verification_fails(fixture, baselines, "protocol-cases.txt")

    def test_deleting_commercial_device_proof_test_fails(self) -> None:
        temporary, fixture, baselines = self.make_fixture()
        self.addCleanup(temporary.cleanup)
        proof_test = fixture / "services/licensing/tests/proof.rs"
        self.assertTrue(proof_test.is_file())
        proof_test.unlink()
        self.assert_verification_fails(fixture, baselines, "commercial-tests.txt")

    def test_c_and_cpp_execution_edges_do_not_prefix_collide(self) -> None:
        temporary, _fixture, baselines = self.make_fixture()
        self.addCleanup(temporary.cleanup)
        edges = (baselines / "execution-edges.txt").read_text(encoding="utf-8")
        self.assertIn(
            "shell-exec|tools/check-commercial-license.sh|"
            'commercial/tests/abi_smoke.c|"$cc" -std=c11',
            edges,
        )
        self.assertIn(
            "shell-exec|tools/check-commercial-license.sh|"
            'commercial/tests/abi_smoke.cpp|"$cxx" -std=c++17',
            edges,
        )
        self.assertNotIn(
            "shell-exec|tools/check-commercial-license.sh|"
            'commercial/tests/abi_smoke.c|"$cxx" -std=c++17',
            edges,
        )
        self.assertNotIn(
            "shell-exec|tools/check-commercial-license.sh|"
            'commercial/tests/abi_smoke.cpp|"$cc" -std=c11',
            edges,
        )

    def test_deleting_control_envelope_case_fails(self) -> None:
        temporary, fixture, baselines = self.make_fixture()
        self.addCleanup(temporary.cleanup)
        vectors_path = fixture / "shared/wire/control-envelope-v1-vectors.json"
        vectors = json.loads(vectors_path.read_text(encoding="utf-8"))
        del vectors["vectors"][0]
        vectors_path.write_text(json.dumps(vectors), encoding="utf-8")
        self.assert_verification_fails(fixture, baselines, "protocol-cases.txt")

    def test_crlf_checkout_has_the_same_candidate_identity_as_lf(self) -> None:
        temporary, fixture, baselines = self.make_fixture()
        self.addCleanup(temporary.cleanup)
        candidate = fixture / "windows/tests/sign_ci_artifacts.ps1"
        payload = candidate.read_bytes()
        canonical = payload.replace(b"\r\n", b"\n")
        self.assertNotIn(b"\r", canonical)
        candidate.write_bytes(canonical.replace(b"\n", b"\r\n"))
        self.assert_verification_passes(fixture, baselines)

    def test_deleting_c_fixture_fails(self) -> None:
        temporary, fixture, baselines = self.make_fixture()
        self.addCleanup(temporary.cleanup)
        c_fixture = fixture / "tools/tests/fixtures/mac_core_abi_behavior_runner.c"
        self.assertTrue(c_fixture.is_file())
        c_fixture.unlink()
        self.assert_verification_fails(fixture, baselines, "general-tests.txt")

    def test_deleting_cmake_ctest_registration_fails(self) -> None:
        temporary, fixture, baselines = self.make_fixture()
        self.addCleanup(temporary.cleanup)
        cmake_path = fixture / "windows/CMakeLists.txt"
        cmake = cmake_path.read_text(encoding="utf-8")
        registration = (
            "add_test(NAME superconnect_windows_core_tests "
            "COMMAND superconnect_windows_core_tests)"
        )
        self.assertIn(registration, cmake)
        cmake_path.write_text(cmake.replace(registration, "", 1), encoding="utf-8")
        self.assert_verification_fails(fixture, baselines, "execution-edges.txt")

    def test_deleting_indirect_windows_release_entrypoint_fails(self) -> None:
        temporary, fixture, baselines = self.make_fixture()
        self.addCleanup(temporary.cleanup)
        entrypoint = fixture / "windows/build-store-msix.ps1"
        self.assertTrue(entrypoint.is_file())
        entry = next(
            line
            for line in (baselines / "candidate-execution.txt").read_text().splitlines()
            if line.startswith("windows/build-store-msix.ps1|")
        )
        self.assertIn(
            "windows/tests/build_store_msix_fixture.ps1:registered-fixture-consumer",
            entry,
        )
        entrypoint.unlink()
        self.assert_verification_fails(fixture, baselines, "candidate-execution.txt")

    def test_retaining_gate_fixture_but_deleting_execution_edge_fails(self) -> None:
        temporary, fixture, baselines = self.make_fixture()
        self.addCleanup(temporary.cleanup)
        gate_path = fixture / "tools/gate-platform-products.sh"
        gate = gate_path.read_text(encoding="utf-8")
        invocation = (
            'run_gate android-ui-status zsh "$ROOT/tools/check-android-ui-status.sh"'
        )
        self.assertIn(invocation, gate)
        gate_path.write_text(gate.replace(invocation, "", 1), encoding="utf-8")
        self.assertTrue((fixture / "tools/check-android-ui-status.sh").is_file())
        self.assert_verification_fails(fixture, baselines, "execution-edges.txt")

    def test_empty_but_retained_runnable_candidate_fails(self) -> None:
        temporary, fixture, baselines = self.make_fixture()
        self.addCleanup(temporary.cleanup)
        candidate = fixture / "harmony/entry/src/test/MotionCoalescerFixture.mjs"
        candidate.write_bytes(b"")
        self.assert_generation_rejected(
            fixture,
            baselines,
            "test_inventory_candidate_empty:harmony/entry/src/test/MotionCoalescerFixture.mjs",
        )

    def test_disconnecting_candidate_from_authoritative_runner_fails(self) -> None:
        temporary, fixture, baselines = self.make_fixture()
        self.addCleanup(temporary.cleanup)
        registrar = fixture / "tools/check-harmony-core-bridge.sh"
        source = registrar.read_text(encoding="utf-8")
        invocation = (
            'node --experimental-transform-types --no-warnings \\\n'
            '  "$ROOT/harmony/entry/src/test/MotionCoalescerFixture.mjs"'
        )
        self.assertIn(invocation, source)
        registrar.write_text(source.replace(invocation, "", 1), encoding="utf-8")
        self.assertTrue(
            (fixture / "harmony/entry/src/test/MotionCoalescerFixture.mjs").is_file()
        )
        self.assert_generation_rejected(
            fixture,
            baselines,
            "test_inventory_candidate_unexecuted:"
            "harmony/entry/src/test/MotionCoalescerFixture.mjs:harmony-node",
        )

    def test_forged_static_candidate_path_without_execution_fails(self) -> None:
        temporary, fixture, baselines = self.make_fixture()
        self.addCleanup(temporary.cleanup)
        candidate = fixture / "harmony/entry/src/test/OrphanFixture.mjs"
        candidate.write_text(
            "import assert from 'node:assert/strict';\nassert.equal(1, 1);\n",
            encoding="utf-8",
        )
        registrar = fixture / "tools/check-harmony-core-bridge.sh"
        registrar.write_text(
            registrar.read_text(encoding="utf-8")
            + '\ntest -f "$ROOT/harmony/entry/src/test/OrphanFixture.mjs"\n',
            encoding="utf-8",
        )
        self.assert_generation_rejected(
            fixture,
            baselines,
            "test_inventory_candidate_unexecuted:"
            "harmony/entry/src/test/OrphanFixture.mjs:harmony-node",
        )

    def test_compiling_native_candidate_without_running_it_fails(self) -> None:
        temporary, fixture, baselines = self.make_fixture()
        self.addCleanup(temporary.cleanup)
        registrar = fixture / "tools/check-android-standard-source-session-active.sh"
        source = registrar.read_text(encoding="utf-8")
        invocation = '"$TMP/core-source-lifecycle-bridge-test"\n'
        self.assertIn(invocation, source)
        registrar.write_text(source.replace(invocation, "", 1), encoding="utf-8")
        self.assertIn(
            "core_source_lifecycle_bridge_test.cpp",
            registrar.read_text(encoding="utf-8"),
        )
        self.assert_generation_rejected(
            fixture,
            baselines,
            "test_inventory_candidate_unexecuted:"
            "android/core-wire/tests/core_source_lifecycle_bridge_test.cpp:android-native",
        )


if __name__ == "__main__":
    unittest.main()
