"""Gate process execution, evidence loading, and result construction."""

from __future__ import annotations

import json
import os
import platform
import subprocess
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Sequence

from gate_contract import (
    EVIDENCE_CONTRACT,
    EXECUTION_TRUST,
    GateContractError,
    ID_RE,
    SELF_REPORTED_BLOCKING_VALIDATORS,
    SHA256_RE,
    _stage_closure,
    canonical_json,
    load_json_bytes,
    require_exact_keys,
    require_string,
    safe_relative,
    sha256_bytes,
)
from gate_source import ensure_no_symlink, requirement_reason, resolve_external_file

def _write_exclusive(path: Path, raw: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    try:
        with path.open("xb") as handle:
            handle.write(raw)
            handle.flush()
            os.fsync(handle.fileno())
    except FileExistsError:
        if path.read_bytes() != raw:
            raise GateContractError(f"immutable-output-collision:{path.name}")


def write_content_log(output_dir: Path, raw: bytes) -> dict[str, Any]:
    digest = sha256_bytes(raw)
    relative = Path("logs") / f"{digest}.log"
    _write_exclusive(output_dir / relative, raw)
    return {"path": relative.as_posix(), "sha256": digest, "size": len(raw)}


def status_from_exit(returncode: int) -> tuple[str, str]:
    if returncode == 0:
        return "PASS", "process-passed"
    if returncode == 73:
        return "NOT_EXECUTED", "process-not-executed"
    if returncode == 75:
        return "BLOCKED", "process-blocked"
    return "FAIL", "process-failed"


def execute_argv(
    root: Path, output_dir: Path, gate: dict[str, Any], argv: Sequence[str]
) -> tuple[dict[str, Any], bool]:
    started = datetime.now(timezone.utc)
    argv_digest = sha256_bytes(canonical_json(list(argv)))
    environment = os.environ.copy()
    # A Python gate importing a repository helper must not create __pycache__ in the fixed source
    # tree and trip (or, if ignored, evade) the post-gate integrity check.
    environment["PYTHONDONTWRITEBYTECODE"] = "1"
    try:
        completed = subprocess.run(
            list(argv),
            cwd=root,
            env=environment,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            timeout=gate["timeoutSeconds"],
            check=False,
        )
        raw = completed.stdout
        status, reason_code = status_from_exit(completed.returncode)
        return {
            "status": status,
            "reasonCode": reason_code,
            "exitCode": completed.returncode,
            "durationMilliseconds": int(
                (datetime.now(timezone.utc) - started).total_seconds() * 1000
            ),
            "argv": list(argv),
            "argvSha256": argv_digest,
            "log": write_content_log(output_dir, raw),
        }, False
    except subprocess.TimeoutExpired as error:
        stdout = error.stdout if isinstance(error.stdout, bytes) else (error.stdout or "").encode()
        raw = stdout + b"\ngate_timeout\n"
        return {
            "status": "FAIL",
            "reasonCode": "timeout",
            "durationMilliseconds": int(
                (datetime.now(timezone.utc) - started).total_seconds() * 1000
            ),
            "argv": list(argv),
            "argvSha256": argv_digest,
            "log": write_content_log(output_dir, raw),
        }, False
    except OSError as error:
        raw = f"gate_execution_error:{type(error).__name__}:{error}\n".encode()
        status = "NOT_EXECUTED" if isinstance(error, FileNotFoundError) else "FAIL"
        return {
            "status": status,
            "reasonCode": "executor-unavailable" if status == "NOT_EXECUTED" else "execution-error",
            "durationMilliseconds": int(
                (datetime.now(timezone.utc) - started).total_seconds() * 1000
            ),
            "argv": list(argv),
            "argvSha256": argv_digest,
            "log": write_content_log(output_dir, raw),
        }, status == "FAIL"


def command_result(
    root: Path, output_dir: Path, gate: dict[str, Any]
) -> tuple[dict[str, Any], bool]:
    missing = requirement_reason(root, gate)
    if missing:
        code, reason = missing
        return {"status": "NOT_EXECUTED", "reasonCode": code, "reason": reason}, False
    return execute_argv(root, output_dir, gate, gate["argv"])


def validator_binding(
    root: Path, gate: dict[str, Any], source_sha: str
) -> dict[str, str]:
    for argument in gate["validatorArgv"]:
        if "{" in argument or "}" in argument:
            continue
        try:
            relative = safe_relative(argument, f"gate:{gate['id']}.validator-source")
        except GateContractError:
            continue
        try:
            raw = subprocess.check_output(
                ["git", "-C", str(root), "show", f"{source_sha}:{relative}"],
                stderr=subprocess.DEVNULL,
            )
        except subprocess.CalledProcessError:
            continue
        return {
            "validatorSourcePath": relative,
            "validatorSourceSha256": sha256_bytes(raw),
        }
    raise GateContractError(f"gate:{gate['id']}:tracked-validator-source-required")


def validator_digest(
    root: Path, gate: dict[str, Any], source_sha: str
) -> tuple[str, dict[str, str]]:
    binding = validator_binding(root, gate, source_sha)
    digest = sha256_bytes(
        canonical_json(
            {
                "id": gate["validatorId"],
                "argv": gate["validatorArgv"],
                **binding,
            }
        )
    )
    return digest, binding


def _signed_release_digests(
    document: dict[str, Any], evidence_root: Path, owner: str
) -> tuple[list[str], list[str]]:
    release_ref = next(
        (
            item for item in document["files"]
            if isinstance(item, dict) and item.get("id") == "release-manifest"
        ),
        None,
    )
    if release_ref is None:
        raise GateContractError(owner + ":release-manifest-required")
    release_path = resolve_external_file(
        evidence_root, release_ref["path"], owner + ":release-manifest"
    )
    release = load_json_bytes(release_path.read_bytes(), owner + ":release-manifest")
    artifacts = release.get("artifacts") if isinstance(release, dict) else None
    if not isinstance(artifacts, list) or not artifacts:
        raise GateContractError(owner + ":release-artifacts")
    artifact_digests: set[str] = set()
    signer_digests: set[str] = set()
    for index, artifact in enumerate(artifacts):
        if not isinstance(artifact, dict):
            raise GateContractError(f"{owner}:release-artifact:{index}")
        artifact_digest = artifact.get("sha256")
        signing = artifact.get("signing")
        signer_digest = signing.get("certificateSha256") if isinstance(signing, dict) else None
        if not isinstance(artifact_digest, str) or not SHA256_RE.fullmatch(artifact_digest):
            raise GateContractError(f"{owner}:artifact-digest:{index}")
        if not isinstance(signer_digest, str) or not SHA256_RE.fullmatch(signer_digest):
            raise GateContractError(f"{owner}:signer-digest:{index}")
        artifact_digests.add(artifact_digest)
        signer_digests.add(signer_digest)
    return sorted(artifact_digests), sorted(signer_digests)


def _load_evidence_descriptor(
    evidence_root: Path, gate: dict[str, Any], source_sha: str
) -> tuple[Path, dict[str, Any], dict[str, Any]]:
    evidence_id = gate["evidenceId"]
    descriptor_path = resolve_external_file(evidence_root, evidence_id, f"evidence:{gate['id']}")
    raw = descriptor_path.read_bytes()
    value = load_json_bytes(raw, f"evidence:{gate['id']}")
    require_exact_keys(
        value,
        {"contract", "sourceSha", "evidenceClass", "files", "metadata"},
        f"evidence:{gate['id']}",
    )
    if value["contract"] != EVIDENCE_CONTRACT:
        raise GateContractError(f"evidence:{gate['id']}:contract")
    if value["sourceSha"] != source_sha:
        raise GateContractError(f"evidence:{gate['id']}:source-sha")
    if value["evidenceClass"] != gate["evidenceClass"]:
        raise GateContractError(f"evidence:{gate['id']}:class")
    if not isinstance(value["metadata"], dict):
        raise GateContractError(f"evidence:{gate['id']}:metadata")
    files = value["files"]
    if not isinstance(files, list) or not files:
        raise GateContractError(f"evidence:{gate['id']}:files")
    seen: set[str] = set()
    bound_files: list[dict[str, Any]] = []
    for index, raw_ref in enumerate(files):
        owner = f"evidence:{gate['id']}.files[{index}]"
        ref = require_exact_keys(raw_ref, {"id", "path", "sha256"}, owner)
        identifier = require_string(ref["id"], owner + ".id")
        if not ID_RE.fullmatch(identifier) or identifier in seen:
            raise GateContractError(owner + ":id")
        seen.add(identifier)
        expected = require_string(ref["sha256"], owner + ".sha256")
        if not SHA256_RE.fullmatch(expected):
            raise GateContractError(owner + ":sha256")
        path = resolve_external_file(evidence_root, ref["path"], owner + ".path")
        content = path.read_bytes()
        if not content or sha256_bytes(content) != expected:
            raise GateContractError(owner + ":content")
        bound_files.append({"id": identifier, "sha256": expected, "size": len(content)})
    evidence_ref = {
        "id": evidence_id,
        "sha256": sha256_bytes(raw),
        "size": len(raw),
        "trust": EXECUTION_TRUST,
        "files": bound_files,
    }
    if gate["evidenceClass"] == "SIGNED":
        artifacts, signers = _signed_release_digests(
            value, evidence_root, f"evidence:{gate['id']}"
        )
        evidence_ref["artifactSha256"] = artifacts
        evidence_ref["signerSha256"] = signers
    return descriptor_path, value, evidence_ref


class _StrictFormat(dict[str, str]):
    def __missing__(self, key: str) -> str:
        raise GateContractError(f"validator-placeholder-unknown:{key}")


def _expand_validator_argv(
    argv: Sequence[str], root: Path, evidence_root: Path, evidence_path: Path, source_sha: str
) -> list[str]:
    values = _StrictFormat(
        repoRoot=str(root),
        evidenceRoot=str(evidence_root),
        evidencePath=str(evidence_path),
        sourceSha=source_sha,
    )
    result: list[str] = []
    for item in argv:
        try:
            result.append(item.format_map(values))
        except (ValueError, KeyError) as error:
            raise GateContractError("validator-placeholder-invalid") from error
    return result


def evidence_result(
    root: Path,
    output_dir: Path,
    evidence_root: Path | None,
    gate: dict[str, Any],
    source_sha: str,
) -> tuple[dict[str, Any], bool]:
    if evidence_root is None:
        return {
            "status": "NOT_EXECUTED",
            "reasonCode": "evidence-root-unavailable",
            "reason": "external evidence root was not supplied",
        }, False
    evidence_path = evidence_root / gate["evidenceId"]
    if not evidence_path.exists() and not evidence_path.is_symlink():
        return {
            "status": "NOT_EXECUTED",
            "reasonCode": "evidence-missing",
            "reason": f"missing {gate['evidenceClass']} evidence",
        }, False
    try:
        descriptor_path, _descriptor, evidence_ref = _load_evidence_descriptor(
            evidence_root, gate, source_sha
        )
    except (OSError, GateContractError) as error:
        return {
            "status": "FAIL",
            "reasonCode": "evidence-invalid",
            "reason": str(error),
        }, False
    missing = requirement_reason(root, gate)
    if missing:
        code, reason = missing
        return {
            "status": "NOT_EXECUTED",
            "reasonCode": code,
            "reason": reason,
            "evidence": evidence_ref,
        }, False
    try:
        argv = _expand_validator_argv(
            gate["validatorArgv"], root, evidence_root, descriptor_path, source_sha
        )
    except GateContractError as error:
        return {
            "status": "FAIL",
            "reasonCode": "validator-contract-invalid",
            "reason": str(error),
            "evidence": evidence_ref,
        }, True
    detail, internal_error = execute_argv(root, output_dir, gate, argv)
    detail["evidence"] = evidence_ref
    return detail, internal_error


def acceptance_status(results: Sequence[dict[str, Any]], *, authoritative: bool) -> str:
    required = [item for item in results if item["selected"] and item["required"]]
    if not required:
        return "FAIL"
    statuses = {item["status"] for item in required}
    if "FAIL" in statuses:
        return "FAIL"
    if "BLOCKED" in statuses:
        return "BLOCKED"
    if "NOT_EXECUTED" in statuses:
        return "NOT_EXECUTED"
    if statuses != {"PASS"}:
        return "FAIL"
    return "PASS" if authoritative else "NOT_EXECUTED"


def gate_ids_for_target(manifest: dict[str, Any], target: str) -> set[str]:
    closure = _stage_closure(manifest["stages"], target)
    return {gate["id"] for gate in manifest["gates"] if gate["stage"] in closure}


def diagnostic_gate_ids(
    manifest: dict[str, Any], gate_ids: Sequence[str], stages: Sequence[str], target: str | None
) -> set[str]:
    known = {gate["id"] for gate in manifest["gates"]}
    unknown = set(gate_ids) - known
    if unknown:
        raise GateContractError("gate-unknown-ids:" + ",".join(sorted(unknown)))
    unknown_stages = set(stages) - set(manifest["stages"])
    if unknown_stages:
        raise GateContractError("gate-unknown-stages:" + ",".join(sorted(unknown_stages)))
    if target and (gate_ids or stages):
        raise GateContractError("diagnostic-target-cannot-combine-with-selection")
    if target:
        return gate_ids_for_target(manifest, target)
    selected = set(gate_ids)
    if stages:
        stage_ids = {gate["id"] for gate in manifest["gates"] if gate["stage"] in set(stages)}
        selected = selected & stage_ids if selected else stage_ids
    return selected or known


def _base_gate_result(
    root: Path, gate: dict[str, Any], selected: bool, source_sha: str
) -> dict[str, Any]:
    result = {
        "id": gate["id"],
        "owner": gate["owner"],
        "platform": gate["platform"],
        "stage": gate["stage"],
        "required": gate["required"],
        "selected": selected,
        "kind": gate["kind"],
        "executor": {
            "os": platform.system().lower() or "unknown",
            "arch": platform.machine().lower() or "unknown",
        },
    }
    if gate["kind"] == "evidence" and selected:
        digest, binding = validator_digest(root, gate, source_sha)
        result["validatorId"] = gate["validatorId"]
        result["validatorDigest"] = digest
        result.update(binding)
        result["validatorDependencyTrust"] = EXECUTION_TRUST
    return result


def prepare_output(output_dir: Path, manifest_raw: bytes, runner_raw: bytes) -> None:
    if output_dir.exists() or output_dir.is_symlink():
        raise GateContractError("output-directory-already-exists")
    ensure_no_symlink(output_dir.parent, "output-parent")
    output_dir.mkdir(parents=False, exist_ok=False)
    _write_exclusive(output_dir / "manifest.json", manifest_raw)
    _write_exclusive(output_dir / "runner.py", runner_raw)


def write_receipt(output_dir: Path, report: dict[str, Any]) -> Path:
    raw = (json.dumps(report, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode()
    path = output_dir / "result.json"
    _write_exclusive(path, raw)
    return path
