#!/usr/bin/env python3
"""Pinned host-tool and no-UI Android device runner for Core ABI evidence."""

from __future__ import annotations

import re
import secrets
import stat
import subprocess
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Dict, Mapping, Optional, Sequence

from android_core_abi_apk import AndroidCoreAbiApkError, _validate_elf
from android_core_abi_sdk import (
    AndroidCoreAbiCollectorError,
    AndroidCoreAbiTools,
    AwaitingAndroidCoreAbiDevice,
    _canonical_home,
    _canonical_sdk_roots,
    _locate_tools,
    _tool,
    awaiting,
    reject,
)
from core_abi_product_paths import (
    ProductPathError,
    artifact_state,
    capture_components,
    verify_artifact_state,
)
from mobile_core_abi_product_behavior import (
    MobileProductBehaviorError,
    parse_run_envelope_bytes,
)


TARGET_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$")
REMOTE_RE = re.compile(
    r"^/data/local/tmp/superconnect-core-abi\.[A-Za-z0-9]{1,64}$"
)
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
ROOT = Path(__file__).resolve().parent.parent
RUNNER_SOURCE = ROOT / "android/core-wire/tools/CoreAbiObserverRunner.c"


@dataclass(frozen=True)
class CommandResult:
    returncode: int
    stdout: bytes
    stderr: bytes


Command = Callable[[Sequence[str], int, Optional[Mapping[str, str]]], CommandResult]




def _clean_environment(temporary: Optional[Path] = None) -> Dict[str, str]:
    environment = {
        "HOME": str(_canonical_home()),
        "PATH": "/usr/bin:/bin",
        "LANG": "C",
        "LC_ALL": "C",
    }
    if temporary is not None:
        path = Path(temporary)
        try:
            components = capture_components(path, code="host-temp")
        except ProductPathError as error:
            reject("host-temp", error.detail)
        if not stat.S_ISDIR(components[-1].identity.mode):
            reject("host-temp", "temporary path is not a directory")
        environment["TMPDIR"] = str(path)
    return environment


def _sanitized_environment(
    proposed: Optional[Mapping[str, str]],
) -> Dict[str, str]:
    temporary = None if proposed is None else proposed.get("TMPDIR")
    return _clean_environment(None if temporary is None else Path(temporary))


def _command(
    arguments: Sequence[str],
    timeout: int,
    environment: Optional[Mapping[str, str]],
) -> CommandResult:
    try:
        result = subprocess.run(
            list(arguments),
            capture_output=True,
            check=False,
            timeout=timeout,
            env=_sanitized_environment(environment),
        )
    except subprocess.TimeoutExpired:
        reject("command-timeout", "bounded command deadline expired")
    except OSError as error:
        reject("command", str(error))
    return CommandResult(result.returncode, result.stdout, result.stderr)


def _checked(
    command: Command,
    arguments: Sequence[str],
    stage: str,
    timeout: int = 15,
    environment: Optional[Mapping[str, str]] = None,
) -> CommandResult:
    result = command(arguments, timeout, _sanitized_environment(environment))
    if result.returncode != 0:
        reject(stage, f"command failed with exit {result.returncode}")
    return result


def _text(payload: bytes, stage: str, limit: int = 64 * 1024) -> str:
    if len(payload) > limit:
        reject(stage, "command output exceeds bound")
    try:
        value = payload.decode("utf-8", "strict")
    except UnicodeError as error:
        reject(stage, str(error))
    if "\x00" in value:
        reject(stage, "command output contains NUL")
    return value


def _adb(tools: AndroidCoreAbiTools, target: str, *arguments: str) -> list[str]:
    return [str(tools.adb), "-s", target, *arguments]


def _select_target(tools: AndroidCoreAbiTools, target: str, command: Command):
    if not TARGET_RE.fullmatch(target):
        reject("target", "target serial must use canonical adb-safe characters")
    adb_state = _tool(tools.adb, "adb")
    result = command(
        _adb(tools, target, "devices", "-l"), 5, _clean_environment()
    )
    if result.returncode != 0:
        awaiting("adb-list")
    lines = [line.strip() for line in _text(result.stdout, "adb-list").splitlines()]
    if not lines or lines[0] != "List of devices attached":
        awaiting("adb-list")
    states = [
        line.split()[1]
        for line in lines[1:]
        if line.split() and line.split()[0] == target
    ]
    if states != ["device"]:
        awaiting("target-not-ready")
    abi = _text(
        _checked(
            command,
            _adb(
                tools,
                target,
                "shell",
                "/system/bin/getprop",
                "ro.product.cpu.abi",
            ),
            "target-abi",
            5,
        ).stdout,
        "target-abi",
    ).strip()
    if abi != "arm64-v8a":
        awaiting("target-not-arm64")
    return adb_state


def _build_runner(
    tools: AndroidCoreAbiTools,
    command: Command,
    directory: Path,
):
    clang_state = _tool(tools.clang, "ndk-clang")
    try:
        source_state = artifact_state(RUNNER_SOURCE, "runner-source")
    except ProductPathError as error:
        reject("runner-source", error.detail)
    runner = directory / "core-abi-runner"
    _checked(
        command,
        [
            str(tools.clang),
            "-std=c11",
            "-O2",
            "-Wall",
            "-Wextra",
            "-Werror",
            "-fPIE",
            "-pie",
            str(RUNNER_SOURCE),
            "-ldl",
            "-o",
            str(runner),
        ],
        "runner-build",
        120,
        _clean_environment(directory),
    )
    try:
        runner.chmod(0o500)
        runner_state = artifact_state(runner, "runner-output")
        _validate_elf(runner.read_bytes(), "runner")
        verify_artifact_state(runner_state)
        verify_artifact_state(source_state)
        verify_artifact_state(clang_state)
    except (OSError, ProductPathError, AndroidCoreAbiApkError) as error:
        reject("runner-output", getattr(error, "detail", str(error)))
    return runner_state, source_state, clang_state


def _remote_directory(
    tools: AndroidCoreAbiTools, target: str, command: Command
) -> str:
    output = _text(
        _checked(
            command,
            _adb(
                tools,
                target,
                "shell",
                "/system/bin/mktemp",
                "-d",
                "/data/local/tmp/superconnect-core-abi.XXXXXX",
            ),
            "device-private-directory",
        ).stdout,
        "device-private-directory",
    ).strip()
    if not REMOTE_RE.fullmatch(output):
        reject("device-private-directory", "device returned noncanonical path")
    return output


def _device_sha256(
    tools: AndroidCoreAbiTools,
    target: str,
    command: Command,
    remote: str,
) -> str:
    output = _text(
        _checked(
            command,
            _adb(tools, target, "shell", "/system/bin/sha256sum", remote),
            "device-sha256",
        ).stdout,
        "device-sha256",
    )
    lines = output.splitlines()
    fields = lines[0].split() if len(lines) == 1 else []
    if len(fields) != 2 or fields[1] != remote or not SHA256_RE.fullmatch(fields[0]):
        reject("device-sha256", "device digest output is malformed")
    return fields[0]


def _run_standard(
    tools: AndroidCoreAbiTools,
    target: str,
    command: Command,
    remote_runner: str,
    remote_library: str,
    runner_hash: str,
    library_hash: str,
) -> Dict[str, Any]:
    runner_before = _device_sha256(tools, target, command, remote_runner)
    library_before = _device_sha256(tools, target, command, remote_library)
    if runner_before != runner_hash or library_before != library_hash:
        reject("device-push-hash", "pushed bytes differ before execution")
    nonce = secrets.token_hex(32)
    result = command(
        _adb(
            tools,
            target,
            "exec-out",
            "/system/bin/env",
            "-i",
            remote_runner,
            remote_library,
            nonce,
        ),
        15,
        _clean_environment(),
    )
    if result.returncode in (75, 126, 127):
        awaiting("device-runtime-unavailable", f"runner exit {result.returncode}")
    if result.returncode != 0:
        reject("device-run", f"runner failed with exit {result.returncode}")
    if result.stderr:
        reject("device-run", "runner emitted stderr")
    try:
        envelope = parse_run_envelope_bytes(
            result.stdout,
            expected_platform="android",
            expected_nonce=nonce,
        )
    except MobileProductBehaviorError as error:
        reject(
            "device-run-envelope",
            f"{error.code}: {error.path}: {error.detail}",
        )
    runner_after = _device_sha256(tools, target, command, remote_runner)
    library_after = _device_sha256(tools, target, command, remote_library)
    if runner_after != runner_hash or library_after != library_hash:
        reject("device-run-hash", "device bytes changed during execution")
    return {
        "runEnvelope": envelope,
        "deviceLibrarySha256Before": library_before,
        "deviceLibrarySha256After": library_after,
        "deviceRunnerSha256Before": runner_before,
        "deviceRunnerSha256After": runner_after,
    }


def _error_context(error: BaseException) -> str:
    code = getattr(error, "code", type(error).__name__)
    detail = getattr(error, "detail", str(error))
    return f"{code}: {detail}"[:2048]


def _device_run(
    tools: AndroidCoreAbiTools,
    target: str,
    command: Command,
    directory: Path,
    runner_state,
    descriptor: Dict[str, Any],
) -> Dict[str, Any]:
    remote = _remote_directory(tools, target, command)
    primary: Optional[BaseException] = None
    result: Dict[str, Any] = {}
    try:
        _checked(
            command,
            _adb(tools, target, "shell", "/system/bin/chmod", "700", remote),
            "device-private-mode",
        )
        remote_runner = f"{remote}/runner"
        _checked(
            command,
            _adb(tools, target, "push", str(runner_state.path), remote_runner),
            "device-push-runner",
        )
        _checked(
            command,
            _adb(
                tools,
                target,
                "shell",
                "/system/bin/chmod",
                "500",
                remote_runner,
            ),
            "device-mode-runner",
        )
        local = directory / "standard-libsuperconnect_wire.so"
        remote_library = f"{remote}/standard.so"
        _checked(
            command,
            _adb(tools, target, "push", str(local), remote_library),
            "device-push-library",
        )
        _checked(
            command,
            _adb(
                tools,
                target,
                "shell",
                "/system/bin/chmod",
                "400",
                remote_library,
            ),
            "device-mode-library",
        )
        result = _run_standard(
            tools,
            target,
            command,
            remote_runner,
            remote_library,
            runner_state.sha256,
            descriptor["memberSha256"],
        )
    except BaseException as error:
        primary = error
    cleanup_error: Optional[BaseException] = None
    try:
        cleanup = command(
            _adb(tools, target, "shell", "/system/bin/rm", "-rf", remote),
            15,
            _clean_environment(),
        )
        if cleanup.returncode != 0:
            cleanup_error = AndroidCoreAbiCollectorError(
                "device-cleanup-command",
                f"cleanup exited {cleanup.returncode}",
            )
    except BaseException as error:
        cleanup_error = error
    if cleanup_error is not None:
        detail = "private device directory cleanup failed"
        if primary is not None:
            detail += f"; original={_error_context(primary)}"
        failure = AndroidCoreAbiCollectorError("device-cleanup", detail)
        raise failure from cleanup_error
    if primary is not None:
        raise primary
    return result


__all__ = [
    "AndroidCoreAbiCollectorError",
    "AndroidCoreAbiTools",
    "AwaitingAndroidCoreAbiDevice",
    "Command",
    "CommandResult",
    "_build_runner",
    "_canonical_sdk_roots",
    "_command",
    "_device_run",
    "_locate_tools",
    "_select_target",
]
