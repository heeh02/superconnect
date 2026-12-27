#!/usr/bin/env python3
"""Fail closed when a shared change omits a platform or overstates its evidence."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parents[1]
REGISTRY = Path("architecture/cross-platform-capabilities-v1.json")
EXPECTED_PLATFORMS = ["macos", "harmonyos", "android", "windows", "ipados"]
REQUIRED_PORTABLE_CONTRACTS = {
    "SC-AUTH-v1", "SC-RECORD-v1", "SC-SESSION-v1", "SC-CAPABILITY-v1-v2",
    "SC-CONNECTION-RECOVERY-v1", "SC-MEDIA-RECOVERY-v1",
    "SC-RECEIVER-PROGRESS-v1", "SC-INPUT-OWNERSHIP-v1",
}


class ContractError(ValueError):
    pass


def load_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise ContractError(f"cross_platform_json_invalid:{path}:{error}") from error


def resolve_pointer(document: Any, pointer: str) -> Any:
    if not pointer.startswith("/"):
        raise ContractError(f"cross_platform_pointer_invalid:{pointer}")
    value = document
    for raw in pointer[1:].split("/"):
        token = raw.replace("~1", "/").replace("~0", "~")
        if not isinstance(value, dict) or token not in value:
            raise ContractError(f"cross_platform_pointer_missing:{pointer}")
        value = value[token]
    return value


def require_repo_path(root: Path, relative: Any, label: str) -> Path:
    if (
        not isinstance(relative, str)
        or not relative
        or relative.startswith("/")
        or ".." in Path(relative).parts
    ):
        raise ContractError(f"cross_platform_path_invalid:{label}:{relative}")
    path = root / relative
    if not path.is_file():
        raise ContractError(f"cross_platform_path_missing:{label}:{relative}")
    return path


def validate_adoption(
    root: Path,
    contract_id: str,
    platform: str,
    adoption: Any,
    implementation_statuses: set[str],
    verification_statuses: set[str],
) -> None:
    label = f"{contract_id}:{platform}"
    if not isinstance(adoption, dict):
        raise ContractError(f"cross_platform_adoption_invalid:{label}")
    implementation = adoption.get("implementationStatus")
    verification = adoption.get("verificationStatus")
    if implementation not in implementation_statuses:
        raise ContractError(f"cross_platform_implementation_status_invalid:{label}:{implementation}")
    if verification not in verification_statuses:
        raise ContractError(f"cross_platform_verification_status_invalid:{label}:{verification}")

    paths = adoption.get("implementationPaths", [])
    if not isinstance(paths, list) or not all(isinstance(item, str) for item in paths):
        raise ContractError(f"cross_platform_implementation_paths_invalid:{label}")
    if implementation in {"IMPLEMENTED", "PARTIAL"} and not paths:
        raise ContractError(f"cross_platform_implementation_paths_empty:{label}")
    for index, relative in enumerate(paths):
        require_repo_path(root, relative, f"{label}:implementationPaths[{index}]")

    missing = adoption.get("missing", [])
    if implementation in {"PARTIAL", "PENDING"} and (
        not isinstance(missing, list)
        or not missing
        or not all(isinstance(item, str) and item for item in missing)
    ):
        raise ContractError(f"cross_platform_missing_work_absent:{label}")
    if verification == "HOST_VERIFIED_DEVICE_REFRESH_PENDING" and (
        not isinstance(missing, list)
        or not missing
        or not all(isinstance(item, str) and item for item in missing)
    ):
        raise ContractError(f"cross_platform_device_refresh_work_absent:{label}")
    if implementation == "NOT_APPLICABLE":
        if verification != "NOT_APPLICABLE":
            raise ContractError(f"cross_platform_not_applicable_verification_mismatch:{label}")
        if not isinstance(adoption.get("reason"), str) or not adoption["reason"]:
            raise ContractError(f"cross_platform_not_applicable_reason_absent:{label}")

    host_verified = verification in {
        "HOST_VERIFIED",
        "HOST_VERIFIED_DEVICE_REFRESH_PENDING",
        "DEVICE_VERIFIED",
        "SIGNED_DEVICE_VERIFIED",
        "STOREFRONT_VERIFIED",
    }
    if host_verified:
        require_repo_path(root, adoption.get("hostGate"), f"{label}:hostGate")
    if verification in {"DEVICE_VERIFIED", "SIGNED_DEVICE_VERIFIED", "STOREFRONT_VERIFIED"}:
        evidence = adoption.get("evidencePaths")
        if not isinstance(evidence, list) or not evidence:
            raise ContractError(f"cross_platform_device_evidence_absent:{label}")
        for index, relative in enumerate(evidence):
            require_repo_path(root, relative, f"{label}:evidencePaths[{index}]")


def validate(root: Path = ROOT, registry_path: Path = REGISTRY) -> None:
    registry = load_json(root / registry_path)
    if not isinstance(registry, dict) or registry.get("schemaVersion") != 1:
        raise ContractError("cross_platform_registry_identity_invalid")
    if (
        registry.get("registryId") != "superconnect.cross-platform-capabilities.v1"
        or registry.get("product") != "standard"
    ):
        raise ContractError("cross_platform_registry_product_invalid")
    if registry.get("platforms") != EXPECTED_PLATFORMS:
        raise ContractError("cross_platform_registry_platform_set_invalid")

    change_classes = registry.get("changeClasses")
    if not isinstance(change_classes, dict) or set(change_classes) != {
        "portable-core-or-wire",
        "shared-ui-behavior",
        "platform-effect",
        "release-evidence",
    }:
        raise ContractError("cross_platform_change_classes_invalid")
    implementation_statuses = set(registry.get("implementationStatuses", []))
    verification_statuses = set(registry.get("verificationStatuses", []))
    if implementation_statuses != {"IMPLEMENTED", "PARTIAL", "PENDING", "NOT_APPLICABLE"}:
        raise ContractError("cross_platform_implementation_vocabulary_invalid")
    if verification_statuses != {
        "NOT_EXECUTED",
        "HOST_VERIFIED",
        "HOST_VERIFIED_DEVICE_REFRESH_PENDING",
        "DEVICE_VERIFIED",
        "SIGNED_DEVICE_VERIFIED",
        "STOREFRONT_VERIFIED",
        "NOT_APPLICABLE",
    }:
        raise ContractError("cross_platform_verification_vocabulary_invalid")
    effect_matrix = registry.get("platformEffectMatrix")
    if not isinstance(effect_matrix, dict) or set(effect_matrix) != {
        "authority", "generator", "verificationGate"
    }:
        raise ContractError("cross_platform_effect_matrix_index_invalid")
    for field in ("authority", "generator", "verificationGate"):
        require_repo_path(root, effect_matrix[field], f"platformEffectMatrix:{field}")

    contracts = registry.get("contracts")
    if not isinstance(contracts, list) or not contracts:
        raise ContractError("cross_platform_contracts_empty")
    seen: set[str] = set()
    for contract in contracts:
        if not isinstance(contract, dict):
            raise ContractError("cross_platform_contract_invalid")
        contract_id = contract.get("id")
        if not isinstance(contract_id, str) or not contract_id or contract_id in seen:
            raise ContractError(f"cross_platform_contract_id_invalid:{contract_id}")
        seen.add(contract_id)
        if contract.get("changeClass") not in change_classes:
            raise ContractError(f"cross_platform_change_class_invalid:{contract_id}")
        rollout_order = contract.get("rolloutOrder")
        if (
            not isinstance(rollout_order, list)
            or len(rollout_order) != len(EXPECTED_PLATFORMS)
            or set(rollout_order) != set(EXPECTED_PLATFORMS)
        ):
            raise ContractError(f"cross_platform_rollout_order_invalid:{contract_id}")
        for key in ("ownerLane", "releaseScope"):
            if not isinstance(contract.get(key), str) or not contract[key]:
                raise ContractError(f"cross_platform_contract_field_invalid:{contract_id}:{key}")
        require_repo_path(root, contract.get("generator"), f"{contract_id}:generator")
        require_repo_path(root, contract.get("verificationGate"), f"{contract_id}:verificationGate")
        authority_path = require_repo_path(root, contract.get("authority"), f"{contract_id}:authority")
        authority = load_json(authority_path)
        identity = authority.get("contractId") == contract_id
        portable = authority.get("authorityId") == "superconnect.portable-contracts.v1"
        if not identity and not (portable and contract_id in authority.get("contracts", {})):
            raise ContractError(f"cross_platform_authority_identity_invalid:{contract_id}")
        if portable:
            portable_contract = authority["contracts"][contract_id]
            if not isinstance(portable_contract, dict) or set(portable_contract) != {
                "rustAuthority", "cAbi", "verificationGate", "platformAdoption"
            }:
                raise ContractError(f"cross_platform_portable_contract_shape:{contract_id}")
            for field in ("rustAuthority", "cAbi", "verificationGate"):
                require_repo_path(root, portable_contract[field], f"{contract_id}:{field}")
        adoption = resolve_pointer(authority, contract.get("platformMatrixPointer"))
        if not isinstance(adoption, dict) or set(adoption) != set(EXPECTED_PLATFORMS):
            raise ContractError(f"cross_platform_adoption_platform_set_invalid:{contract_id}")
        for platform, value in adoption.items():
            validate_adoption(
                root,
                contract_id,
                platform,
                value,
                implementation_statuses,
                verification_statuses,
            )
    if not REQUIRED_PORTABLE_CONTRACTS <= seen:
        raise ContractError("cross_platform_portable_contracts_missing")

    matrix = load_json(root / "architecture/platform-effect-matrix-v1.json")
    if __package__:
        from .generate_platform_capability_matrix import verify as verify_matrix
    else:
        from generate_platform_capability_matrix import verify as verify_matrix
    try:
        verify_matrix(matrix)
    except ValueError as error:
        raise ContractError(str(error)) from error


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--registry", type=Path, default=REGISTRY)
    args = parser.parse_args()
    try:
        validate(args.root.resolve(), args.registry)
    except ContractError as error:
        print(error)
        return 1
    print("ok: cross-platform capability registry covers five platforms without evidence inflation")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
