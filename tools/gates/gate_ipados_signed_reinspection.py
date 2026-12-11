"""Official iPadOS signed-artifact reinspection adapter."""

from __future__ import annotations

import hashlib
import os
import re
import secrets
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any, Callable

from gate_contract import (
    IPadArtifactExtras,
    PlatformArtifactExtras,
    ReleaseArtifactContext,
    GateContractError,
    canonical_json,
    load_json_bytes,
    validate_ipados_core_receipt,
)
from gate_source import resolve_external_file


ROOT = Path(__file__).resolve().parents[2]


def resolved_rustup() -> Path:
    path = shutil.which("rustup")
    if not path:
        raise GateContractError("signed-reinspection-rustup-unavailable")
    return Path(path)


def file_sha256(path: Path, owner: str) -> str:
    if path.is_symlink() or not path.is_file():
        raise GateContractError("signed-reinspection-input-missing:" + owner)
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _official_environment(*paths: Path) -> dict[str, str]:
    base = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    trusted = []
    for path in paths:
        if path.is_symlink():
            file_sha256(path.resolve(), "official-tool")
        elif not path.is_file():
            continue
        else:
            file_sha256(path, "official-tool")
        trusted.append(str(path.parent))
    return {
        "HOME": os.environ.get("HOME") or "/tmp",
        "TMPDIR": os.environ.get("TMPDIR") or "/tmp",
        "LANG": "C", "LC_ALL": "C",
        "PATH": os.pathsep.join(dict.fromkeys(base + trusted)),
    }


def _command_parts(result: Any) -> tuple[int, str, str]:
    if isinstance(result, tuple):
        code, stdout, stderr = (list(result) + [""])[:3]
    else:
        code, stdout, stderr = result.returncode, result.stdout, result.stderr
    def text(value: Any) -> str:
        return value.decode("utf-8", errors="replace") if isinstance(value, bytes) else str(value or "")
    return int(code), text(stdout), text(stderr)


def _run_official(
    argv: list[str], cwd: Path, command_executor: Callable[..., Any] | None,
    *trusted_paths: Path,
) -> tuple[int, str, str]:
    executor = command_executor or subprocess.run
    environment = _official_environment(*trusted_paths)
    try:
        result = executor(
            argv, cwd=cwd, check=False, capture_output=True, text=True, env=environment
        )
    except TypeError:
        try:
            result = executor(argv, cwd, environment)
        except TypeError:
            result = executor(argv)
    except OSError as error:
        return 73, "", str(error)
    return _command_parts(result)


def _verified_v3(path: Path, source_sha: str) -> dict[str, Any]:
    if path.is_symlink() or not path.is_file():
        raise GateContractError("signed-reinspection-manifest:ipados")
    try:
        result = subprocess.run(
            [sys.executable, str(ROOT / "tools/release_manifest_v3.py"), "verify", str(path)],
            cwd=ROOT, check=False, capture_output=True, text=True,
            env=_official_environment(Path(sys.executable)),
        )
    except OSError as error:
        raise GateContractError("signed-reinspection-manifest:ipados") from error
    if result.returncode != 0 or result.stderr.strip():
        raise GateContractError("signed-reinspection-manifest:ipados")
    value = load_json_bytes(path.read_bytes(), "signed.ipados-manifest")
    if not isinstance(value, dict) or value.get("release", {}).get("gitSha") != source_sha:
        raise GateContractError("signed-reinspection-manifest:ipados")
    return value


def _success_manifest(
    stdout: str, output: Path, context: ReleaseArtifactContext, extras: IPadArtifactExtras,
) -> dict[str, Any]:
    lines = stdout.splitlines()
    if stdout != "\n".join(lines) + "\n" or len(lines) != 5:
        raise GateContractError("signed-reinspection-output:ipados")
    archive = re.fullmatch(
        r"ok: archive target aarch64-apple-ios \(([1-9][0-9]*) Apple objects\)", lines[0]
    )
    receipt = re.fullmatch(
        r"core-ffi-receipt-valid target=aarch64-apple-ios artifactSha256=([0-9a-f]{64})",
        lines[1],
    )
    release_pattern = r"[A-Za-z0-9][A-Za-z0-9._:+-]*"
    created = re.fullmatch(
        r"release-manifest-v3-created release=(%s) artifacts=([1-9][0-9]*) sha256=([0-9a-f]{64})"
        % release_pattern, lines[2]
    )
    valid = re.fullmatch(
        r"ipados-release-manifest-v3-valid release=(%s) artifacts=([1-9][0-9]*) output=(.+)"
        % release_pattern, lines[3]
    )
    if not archive or not receipt or not created or not valid:
        raise GateContractError("signed-reinspection-output:ipados")
    if receipt.group(1) != file_sha256(extras.core_archive, "ipados.coreArchive"):
        raise GateContractError("signed-reinspection-output:ipados")
    if (
        lines[4] != "ipados_reinspection_valid_manifest=" + str(output)
        or created.group(1) != valid.group(1)
        or created.group(2) != valid.group(2)
        or valid.group(3) != str(output)
    ):
        raise GateContractError("signed-reinspection-output:ipados")
    observed = _verified_v3(output, context.source_sha)
    submitted = _verified_v3(context.release_manifest, context.source_sha)
    if canonical_json(observed) != canonical_json(submitted):
        raise GateContractError("signed-reinspection-manifest-binding:ipados")
    if created.group(3) != file_sha256(output, "ipados.output"):
        raise GateContractError("signed-reinspection-output:ipados")
    release = observed.get("release")
    artifacts = observed.get("artifacts")
    if not isinstance(release, dict) or not isinstance(artifacts, list):
        raise GateContractError("signed-reinspection-manifest:ipados")
    if release.get("id") != created.group(1) or len(artifacts) != int(created.group(2)):
        raise GateContractError("signed-reinspection-output:ipados")
    return observed


def _identity(
    context: ReleaseArtifactContext, extras: IPadArtifactExtras, manifest_path: Path,
    observed: dict[str, Any],
) -> dict[str, Any]:
    artifacts = observed.get("artifacts")
    artifact = next((item for item in artifacts or [] if isinstance(item, dict) and item.get("platform") == "ipados"), None)
    signing = artifact.get("signing") if isinstance(artifact, dict) else None
    if (
        not isinstance(artifact, dict) or not isinstance(signing, dict)
        or artifact.get("sha256") != context.artifact_sha256
        or artifact.get("bundleId") != context.bundle_id
        or artifact.get("version") != context.version
        or artifact.get("build") != context.build
        or signing.get("certificateSha256") != context.signer_sha256
    ):
        raise GateContractError("signed-reinspection-binding:ipados")
    receipt_path = resolve_external_file(
        manifest_path.parent, signing["inspectionReceipt"], "signed.ipados-generated-receipt"
    )
    if (
        receipt_path.read_bytes() != context.inspection_receipt.read_bytes()
        or file_sha256(receipt_path, "ipados.receipt") != signing["inspectionReceiptSha256"]
    ):
        raise GateContractError("signed-reinspection-receipt-binding:ipados")
    validate_ipados_core_receipt(
        extras.core_receipt, extras.core_abi_manifest, extras.core_archive, context.source_sha
    )
    receipt = load_json_bytes(receipt_path.read_bytes(), "signed.ipados-receipt")
    expected = {
        "contract": {"name": "superconnect.ipados-release-inspection", "version": 1},
        "sourceGitSha": context.source_sha,
        "artifact": {"file": artifact["file"], "kind": "file", "sha256": artifact["sha256"], "bundleId": artifact["bundleId"], "version": artifact["version"], "build": artifact["build"], "releaseBuild": artifact["releaseBuild"]},
        "signing": {"scheme": "codesign", "certificateSha256": context.signer_sha256, "teamId": extras.team_id, "appleDistribution": True, "appStoreProfile": True, "getTaskAllow": False},
        "product": {"edition": "standard", "roles": artifact["roles"], "capabilities": artifact["capabilities"], "productMarkers": artifact["productMarkers"], "coreAbis": artifact["coreAbis"]},
        "checks": {key: True for key in ("ipaMemberGraph", "signatureAndEntitlements", "distributionProfile", "arm64Executable", "canonicalCoreSymbols", "retiredProductTokensAbsent")},
    }
    if receipt != expected:
        raise GateContractError("signed-reinspection-receipt-binding:ipados")
    return {
        "sha256": context.artifact_sha256, "bundleId": context.bundle_id,
        "version": context.version, "build": context.build,
        "signerSha256": context.signer_sha256,
        "capabilities": list(context.capabilities), "productMarkers": list(context.product_markers),
        "roles": list(context.roles),
        "ipados": {
            "exportOptionsSha256": file_sha256(extras.export_options, "ipados.exportOptions"),
            "coreArchiveSha256": file_sha256(extras.core_archive, "ipados.coreArchive"),
            "coreReceiptSha256": file_sha256(extras.core_receipt, "ipados.coreReceipt"),
            "coreAbiManifestSha256": file_sha256(extras.core_abi_manifest, "ipados.coreAbiManifest"),
            "commercialArchiveSha256": file_sha256(extras.commercial_archive, "ipados.commercialArchive"),
            "teamId": extras.team_id,
        },
    }


def official_platform_reinspect(
    context: ReleaseArtifactContext, extras: PlatformArtifactExtras,
    *, command_executor: Callable[..., Any] | None = None,
) -> tuple[int, dict[str, Any] | None]:
    if context.platform != "ipados" or not isinstance(extras, IPadArtifactExtras):
        raise GateContractError("signed-reinspection-platform:" + context.platform)
    output = extras.base_draft.parent / (
        ".superconnect-ipados-reinspection-%s.json" % context.artifact_sha256
    )
    if output.exists() or output.is_symlink():
        raise GateContractError("signed-reinspection-output-exists:ipados")
    argv = [
        "/bin/zsh", str(ROOT / "ipados/reinspect-app-store-artifact.sh"),
        "--base-draft", str(extras.base_draft), "--standard-ipa", str(context.artifact),
        "--output", str(output), "--export-options", str(extras.export_options),
        "--core-archive", str(extras.core_archive), "--core-receipt", str(extras.core_receipt),
        "--core-abi-manifest", str(extras.core_abi_manifest),
        "--commercial-archive", str(extras.commercial_archive),
        "--expected-team-id", extras.team_id, "--expected-version", context.version,
        "--expected-build", context.build, "--expected-certificate-sha256", context.signer_sha256,
    ]
    try:
        rustup = resolved_rustup()
        trusted = [Path("/usr/bin/python3"), Path("/bin/zsh"), ROOT / "tools/with-rust-toolchain.sh"]
        trusted.append(rustup)
        code, stdout, stderr = _run_official(argv, ROOT, command_executor, *trusted)
        if code:
            return (code if code in {73, 75} else 1), None
        if stderr.strip():
            raise GateContractError("signed-reinspection-noisy:ipados")
        observed = _success_manifest(stdout, output, context, extras)
        return 0, _identity(context, extras, output, observed)
    finally:
        output.unlink(missing_ok=True)


__all__ = ["file_sha256", "official_platform_reinspect", "resolved_rustup"]
