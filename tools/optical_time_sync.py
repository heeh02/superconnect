#!/usr/bin/env python3
"""Validate an independent camera-to-sender monotonic clock calibration."""

from __future__ import annotations

import hashlib
import json
import re
from pathlib import Path
from typing import Any, Dict, Iterable, NoReturn, Sequence, Tuple


SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
MAX_ERROR_US = 50_000


class OpticalTimeSyncError(Exception):
    def __init__(self, code: str, path: str, detail: str) -> None:
        super().__init__(detail)
        self.code, self.path, self.detail = "optical-" + code, path, detail


def reject(code: str, path: str, detail: str) -> NoReturn:
    raise OpticalTimeSyncError(code, path, detail)


def require_object(value: Any, path: str) -> Dict[str, Any]:
    if not isinstance(value, dict):
        reject("time-sync-type", path, "expected object")
    return value


def require_keys(value: Dict[str, Any], expected: Iterable[str], path: str) -> None:
    expected_set, actual_set = set(expected), set(value)
    missing, extra = sorted(expected_set - actual_set), sorted(actual_set - expected_set)
    if missing:
        reject("time-sync-missing-field", path, "missing: " + ",".join(missing))
    if extra:
        reject("time-sync-unknown-field", path, "unknown: " + ",".join(extra))


def require_integer(
    value: Any, path: str, *, minimum: int | None = None, maximum: int | None = None
) -> int:
    if isinstance(value, bool) or not isinstance(value, int):
        reject("time-sync-type", path, "expected integer")
    if minimum is not None and value < minimum or maximum is not None and value > maximum:
        reject("time-sync-range", path, "integer outside accepted range")
    return value


def require_sha256(value: Any, path: str) -> str:
    if not isinstance(value, str) or not SHA256_RE.fullmatch(value):
        reject("time-sync-hash", path, "expected lowercase SHA-256 hex")
    return value


def file_sha256(path: Path) -> str:
    try:
        if path.is_symlink() or not path.is_file():
            reject("time-sync-calibration-missing", "$time-sync", "expected regular file")
        digest = hashlib.sha256()
        with path.open("rb") as source:
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(chunk)
        return digest.hexdigest()
    except OpticalTimeSyncError:
        raise
    except OSError as error:
        reject("time-sync-calibration-unreadable", "$time-sync", str(error))


def load_document(path: Path) -> Dict[str, Any]:
    def unique(pairs: Sequence[Tuple[str, Any]]) -> Dict[str, Any]:
        result: Dict[str, Any] = {}
        for key, value in pairs:
            if key in result:
                reject("time-sync-duplicate-key", "$time-sync", "duplicate JSON key: " + key)
            result[key] = value
        return result
    try:
        if path.is_symlink() or not path.is_file():
            reject(
                "time-sync-calibration-unreadable", "$time-sync",
                "expected regular non-symlink file",
            )
        with path.open("r", encoding="utf-8") as source:
            return require_object(json.load(source, object_pairs_hook=unique), "$time-sync")
    except OpticalTimeSyncError:
        raise
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        reject("time-sync-calibration-unreadable", "$time-sync", str(error))


def validate_optical_time_sync(
    declaration: Any, calibration_path: Path, *, source_sha: str,
    session_id_sha256: str, generation: int,
) -> Dict[str, int | str]:
    value = require_object(declaration, "$.timeSync")
    require_keys(
        value,
        ("method", "cameraToSenderOffsetUs", "maxErrorUs", "calibrationSha256"),
        "$.timeSync",
    )
    if value["method"] != "independent-camera-sender-event-v1":
        reject("time-sync-method", "$.timeSync.method", "calibration must bypass projection")
    offset = require_integer(value["cameraToSenderOffsetUs"], "$.timeSync.cameraToSenderOffsetUs")
    max_error = require_integer(
        value["maxErrorUs"], "$.timeSync.maxErrorUs", minimum=0, maximum=MAX_ERROR_US
    )
    digest = require_sha256(value["calibrationSha256"], "$.timeSync.calibrationSha256")
    if digest != file_sha256(calibration_path):
        reject("time-sync-calibration-hash", "$.timeSync.calibrationSha256", "calibration changed")

    calibration = load_document(calibration_path)
    require_keys(
        calibration,
        ("contract", "sourceSha", "sessionIdSha256", "generation", "method", "anchors"),
        "$time-sync",
    )
    if calibration["contract"] != {
        "name": "superconnect.optical-time-sync-calibration", "version": 1
    } or calibration["method"] != value["method"]:
        reject("time-sync-contract", "$time-sync", "unexpected calibration contract")
    if calibration["sourceSha"] != source_sha or calibration["sessionIdSha256"] != session_id_sha256:
        reject("time-sync-session", "$time-sync", "calibration belongs to another source/session")
    if calibration["generation"] != generation:
        reject("time-sync-generation", "$time-sync.generation", "calibration is stale")
    anchors = calibration["anchors"]
    if not isinstance(anchors, list) or len(anchors) < 3 or len(anchors) % 2 == 0:
        reject("time-sync-anchor-count", "$time-sync.anchors", "at least three odd-count anchors required")
    offsets, event_ids = [], set()
    previous_camera = -1
    for index, raw in enumerate(anchors):
        path = "$time-sync.anchors[%d]" % index
        anchor = require_object(raw, path)
        require_keys(anchor, ("eventIdSha256", "cameraTimeUs", "senderMonotonicUs"), path)
        event_id = require_sha256(anchor["eventIdSha256"], path + ".eventIdSha256")
        camera = require_integer(anchor["cameraTimeUs"], path + ".cameraTimeUs", minimum=0)
        sender = require_integer(anchor["senderMonotonicUs"], path + ".senderMonotonicUs", minimum=1)
        if event_id in event_ids or camera <= previous_camera:
            reject("time-sync-anchor-order", path, "anchors must be unique and camera-ordered")
        event_ids.add(event_id)
        previous_camera = camera
        offsets.append(sender - camera)
    median = sorted(offsets)[len(offsets) // 2]
    if median != offset:
        reject("time-sync-offset", "$.timeSync.cameraToSenderOffsetUs", "declared offset is not median")
    if any(abs(candidate - offset) > max_error for candidate in offsets):
        reject("time-sync-residual", "$time-sync.anchors", "anchor residual exceeds declaration")
    return {"cameraToSenderOffsetUs": offset, "maxErrorUs": max_error,
            "calibrationSha256": digest}
