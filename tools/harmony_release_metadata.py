#!/usr/bin/env python3
"""Fail-closed normalization for metadata emitted by Harmony Hvigor archives."""

from __future__ import annotations

from typing import Any, Callable, Dict, NoReturn, Sequence, Tuple


class HarmonyReleaseArtifactError(Exception):
    def __init__(self, code: str, detail: str) -> None:
        super().__init__(detail)
        self.code = code
        self.detail = detail


def reject(code: str, detail: str) -> NoReturn:
    raise HarmonyReleaseArtifactError(code, detail)


_MISSING = object()


def _string(value: Any, label: str) -> str:
    if not isinstance(value, str) or not value or value != value.strip():
        reject("metadata-invalid", "%s must be a trimmed non-empty string" % label)
    return value


def _positive_decimal(value: Any, label: str) -> str:
    if isinstance(value, bool):
        reject("metadata-invalid", "%s must be a positive decimal" % label)
    if isinstance(value, int):
        if value < 1:
            reject("metadata-invalid", "%s must be positive" % label)
        return str(value)
    raw = _string(value, label)
    if not raw.isdecimal() or raw.startswith("0"):
        reject("metadata-invalid", "%s must be a canonical positive decimal" % label)
    return raw


def _device_types(value: Any, label: str) -> Tuple[str, ...]:
    if not isinstance(value, list) or not value:
        reject("metadata-invalid", "%s must be a non-empty array" % label)
    result = tuple(_string(item, "%s[]" % label) for item in value)
    if len(set(result)) != len(result):
        reject("metadata-invalid", "%s must not contain duplicates" % label)
    return tuple(sorted(result))


def _nested_object(value: Dict[str, Any], key: str, label: str) -> Dict[str, Any]:
    if key not in value:
        return {}
    nested = value[key]
    if not isinstance(nested, dict):
        reject("metadata-invalid", "%s.%s must be an object" % (label, key))
    return nested


def _coalesced(
    candidates: Sequence[Tuple[str, Any]],
    label: str,
    normalize: Callable[[Any, str], Any],
) -> Any:
    present = [(source, raw) for source, raw in candidates if raw is not _MISSING]
    if not present:
        return normalize(None, label)
    normalized = [
        normalize(raw, "%s.%s" % (label, source)) for source, raw in present
    ]
    if any(item != normalized[0] for item in normalized[1:]):
        reject("metadata-mismatch", "%s has conflicting representations" % label)
    return normalized[0]


def _installed(value: Any, label: str) -> bool:
    if value is not True:
        reject("module-identity", "%s must be true" % label)
    return True


def _not_installation_free(value: Any, label: str) -> bool:
    if value is not False:
        reject("module-identity", "%s must be false" % label)
    return False


def _app_metadata(
    value: Any, label: str, *, require_debug: bool
) -> Dict[str, Any]:
    if not isinstance(value, dict):
        reject("metadata-invalid", "%s must be an object" % label)
    nested = _nested_object(value, "version", label)
    debug = value.get("debug", _MISSING)
    if require_debug and not isinstance(debug, bool):
        reject("metadata-invalid", "%s.debug must be an explicit boolean" % label)
    if debug is not _MISSING and not isinstance(debug, bool):
        reject("metadata-invalid", "%s.debug must be a boolean when present" % label)
    bundle_type = value.get("bundleType", _MISSING)
    if bundle_type is not _MISSING and _string(bundle_type, "%s.bundleType" % label) != "app":
        reject("bundle-identity", "%s.bundleType must be app" % label)
    return {
        "bundleId": _string(value.get("bundleName"), "%s.bundleName" % label),
        "version": _coalesced(
            (("versionName", value.get("versionName", _MISSING)),
             ("version.name", nested.get("name", _MISSING))),
            "%s.version" % label,
            _string,
        ),
        "versionCode": _coalesced(
            (("versionCode", value.get("versionCode", _MISSING)),
             ("version.code", nested.get("code", _MISSING))),
            "%s.versionCode" % label,
            _positive_decimal,
        ),
        "build": _coalesced(
            (("buildVersion", value.get("buildVersion", _MISSING)),
             ("version.build", nested.get("build", _MISSING)),
             ("version.buildVersion", nested.get("buildVersion", _MISSING))),
            "%s.build" % label,
            _string,
        ),
        "debug": None if debug is _MISSING else debug,
    }


def _module_metadata(value: Any, label: str) -> Dict[str, Any]:
    if not isinstance(value, dict):
        reject("metadata-invalid", "%s must be an object" % label)
    distro = _nested_object(value, "distro", label)
    delivery = _coalesced(
        (("deliveryWithInstall", value.get("deliveryWithInstall", _MISSING)),
         ("distro.deliveryWithInstall", distro.get("deliveryWithInstall", _MISSING))),
        "%s.deliveryWithInstall" % label,
        _installed,
    )
    installation_free = (
        ("installationFree", value.get("installationFree", _MISSING)),
        ("distro.installationFree", distro.get("installationFree", _MISSING)),
    )
    if any(raw is not _MISSING for _source, raw in installation_free):
        _coalesced(
            installation_free,
            "%s.installationFree" % label,
            _not_installation_free,
        )
    return {
        "name": _coalesced(
            (("name", value.get("name", _MISSING)),
             ("packageName", value.get("packageName", _MISSING)),
             ("distro.moduleName", distro.get("moduleName", _MISSING))),
            "%s.name" % label,
            _string,
        ),
        "type": _coalesced(
            (("type", value.get("type", _MISSING)),
             ("distro.moduleType", distro.get("moduleType", _MISSING))),
            "%s.type" % label,
            _string,
        ),
        "deviceTypes": _coalesced(
            (("deviceTypes", value.get("deviceTypes", _MISSING)),
             ("deviceType", value.get("deviceType", _MISSING))),
            "%s.deviceTypes" % label,
            _device_types,
        ),
        "deliveryWithInstall": delivery,
    }


def _package_metadata(value: Any, label: str) -> Dict[str, Any]:
    if not isinstance(value, dict):
        reject("metadata-invalid", "%s must be an object" % label)
    return {
        "name": _string(value.get("name"), "%s.name" % label),
        "moduleName": (
            _string(value["moduleName"], "%s.moduleName" % label)
            if "moduleName" in value else None
        ),
        "moduleType": _string(value.get("moduleType"), "%s.moduleType" % label),
        "deviceTypes": _coalesced(
            (("deviceType", value.get("deviceType", _MISSING)),
             ("deviceTypes", value.get("deviceTypes", _MISSING))),
            "%s.deviceTypes" % label,
            _device_types,
        ),
        "deliveryWithInstall": _installed(
            value.get("deliveryWithInstall"), "%s.deliveryWithInstall" % label
        ),
    }


def pack_metadata(document: Dict[str, Any], label: str) -> Dict[str, Any]:
    summary = document.get("summary")
    if not isinstance(summary, dict):
        reject("metadata-invalid", "%s.summary must be an object" % label)
    modules, packages = summary.get("modules"), document.get("packages")
    if not isinstance(modules, list) or len(modules) != 1:
        reject("module-count", "%s must describe exactly one module" % label)
    if not isinstance(packages, list) or len(packages) != 1:
        reject("module-count", "%s must describe exactly one HAP package" % label)
    app = _app_metadata(summary.get("app"), "%s.summary.app" % label, require_debug=False)
    module = _module_metadata(modules[0], "%s.summary.modules[0]" % label)
    package = _package_metadata(packages[0], "%s.packages[0]" % label)
    if ((package["moduleName"] is not None and module["name"] != package["moduleName"])
            or module["type"] != package["moduleType"]):
        reject("metadata-mismatch", "%s module identities differ" % label)
    if module["deviceTypes"] != package["deviceTypes"]:
        reject("metadata-mismatch", "%s module device types differ" % label)
    return {"app": app, "module": module, "package": package}


def hap_metadata(document: Dict[str, Any]) -> Dict[str, Any]:
    return {
        "app": _app_metadata(document.get("app"), "module.json.app", require_debug=True),
        "module": _module_metadata(document.get("module"), "module.json.module"),
    }


def same(left: Dict[str, Any], right: Dict[str, Any], label: str) -> None:
    if left != right:
        reject("metadata-mismatch", "%s metadata differ" % label)


def same_app(left: Dict[str, Any], right: Dict[str, Any], label: str) -> None:
    comparable = ("bundleId", "version", "versionCode", "build")
    if any(left[key] != right[key] for key in comparable):
        reject("metadata-mismatch", "%s metadata differ" % label)
    if (left["debug"] is not None and right["debug"] is not None
            and left["debug"] != right["debug"]):
        reject("metadata-mismatch", "%s debug metadata differ" % label)
