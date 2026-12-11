#!/usr/bin/env python3
"""Validate one canonical portable Core ABI behavior probe document."""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from typing import Any, Dict, NoReturn, Optional, Sequence


VECTOR_PATH = Path(__file__).resolve().parents[1] / "qa/contracts/core-abi-behavior-v1.vector.json"
PLATFORMS = {"macos", "android", "harmonyos", "windows"}
PROBE_PLATFORMS = PLATFORMS | {"linux"}
ARCHITECTURES = {"arm64", "x86_64"}
ABI_IDENTITY_RE = re.compile(r"^[0-9a-f]{16}$")


class CoreAbiBehaviorEvidenceError(Exception):
    def __init__(self, code: str, path: str, detail: str) -> None:
        super().__init__(f"{code}: {path}: {detail}")
        self.code = code
        self.path = path
        self.detail = detail


def reject(code: str, path: str, detail: str) -> NoReturn:
    raise CoreAbiBehaviorEvidenceError(code, path, detail)


def _unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            reject("duplicate-key", "$", f"duplicate JSON key: {key}")
        result[key] = value
    return result


def _invalid_constant(value: str) -> NoReturn:
    reject("json-unreadable", "$", f"non-standard JSON constant: {value}")


def _parse_json(text: str, code: str) -> Any:
    try:
        return json.loads(
            text,
            object_pairs_hook=_unique_object,
            parse_constant=_invalid_constant,
        )
    except CoreAbiBehaviorEvidenceError:
        raise
    except json.JSONDecodeError as error:
        reject(code, "$", str(error))


def load_json(path: Path) -> Any:
    try:
        text = Path(path).read_text(encoding="utf-8")
    except FileNotFoundError:
        reject("json-missing", "$", f"JSON file does not exist: {path}")
    except (OSError, UnicodeError) as error:
        reject("json-unreadable", "$", str(error))
    return _parse_json(text, "json-unreadable")


def _exact_object(value: Any, fields: Sequence[str], path: str, code: str) -> Dict[str, Any]:
    if not isinstance(value, dict) or set(value) != set(fields):
        reject(code, path, "expected object with exact fields")
    return value


def _validate_exact(actual: Any, expected: Any, path: str) -> None:
    if isinstance(expected, dict):
        if not isinstance(actual, dict) or set(actual) != set(expected):
            reject("probe-fields", path, "fields differ from canonical behavior vector")
        for key in expected:
            _validate_exact(actual[key], expected[key], f"{path}.{key}")
        return
    if isinstance(expected, list):
        if not isinstance(actual, list) or len(actual) != len(expected):
            reject("probe-value", path, "array differs from canonical behavior vector")
        for index, item in enumerate(expected):
            _validate_exact(actual[index], item, f"{path}[{index}]")
        return
    if type(actual) is not type(expected) or actual != expected:
        reject("probe-value", path, "value differs from canonical behavior vector")


def _load_vector() -> Dict[str, Any]:
    vector = _exact_object(
        load_json(VECTOR_PATH),
        ("contract", "probeContract", "observations"),
        "$vector",
        "vector-fields",
    )
    _validate_exact(
        vector["contract"],
        {"name": "superconnect.core-abi-behavior-vector", "version": 1},
        "$vector.contract",
    )
    _validate_exact(
        vector["probeContract"],
        {"name": "superconnect.core-abi-behavior-probe", "version": 1},
        "$vector.probeContract",
    )
    if not isinstance(vector["observations"], dict) or not vector["observations"]:
        reject("vector-fields", "$vector.observations", "canonical observations are missing")
    return vector


def _validate_platform(platform: Any, architecture: Any) -> None:
    if type(platform) is not str or platform not in PROBE_PLATFORMS:
        reject("platform", "$.platform", "unsupported platform")
    if type(architecture) is not str or architecture not in ARCHITECTURES:
        reject("architecture", "$.architecture", "unsupported architecture")


def validate_probe_document(
    document: Any,
    expected_platform: Optional[str] = None,
    expected_architecture: Optional[str] = None,
    expected_abi_identity: Optional[str] = None,
) -> Dict[str, Any]:
    """Validate exact canonical observations from one already-bound native target."""

    probe = _exact_object(
        document,
        ("contract", "platform", "architecture", "observations"),
        "$probe",
        "probe-fields",
    )
    vector = _load_vector()
    _validate_exact(probe["contract"], vector["probeContract"], "$probe.contract")
    _validate_platform(probe["platform"], probe["architecture"])
    if expected_platform is not None and probe["platform"] != expected_platform:
        reject("probe-platform", "$.platform", "runtime platform differs from expected")
    if expected_architecture is not None and probe["architecture"] != expected_architecture:
        reject("probe-architecture", "$.architecture", "runtime differs from expected")
    observations = probe["observations"]
    expected_observations = vector["observations"]
    if not isinstance(observations, dict) or set(observations) != set(expected_observations):
        reject("probe-fields", "$.observations", "fields differ from canonical behavior vector")
    identity = observations["abiIdentity"]
    if type(identity) is not str or not ABI_IDENTITY_RE.fullmatch(identity):
        reject("probe-value", "$.observations.abiIdentity", "expected lowercase 64-bit ABI identity")
    if expected_abi_identity is not None:
        if not ABI_IDENTITY_RE.fullmatch(expected_abi_identity):
            reject("probe-identity", "$.observations.abiIdentity", "invalid expected ABI identity")
        if identity != expected_abi_identity:
            reject("probe-identity", "$.observations.abiIdentity", "identity differs from canonical manifest")
    for key, expected in expected_observations.items():
        if key != "abiIdentity":
            _validate_exact(observations[key], expected, f"$.observations.{key}")
    return probe["observations"]


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("verify-probe",))
    parser.add_argument("--probe-output", required=True, type=Path)
    parser.add_argument("--platform", required=True, choices=sorted(PROBE_PLATFORMS))
    parser.add_argument("--architecture", required=True, choices=sorted(ARCHITECTURES))
    parser.add_argument("--abi-identity")
    return parser.parse_args(argv)


def main(argv: Sequence[str]) -> int:
    args = parse_args(argv)
    try:
        validate_probe_document(
            load_json(args.probe_output),
            expected_platform=args.platform,
            expected_architecture=args.architecture,
            expected_abi_identity=args.abi_identity,
        )
    except CoreAbiBehaviorEvidenceError as error:
        print(
            f"core-abi-behavior-invalid code={error.code} path={error.path} detail={error.detail}",
            file=sys.stderr,
        )
        return 1
    print("core-abi-behavior-probe-valid")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
