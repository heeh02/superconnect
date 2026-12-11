"""Stable native-inspector execution for Direct release-manifest v4."""

from __future__ import annotations

import hashlib
import json
import os
import re
import subprocess
import tempfile
from pathlib import Path
from typing import Any, Mapping, Protocol

from release_manifest import reject
from release_manifest_direct_v4_files import (
    MAX_ARTIFACT_BYTES,
    MAX_INSPECTOR_BYTES,
    MAX_RECEIPT_BYTES,
    reject_symlink_ancestors,
    snapshot_file,
    stable_file,
)
from release_manifest_direct_v4_request import (
    canonical_bytes,
    expected_response,
    inspection_request,
    release_root_identity,
)


MAX_INSPECTOR_OUTPUT = 64 * 1024
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")


class NativeInspector(Protocol):
    def verify(
        self,
        receipt_path: Path,
        artifact_path: Path,
        runtime_paths: Mapping[str, Path],
        release_root: Path,
        runtime_resolution: Mapping[str, Any],
        receipt: Mapping[str, Any],
        manifest: Mapping[str, Any],
    ) -> None: ...


class CommandNativeInspector:
    """Execute the independent pin from a private stable copy."""

    def __init__(self, executable: Path, expected_sha256: str) -> None:
        self.executable = executable.absolute()
        if not SHA256_RE.fullmatch(expected_sha256) or expected_sha256 == "0" * 64:
            reject(
                "native-inspector-identity",
                "--expected-native-inspector-sha256",
                "expected native inspector identity must be a nonzero SHA-256",
            )
        self.expected_sha256 = expected_sha256

    def verify(
        self,
        receipt_path: Path,
        artifact_path: Path,
        runtime_paths: Mapping[str, Path],
        release_root: Path,
        runtime_resolution: Mapping[str, Any],
        receipt: Mapping[str, Any],
        manifest: Mapping[str, Any],
    ) -> None:
        if not os.access(self.executable, os.X_OK):
            reject(
                "native-inspector-required",
                str(self.executable),
                "native inspector must be executable",
            )
        runtime_inputs = runtime_resolution["inputs"]
        originals = {
            "inspector": (
                self.executable,
                *stable_file(
                    self.executable,
                    "native-inspector-required",
                    MAX_INSPECTOR_BYTES,
                ),
            ),
            "artifact": (
                artifact_path,
                *stable_file(artifact_path, "artifact-hash", MAX_ARTIFACT_BYTES),
            ),
            "receipt": (
                receipt_path,
                *stable_file(
                    receipt_path,
                    "inspection-receipt-hash",
                    MAX_RECEIPT_BYTES,
                ),
            ),
            **{
                "runtime:" + name: (
                    runtime_paths[name], item["sha256"], item["sizeBytes"]
                )
                for name, item in runtime_inputs.items()
            },
        }
        reject_symlink_ancestors(release_root, "release-root")
        implementation_digest = originals["inspector"][1]
        if (
            implementation_digest != self.expected_sha256
            or implementation_digest
            != receipt["inspector"]["implementationSha256"]
        ):
            reject(
                "native-inspector-identity",
                "$.inspectionReceipt.inspector",
                "executed inspector differs from both independent pins",
            )
        with tempfile.TemporaryDirectory(
            prefix="sc-direct-native-inspection-"
        ) as directory:
            private_root = Path(directory).absolute()
            private_root.chmod(0o700)
            private_release = private_root / "release"
            private_runtime = private_release / "runtime"
            private_inspector = private_root / "inspector"
            private_runtime.mkdir(parents=True, mode=0o700)
            private_inspector.mkdir(mode=0o700)
            inspector_copy = private_inspector / "native-inspector"
            artifact_copy = private_release / ("artifact" + artifact_path.suffix)
            receipt_copy = private_release / "inspection.json"
            runtime_copies = {
                name: private_runtime / (name + ".json") for name in runtime_inputs
            }
            snapshot_file(
                self.executable,
                inspector_copy,
                "native-inspector-required",
                MAX_INSPECTOR_BYTES,
                executable=True,
            )
            snapshot_file(
                artifact_path,
                artifact_copy,
                "artifact-hash",
                MAX_ARTIFACT_BYTES,
            )
            snapshot_file(
                receipt_path,
                receipt_copy,
                "inspection-receipt-hash",
                MAX_RECEIPT_BYTES,
            )
            for name, item in runtime_inputs.items():
                snapshot_file(
                    runtime_paths[name],
                    runtime_copies[name],
                    "runtime-hash",
                    item["sizeBytes"],
                )
            root_identity = release_root_identity(
                release_root, runtime_resolution, receipt, manifest
            )
            request = inspection_request(
                private_release,
                artifact_copy,
                receipt_copy,
                runtime_copies,
                originals["artifact"][1:],
                originals["receipt"][1:],
                runtime_resolution,
                root_identity,
                manifest,
            )
            request_raw = canonical_bytes(request)
            request_sha = hashlib.sha256(request_raw).hexdigest()
            request_path = private_root / "request.json"
            request_path.write_bytes(request_raw)
            with request_path.open("rb") as request_file:
                os.fsync(request_file.fileno())
            result = self._run(inspector_copy, request_path, private_root)
            expected = expected_response(request, request_sha, implementation_digest)
            self._validate_result(result, expected)
            private_inputs = {
                "inspector": (
                    inspector_copy,
                    implementation_digest,
                    originals["inspector"][2],
                    MAX_INSPECTOR_BYTES,
                ),
                "artifact": (
                    artifact_copy,
                    originals["artifact"][1],
                    originals["artifact"][2],
                    MAX_ARTIFACT_BYTES,
                ),
                "receipt": (
                    receipt_copy,
                    originals["receipt"][1],
                    originals["receipt"][2],
                    MAX_RECEIPT_BYTES,
                ),
                **{
                    "runtime:" + name: (
                        runtime_copies[name],
                        item["sha256"],
                        item["sizeBytes"],
                        item["sizeBytes"],
                    )
                    for name, item in runtime_inputs.items()
                },
                "request": (
                    request_path,
                    request_sha,
                    len(request_raw),
                    MAX_INSPECTOR_OUTPUT,
                ),
            }
            for name, (path, digest, size, maximum) in private_inputs.items():
                if stable_file(path, name + "-snapshot", maximum) != (
                    digest,
                    size,
                ):
                    reject(
                        name + "-snapshot",
                        str(path),
                        "private inspection snapshot changed during execution",
                    )
        for name, (path, digest, size) in originals.items():
            maximum = {
                "inspector": MAX_INSPECTOR_BYTES,
                "artifact": MAX_ARTIFACT_BYTES,
                "receipt": MAX_RECEIPT_BYTES,
            }.get(name, size)
            if stable_file(path, name + "-mutated", maximum) != (digest, size):
                reject(
                    name + "-mutated",
                    str(path),
                    "formal inspection source changed after stable snapshot",
                )
        root_stat = release_root.stat(follow_symlinks=False)
        if (
            root_stat.st_dev
            != root_identity["sourceDevice"]
            or root_stat.st_ino
            != root_identity["sourceInode"]
        ):
            reject(
                "release-root-mutated",
                str(release_root),
                "release root identity changed during native inspection",
            )

    @staticmethod
    def _run(
        executable: Path,
        request: Path,
        private_root: Path,
    ) -> subprocess.CompletedProcess[bytes]:
        environment = {
            key: value
            for key, value in os.environ.items()
            if key in {"LANG", "LC_ALL", "SystemRoot", "TEMP", "TMP", "WINDIR"}
        }
        try:
            return subprocess.run(
                [str(executable), "verify-direct-v1", "--request", str(request)],
                capture_output=True,
                check=False,
                timeout=900,
                env=environment,
                cwd=private_root,
            )
        except (OSError, subprocess.TimeoutExpired) as error:
            reject("native-inspector-execution", str(executable), str(error))

    @staticmethod
    def _validate_result(
        result: subprocess.CompletedProcess[bytes],
        expected: Mapping[str, Any],
    ) -> None:
        if (
            result.returncode != 0
            or len(result.stdout) > MAX_INSPECTOR_OUTPUT
            or result.stderr
        ):
            reject(
                "native-inspector-result",
                "$.inspectionReceipt.inspector",
                "native inspector did not return one clean verification result",
            )
        try:
            output = json.loads(result.stdout.decode("utf-8"))
        except (UnicodeError, json.JSONDecodeError):
            reject(
                "native-inspector-result",
                "$.inspectionReceipt.inspector",
                "native inspector result is not JSON",
            )
        if output != expected or result.stdout != canonical_bytes(output):
            reject(
                "native-inspector-result",
                "$.inspectionReceipt.inspector",
                "native inspector result does not bind the stable request",
            )
