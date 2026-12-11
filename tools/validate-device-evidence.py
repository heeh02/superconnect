#!/usr/bin/env python3
"""Validate Superconnect device evidence v1 without third-party packages."""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from pathlib import Path
from typing import Any, Dict, Iterable, List, NoReturn, Optional, Sequence, Tuple

from release_manifest import (
    ReleaseManifestError,
    load_and_validate_manifest as load_v1_manifest,
    load_json as load_release_json,
    manifest_sha256,
)
from release_manifest_v2 import load_and_validate_manifest as load_v2_manifest
from device_evidence_observation import ObservationError, validate_observation
from optical_presentation_evidence import OpticalEvidenceError, validate_optical_presentation

CONTRACT_NAME = "superconnect.device-evidence"
CONTRACT_VERSION = 1
OPTICAL_TRUST = Path(__file__).resolve().parents[1] / "qa/trust/optical-reviewers-v1.json"
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
class EvidenceError(Exception):
    def __init__(self, code: str, path: str, detail: str) -> None:
        super().__init__(detail)
        self.code = code
        self.path = path
        self.detail = detail
def reject(code: str, path: str, detail: str) -> NoReturn:
    raise EvidenceError(code, path, detail)
def load_document(path: Path) -> Any:
    def unique_object(pairs: Sequence[Tuple[str, Any]]) -> Dict[str, Any]:
        result: Dict[str, Any] = {}
        for key, value in pairs:
            if key in result:
                reject("duplicate-key", "$", "duplicate JSON key: %s" % key)
            result[key] = value
        return result

    try:
        if path.is_symlink() or not path.is_file():
            reject("evidence-missing", "$", "evidence must be a regular non-symlink file")
        with path.open("r", encoding="utf-8") as source:
            return json.load(source, object_pairs_hook=unique_object)
    except EvidenceError:
        raise
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        reject("evidence-unreadable", "$", str(error))
def require_object(value: Any, path: str) -> Dict[str, Any]:
    if not isinstance(value, dict):
        reject("type", path, "expected object")
    return value
def require_keys(value: Dict[str, Any], expected: Iterable[str], path: str) -> None:
    expected_set = set(expected)
    actual_set = set(value)
    missing = sorted(expected_set - actual_set)
    extra = sorted(actual_set - expected_set)
    if missing:
        reject("missing-field", path, "missing: %s" % ",".join(missing))
    if extra:
        reject("unknown-field", path, "unknown: %s" % ",".join(extra))
def require_string(value: Any, path: str) -> str:
    if not isinstance(value, str) or not value.strip():
        reject("type", path, "expected non-empty string")
    return value
def require_bool(value: Any, path: str) -> bool:
    if not isinstance(value, bool):
        reject("type", path, "expected boolean")
    return value
def require_count(value: Any, path: str, positive: bool = False) -> int:
    if isinstance(value, bool) or not isinstance(value, int):
        reject("type", path, "expected integer")
    minimum = 1 if positive else 0
    if value < minimum:
        reject("range", path, "expected integer >= %d" % minimum)
    return value
def require_sha256(value: Any, path: str) -> str:
    digest = require_string(value, path)
    if not SHA256_RE.fullmatch(digest):
        reject("hash", path, "expected lowercase SHA-256 hex")
    return digest

def canonical_release_hash(
    release_id: str,
    manifest_digest: str,
    companion_id: str,
    artifacts: List[Dict[str, str]],
) -> str:
    ordered = sorted(
        artifacts,
        key=lambda item: (
            item["role"], item["platform"], item["edition"], item["name"], item["sha256"]
        ),
    )
    payload = {
        "artifacts": ordered,
        "companionCompatibilityId": companion_id,
        "id": release_id,
        "manifestSha256": manifest_digest,
    }
    encoded = json.dumps(
        payload, ensure_ascii=False, separators=(",", ":"), sort_keys=True
    ).encode("utf-8")
    return hashlib.sha256(encoded).hexdigest()

def validate_release_set(
    value: Any,
    release_manifest: Dict[str, Any],
    manifest_digest: str,
) -> Tuple[str, str, List[Dict[str, str]]]:
    release = require_object(value, "$.releaseSet")
    require_keys(
        release,
        ("id", "manifestSha256", "sha256", "companionCompatibilityId", "artifacts"),
        "$.releaseSet",
    )
    release_id = require_string(release["id"], "$.releaseSet.id")
    if release_id != release_manifest["release"]["id"]:
        reject("release-id", "$.releaseSet.id", "evidence belongs to another release manifest")
    evidence_manifest_digest = require_sha256(
        release["manifestSha256"], "$.releaseSet.manifestSha256"
    )
    if evidence_manifest_digest != manifest_digest:
        reject(
            "release-manifest-hash",
            "$.releaseSet.manifestSha256",
            "evidence release manifest hash mismatch",
        )
    companion_id = require_string(
        release["companionCompatibilityId"], "$.releaseSet.companionCompatibilityId"
    )
    if companion_id != release_manifest["compatibility"]["companionCompatibilityId"]:
        reject(
            "companion-compatibility",
            "$.releaseSet.companionCompatibilityId",
            "evidence companion compatibility differs from release manifest",
        )
    release_hash = require_sha256(release["sha256"], "$.releaseSet.sha256")
    raw_artifacts = release["artifacts"]
    if not isinstance(raw_artifacts, list) or not raw_artifacts:
        reject("artifact-missing", "$.releaseSet.artifacts", "expected artifact list")

    artifacts: List[Dict[str, str]] = []
    manifest_artifacts = {
        artifact["name"]: artifact for artifact in release_manifest["artifacts"]
    }
    names = set()
    roles = set()
    editions = set()
    for index, raw_artifact in enumerate(raw_artifacts):
        path = "$.releaseSet.artifacts[%d]" % index
        artifact = require_object(raw_artifact, path)
        require_keys(
            artifact,
            ("name", "role", "platform", "edition", "bundleId", "sha256"),
            path,
        )
        normalized = {
            "name": require_string(artifact["name"], path + ".name"),
            "role": require_string(artifact["role"], path + ".role"),
            "platform": require_string(artifact["platform"], path + ".platform"),
            "edition": require_string(artifact["edition"], path + ".edition"),
            "bundleId": require_string(artifact["bundleId"], path + ".bundleId"),
            "sha256": require_sha256(artifact["sha256"], path + ".sha256"),
        }
        if normalized["role"] not in ("sender", "receiver"):
            reject("artifact-role", path + ".role", "expected sender or receiver")
        if normalized["name"] in names:
            reject("artifact-duplicate", path + ".name", "artifact name must be unique")
        manifest_artifact = manifest_artifacts.get(normalized["name"])
        if manifest_artifact is None:
            reject("artifact-manifest", path + ".name", "artifact is absent from release manifest")
        for field in ("platform", "edition", "bundleId", "sha256"):
            if normalized[field] != manifest_artifact[field]:
                reject(
                    "artifact-manifest",
                    path + "." + field,
                    "artifact metadata differs from release manifest",
                )
        if normalized["role"] not in manifest_artifact["roles"]:
            reject("artifact-role", path + ".role", "role is not provided by manifest artifact")
        names.add(normalized["name"])
        roles.add(normalized["role"])
        editions.add(normalized["edition"])
        artifacts.append(normalized)

    if roles != {"sender", "receiver"}:
        reject("artifact-role-missing", "$.releaseSet.artifacts", "sender and receiver required")
    if len(editions) != 1:
        reject("artifact-edition-mix", "$.releaseSet.artifacts", "one device run must use one edition")
    expected_hash = canonical_release_hash(
        release_id, manifest_digest, companion_id, artifacts
    )
    if release_hash != expected_hash:
        reject("release-set-hash", "$.releaseSet.sha256", "canonical release set hash mismatch")
    return release_id, release_hash, artifacts

def validate_document(
    document: Any,
    release_manifest: Dict[str, Any],
    release_manifest_digest: str,
    expected_device_sha256: Optional[str] = None,
    expected_platform: Optional[str] = None,
) -> Tuple[str, int, str, str]:
    root = require_object(document, "$")
    require_keys(root, ("contract", "releaseSet", "device", "session", "observation"), "$")

    contract = require_object(root["contract"], "$.contract")
    require_keys(contract, ("name", "version"), "$.contract")
    contract_name = require_string(contract["name"], "$.contract.name")
    contract_version = require_count(contract["version"], "$.contract.version", positive=True)
    if contract_name != CONTRACT_NAME or contract_version != CONTRACT_VERSION:
        reject("contract-version", "$.contract", "expected %s v%d" % (CONTRACT_NAME, CONTRACT_VERSION))

    release_id, _, artifacts = validate_release_set(
        root["releaseSet"], release_manifest, release_manifest_digest
    )

    device = require_object(root["device"], "$.device")
    require_keys(device, ("platform", "idSha256"), "$.device")
    platform = require_string(device["platform"], "$.device.platform")
    device_hash = require_sha256(device["idSha256"], "$.device.idSha256")
    if platform == "android": reject("android-v2-required", "$.device.platform", "Android acceptance requires collector-produced device evidence v2")
    if expected_platform is not None and platform != expected_platform:
        reject("device-platform", "$.device.platform", "expected platform %s" % expected_platform)
    if not any(
        artifact["role"] == "receiver" and artifact["platform"] == platform
        for artifact in artifacts
    ):
        reject("artifact-device", "$.releaseSet.artifacts", "receiver artifact does not match device platform")
    if expected_device_sha256 is not None:
        require_sha256(expected_device_sha256, "--expected-device-sha256")
        if device_hash != expected_device_sha256:
            reject("device-target", "$.device.idSha256", "evidence does not belong to the selected target")

    session_raw = require_object(root["session"], "$.session")
    require_keys(
        session_raw,
        ("idSha256", "generation", "connected", "connectedAtMonotonicMs", "transport"),
        "$.session",
    )
    require_sha256(session_raw["idSha256"], "$.session.idSha256")
    generation = require_count(session_raw["generation"], "$.session.generation", positive=True)
    if require_bool(session_raw["connected"], "$.session.connected") is not True:
        reject("session-not-connected", "$.session.connected", "acceptance evidence must be connected")
    connected_at = require_count(session_raw["connectedAtMonotonicMs"], "$.session.connectedAtMonotonicMs")
    transport = require_string(session_raw["transport"], "$.session.transport")
    if transport not in ("tcp", "udp"):
        reject("transport", "$.session.transport", "expected tcp or udp")
    try:
        presentation_status = validate_observation(
            root["observation"],
            {"generation": generation, "connectedAt": connected_at, "transport": transport},
        )
    except ObservationError as error:
        reject(error.code, error.path, error.detail)
    return release_id, generation, transport, presentation_status

def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("evidence", type=Path)
    parser.add_argument("--release-manifest", required=True, type=Path)
    parser.add_argument("--expected-device-sha256")
    parser.add_argument("--expected-platform")
    parser.add_argument("--require-presented", action="store_true")
    parser.add_argument("--optical-evidence", type=Path)
    parser.add_argument("--optical-video", type=Path)
    parser.add_argument("--optical-observer-tool", type=Path)
    parser.add_argument("--optical-observer-output", type=Path)
    parser.add_argument("--optical-time-sync-calibration", type=Path)
    parser.add_argument("--optical-reviewer-attestation", type=Path)
    parser.add_argument("--optical-reviewer-signature", type=Path)
    return parser.parse_args(argv)

def main(argv: Sequence[str]) -> int:
    args = parse_args(argv)
    try:
        if args.release_manifest.is_symlink():
            reject(
                "release-manifest-file", "$.releaseSet.manifestSha256",
                "release manifest must be a regular non-symlink file",
            )
        try:
            raw_manifest = load_release_json(args.release_manifest)
            contract = raw_manifest.get("contract") if isinstance(raw_manifest, dict) else None
            version = contract.get("version") if isinstance(contract, dict) else None
            if version == 2:
                release_manifest = load_v2_manifest(args.release_manifest)
            elif version == 1:
                release_manifest = load_v1_manifest(args.release_manifest)
            else:
                reject(
                    "release-manifest-contract-version",
                    "$.releaseSet.manifestSha256",
                    "expected release-manifest v1 or v2",
                )
            release_manifest_digest = manifest_sha256(args.release_manifest)
        except ReleaseManifestError as error:
            code = ("release-" + error.code) if error.code.startswith("manifest-") \
                else ("release-manifest-" + error.code)
            reject(code, "$.releaseSet.manifestSha256", error.detail)
        document = load_document(args.evidence)
        release_id, generation, transport, presentation_status = validate_document(
            document,
            release_manifest,
            release_manifest_digest,
            expected_device_sha256=args.expected_device_sha256,
            expected_platform=args.expected_platform,
        )
        optical_paths = (
            args.optical_evidence, args.optical_video, args.optical_observer_tool,
            args.optical_observer_output, args.optical_time_sync_calibration,
            args.optical_reviewer_attestation,
            args.optical_reviewer_signature,
        )
        if any(path is not None for path in optical_paths) and not all(optical_paths):
            reject("optical-arguments", "$", "all optical evidence files are required")
        if document["device"]["platform"] == "harmonyos" \
                and presentation_status.startswith("measured"):
            reject(
                "harmony-platform-presentation-unsupported",
                "$.observation.samples[0].pipeline.presented",
                "current Harmony runtime has no frame-bound platform presentation feedback",
            )
        presentation_proof = "platform" if presentation_status == "measured" else "unavailable"
        if all(optical_paths):
            receiver = next(
                item for item in document["releaseSet"]["artifacts"]
                if item["role"] == "receiver" and item["platform"] == document["device"]["platform"]
            )
            if document["device"]["platform"] != "harmonyos" or receiver["edition"] != "standard" \
                    or release_manifest["contract"]["version"] != 2:
                reject("optical-standard-required", "$.releaseSet", "optical proof requires paid Standard v2 Harmony HAP")
            try:
                validate_optical_presentation(
                    *optical_paths[:5], OPTICAL_TRUST, *optical_paths[5:],
                    expected_source_sha=release_manifest["release"]["gitSha"],
                    expected_receiver_artifact=receiver, expected_session=document["session"],
                )
            except OpticalEvidenceError as error:
                reject(error.code, error.path, error.detail)
            presentation_proof = "optical"
        if args.require_presented and presentation_proof == "unavailable":
            reject("presented-required", "$.observation.samples[0].pipeline.presented",
                   "platform feedback or signed independent optical evidence is required")
    except EvidenceError as error:
        print(
            "device-evidence-invalid code=%s path=%s detail=%s"
            % (error.code, error.path, error.detail),
            file=sys.stderr,
        )
        return 1
    print(
        "device-evidence-valid contract=v%d releaseSet=%s manifestSha256=%s sessionGeneration=%d transport=%s presentationProof=%s"
        % (CONTRACT_VERSION, release_id, release_manifest_digest, generation, transport, presentation_proof)
    )
    return 0

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
