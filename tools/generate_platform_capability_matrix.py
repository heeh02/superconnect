#!/usr/bin/env python3
"""Generate and verify directed Superconnect platform compatibility from effect facts."""

from __future__ import annotations

import argparse
import json
import subprocess
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parents[1]
MATRIX = Path("architecture/platform-effect-matrix-v1.json")
PLATFORMS = ("macos", "harmonyos", "android", "windows", "ipados")
EFFECTS = (
    "capture", "encode", "decode", "render", "inputCapture", "inputInject",
    "tcp", "udp", "record",
)
PROFILE_AXES = (
    "sourceTopologies", "sinkPresentations", "inputPolicies",
    "transportPreferences", "topologies",
)
PROFILE_KEYS = {
    "id", "wire", "recordVersions", "frameMetaVersions", "negotiatedAxes", *PROFILE_AXES,
}
PROFILE_VALUES = {
    "sourceTopologies": {"extend", "mirror", "primary", "application"},
    "sinkPresentations": {"windowed", "fullscreen", "picture-in-picture"},
    "inputPolicies": {"view-only", "remote-control", "request-control"},
    "transportPreferences": {"reliable", "lowest-latency", "automatic"},
    "topologies": {"direct", "local-multi-peer", "relayed"},
}
PROFILE_WIRES = {"capability-v1", "capability-intent-v2"}
NEGOTIATED_AXES = {
    "capability-v1": ("sourceTopologies", "transportPreferences"),
    "capability-intent-v2": PROFILE_AXES,
}


class MatrixError(ValueError):
    pass


def canonical(value: Any) -> str:
    return json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n"


def load(path: Path) -> dict[str, Any]:
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise MatrixError(f"platform_matrix_invalid:{path}:{error}") from error
    if not isinstance(value, dict):
        raise MatrixError("platform_matrix_not_object")
    return value


def current_source_sha() -> str:
    completed = subprocess.run(
        ["git", "rev-parse", "HEAD"], cwd=ROOT, check=False, capture_output=True, text=True
    )
    value = completed.stdout.strip()
    if completed.returncode or completed.stderr.strip() or len(value) != 40:
        raise MatrixError("platform_matrix_source_sha_unavailable")
    return value


def session_compatibility(sender: dict[str, Any], sink: dict[str, Any]) -> list[dict[str, Any]]:
    compatible = []
    for source_profile in sender["sessionProfiles"]["source"]:
        for receiver_profile in sink["sessionProfiles"]["receiver"]:
            if source_profile["wire"] != receiver_profile["wire"]:
                continue
            axes = source_profile["negotiatedAxes"]
            intersections = {key: sorted(set(source_profile[key]) & set(receiver_profile[key]))
                             for key in ("recordVersions", "frameMetaVersions", *axes)}
            if not all(intersections.values()):
                continue
            compatible.append({
                "sourceProfileId": source_profile["id"],
                "receiverProfileId": receiver_profile["id"],
                "wire": source_profile["wire"],
                "negotiatedAxes": axes,
                **intersections,
            })
    return sorted(compatible, key=lambda item: (item["sourceProfileId"], item["receiverProfileId"]))


def combination(source: str, receiver: str, facts: dict[str, Any]) -> dict[str, Any]:
    sender, sink = facts[source], facts[receiver]
    missing = []
    for label, present in (
        ("source-role", sender["source"]), ("capture", sender["capture"]),
        ("encode", sender["encode"]), ("tcp-source", sender["tcp"]),
        ("record-source", sender["record"]), ("receiver-role", sink["receiver"]),
        ("decode", sink["decode"]), ("render", sink["render"]),
        ("tcp-receiver", sink["tcp"]), ("record-receiver", sink["record"]),
    ):
        if not present:
            missing.append(label)
    security = sender["securityLevel"] == sink["securityLevel"] == "SC-SECURE-CONNECTION-v1"
    if not security:
        missing.append("security-level")
    negotiated = sorted(set(sender["capabilities"]) & set(sink["capabilities"]))
    if not negotiated:
        missing.append("capability-intersection")
    profiles = session_compatibility(sender, sink)
    if not profiles:
        missing.append("session-profile-intersection")
    device = bool(sender["deviceEvidence"] and sink["deviceEvidence"])
    status = "DEVICE_VERIFIED" if not missing and device else "HOST_COMPATIBLE" if not missing else "UNSUPPORTED"
    return {
        "source": source,
        "receiver": receiver,
        "status": status,
        "securityLevel": "SC-SECURE-CONNECTION-v1" if security else None,
        "negotiatedCapabilities": negotiated,
        "compatibleProfiles": profiles,
        "deviceEvidence": device,
        "missing": missing,
    }


def validate_profile(platform: str, role: str, value: Any, seen: set[str]) -> None:
    if not isinstance(value, dict) or set(value) != PROFILE_KEYS:
        raise MatrixError(f"platform_matrix_session_profile_shape:{platform}:{role}")
    profile_id = value["id"]
    if (
        not isinstance(profile_id, str) or not profile_id.startswith(f"{platform}-{role}-")
        or profile_id in seen
    ):
        raise MatrixError(f"platform_matrix_session_profile_id:{platform}:{role}")
    seen.add(profile_id)
    if value["wire"] not in PROFILE_WIRES:
        raise MatrixError(f"platform_matrix_session_profile_wire:{platform}:{role}:{profile_id}")
    if value["negotiatedAxes"] != list(NEGOTIATED_AXES[value["wire"]]):
        raise MatrixError(f"platform_matrix_session_profile_negotiated_axes:{platform}:{role}:{profile_id}")
    for field in ("recordVersions", "frameMetaVersions"):
        items = value[field]
        if (
            not isinstance(items, list) or not items
            or not all(isinstance(item, int) and not isinstance(item, bool) and item > 0 for item in items)
            or items != sorted(set(items))
        ):
            raise MatrixError(f"platform_matrix_session_profile_versions:{platform}:{role}:{profile_id}:{field}")
    for field in PROFILE_AXES:
        items = value[field]
        if (
            not isinstance(items, list) or not items
            or not all(isinstance(item, str) and item in PROFILE_VALUES[field] for item in items)
            or items != sorted(set(items))
        ):
            raise MatrixError(f"platform_matrix_session_profile_axis:{platform}:{role}:{profile_id}:{field}")


def validate_profiles(platform: str, value: dict[str, Any]) -> None:
    profiles = value["sessionProfiles"]
    if not isinstance(profiles, dict) or set(profiles) != {"source", "receiver"}:
        raise MatrixError(f"platform_matrix_session_profiles_shape:{platform}")
    seen: set[str] = set()
    for role in ("source", "receiver"):
        items = profiles[role]
        if not isinstance(items, list) or bool(items) != value[role]:
            raise MatrixError(f"platform_matrix_role_profiles:{platform}:{role}")
        for profile in items:
            validate_profile(platform, role, profile, seen)


def derive(document: dict[str, Any], source_sha: str | None = None) -> list[dict[str, Any]]:
    expected_sha = source_sha or current_source_sha()
    facts = document.get("platformFacts")
    if not isinstance(facts, dict) or set(facts) != set(PLATFORMS):
        raise MatrixError("platform_matrix_platform_order")
    for platform in PLATFORMS:
        value = facts[platform]
        if not isinstance(value, dict) or set(value) != {
            "source", "receiver", *EFFECTS, "securityLevel", "capabilities",
            "sourceEvidencePaths", "receiverEvidencePaths", "deviceEvidence", "evidencePaths",
            "sessionProfiles",
        }:
            raise MatrixError(f"platform_matrix_fact_shape:{platform}")
        if not all(isinstance(value[key], bool) for key in ("source", "receiver", *EFFECTS)):
            raise MatrixError(f"platform_matrix_effect_type:{platform}")
        if value["securityLevel"] != "SC-SECURE-CONNECTION-v1":
            raise MatrixError(f"platform_matrix_security:{platform}")
        validate_profiles(platform, value)
        capabilities = value["capabilities"]
        if (
            not isinstance(capabilities, list) or not capabilities
            or not all(isinstance(item, str) and item for item in capabilities)
            or len(capabilities) != len(set(capabilities))
        ):
            raise MatrixError(f"platform_matrix_capabilities:{platform}")
        for role in ("source", "receiver"):
            role_paths = value[role + "EvidencePaths"]
            if (
                not isinstance(role_paths, list)
                or not all(isinstance(item, str) and item for item in role_paths)
                or bool(role_paths) != value[role]
            ):
                raise MatrixError(f"platform_matrix_role_evidence:{platform}:{role}")
            for relative in role_paths:
                if relative.startswith("/") or ".." in Path(relative).parts or not (ROOT / relative).is_file():
                    raise MatrixError(f"platform_matrix_role_evidence_path:{platform}:{role}:{relative}")
        evidence = value["evidencePaths"]
        if not isinstance(evidence, list) or not all(isinstance(item, str) and item for item in evidence):
            raise MatrixError(f"platform_matrix_evidence_paths:{platform}")
        if value["deviceEvidence"] != bool(evidence):
            raise MatrixError(f"platform_matrix_device_evidence:{platform}")
        for relative in evidence:
            path = ROOT / relative
            if relative.startswith("/") or ".." in Path(relative).parts or not path.is_file():
                raise MatrixError(f"platform_matrix_evidence_path:{platform}:{relative}")
            evidence_document = load(path)
            if evidence_document.get("sourceSha") != expected_sha:
                raise MatrixError(f"platform_matrix_evidence_source_sha:{platform}:{relative}")
    return [combination(source, receiver, facts) for source in PLATFORMS for receiver in PLATFORMS]


def verify(document: dict[str, Any], source_sha: str | None = None) -> None:
    if (
        document.get("schemaVersion") != 1
        or document.get("matrixId") != "superconnect.platform-effect-matrix.v1"
        or document.get("securityLevel") != "SC-SECURE-CONNECTION-v1"
    ):
        raise MatrixError("platform_matrix_identity")
    if "directedCombinations" in document:
        raise MatrixError("platform_matrix_derived_combinations_must_not_be_stored")
    derive(document, source_sha)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--matrix", type=Path, default=MATRIX)
    parser.add_argument("--report", action="store_true")
    args = parser.parse_args()
    path = ROOT / args.matrix
    try:
        document = load(path)
        verify(document)
    except MatrixError as error:
        print(error)
        return 1
    if args.report:
        print(canonical(derive(document)), end="")
    else:
        print("ok: directed platform combinations are derived from effects secure session profiles and evidence")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
