#!/usr/bin/env python3
"""Manifest/device fixtures for the Harmony exact-member collector."""

from __future__ import annotations

import copy
import hashlib
import importlib.util
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

import harmony_core_abi_collector as collector  # noqa: E402
from core_abi_product_paths import artifact_state  # noqa: E402
from harmony_core_abi_collector import (  # noqa: E402
    CollectorDependencies,
    HarmonyCollectorError,
    collect_evidence,
)
from harmony_core_abi_member import (  # noqa: E402
    CANONICAL_OBSERVER_SYMBOLS,
    CORE_OBSERVER_SYMBOL,
    HarmonyCoreAbiMemberError,
)
from mobile_core_abi_product_behavior import MobileProductBehaviorError  # noqa: E402


class TextSymbolInspector:
    def symbols(self, path: Path) -> set[str]:
        return set(path.read_text(encoding="utf-8").splitlines())


class FakeRunnerBuilder:
    def build(self, destination: Path) -> Path:
        destination.write_bytes(b"fixture-ohos-arm64-runner\n")
        return destination


class FakeDevice:
    def __init__(self, vector: dict) -> None:
        self.vector = vector
        self.awaiting = False
        self.invalid_observer = False
        self.bad_library_hash = False
        self.mutate = None
        self.mutate_host = None
        self.runs = []

    def select(self, target: str) -> str:
        if self.awaiting:
            raise HarmonyCollectorError("hdc-empty", "", awaiting=True)
        return hashlib.sha256(target.encode()).hexdigest()

    def run_member(self, target, runner, member, nonce):
        if self.mutate_host is not None:
            self.mutate_host.write_bytes(b"mutated-host-input\n")
            self.mutate_host = None
        if self.mutate is not None:
            self.mutate.write_bytes(b"mutated-after-snapshot\n")
            self.mutate = None
        observer = {
            "contract": copy.deepcopy(self.vector["probeContract"]),
            "platform": "harmonyos",
            "architecture": "arm64",
            "observations": copy.deepcopy(self.vector["observations"]),
        }
        if self.invalid_observer:
            observer["observations"]["abiVersion"] = 99
        run = {
            "contract": {
                "name": "superconnect.mobile-core-abi-run-envelope",
                "version": 1,
            },
            "nonce": nonce,
            "startedMonotonicNs": 100 + len(self.runs) * 20,
            "finishedMonotonicNs": 110 + len(self.runs) * 20,
            "observer": observer,
        }
        self.runs.append((target, runner.read_bytes(), member.edition, nonce))
        library = "f" * 64 if self.bad_library_hash else member.member_sha256
        runner_hash = hashlib.sha256(runner.read_bytes()).hexdigest()
        return {
            "runEnvelope": run,
            "deviceLibrarySha256Before": library,
            "deviceLibrarySha256After": library,
            "deviceRunnerSha256Before": runner_hash,
            "deviceRunnerSha256After": runner_hash,
        }


class HarmonyCoreAbiCollectorTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(
            prefix="sc-harmony-collector-", dir=ROOT / ".build"
        )
        self.root = Path(self.temporary.name)
        self.release_set = self.root / "release-set"
        self.release_set.mkdir()
        self.symbols = CANONICAL_OBSERVER_SYMBOLS | {
            CORE_OBSERVER_SYMBOL,
            "sc_harmony_wire_active_marker_v1",
        }
        self.harmony = self.write_hap("standard")
        self.mac = self.write_file_artifact(
            "macos", "standard", b"mac-standard\n", ".appbin"
        )
        self.manifest = self.write_manifest()
        self.vector = json.loads(
            (ROOT / "qa/contracts/core-abi-behavior-v1.vector.json").read_text()
        )
        self.device = FakeDevice(self.vector)
        self.dependencies = CollectorDependencies(
            TextSymbolInspector(), FakeRunnerBuilder(), self.device
        )
        self.output = self.release_set / "harmony-core-abi-evidence.json"

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def write_hap(self, edition: str) -> tuple[str, str]:
        temporary = self.root / ("%s.hap" % edition)
        with zipfile.ZipFile(temporary, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("ets/modules.abc", (edition + "-composition").encode())
            archive.writestr(
                "libs/arm64-v8a/libsuperconnect.so",
                "\n".join(sorted(self.symbols)) + "\n",
            )
        digest = hashlib.sha256(temporary.read_bytes()).hexdigest()
        relative = "artifacts/harmonyos/superconnect-standard-%s.hap" % digest
        final = self.release_set / relative
        final.parent.mkdir(parents=True, exist_ok=True)
        temporary.replace(final)
        return relative, digest

    def write_file_artifact(
        self, platform: str, edition: str, content: bytes, suffix: str
    ) -> tuple[str, str]:
        digest = hashlib.sha256(content).hexdigest()
        relative = "artifacts/%s/superconnect-%s-%s%s" % (
            platform, edition, digest, suffix
        )
        path = self.release_set / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)
        return relative, digest

    def artifact(self, platform: str, edition: str, value: tuple[str, str]) -> dict:
        is_harmony = platform == "harmonyos"
        scheme = "harmony-profile" if is_harmony else "codesign"
        marker = (
            "sc_harmony_standard_composition_v1"
            if is_harmony
            else "sc_mac_standard_composition_v1"
        )
        return {
            "name": "%s-standard" % ("harmony" if is_harmony else "mac"),
            "file": value[0],
            "kind": "file",
            "sha256": value[1],
            "platform": platform,
            "roles": ["receiver"] if is_harmony else ["sender"],
            "edition": edition,
            "bundleId": "com.superconnect.%s.%s" % (platform, edition),
            "version": "0.2.1",
            "build": "3",
            "capabilities": [
                "authenticated-records",
                "tcp-receiver" if is_harmony else "tcp-source",
            ],
            "productMarkers": [marker],
            "signing": {
                "scheme": scheme,
                "certificateSha256": "5" * 64,
                "verified": True,
            },
        }

    def write_manifest(self) -> Path:
        artifacts = [
            self.artifact("harmonyos", "standard", self.harmony),
            self.artifact("macos", "standard", self.mac),
        ]
        artifacts.sort(key=lambda item: (item["platform"], item["name"]))
        document = {
            "contract": {"name": "superconnect.release-manifest", "version": 2},
            "release": {
                "id": "fixture-release-1",
                "gitSha": "1" * 40,
                "dirty": False,
                "createdAtUtc": "2026-08-15T00:00:00Z",
                "version": "0.2.1",
                "build": "3",
            },
            "commercial": {
                "edition": "standard",
                "storefront": "appgallery",
                "salesModel": "paid-download",
                "currency": "CNY",
                "priceMinor": 600,
                "listingId": "fixture-superconnect-standard",
            },
            "compatibility": {
                "companionCompatibilityId": "sc-core1-frame1-auth1-cap1",
                "coreAbi": 1,
                "protocol": {
                    "frame": 1,
                    "auth": "SC-AUTH-v1",
                    "record": "SC-RECORD-v1",
                    "capability": 1,
                },
            },
            "artifacts": artifacts,
        }
        path = self.release_set / "release-manifest-v2.json"
        path.write_text(json.dumps(document, indent=2, sort_keys=True) + "\n")
        return path

    def test_manifest_bound_standard_runs_fresh_envelope_and_publishes_common_shape(self) -> None:
        document = collect_evidence(
            self.manifest, "fixture-target", self.output, self.dependencies
        )
        self.assertEqual(1, len(self.device.runs))
        self.assertEqual(
            {
                "contract", "bindingScope", "platform", "releaseId",
                "releaseManifestSha256", "targetSha256", "runner", "artifacts",
            },
            set(document),
        )
        self.assertEqual(
            ["standard"],
            [item["manifestArtifact"]["edition"] for item in document["artifacts"]],
        )
        self.assertEqual(document, json.loads(self.output.read_text()))

    def test_unready_device_and_connected_failures_publish_no_evidence(self) -> None:
        self.device.awaiting = True
        with self.assertRaises(HarmonyCollectorError) as unavailable:
            collect_evidence(self.manifest, "fixture-target", self.output, self.dependencies)
        self.assertTrue(unavailable.exception.awaiting)
        self.assertFalse(self.output.exists())

        self.device.awaiting = False
        self.device.invalid_observer = True
        with self.assertRaises(MobileProductBehaviorError) as invalid:
            collect_evidence(self.manifest, "fixture-target", self.output, self.dependencies)
        self.assertEqual("run-observer", invalid.exception.code)
        self.assertFalse(self.output.exists())

        self.device.invalid_observer = False
        self.device.bad_library_hash = True
        with self.assertRaises(MobileProductBehaviorError) as changed:
            collect_evidence(self.manifest, "fixture-target", self.output, self.dependencies)
        self.assertEqual("device-library-hash", changed.exception.code)
        self.assertFalse(self.output.exists())

    def test_manifest_or_outer_mutation_is_detected_before_publish(self) -> None:
        self.device.mutate = self.release_set / self.harmony[0]
        with self.assertRaises(
            (HarmonyCollectorError, HarmonyCoreAbiMemberError, MobileProductBehaviorError)
        ):
            collect_evidence(self.manifest, "fixture-target", self.output, self.dependencies)
        self.assertFalse(self.output.exists())

    def test_final_context_recheck_precedes_irreversible_publication(self) -> None:
        original = collector.verify_release_context
        calls = 0

        def fail_final(context):
            nonlocal calls
            calls += 1
            if calls == 2:
                self.manifest.write_bytes(self.manifest.read_bytes() + b" ")
            return original(context)

        with mock.patch(
            "harmony_core_abi_collector.verify_release_context",
            side_effect=fail_final,
        ):
            with self.assertRaises(HarmonyCollectorError) as caught:
                collect_evidence(
                    self.manifest, "fixture-target", self.output, self.dependencies
                )
        self.assertEqual("manifest-mutated", caught.exception.code)
        self.assertEqual(2, calls)
        self.assertFalse(self.output.exists())

    def test_publication_prepare_window_rechecks_manifest_and_outer(self) -> None:
        def mutate() -> None:
            self.manifest.write_bytes(self.manifest.read_bytes() + b" ")

        with self.assertRaises(HarmonyCollectorError) as caught:
            collect_evidence(
                self.manifest,
                "fixture-target",
                self.output,
                self.dependencies,
                _before_publish=mutate,
            )
        self.assertEqual("manifest-mutated", caught.exception.code)
        self.assertFalse(self.output.exists())

    def test_host_tools_and_runner_source_are_rechecked_after_run_and_before_publish(self) -> None:
        host_root = self.root / "host-inputs"
        host_root.mkdir()
        paths = [host_root / name for name in ("hdc", "clang", "llvm-nm", "runner.c")]

        def dependencies():
            for index, path in enumerate(paths):
                path.write_bytes(("host-input-%d\n" % index).encode())
            states = tuple(artifact_state(path, "host-input") for path in paths)
            return CollectorDependencies(
                TextSymbolInspector(), FakeRunnerBuilder(), self.device, states
            )

        for phase in ("post-run", "before-publish"):
            for path in paths:
                with self.subTest(phase=phase, path=path.name):
                    current = dependencies()
                    self.device.runs.clear()
                    output = self.release_set / ("%s-%s.json" % (phase, path.name))
                    before_publish = None
                    if phase == "post-run":
                        self.device.mutate_host = path
                    else:
                        before_publish = lambda candidate=path: candidate.write_bytes(
                            b"mutated-before-publication\n"
                        )
                    with self.assertRaises(HarmonyCollectorError) as caught:
                        collect_evidence(
                            self.manifest,
                            "fixture-target",
                            output,
                            current,
                            _before_publish=before_publish,
                        )
                    self.assertEqual("host-input-mutated", caught.exception.code)
                    self.assertFalse(output.exists())

    def test_production_dependencies_capture_exact_tools_and_runner_source(self) -> None:
        deveco = self.root / "deveco"
        paths = (
            deveco / "sdk/default/openharmony/toolchains/hdc",
            deveco / "sdk/default/openharmony/native/llvm/bin/clang-15",
            deveco / "sdk/default/openharmony/native/llvm/bin/llvm-nm",
            self.root / "runner-source.c",
        )
        for index, path in enumerate(paths):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(("production-host-input-%d\n" % index).encode())
            if index < 3:
                path.chmod(0o700)
        with mock.patch.object(collector, "DEVECO", deveco), mock.patch.object(
            collector, "RUNNER_SOURCE", paths[3]
        ):
            dependencies = collector.production_dependencies()
        self.assertEqual(paths, tuple(state.path for state in dependencies.host_states))
        self.assertEqual(
            tuple(hashlib.sha256(path.read_bytes()).hexdigest() for path in paths),
            tuple(state.sha256 for state in dependencies.host_states),
        )

    def test_constructor_and_runner_keep_ability_and_persistent_output_out_of_gate(self) -> None:
        napi = (ROOT / "harmony/entry/src/main/cpp/napi_init.cpp").read_text()
        constructor = napi.split(
            'extern "C" __attribute__((constructor)) void RegisterSuperconnectModule(void) {'
        )[1].split("}", 1)[0]
        self.assertEqual("napi_module_register(&g_module);", constructor.strip())
        self.assertNotIn("Init(", constructor)
        runner = (ROOT / "tools/harmony_core_abi_member_runner.c").read_text()
        for required in (
            "fork()", "pipe(pipes)", "CLOCK_MONOTONIC", "RUN_TIMEOUT_NS",
            "sc_harmony_core_abi_observe_fd_v1", "/proc/self/fd/%d",
            "superconnect.mobile-core-abi-run-envelope",
        ):
            self.assertIn(required, runner)
        for forbidden in ("aa start", "Ability", "napi_module_register", "fopen("):
            self.assertNotIn(forbidden, runner)

    def test_runner_reaps_partial_timeout_and_eof_hang_children(self) -> None:
        compiler = shutil.which("clang")
        if compiler is None:
            self.skipTest("clang is required")
        harness = self.root / "runner_lifecycle.c"
        source = ROOT / "tools/harmony_core_abi_member_runner.c"
        harness.write_text(
            r'''
#define RUN_TIMEOUT_NS UINT64_C(100000000)
#define main ignored_runner_main
#include "'''
            + str(source)
            + r'''"
#undef main

int main(int argc, char** argv) {
    int pipes[2];
    pid_t child;
    uint64_t started;
    unsigned char output[MAX_OBSERVER_BYTES + 1U];
    size_t output_size = 0;
    int result;
    int status = 0;
    if (argc != 2 || pipe(pipes) != 0 || !monotonic_ns(&started)) return 10;
    child = fork();
    if (child < 0) return 11;
    if (child == 0) {
        close(pipes[0]);
        if (strcmp(argv[1], "partial") == 0) {
            if (write(pipes[1], "{", 1) != 1) _exit(90);
            close(pipes[1]);
            _exit(CHILD_OBSERVER_FAILED);
        }
        if (strcmp(argv[1], "closehang") == 0) {
            close(pipes[1]);
            for (;;) pause();
        }
        if (strcmp(argv[1], "signal") == 0) {
            close(pipes[1]);
            raise(SIGSEGV);
        }
        if (strcmp(argv[1], "unavailable") == 0) {
            close(pipes[1]);
            _exit(CHILD_DLOPEN_UNAVAILABLE);
        }
        for (;;) pause();
    }
    close(pipes[1]);
    result = collect_child(
        child, pipes[0], started + RUN_TIMEOUT_NS, output, &output_size);
    close(pipes[0]);
    if (strcmp(argv[1], "partial") == 0 && result != 1) return 12;
    if (strcmp(argv[1], "timeout") == 0 && result != 1) return 13;
    if (strcmp(argv[1], "closehang") == 0 && result != 1) return 15;
    if (strcmp(argv[1], "signal") == 0 && result != 1) return 16;
    if (strcmp(argv[1], "unavailable") == 0 && result != 75) return 17;
    errno = 0;
    if (waitpid(child, &status, WNOHANG) != -1 || errno != ECHILD) return 14;
    return 0;
}
''',
            encoding="utf-8",
        )
        executable = self.root / "runner_lifecycle"
        subprocess.run(
            [compiler, "-std=c11", "-Wall", "-Wextra", "-Werror", str(harness),
             "-o", str(executable)],
            check=True,
            capture_output=True,
            text=True,
        )
        for mode in ("partial", "timeout", "closehang", "signal", "unavailable"):
            subprocess.run(
                [str(executable), mode], check=True, capture_output=True, timeout=3
            )

    def test_public_cli_exposes_only_manifest_target_and_output(self) -> None:
        path = ROOT / "tools/collect-harmony-core-abi-member-v1.py"
        spec = importlib.util.spec_from_file_location("harmony_member_cli", path)
        module = importlib.util.module_from_spec(spec)
        assert spec.loader is not None
        spec.loader.exec_module(module)
        parsed = module.parse_args(
            [
                "--release-manifest", "release.json",
                "--target", "device-1",
                "--output", "evidence.json",
            ]
        )
        self.assertEqual(Path("release.json"), parsed.release_manifest)
        self.assertEqual("device-1", parsed.target)
        self.assertEqual(Path("evidence.json"), parsed.output)
        for invalid in (
            ["--release", "release.json", "--target", "device-1", "--output", "out"],
            [
                "--release-manifest", "release.json", "--target", "device-1",
                "--target", "device-2", "--output", "out",
            ],
            [
                "--release-manifest", "release.json", "--target", "device-1",
                "--output", "out", "--runner", "other",
            ],
        ):
            with self.assertRaises(SystemExit) as caught:
                module.parse_args(invalid)
            self.assertEqual(2, caught.exception.code)


if __name__ == "__main__":
    unittest.main()
