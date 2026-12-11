#!/usr/bin/env python3
"""Validate connected-session counters while preserving presentation evidence semantics."""

from __future__ import annotations

from typing import Any, Dict, Iterable, NoReturn, Optional, Tuple


PIPELINE_STAGES = ("receiverComplete", "decoderSubmit", "decoderOutput", "renderCalled")
LEDGER_FIELDS = ("encoded", "tcpSubmitted", "udpSubmitted", "dropped")
INPUT_FIELDS = ("received", "applied")
PRESENTATION_SOURCES = {
    "platformPresentationFeedback", "compositorFeedback", "displayFeedback",
}


class ObservationError(Exception):
    def __init__(self, code: str, path: str, detail: str) -> None:
        super().__init__(detail)
        self.code, self.path, self.detail = code, path, detail


def reject(code: str, path: str, detail: str) -> NoReturn:
    raise ObservationError(code, path, detail)


def require_object(value: Any, path: str) -> Dict[str, Any]:
    if not isinstance(value, dict):
        reject("type", path, "expected object")
    return value


def require_keys(value: Dict[str, Any], expected: Iterable[str], path: str) -> None:
    expected_set, actual_set = set(expected), set(value)
    missing, extra = sorted(expected_set - actual_set), sorted(actual_set - expected_set)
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


def validate_presentation(value: Any, path: str, render_called: int) -> Tuple[str, Optional[int]]:
    presentation = require_object(value, path)
    status = presentation.get("status")
    if status == "unavailable":
        require_keys(presentation, ("status", "reason"), path)
        require_string(presentation["reason"], path + ".reason")
        return status, None
    if status == "measured":
        require_keys(presentation, ("status", "count", "source"), path)
        count = require_count(presentation["count"], path + ".count")
        source = require_string(presentation["source"], path + ".source")
        if source not in PRESENTATION_SOURCES:
            reject("presented-source", path + ".source", "Presented must use platform feedback, never render submission")
        if count > render_called:
            reject("presentation-order", path + ".count", "Presented exceeds renderCalled")
        return status, count
    reject("presented-status", path + ".status", "expected measured or unavailable")


def validate_sample(raw_sample: Any, index: int, generation: int, transport: str) -> Dict[str, Any]:
    path = "$.observation.samples[%d]" % index
    sample = require_object(raw_sample, path)
    require_keys(
        sample,
        ("atMonotonicMs", "sessionGeneration", "pipeline", "senderLedger", "activeOwnerCount", "input"),
        path,
    )
    at_ms = require_count(sample["atMonotonicMs"], path + ".atMonotonicMs")
    sample_generation = require_count(sample["sessionGeneration"], path + ".sessionGeneration", positive=True)
    if sample_generation != generation:
        reject("generation-mismatch", path + ".sessionGeneration", "sample belongs to another session generation")
    pipeline = require_object(sample["pipeline"], path + ".pipeline")
    require_keys(pipeline, PIPELINE_STAGES + ("presented",), path + ".pipeline")
    counts = {field: require_count(pipeline[field], path + ".pipeline." + field) for field in PIPELINE_STAGES}
    if not (counts["receiverComplete"] >= counts["decoderSubmit"] >= counts["decoderOutput"] >= counts["renderCalled"]):
        reject("stage-order", path + ".pipeline", "required receiverComplete >= decoderSubmit >= decoderOutput >= renderCalled")
    status, presented = validate_presentation(pipeline["presented"], path + ".pipeline.presented", counts["renderCalled"])
    ledger = require_object(sample["senderLedger"], path + ".senderLedger")
    require_keys(ledger, LEDGER_FIELDS, path + ".senderLedger")
    ledger_counts = {field: require_count(ledger[field], path + ".senderLedger." + field) for field in LEDGER_FIELDS}
    terminal = ledger_counts["tcpSubmitted"] + ledger_counts["udpSubmitted"] + ledger_counts["dropped"]
    if ledger_counts["encoded"] != terminal:
        reject("ledger-conservation", path + ".senderLedger", "encoded must equal tcpSubmitted + udpSubmitted + dropped")
    if transport == "tcp" and ledger_counts["udpSubmitted"] != 0:
        reject("tcp-udp-submission", path + ".senderLedger.udpSubmitted", "TCP evidence cannot report UDP submission")
    submitted = ledger_counts["tcpSubmitted"] + ledger_counts["udpSubmitted"]
    if counts["receiverComplete"] > submitted:
        reject("receiver-conservation", path + ".pipeline.receiverComplete", "receiverComplete exceeds submitted access units")
    owner = require_count(sample["activeOwnerCount"], path + ".activeOwnerCount")
    if owner > 1:
        reject("active-owner", path + ".activeOwnerCount", "more than one active owner")
    input_facts = require_object(sample["input"], path + ".input")
    require_keys(input_facts, INPUT_FIELDS, path + ".input")
    input_counts = {field: require_count(input_facts[field], path + ".input." + field) for field in INPUT_FIELDS}
    if input_counts["applied"] > input_counts["received"]:
        reject("input-conservation", path + ".input", "applied exceeds received")
    return {"at": at_ms, "pipeline": counts, "ledger": ledger_counts, "owner": owner,
            "input": input_counts, "presentationStatus": status, "presentationCount": presented}


def ensure_nondecreasing(current: Dict[str, int], previous: Dict[str, int], path: str) -> None:
    for field, count in current.items():
        if count < previous[field]:
            reject("counter-regression", path + "." + field, "counter moved backwards")


def validate_observation(value: Any, session: Dict[str, Any]) -> str:
    observation = require_object(value, "$.observation")
    require_keys(observation, ("windowMs", "heartbeat", "inputRequired", "samples"), "$.observation")
    window_ms = require_count(observation["windowMs"], "$.observation.windowMs", positive=True)
    if window_ms < 5000:
        reject("window-too-short", "$.observation.windowMs", "connected evidence requires at least 5000 ms")
    input_required = require_bool(observation["inputRequired"], "$.observation.inputRequired")
    heartbeat = require_object(observation["heartbeat"], "$.observation.heartbeat")
    mode = heartbeat.get("mode")
    if mode == "periodic":
        require_keys(heartbeat, ("mode", "maxGapMs"), "$.observation.heartbeat")
    elif mode == "static":
        require_keys(heartbeat, ("mode", "maxGapMs", "declared", "reason"), "$.observation.heartbeat")
        if require_bool(heartbeat["declared"], "$.observation.heartbeat.declared") is not True:
            reject("static-heartbeat", "$.observation.heartbeat.declared", "static heartbeat must be explicit")
        require_string(heartbeat["reason"], "$.observation.heartbeat.reason")
    else:
        reject("heartbeat-mode", "$.observation.heartbeat.mode", "expected periodic or explicitly declared static")
    max_gap_ms = require_count(heartbeat["maxGapMs"], "$.observation.heartbeat.maxGapMs", positive=True)
    if mode == "periodic" and max_gap_ms > 1000:
        reject("heartbeat-gap", "$.observation.heartbeat.maxGapMs", "periodic heartbeat gap cannot exceed 1000 ms")
    if mode == "static" and max_gap_ms > window_ms:
        reject("heartbeat-gap", "$.observation.heartbeat.maxGapMs", "static heartbeat gap exceeds observation window")
    raw_samples = observation["samples"]
    if not isinstance(raw_samples, list) or len(raw_samples) < 2:
        reject("samples-missing", "$.observation.samples", "at least two explicit samples are required")
    samples = [validate_sample(raw, index, session["generation"], session["transport"])
               for index, raw in enumerate(raw_samples)]
    connected_at = session["connectedAt"]
    if samples[0]["at"] != connected_at:
        reject("sample-origin", "$.observation.samples[0].atMonotonicMs", "first sample must bind connectedAtMonotonicMs")
    deadline, observation_end = connected_at + 5000, connected_at + window_ms
    if samples[-1]["at"] < observation_end:
        reject("samples-incomplete", "$.observation.samples", "samples do not cover the declared observation window")
    presentation_status = samples[0]["presentationStatus"]
    previous = samples[0]
    for index, sample in enumerate(samples[1:], start=1):
        path = "$.observation.samples[%d]" % index
        if sample["at"] <= previous["at"]:
            reject("sample-time", path + ".atMonotonicMs", "sample times must increase")
        if sample["at"] - previous["at"] > max_gap_ms:
            reject("samples-missing", path + ".atMonotonicMs", "heartbeat gap exceeds declared maximum")
        ensure_nondecreasing(sample["pipeline"], previous["pipeline"], path + ".pipeline")
        ensure_nondecreasing(sample["ledger"], previous["ledger"], path + ".senderLedger")
        ensure_nondecreasing(sample["input"], previous["input"], path + ".input")
        if sample["presentationStatus"] != presentation_status:
            reject("presented-status-change", path + ".pipeline.presented.status", "presentation evidence mode cannot change within a run")
        if presentation_status == "measured" and sample["presentationCount"] < previous["presentationCount"]:
            reject("counter-regression", path + ".pipeline.presented.count", "counter moved backwards")
        previous = sample
    for stage in PIPELINE_STAGES:
        if not any(sample["at"] <= deadline and sample["pipeline"][stage] > 0 for sample in samples):
            reject("stage-timeout", "$.observation.samples", "%s remained zero during the first 5000 ms" % stage)
    if presentation_status == "measured" and not any(
        sample["at"] <= deadline and (sample["presentationCount"] or 0) > 0 for sample in samples
    ):
        presentation_status = "measured-zero"
    if samples[-1]["owner"] != 1:
        reject("active-owner-missing", "$.observation.samples", "connected session must end the window with one active owner")
    if input_required and not any(sample["at"] <= deadline and sample["input"]["applied"] > 0 for sample in samples):
        reject("required-input", "$.observation.samples", "required input was not applied during the first 5000 ms")
    return presentation_status
