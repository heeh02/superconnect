#!/usr/bin/env python3
"""Collect nonce-bound Android Core ABI behavior from the Standard release APK."""

from __future__ import annotations

import hashlib
import stat
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Dict, Optional

from android_core_abi_apk import (
    WIRE_ENTRY,
    AndroidCoreAbiApkInspector,
    manifest_android_standard,
)
from android_core_abi_device import (
    AndroidCoreAbiCollectorError,
    AndroidCoreAbiTools,
    AwaitingAndroidCoreAbiDevice,
    Command,
    CommandResult,
    _build_runner,
    _canonical_sdk_roots,
    _command,
    _device_run,
    _locate_tools,
    _select_target,
    reject,
)
from core_abi_product_paths import (
    ProductPathError,
    artifact_state,
    capture_components,
    verify_artifact_state,
    verify_byte_snapshot,
)
from mobile_core_abi_product_behavior import build_evidence, publish_evidence


ROOT = Path(__file__).resolve().parent.parent


@dataclass(frozen=True)
class _CollectorFixture:
    tools: AndroidCoreAbiTools
    command: Command
    before_final_verify: Optional[Callable[[], None]] = None
    before_publish: Optional[Callable[[], None]] = None


def _temporary_parent() -> Path:
    parent = ROOT / ".build"
    try:
        parent.mkdir(mode=0o700, exist_ok=True)
        components = capture_components(parent, code="host-temp")
    except (OSError, ProductPathError) as error:
        reject("host-temp", getattr(error, "detail", str(error)))
    if not stat.S_ISDIR(components[-1].identity.mode):
        reject("host-temp", "collector temporary parent is not a directory")
    return parent


def _verify_states(*states) -> None:
    try:
        for state in states:
            verify_artifact_state(state)
    except ProductPathError as error:
        reject("collector-input-mutated", error.detail)


def _verify_final_context(
    manifest_snapshot,
    path: Path,
    descriptor: Dict[str, Any],
    tools: AndroidCoreAbiTools,
    *states,
) -> None:
    descriptor_after = AndroidCoreAbiApkInspector(tools.llvm_nm).inspect_standard(path)
    if descriptor_after != descriptor:
        reject("artifact-mutated", "APK or llvm-nm changed during collection")
    try:
        verify_byte_snapshot(manifest_snapshot, "manifest-mutated")
    except ProductPathError as error:
        reject("collector-input-mutated", error.detail)
    _verify_states(*states)


def collect_android_core_abi(
    release_manifest: Path,
    target: str,
    output: Path,
    *,
    _fixture: Optional[_CollectorFixture] = None,
) -> Dict[str, Any]:
    command = _fixture.command if _fixture is not None else _command
    manifest_snapshot, manifest, manifest_artifact, path = manifest_android_standard(
        Path(release_manifest)
    )
    tools = _fixture.tools if _fixture is not None else _locate_tools()
    adb_state = _select_target(tools, target, command)

    with tempfile.TemporaryDirectory(
        prefix="sc-android-core-abi-collector-", dir=_temporary_parent()
    ) as raw_directory:
        directory = Path(raw_directory)
        directory.chmod(0o700)
        inspector = AndroidCoreAbiApkInspector(tools.llvm_nm)
        descriptor_document = inspector.inspect_standard(path, extract_directory=directory)
        descriptor = descriptor_document["artifacts"][0]
        if descriptor["outerSha256"] != manifest_artifact["sha256"]:
            reject("manifest-artifact-hash", "Standard APK differs from release manifest")
        runner_state, source_state, clang_state = _build_runner(
            tools, command, directory
        )
        member_state = artifact_state(
            directory / "standard-libsuperconnect_wire.so", "host-member"
        )
        device_run = _device_run(
            tools, target, command, directory, runner_state, descriptor
        )
        _verify_states(runner_state, source_state, clang_state, member_state)

    if _fixture is not None and _fixture.before_final_verify is not None:
        _fixture.before_final_verify()

    evidence = build_evidence(
        platform="android",
        release_id=manifest["release"]["id"],
        release_manifest_sha256=manifest_snapshot.sha256,
        target_sha256=hashlib.sha256(target.encode("utf-8")).hexdigest(),
        runner_sha256=runner_state.sha256,
        manifest_artifact={
            key: manifest_artifact[key]
            for key in ("name", "file", "kind", "sha256", "edition")
        },
        membership={
            "kind": "android-apk-zip-member",
            "memberPath": WIRE_ENTRY,
            "outerSha256": descriptor["outerSha256"],
            "memberSha256": descriptor["memberSha256"],
        },
        device_run=device_run,
    )

    def final_check() -> None:
        if _fixture is not None and _fixture.before_publish is not None:
            _fixture.before_publish()
        _verify_final_context(
            manifest_snapshot,
            path,
            descriptor_document,
            tools,
            adb_state,
            source_state,
            clang_state,
        )

    return publish_evidence(evidence, output, before_publish=final_check)


__all__ = [
    "AndroidCoreAbiCollectorError",
    "AndroidCoreAbiTools",
    "AwaitingAndroidCoreAbiDevice",
    "CommandResult",
    "_CollectorFixture",
    "_canonical_sdk_roots",
    "collect_android_core_abi",
]
