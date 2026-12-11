#!/usr/bin/env python3
"""Validate Harmony optical scan-out evidence without treating render submission as presentation."""

from __future__ import annotations

import hashlib
import json
import re
from pathlib import Path
from typing import Any, Dict, Iterable, List, NoReturn, Sequence, Tuple

from optical_time_sync import OpticalTimeSyncError, validate_optical_time_sync
from optical_reviewer_attestation import OpticalReviewError, validate_optical_review


CONTRACT_NAME = "superconnect.optical-presentation-evidence"
CONTRACT_VERSION = 1
WATERMARK_CONTRACT = "superconnect.frame-watermark.v1"
SHA1_RE = re.compile(r"^[0-9a-f]{40}$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
TOOL_ID_RE = re.compile(r"^[a-z0-9][a-z0-9._-]{2,127}$")
MIN_OBSERVATIONS, MIN_OBSERVATION_SPAN_US = 6, 5_000_000
MAX_FIRST_OBSERVATION_US, MAX_PERIODIC_GAP_US = 1_000_000, 1_000_000


class OpticalEvidenceError(Exception):
    def __init__(self, code: str, path: str, detail: str) -> None:
        super().__init__(detail)
        self.code = code
        self.path = path
        self.detail = detail


def reject(code: str, path: str, detail: str) -> NoReturn:
    raise OpticalEvidenceError("optical-" + code, path, detail)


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
        reject("missing-field", path, "missing: " + ",".join(missing))
    if extra:
        reject("unknown-field", path, "unknown: " + ",".join(extra))


def require_string(value: Any, path: str) -> str:
    if not isinstance(value, str) or not value.strip():
        reject("type", path, "expected non-empty string")
    return value


def require_integer(
    value: Any, path: str, *, minimum: int = 0, maximum: int | None = None
) -> int:
    if isinstance(value, bool) or not isinstance(value, int):
        reject("type", path, "expected integer")
    if value < minimum or (maximum is not None and value > maximum):
        detail = "expected integer >= %d" % minimum
        if maximum is not None:
            detail += " and <= %d" % maximum
        reject("range", path, detail)
    return value


def require_sha256(value: Any, path: str) -> str:
    digest = require_string(value, path)
    if not SHA256_RE.fullmatch(digest):
        reject("hash", path, "expected lowercase SHA-256 hex")
    return digest


def load_document(path: Path) -> Dict[str, Any]:
    def unique_object(pairs: Sequence[Tuple[str, Any]]) -> Dict[str, Any]:
        result: Dict[str, Any] = {}
        for key, value in pairs:
            if key in result:
                reject("duplicate-key", "$", "duplicate JSON key: " + key)
            result[key] = value
        return result

    try:
        if path.is_symlink() or not path.is_file():
            reject("evidence-missing", "$", "optical evidence must be a regular non-symlink file")
        with path.open("r", encoding="utf-8") as source:
            return require_object(json.load(source, object_pairs_hook=unique_object), "$")
    except OpticalEvidenceError:
        raise
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        reject("evidence-unreadable", "$", str(error))


def file_sha256(path: Path, label: str) -> str:
    try:
        if path.is_symlink() or not path.is_file():
            reject(label + "-missing", "$", label + " must be a regular non-symlink file")
        digest = hashlib.sha256()
        with path.open("rb") as source:
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(chunk)
        return digest.hexdigest()
    except OpticalEvidenceError:
        raise
    except OSError as error:
        reject(label + "-unreadable", "$", str(error))


def canonical_evidence_sha256(document: Dict[str, Any]) -> str:
    payload = {key: value for key, value in document.items() if key != "evidenceSha256"}
    encoded = json.dumps(
        payload, ensure_ascii=False, separators=(",", ":"), sort_keys=True
    ).encode("utf-8")
    return hashlib.sha256(encoded).hexdigest()


def canonical_payload_sha256(document: Dict[str, Any]) -> str:
    payload = {
        key: value for key, value in document.items()
        if key not in ("evidenceSha256", "review")
    }
    encoded = json.dumps(
        payload, ensure_ascii=False, separators=(",", ":"), sort_keys=True
    ).encode("utf-8")
    return hashlib.sha256(encoded).hexdigest()


def validate_identity(
    document: Dict[str, Any], expected_source_sha: str,
    expected_receiver_artifact: Dict[str, Any], expected_session: Dict[str, Any],
) -> None:
    contract = require_object(document["contract"], "$.contract")
    require_keys(contract, ("name", "version"), "$.contract")
    if contract != {"name": CONTRACT_NAME, "version": CONTRACT_VERSION}:
        reject("contract", "$.contract", "unexpected optical evidence contract")

    source_sha = require_string(document["sourceSha"], "$.sourceSha")
    if not SHA1_RE.fullmatch(source_sha) or source_sha != expected_source_sha:
        reject("source-sha", "$.sourceSha", "evidence is not bound to the release source SHA")

    artifact = require_object(document["receiverArtifact"], "$.receiverArtifact")
    require_keys(artifact, ("platform", "bundleId", "sha256"), "$.receiverArtifact")
    normalized_artifact = {
        "platform": require_string(artifact["platform"], "$.receiverArtifact.platform"),
        "bundleId": require_string(artifact["bundleId"], "$.receiverArtifact.bundleId"),
        "sha256": require_sha256(artifact["sha256"], "$.receiverArtifact.sha256"),
    }
    if normalized_artifact["platform"] != "harmonyos":
        reject("platform", "$.receiverArtifact.platform", "optical fallback is Harmony-only")
    expected_artifact = {
        "platform": expected_receiver_artifact.get("platform"),
        "bundleId": expected_receiver_artifact.get("bundleId"),
        "sha256": expected_receiver_artifact.get("sha256"),
    }
    if normalized_artifact != expected_artifact:
        reject("artifact", "$.receiverArtifact", "evidence is not bound to the final receiver HAP")

    session = require_object(document["session"], "$.session")
    require_keys(session, ("idSha256", "generation"), "$.session")
    normalized_session = {
        "idSha256": require_sha256(session["idSha256"], "$.session.idSha256"),
        "generation": require_integer(session["generation"], "$.session.generation", minimum=1),
    }
    expected = {
        "idSha256": expected_session.get("idSha256"),
        "generation": expected_session.get("generation"),
    }
    if normalized_session["idSha256"] != expected["idSha256"]:
        reject("session", "$.session.idSha256", "optical observation belongs to another session")
    if normalized_session["generation"] != expected["generation"]:
        reject("generation", "$.session.generation", "optical observation is stale")


def validate_capture(
    document: Dict[str, Any], video_path: Path, observer_tool_path: Path,
    observer_output_path: Path,
) -> Tuple[int, Dict[str, str]]:
    capture = require_object(document["capture"], "$.capture")
    require_keys(capture, ("videoSha256", "durationUs", "cameraClock"), "$.capture")
    video_digest = require_sha256(capture["videoSha256"], "$.capture.videoSha256")
    if video_digest != file_sha256(video_path, "video"):
        reject("video-hash", "$.capture.videoSha256", "camera video bytes changed")
    duration = require_integer(capture["durationUs"], "$.capture.durationUs", minimum=1)
    if capture["cameraClock"] != "capture-media-time":
        reject("camera-clock", "$.capture.cameraClock", "expected capture-media-time")

    observer = require_object(document["observer"], "$.observer")
    require_keys(observer, ("toolId", "toolSha256", "rawOutputSha256"), "$.observer")
    tool_id = require_string(observer["toolId"], "$.observer.toolId")
    if not TOOL_ID_RE.fullmatch(tool_id):
        reject("observer-tool-id", "$.observer.toolId", "invalid observer tool identity")
    tool_digest = require_sha256(observer["toolSha256"], "$.observer.toolSha256")
    if tool_digest != file_sha256(observer_tool_path, "observer-tool"):
        reject("observer-tool-hash", "$.observer.toolSha256", "observer tool bytes changed")
    output_digest = require_sha256(
        observer["rawOutputSha256"], "$.observer.rawOutputSha256"
    )
    if output_digest != file_sha256(observer_output_path, "observer-output"):
        reject("observer-output-hash", "$.observer.rawOutputSha256", "observer output changed")
    return duration, {
        "videoSha256": video_digest,
        "observerToolSha256": tool_digest,
        "observerOutputSha256": output_digest,
    }


def validate_observations(
    document: Dict[str, Any], duration_us: int, sync: Dict[str, int | str]
) -> int:
    raw_observations = document["observations"]
    if not isinstance(raw_observations, list) or len(raw_observations) < MIN_OBSERVATIONS:
        reject(
            "observation-count", "$.observations",
            "first frame plus at least five periodic observations are required",
        )

    expected_session = document["session"]
    camera_times: List[int] = []
    sender_times: List[int] = []
    source_ids: List[int] = []
    frame_digests = set()
    for index, raw in enumerate(raw_observations):
        path = "$.observations[%d]" % index
        observation = require_object(raw, path)
        require_keys(
            observation, ("kind", "cameraTimeUs", "videoFrameSha256", "watermark"), path
        )
        expected_kind = "first" if index == 0 else "periodic"
        if observation["kind"] != expected_kind:
            reject("observation-kind", path + ".kind", "expected " + expected_kind)
        camera_time = require_integer(observation["cameraTimeUs"], path + ".cameraTimeUs")
        frame_digest = require_sha256(
            observation["videoFrameSha256"], path + ".videoFrameSha256"
        )
        if frame_digest in frame_digests:
            reject("frame-reused", path + ".videoFrameSha256", "periodic proof reused a still frame")
        frame_digests.add(frame_digest)

        watermark = require_object(observation["watermark"], path + ".watermark")
        require_keys(
            watermark,
            ("contract", "sessionIdSha256", "generation", "sourceFrameId", "senderMonotonicUs"),
            path + ".watermark",
        )
        if watermark["contract"] != WATERMARK_CONTRACT:
            reject("watermark-contract", path + ".watermark.contract", "unknown watermark")
        session_id = require_sha256(
            watermark["sessionIdSha256"], path + ".watermark.sessionIdSha256"
        )
        generation = require_integer(
            watermark["generation"], path + ".watermark.generation", minimum=1
        )
        if session_id != expected_session["idSha256"]:
            reject("watermark-session", path + ".watermark.sessionIdSha256", "wrong session")
        if generation != expected_session["generation"]:
            reject("watermark-generation", path + ".watermark.generation", "stale generation")
        source_id = require_integer(
            watermark["sourceFrameId"], path + ".watermark.sourceFrameId",
            minimum=1, maximum=0xFFFFFFFF,
        )
        sender_time = require_integer(
            watermark["senderMonotonicUs"], path + ".watermark.senderMonotonicUs", minimum=1
        )
        camera_times.append(camera_time)
        sender_times.append(sender_time)
        source_ids.append(source_id)

    if camera_times[0] > MAX_FIRST_OBSERVATION_US:
        reject("first-frame-timeout", "$.observations[0].cameraTimeUs", "first frame exceeded 1 second")
    for index in range(1, len(camera_times)):
        if camera_times[index] <= camera_times[index - 1]:
            reject("camera-time", "$.observations[%d].cameraTimeUs" % index, "time regressed")
        if camera_times[index] - camera_times[index - 1] > MAX_PERIODIC_GAP_US:
            reject("periodic-gap", "$.observations[%d].cameraTimeUs" % index, "periodic proof gap exceeded 1 second")
        if source_ids[index] <= source_ids[index - 1]:
            reject("frame-watermark", "$.observations[%d].watermark.sourceFrameId" % index, "frame watermark did not advance")
        if sender_times[index] <= sender_times[index - 1]:
            reject("sender-time", "$.observations[%d].watermark.senderMonotonicUs" % index, "sender clock regressed")
    if camera_times[-1] - camera_times[0] < MIN_OBSERVATION_SPAN_US:
        reject("observation-span", "$.observations", "periodic presentation span is below 5 seconds")
    if camera_times[-1] > duration_us:
        reject("capture-duration", "$.capture.durationUs", "observation exceeds camera video")

    offset = int(sync["cameraToSenderOffsetUs"])
    max_error = int(sync["maxErrorUs"])
    for index, (sender_time, camera_time) in enumerate(zip(sender_times, camera_times)):
        optical_latency = camera_time + offset - sender_time
        if optical_latency < -max_error:
            reject(
                "presentation-causality", "$.observations[%d]" % index,
                "camera observed a watermark before the sender produced it",
            )
    return len(raw_observations)


def load_bound_json(path: Path, label: str) -> Dict[str, Any]:
    del label
    return load_document(path)


def validate_observer_output(
    document: Dict[str, Any], observer_output_path: Path
) -> None:
    output = load_bound_json(observer_output_path, "observer-output")
    require_keys(
        output,
        (
            "contract", "sourceSha", "receiverArtifactSha256", "sessionIdSha256",
            "generation", "videoSha256", "timeSync", "observations",
        ),
        "$observer-output",
    )
    expected = {
        "contract": {"name": "superconnect.optical-observer-output", "version": 1},
        "sourceSha": document["sourceSha"],
        "receiverArtifactSha256": document["receiverArtifact"]["sha256"],
        "sessionIdSha256": document["session"]["idSha256"],
        "generation": document["session"]["generation"],
        "videoSha256": document["capture"]["videoSha256"],
        "timeSync": document["timeSync"],
        "observations": document["observations"],
    }
    if output != expected:
        reject(
            "observer-output-binding", "$observer-output",
            "raw observer output does not exactly bind the optical observations",
        )


def validate_optical_presentation(
    evidence_path: Path, video_path: Path, observer_tool_path: Path,
    observer_output_path: Path, time_sync_calibration_path: Path, reviewer_trust_path: Path,
    reviewer_attestation_path: Path, reviewer_signature_path: Path, *,
    expected_source_sha: str, expected_receiver_artifact: Dict[str, Any],
    expected_session: Dict[str, Any],
) -> Dict[str, Any]:
    document = load_document(evidence_path)
    require_keys(
        document,
        (
            "contract", "sourceSha", "receiverArtifact", "session", "capture", "timeSync",
            "observer", "observations", "review", "evidenceSha256",
        ),
        "$",
    )
    claimed_digest = require_sha256(document["evidenceSha256"], "$.evidenceSha256")
    if claimed_digest != canonical_evidence_sha256(document):
        reject("evidence-hash", "$.evidenceSha256", "optical evidence was modified")
    validate_identity(
        document, expected_source_sha, expected_receiver_artifact, expected_session
    )
    duration_us, digests = validate_capture(
        document, video_path, observer_tool_path, observer_output_path
    )
    try:
        sync = validate_optical_time_sync(
            document["timeSync"], time_sync_calibration_path,
            source_sha=document["sourceSha"], session_id_sha256=document["session"]["idSha256"],
            generation=document["session"]["generation"],
        )
    except OpticalTimeSyncError as error:
        raise OpticalEvidenceError(error.code, error.path, error.detail) from error
    digests["timeSyncCalibrationSha256"] = str(sync["calibrationSha256"])
    validate_observer_output(document, observer_output_path)
    count = validate_observations(document, duration_us, sync)
    expected_review = {
        "sourceSha": document["sourceSha"],
        "receiverArtifactSha256": document["receiverArtifact"]["sha256"],
        "sessionIdSha256": document["session"]["idSha256"],
        "generation": document["session"]["generation"],
        "opticalPayloadSha256": canonical_payload_sha256(document),
    }
    try:
        validate_optical_review(
            document["review"], reviewer_trust_path, reviewer_attestation_path,
            reviewer_signature_path, expected=expected_review, digests=digests,
        )
    except OpticalReviewError as error:
        raise OpticalEvidenceError(error.code, error.path, error.detail) from error
    return {"mode": "optical", "observationCount": count, "evidenceSha256": claimed_digest}
