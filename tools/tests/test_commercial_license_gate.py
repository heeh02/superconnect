#!/usr/bin/env python3
"""Exercise the commercial-license CLI against isolated host-tool fixtures."""

from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
GATE = ROOT / "tools/check-commercial-license.sh"


class CommercialLicenseGateTests(unittest.TestCase):
    def make_fixture(
        self,
        symbols: tuple[str, ...],
        *,
        host_os: str = "Linux",
        host_arch: str = "x86_64",
        compiler_failure: str | None = None,
    ) -> tuple[Path, dict[str, str], Path]:
        temporary = tempfile.TemporaryDirectory(prefix="sc-commercial-license-gate.")
        self.addCleanup(temporary.cleanup)
        fixture = Path(temporary.name) / "repo"
        for relative in (
            "tools",
            "commercial/rust/src",
            "commercial/include",
            "commercial/tests",
            "commercial/test-vectors",
        ):
            (fixture / relative).mkdir(parents=True, exist_ok=True)

        shutil.copy2(GATE, fixture / "tools/check-commercial-license.sh")
        (fixture / "commercial/rust/Cargo.toml").write_text("[package]\n", encoding="utf-8")
        vector = fixture / "commercial/test-vectors/sc-license-v1.json"
        vector.write_text('{"schemaVersion":1}\n', encoding="utf-8")
        (fixture / "commercial/tests/abi_smoke.c").write_text("", encoding="utf-8")
        (fixture / "commercial/tests/abi_smoke.cpp").write_text("", encoding="utf-8")
        (fixture / "commercial/include/sc_commercial.h").write_text("", encoding="utf-8")
        (fixture / "tools/check-commercial-offerings.py").write_text(
            "import sys\nsys.exit(0)\n", encoding="utf-8"
        )

        bin_dir = fixture / "bin"
        bin_dir.mkdir()
        compiler_log = fixture / "compiler.log"
        compiler_body = """#!/bin/sh
set -eu
printf '%s|%s\\n' "$(basename "$0")" "$*" >> "$COMPILER_LOG"
if [ "${COMPILER_FAILURE:-}" = "$(basename "$0")" ]; then
  exit 29
fi
"""
        for name in ("clang", "clang++", "cc-from-env", "cxx-from-env"):
            self.write_executable(bin_dir / name, compiler_body)

        self.write_executable(
            bin_dir / "uname",
            """#!/bin/sh
case "${1:-}" in
  -s) printf '%s\\n' "$FIXTURE_UNAME_S" ;;
  -m) printf '%s\\n' "$FIXTURE_UNAME_M" ;;
  *) exit 2 ;;
esac
""",
        )

        sysroot = fixture / "sysroot"
        rust_host = "x86_64-unknown-linux-gnu"
        llvm_nm = sysroot / "lib/rustlib" / rust_host / "bin/llvm-nm"
        self.write_executable(
            llvm_nm,
            "#!/bin/sh\nprintf '%s\\n' \"${FIXTURE_SYMBOLS:-}\"\n",
        )
        archive_dir = fixture / "archive"
        archive_dir.mkdir()
        (archive_dir / "libsuperconnect_commercial.a").touch()

        self.write_executable(
            fixture / "tools/with-rust-toolchain.sh",
            """#!/bin/sh
set -eu
if [ "$1" = rustc ] && [ "${2:-}" = --print ] && [ "${3:-}" = sysroot ]; then
  printf '%s\\n' "$FIXTURE_SYSROOT"
  exit 0
fi
if [ "$1" = rustc ] && [ "${2:-}" = -vV ]; then
  printf 'rustc 1.97.1\\nhost: x86_64-unknown-linux-gnu\\n'
  exit 0
fi
if [ "$1" = cargo ] && [ "${2:-}" = run ]; then
  cat "$FIXTURE_VECTOR"
fi
""",
        )
        self.write_executable(
            fixture / "tools/build-commercial-ffi.sh",
            """#!/bin/sh
set -eu
[ "${1:-}" = --target ]
printf '%s\\n' "$FIXTURE_ARCHIVE_DIR"
""",
        )

        base_path = os.environ.get("PATH", "")
        path_parts = [str(bin_dir), base_path]
        env = os.environ.copy()
        env.pop("CC", None)
        env.pop("CXX", None)
        env.pop("COMPILER_FAILURE", None)
        env.update(
            {
                "PATH": os.pathsep.join(part for part in path_parts if part),
                "FIXTURE_UNAME_S": host_os,
                "FIXTURE_UNAME_M": host_arch,
                "FIXTURE_SYMBOLS": "\n".join(symbols),
                "FIXTURE_SYSROOT": str(sysroot),
                "FIXTURE_VECTOR": str(vector),
                "FIXTURE_ARCHIVE_DIR": str(archive_dir),
                "COMPILER_LOG": str(compiler_log),
            }
        )
        if compiler_failure is not None:
            env["COMPILER_FAILURE"] = compiler_failure
        return fixture, env, compiler_log

    @staticmethod
    def write_executable(path: Path, contents: str) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(contents, encoding="utf-8")
        path.chmod(0o755)

    def run_gate(
        self, fixture: Path, env: dict[str, str]
    ) -> subprocess.CompletedProcess[str]:
        zsh = shutil.which("zsh", path=env["PATH"])
        self.assertIsNotNone(zsh, "zsh from the verified host-tools PATH is required")
        return subprocess.run(
            [zsh, str(fixture / "tools/check-commercial-license.sh")],
            check=False,
            capture_output=True,
            text=True,
            env=env,
        )

    def test_linux_symbol_and_path_clang_compilers_pass_with_strict_flags(self) -> None:
        fixture, env, compiler_log = self.make_fixture(("sc_commercial_grant_verify_v1",))
        result = self.run_gate(fixture, env)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("commercial_license:PASS:", result.stdout)
        calls = compiler_log.read_text(encoding="utf-8").splitlines()
        self.assertEqual(len(calls), 2, calls)
        self.assertTrue(calls[0].startswith("clang|-std=c11 -Wall -Wextra -Werror "), calls[0])
        self.assertTrue(
            calls[1].startswith("clang++|-std=c++17 -Wall -Wextra -Werror "), calls[1]
        )

    def test_darwin_symbol_convention_fixture_and_cc_overrides_pass(self) -> None:
        # This mocks Darwin's Mach-O leading underscore on Linux; it is not native Mac execution.
        fixture, env, compiler_log = self.make_fixture(
            ("_sc_commercial_grant_verify_v1",), host_os="Darwin", host_arch="arm64"
        )
        env["CC"] = str(fixture / "bin/cc-from-env")
        env["CXX"] = str(fixture / "bin/cxx-from-env")
        result = self.run_gate(fixture, env)
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = compiler_log.read_text(encoding="utf-8").splitlines()
        self.assertTrue(
            calls[0].startswith("cc-from-env|-std=c11 -Wall -Wextra -Werror "), calls
        )
        self.assertTrue(
            calls[1].startswith("cxx-from-env|-std=c++17 -Wall -Wextra -Werror "), calls
        )

    def test_missing_symbol_and_wrong_platform_prefix_are_rejected(self) -> None:
        cases = (
            ((), "Linux", "x86_64"),
            (("_sc_commercial_grant_verify_v1",), "Linux", "x86_64"),
            (("sc_commercial_grant_verify_v1",), "Darwin", "arm64"),
        )
        for symbols, host_os, host_arch in cases:
            with self.subTest(symbols=symbols, host_os=host_os):
                fixture, env, _compiler_log = self.make_fixture(
                    symbols, host_os=host_os, host_arch=host_arch
                )
                result = self.run_gate(fixture, env)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("commercial_license:verify-symbol", result.stderr)

    def test_core_symbol_leaks_with_both_symbol_prefix_formats_are_rejected(self) -> None:
        cases = (
            (("sc_commercial_grant_verify_v1", "sc_session_open_v1"), "Linux", "x86_64"),
            (("_sc_commercial_grant_verify_v1", "_sc_frame_submit_v1"), "Darwin", "arm64"),
            (("sc_commercial_grant_verify_v1", "_sc_session_open_v1"), "Linux", "x86_64"),
            (("_sc_commercial_grant_verify_v1", "sc_frame_submit_v1"), "Darwin", "arm64"),
        )
        for symbols, host_os, host_arch in cases:
            with self.subTest(host_os=host_os):
                fixture, env, _compiler_log = self.make_fixture(
                    symbols, host_os=host_os, host_arch=host_arch
                )
                result = self.run_gate(fixture, env)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("commercial_license:core-symbol-leak", result.stderr)

    def test_c_and_cpp_compiler_failures_stop_the_cli(self) -> None:
        symbols = ("sc_commercial_grant_verify_v1",)
        for failing_compiler in ("clang", "clang++"):
            with self.subTest(failing_compiler=failing_compiler):
                fixture, env, compiler_log = self.make_fixture(
                    symbols, compiler_failure=failing_compiler
                )
                result = self.run_gate(fixture, env)
                self.assertEqual(result.returncode, 29, result.stderr)
                calls = compiler_log.read_text(encoding="utf-8").splitlines()
                self.assertTrue(calls, "the compiler failure fixture must be invoked")
                self.assertTrue(all("-Werror" in call for call in calls), calls)
                if failing_compiler == "clang":
                    self.assertEqual(len(calls), 1, calls)
                else:
                    self.assertEqual(len(calls), 2, calls)


if __name__ == "__main__":
    unittest.main()
