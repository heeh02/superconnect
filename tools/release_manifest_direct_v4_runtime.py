"""Resolve platform-native public Standard Runtime inputs for Direct v4."""

from __future__ import annotations

import base64
import binascii
import hashlib
import json
from functools import lru_cache
from pathlib import Path
from typing import Any, Mapping

from commercial_runtime_sdk_config import validate_config_successor
from release_manifest import load_json, reject, require_keys, require_object, require_string
from release_manifest_direct_v4_files import stable_small_bytes


ROOT = Path(__file__).resolve().parents[1]
SDK_PIN = ROOT / "commercial/sdk/source-v2.json"
SDK_PACKAGE_SET = ROOT / "commercial/sdk/package-set-v2.json"
SDK_CONFIG_SUCCESSOR = ROOT / "commercial/sdk/config-successor-v2.json"
LEGACY_SDK_CONFIG_SUCCESSOR = ROOT / "commercial/sdk/config-successor-v1.json"
MAX_RUNTIME_BYTES = 16 * 1024
RUNTIME_ORIGIN = "https://commercial.geminihe.org"
RUNTIME_KEY_ID = "commercial-superconnect-production-1"
RUNTIME_PUBLIC_KEY = (
    "BMDUeXxJRgRWAnLKAh348RX-HjozXhc4mALIspf0IkbUMdhGdaK__N4FoxJTekGivL2Ga1ssC4mSZf9FnnwN_WI"
)
RUNTIME_KEY_VERIFY_FROM = 1
RUNTIME_KEY_VERIFY_UNTIL = 4102444800
RUNTIME_KINDS = {
    "macos": "macos-commercial-direct-files",
    "windows": "windows-commercial-runtime-files",
    "android": "android-commercial-direct-inputs",
}
INPUT_NAMES = {
    "macos": ("licenseConfig", "runtimeConfig"),
    "windows": ("config", "trust"),
    "android": ("runtimeConfig", "resources"),
}
INPUT_STEMS = {
    "macos": {
        "licenseConfig": "commercial-license-config",
        "runtimeConfig": "commercial-runtime-config",
    },
    "windows": {
        "config": "commercial-runtime-config",
        "trust": "commercial-runtime-trust-config",
    },
    "android": {
        "runtimeConfig": "commercial-runtime-config",
        "resources": "compiled-runtime-resources",
    },
}
ARTIFACT_BINDINGS = {
    "macos": {
        "licenseConfig": {
            "kind": "bundle-resource",
            "path": "Superconnect.app/Contents/Resources/commercial-license-config.json",
            "comparison": "exact-bytes",
        },
        "runtimeConfig": {
            "kind": "bundle-resource",
            "path": "Superconnect.app/Contents/Resources/commercial-runtime-config.json",
            "comparison": "exact-bytes",
        }
    },
    "windows": {
        "config": {
            "kind": "executable-adjacent-file",
            "anchor": "superconnect.exe",
            "path": "commercial-runtime-config.json",
            "comparison": "exact-bytes",
        },
        "trust": {
            "kind": "executable-adjacent-file",
            "anchor": "superconnect.exe",
            "path": "commercial-runtime-trust-config.json",
            "comparison": "exact-bytes",
        },
    },
    "android": {
        "runtimeConfig": {
            "kind": "android-asset",
            "path": "assets/commercial-runtime-config.json",
            "comparison": "exact-bytes",
        },
        "resources": {
            "kind": "android-compiled-resources",
            "package": "com.superconnect.receiver",
            "names": [
                "sc_commercial_runtime_service_origin",
                "sc_commercial_runtime_license_issuer",
                "sc_commercial_runtime_license_key_id",
                "sc_commercial_runtime_license_public_key",
            ],
            "comparison": "decoded-values",
        }
    },
}


@lru_cache(maxsize=1)
def direct_operator_configs() -> dict[str, dict[str, Any]]:
    pin = require_object(load_json(SDK_PIN, "sdk-pin-missing"), "$.sdkPin")
    package_set = require_object(
        load_json(SDK_PACKAGE_SET, "sdk-package-set-missing"), "$.sdkPackageSet"
    )
    successor = require_object(
        load_json(SDK_CONFIG_SUCCESSOR, "sdk-config-successor-missing"),
        "$.sdkConfigSuccessor",
    )
    try:
        validate_config_successor(successor, pin, package_set)
    except (KeyError, TypeError, ValueError) as error:
        reject(
            "runtime-authority",
            "$.runtime",
            "frozen Commercial Runtime successor is invalid: %s" % error,
        )
    entries = successor.get("directLicenseV2")
    if not isinstance(entries, list):
        reject("runtime-authority", "$.runtime", "Direct successor entries are missing")
    configs = {
        entry.get("platform"): require_object(
            entry.get("operatorConfigs"), "$.runtime.operatorConfigs"
        ).get("production")
        for entry in entries
        if isinstance(entry, dict)
    }
    if set(configs) != {"macos", "android"} or not all(
        isinstance(value, dict) for value in configs.values()
    ):
        reject("runtime-authority", "$.runtime", "Direct successor platform set differs")
    legacy = require_object(
        load_json(LEGACY_SDK_CONFIG_SUCCESSOR, "legacy-sdk-config-successor-missing"),
        "$.legacySdkConfigSuccessor",
    )
    legacy_entries = legacy.get("directDeletionV2")
    if not isinstance(legacy_entries, list):
        reject("runtime-authority", "$.runtime", "Legacy Direct entries are missing")
    windows = [
        entry.get("operatorConfig") for entry in legacy_entries
        if isinstance(entry, dict) and entry.get("platform") == "windows"
    ]
    expected_windows = {
        "contract": "COMMERCIAL-SDK-C-v1",
        "serviceOrigin": RUNTIME_ORIGIN,
        "applicationId": "superconnect",
        "clientTargetId": "superconnect.windows.direct",
        "environment": "production",
        "sdk": {
            "name": "commercial-sdk-c",
            "version": "1.1.0",
            "platform": "windows",
        },
        "trustedHostedFlowOrigins": [RUNTIME_ORIGIN],
    }
    if (legacy.get("contract")
            != "superconnect.commercial-runtime-sdk-config-successor.v1"
            or legacy.get("sdkSourceGitSha")
            != "e68265406e7598a0538956ab6b5d934e10b9a33c"
            or windows != [expected_windows]):
        reject("runtime-authority", "$.runtime", "Deferred Windows Runtime input drifted")
    configs["windows"] = expected_windows
    return configs


def direct_operator_config(platform: str) -> dict[str, Any]:
    try:
        return direct_operator_configs()[platform]
    except KeyError:
        reject("runtime-authority", "$.runtime", "Direct platform is not selected")


def _object(raw: bytes, label: str) -> dict[str, Any]:
    def unique(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                reject("duplicate-key", label, "duplicate Runtime JSON key")
            result[key] = value
        return result

    try:
        return require_object(
            json.loads(raw.decode("utf-8"), object_pairs_hook=unique), label
        )
    except (UnicodeError, json.JSONDecodeError) as error:
        reject("runtime-json", label, str(error))


def _decode_key(value: Any, path: str) -> tuple[str, str]:
    encoded = require_string(value, path)
    try:
        padding = "=" * ((4 - len(encoded) % 4) % 4)
        decoded = base64.urlsafe_b64decode(encoded + padding)
    except (ValueError, binascii.Error):
        reject("runtime-selection", path, "public key is not canonical base64url")
    if (
        len(decoded) != 65
        or decoded[0] != 0x04
        or base64.urlsafe_b64encode(decoded).decode("ascii").rstrip("=") != encoded
    ):
        reject("runtime-selection", path, "expected one uncompressed P-256 public key")
    return encoded, hashlib.sha256(decoded).hexdigest()


def runtime_inputs(runtime: Mapping[str, Any], platform: str) -> dict[str, Any]:
    return {name: runtime[name] for name in INPUT_NAMES[platform]}


def _runtime_file(
    descriptor: Mapping[str, Any], path: Path, platform: str, name: str
) -> dict[str, Any]:
    raw, digest, size = stable_small_bytes(path, "runtime-hash", MAX_RUNTIME_BYTES)
    if (digest, size) != (descriptor["sha256"], descriptor["sizeBytes"]):
        reject("runtime-hash", "$.runtime." + name, "Runtime bytes or size changed")
    expected = "runtime/%s/%s-%s.json" % (
        platform,
        INPUT_STEMS[platform][name],
        digest,
    )
    if descriptor["file"] != expected:
        reject(
            "runtime-identity",
            "$.runtime." + name + ".file",
            "Runtime input path must match its native role and content hash",
        )
    return _object(raw, "$.runtime." + name)


def _mac_license(value: Any) -> tuple[dict[str, Any], list[dict[str, str]]]:
    owner = require_object(value, "$.runtime.licenseConfig")
    require_keys(
        owner,
        (
            "contract", "environment", "issuer", "audience", "refreshUrl",
            "checkoutUrl", "verificationKeys",
        ),
        "$.runtime.licenseConfig",
    )
    keys = owner["verificationKeys"]
    if not isinstance(keys, list) or len(keys) != 1:
        reject("runtime-selection", "$.runtime.licenseConfig.verificationKeys", "expected the current Mac production key")
    key = require_object(keys[0], "$.runtime.licenseConfig.verificationKeys[0]")
    require_keys(key, ("kid", "publicKeySEC1Base64URL"), "$.runtime.licenseConfig.verificationKeys[0]")
    encoded, digest = _decode_key(
        key["publicKeySEC1Base64URL"],
        "$.runtime.licenseConfig.verificationKeys[0].publicKeySEC1Base64URL",
    )
    expected = {
        "contract": "superconnect.mac-commercial-license-config.v1",
        "environment": "PRODUCTION",
        "issuer": RUNTIME_ORIGIN,
        "audience": "com.superconnect.mac",
        "refreshUrl": RUNTIME_ORIGIN + "/v1/tenants/superconnect/grants/refresh",
        "checkoutUrl": RUNTIME_ORIGIN + "/v1/checkout/paddle",
        "verificationKeys": [
            {"kid": RUNTIME_KEY_ID, "publicKeySEC1Base64URL": RUNTIME_PUBLIC_KEY}
        ],
    }
    if owner != expected or encoded != RUNTIME_PUBLIC_KEY:
        reject("runtime-selection", "$.runtime.licenseConfig", "Mac license config differs from the approved Direct production authority")
    return expected, [{"keyId": RUNTIME_KEY_ID, "publicKeySha256": digest}]


def _mac_runtime(value: Any) -> tuple[dict[str, Any], list[dict[str, str]]]:
    owner = require_object(value, "$.runtime.runtimeConfig")
    expected = direct_operator_config("macos")
    require_keys(owner, tuple(expected), "$.runtime.runtimeConfig")
    if owner != expected:
        reject("runtime-selection", "$.runtime.runtimeConfig", "Mac Runtime config differs from the approved Direct production input")
    return expected, _v2_trust_identity(expected, "$.runtime.runtimeConfig")


def _windows_config(value: Any) -> tuple[dict[str, Any], list[dict[str, str]]]:
    owner = require_object(value, "$.runtime.config")
    require_keys(
        owner,
        (
            "contract", "serviceOrigin", "applicationId", "clientTargetId",
            "environment", "sdk", "trustedHostedFlowOrigins",
        ),
        "$.runtime.config",
    )
    expected = direct_operator_config("windows")
    if owner != expected:
        reject("runtime-selection", "$.runtime.config", "Windows Runtime config differs from the production native input")
    return expected, []


def _windows_trust(value: Any) -> tuple[dict[str, Any], list[dict[str, str]]]:
    owner = require_object(value, "$.runtime.trust")
    require_keys(
        owner,
        (
            "contract", "environment", "issuer", "keyId", "audience",
            "verificationKeySEC1Base64URL",
        ),
        "$.runtime.trust",
    )
    encoded, digest = _decode_key(
        owner["verificationKeySEC1Base64URL"],
        "$.runtime.trust.verificationKeySEC1Base64URL",
    )
    expected = {
        "contract": "superconnect.windows-commercial-runtime-trust.v1",
        "environment": "production",
        "issuer": RUNTIME_ORIGIN,
        "keyId": RUNTIME_KEY_ID,
        "audience": "com.superconnect.windows",
        "verificationKeySEC1Base64URL": RUNTIME_PUBLIC_KEY,
    }
    if owner != expected or encoded != RUNTIME_PUBLIC_KEY:
        reject("runtime-selection", "$.runtime.trust", "Windows Runtime trust differs from the production native input")
    return expected, [{"keyId": RUNTIME_KEY_ID, "publicKeySha256": digest}]


def _android_resources(value: Any) -> tuple[dict[str, Any], list[dict[str, str]]]:
    owner = require_object(value, "$.runtime.resources")
    require_keys(owner, ("environment", "purchaseChannel", "resources"), "$.runtime.resources")
    resources = {
        "sc_commercial_runtime_service_origin": RUNTIME_ORIGIN,
        "sc_commercial_runtime_license_issuer": RUNTIME_ORIGIN,
        "sc_commercial_runtime_license_key_id": RUNTIME_KEY_ID,
        "sc_commercial_runtime_license_public_key": RUNTIME_PUBLIC_KEY,
    }
    expected = {
        "environment": "production",
        "purchaseChannel": "approved-direct-apk",
        "resources": resources,
    }
    encoded, digest = _decode_key(
        require_object(owner.get("resources"), "$.runtime.resources.resources").get(
            "sc_commercial_runtime_license_public_key"
        ),
        "$.runtime.resources.resources.sc_commercial_runtime_license_public_key",
    )
    if owner != expected or encoded != RUNTIME_PUBLIC_KEY:
        reject("runtime-selection", "$.runtime.resources", "Android compiled Runtime resources differ from the production Direct APK tuple")
    return expected, [{"keyId": RUNTIME_KEY_ID, "publicKeySha256": digest}]


def _android_runtime(value: Any) -> tuple[dict[str, Any], list[dict[str, str]]]:
    owner = require_object(value, "$.runtime.runtimeConfig")
    expected = direct_operator_config("android")
    require_keys(owner, tuple(expected), "$.runtime.runtimeConfig")
    if owner != expected:
        reject(
            "runtime-selection",
            "$.runtime.runtimeConfig",
            "Android Runtime config differs from the frozen Direct successor",
        )
    return expected, _v2_trust_identity(expected, "$.runtime.runtimeConfig")


def _v2_trust_identity(
    operator: Mapping[str, Any], path: str
) -> list[dict[str, str]]:
    trust = require_object(operator.get("licenseV2Trust"), path + ".licenseV2Trust")
    keys = trust.get("verificationKeys")
    if not isinstance(keys, list) or len(keys) != 1:
        reject("runtime-selection", path + ".licenseV2Trust.verificationKeys",
               "expected one C1-L2 verification key")
    key = require_object(keys[0], path + ".licenseV2Trust.verificationKeys[0]")
    require_keys(
        key,
        ("keyId", "publicKeySec1Base64Url", "verifyFrom", "verifyUntil"),
        path + ".licenseV2Trust.verificationKeys[0]",
    )
    encoded, digest = _decode_key(
        key["publicKeySec1Base64Url"],
        path + ".licenseV2Trust.verificationKeys[0].publicKeySec1Base64Url",
    )
    if (trust.get("tokenType") != "SC-LICENSE-v2"
            or trust.get("issuer") != RUNTIME_ORIGIN
            or trust.get("policyRevision") != 2
            or key != {
                "keyId": RUNTIME_KEY_ID,
                "publicKeySec1Base64Url": RUNTIME_PUBLIC_KEY,
                "verifyFrom": RUNTIME_KEY_VERIFY_FROM,
                "verifyUntil": RUNTIME_KEY_VERIFY_UNTIL,
            }
            or encoded != RUNTIME_PUBLIC_KEY):
        reject("runtime-selection", path + ".licenseV2Trust",
               "C1-L2 Runtime trust differs from the frozen production input")
    return [{"keyId": RUNTIME_KEY_ID, "publicKeySha256": digest}]


def resolve_runtime(
    runtime: Mapping[str, Any], platform: str, paths: Mapping[str, Path],
    *, source_adoption_only: bool = False,
) -> dict[str, Any]:
    if runtime["kind"] != RUNTIME_KINDS[platform] or set(paths) != set(INPUT_NAMES[platform]):
        reject("runtime-selection", "$.runtime", "Runtime inputs differ from the selected native consumer")
    validators = {
        "macos": {
            "licenseConfig": _mac_license,
            "runtimeConfig": _mac_runtime,
        },
        "windows": {"config": _windows_config, "trust": _windows_trust},
        "android": {
            "runtimeConfig": _android_runtime,
            "resources": _android_resources,
        },
    }[platform]
    resolved = {}
    for name in INPUT_NAMES[platform]:
        value = _runtime_file(runtime[name], paths[name], platform, name)
        facts, trust = validators[name](value)
        resolved[name] = {
            **runtime[name],
            "resolved": facts,
            "artifactBinding": ARTIFACT_BINDINGS[platform][name],
            "trustIdentities": trust,
        }
    if platform in {"macos", "android"} and not source_adoption_only:
        reject(
            "runtime-release-authority",
            "$.runtime",
            "SDK 1.3 key window is inspection-only and has no approved release rotation schedule",
        )
    return {"kind": runtime["kind"], "inputs": resolved}
