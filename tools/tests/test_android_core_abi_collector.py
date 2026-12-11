#!/usr/bin/env python3
"""Fake-adb tests for the manifest-only Android Core ABI device collector."""

from __future__ import annotations

import hashlib
import json
import os
import struct
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from typing import Mapping, Optional, Sequence
from unittest import mock
ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
from android_core_abi_apk import CANONICAL_SYMBOLS, OBSERVER_SYMBOL, WIRE_ENTRY  # noqa: E402
from android_core_abi_collector import (  # noqa: E402
    AndroidCoreAbiCollectorError,
    AndroidCoreAbiTools,
    AwaitingAndroidCoreAbiDevice,
    CommandResult,
    _CollectorFixture,
    _canonical_sdk_roots,
    collect_android_core_abi,
)
from android_core_abi_cli import main as collector_main, parse_args  # noqa: E402
import android_core_abi_sdk  # noqa: E402
from mobile_core_abi_product_behavior import BINDING_SCOPE, CONTRACT as BEHAVIOR_CONTRACT  # noqa: E402
TARGET = "fixture-android-arm64"
def elf64_arm64(tag: bytes) -> bytes:
    ident = b"\x7fELF\x02\x01\x01\x00" + b"\x00" * 8
    return struct.pack(
        "<16sHHIQQQIHHHHHH",
        ident,
        3,
        183,
        1,
        0,
        0,
        0,
        0,
        64,
        0,
        0,
        0,
        0,
        0,
    ) + tag
def observer() -> dict:
    vector = json.loads(
        (ROOT / "qa/contracts/core-abi-behavior-v1.vector.json").read_text(encoding="utf-8")
    )
    return {
        "contract": vector["probeContract"],
        "platform": "android",
        "architecture": "arm64",
        "observations": vector["observations"],
    }


class FakeDevice:
    def __init__(self, tools: AndroidCoreAbiTools) -> None:
        self.tools = tools
        self.mode = "pass"
        self.commands: list[list[str]] = []
        self.environments: list[dict[str, str]] = []
        self.remote: dict[str, bytes] = {}
        self.executions = 0

    def __call__(
        self,
        arguments: Sequence[str],
        timeout: int,
        environment: Optional[Mapping[str, str]],
    ) -> CommandResult:
        args = list(arguments)
        self.commands.append(args)
        self.environments.append(dict(environment or {}))
        if args[0] == str(self.tools.clang):
            output = Path(args[args.index("-o") + 1])
            output.write_bytes(elf64_arm64(b"runner"))
            output.chmod(0o700)
            return CommandResult(0, b"", b"")
        if args[0] != str(self.tools.adb):
            return CommandResult(99, b"", b"unexpected tool")
        adb = args[3:]
        if adb[:2] == ["devices", "-l"]:
            if self.mode == "missing-device":
                return CommandResult(0, b"List of devices attached\n\n", b"")
            return CommandResult(
                0,
                f"List of devices attached\n{TARGET}\tdevice product:fixture\n".encode(),
                b"",
            )
        if adb == ["shell", "/system/bin/getprop", "ro.product.cpu.abi"]:
            return CommandResult(0, b"arm64-v8a\n", b"")
        if adb[:3] == ["shell", "/system/bin/mktemp", "-d"]:
            return CommandResult(
                0, b"/data/local/tmp/superconnect-core-abi.A1b2C3\n", b""
            )
        if adb and adb[0] == "push":
            self.remote[adb[2]] = Path(adb[1]).read_bytes()
            return CommandResult(0, b"1 file pushed\n", b"")
        if adb[:2] == ["shell", "/system/bin/chmod"]:
            return CommandResult(0, b"", b"")
        if adb[:2] == ["shell", "/system/bin/sha256sum"]:
            digest = hashlib.sha256(self.remote[adb[2]]).hexdigest()
            if self.mode == "device-mutated" and self.executions:
                digest = "0" * 64
            return CommandResult(0, f"{digest}  {adb[2]}\n".encode(), b"")
        if adb[:3] == ["exec-out", "/system/bin/env", "-i"]:
            self.executions += 1
            if self.mode.startswith("runtime-unavailable-"):
                return CommandResult(int(self.mode.rsplit("-", 1)[1]), b"", b"")
            nonce = adb[-1]
            document = {
                "contract": {
                    "name": "superconnect.mobile-core-abi-run-envelope",
                    "version": 1,
                },
                "nonce": nonce,
                "startedMonotonicNs": self.executions * 200 - 100,
                "finishedMonotonicNs": self.executions * 200,
                "observer": observer(),
            }
            if "bad-envelope" in self.mode:
                document["nonce"] = "0" * 64
            return CommandResult(
                0,
                json.dumps(document, separators=(",", ":")).encode() + b"\n",
                b"",
            )
        if adb[:3] == ["shell", "/system/bin/rm", "-rf"]:
            if "cleanup-failure" in self.mode:
                return CommandResult(1, b"", b"fixture cleanup failure")
            return CommandResult(0, b"", b"")
        return CommandResult(98, b"", b"unexpected adb command")


class Fixture:
    def __init__(self) -> None:
        build = ROOT / ".build"
        build.mkdir(exist_ok=True)
        self.temporary = tempfile.TemporaryDirectory(
            prefix="sc-android-core-abi-collector-", dir=build
        )
        self.root = Path(self.temporary.name)
        self.manifest = self.root / "release-manifest-v2.json"
        self.output = self.root / "evidence.json"
        self.adb = self._tool("adb", "#!/bin/sh\nexit 99\n")
        self.clang = self._tool("aarch64-linux-android24-clang", "#!/bin/sh\nexit 99\n")
        symbols = "".join(
            f"printf '%s\\n' '{symbol} T 0 1'\n"
            for symbol in (*CANONICAL_SYMBOLS, OBSERVER_SYMBOL)
        )
        self.nm = self._tool("llvm-nm", "#!/bin/sh\n" + symbols)
        self.tools = AndroidCoreAbiTools(self.adb, self.clang, self.nm)
        self.device = FakeDevice(self.tools)
        self.before_final_verify = None
        self.before_publish = None
        self._write_manifest()

    def close(self) -> None:
        self.temporary.cleanup()

    def _tool(self, name: str, contents: str) -> Path:
        path = self.root / name
        path.write_text(contents, encoding="utf-8")
        path.chmod(0o755)
        return path

    @staticmethod
    def _apk_bytes() -> bytes:
        temporary = tempfile.SpooledTemporaryFile()
        with zipfile.ZipFile(temporary, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            archive.writestr(WIRE_ENTRY, elf64_arm64(b"standard"))
            archive.writestr("assets/edition", b"standard")
        temporary.seek(0)
        return temporary.read()

    def _write_manifest(self) -> None:
        payload = self._apk_bytes()
        digest = hashlib.sha256(payload).hexdigest()
        relative = f"artifacts/android/superconnect-standard-{digest}.apk"
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(payload)
        document = {
            "contract": {"name": "superconnect.release-manifest", "version": 2},
            "release": {
                "id": "fixture-release",
                "gitSha": "1" * 40,
                "dirty": False,
                "createdAtUtc": "2026-08-15T00:00:00Z",
                "version": "1.0.0",
                "build": "1",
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
                "companionCompatibilityId": "fixture",
                "coreAbi": 1,
                "protocol": {
                    "frame": 1,
                    "auth": "SC-AUTH-v1",
                    "record": "SC-RECORD-v1",
                    "capability": 1,
                },
            },
            "artifacts": [
                self._artifact(
                    "android", relative, digest, "com.fixture.android", ["receiver", "sender"]
                ),
                self._artifact(
                    "macos", "unused-mac.zip", "4" * 64,
                    "com.fixture.mac", ["sender"]
                ),
            ],
        }
        self.manifest.write_text(json.dumps(document, sort_keys=True), encoding="utf-8")

    @staticmethod
    def _artifact(
        platform: str, file: str, digest: str, bundle_id: str, roles: list[str]
    ) -> dict:
        schemes = {
            "android": "android-apk",
            "harmonyos": "harmony-profile",
            "macos": "codesign",
        }
        markers = {
            "android": "sc_android_standard_composition_v1",
            "harmonyos": "sc_harmony_standard_composition_v1",
            "macos": "sc_mac_standard_composition_v1",
        }
        return {
            "name": f"{platform}-standard",
            "file": file,
            "platform": platform,
            "roles": roles,
            "edition": "standard",
            "bundleId": bundle_id,
            "version": "1.0.0",
            "build": "1",
            "capabilities": ["authenticated-records", "receive", "send"],
            "productMarkers": [markers[platform]],
            "signing": {
                "scheme": schemes[platform],
                "certificateSha256": "5" * 64,
                "verified": True,
            },
            "kind": "file",
            "sha256": digest,
        }

    def collect(self) -> dict:
        collect_android_core_abi(
            self.manifest,
            TARGET,
            self.output,
            _fixture=_CollectorFixture(
                self.tools,
                self.device,
                self.before_final_verify,
                self.before_publish,
            ),
        )
        return json.loads(self.output.read_text(encoding="utf-8"))


class AndroidCoreAbiCollectorTests(unittest.TestCase):
    def setUp(self) -> None:
        self.fixture = Fixture()

    def tearDown(self) -> None:
        self.fixture.close()

    def test_collects_exact_uniform_evidence_shape_without_ui_commands(self) -> None:
        evidence = self.fixture.collect()
        self.assertEqual(
            {
                "contract",
                "bindingScope",
                "platform",
                "releaseId",
                "releaseManifestSha256",
                "targetSha256",
                "runner",
                "artifacts",
            },
            set(evidence),
        )
        self.assertEqual(BEHAVIOR_CONTRACT, evidence["contract"])
        self.assertEqual(BINDING_SCOPE, evidence["bindingScope"])
        self.assertEqual("android", evidence["platform"])
        self.assertEqual({"sha256", "architecture"}, set(evidence["runner"]))
        self.assertEqual(["standard"], [item["manifestArtifact"]["edition"] for item in evidence["artifacts"]])
        for artifact in evidence["artifacts"]:
            self.assertEqual(
                {"manifestArtifact", "membership", "deviceRun"}, set(artifact)
            )
            self.assertEqual(
                {"name", "file", "kind", "sha256", "edition"},
                set(artifact["manifestArtifact"]),
            )
            self.assertEqual(
                {"kind", "memberPath", "outerSha256", "memberSha256"},
                set(artifact["membership"]),
            )
            self.assertEqual("android-apk-zip-member", artifact["membership"]["kind"])
            self.assertEqual(WIRE_ENTRY, artifact["membership"]["memberPath"])
            self.assertEqual(
                {
                    "runEnvelope",
                    "deviceLibrarySha256Before",
                    "deviceLibrarySha256After",
                    "deviceRunnerSha256Before",
                    "deviceRunnerSha256After",
                },
                set(artifact["deviceRun"]),
            )
        invocations = [" ".join(command) for command in self.fixture.device.commands]
        forbidden = (" install ", " am start ", "MediaProjection", " force-stop ")
        self.assertFalse(any(token in command for command in invocations for token in forbidden))

    def test_missing_device_is_exit75_class_and_publishes_nothing(self) -> None:
        self.fixture.device.mode = "missing-device"
        with self.assertRaises(AwaitingAndroidCoreAbiDevice):
            self.fixture.collect()
        self.assertFalse(self.fixture.output.exists())
        self.assertFalse(any(command[0] == str(self.fixture.clang) for command in self.fixture.device.commands))

    def test_missing_pinned_toolchain_is_exit75_class_and_publishes_nothing(self) -> None:
        unavailable = AwaitingAndroidCoreAbiDevice("android-toolchain-unavailable")
        with mock.patch(
            "android_core_abi_collector._locate_tools", side_effect=unavailable
        ):
            with self.assertRaises(AwaitingAndroidCoreAbiDevice):
                collect_android_core_abi(
                    self.fixture.manifest, TARGET, self.fixture.output
                )
        self.assertFalse(self.fixture.output.exists())

    def test_bad_or_replayed_raw_and_device_mutation_publish_nothing(self) -> None:
        for mode in ("bad-envelope", "device-mutated"):
            with self.subTest(mode=mode):
                self.fixture.device.mode = mode
                with self.assertRaises(AndroidCoreAbiCollectorError):
                    self.fixture.collect()
                self.assertFalse(self.fixture.output.exists())
                self.fixture.device.commands.clear()
                self.fixture.device.remote.clear()
                self.fixture.device.executions = 0

    def test_connected_but_runtime_unavailable_is_exit75_class(self) -> None:
        for status in (75, 126, 127):
            with self.subTest(status=status):
                self.fixture.device.mode = f"runtime-unavailable-{status}"
                with self.assertRaises(AwaitingAndroidCoreAbiDevice) as caught:
                    self.fixture.collect()
                self.assertEqual("device-runtime-unavailable", caught.exception.code)
                self.assertFalse(self.fixture.output.exists())
                self.fixture.device.commands.clear()
                self.fixture.device.environments.clear()
                self.fixture.device.remote.clear()
                self.fixture.device.executions = 0

    def test_public_cli_maps_runtime_unavailable_to_exit75_without_output(self) -> None:
        arguments = [
            "--release-manifest",
            str(self.fixture.manifest),
            "--target",
            TARGET,
            "--output",
            str(self.fixture.output),
        ]
        with mock.patch(
            "android_core_abi_cli.collect_android_core_abi",
            side_effect=AwaitingAndroidCoreAbiDevice(
                "device-runtime-unavailable", "runner exit 75"
            ),
        ):
            self.assertEqual(75, collector_main(arguments))
        self.assertFalse(self.fixture.output.exists())

    def test_host_and_device_execution_ignore_caller_environment_poison(self) -> None:
        poison = {
            "ANDROID_HOME": str(self.fixture.root / "fake-sdk"),
            "ANDROID_SDK_ROOT": str(self.fixture.root / "fake-sdk-root"),
            "ANDROID_SERIAL": "attacker",
            "ADB_SERVER_SOCKET": "tcp:attacker:5037",
            "LD_LIBRARY_PATH": str(self.fixture.root),
            "DYLD_INSERT_LIBRARIES": str(self.fixture.nm),
            "LIBPATH": str(self.fixture.root),
            "PATH": str(self.fixture.root),
            "HOME": str(self.fixture.root),
        }
        with mock.patch.dict(os.environ, poison, clear=False):
            roots = _canonical_sdk_roots()
            self.fixture.collect()
        self.assertNotIn(self.fixture.root / "fake-sdk", roots)
        forbidden = set(poison) - {"PATH", "HOME"}
        for environment in self.fixture.device.environments:
            self.assertFalse(forbidden & set(environment))
            self.assertEqual("/usr/bin:/bin", environment["PATH"])
            self.assertNotEqual(poison["HOME"], environment["HOME"])
        device_commands = [command[3:] for command in self.fixture.device.commands]
        self.assertTrue(
            any(
                command[:3] == ["exec-out", "/system/bin/env", "-i"]
                for command in device_commands
            )
        )

    def test_canonical_sdk_locator_rejects_symlinked_standard_root(self) -> None:
        real = self.fixture.root / "sdk-real"
        real.mkdir()
        linked = self.fixture.root / "sdk-link"
        os.symlink(real, linked)
        with mock.patch(
            "android_core_abi_sdk._canonical_sdk_roots", return_value=(linked,)
        ):
            with self.assertRaises(AndroidCoreAbiCollectorError) as caught:
                android_core_abi_sdk._locate_tools()
        self.assertEqual("android-sdk-link", caught.exception.code)

    def test_unsupported_host_is_exit75_class_before_tool_discovery(self) -> None:
        cases = (("win32", "AMD64"), ("linux", "aarch64"), ("linux", "x86_64"))
        for host_platform, machine in cases:
            with self.subTest(platform=host_platform, machine=machine), mock.patch(
                "android_core_abi_sdk.sys.platform", host_platform
            ), mock.patch("android_core_abi_sdk.platform.machine", return_value=machine):
                with self.assertRaises(AwaitingAndroidCoreAbiDevice) as caught:
                    android_core_abi_sdk._locate_tools()
                self.assertEqual("android-host-unsupported", caught.exception.code)
                self.assertFalse(self.fixture.output.exists())

    def test_late_manifest_mutation_after_temp_cleanup_publishes_nothing(self) -> None:
        def mutate() -> None:
            self.fixture.manifest.write_bytes(self.fixture.manifest.read_bytes() + b" ")

        self.fixture.before_final_verify = mutate
        with self.assertRaises(AndroidCoreAbiCollectorError):
            self.fixture.collect()
        self.assertFalse(self.fixture.output.exists())

    def test_mutation_after_publication_preparation_publishes_nothing(self) -> None:
        def mutate() -> None:
            self.fixture.manifest.write_bytes(self.fixture.manifest.read_bytes() + b" ")

        self.fixture.before_publish = mutate
        with self.assertRaises(AndroidCoreAbiCollectorError):
            self.fixture.collect()
        self.assertFalse(self.fixture.output.exists())

    def test_cleanup_failure_is_hard_even_when_run_also_failed(self) -> None:
        self.fixture.device.mode = "bad-envelope-cleanup-failure"
        with self.assertRaises(AndroidCoreAbiCollectorError) as caught:
            self.fixture.collect()
        self.assertEqual("device-cleanup", caught.exception.code)
        self.assertIn("device-run-envelope", caught.exception.detail)
        self.assertFalse(self.fixture.output.exists())

    def test_public_cli_is_exact_and_has_no_member_or_runner_parameters(self) -> None:
        arguments = [
            "--release-manifest",
            "manifest.json",
            "--target",
            TARGET,
            "--output",
            "evidence.json",
        ]
        parsed = parse_args(arguments)
        self.assertEqual(TARGET, parsed.target)
        for forbidden in ("standard_apk", "member", "runner", "command"):
            self.assertFalse(hasattr(parsed, forbidden))
        with self.assertRaises(SystemExit):
            parse_args(["--release-man", "manifest.json", *arguments[2:]])
        with self.assertRaises(SystemExit):
            parse_args(arguments + ["--target", TARGET])


if __name__ == "__main__":
    unittest.main()
