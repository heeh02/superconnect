"""Strict field-level validation for gate receipts."""

from __future__ import annotations

from pathlib import Path
from typing import Any, Sequence

from gate_contract import (
    EXECUTION_ISOLATION,
    EXECUTION_TRUST,
    ID_RE,
    RESULT_CONTRACT,
    RUN_ID_RE,
    SELF_REPORTED_BLOCKING_VALIDATORS,
    SHA1_RE,
    SHA256_RE,
    VALID_ACCEPTANCE_STATUSES,
    VALID_MODES,
    VALID_RUN_STATUSES,
    GateContractError,
    _validate_argv,
    canonical_json,
    require_bool,
    require_exact_keys,
    require_rfc3339,
    require_sha256,
    require_string,
    require_string_list,
    safe_relative,
    sha256_bytes,
)
from gate_execution import _expand_validator_argv, _load_evidence_descriptor
from gate_source import ensure_no_symlink, is_within

def _safe_receipt_child(base: Path, relative: str, owner: str) -> Path:
    safe = safe_relative(relative, owner)
    path = base / safe
    ensure_no_symlink(path, owner)
    if not path.is_file() or not is_within(path, base):
        raise GateContractError(f"{owner}:invalid")
    return path


def _validate_log_ref(output_dir: Path, value: Any, owner: str) -> None:
    ref = require_exact_keys(value, {"path", "sha256", "size"}, owner)
    digest = require_string(ref["sha256"], owner + ".sha256")
    if not SHA256_RE.fullmatch(digest):
        raise GateContractError(owner + ":sha256")
    size = ref["size"]
    if isinstance(size, bool) or not isinstance(size, int) or size < 0:
        raise GateContractError(owner + ":size")
    if ref["path"] != f"logs/{digest}.log":
        raise GateContractError(owner + ":content-address")
    raw = _safe_receipt_child(output_dir, ref["path"], owner).read_bytes()
    if len(raw) != size or sha256_bytes(raw) != digest:
        raise GateContractError(owner + ":content")


def _validate_evidence_ref(
    evidence_root: Path,
    value: Any,
    owner: str,
    gate: dict[str, Any],
    source_sha: str,
) -> Path:
    path, _document, recomputed = _load_evidence_descriptor(
        evidence_root, gate, source_sha
    )
    if canonical_json(value) != canonical_json(recomputed):
        raise GateContractError(owner + ":binding-mismatch")
    return path


def _validate_report_fields(report: dict[str, Any]) -> None:
    if (
        isinstance(report["schemaVersion"], bool)
        or not isinstance(report["schemaVersion"], int)
        or report["schemaVersion"] != 2
    ):
        raise GateContractError("gate-result-schema-version")
    if report["contract"] != RESULT_CONTRACT:
        raise GateContractError("gate-result-contract")
    require_string(report["manifestId"], "gate-result.manifest-id")
    if report["manifestPath"] != "manifest.json":
        raise GateContractError("gate-result-manifest-path")
    require_sha256(report["manifestSha256"], "gate-result.manifest-sha256")
    if report["runnerPath"] != "runner.py":
        raise GateContractError("gate-result-runner-path")
    require_sha256(report["runnerSha256"], "gate-result.runner-sha256")
    if report["executionTrust"] != EXECUTION_TRUST:
        raise GateContractError("gate-result-execution-trust")
    if report["executionIsolation"] != EXECUTION_ISOLATION:
        raise GateContractError("gate-result-execution-isolation")
    if report["product"] != "standard":
        raise GateContractError("gate-result-product")
    source_sha = require_string(report["evaluatedSourceSha"], "gate-result.source")
    if not SHA1_RE.fullmatch(source_sha):
        raise GateContractError("gate-result-source")
    run_id = require_string(report["runId"], "gate-result.run-id")
    if not RUN_ID_RE.fullmatch(run_id):
        raise GateContractError("gate-result-run-id")
    if report["mode"] not in VALID_MODES:
        raise GateContractError("gate-result-mode")
    require_bool(report["authoritative"], "gate-result.authoritative")
    if report["scope"] not in {
        "FULL_MANIFEST", "TARGET_CLOSURE", "FULL_MANIFEST_DIAGNOSTIC", "PARTIAL",
    }:
        raise GateContractError("gate-result-scope")
    target = require_string(report["acceptanceTarget"], "gate-result.acceptance-target")
    if not ID_RE.fullmatch(target):
        raise GateContractError("gate-result-acceptance-target")
    # The exact ID sets are checked against the manifest after it is loaded.
    require_string_list(report["requiredGateIds"], "gate-result.required", allow_empty=False)
    require_string_list(report["selectedGateIds"], "gate-result.selected", allow_empty=False)
    require_bool(report["worktreeDirty"], "gate-result.worktree-dirty")
    started = require_rfc3339(report["startedAt"], "gate-result.started-at")
    finished = require_rfc3339(report["finishedAt"], "gate-result.finished-at")
    if finished < started:
        raise GateContractError("gate-result-time-order")
    if report["runStatus"] not in VALID_RUN_STATUSES:
        raise GateContractError("gate-result-run-status")
    if report["acceptanceStatus"] not in VALID_ACCEPTANCE_STATUSES:
        raise GateContractError("gate-result-acceptance-status")
    require_string(report["acceptanceReason"], "gate-result.acceptance-reason")
    if not isinstance(report["gates"], list) or not report["gates"]:
        raise GateContractError("gate-result-gates")


_EXECUTION_KEYS = {"argv", "argvSha256", "durationMilliseconds", "log"}
_REQUIREMENT_REASON_CODES = {
    "platform-unavailable",
    "command-unavailable",
    "environment-unavailable",
    "path-unavailable",
}
_OUTSIDE_REASON_CODES = {
    "outside-acceptance-closure",
    "outside-diagnostic-selection",
}


def _forbid_fields(item: dict[str, Any], fields: set[str], owner: str) -> None:
    present = fields & set(item)
    if present:
        raise GateContractError(owner + ":unexpected-fields:" + ",".join(sorted(present)))


def _validate_reason(
    item: dict[str, Any], owner: str, expected_code: str, *, require_detail: bool = False
) -> None:
    if item.get("reasonCode") != expected_code:
        raise GateContractError(owner + ":reason-code")
    if require_detail:
        require_string(item.get("reason"), owner + ".reason")
    elif "reason" in item:
        raise GateContractError(owner + ":unexpected-reason")


def _validate_execution(
    output_dir: Path,
    item: dict[str, Any],
    owner: str,
    expected_argv: Sequence[str],
    *,
    expected_exit: int | None,
) -> None:
    missing = _EXECUTION_KEYS - set(item)
    if missing:
        raise GateContractError(owner + ":execution-missing:" + ",".join(sorted(missing)))
    argv = _validate_argv(item["argv"], owner + ".argv")
    if argv != list(expected_argv):
        raise GateContractError(owner + ":argv-binding")
    digest = require_string(item["argvSha256"], owner + ".argvSha256")
    if not SHA256_RE.fullmatch(digest) or digest != sha256_bytes(canonical_json(argv)):
        raise GateContractError(owner + ":argv-hash")
    duration = item["durationMilliseconds"]
    if isinstance(duration, bool) or not isinstance(duration, int) or duration < 0:
        raise GateContractError(owner + ":duration")
    _validate_log_ref(output_dir, item["log"], owner + ".log")
    if expected_exit is None:
        if "exitCode" in item:
            raise GateContractError(owner + ":unexpected-exit-code")
    else:
        exit_code = item.get("exitCode")
        if isinstance(exit_code, bool) or not isinstance(exit_code, int):
            raise GateContractError(owner + ":exit-code")
        if exit_code != expected_exit:
            raise GateContractError(owner + ":exit-status-binding")


def _validate_process_result(
    output_dir: Path,
    item: dict[str, Any],
    owner: str,
    expected_argv: Sequence[str],
) -> bool:
    """Validate a process-derived result; return False for a runner-derived result."""

    reason_code = item.get("reasonCode")
    status = item["status"]
    exit_by_reason = {
        "process-passed": ("PASS", 0),
        "process-not-executed": ("NOT_EXECUTED", 73),
        "process-blocked": ("BLOCKED", 75),
    }
    if reason_code in exit_by_reason:
        expected_status, exit_code = exit_by_reason[reason_code]
        if status != expected_status:
            raise GateContractError(owner + ":status-reason-binding")
        _validate_execution(
            output_dir, item, owner, expected_argv, expected_exit=exit_code
        )
        _forbid_fields(item, {"reason"}, owner)
        return True
    if reason_code == "process-failed":
        if status != "FAIL":
            raise GateContractError(owner + ":status-reason-binding")
        exit_code = item.get("exitCode")
        if isinstance(exit_code, bool) or not isinstance(exit_code, int):
            raise GateContractError(owner + ":exit-code")
        _validate_execution(
            output_dir, item, owner, expected_argv, expected_exit=exit_code
        )
        if exit_code in {0, 73, 75}:
            raise GateContractError(owner + ":exit-status-binding")
        _forbid_fields(item, {"reason"}, owner)
        return True
    if reason_code in {"timeout", "execution-error", "executor-unavailable"}:
        expected_status = "NOT_EXECUTED" if reason_code == "executor-unavailable" else "FAIL"
        if status != expected_status:
            raise GateContractError(owner + ":status-reason-binding")
        _validate_execution(
            output_dir, item, owner, expected_argv, expected_exit=None
        )
        _forbid_fields(item, {"reason"}, owner)
        return True
    if reason_code == "validator-fail-open":
        if status != "FAIL":
            raise GateContractError(owner + ":status-reason-binding")
        _validate_execution(
            output_dir, item, owner, expected_argv, expected_exit=0
        )
        _forbid_fields(item, {"reason"}, owner)
        return True
    return False


def _validate_command_gate_result(
    output_dir: Path, gate: dict[str, Any], item: dict[str, Any], owner: str
) -> None:
    if _validate_process_result(output_dir, item, owner, gate["argv"]):
        _forbid_fields(item, {"evidence"}, owner)
        return
    _forbid_fields(item, _EXECUTION_KEYS | {"exitCode", "evidence"}, owner)
    reason_code = item.get("reasonCode")
    if not item["selected"]:
        if item["status"] != "NOT_EXECUTED" or reason_code not in _OUTSIDE_REASON_CODES:
            raise GateContractError(owner + ":outside-selection-result")
        _validate_reason(item, owner, reason_code)
    elif reason_code in _REQUIREMENT_REASON_CODES:
        if item["status"] != "NOT_EXECUTED":
            raise GateContractError(owner + ":requirement-status")
        _validate_reason(item, owner, reason_code, require_detail=True)
    elif reason_code == "worktree-dirty":
        if item["status"] != "BLOCKED":
            raise GateContractError(owner + ":dirty-status")
        _validate_reason(item, owner, reason_code, require_detail=True)
    else:
        raise GateContractError(owner + ":command-result-source")


def _validate_evidence_gate_result(
    root: Path,
    output_dir: Path,
    evidence_root: Path | None,
    gate: dict[str, Any],
    item: dict[str, Any],
    owner: str,
    source_sha: str,
) -> None:
    if (
        gate["validatorId"] in SELF_REPORTED_BLOCKING_VALIDATORS
        and item["status"] == "PASS"
    ):
        raise GateContractError(owner + ":external-attestation-required")
    reason_code = item.get("reasonCode")
    descriptor_path: Path | None = None
    if "evidence" in item:
        if evidence_root is None:
            raise GateContractError("receipt-evidence-root-required")
        descriptor_path = _validate_evidence_ref(
            evidence_root,
            item["evidence"],
            owner + ".evidence",
            gate,
            source_sha,
        )

    process_reasons = {
        "process-passed", "process-failed", "process-not-executed", "process-blocked",
        "timeout", "execution-error", "executor-unavailable", "validator-fail-open",
    }
    if reason_code in process_reasons:
        if descriptor_path is None or evidence_root is None:
            raise GateContractError(owner + ":validated-evidence-required")
        expected_argv = _expand_validator_argv(
            gate["validatorArgv"], root, evidence_root.resolve(), descriptor_path, source_sha
        )
        if not _validate_process_result(output_dir, item, owner, expected_argv):
            raise GateContractError(owner + ":validator-result-source")
        return

    _forbid_fields(item, _EXECUTION_KEYS | {"exitCode"}, owner)
    if not item["selected"]:
        if (
            item["status"] != "NOT_EXECUTED"
            or reason_code not in _OUTSIDE_REASON_CODES
            or "evidence" in item
        ):
            raise GateContractError(owner + ":outside-selection-result")
        _validate_reason(item, owner, reason_code)
    elif reason_code in {"evidence-root-unavailable", "evidence-missing"}:
        if item["status"] != "NOT_EXECUTED" or "evidence" in item:
            raise GateContractError(owner + ":evidence-unavailable-result")
        _validate_reason(item, owner, reason_code, require_detail=True)
    elif reason_code == "evidence-invalid":
        if item["status"] != "FAIL" or "evidence" in item:
            raise GateContractError(owner + ":evidence-invalid-result")
        _validate_reason(item, owner, reason_code, require_detail=True)
    elif reason_code in _REQUIREMENT_REASON_CODES:
        if item["status"] != "NOT_EXECUTED" or descriptor_path is None:
            raise GateContractError(owner + ":requirement-result")
        _validate_reason(item, owner, reason_code, require_detail=True)
    elif reason_code == "validator-contract-invalid":
        if item["status"] != "FAIL" or descriptor_path is None:
            raise GateContractError(owner + ":validator-contract-result")
        _validate_reason(item, owner, reason_code, require_detail=True)
    elif reason_code == "worktree-dirty":
        if item["status"] != "BLOCKED" or "evidence" in item:
            raise GateContractError(owner + ":dirty-status")
        _validate_reason(item, owner, reason_code, require_detail=True)
    else:
        raise GateContractError(owner + ":evidence-result-source")
