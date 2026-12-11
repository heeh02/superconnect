#!/usr/bin/env python3
"""Static product-boundary contract for the Android Core ABI observer."""

from __future__ import annotations

import re
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
HEADER = ROOT / "android/core-wire/include/AndroidCoreAbiObserver.h"
SOURCE = ROOT / "android/core-wire/src/AndroidCoreAbiObserver.cpp"
RUNNER = ROOT / "android/core-wire/tools/CoreAbiObserverRunner.c"
CMAKE = ROOT / "android/core-wire/CMakeLists.txt"
RUNTIME_CHECK = ROOT / "tools/tests/check-android-core-abi-observer-runtime.sh"


class AndroidCoreAbiObserverContractTests(unittest.TestCase):
    def test_production_wrapper_is_fd_only_and_uses_shared_observer(self) -> None:
        header = HEADER.read_text(encoding="utf-8")
        source = SOURCE.read_text(encoding="utf-8")
        self.assertIn("sc_android_core_abi_observe_fd_v1(int output_fd)", header)
        self.assertEqual(1, source.count("sc_core_abi_observer_write_json_v1"))
        for symbol in (
            "sc_core_abi_version_v1",
            "sc_core_abi_identity_v1",
            "sc_input_encode_v1",
            "sc_input_decode_v1",
            "sc_input_sequenced_encode_v1",
            "sc_input_sequenced_decode_v1",
        ):
            self.assertEqual(1, source.count(symbol), symbol)
        for required in ("dup(", "fdopen(", "fflush(", "fclose("):
            self.assertIn(required, source)
        self.assertNotRegex(source, r"\b(?:open|creat|unlink|rename|system|getenv)\s*\(")
        self.assertNotIn("JNI", source)
        self.assertNotIn("Vip", source)
        self.assertNotIn("close(output_fd)", source)
        self.assertNotIn("fclose(output_fd)", source)

    def test_observer_is_one_source_in_the_standard_only_graph(self) -> None:
        cmake = CMAKE.read_text(encoding="utf-8")
        self.assertEqual(1, cmake.count("src/AndroidCoreAbiObserver.cpp"))
        for symbol in (
            "sc_android_core_abi_observe_fd_v1",
            "sc_core_abi_version_v1",
            "sc_core_abi_identity_v1",
            "sc_input_encode_v1",
            "sc_input_decode_v1",
            "sc_input_sequenced_encode_v1",
            "sc_input_sequenced_decode_v1",
        ):
            self.assertEqual(1, cmake.count(f"LINKER:--undefined={symbol}"))
        self.assertEqual(
            1,
            cmake.count(
                'option(SC_ANDROID_STANDARD_SOURCE_SESSION '
                '"Include the Standard source-session runtime" ON)'
            ),
        )
        self.assertEqual(1, cmake.count("if(NOT SC_ANDROID_STANDARD_SOURCE_SESSION)"))
        self.assertEqual(1, cmake.count('set(SC_ANDROID_CORE_EDITION "standard")'))
        self.assertIn('message(FATAL_ERROR "android_standard_source_session_required")', cmake)
        for retired_tier in ("SC_ANDROID_FREE", "SC_ANDROID_VIP"):
            self.assertNotIn(retired_tier, cmake)

        standard_guard = cmake.index("if(NOT SC_ANDROID_STANDARD_SOURCE_SESSION)")
        source_list = cmake.index("set(SC_ANDROID_WIRE_SOURCES")
        observer = cmake.index("src/AndroidCoreAbiObserver.cpp")
        standard_sources = cmake.index("list(APPEND SC_ANDROID_WIRE_SOURCES")
        shared_library = cmake.index(
            "add_library(superconnect_wire SHARED ${SC_ANDROID_WIRE_SOURCES})"
        )
        self.assertLess(standard_guard, source_list)
        self.assertLess(source_list, observer)
        self.assertLess(observer, standard_sources)
        self.assertLess(standard_sources, shared_library)

    def test_runner_has_exact_nonce_bound_anonymous_pipe_envelope(self) -> None:
        runner = RUNNER.read_text(encoding="utf-8")
        for required in (
            "superconnect.mobile-core-abi-run-envelope",
            "startedMonotonicNs",
            "finishedMonotonicNs",
            '\\"observer\\"',
            "CLOCK_MONOTONIC",
            "pipe(",
            "fork(",
            "poll(",
            "kill(",
            "waitpid(",
            "dlsym(",
            "sc_android_core_abi_observe_fd_v1",
        ):
            self.assertIn(required, runner)
        self.assertRegex(runner, re.compile(r"argc\s*!=\s*3"))
        self.assertNotRegex(runner, r"\b(?:fopen|creat|mkstemp|tmpfile|unlink|rename)\s*\(")
        self.assertNotIn("getenv(", runner)
        self.assertNotIn("system(", runner)
        started = runner.index("monotonic_ns(&started)")
        fork = runner.index("fork()")
        self.assertLess(started, fork)
        child = runner.index("static void child_run")
        self.assertGreater(runner.index("dlopen(", child), child)
        self.assertIn("O_NOFOLLOW", runner)
        self.assertIn('"/proc/self/fd/%d"', runner)

    def test_host_runtime_gate_supports_both_macos_architectures(self) -> None:
        check = RUNTIME_CHECK.read_text(encoding="utf-8")
        self.assertIn("Darwin:arm64) target=aarch64-apple-darwin", check)
        self.assertIn("Darwin:x86_64) target=x86_64-apple-darwin", check)


if __name__ == "__main__":
    unittest.main()
