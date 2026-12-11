"""Inspect frozen Commercial Runtime SDK package bytes and ABI symbols."""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import re
import subprocess

PACKAGE_SET_CONTRACT = "superconnect.commercial-runtime-sdk-package-set.v2"
INSPECTION_CONTRACT = "superconnect.commercial-runtime-sdk-package-inspection.v1"
BUILD_KEYS = {
    "contract", "source", "abi", "target", "macosMinimum", "iosMinimum",
    "toolchain", "nativeTools", "archive", "header", "components",
}

def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def require_keys(value: object, keys: set[str], label: str) -> dict:
    if not isinstance(value, dict) or set(value) != keys:
        raise ValueError(f"{label}-keys")
    return value


def package_file(root: Path, relative: object, label: str) -> Path:
    if not isinstance(relative, str) or not relative or Path(relative).is_absolute():
        raise ValueError(f"package-path:{label}")
    parts = Path(relative).parts
    if any(part in ("", ".", "..") for part in parts):
        raise ValueError(f"package-path:{label}")
    root = root.resolve()
    candidate = root.joinpath(*parts)
    current = candidate
    while current != root:
        if current.is_symlink():
            raise ValueError(f"package-path:{label}")
        current = current.parent
    resolved = candidate.resolve()
    if not resolved.is_relative_to(root) or not candidate.is_file():
        raise ValueError(f"package-path:{label}")
    return candidate


def validate_record(path: Path, record: object, label: str) -> dict:
    record = require_keys(record, {"path", "sha256", "size"}, label)
    if not isinstance(record["sha256"], str) or not re.fullmatch(r"[0-9a-f]{64}", record["sha256"]):
        raise ValueError(f"{label}-sha256")
    if not isinstance(record["size"], int) or record["size"] <= 0:
        raise ValueError(f"{label}-size")
    if sha256(path) != record["sha256"] or path.stat().st_size != record["size"]:
        raise ValueError(label)
    return record


def expected_source(pin: dict) -> dict:
    return {
        "gitSha": pin["sourceGitSha"],
        "cargoLockSha256": pin["cargoLockSha256"],
        "headerSha256": pin["headerSha256"],
        "clean": True,
    }


def expected_abi(pin: dict) -> dict:
    return {
        "version": pin["abiVersion"],
        "runtimeContract": pin["runtimeContract"],
        "runtimeContractsBySdk": pin["runtimeContractsBySdk"],
        "storeContract": pin["storeContract"],
        "directionLicenseContract": pin["directionLicenseContract"],
        "directionSdkVersion": pin["directionSdkVersion"],
        "requiredFunctions": pin["requiredFunctions"],
    }


def validate_pin(pin: object) -> dict:
    keys = {
        "contract", "sourceGitSha", "sourceTreeSha", "authorityGitSha",
        "authorityTreeSha", "package", "abiVersion", "headerPath",
        "headerSha256", "cargoLockSha256", "directionContractPath",
        "directionContractSha256", "packageEvidencePath", "packageEvidenceSha256",
        "inspectionReceiptSha256", "packageContract",
        "runtimeContract", "runtimeContractsBySdk", "storeContract",
        "directionLicenseContract", "directionSdkVersion", "requiredFunctions",
        "publicFunctions", "operatorConfigContract",
    }
    pin = require_keys(pin, keys, "sdk-pin")
    if pin["contract"] != "superconnect.commercial-runtime-sdk-source.v2":
        raise ValueError("sdk-pin-contract")
    for field, width in (
        ("sourceGitSha", 40), ("sourceTreeSha", 40), ("authorityGitSha", 40),
        ("authorityTreeSha", 40), ("headerSha256", 64),
        ("cargoLockSha256", 64), ("directionContractSha256", 64),
        ("packageEvidenceSha256", 64), ("inspectionReceiptSha256", 64),
    ):
        if not isinstance(pin[field], str) or not re.fullmatch(rf"[0-9a-f]{{{width}}}", pin[field]):
            raise ValueError(f"sdk-pin-{field}")
    if (pin["package"] != "commercial-sdk-ffi"
            or pin["headerPath"] != "crates/commercial-sdk-ffi/include/commercial_sdk.h"
            or pin["directionContractPath"]
            != "contracts/superconnect-direction-entitlement-v2.json"
            or pin["packageEvidencePath"]
            != "evidence/superconnect-direction-sdk-v2-package-20260914.json"
            or pin["packageContract"] != "COMMERCIAL-NATIVE-SDK-PACKAGE-v1"
            or pin["runtimeContract"] != "COMMERCIAL-RUNTIME-v1"
            or pin["runtimeContractsBySdk"] != {
                "1.0.0": "COMMERCIAL-RUNTIME-v1",
                "1.1.0": "COMMERCIAL-RUNTIME-v2",
                "1.2.0": "COMMERCIAL-RUNTIME-v3",
                "1.3.0": "COMMERCIAL-RUNTIME-v3",
            }
            or pin["storeContract"] != "COMMERCIAL-RUNTIME-v3"
            or pin["directionLicenseContract"] != "SC-LICENSE-v2"
            or pin["directionSdkVersion"] != "1.3.0"
            or pin["operatorConfigContract"] != "COMMERCIAL-SDK-C-v1"
            or pin["abiVersion"] != 1 or not isinstance(pin["requiredFunctions"], list)
            or not isinstance(pin["publicFunctions"], list)):
        raise ValueError("sdk-pin-abi")
    if (len(pin["requiredFunctions"]) != len(set(pin["requiredFunctions"]))
            or len(pin["publicFunctions"]) != len(set(pin["publicFunctions"]))
            or not set(pin["requiredFunctions"]).issubset(pin["publicFunctions"])):
        raise ValueError("sdk-pin-functions")
    for function in pin["publicFunctions"]:
        if not isinstance(function, str) or not re.fullmatch(r"sc_[a-z0-9_]+_v[12]", function):
            raise ValueError("sdk-pin-functions")
    return pin


def validate_header_functions(header: Path, pin: dict) -> None:
    source = header.read_text()
    for function in pin["publicFunctions"]:
        if re.search(rf"\b{re.escape(function)}\s*\(", source) is None:
            raise ValueError(f"header-function-missing:{function}")


def inspect_package_set(package_root: Path, pin: object, package_set: object,
                        symbol_tool: Path, package_ids: set[str] | None = None) -> dict:
    pin = validate_pin(pin)
    package_set = require_keys(
        package_set, {"contract", "source", "abi", "operatorConfig", "packages"},
        "package-set",
    )
    if package_set["contract"] != PACKAGE_SET_CONTRACT:
        raise ValueError("package-set-contract")
    if package_set["source"] != expected_source(pin):
        raise ValueError("package-set-source")
    if package_set["abi"] != expected_abi(pin):
        raise ValueError("package-set-abi")
    operator = require_keys(
        package_set["operatorConfig"],
        {"contract", "requiredFields", "injectedFields", "forbiddenStaticFields",
         "missingOrInvalid"},
        "package-set-operator-config",
    )
    if operator != {
        "contract": pin["operatorConfigContract"],
        "requiredFields": [
            "contract", "serviceOrigin", "applicationId", "clientTargetId",
            "environment", "sdk", "trustedHostedFlowOrigins", "licenseV2Trust",
        ],
        "injectedFields": ["device"],
        "forbiddenStaticFields": ["device"],
        "missingOrInvalid": "fail-locked",
    }:
        raise ValueError("package-set-operator-config")
    if not isinstance(package_set["packages"], list) or not package_set["packages"]:
        raise ValueError("package-set-packages")
    symbol_tool = symbol_tool.resolve()
    if not symbol_tool.is_file() or not os.access(symbol_tool, os.X_OK):
        raise ValueError("package-symbol-tool")
    selected = package_ids or {
        item.get("id") for item in package_set["packages"] if isinstance(item, dict)
    }
    if not selected or not all(isinstance(item, str) for item in selected):
        raise ValueError("package-selection")
    seen: set[str] = set()
    receipts: list[dict] = []
    entry_keys = {
        "id", "platform", "adoption", "target", "buildJson", "archive", "header",
        "macosMinimum", "iosMinimum", "components", "requiredNativeToolFields",
        "nativeToolValues",
    }
    for raw_entry in package_set["packages"]:
        entry = require_keys(raw_entry, entry_keys, "package-entry")
        identifier = entry["id"]
        if not isinstance(identifier, str) or not re.fullmatch(r"[a-z0-9-]+", identifier):
            raise ValueError("package-id")
        if identifier in seen:
            raise ValueError("package-id-duplicate")
        seen.add(identifier)
        if identifier not in selected:
            continue
        if entry["adoption"] not in ("IMPLEMENT", "DEFERRED"):
            raise ValueError("package-adoption")
        package = package_root / identifier
        if package.is_symlink() or not package.is_dir():
            raise ValueError(f"package-path:{identifier}")
        build_path = package_file(package, "build.json", f"{identifier}:build-json")
        build_record = require_keys(entry["buildJson"], {"sha256", "size"}, "package-build-json")
        if (not isinstance(build_record["sha256"], str)
                or not re.fullmatch(r"[0-9a-f]{64}", build_record["sha256"])
                or not isinstance(build_record["size"], int)
                or build_record["size"] <= 0
                or sha256(build_path) != build_record["sha256"]
                or build_path.stat().st_size != build_record["size"]):
            raise ValueError(f"package-build-json:{identifier}")
        if build_path.stat().st_size > 64 * 1024:
            raise ValueError(f"package-build-json-size:{identifier}")
        build = require_keys(json.loads(build_path.read_text()), BUILD_KEYS, "package-build")
        if build["contract"] != pin["packageContract"]:
            raise ValueError(f"package-contract:{identifier}")
        if build["source"] != expected_source(pin):
            raise ValueError(f"package-source:{identifier}")
        if build["abi"] != expected_abi(pin):
            raise ValueError(f"package-abi:{identifier}")
        for field in ("target", "macosMinimum", "iosMinimum", "components"):
            if build[field] != entry[field]:
                raise ValueError(f"package-metadata:{identifier}:{field}")
        archive_record = require_keys(entry["archive"], {"path", "sha256", "size"}, "package-archive")
        header_record = require_keys(entry["header"], {"path", "sha256", "size"}, "package-header")
        if build["archive"] != archive_record or build["header"] != header_record:
            raise ValueError(f"package-file-record:{identifier}")
        archive = package_file(package, archive_record["path"], f"{identifier}:archive")
        header = package_file(package, header_record["path"], f"{identifier}:header")
        validate_record(archive, archive_record, f"package-archive:{identifier}")
        validate_record(header, header_record, f"package-header:{identifier}")
        if header_record["sha256"] != pin["headerSha256"]:
            raise ValueError(f"package-header-pin:{identifier}")
        validate_header_functions(header, pin)
        native_tools = build["nativeTools"] or {}
        required_native = entry["requiredNativeToolFields"]
        if (not isinstance(native_tools, dict) or not isinstance(required_native, list)
                or not all(isinstance(field, str) and field in native_tools
                           for field in required_native)):
            raise ValueError(f"package-native-tools:{identifier}")
        native_values = entry["nativeToolValues"]
        if (not isinstance(native_values, dict)
                or any(native_tools.get(field) != value for field, value in native_values.items())):
            raise ValueError(f"package-native-tool-value:{identifier}")
        toolchain = build["toolchain"]
        if (not isinstance(toolchain, dict)
                or not all(field in toolchain for field in ("rustc", "cargo", "installedTargets"))
                or not isinstance(toolchain["installedTargets"], list)):
            raise ValueError(f"package-toolchain:{identifier}")
        components = entry["components"]
        if not isinstance(components, list) or not components:
            raise ValueError(f"package-components:{identifier}")
        symbol_runs: list[tuple[str, list[str]]] = []
        if len(components) == 1:
            symbol_runs.append((components[0]["target"], []))
        else:
            architectures = {
                "aarch64-apple-darwin": "arm64",
                "x86_64-apple-darwin": "x86_64",
            }
            if entry["target"] != "apple-universal" or any(
                    component.get("target") not in architectures for component in components):
                raise ValueError(f"package-symbol-architecture:{identifier}")
            symbol_runs.extend(
                (component["target"], [f"--arch={architectures[component['target']]}"])
                for component in components
            )
        symbol_components: list[dict] = []
        for component_target, architecture_args in symbol_runs:
            result = subprocess.run(
                [str(symbol_tool), *architecture_args, "--defined-only", "--extern-only",
                 str(archive)], capture_output=True, text=True,
            )
            if result.returncode != 0:
                raise ValueError(f"package-symbol-tool-failed:{identifier}:{component_target}")
            symbols: list[str] = []
            for function in pin["publicFunctions"]:
                matches = re.findall(
                    rf"(?m)(?:^|\s)_?{re.escape(function)}(?:$|\s)", result.stdout
                )
                if not matches:
                    raise ValueError(
                        f"package-symbol-missing:{identifier}:{component_target}:{function}"
                    )
                if len(matches) != 1:
                    raise ValueError(
                        f"package-symbol-count:{identifier}:{component_target}:{function}"
                    )
                symbols.append(function)
            symbol_components.append({"target": component_target, "symbols": symbols})
        receipts.append({
            "id": identifier,
            "platform": entry["platform"],
            "adoption": entry["adoption"],
            "target": entry["target"],
            "buildJsonSha256": build_record["sha256"],
            "archive": archive_record,
            "header": header_record,
            "symbols": pin["publicFunctions"],
            "symbolComponents": symbol_components,
        })
    unknown = selected - seen
    if unknown:
        raise ValueError(f"package-selection-unknown:{','.join(sorted(unknown))}")
    return {
        "contract": INSPECTION_CONTRACT,
        "sourceGitSha": pin["sourceGitSha"],
        "abiVersion": pin["abiVersion"],
        "runtimeContract": pin["runtimeContract"],
        "selectedRuntimeContract": pin["runtimeContractsBySdk"][pin["directionSdkVersion"]],
        "storeContract": pin["storeContract"],
        "directionLicenseContract": pin["directionLicenseContract"],
        "directionSdkVersion": pin["directionSdkVersion"],
        "operatorConfigContract": pin["operatorConfigContract"],
        "symbolTool": {"path": str(symbol_tool), "sha256": sha256(symbol_tool)},
        "packages": receipts,
    }
