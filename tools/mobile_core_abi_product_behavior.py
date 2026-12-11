#!/usr/bin/env python3
"""Authoritative semantic contract for mobile final-product Core ABI evidence."""

from __future__ import annotations

import json
import re
from pathlib import Path, PurePosixPath
from typing import Any, Callable, Dict, NoReturn, Sequence, Tuple

from core_abi_behavior_evidence import (
    CoreAbiBehaviorEvidenceError,
    validate_probe_document,
)
from core_abi_product_paths import (
    MAX_EVIDENCE_BYTES as PRODUCT_MAX_EVIDENCE_BYTES,
    ProductPathError,
    read_json_snapshot,
)
from core_abi_product_publish import PreparedPublication, ProductPublishError


CONTRACT = {"name": "superconnect.mobile-core-abi-product-behavior", "version": 2}
BINDING_SCOPE = (
    "final-content-addressed-mobile-package-exact-native-member-device-observer"
)
RUN_CONTRACT = {"name": "superconnect.mobile-core-abi-run-envelope", "version": 1}
MAX_EVIDENCE_BYTES = PRODUCT_MAX_EVIDENCE_BYTES
MAX_RUN_ENVELOPE_BYTES = 128 * 1024
MAX_MONOTONIC_NS = (1 << 64) - 1
IDENTIFIER_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:+-]*$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
PORTABLE_HAP_PART_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._+-]*$")
ANDROID_MEMBER = "lib/arm64-v8a/libsuperconnect_wire.so"
HARMONY_MEMBER = "libs/arm64-v8a/libsuperconnect.so"
ANDROID_KIND = "android-apk-zip-member"
HARMONY_HAP_KIND = "harmony-hap-native-library"
HARMONY_APP_KIND = "harmony-app-hap-native-library"
RUN_FIELDS = ("contract", "nonce", "startedMonotonicNs", "finishedMonotonicNs", "observer")
DEVICE_RUN_FIELDS = ("runEnvelope", "deviceLibrarySha256Before", "deviceLibrarySha256After", "deviceRunnerSha256Before", "deviceRunnerSha256After")
ROOT_FIELDS = ("contract", "bindingScope", "platform", "releaseId", "releaseManifestSha256", "targetSha256", "runner", "artifacts")


class MobileProductBehaviorError(Exception):
    def __init__(self, code: str, path: str, detail: str) -> None:
        super().__init__(f"{code}: {path}: {detail}")
        self.code = code
        self.path = path
        self.detail = detail


def reject(code: str, path: str, detail: str) -> NoReturn:
    raise MobileProductBehaviorError(code, path, detail)


def _exact(
    value: Any, fields: Sequence[str], path: str, code: str
) -> Dict[str, Any]:
    if not isinstance(value, dict) or set(value) != set(fields):
        reject(code, path, "expected object with exact fields")
    return value


def _fixed_contract(value: Any, expected: Dict[str, Any], path: str, code: str) -> None:
    contract = _exact(value, ("name", "version"), path, code)
    if type(contract["name"]) is not str or contract["name"] != expected["name"]:
        reject(code, path + ".name", "contract name differs")
    if type(contract["version"]) is not int or contract["version"] != expected["version"]:
        reject(code, path + ".version", "contract version differs")


def _identifier(value: Any, path: str) -> str:
    if type(value) is not str or not IDENTIFIER_RE.fullmatch(value):
        reject("identifier", path, "expected portable identifier")
    return value


def _sha256(value: Any, path: str) -> str:
    if type(value) is not str or not SHA256_RE.fullmatch(value):
        reject("sha256", path, "expected lowercase SHA-256")
    return value


def _unique_object(pairs: Sequence[Tuple[str, Any]]) -> Dict[str, Any]:
    result: Dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            reject("duplicate-key", "$", "duplicate JSON key: %s" % key)
        result[key] = value
    return result


def _invalid_constant(value: str) -> NoReturn:
    reject("evidence-json", "$", "non-standard JSON constant: %s" % value)


def parse_evidence_bytes(raw: bytes) -> Dict[str, Any]:
    """Parse bounded strict JSON bytes and apply semantic acceptance."""

    if type(raw) is not bytes or not raw or len(raw) > MAX_EVIDENCE_BYTES:
        reject(
            "evidence-size",
            "$",
            "evidence must be non-empty bytes within the fixed size bound",
        )
    try:
        document = json.loads(
            raw.decode("utf-8", "strict"),
            object_pairs_hook=_unique_object,
            parse_constant=_invalid_constant,
        )
    except MobileProductBehaviorError:
        raise
    except (UnicodeError, json.JSONDecodeError) as error:
        reject("evidence-json", "$", str(error))
    return validate_evidence(document)


def _manifest_artifact(value: Any, platform: str, path: str) -> Dict[str, Any]:
    artifact = _exact(
        value,
        ("name", "file", "kind", "sha256", "edition"),
        path,
        "manifest-artifact-fields",
    )
    _identifier(artifact["name"], path + ".name")
    expected_name = ("harmony" if platform == "harmonyos" else "android") + "-standard"
    if artifact["name"] != expected_name:
        reject(
            "manifest-artifact-name",
            path + ".name",
            "name differs from the platform Standard artifact",
        )
    if artifact["edition"] != "standard":
        reject("edition", path + ".edition", "expected Standard only")
    if artifact["kind"] != "file":
        reject("content-addressed-artifact", path + ".kind", "mobile outer must be a file")
    _sha256(artifact["sha256"], path + ".sha256")
    return artifact


def _nested_hap_path(raw: Any, path: str) -> None:
    tail = "!/" + HARMONY_MEMBER
    if type(raw) is not str or not raw.endswith(tail) or raw.count("!/") != 1:
        reject("membership-path", path, "expected exact App Pack HAP native member")
    hap_name = raw[: -len(tail)]
    candidate = PurePosixPath(hap_name)
    if (
        not hap_name
        or candidate.is_absolute()
        or candidate.as_posix() != hap_name
        or candidate.suffix != ".hap"
        or ".." in candidate.parts
        or any(
            part in ("", ".") or not PORTABLE_HAP_PART_RE.fullmatch(part)
            for part in candidate.parts
        )
    ):
        reject("membership-path", path, "App Pack HAP path is not normalized and portable")


def _membership(
    value: Any, platform: str, outer_sha256: str, path: str
) -> tuple[Dict[str, Any], str]:
    membership = _exact(
        value,
        ("kind", "memberPath", "outerSha256", "memberSha256"),
        path,
        "membership-fields",
    )
    outer = _sha256(membership["outerSha256"], path + ".outerSha256")
    _sha256(membership["memberSha256"], path + ".memberSha256")
    if outer != outer_sha256:
        reject("membership-hash", path + ".outerSha256", "outer hash differs from manifest")
    kind, member_path = membership["kind"], membership["memberPath"]
    if platform == "android":
        if kind != ANDROID_KIND:
            reject("membership-kind", path + ".kind", "Android membership kind differs")
        if member_path != ANDROID_MEMBER:
            reject("membership-path", path + ".memberPath", "Android member path differs")
        return membership, ".apk"
    if kind == HARMONY_HAP_KIND:
        if member_path != HARMONY_MEMBER:
            reject("membership-path", path + ".memberPath", "Harmony HAP member path differs")
        return membership, ".hap"
    if kind == HARMONY_APP_KIND:
        _nested_hap_path(member_path, path + ".memberPath")
        return membership, ".app"
    reject("membership-kind", path + ".kind", "Harmony membership kind differs")


def _validate_run_envelope(
    value: Any,
    expected_platform: str,
    expected_architecture: str,
    path: str,
) -> Dict[str, Any]:
    run = _exact(value, RUN_FIELDS, path, "run-fields")
    _fixed_contract(run["contract"], RUN_CONTRACT, path + ".contract", "run-contract")
    nonce = run["nonce"]
    if type(nonce) is not str or not SHA256_RE.fullmatch(nonce):
        reject("run-nonce", path + ".nonce", "nonce must be 32-byte lowercase hex")
    started, finished = run["startedMonotonicNs"], run["finishedMonotonicNs"]
    if (
        type(started) is not int
        or type(finished) is not int
        or started < 1
        or finished <= started
        or finished > MAX_MONOTONIC_NS
    ):
        reject("run-time", path, "expected a positive increasing uint64 interval")
    try:
        validate_probe_document(
            run["observer"],
            expected_platform=expected_platform,
            expected_architecture=expected_architecture,
        )
    except CoreAbiBehaviorEvidenceError as error:
        reject("run-observer", path + ".observer", "%s: %s" % (error.code, error.detail))
    return run


def validate_run_envelope(
    value: Any,
    *,
    expected_platform: str,
    expected_nonce: str | None = None,
    expected_architecture: str = "arm64",
) -> Dict[str, Any]:
    """Validate one already-parsed mobile run envelope."""

    if expected_platform not in ("android", "harmonyos"):
        reject("run-platform", "$.observer.platform", "unsupported mobile platform")
    if expected_architecture not in ("arm64", "x86_64"):
        reject("run-architecture", "$.observer.architecture", "unsupported architecture")
    run = _validate_run_envelope(
        value, expected_platform, expected_architecture, "$"
    )
    if expected_nonce is not None and (
        type(expected_nonce) is not str
        or not SHA256_RE.fullmatch(expected_nonce)
        or run["nonce"] != expected_nonce
    ):
        reject("run-nonce", "$.nonce", "device did not echo one fresh host nonce")
    return run


def parse_run_envelope_bytes(
    raw: bytes,
    *,
    expected_platform: str,
    expected_nonce: str,
    expected_architecture: str = "arm64",
) -> Dict[str, Any]:
    """Parse one bounded canonical UTF-8 JSON line from a device runner."""

    if type(expected_nonce) is not str or not SHA256_RE.fullmatch(expected_nonce):
        reject("run-nonce", "$.nonce", "expected nonce must be 32-byte lowercase hex")
    if type(raw) is not bytes or not raw or len(raw) > MAX_RUN_ENVELOPE_BYTES:
        reject("run-size", "$", "run envelope bytes are empty or exceed the bound")

    def unique(pairs: Sequence[Tuple[str, Any]]) -> Dict[str, Any]:
        result: Dict[str, Any] = {}
        for key, value in pairs:
            if key in result:
                reject("run-duplicate-key", "$", "duplicate JSON key: %s" % key)
            result[key] = value
        return result

    def invalid_constant(value: str) -> NoReturn:
        reject("run-json", "$", "non-standard JSON constant: %s" % value)

    try:
        document = json.loads(
            raw.decode("utf-8", "strict"),
            object_pairs_hook=unique,
            parse_constant=invalid_constant,
        )
        canonical = json.dumps(
            document, ensure_ascii=False, allow_nan=False, separators=(",", ":")
        ).encode("utf-8") + b"\n"
    except MobileProductBehaviorError:
        raise
    except (UnicodeError, json.JSONDecodeError, TypeError, ValueError) as error:
        reject("run-json", "$", str(error))
    if raw != canonical:
        reject("run-line", "$", "run envelope must be one canonical JSON line")
    return validate_run_envelope(
        document,
        expected_platform=expected_platform,
        expected_nonce=expected_nonce,
        expected_architecture=expected_architecture,
    )


def _device_run(
    value: Any,
    platform: str,
    member_sha256: str,
    runner_sha256: str,
    path: str,
) -> Dict[str, Any]:
    device_run = _exact(value, DEVICE_RUN_FIELDS, path, "device-run-fields")
    run = _validate_run_envelope(
        device_run["runEnvelope"], platform, "arm64", path + ".runEnvelope"
    )
    for field in ("deviceLibrarySha256Before", "deviceLibrarySha256After"):
        digest = _sha256(device_run[field], path + "." + field)
        if digest != member_sha256:
            reject("device-library-hash", path + "." + field, "device library differs from member")
    for field in ("deviceRunnerSha256Before", "deviceRunnerSha256After"):
        digest = _sha256(device_run[field], path + "." + field)
        if digest != runner_sha256:
            reject("device-runner-hash", path + "." + field, "device runner bytes differ")
    device_run["runEnvelope"] = run
    return device_run


def validate_evidence(document: Any) -> Dict[str, Any]:
    """Apply all relational and canonical-vector acceptance rules."""

    root = _exact(document, ROOT_FIELDS, "$", "root-fields")
    _fixed_contract(root["contract"], CONTRACT, "$.contract", "contract")
    if root["bindingScope"] != BINDING_SCOPE:
        reject("binding-scope", "$.bindingScope", "binding scope differs")
    platform = root["platform"]
    if type(platform) is not str or platform not in ("android", "harmonyos"):
        reject("platform", "$.platform", "v2 supports only android and harmonyos")
    _identifier(root["releaseId"], "$.releaseId")
    _sha256(root["releaseManifestSha256"], "$.releaseManifestSha256")
    _sha256(root["targetSha256"], "$.targetSha256")
    runner = _exact(root["runner"], ("sha256", "architecture"), "$.runner", "runner-fields")
    runner_sha256 = _sha256(runner["sha256"], "$.runner.sha256")
    if runner["architecture"] != "arm64":
        reject("runner-architecture", "$.runner.architecture", "runner must be arm64")
    artifacts = root["artifacts"]
    if not isinstance(artifacts, list) or len(artifacts) != 1:
        reject("standard-artifact", "$.artifacts", "expected one Standard artifact")
    path = "$.artifacts[0]"
    item = _exact(
        artifacts[0],
        ("manifestArtifact", "membership", "deviceRun"),
        path,
        "artifact-fields",
    )
    artifact = _manifest_artifact(
        item["manifestArtifact"], platform, path + ".manifestArtifact"
    )
    membership, suffix = _membership(
        item["membership"], platform, artifact["sha256"], path + ".membership"
    )
    expected_file = "artifacts/%s/superconnect-standard-%s%s" % (
        platform,
        artifact["sha256"],
        suffix,
    )
    if artifact["file"] != expected_file:
        reject(
            "content-addressed-artifact",
            path + ".manifestArtifact.file",
            "path differs from platform, Standard edition, hash, or outer form",
        )
    _device_run(
        item["deviceRun"],
        platform,
        membership["memberSha256"],
        runner_sha256,
        path + ".deviceRun",
    )
    return root


def build_evidence(
    *,
    platform: str,
    release_id: str,
    release_manifest_sha256: str,
    target_sha256: str,
    runner_sha256: str,
    manifest_artifact: Dict[str, Any],
    membership: Dict[str, Any],
    device_run: Dict[str, Any],
) -> Dict[str, Any]:
    """Build and validate the common Android/Harmony evidence document."""

    document = {
        "contract": dict(CONTRACT),
        "bindingScope": BINDING_SCOPE,
        "platform": platform,
        "releaseId": release_id,
        "releaseManifestSha256": release_manifest_sha256,
        "targetSha256": target_sha256,
        "runner": {"sha256": runner_sha256, "architecture": "arm64"},
        "artifacts": [{
            "manifestArtifact": manifest_artifact,
            "membership": membership,
            "deviceRun": device_run,
        }],
    }
    return validate_evidence(document)


def publish_evidence(
    document: Any,
    output: Path,
    *,
    before_publish: Callable[[], None] | None = None,
) -> Dict[str, Any]:
    """Validate and atomically publish one canonical evidence JSON line."""

    accepted = validate_evidence(document)
    try:
        encoded = (json.dumps(
            accepted, ensure_ascii=False, allow_nan=False,
            separators=(",", ":"), sort_keys=True,
        ) + "\n").encode("utf-8")
    except (TypeError, ValueError, UnicodeError) as error:
        reject("evidence-json", "$", str(error))
    try:
        with PreparedPublication(Path(output), encoded) as publication:
            if before_publish is not None:
                before_publish()
            publication.publish()
    except ProductPublishError as error:
        raise MobileProductBehaviorError(error.code, error.path, error.detail) from error
    return accepted


def load_evidence(path: Path) -> Dict[str, Any]:
    """Load one bounded single-open file snapshot and apply semantic acceptance."""

    try:
        snapshot = read_json_snapshot(
            Path(path), MAX_EVIDENCE_BYTES, "evidence-missing"
        )
    except ProductPathError as error:
        raise MobileProductBehaviorError(error.code, error.path, error.detail) from error
    return parse_evidence_bytes(snapshot.data)


__all__ = [
    "ANDROID_KIND",
    "BINDING_SCOPE",
    "CONTRACT",
    "MAX_EVIDENCE_BYTES",
    "MAX_RUN_ENVELOPE_BYTES",
    "MobileProductBehaviorError",
    "build_evidence",
    "load_evidence",
    "parse_evidence_bytes",
    "parse_run_envelope_bytes",
    "publish_evidence",
    "validate_evidence",
    "validate_run_envelope",
]
