"""Gate-run orchestration and formal preflight."""

from __future__ import annotations

import secrets
from pathlib import Path
from typing import Any, Callable

from gate_contract import (
    CANONICAL_MANIFEST,
    EXECUTION_ISOLATION,
    EXECUTION_TRUST,
    IPadArtifactExtras,
    PlatformArtifactExtras,
    ReleaseArtifactContext,
    RESULT_CONTRACT,
    SELF_REPORTED_BLOCKING_VALIDATORS,
    SHA1_RE,
    VALID_GATE_STATUSES,
    GateContractError,
    load_json_bytes,
    parse_artifact_context_descriptor,
    require_exact_keys,
    require_string,
    sha256_bytes,
    utc_now,
)
from gate_execution import (
    _base_gate_result,
    acceptance_status,
    command_result,
    evidence_result,
    prepare_output,
    write_receipt,
)
from gate_source import (
    ensure_no_symlink,
    git_blob,
    git_output,
    is_within,
    resolve_external_file,
    validate_external_root,
    verify_formal_tree,
)
from gate_ipados_signed_reinspection import file_sha256 as _sha256


ROOT = Path(__file__).resolve().parents[2]


def require_reinspected_identity(
    platform: str, identity: dict[str, Any], artifact: dict[str, Any], *, extras: PlatformArtifactExtras | None = None,
) -> None:
    if platform == "macos":
        keys, compared = {"sha256", "bundleId", "version", "build", "signerSha256"}, {"sha256", "bundleId", "version", "build", "signerSha256"}
    elif platform in {"harmonyos", "android"}:
        keys = {"sha256", "bundleId", "version", "build", "versionCode", "capabilities", "productMarkers", "roles", "signerSha256"}
        compared = keys - {"versionCode"}
    elif platform == "ipados":
        keys = {"sha256", "bundleId", "version", "build", "capabilities", "productMarkers", "roles", "signerSha256", "ipados"}
        compared = keys - {"ipados"}
    else:
        raise GateContractError("signed-reinspection-platform:" + platform)
    require_exact_keys(identity, keys, "signed.reinspection." + platform)
    expected = {"sha256": artifact["sha256"], "bundleId": artifact["bundleId"], "version": artifact["version"], "build": artifact["build"], "signerSha256": artifact["signing"]["certificateSha256"], "capabilities": artifact["capabilities"], "productMarkers": artifact["productMarkers"], "roles": artifact["roles"]}
    if any(identity[key] != expected[key] for key in compared):
        raise GateContractError("signed-reinspection-binding:" + platform)
    if platform == "ipados" and isinstance(extras, IPadArtifactExtras):
        expected_extra = {"exportOptionsSha256": _sha256(extras.export_options, "ipados.exportOptions"), "coreArchiveSha256": _sha256(extras.core_archive, "ipados.coreArchive"), "coreReceiptSha256": _sha256(extras.core_receipt, "ipados.coreReceipt"), "coreAbiManifestSha256": _sha256(extras.core_abi_manifest, "ipados.coreAbiManifest"), "commercialArchiveSha256": _sha256(extras.commercial_archive, "ipados.commercialArchive"), "teamId": extras.team_id}
    elif platform == "ipados":
        raise GateContractError("signed-reinspection-extra-binding:" + platform)
    else:
        expected_extra = None
    if expected_extra is not None and identity[platform] != expected_extra:
        raise GateContractError("signed-reinspection-extra-binding:" + platform)
    version_code = identity.get("versionCode")
    if platform in {"harmonyos", "android"} and (not isinstance(version_code, str) or not version_code.isdecimal() or version_code.startswith("0")):
        raise GateContractError("signed-reinspection-version-code:" + platform)


def typed_platform_inputs(
    platform: str, document: dict[str, Any], files: dict[str, Path], release_path: Path,
    artifact: dict[str, Any], source_sha: str, artifact_path: Path,
) -> tuple[ReleaseArtifactContext, PlatformArtifactExtras] | None:
    refs = document["metadata"].get("artifactContexts")
    if platform != "ipados":
        return None
    if not isinstance(refs, dict) or set(refs) != {platform}:
        raise GateContractError("gate-evidence-validator:signed-artifact-context-missing:" + platform)
    descriptor_id = require_string(refs[platform], "signed.artifact-context-ref." + platform)
    descriptor_path = files.get(descriptor_id)
    if descriptor_path is None:
        raise GateContractError("gate-evidence-validator:signed-artifact-context-missing:" + platform)
    receipt_path = resolve_external_file(
        release_path.parent, artifact["signing"]["inspectionReceipt"],
        "signed.platform-receipt." + platform,
    )
    context = ReleaseArtifactContext(
        platform=platform, source_sha=source_sha, release_manifest=release_path,
        artifact=artifact_path, artifact_sha256=artifact["sha256"],
        signer_sha256=artifact["signing"]["certificateSha256"],
        bundle_id=artifact["bundleId"], version=artifact["version"],
        build=artifact["build"], release_build=artifact["releaseBuild"],
        roles=tuple(artifact["roles"]), capabilities=tuple(artifact["capabilities"]),
        product_markers=tuple(artifact["productMarkers"]), inspection_receipt=receipt_path,
    )
    descriptor = load_json_bytes(descriptor_path.read_bytes(), "signed.artifact-context." + platform)
    declared_paths = {
        item["id"]: item["path"] for item in document["files"]
        if isinstance(item, dict) and isinstance(item.get("id"), str)
        and isinstance(item.get("path"), str)
    }
    extras = parse_artifact_context_descriptor(
        descriptor, files, platform, source_sha, sha256_bytes(release_path.read_bytes()),
        artifact["sha256"], artifact["signing"]["certificateSha256"], declared_paths,
    )
    return context, extras
def run_gates(
    *,
    root: Path,
    manifest: dict[str, Any],
    manifest_digest: str,
    manifest_raw: bytes,
    source_sha: str,
    output_dir: Path,
    evidence_root: Path | None,
    selected_ids: set[str],
    mode: str,
    acceptance_target: str,
    dirty: bool,
    allow_dirty: bool,
    runner_raw: bytes | None = None,
    integrity_check: Callable[[], None] | None = None,
) -> tuple[dict[str, Any], Path]:
    actual_runner_raw = runner_raw if runner_raw is not None else Path(__file__).with_name("runner.py").read_bytes()
    if integrity_check is not None:
        integrity_check()
    prepare_output(output_dir, manifest_raw, actual_runner_raw)
    if integrity_check is not None:
        integrity_check()
    started_at = utc_now()
    results: list[dict[str, Any]] = []
    internal_error = False
    for gate in manifest["gates"]:
        if integrity_check is not None:
            integrity_check()
        selected = gate["id"] in selected_ids
        base = _base_gate_result(root, gate, selected, source_sha)
        if not selected:
            detail = {
                "status": "NOT_EXECUTED",
                "reasonCode": "outside-acceptance-closure"
                if mode == "formal"
                else "outside-diagnostic-selection",
            }
        elif dirty and not allow_dirty:
            detail = {
                "status": "BLOCKED",
                "reasonCode": "worktree-dirty",
                "reason": "worktree is dirty",
            }
        elif gate["kind"] == "command":
            detail, errored = command_result(root, output_dir, gate)
            internal_error = internal_error or errored
        else:
            detail, errored = evidence_result(
                root, output_dir, evidence_root, gate, source_sha
            )
            if (
                detail["status"] == "PASS"
                and gate["validatorId"] in SELF_REPORTED_BLOCKING_VALIDATORS
            ):
                detail["status"] = "FAIL"
                detail["reasonCode"] = "validator-fail-open"
            internal_error = internal_error or errored
        item = {**base, **detail}
        if item["status"] not in VALID_GATE_STATUSES:
            raise GateContractError("runner-produced-invalid-gate-status")
        results.append(item)
        if integrity_check is not None:
            integrity_check()
        print(
            f"{item['id']}: {item['status']}"
            + (f" ({item.get('reasonCode')})" if item.get("reasonCode") else "")
        )

    authoritative = mode == "formal"
    full_release_evaluation = (
        authoritative
        and acceptance_target == "store-all"
        and len(selected_ids) == len(manifest["gates"])
    )
    status = acceptance_status(results, authoritative=authoritative)
    selected_statuses = {item["status"] for item in results if item["selected"]}
    run_status = (
        "ERROR" if internal_error else
        "INCOMPLETE" if selected_statuses & {"NOT_EXECUTED", "BLOCKED"} else
        "COMPLETE"
    )
    if run_status == "ERROR":
        status = "FAIL"
    required_gate_ids = [
        gate["id"] for gate in manifest["gates"] if gate["required"] and gate["id"] in selected_ids
    ]
    report = {
        "schemaVersion": 2,
        "contract": RESULT_CONTRACT,
        "manifestId": manifest["id"],
        "manifestPath": "manifest.json",
        "manifestSha256": manifest_digest,
        "runnerPath": "runner.py",
        "runnerSha256": sha256_bytes(actual_runner_raw),
        "executionTrust": EXECUTION_TRUST,
        "executionIsolation": EXECUTION_ISOLATION,
        "product": manifest["product"],
        "evaluatedSourceSha": source_sha,
        "runId": secrets.token_hex(16),
        "mode": mode,
        "authoritative": authoritative,
        "scope": (
            "FULL_MANIFEST"
            if full_release_evaluation
            else "TARGET_CLOSURE"
            if authoritative
            else (
                "FULL_MANIFEST_DIAGNOSTIC"
                if len(selected_ids) == len(manifest["gates"])
                else "PARTIAL"
            )
        ),
        "acceptanceTarget": acceptance_target,
        "requiredGateIds": required_gate_ids,
        "selectedGateIds": [
            gate["id"] for gate in manifest["gates"] if gate["id"] in selected_ids
        ],
        "worktreeDirty": dirty,
        "startedAt": started_at,
        "finishedAt": utc_now(),
        "runStatus": run_status,
        "acceptanceStatus": status,
        "acceptanceReason": (
            "formal-full-release-evaluation"
            if full_release_evaluation
            else "formal-target-closure-evaluation"
            if authoritative
            else "diagnostic-results-are-not-release-acceptance"
        ),
        "gates": results,
    }
    if integrity_check is not None:
        integrity_check()
    receipt = write_receipt(output_dir, report)
    if integrity_check is not None:
        try:
            integrity_check()
        except BaseException:
            receipt.unlink(missing_ok=True)
            raise
    print(f"runStatus: {run_status}")
    print(f"acceptanceStatus: {status}")
    print(f"receipt: {receipt}")
    return report, receipt


def _formal_preflight(
    root: Path,
    source_sha: str,
    manifest_path: Path,
    manifest_raw: bytes,
    evidence_root: Path,
    output: Path,
    runner_raw: bytes,
) -> tuple[bool, Path, Path]:
    if not SHA1_RE.fullmatch(source_sha):
        raise GateContractError("gate-source-sha-invalid")
    actual_sha = git_output(root, "rev-parse", "HEAD")
    if actual_sha != source_sha:
        raise GateContractError(f"gate-source-sha-mismatch:{actual_sha}")
    try:
        verify_formal_tree(root, source_sha)
    except GateContractError as error:
        if str(error).startswith(
            (
                "formal-index-source-mismatch",
                "formal-untracked-files",
                "formal-tracked-path-missing",
                "formal-tracked-path-type",
                "formal-worktree-source-mismatch",
            )
        ):
            raise GateContractError("formal-worktree-dirty:" + str(error)) from error
        raise
    dirty = False
    if manifest_raw != git_blob(root, source_sha, CANONICAL_MANIFEST):
        raise GateContractError("canonical-manifest-does-not-match-source-blob")
    if runner_raw != git_blob(root, source_sha, Path("tools/gates/runner.py")):
        raise GateContractError("formal-runner-does-not-match-source-blob")
    if manifest_path.resolve() != (root / CANONICAL_MANIFEST).resolve():
        raise GateContractError("formal-custom-manifest-forbidden")
    external_evidence = validate_external_root(root, evidence_root, "evidence-root")
    if not output.is_absolute():
        raise GateContractError("formal-output-must-be-absolute")
    if is_within(output.absolute(), root):
        raise GateContractError("formal-output-inside-git-tree")
    ensure_no_symlink(output.parent, "output-parent")
    return dirty, external_evidence, output.absolute()
