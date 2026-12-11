#!/usr/bin/env python3
"""Create and verify Superconnect release-manifest v1 with only the Python standard library."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sys
import tempfile
from pathlib import Path, PurePosixPath
from typing import Any, Dict, Iterable, List, NoReturn, Optional, Sequence, Tuple


CONTRACT_NAME = "superconnect.release-manifest"
CONTRACT_VERSION = 1
CURRENT_CORE_ABI = 1
CURRENT_PROTOCOL = {"frame": 1, "auth": "SC-AUTH-v1", "capability": 1}
PLATFORMS = {"macos", "harmonyos", "android", "windows"}
ROLES = {"sender", "receiver"}
EDITIONS = {"free", "vip"}
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
GIT_SHA_RE = re.compile(r"^[0-9a-f]{40}([0-9a-f]{24})?$")
UTC_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")
IDENTIFIER_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:+-]*$")


class ReleaseManifestError(Exception):
    def __init__(self, code: str, path: str, detail: str) -> None:
        super().__init__(detail)
        self.code = code
        self.path = path
        self.detail = detail


def reject(code: str, path: str, detail: str) -> NoReturn:
    raise ReleaseManifestError(code, path, detail)


def load_json(path: Path, missing_code: str = "manifest-missing") -> Any:
    def unique_object(pairs: Sequence[Tuple[str, Any]]) -> Dict[str, Any]:
        result: Dict[str, Any] = {}
        for key, value in pairs:
            if key in result:
                reject("duplicate-key", "$", "duplicate JSON key: %s" % key)
            result[key] = value
        return result

    try:
        with path.open("r", encoding="utf-8") as source:
            return json.load(source, object_pairs_hook=unique_object)
    except ReleaseManifestError:
        raise
    except FileNotFoundError:
        reject(missing_code, "$", "JSON file does not exist")
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        reject("manifest-unreadable", "$", str(error))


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


def require_string(value: Any, path: str, identifier: bool = False) -> str:
    if not isinstance(value, str) or not value.strip() or value != value.strip():
        reject("type", path, "expected trimmed non-empty string")
    if identifier and not IDENTIFIER_RE.fullmatch(value):
        reject("identifier", path, "expected portable identifier")
    return value


def require_positive_int(value: Any, path: str) -> int:
    if isinstance(value, bool) or not isinstance(value, int) or value < 1:
        reject("type", path, "expected positive integer")
    return value


def require_sorted_strings(value: Any, path: str, allowed: Optional[Iterable[str]] = None,
                           nonempty: bool = True) -> List[str]:
    if not isinstance(value, list) or (nonempty and not value):
        reject("type", path, "expected %sarray" % ("non-empty " if nonempty else ""))
    items = [require_string(item, "%s[%d]" % (path, index), identifier=True)
             for index, item in enumerate(value)]
    if len(set(items)) != len(items):
        reject("duplicate-value", path, "values must be unique")
    if items != sorted(items):
        reject("canonical-order", path, "values must be sorted")
    if allowed is not None and not set(items).issubset(set(allowed)):
        reject("enum", path, "unsupported value")
    return items


def normalize_strings(value: Any, path: str, allowed: Optional[Iterable[str]] = None,
                      nonempty: bool = True) -> List[str]:
    if not isinstance(value, list) or (nonempty and not value):
        reject("type", path, "expected %sarray" % ("non-empty " if nonempty else ""))
    items = [require_string(item, "%s[%d]" % (path, index), identifier=True)
             for index, item in enumerate(value)]
    if len(set(items)) != len(items):
        reject("duplicate-value", path, "values must be unique")
    if allowed is not None and not set(items).issubset(set(allowed)):
        reject("enum", path, "unsupported value")
    return sorted(items)


def require_relative_file(value: Any, path: str) -> str:
    raw = require_string(value, path)
    candidate = PurePosixPath(raw)
    if candidate.is_absolute() or raw != candidate.as_posix() or ".." in candidate.parts:
        reject("artifact-path", path, "artifact path must be normalized and relative")
    if any(part in ("", ".") for part in candidate.parts):
        reject("artifact-path", path, "artifact path contains an empty component")
    return raw


def _tree_hash(directory: Path) -> str:
    digest = hashlib.sha256(b"superconnect-artifact-tree-v1\0")
    entries = sorted(directory.rglob("*"), key=lambda item: item.relative_to(directory).as_posix())
    for entry in entries:
        if entry.is_symlink():
            reject("artifact-symlink", "$.artifacts", "artifact trees cannot contain symlinks")
        relative = entry.relative_to(directory).as_posix().encode("utf-8")
        if entry.is_dir():
            digest.update(b"D")
            digest.update(len(relative).to_bytes(8, "big"))
            digest.update(relative)
            continue
        if not entry.is_file():
            reject("artifact-type", "$.artifacts", "artifact tree contains a special file")
        digest.update(b"F")
        digest.update(len(relative).to_bytes(8, "big"))
        digest.update(relative)
        digest.update(entry.stat().st_size.to_bytes(8, "big"))
        with entry.open("rb") as source:
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(chunk)
    return digest.hexdigest()


def hash_artifact(path: Path) -> Tuple[str, str]:
    if path.is_symlink():
        reject("artifact-symlink", "$.artifacts", "artifact cannot be a symlink")
    if path.is_file():
        digest = hashlib.sha256()
        with path.open("rb") as source:
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(chunk)
        return "file", digest.hexdigest()
    if path.is_dir():
        return "directory", _tree_hash(path)
    reject("artifact-missing", "$.artifacts", "artifact file does not exist")


def manifest_sha256(path: Path) -> str:
    digest = hashlib.sha256()
    try:
        with path.open("rb") as source:
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(chunk)
    except FileNotFoundError:
        reject("manifest-missing", "$", "release manifest does not exist")
    except OSError as error:
        reject("manifest-unreadable", "$", str(error))
    return digest.hexdigest()


def _release(value: Any) -> Dict[str, Any]:
    release = require_object(value, "$.release")
    require_keys(release, ("id", "gitSha", "dirty", "createdAtUtc", "version", "build"),
                 "$.release")
    release_id = require_string(release["id"], "$.release.id", identifier=True)
    git_sha = require_string(release["gitSha"], "$.release.gitSha")
    if not GIT_SHA_RE.fullmatch(git_sha):
        reject("git-sha", "$.release.gitSha", "expected lowercase 40- or 64-character git object id")
    if release["dirty"] is not False:
        reject("git-dirty", "$.release.dirty", "release manifests require a clean source tree")
    created = require_string(release["createdAtUtc"], "$.release.createdAtUtc")
    if not UTC_RE.fullmatch(created):
        reject("timestamp", "$.release.createdAtUtc", "expected second-precision UTC timestamp")
    return {
        "id": release_id,
        "gitSha": git_sha,
        "dirty": False,
        "createdAtUtc": created,
        "version": require_string(release["version"], "$.release.version", identifier=True),
        "build": require_string(release["build"], "$.release.build", identifier=True),
    }


def _compatibility(value: Any) -> Dict[str, Any]:
    compatibility = require_object(value, "$.compatibility")
    require_keys(compatibility, ("companionCompatibilityId", "coreAbi", "protocol"),
                 "$.compatibility")
    core_abi = require_positive_int(compatibility["coreAbi"], "$.compatibility.coreAbi")
    if core_abi != CURRENT_CORE_ABI:
        reject("core-abi", "$.compatibility.coreAbi", "expected active core ABI v1")
    protocol = require_object(compatibility["protocol"], "$.compatibility.protocol")
    require_keys(protocol, CURRENT_PROTOCOL.keys(), "$.compatibility.protocol")
    normalized_protocol = {
        "frame": require_positive_int(protocol["frame"], "$.compatibility.protocol.frame"),
        "auth": require_string(protocol["auth"], "$.compatibility.protocol.auth"),
        "capability": require_positive_int(
            protocol["capability"], "$.compatibility.protocol.capability"
        ),
    }
    if normalized_protocol != CURRENT_PROTOCOL:
        reject("protocol-version", "$.compatibility.protocol", "unsupported protocol contract")
    return {
        "companionCompatibilityId": require_string(
            compatibility["companionCompatibilityId"],
            "$.compatibility.companionCompatibilityId",
            identifier=True,
        ),
        "coreAbi": core_abi,
        "protocol": normalized_protocol,
    }


def _artifact_metadata(raw: Any, path: str, release: Dict[str, Any], canonical: bool) -> Dict[str, Any]:
    artifact = require_object(raw, path)
    common = ("name", "file", "platform", "roles", "edition", "bundleId", "version", "build",
              "capabilities", "privateMarkers")
    require_keys(artifact, common + (("kind", "sha256") if canonical else ()), path)
    platform = require_string(artifact["platform"], path + ".platform", identifier=True)
    if platform not in PLATFORMS:
        reject("platform", path + ".platform", "unsupported release platform")
    edition = require_string(artifact["edition"], path + ".edition", identifier=True)
    if edition not in EDITIONS:
        reject("edition", path + ".edition", "expected free or vip")
    roles = (require_sorted_strings if canonical else normalize_strings)(
        artifact["roles"], path + ".roles", ROLES
    )
    capabilities = (require_sorted_strings if canonical else normalize_strings)(
        artifact["capabilities"], path + ".capabilities"
    )
    markers = (require_sorted_strings if canonical else normalize_strings)(
        artifact["privateMarkers"], path + ".privateMarkers", nonempty=False
    )
    if edition == "free" and markers:
        reject("free-private-marker", path + ".privateMarkers", "Free must contain no private marker")
    if edition == "vip" and not markers:
        reject("vip-private-marker", path + ".privateMarkers", "VIP must retain a private marker")
    version = require_string(artifact["version"], path + ".version", identifier=True)
    build = require_string(artifact["build"], path + ".build", identifier=True)
    if version != release["version"] or build != release["build"]:
        reject("artifact-version", path, "artifact version/build differs from release")
    result = {
        "name": require_string(artifact["name"], path + ".name", identifier=True),
        "file": require_relative_file(artifact["file"], path + ".file"),
        "platform": platform,
        "roles": roles,
        "edition": edition,
        "bundleId": require_string(artifact["bundleId"], path + ".bundleId", identifier=True),
        "version": version,
        "build": build,
        "capabilities": capabilities,
        "privateMarkers": markers,
    }
    if canonical:
        kind = require_string(artifact["kind"], path + ".kind", identifier=True)
        if kind not in ("file", "directory"):
            reject("artifact-kind", path + ".kind", "expected file or directory")
        digest = require_string(artifact["sha256"], path + ".sha256")
        if not SHA256_RE.fullmatch(digest):
            reject("artifact-hash", path + ".sha256", "expected lowercase SHA-256 hex")
        result.update({"kind": kind, "sha256": digest})
    return result


def _validate_composition(artifacts: List[Dict[str, Any]]) -> None:
    if len({artifact["name"] for artifact in artifacts}) != len(artifacts):
        reject("artifact-duplicate", "$.artifacts", "artifact names must be unique")
    if len({artifact["file"] for artifact in artifacts}) != len(artifacts):
        reject("artifact-duplicate", "$.artifacts", "artifact files must be unique")
    by_platform: Dict[str, Dict[str, Dict[str, Any]]] = {}
    for artifact in artifacts:
        editions = by_platform.setdefault(artifact["platform"], {})
        if artifact["edition"] in editions:
            reject("edition-pair", "$.artifacts", "one artifact per platform edition is required")
        editions[artifact["edition"]] = artifact
    if len(by_platform) < 2:
        reject("platform-pair", "$.artifacts", "a release set requires at least two platforms")
    all_roles = set()
    for platform, editions in by_platform.items():
        if set(editions) != EDITIONS:
            reject("edition-pair", "$.artifacts", "%s requires both Free and VIP" % platform)
        free = editions["free"]
        vip = editions["vip"]
        if free["bundleId"] == vip["bundleId"]:
            reject("bundle-edition-alias", "$.artifacts", "Free and VIP bundle IDs must differ")
        if not set(free["capabilities"]).issubset(set(vip["capabilities"])):
            reject("capability-regression", "$.artifacts", "VIP must retain every Free capability")
        if not set(free["roles"]).issubset(set(vip["roles"])):
            reject("role-regression", "$.artifacts", "VIP must retain every Free role")
        all_roles.update(free["roles"])
        all_roles.update(vip["roles"])
    if all_roles != ROLES:
        reject("companion-role", "$.artifacts", "release set requires sender and receiver products")


def _resolve_artifact(manifest_path: Path, relative: str) -> Path:
    base = manifest_path.parent.resolve()
    candidate = (manifest_path.parent / relative).resolve()
    try:
        candidate.relative_to(base)
    except ValueError:
        reject("artifact-path", "$.artifacts", "artifact resolves outside manifest directory")
    return candidate


def validate_manifest(document: Any, manifest_path: Path,
                      verify_artifacts: bool = True) -> Dict[str, Any]:
    root = require_object(document, "$")
    require_keys(root, ("contract", "release", "compatibility", "artifacts"), "$")
    contract = require_object(root["contract"], "$.contract")
    require_keys(contract, ("name", "version"), "$.contract")
    contract_name = require_string(contract["name"], "$.contract.name")
    contract_version = require_positive_int(contract["version"], "$.contract.version")
    if contract_name != CONTRACT_NAME or contract_version != CONTRACT_VERSION:
        reject("contract-version", "$.contract", "expected release-manifest v1")
    release = _release(root["release"])
    compatibility = _compatibility(root["compatibility"])
    raw_artifacts = root["artifacts"]
    if not isinstance(raw_artifacts, list) or not raw_artifacts:
        reject("artifact-missing", "$.artifacts", "expected artifact array")
    artifacts = [
        _artifact_metadata(raw, "$.artifacts[%d]" % index, release, canonical=True)
        for index, raw in enumerate(raw_artifacts)
    ]
    if artifacts != sorted(artifacts, key=lambda item: (item["platform"], item["edition"], item["name"])):
        reject("canonical-order", "$.artifacts", "artifacts must use canonical order")
    _validate_composition(artifacts)
    if verify_artifacts:
        for index, artifact in enumerate(artifacts):
            kind, digest = hash_artifact(_resolve_artifact(manifest_path, artifact["file"]))
            if kind != artifact["kind"]:
                reject("artifact-kind", "$.artifacts[%d].kind" % index, "artifact kind changed")
            if digest != artifact["sha256"]:
                reject("artifact-hash", "$.artifacts[%d].sha256" % index, "artifact bytes changed")
    return {
        "contract": {"name": CONTRACT_NAME, "version": CONTRACT_VERSION},
        "release": release,
        "compatibility": compatibility,
        "artifacts": artifacts,
    }


def load_and_validate_manifest(path: Path, verify_artifacts: bool = True) -> Dict[str, Any]:
    return validate_manifest(load_json(path), path, verify_artifacts=verify_artifacts)


def create_manifest(draft_path: Path, output_path: Path) -> Dict[str, Any]:
    draft = require_object(load_json(draft_path, missing_code="draft-missing"), "$")
    require_keys(draft, ("release", "compatibility", "artifacts"), "$")
    release = _release(draft["release"])
    compatibility = _compatibility(draft["compatibility"])
    raw_artifacts = draft["artifacts"]
    if not isinstance(raw_artifacts, list) or not raw_artifacts:
        reject("artifact-missing", "$.artifacts", "expected artifact array")
    output_path.parent.mkdir(parents=True, exist_ok=True)
    artifacts: List[Dict[str, Any]] = []
    for index, raw in enumerate(raw_artifacts):
        artifact = _artifact_metadata(
            raw, "$.artifacts[%d]" % index, release, canonical=False
        )
        source = _resolve_artifact(draft_path, artifact["file"])
        relative = Path(os.path.relpath(source, output_path.parent.resolve())).as_posix()
        artifact["file"] = require_relative_file(relative, "$.artifacts[%d].file" % index)
        kind, digest = hash_artifact(source)
        artifact.update({"kind": kind, "sha256": digest})
        artifacts.append(artifact)
    artifacts.sort(key=lambda item: (item["platform"], item["edition"], item["name"]))
    document = {
        "contract": {"name": CONTRACT_NAME, "version": CONTRACT_VERSION},
        "release": release,
        "compatibility": compatibility,
        "artifacts": artifacts,
    }
    validate_manifest(document, output_path, verify_artifacts=True)
    encoded = (json.dumps(document, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode("utf-8")
    temporary_name = ""
    try:
        with tempfile.NamedTemporaryFile(
            mode="wb", dir=output_path.parent, prefix=".release-manifest.", delete=False
        ) as destination:
            temporary_name = destination.name
            destination.write(encoded)
            destination.flush()
            os.fsync(destination.fileno())
        os.replace(temporary_name, output_path)
    finally:
        if temporary_name and Path(temporary_name).exists():
            Path(temporary_name).unlink()
    return load_and_validate_manifest(output_path)


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    subcommands = parser.add_subparsers(dest="command", required=True)
    create = subcommands.add_parser("create")
    create.add_argument("--input", required=True, type=Path)
    create.add_argument("--output", required=True, type=Path)
    verify = subcommands.add_parser("verify")
    verify.add_argument("manifest", type=Path)
    return parser.parse_args(argv)


def main(argv: Sequence[str]) -> int:
    args = parse_args(argv)
    try:
        if args.command == "create":
            manifest = create_manifest(args.input, args.output)
            path = args.output
            verb = "created"
        else:
            manifest = load_and_validate_manifest(args.manifest)
            path = args.manifest
            verb = "valid"
    except ReleaseManifestError as error:
        print(
            "release-manifest-invalid code=%s path=%s detail=%s"
            % (error.code, error.path, error.detail),
            file=sys.stderr,
        )
        return 1
    print(
        "release-manifest-%s contract=v%d release=%s artifacts=%d sha256=%s"
        % (verb, CONTRACT_VERSION, manifest["release"]["id"], len(manifest["artifacts"]),
           manifest_sha256(path))
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
