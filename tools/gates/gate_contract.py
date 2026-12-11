"""Gate manifest model and strict JSON contract validation."""

from __future__ import annotations

import hashlib
import json
import re
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Mapping


CANONICAL_MANIFEST = Path("qa/gates/release-v1.json")
RESULT_CONTRACT = "superconnect.gate-result.v2"
EVIDENCE_CONTRACT = {"name": "superconnect.gate-evidence", "version": 1}
SHA1_RE = re.compile(r"^[0-9a-f]{40}$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
RUN_ID_RE = re.compile(r"^[0-9a-f]{32}$")
RFC3339_RE = re.compile(
    r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$"
)
ID_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")
VALID_GATE_STATUSES = {"PASS", "FAIL", "NOT_EXECUTED", "BLOCKED"}
VALID_RUN_STATUSES = {"COMPLETE", "INCOMPLETE", "ERROR"}
VALID_ACCEPTANCE_STATUSES = VALID_GATE_STATUSES
VALID_EVIDENCE_CLASSES = {"SIGNED", "DEVICE", "STORE"}
VALID_MODES = {"formal", "diagnostic"}
EXECUTION_TRUST = "SELF_REPORTED"
EXECUTION_ISOLATION = "WORKTREE_WITH_UNTRUSTED_CACHE"
# The canonical manifest gives each wired signed platform set a distinct validator identity after
# that validator re-runs fixed host inspectors. Every other signed validator remains fail-open
# blocked here. DEVICE and STORE validators may return success only after their own independent
# bundle review verifies.
SELF_REPORTED_BLOCKING_VALIDATORS = {"signed-release-v2"}
MAC_HARMONY_REINSPECTED_VALIDATOR_ID = "signed-release-mac-harmony-v3"
MAC_HARMONY_REINSPECTED_VALIDATOR_ARGV = (
    "python3",
    "tools/gates/validate_evidence.py",
    "signed",
    "--bundle",
    "{evidencePath}",
    "--evidence-root",
    "{evidenceRoot}",
    "--source-sha",
    "{sourceSha}",
    "--platforms",
    "macos,harmonyos",
)
ANDROID_REINSPECTED_VALIDATOR_ID = "signed-release-android-v1"
ANDROID_REINSPECTED_VALIDATOR_ARGV = (
    "python3",
    "tools/gates/validate_evidence.py",
    "signed",
    "--bundle",
    "{evidencePath}",
    "--evidence-root",
    "{evidenceRoot}",
    "--source-sha",
    "{sourceSha}",
    "--platforms",
    "macos,android",
)
IPADOS_REINSPECTED_VALIDATOR_ID = "signed-release-ipados-v1"
IPADOS_REINSPECTED_VALIDATOR_ARGV = (
    "python3", "tools/gates/validate_evidence.py", "signed", "--bundle", "{evidencePath}",
    "--evidence-root", "{evidenceRoot}", "--source-sha", "{sourceSha}", "--platforms",
    "macos,ipados",
)
WINDOWS_REINSPECTED_VALIDATOR_ID = "signed-release-windows-v3"
WINDOWS_REINSPECTED_VALIDATOR_ARGV = (
    "python3", "tools/gates/validate_evidence.py", "signed", "--bundle", "{evidencePath}",
    "--evidence-root", "{evidenceRoot}", "--source-sha", "{sourceSha}", "--platforms",
    "macos,windows",
)
PLATFORM_REINSPECTED_SCOPES = {
    MAC_HARMONY_REINSPECTED_VALIDATOR_ID: (
        "signed-mac-harmony", "macos+harmonyos", "local-mac-harmony",
        "signed/mac-harmony.json", MAC_HARMONY_REINSPECTED_VALIDATOR_ARGV,
    ),
    ANDROID_REINSPECTED_VALIDATOR_ID: (
        "signed-android", "macos+android", "integration",
        "signed/android.json", ANDROID_REINSPECTED_VALIDATOR_ARGV,
    ),
    IPADOS_REINSPECTED_VALIDATOR_ID: (
        "signed-ipados", "macos+ipados", "local-ipados",
        "signed/ipados.json", IPADOS_REINSPECTED_VALIDATOR_ARGV,
    ),
    WINDOWS_REINSPECTED_VALIDATOR_ID: (
        "signed-windows", "macos+windows", "integration",
        "signed/windows.json", WINDOWS_REINSPECTED_VALIDATOR_ARGV,
    ),
}


@dataclass(frozen=True)
class ReleaseArtifactContext:
    """Manifest-owned identity passed to a platform artifact inspector."""

    platform: str
    source_sha: str
    release_manifest: Path
    artifact: Path
    artifact_sha256: str
    signer_sha256: str
    bundle_id: str
    version: str
    build: str
    release_build: str
    roles: tuple[str, ...]
    capabilities: tuple[str, ...]
    product_markers: tuple[str, ...]
    inspection_receipt: Path


@dataclass(frozen=True)
class IPadArtifactExtras:
    base_draft: Path
    export_options: Path
    core_archive: Path
    core_receipt: Path
    core_abi_manifest: Path
    commercial_archive: Path
    team_id: str


PlatformArtifactExtras = IPadArtifactExtras

class GateContractError(ValueError):
    """A deterministic gate contract violation."""


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat()


def sha256_bytes(value: bytes) -> str:
    return hashlib.sha256(value).hexdigest()


def canonical_json(value: Any) -> bytes:
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=True).encode()


def _json_pairs(items: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in items:
        if key in result:
            raise GateContractError(f"duplicate-json-key:{key}")
        result[key] = value
    return result


def _reject_constant(value: str) -> None:
    raise GateContractError(f"nonfinite-json-number:{value}")


def load_json_bytes(raw: bytes, owner: str) -> Any:
    try:
        return json.loads(raw, object_pairs_hook=_json_pairs, parse_constant=_reject_constant)
    except UnicodeDecodeError as error:
        raise GateContractError(f"{owner}:not-utf8") from error
    except json.JSONDecodeError as error:
        raise GateContractError(f"{owner}:invalid-json") from error


def require_exact_keys(value: Any, expected: set[str], owner: str) -> dict[str, Any]:
    if not isinstance(value, dict):
        raise GateContractError(f"{owner}:not-object")
    if set(value) != expected:
        missing = ",".join(sorted(expected - set(value)))
        extra = ",".join(sorted(set(value) - expected))
        raise GateContractError(f"{owner}:keys:missing={missing}:extra={extra}")
    return value


def require_string(value: Any, owner: str) -> str:
    if not isinstance(value, str) or not value or value.strip() != value:
        raise GateContractError(f"{owner}:invalid-string")
    return value


def require_bool(value: Any, owner: str) -> bool:
    if not isinstance(value, bool):
        raise GateContractError(f"{owner}:invalid-boolean")
    return value


def require_sha256(value: Any, owner: str) -> str:
    digest = require_string(value, owner)
    if not SHA256_RE.fullmatch(digest):
        raise GateContractError(f"{owner}:invalid-sha256")
    return digest


def require_rfc3339(value: Any, owner: str) -> datetime:
    text = require_string(value, owner)
    if not RFC3339_RE.fullmatch(text):
        raise GateContractError(f"{owner}:invalid-date-time")
    try:
        parsed = datetime.fromisoformat(text[:-1] + "+00:00" if text.endswith("Z") else text)
    except ValueError as error:
        raise GateContractError(f"{owner}:invalid-date-time") from error
    if parsed.tzinfo is None or parsed.utcoffset() is None:
        raise GateContractError(f"{owner}:invalid-date-time")
    return parsed


def require_string_list(value: Any, owner: str, *, allow_empty: bool = False) -> list[str]:
    if not isinstance(value, list) or (not allow_empty and not value):
        raise GateContractError(f"{owner}:invalid-list")
    result = [require_string(item, f"{owner}[]") for item in value]
    if len(result) != len(set(result)):
        raise GateContractError(f"{owner}:duplicate")
    return result


def safe_relative(value: Any, owner: str) -> str:
    text = require_string(value, owner)
    path = Path(text)
    if path.is_absolute() or ".." in path.parts or path.as_posix() != text or text in {".", ".."}:
        raise GateContractError(f"{owner}:unsafe-path")
    return text


def load_requirements(value: Any, owner: str) -> dict[str, list[str]]:
    if value is None:
        return {}
    if not isinstance(value, dict) or not set(value).issubset(
        {"commands", "environment", "paths", "platforms"}
    ):
        raise GateContractError(f"{owner}:invalid-requirements")
    result: dict[str, list[str]] = {}
    for key, raw in value.items():
        result[key] = require_string_list(raw, f"{owner}.{key}")
    supported = result.get("platforms", [])
    if any(item not in {"darwin", "linux", "windows"} for item in supported):
        raise GateContractError(f"{owner}.platforms:unknown")
    return result


def _validate_argv(value: Any, owner: str) -> list[str]:
    result = require_string_list(value, owner)
    if any("\x00" in item or "\n" in item or "\r" in item for item in result):
        raise GateContractError(f"{owner}:unsafe-character")
    return result


def _stage_closure(stages: dict[str, dict[str, list[str]]], target: str) -> set[str]:
    if target not in stages:
        raise GateContractError(f"unknown-acceptance-target:{target}")
    result: set[str] = set()
    visiting: set[str] = set()

    def visit(stage: str) -> None:
        if stage in result:
            return
        if stage in visiting:
            raise GateContractError(f"stage-cycle:{stage}")
        visiting.add(stage)
        for dependency in stages[stage]["dependsOn"]:
            if dependency not in stages:
                raise GateContractError(f"stage-unknown-dependency:{stage}:{dependency}")
            visit(dependency)
        visiting.remove(stage)
        result.add(stage)

    visit(target)
    return result


def load_manifest_bytes(raw: bytes, owner: str = "gate-manifest") -> tuple[dict[str, Any], str]:
    value = load_json_bytes(raw, owner)
    require_exact_keys(value, {"schemaVersion", "id", "product", "stages", "gates"}, owner)
    if value["schemaVersion"] != 2:
        raise GateContractError("gate-manifest-invalid-schema-version")
    require_string(value["id"], "gate-manifest.id")
    if value["product"] != "standard":
        raise GateContractError("gate-manifest-product-not-standard")

    raw_stages = value["stages"]
    if not isinstance(raw_stages, dict) or not raw_stages:
        raise GateContractError("gate-manifest-stages-empty")
    stages: dict[str, dict[str, list[str]]] = {}
    for stage_id, raw_stage in raw_stages.items():
        if not isinstance(stage_id, str) or not ID_RE.fullmatch(stage_id):
            raise GateContractError("gate-manifest-invalid-stage-id")
        stage = require_exact_keys(raw_stage, {"dependsOn"}, f"stage:{stage_id}")
        stages[stage_id] = {
            "dependsOn": require_string_list(
                stage["dependsOn"], f"stage:{stage_id}.dependsOn", allow_empty=True
            )
        }
    for stage_id in stages:
        _stage_closure(stages, stage_id)

    raw_gates = value["gates"]
    if not isinstance(raw_gates, list) or not raw_gates:
        raise GateContractError("gate-manifest-gates-empty")
    seen: set[str] = set()
    normalized_gates: list[dict[str, Any]] = []
    common = {"id", "owner", "platform", "stage", "required", "kind", "requires"}
    for index, raw_gate in enumerate(raw_gates):
        if not isinstance(raw_gate, dict):
            raise GateContractError(f"gate:{index}:not-object")
        gate_id = raw_gate.get("id")
        if not isinstance(gate_id, str) or not ID_RE.fullmatch(gate_id):
            raise GateContractError("gate-manifest-invalid-id")
        if gate_id in seen:
            raise GateContractError(f"gate-manifest-duplicate-id:{gate_id}")
        seen.add(gate_id)
        kind = raw_gate.get("kind")
        if kind == "command":
            expected = common | {"argv", "timeoutSeconds"}
        elif kind == "evidence":
            expected = common | {
                "evidenceId", "evidenceClass", "validatorId", "validatorArgv", "timeoutSeconds"
            }
        else:
            raise GateContractError(f"gate-manifest-invalid-kind:{gate_id}")
        gate = require_exact_keys(raw_gate, expected, f"gate:{gate_id}")
        if gate["stage"] not in stages:
            raise GateContractError(f"gate-manifest-unknown-stage:{gate_id}")
        if not isinstance(gate["required"], bool):
            raise GateContractError(f"gate-manifest-required-invalid:{gate_id}")
        timeout = gate["timeoutSeconds"]
        if isinstance(timeout, bool) or not isinstance(timeout, int) or not 1 <= timeout <= 86_400:
            raise GateContractError(f"gate-manifest-timeout-invalid:{gate_id}")
        normalized = {
            "id": gate_id,
            "owner": require_string(gate["owner"], f"gate:{gate_id}.owner"),
            "platform": require_string(gate["platform"], f"gate:{gate_id}.platform"),
            "stage": gate["stage"],
            "required": gate["required"],
            "kind": kind,
            "requires": load_requirements(gate["requires"], f"gate:{gate_id}.requires"),
            "timeoutSeconds": timeout,
        }
        if kind == "command":
            normalized["argv"] = _validate_argv(gate["argv"], f"gate:{gate_id}.argv")
        else:
            normalized["evidenceId"] = safe_relative(
                gate["evidenceId"], f"gate:{gate_id}.evidenceId"
            )
            evidence_class = gate["evidenceClass"]
            if evidence_class not in VALID_EVIDENCE_CLASSES:
                raise GateContractError(f"gate:{gate_id}.evidenceClass:invalid")
            normalized["evidenceClass"] = evidence_class
            validator_id = require_string(gate["validatorId"], f"gate:{gate_id}.validatorId")
            if not ID_RE.fullmatch(validator_id):
                raise GateContractError(f"gate:{gate_id}.validatorId:invalid")
            normalized["validatorId"] = validator_id
            normalized["validatorArgv"] = _validate_argv(
                gate["validatorArgv"], f"gate:{gate_id}.validatorArgv"
            )
            reinspection_scope = PLATFORM_REINSPECTED_SCOPES.get(validator_id)
            if reinspection_scope is not None:
                gate_id, platform, dependency, evidence_id, validator_argv = reinspection_scope
                expected_scope = {
                    "id": gate_id, "owner": "release-engineering", "platform": platform,
                    "stage": gate_id, "required": True, "kind": "evidence",
                    "requires": {"commands": ["python3"]}, "timeoutSeconds": 1800,
                    "evidenceId": evidence_id, "evidenceClass": "SIGNED",
                    "validatorId": validator_id, "validatorArgv": list(validator_argv),
                }
                if normalized != expected_scope or stages.get(gate_id) != {
                    "dependsOn": [dependency]
                }:
                    raise GateContractError(
                        f"gate:{gate_id}:platform-reinspection-scope"
                    )
        normalized_gates.append(normalized)

    if not any(gate["required"] for gate in normalized_gates):
        raise GateContractError("gate-manifest-no-required-gates")
    for stage_id in stages:
        closure = _stage_closure(stages, stage_id)
        if not any(gate["required"] and gate["stage"] in closure for gate in normalized_gates):
            raise GateContractError(f"gate-manifest-empty-required-closure:{stage_id}")

    normalized_manifest = {
        "schemaVersion": 2,
        "id": value["id"],
        "product": "standard",
        "stages": stages,
        "gates": normalized_gates,
    }
    return normalized_manifest, sha256_bytes(raw)


def load_manifest(path: Path) -> tuple[dict[str, Any], str, bytes]:
    raw = path.read_bytes()
    manifest, digest = load_manifest_bytes(raw)
    return manifest, digest, raw


ARTIFACT_CONTEXT_CONTRACT = {"name": "superconnect.release-artifact-context", "version": 1}
def _context_file_ref(value: Any, files: Mapping[str, Path], owner: str, declared_paths: Mapping[str, str] | None = None) -> Path:
    ref = require_exact_keys(value, {"id", "path", "sha256"}, owner)
    identifier = require_string(ref["id"], owner + ".id")
    safe_relative(ref["path"], owner + ".path")
    if declared_paths is not None and declared_paths.get(identifier) != ref["path"]:
        raise GateContractError(owner + ":path")
    digest = require_sha256(ref["sha256"], owner + ".sha256")
    path = files.get(identifier)
    if path is None or sha256_bytes(path.read_bytes()) != digest:
        raise GateContractError(owner + ":content")
    return path
def parse_artifact_context_descriptor(
    value: Any, files: Mapping[str, Path], platform: str, source_sha: str,
    release_manifest_sha256: str, artifact_sha256: str, signer_sha256: str,
    declared_paths: Mapping[str, str] | None = None,
) -> PlatformArtifactExtras:
    owner = "signed.artifact-context." + platform
    descriptor = require_exact_keys(
        value,
        {"contract", "platform", "sourceSha", "releaseManifestSha256", "artifactSha256", "signerSha256", "extras"},
        owner,
    )
    if (
        descriptor["contract"] != ARTIFACT_CONTEXT_CONTRACT
        or descriptor["platform"] != platform
        or descriptor["sourceSha"] != source_sha
        or descriptor["releaseManifestSha256"] != release_manifest_sha256
        or descriptor["artifactSha256"] != artifact_sha256
        or descriptor["signerSha256"] != signer_sha256
    ):
        raise GateContractError(owner + ":binding")
    extras = descriptor["extras"]
    if platform == "ipados":
        extras = require_exact_keys(
            extras,
            {"baseDraft", "exportOptions", "coreArchive", "coreReceipt", "coreAbiManifest", "commercialArchive", "teamId"},
            owner + ".extras",
        )
        team_id = require_string(extras["teamId"], owner + ".teamId")
        if not re.fullmatch(r"[A-Z0-9]{10}", team_id):
            raise GateContractError(owner + ":team")
        paths = {
            key: _context_file_ref(extras[key], files, owner + "." + key, declared_paths)
            for key in ("baseDraft", "exportOptions", "coreArchive", "coreReceipt", "coreAbiManifest", "commercialArchive")
        }
        return IPadArtifactExtras(
            base_draft=paths["baseDraft"],
            export_options=paths["exportOptions"],
            core_archive=paths["coreArchive"],
            core_receipt=paths["coreReceipt"],
            core_abi_manifest=paths["coreAbiManifest"],
            commercial_archive=paths["commercialArchive"],
            team_id=team_id,
        )
    raise GateContractError(owner + ":platform")


def validate_ipados_core_receipt(
    receipt_path: Path, abi_manifest_path: Path, archive_path: Path, source_sha: str,
) -> None:
    receipt = load_json_bytes(receipt_path.read_bytes(), "signed.ipados-core-receipt")
    source, build = receipt.get("source"), receipt.get("build")
    artifact = receipt.get("artifact")
    binding = artifact.get("abiBinding") if isinstance(artifact, dict) else None
    if (
        not isinstance(source, dict) or source.get("gitSha") != source_sha
        or source.get("dirty") is not False or not isinstance(build, dict)
        or build.get("target") != "aarch64-apple-ios"
        or build.get("profile") != "ffi-release" or build.get("variant") != "full"
        or not isinstance(artifact, dict) or artifact.get("sha256") != sha256_bytes(archive_path.read_bytes())
        or not isinstance(binding, dict)
        or binding.get("manifestSha256") != sha256_bytes(abi_manifest_path.read_bytes())
        or binding.get("sourceGitSha") != source_sha
        or binding.get("target") != "aarch64-apple-ios"
        or binding.get("variant") != "full" or binding.get("profile") != "ffi-release"
    ):
        raise GateContractError("signed-reinspection-core-binding:ipados")
