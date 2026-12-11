"""Gate receipt verification bound to a caller-supplied acceptance target."""

from __future__ import annotations

from pathlib import Path
from typing import Any

from gate_contract import (
    CANONICAL_MANIFEST,
    EXECUTION_TRUST,
    ID_RE,
    VALID_GATE_STATUSES,
    GateContractError,
    load_json_bytes,
    load_manifest_bytes,
    require_bool,
    require_exact_keys,
    require_string,
    require_string_list,
    sha256_bytes,
)
from gate_execution import acceptance_status, gate_ids_for_target, validator_digest
from gate_receipt_fields import (
    _safe_receipt_child,
    _validate_command_gate_result,
    _validate_evidence_gate_result,
    _validate_report_fields,
)
from gate_source import ensure_no_symlink, git_blob

def verify_receipt(
    root: Path,
    receipt_path: Path,
    *,
    expected_target: str,
    evidence_root: Path | None = None,
) -> dict[str, Any]:
    ensure_no_symlink(receipt_path, "receipt")
    output_dir = receipt_path.parent.resolve()
    report = load_json_bytes(receipt_path.read_bytes(), "gate-result")
    expected_result_keys = {
        "schemaVersion", "contract", "manifestId", "manifestPath", "manifestSha256",
        "runnerPath", "runnerSha256", "executionTrust", "executionIsolation", "product",
        "evaluatedSourceSha",
        "runId", "mode", "authoritative", "scope",
        "acceptanceTarget", "requiredGateIds", "selectedGateIds", "worktreeDirty",
        "startedAt", "finishedAt", "runStatus", "acceptanceStatus", "acceptanceReason", "gates",
    }
    require_exact_keys(report, expected_result_keys, "gate-result")
    _validate_report_fields(report)
    manifest_path = _safe_receipt_child(output_dir, report["manifestPath"], "receipt-manifest")
    manifest_raw = manifest_path.read_bytes()
    if sha256_bytes(manifest_raw) != report["manifestSha256"]:
        raise GateContractError("gate-result-manifest-hash")
    manifest, manifest_digest = load_manifest_bytes(manifest_raw, "receipt-manifest")
    if manifest_digest != report["manifestSha256"] or manifest["id"] != report["manifestId"]:
        raise GateContractError("gate-result-manifest-identity")
    target = require_string(report["acceptanceTarget"], "gate-result.acceptance-target")
    if target not in manifest["stages"] and not (
        report["mode"] == "diagnostic" and target == "diagnostic-selection"
    ):
        raise GateContractError("gate-result-acceptance-target")
    expected = require_string(expected_target, "expected-target")
    if expected != target:
        raise GateContractError(
            f"gate-result-expected-target:{expected}:actual={target}"
        )
    runner_path = _safe_receipt_child(output_dir, report["runnerPath"], "receipt-runner")
    runner_raw = runner_path.read_bytes()
    if report["runnerPath"] != "runner.py" or sha256_bytes(runner_raw) != report["runnerSha256"]:
        raise GateContractError("gate-result-runner-hash")
    all_ids = [gate["id"] for gate in manifest["gates"]]
    selected = require_string_list(
        report["selectedGateIds"], "gate-result.selected", allow_empty=False
    )
    required = require_string_list(
        report["requiredGateIds"], "gate-result.required", allow_empty=False
    )
    if not set(selected).issubset(all_ids):
        raise GateContractError("gate-result-selected-unknown")
    expected_required = [
        gate["id"] for gate in manifest["gates"] if gate["required"] and gate["id"] in set(selected)
    ]
    if required != expected_required:
        raise GateContractError("gate-result-required-set")
    raw_results = report["gates"]
    if not isinstance(raw_results, list) or [item.get("id") for item in raw_results if isinstance(item, dict)] != all_ids:
        raise GateContractError("gate-result-gate-set")
    allowed_gate_keys = {
        "id", "owner", "platform", "stage", "required", "selected", "kind", "status",
        "executor", "validatorId", "validatorDigest", "validatorSourcePath",
        "validatorSourceSha256", "validatorDependencyTrust", "reasonCode", "reason", "exitCode",
        "durationMilliseconds", "argv", "argvSha256", "log", "evidence",
    }
    for index, (gate, item) in enumerate(zip(manifest["gates"], raw_results)):
        required_gate_keys = {
            "id", "owner", "platform", "stage", "required", "selected", "kind",
            "status", "executor", "reasonCode",
        }
        if (
            not isinstance(item, dict)
            or not required_gate_keys.issubset(item)
            or not set(item).issubset(allowed_gate_keys)
        ):
            raise GateContractError(f"gate-result.gates[{index}]:keys")
        owner = f"gate-result.gates[{index}]"
        for key in ("id", "owner", "platform", "stage", "kind", "status", "reasonCode"):
            require_string(item[key], owner + "." + key)
        require_bool(item["required"], owner + ".required")
        require_bool(item["selected"], owner + ".selected")
        if not ID_RE.fullmatch(item["id"]) or not ID_RE.fullmatch(item["stage"]):
            raise GateContractError(owner + ":id")
        if not ID_RE.fullmatch(item["reasonCode"]):
            raise GateContractError(owner + ":reason-code")
        if "reason" in item:
            require_string(item["reason"], owner + ".reason")
        for key in ("id", "owner", "platform", "stage", "required", "kind"):
            if item.get(key) != gate[key]:
                raise GateContractError(owner + ":identity")
        if item.get("selected") != (gate["id"] in set(selected)):
            raise GateContractError(owner + ":selection")
        executor = require_exact_keys(
            item.get("executor"), {"os", "arch"}, owner + ".executor"
        )
        require_string(executor["os"], owner + ".executor.os")
        require_string(executor["arch"], owner + ".executor.arch")
        if gate["kind"] == "evidence" and item["selected"]:
            expected_validator_digest, expected_validator_binding = validator_digest(
                root, gate, report["evaluatedSourceSha"]
            )
            if (
                item.get("validatorId") != gate["validatorId"]
                or item.get("validatorDigest") != expected_validator_digest
                or item.get("validatorSourcePath")
                != expected_validator_binding["validatorSourcePath"]
                or item.get("validatorSourceSha256")
                != expected_validator_binding["validatorSourceSha256"]
                or item.get("validatorDependencyTrust") != EXECUTION_TRUST
            ):
                raise GateContractError(owner + ":validator")
        elif {
            "validatorId", "validatorDigest", "validatorSourcePath",
            "validatorSourceSha256", "validatorDependencyTrust",
        } & set(item):
            raise GateContractError(owner + ":unexpected-validator")
        if item.get("status") not in VALID_GATE_STATUSES:
            raise GateContractError(owner + ":status")
        if gate["kind"] == "command":
            _validate_command_gate_result(output_dir, gate, item, owner)
        else:
            _validate_evidence_gate_result(
                root,
                output_dir,
                evidence_root,
                gate,
                item,
                owner,
                report["evaluatedSourceSha"],
            )
    selected_statuses = {item["status"] for item in raw_results if item["selected"]}
    expected_run_status = (
        "INCOMPLETE" if selected_statuses & {"NOT_EXECUTED", "BLOCKED"} else "COMPLETE"
    )
    if report["runStatus"] != "ERROR" and report["runStatus"] != expected_run_status:
        raise GateContractError("gate-result-run-status-recompute")
    if report["authoritative"]:
        expected_scope = (
            "FULL_MANIFEST"
            if target == "store-all" and len(selected) == len(manifest["gates"])
            else "TARGET_CLOSURE"
        )
        expected_reason = (
            "formal-full-release-evaluation"
            if expected_scope == "FULL_MANIFEST"
            else "formal-target-closure-evaluation"
        )
        if (
            report["mode"] != "formal"
            or report["worktreeDirty"]
            or report["scope"] != expected_scope
            or report["acceptanceReason"] != expected_reason
        ):
            raise GateContractError("gate-result-authority")
        expected_selected = [
            gate["id"] for gate in manifest["gates"]
            if gate["id"] in gate_ids_for_target(manifest, target)
        ]
        if selected != expected_selected:
            raise GateContractError("gate-result-formal-closure")
        if manifest_raw != git_blob(root, report["evaluatedSourceSha"], CANONICAL_MANIFEST):
            raise GateContractError("gate-result-formal-manifest-blob")
        if runner_raw != git_blob(root, report["evaluatedSourceSha"], Path("tools/gates/runner.py")):
            raise GateContractError("gate-result-formal-runner-blob")
    else:
        expected_scope = (
            "FULL_MANIFEST_DIAGNOSTIC"
            if len(selected) == len(manifest["gates"])
            else "PARTIAL"
        )
        if (
            report["acceptanceStatus"] == "PASS"
            or report["scope"] != expected_scope
            or report["acceptanceReason"]
            != "diagnostic-results-are-not-release-acceptance"
        ):
            raise GateContractError("gate-result-diagnostic-authority")
    recomputed = acceptance_status(raw_results, authoritative=bool(report["authoritative"]))
    if report["runStatus"] == "ERROR":
        recomputed = "FAIL"
    if recomputed != report["acceptanceStatus"]:
        raise GateContractError("gate-result-acceptance-recompute")
    return report
