#!/usr/bin/env python3
"""Bind and verify one standalone Standard Direct release-manifest v4.

Fixture mode is an explicit host-test path. Formal mode always executes the
receipt's pinned platform-native inspector; a JSON label or success boolean is
never sufficient release inspection evidence.
"""

from __future__ import annotations

import argparse
import copy
import hashlib
import json
import sys
from pathlib import Path
from typing import Any, Mapping, Optional, Sequence

from release_manifest import (
    ReleaseManifestError,
    load_json,
    manifest_sha256,
    reject,
    require_keys,
    require_object,
    require_string,
)
from release_manifest_direct_v4_contract import (
    CONTRACT,
    PLATFORM_RULES,
    artifact as normalize_artifact,
    compatibility as normalize_compatibility,
    feed as normalize_feed,
    platform as normalize_platform,
    product as normalize_product,
    release as normalize_release,
    runtime as normalize_runtime,
    source as normalize_source,
)
from release_manifest_direct_v4_files import (
    MAX_ARTIFACT_BYTES,
    MAX_RECEIPT_BYTES,
    hash_bound_file,
    reject_symlink_ancestors,
    safe_bound_path,
    stable_file,
)
from release_manifest_direct_v4_inspection import (
    CommandNativeInspector,
    NativeInspector,
)
from release_manifest_direct_v4_runtime import (
    MAX_RUNTIME_BYTES,
    resolve_runtime,
    runtime_inputs,
)
from release_manifest_direct_v4_receipt import (
    inspection_receipt as normalize_inspection_receipt,
)
from release_manifest_direct_v4_source import (
    SourceProvider,
    current_source,
    verify_with_source,
)
from release_manifest_v3_copy import copy_content_addressed_file
from release_manifest_v3_publish import write_content_addressed, write_new


ROOT = Path(__file__).resolve().parents[1]


def _canonical_json(path: Path, missing_code: str) -> tuple[dict[str, Any], bytes]:
    def unique(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                reject("duplicate-key", str(path), "duplicate JSON key")
            result[key] = value
        return result

    reject_symlink_ancestors(path, missing_code)
    digest, size = stable_file(path, missing_code, MAX_RECEIPT_BYTES)
    raw = path.read_bytes()
    try:
        value = json.loads(raw.decode("utf-8"), object_pairs_hook=unique)
    except (UnicodeError, json.JSONDecodeError) as error:
        reject("inspection-receipt-unreadable", str(path), str(error))
    value = require_object(value, str(path))
    canonical = (json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")) + "\n").encode()
    if (
        raw != canonical
        or hashlib.sha256(raw).hexdigest() != digest
        or len(raw) != size
        or stable_file(path, missing_code, MAX_RECEIPT_BYTES) != (digest, size)
    ):
        reject("inspection-receipt-not-canonical", str(path), "inspection receipt must use canonical JSON")
    return value, raw


def validate_manifest(
    document: Any,
    manifest_path: Path,
    *,
    require_native: bool = False,
    native_inspector: Optional[NativeInspector] = None,
    _source_fact: SourceProvider = None,
) -> dict[str, Any]:
    root = require_object(document, "$")
    keys = (
        "contract", "evidenceClass", "source", "release", "product", "compatibility",
        "platform", "runtime", "artifact", "feed",
    )
    require_keys(root, keys, "$")
    if root["contract"] != CONTRACT:
        reject("contract-version", "$.contract", "expected release-manifest Direct v4")
    evidence = require_string(root["evidenceClass"], "$.evidenceClass", True)
    if evidence not in {"native", "fixture"}:
        reject("inspection", "$.evidenceClass", "unknown inspection evidence class")
    if require_native and evidence != "native":
        reject("native-inspector-required", "$.evidenceClass", "formal Direct release requires native inspection")
    if evidence == "native" and native_inspector is None:
        reject("native-inspector-required", "$.evidenceClass", "native evidence must be reverified by its pinned native inspector")
    source = normalize_source(root["source"])
    release = normalize_release(root["release"])
    platform = normalize_platform(root["platform"])
    if release["version"] != platform["nativeVersion"] or release["build"] != platform["nativeBuild"]:
        reject("version-build-mismatch", "$.release", "release and native version/build differ")
    product = normalize_product(root["product"], platform["name"])
    compatibility = normalize_compatibility(root["compatibility"], platform)
    runtime = normalize_runtime(root["runtime"], platform["name"])
    artifact = normalize_artifact(root["artifact"], platform, evidence)
    feed = normalize_feed(root["feed"], platform, release, artifact)
    normalized = {
        "contract": CONTRACT,
        "evidenceClass": evidence,
        "source": source,
        "release": release,
        "product": product,
        "compatibility": compatibility,
        "platform": platform,
        "runtime": runtime,
        "artifact": artifact,
        "feed": feed,
    }
    root_path = manifest_path.absolute().parent
    runtime_paths = {
        name: hash_bound_file(
            root_path,
            item,
            "$.runtime." + name,
            MAX_RUNTIME_BYTES,
            "runtime-hash",
        )
        for name, item in runtime_inputs(runtime, platform["name"]).items()
    }
    runtime_resolution = resolve_runtime(
        runtime, platform["name"], runtime_paths, source_adoption_only=evidence == "fixture"
    )
    artifact_path = hash_bound_file(
        root_path, artifact, "$.artifact", MAX_ARTIFACT_BYTES
    )
    receipt_relative = artifact["signing"]["inspectionReceipt"]
    expected_receipt = "inspections/%s/direct-%s.json" % (
        platform["name"], artifact["signing"]["inspectionReceiptSha256"]
    )
    if receipt_relative != expected_receipt:
        reject("inspection-receipt-identity", "$.artifact.signing.inspectionReceipt", "receipt path must be content addressed")
    receipt_path = safe_bound_path(
        root_path,
        receipt_relative,
        "$.artifact.signing.inspectionReceipt",
    )
    receipt_digest, _ = stable_file(
        receipt_path, "inspection-receipt-hash", MAX_RECEIPT_BYTES
    )
    if receipt_digest != artifact["signing"]["inspectionReceiptSha256"]:
        reject("inspection-receipt-hash", "$.artifact.signing", "inspection receipt bytes changed")
    receipt, _ = _canonical_json(receipt_path, "inspection-receipt-missing")
    normalized_receipt = normalize_inspection_receipt(receipt, normalized)
    if evidence == "native":
        assert native_inspector is not None
        verify_with_source(
            native_inspector,
            (
                receipt_path,
                artifact_path,
                runtime_paths,
                root_path,
                runtime_resolution,
                normalized_receipt,
                normalized,
            ),
            source,
            ROOT,
            _source_fact,
        )
        hash_bound_file(root_path, artifact, "$.artifact", MAX_ARTIFACT_BYTES)
        runtime_paths = {
            name: hash_bound_file(
                root_path,
                item,
                "$.runtime." + name,
                MAX_RUNTIME_BYTES,
                "runtime-hash",
            )
            for name, item in runtime_inputs(runtime, platform["name"]).items()
        }
        resolve_runtime(
            runtime, platform["name"], runtime_paths, source_adoption_only=evidence == "fixture"
        )
    return normalized


def load_and_validate_manifest(
    path: Path,
    *,
    require_native: bool = False,
    native_inspector: Optional[NativeInspector] = None,
    _source_fact: SourceProvider = None,
) -> dict[str, Any]:
    reject_symlink_ancestors(path, "manifest-symlink")
    if path.is_symlink() or not path.is_file():
        reject("manifest-symlink", "$", "release manifest must be a regular file")
    return validate_manifest(
        load_json(path),
        path,
        require_native=require_native,
        native_inspector=native_inspector,
        _source_fact=_source_fact,
    )


def bind_manifest(
    draft_path: Path,
    artifact_path: Path,
    inspection_receipt: Path,
    output_path: Path,
    *,
    fixture: bool,
    native_inspector: Optional[NativeInspector] = None,
    _source_fact: SourceProvider = None,
) -> dict[str, Any]:
    for candidate in (draft_path, artifact_path, inspection_receipt, output_path.parent):
        reject_symlink_ancestors(candidate, "input-symlink")
    if any(path.is_symlink() for path in (draft_path, artifact_path, inspection_receipt)):
        reject("input-symlink", "$", "Direct binder inputs cannot be symlinks")
    if output_path.exists() or output_path.is_symlink() or output_path.parent.is_symlink():
        reject("output-exists", str(output_path), "release manifest output must be new")
    if output_path.absolute().parent != draft_path.absolute().parent:
        reject("output-path", str(output_path), "output must be beside the Direct draft")
    document = copy.deepcopy(require_object(load_json(draft_path, missing_code="draft-missing"), "$"))
    require_keys(
        document,
        ("evidenceClass", "source", "release", "product", "compatibility", "platform", "runtime", "artifact", "feed"),
        "$",
    )
    expected_evidence = "fixture" if fixture else "native"
    if document["evidenceClass"] != expected_evidence:
        reject("inspection-evidence", "$.evidenceClass", "draft evidence class differs from the selected binder mode")
    if not fixture and native_inspector is None:
        reject("native-inspector-required", "$.evidenceClass", "formal binding requires the native verifier")
    current_source_fact = current_source(ROOT, _source_fact)
    source_value = normalize_source(document["source"])
    if source_value != current_source_fact:
        reject("source-commit", "$.source", "draft source differs from the current clean checkout")
    artifact_digest, artifact_size = stable_file(
        artifact_path, "artifact-hash", MAX_ARTIFACT_BYTES
    )
    platform_value = normalize_platform(document["platform"])
    release_value = normalize_release(document["release"])
    if (
        release_value["version"] != platform_value["nativeVersion"]
        or release_value["build"] != platform_value["nativeBuild"]
    ):
        reject("version-build-mismatch", "$.release", "release and native version/build differ")
    product_value = normalize_product(document["product"], platform_value["name"])
    compatibility_value = normalize_compatibility(
        document["compatibility"], platform_value
    )
    runtime_value = normalize_runtime(document["runtime"], platform_value["name"])
    runtime_paths = {
        name: hash_bound_file(
            output_path.parent,
            item,
            "$.runtime." + name,
            MAX_RUNTIME_BYTES,
            "runtime-hash",
        )
        for name, item in runtime_inputs(
            runtime_value, platform_value["name"]
        ).items()
    }
    runtime_resolution = resolve_runtime(
        runtime_value, platform_value["name"], runtime_paths, source_adoption_only=fixture
    )
    rules = PLATFORM_RULES[platform_value["name"]]
    relative = Path("artifacts") / platform_value["name"] / (
        "superconnect-standard-%s.%s" % (artifact_digest, rules["extension"])
    )
    artifact_owner = require_object(document["artifact"], "$.artifact")
    artifact_owner.update({
        "file": relative.as_posix(),
        "kind": "file",
        "sha256": artifact_digest,
        "sizeBytes": artifact_size,
    })
    receipt_value, receipt_raw = _canonical_json(inspection_receipt, "inspection-receipt-missing")
    receipt_digest = hashlib.sha256(receipt_raw).hexdigest()
    receipt_relative = Path("inspections") / platform_value["name"] / ("direct-%s.json" % receipt_digest)
    signing_owner = require_object(artifact_owner.get("signing"), "$.artifact.signing")
    signing_owner.update({
        "inspectionReceipt": receipt_relative.as_posix(),
        "inspectionReceiptSha256": receipt_digest,
        "evidenceClass": expected_evidence,
    })
    feed_owner = require_object(document["feed"], "$.feed")
    feed_owner.update({
        "format": rules["updater"]["feedFormat"],
        "artifactUrl": "https://superconnect.geminihe.org/updates/%s/%s/%s" % (
            platform_value["name"], release_value["channel"], relative.as_posix()
        ),
        "artifactSha256": artifact_digest,
    })
    artifact_value = normalize_artifact(
        artifact_owner, platform_value, expected_evidence
    )
    normalized_preview = {
        "contract": CONTRACT,
        "evidenceClass": expected_evidence,
        "source": source_value,
        "release": release_value,
        "product": product_value,
        "compatibility": compatibility_value,
        "platform": platform_value,
        "runtime": runtime_value,
        "artifact": artifact_value,
        "feed": normalize_feed(
            feed_owner, platform_value, release_value, artifact_value
        ),
    }
    document = normalized_preview
    normalized_receipt = normalize_inspection_receipt(
        receipt_value, normalized_preview
    )
    if not fixture:
        assert native_inspector is not None
        verify_with_source(
            native_inspector,
            (
                inspection_receipt,
                artifact_path,
                runtime_paths,
                output_path.parent,
                runtime_resolution,
                normalized_receipt,
                normalized_preview,
            ),
            source_value,
            ROOT,
            _source_fact,
        )
    created_artifact = False
    created_receipt = False
    try:
        copied_relative, created_artifact = copy_content_addressed_file(
            artifact_path,
            output_path.parent,
            platform=platform_value["name"],
            digest=artifact_digest,
            suffixes={"." + rules["extension"]},
        )
        if copied_relative != relative:
            reject("artifact-identity", "$.artifact.file", "content-addressed copy path differs")
        bound = output_path.parent / relative
        if not fixture:
            assert native_inspector is not None
            verify_with_source(
                native_inspector,
                (
                    inspection_receipt,
                    bound,
                    runtime_paths,
                    output_path.parent,
                    runtime_resolution,
                    normalized_receipt,
                    normalized_preview,
                ),
                source_value,
                ROOT,
                _source_fact,
            )
        created_receipt = write_content_addressed(output_path.parent / receipt_relative, receipt_raw)
        normalized = validate_manifest(
            document,
            output_path,
            require_native=not fixture,
            native_inspector=native_inspector,
            _source_fact=_source_fact,
        )
        raw = (json.dumps(normalized, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode()
        write_new(output_path, raw, prefix=".direct-release-v4.")
        return normalized
    except Exception:
        if created_receipt:
            (output_path.parent / receipt_relative).unlink(missing_ok=True)
        if created_artifact:
            (output_path.parent / relative).unlink(missing_ok=True)
        raise


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    commands = parser.add_subparsers(dest="command", required=True)
    bind = commands.add_parser("bind")
    bind.add_argument("--draft", required=True, type=Path)
    bind.add_argument("--artifact", required=True, type=Path)
    bind.add_argument("--inspection-receipt", required=True, type=Path)
    bind.add_argument("--output", required=True, type=Path)
    bind.add_argument(
        "--fixture-source",
        type=Path,
        help="explicit host-test source fact; valid only with --fixture",
    )
    verify = commands.add_parser("verify")
    verify.add_argument("manifest", type=Path)
    for command in (bind, verify):
        mode = command.add_mutually_exclusive_group(required=True)
        mode.add_argument("--fixture", action="store_true")
        mode.add_argument("--native-inspector", type=Path)
        command.add_argument("--expected-native-inspector-sha256")
    return parser.parse_args(argv)


def main(argv: Sequence[str]) -> int:
    args = parse_args(argv)
    try:
        if bool(args.native_inspector) != bool(args.expected_native_inspector_sha256):
            reject(
                "native-inspector-identity",
                "--expected-native-inspector-sha256",
                "native inspector executable and independent SHA-256 pin are both required",
            )
        inspector = (
            CommandNativeInspector(
                args.native_inspector, args.expected_native_inspector_sha256
            )
            if args.native_inspector
            else None
        )
        if args.command == "bind":
            if args.fixture_source is not None and not args.fixture:
                reject(
                    "fixture-only",
                    "--fixture-source",
                    "fixture source input is valid only in explicit fixture mode",
                )
            document = bind_manifest(
                args.draft,
                args.artifact,
                args.inspection_receipt,
                args.output,
                fixture=args.fixture,
                native_inspector=inspector,
                _source_fact=(
                    load_json(args.fixture_source, missing_code="fixture-source-missing")
                    if args.fixture_source is not None
                    else None
                ),
            )
            verb, path = "bound", args.output
        else:
            document = load_and_validate_manifest(
                args.manifest,
                require_native=not args.fixture,
                native_inspector=inspector,
            )
            verb, path = "verified", args.manifest
    except (ReleaseManifestError, OSError, ValueError) as error:
        print(
            "direct-release-manifest-v4-invalid code=%s detail=%s" % (
                getattr(error, "code", "io"), getattr(error, "detail", str(error))
            ),
            file=sys.stderr,
        )
        return 1
    print(
        "direct-release-manifest-v4-%s release=%s platform=%s channel=%s evidence=%s sha256=%s" % (
            verb,
            document["release"]["id"],
            document["platform"]["name"],
            document["release"]["channel"],
            document["evidenceClass"],
            manifest_sha256(path),
        )
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
