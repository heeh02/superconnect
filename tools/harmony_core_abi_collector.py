#!/usr/bin/env python3
"""Collect manifest-bound Harmony native-member Core ABI device evidence."""

from __future__ import annotations

import hashlib
import os
import re
import secrets
import subprocess
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Dict, NoReturn, Protocol, Sequence, Set

from core_abi_product_paths import (
    MAX_MANIFEST_BYTES,
    ArtifactState,
    ByteSnapshot,
    ProductPathError,
    artifact_state,
    lexical_contained_path,
    read_json_snapshot,
    verify_artifact_state,
    verify_byte_snapshot,
)
from harmony_core_abi_member import (
    ExactNativeMember,
    exact_native_member,
)
from harmony_release_archive import HarmonyReleaseArtifactError
from mobile_core_abi_product_behavior import (
    build_evidence,
    parse_run_envelope_bytes,
    publish_evidence,
)
from release_manifest import ReleaseManifestError
from release_manifest_v2 import validate_manifest


DEVECO = Path("/Applications/DevEco-Studio.app/Contents")
RUNNER_SOURCE = Path(__file__).resolve().with_name("harmony_core_abi_member_runner.c")
TARGET_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$")
MAX_COMMAND_OUTPUT = 256 * 1024
MAX_SYMBOL_OUTPUT = 4 * 1024 * 1024


class HarmonyCollectorError(Exception):
    def __init__(self, code: str, detail: str, awaiting: bool = False) -> None:
        super().__init__(detail)
        self.code = code
        self.detail = detail
        self.awaiting = awaiting


def fail(code: str, detail: str) -> NoReturn:
    raise HarmonyCollectorError(code, detail)


def awaiting(code: str, detail: str = "") -> NoReturn:
    raise HarmonyCollectorError(code, detail, awaiting=True)


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    try:
        with path.open("rb") as source:
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(chunk)
    except OSError as error:
        fail("file-hash", str(error))
    return digest.hexdigest()


@dataclass(frozen=True)
class ReleaseContext:
    manifest: Dict[str, Any]
    snapshot: ByteSnapshot
    artifact: Dict[str, Any]
    path: Path
    state: Any


def _minimal_artifact(value: Dict[str, Any]) -> Dict[str, Any]:
    return {
        field: value[field]
        for field in ("name", "file", "kind", "sha256", "edition")
    }


def load_release_context(path: Path) -> ReleaseContext:
    manifest_path = Path(path)
    try:
        snapshot = read_json_snapshot(
            manifest_path, MAX_MANIFEST_BYTES, "manifest-file"
        )
        manifest = validate_manifest(
            snapshot.document, manifest_path, verify_artifacts=False
        )
        selected = [
            value for value in manifest["artifacts"]
            if value["platform"] == "harmonyos"
        ]
        if len(selected) != 1 or selected[0]["edition"] != "standard":
            fail("standard-artifact", "release manifest requires one Harmony Standard artifact")
        artifact = selected[0]
        suffix = Path(artifact["file"]).suffix.lower()
        if suffix not in (".hap", ".app"):
            fail("artifact-format", "Harmony final artifact must be .hap or .app")
        expected = "artifacts/harmonyos/superconnect-standard-%s%s" % (
            artifact["sha256"], suffix
        )
        if (
            artifact["name"] != "harmony-standard"
            or artifact["kind"] != "file"
            or artifact["file"] != expected
        ):
            fail("content-addressed-artifact", "Harmony Standard artifact path is not canonical")
        candidate = lexical_contained_path(
            manifest_path.parent, artifact["file"], "artifact-link"
        )
        state = artifact_state(candidate)
        if (state.kind, state.sha256) != (artifact["kind"], artifact["sha256"]):
            fail("artifact-hash", "Harmony artifact differs from release manifest")
        verify_byte_snapshot(snapshot, "manifest-mutated")
    except ProductPathError as error:
        fail(error.code, error.detail)
    except ReleaseManifestError as error:
        fail("release-manifest", "%s: %s" % (error.code, error.detail))
    return ReleaseContext(manifest, snapshot, artifact, candidate, state)


def verify_release_context(context: ReleaseContext) -> None:
    try:
        verify_byte_snapshot(context.snapshot, "manifest-mutated")
        verify_artifact_state(context.state)
    except ProductPathError as error:
        fail(error.code, error.detail)


class ToolRunner:
    @staticmethod
    def run(
        command: Sequence[str], timeout: int = 30,
        maximum_output: int = MAX_COMMAND_OUTPUT,
    ) -> subprocess.CompletedProcess:
        try:
            result = subprocess.run(
                list(command),
                capture_output=True,
                check=False,
                timeout=timeout,
                env={"PATH": "/usr/bin:/bin", "LANG": "C", "LC_ALL": "C"},
            )
        except (OSError, subprocess.TimeoutExpired) as error:
            awaiting("tool-unavailable", str(error))
        if len(result.stdout) > maximum_output or len(result.stderr) > maximum_output:
            fail("command-output", "tool output exceeded fixed bound")
        return result


class FixedLlvmNmInspector:
    def __init__(self, llvm_nm: Path, runner: ToolRunner) -> None:
        self.llvm_nm = llvm_nm
        self.runner = runner

    def symbols(self, library_path: Path) -> Set[str]:
        if self.llvm_nm.is_symlink() or not self.llvm_nm.is_file() or not os.access(
            self.llvm_nm, os.X_OK
        ):
            awaiting("llvm-nm-unavailable")
        result = self.runner.run(
            [str(self.llvm_nm), "-D", "--defined-only", str(library_path)],
            maximum_output=MAX_SYMBOL_OUTPUT,
        )
        if result.returncode != 0 or result.stderr:
            fail("native-tool", "llvm-nm rejected exact native member")
        try:
            output = result.stdout.decode("utf-8", "strict")
        except UnicodeError:
            fail("native-tool", "llvm-nm output is not UTF-8")
        return {line.split()[-1] for line in output.splitlines() if line.split()}


class RunnerBuilder(Protocol):
    def build(self, destination: Path) -> Path:
        ...


class FixedRunnerBuilder:
    def __init__(self, clang: Path, sysroot: Path, runner: ToolRunner) -> None:
        self.clang = clang
        self.sysroot = sysroot
        self.runner = runner

    def build(self, destination: Path) -> Path:
        if (
            self.clang.is_symlink()
            or not self.clang.is_file()
            or not os.access(self.clang, os.X_OK)
            or self.sysroot.is_symlink()
            or not self.sysroot.is_dir()
            or RUNNER_SOURCE.is_symlink()
            or not RUNNER_SOURCE.is_file()
        ):
            awaiting("runner-toolchain-unavailable")
        result = self.runner.run(
            [
                str(self.clang),
                "--target=aarch64-linux-ohos",
                "--sysroot=%s" % self.sysroot,
                "-std=c11", "-O2", "-Wall", "-Wextra", "-Werror",
                "-fPIE", "-pie", "-Wl,-z,relro,-z,now",
                str(RUNNER_SOURCE), "-ldl", "-o", str(destination),
            ],
            timeout=60,
        )
        if result.returncode != 0 or result.stdout or result.stderr:
            awaiting("runner-build-unsupported")
        os.chmod(destination, 0o500)
        validate_arm64_runner(destination)
        return destination


def validate_arm64_runner(path: Path) -> None:
    if path.is_symlink() or not path.is_file():
        fail("runner-file", "runner must be regular non-symlink ELF")
    try:
        with path.open("rb") as source:
            header = source.read(64)
    except OSError as error:
        fail("runner-file", str(error))
    if (
        len(header) != 64
        or header[:4] != b"\x7fELF"
        or header[4:7] != b"\x02\x01\x01"
        or int.from_bytes(header[16:18], "little") != 3
        or int.from_bytes(header[18:20], "little") != 183
        or int.from_bytes(header[20:24], "little") != 1
    ):
        fail("runner-elf", "runner must be one arm64 little-endian PIE")


class DeviceTransport(Protocol):
    def select(self, target: str) -> str:
        ...

    def run_member(
        self, target: str, runner: Path, member: ExactNativeMember, nonce: str
    ) -> Dict[str, Any]:
        ...


class HdcDeviceTransport:
    def __init__(self, hdc: Path, tool_runner: ToolRunner) -> None:
        self.hdc = hdc
        self.tool_runner = tool_runner

    def _run(
        self, arguments: Sequence[str], timeout: int = 30,
        maximum_output: int = MAX_COMMAND_OUTPUT,
    ):
        if self.hdc.is_symlink() or not self.hdc.is_file() or not os.access(self.hdc, os.X_OK):
            awaiting("hdc-unavailable")
        return self.tool_runner.run(
            [str(self.hdc), *arguments], timeout=timeout,
            maximum_output=maximum_output,
        )

    def select(self, target: str) -> str:
        if not TARGET_RE.fullmatch(target):
            fail("target", "target id must be one portable identifier")
        result = self._run(["list", "targets"], timeout=5)
        if result.returncode != 0:
            awaiting("hdc-list-failed")
        try:
            lines = [line.strip() for line in result.stdout.decode("utf-8", "strict").splitlines()]
        except UnicodeError:
            awaiting("hdc-list-failed")
        targets = [line for line in lines if line and line != "[Empty]"]
        if not targets:
            awaiting("hdc-empty")
        if len(targets) != 1:
            awaiting("hdc-multiple", "count=%d" % len(targets))
        if targets[0] != target:
            awaiting("target-not-attached")
        return hashlib.sha256(target.encode("utf-8")).hexdigest()

    def _target(
        self, target: str, arguments: Sequence[str], timeout: int = 30,
        maximum_output: int = MAX_COMMAND_OUTPUT,
    ):
        return self._run(
            ["-t", target, *arguments], timeout=timeout,
            maximum_output=maximum_output,
        )

    def _transfer(self, target: str, direction: str, source: Path | str, destination: Path | str):
        result = self._target(
            target, ["file", direction, str(source), str(destination)], timeout=30
        )
        if result.returncode != 0:
            awaiting("device-transfer-failed", "hdc file %s failed" % direction)

    def run_member(
        self, target: str, runner: Path, member: ExactNativeMember, nonce: str
    ) -> Dict[str, Any]:
        remote = "/data/local/tmp/sc-core-abi-%s" % secrets.token_hex(16)
        remote_runner, remote_library = remote + "/runner", remote + "/libsuperconnect.so"
        cleanup_required = False
        try:
            created = self._target(target, ["shell", "mkdir", "-m", "700", remote])
            if created.returncode != 0:
                awaiting("device-staging-unavailable")
            cleanup_required = True
            self._transfer(target, "send", runner, remote_runner)
            self._transfer(target, "send", member.extracted_path, remote_library)
            runner_mode = self._target(
                target, ["shell", "chmod", "500", remote_runner]
            )
            library_mode = self._target(
                target, ["shell", "chmod", "600", remote_library]
            )
            if runner_mode.returncode != 0 or library_mode.returncode != 0:
                awaiting("device-staging-unavailable")
            with tempfile.TemporaryDirectory(prefix="sc-harmony-device-pull-") as directory:
                root = Path(directory)
                runner_before, library_before = root / "runner-before", root / "library-before"
                runner_after, library_after = root / "runner-after", root / "library-after"
                self._transfer(target, "recv", remote_runner, runner_before)
                self._transfer(target, "recv", remote_library, library_before)
                executed = self._target(
                    target,
                    [
                        "shell", "/system/bin/env", "-i", "PATH=/system/bin:/bin",
                        remote_runner, remote_library, nonce,
                    ],
                    timeout=30,
                    maximum_output=128 * 1024,
                )
                if executed.returncode in (75, 126, 127):
                    awaiting("device-dlopen-unsupported")
                if executed.returncode != 0 or executed.stderr:
                    fail("device-observer", "connected device observer failed")
                run = parse_run_envelope_bytes(
                    executed.stdout,
                    expected_platform="harmonyos",
                    expected_nonce=nonce,
                )
                self._transfer(target, "recv", remote_runner, runner_after)
                self._transfer(target, "recv", remote_library, library_after)
                return {
                    "runEnvelope": run,
                    "deviceLibrarySha256Before": sha256_file(library_before),
                    "deviceLibrarySha256After": sha256_file(library_after),
                    "deviceRunnerSha256Before": sha256_file(runner_before),
                    "deviceRunnerSha256After": sha256_file(runner_after),
                }
        finally:
            if cleanup_required:
                cleaned = self._target(target, ["shell", "rm", "-rf", remote])
                if cleaned.returncode != 0:
                    fail("device-cleanup", "device staging cleanup failed")


@dataclass(frozen=True)
class CollectorDependencies:
    symbol_inspector: Any
    runner_builder: RunnerBuilder
    device: DeviceTransport
    host_states: tuple[ArtifactState, ...] = ()


def _capture_host_state(path: Path, label: str, executable: bool) -> ArtifactState:
    try:
        state = artifact_state(path, "host-input")
    except ProductPathError as error:
        awaiting("host-input-unavailable", "%s: %s" % (label, error.detail))
    if state.kind != "file" or (executable and not os.access(state.path, os.X_OK)):
        awaiting("host-input-unavailable", "%s is not an executable file" % label)
    return state


def verify_host_states(states: Sequence[ArtifactState]) -> None:
    try:
        for state in states:
            verify_artifact_state(state)
    except ProductPathError as error:
        fail("host-input-mutated", error.detail)


def production_dependencies() -> CollectorDependencies:
    runner = ToolRunner()
    native = DEVECO / "sdk/default/openharmony/native"
    llvm = native / "llvm"
    hdc = DEVECO / "sdk/default/openharmony/toolchains/hdc"
    clang = llvm / "bin/clang-15"
    llvm_nm = llvm / "bin/llvm-nm"
    # Like Android, ArtifactState brackets path-based process execution. A host
    # administrator replacing a path inside exec resolution remains an explicit
    # trusted-host boundary; this does not claim descriptor-based execution.
    host_states = (
        _capture_host_state(hdc, "hdc", True),
        _capture_host_state(clang, "clang", True),
        _capture_host_state(llvm_nm, "llvm-nm", True),
        _capture_host_state(RUNNER_SOURCE, "runner source", False),
    )
    return CollectorDependencies(
        FixedLlvmNmInspector(llvm_nm, runner),
        FixedRunnerBuilder(clang, native / "sysroot", runner),
        HdcDeviceTransport(hdc, runner),
        host_states,
    )


def collect_evidence(
    release_manifest: Path,
    target: str,
    output: Path,
    dependencies: CollectorDependencies | None = None,
    *,
    _before_publish: Callable[[], None] | None = None,
) -> Dict[str, Any]:
    context = load_release_context(release_manifest)
    dependencies = dependencies or production_dependencies()
    target_sha256 = dependencies.device.select(target)
    document = None
    with tempfile.TemporaryDirectory(prefix="sc-harmony-core-runner-") as directory:
        runner = dependencies.runner_builder.build(Path(directory) / "runner")
        runner_sha256 = sha256_file(runner)
        with exact_native_member(context.path, dependencies.symbol_inspector) as member:
            nonce = secrets.token_hex(32)
            device_run = dependencies.device.run_member(target, runner, member, nonce)
            if sha256_file(runner) != runner_sha256:
                fail("runner-mutated", "device runner changed during collection")
            if sha256_file(member.extracted_path) != member.member_sha256:
                fail("native-member-mutated", "private package member changed")
            if set(dependencies.symbol_inspector.symbols(member.extracted_path)) != member.exports:
                fail("native-export-mutated", "private package member exports changed")
            verify_host_states(dependencies.host_states)
            verify_release_context(context)
            document = build_evidence(
                platform="harmonyos",
                release_id=context.manifest["release"]["id"],
                release_manifest_sha256=context.snapshot.sha256,
                target_sha256=target_sha256,
                runner_sha256=runner_sha256,
                manifest_artifact=_minimal_artifact(context.artifact),
                membership={
                    "kind": member.membership_kind,
                    "memberPath": member.member_path,
                    "outerSha256": member.outer_sha256,
                    "memberSha256": member.member_sha256,
                },
                device_run=device_run,
            )
    verify_release_context(context)
    if document is None:
        fail("internal", "evidence document was not prepared")

    def final_check() -> None:
        if _before_publish is not None:
            _before_publish()
        verify_release_context(context)
        verify_host_states(dependencies.host_states)

    return publish_evidence(document, output, before_publish=final_check)


__all__ = [
    "CollectorDependencies",
    "HarmonyCollectorError",
    "collect_evidence",
    "load_release_context",
    "verify_host_states",
]
