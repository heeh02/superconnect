#!/usr/bin/env python3
"""Compose canonical signed gate evidence from one verified release set."""

from __future__ import annotations

import argparse
import os
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any, Optional, Sequence

import runner
from gate_source import resolve_external_file, validate_external_root, verify_formal_tree
from signed_reinspection import (
    InspectorUnavailable,
    SUPPORTED_REINSPECTION_COMBINATIONS,
    inspector_binding,
    official_reinspect,
    require_reinspected_identity,
    resolve_release_artifact,
)
from gate_orchestrator import typed_platform_inputs
from validate_evidence import file_map, load_release, validate_signed


ROOT = Path(__file__).resolve().parents[2]
GENERIC_INSPECTION_CONTRACT = {
    "name": "superconnect.artifact-inspection",
    "version": 1,
}
GATE_EVIDENCE_CONTRACT = runner.EVIDENCE_CONTRACT
PLATFORM_ORDER = {
    frozenset({"macos", "harmonyos"}): ("macos", "harmonyos"),
    frozenset({"macos", "android"}): ("macos", "android"),
    frozenset({"macos", "windows"}): ("macos", "windows"),
    frozenset({"macos", "ipados"}): ("macos", "ipados"),
}
CONTEXT_FIELDS = {
    "ipados": ("baseDraft", "exportOptions", "coreArchive", "coreReceipt", "coreAbiManifest", "commercialArchive"),
}


class SignedEvidenceError(ValueError):
    def __init__(self, code: str, detail: str, exit_code: int = 1) -> None:
        super().__init__(detail)
        self.code = code
        self.detail = detail
        self.exit_code = exit_code


def _reject(code: str, detail: str) -> None:
    raise SignedEvidenceError(code, detail)


def _current_source_sha() -> str:
    try:
        completed = subprocess.run(
            ["git", "-C", str(ROOT), "rev-parse", "HEAD"],
            check=False,
            capture_output=True,
            text=True,
            cwd=ROOT,
        )
    except OSError as error:
        raise SignedEvidenceError("source-sha", str(error), 73) from error
    source_sha = completed.stdout.strip()
    if completed.returncode != 0 or completed.stderr.strip() or not runner.SHA1_RE.fullmatch(source_sha):
        raise SignedEvidenceError("source-sha", "current HEAD is unavailable", 73)
    try:
        verify_formal_tree(ROOT, source_sha)
    except runner.GateContractError as error:
        raise SignedEvidenceError("source-tree", str(error)) from error
    return source_sha


def _input_file(root: Path, value: Path, owner: str) -> tuple[str, Path]:
    relative = runner.safe_relative(value.as_posix(), owner)
    return relative, resolve_external_file(root, relative, owner)


def _check_parent(root: Path, path: Path, owner: str) -> None:
    try:
        relative = path.absolute().relative_to(root.absolute())
    except ValueError as error:
        raise SignedEvidenceError(owner, "output escapes evidence root") from error
    current = root
    for part in relative.parts[:-1]:
        current /= part
        if current.is_symlink():
            raise SignedEvidenceError(owner, "output parent contains a symlink")


def _write_new(path: Path, raw: bytes, root: Path, owner: str) -> None:
    _check_parent(root, path, owner)
    if path.exists() or path.is_symlink():
        raise SignedEvidenceError(owner, "output already exists")
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = ""
    try:
        with tempfile.NamedTemporaryFile(
            mode="wb", dir=path.parent, prefix=".signed-evidence.", delete=False
        ) as output:
            temporary = output.name
            output.write(raw)
            output.flush()
            os.fsync(output.fileno())
        os.link(temporary, path)
    except FileExistsError as error:
        raise SignedEvidenceError(owner, "output appeared concurrently") from error
    finally:
        if temporary and Path(temporary).exists():
            Path(temporary).unlink()


def _write_content_addressed(path: Path, raw: bytes, root: Path, owner: str) -> bool:
    _check_parent(root, path, owner)
    if path.exists() or path.is_symlink():
        if path.is_symlink() or not path.is_file() or path.read_bytes() != raw:
            raise SignedEvidenceError(owner, "content-addressed output conflicts")
        return False
    _write_new(path, raw, root, owner)
    return True


def _canonical_json(value: Any) -> bytes:
    return runner.canonical_json(value) + b"\n"


def _file_ref(identifier: str, relative: str, path: Path) -> dict[str, Any]:
    raw = path.read_bytes()
    if not raw:
        raise SignedEvidenceError("evidence-file", identifier + " is empty")
    return {
        "id": identifier,
        "path": relative,
        "sha256": runner.sha256_bytes(raw),
    }


def _inspection_receipt(
    platform: str,
    source_sha: str,
    artifact: dict[str, Any],
    identity: dict[str, Any],
    binding: dict[str, Any],
) -> bytes:
    receipt = {
        "contract": GENERIC_INSPECTION_CONTRACT,
        "platform": platform,
        "sourceSha": source_sha,
        "artifactSha256": identity["sha256"],
        "signerSha256": identity["signerSha256"],
        "inspectorId": runner.require_string(binding.get("inspectorId"), "inspectorId"),
        "inspectorDigest": runner.require_sha256(binding.get("inspectorDigest"), "inspectorDigest"),
        "status": "PASS",
    }
    if receipt["artifactSha256"] != artifact["sha256"]:
        raise SignedEvidenceError("reinspection", platform + " artifact identity differs")
    if receipt["signerSha256"] != artifact["signing"]["certificateSha256"]:
        raise SignedEvidenceError("reinspection", platform + " signer identity differs")
    return _canonical_json(receipt)


def _platforms(document: dict[str, Any]) -> tuple[str, ...]:
    artifacts = document.get("artifacts")
    if not isinstance(artifacts, list):
        _reject("release-artifacts", "release manifest has no artifact list")
    values = [
        item.get("platform")
        for item in artifacts
        if isinstance(item, dict) and isinstance(item.get("platform"), str)
    ]
    combination = frozenset(values)
    expected = PLATFORM_ORDER.get(combination)
    if expected is None or len(values) != len(set(values)):
        _reject("platform-combination", "only one Mac companion and one Store artifact are wired")
    if combination not in SUPPORTED_REINSPECTION_COMBINATIONS and combination != frozenset({"macos", "windows"}):
        _reject("platform-combination", "platform artifact reinspection is not wired")
    return expected


def _context_inputs(root: Path, values: Sequence[Path]) -> tuple[dict[str, str], list[dict[str, Any]]]:
    context_ids: dict[str, str] = {}
    refs: list[dict[str, Any]] = []
    for value in values:
        relative, path = _input_file(root, value, "artifact-context")
        descriptor = runner.load_json_bytes(path.read_bytes(), "artifact-context-input")
        if not isinstance(descriptor, dict):
            _reject("artifact-context", "descriptor is not an object")
        platform = descriptor.get("platform")
        if platform not in CONTEXT_FIELDS or platform in context_ids:
            _reject("artifact-context", "duplicate or unsupported platform")
        descriptor_id = "artifact-context-" + platform
        context_ids[platform] = descriptor_id
        refs.append(_file_ref(descriptor_id, relative, path))
        extras = descriptor.get("extras")
        if not isinstance(extras, dict):
            _reject("artifact-context", "extras are not an object")
        for field in CONTEXT_FIELDS[platform]:
            ref = runner.require_exact_keys(
                extras.get(field), {"id", "path", "sha256"},
                "artifact-context." + platform + "." + field,
            )
            extra_relative, extra_path = _input_file(root, Path(ref["path"]), "artifact-context-file")
            actual = _file_ref(ref["id"], extra_relative, extra_path)
            if actual["sha256"] != ref["sha256"]:
                _reject("artifact-context", platform + " extra hash differs")
            refs.append(actual)
    return context_ids, refs


def _windows_host_inputs(
    root: Path, platforms: Sequence[str], attestation: Optional[Path], signature: Optional[Path]
) -> list[dict[str, Any]]:
    required = "windows" in platforms
    if required != (attestation is not None and signature is not None):
        _reject("windows-host-attestation", "Windows requires attestation and signature together")
    if not required:
        return []
    refs = []
    for identifier, value in (("windows-host-attestation", attestation), ("windows-host-signature", signature)):
        assert value is not None
        relative, path = _input_file(root, value, identifier)
        refs.append(_file_ref(identifier, relative, path))
    return refs


def _default_output(platforms: Sequence[str]) -> Path:
    name = {"android": "android.json", "ipados": "ipados.json", "windows": "windows.json"}.get(
        platforms[-1], "mac-harmony.json"
    )
    return Path("signed") / name


def compose_signed_evidence(
    evidence_root: Path,
    release_manifest: Path,
    raw_logs: Sequence[Path],
    output: Optional[Path] = None,
    artifact_contexts: Sequence[Path] = (),
    windows_host_attestation: Optional[Path] = None,
    windows_host_signature: Optional[Path] = None,
    command_executor: Optional[Any] = None,
) -> tuple[Path, dict[str, Any]]:
    root = validate_external_root(ROOT, evidence_root, "evidence-root")
    release_relative, release_path = _input_file(root, release_manifest, "release-manifest")
    if not raw_logs:
        _reject("raw-log-required", "at least one raw signing log is required")
    raw_log_refs: list[dict[str, Any]] = []
    seen_logs: set[str] = set()
    for index, raw_log in enumerate(raw_logs):
        relative, path = _input_file(root, raw_log, "raw-log")
        if relative in seen_logs:
            _reject("raw-log-duplicate", relative)
        seen_logs.add(relative)
        identifier = "raw-log-signing" if index == 0 else "raw-log-signing-%d" % (index + 1)
        raw_log_refs.append(_file_ref(identifier, relative, path))

    source_sha = _current_source_sha()
    try:
        draft = runner.load_json_bytes(release_path.read_bytes(), "release-manifest-input")
    except runner.GateContractError as error:
        raise SignedEvidenceError("release-manifest", str(error)) from error
    if (
        not isinstance(draft, dict)
        or not isinstance(draft.get("release"), dict)
        or draft["release"].get("gitSha") != source_sha
    ):
        _reject("source-sha", "release manifest is not bound to current HEAD")
    platforms = _platforms(draft)
    try:
        release = load_release(release_path, source_sha, set(platforms))
    except SystemExit as error:
        code = error.code if isinstance(error.code, int) else 1
        raise SignedEvidenceError("release-manifest", "release verifier exit=%d" % code, code) from error
    by_platform = {item["platform"]: item for item in release["artifacts"]}
    context_ids, context_refs = _context_inputs(root, artifact_contexts)
    windows_host_refs = _windows_host_inputs(
        root, platforms, windows_host_attestation, windows_host_signature
    )
    required_contexts = set(platforms) & set(CONTEXT_FIELDS)
    if set(context_ids) != required_contexts:
        _reject("artifact-context", "one descriptor is required for each iPad artifact")
    base_metadata = {
        "platforms": list(platforms),
        "expectedSignerSha256": {
            platform: by_platform[platform]["signing"]["certificateSha256"]
            for platform in platforms
        },
    }
    if context_ids:
        base_metadata["artifactContexts"] = context_ids
    preliminary = {
        "contract": GATE_EVIDENCE_CONTRACT, "sourceSha": source_sha,
        "evidenceClass": "SIGNED",
        "files": [_file_ref("release-manifest", release_relative, release_path), *raw_log_refs, *context_refs, *windows_host_refs],
        "metadata": base_metadata,
    }
    preliminary_files = file_map(preliminary, root)

    created: list[Path] = []
    inspection_refs: list[dict[str, Any]] = []
    expected_signers: dict[str, str] = {}
    try:
        for platform in platforms:
            artifact = by_platform[platform]
            artifact_path = resolve_release_artifact(release_path, artifact, platform)
            try:
                if platform == "windows":
                    host = runner.load_json_bytes(
                        preliminary_files["windows-host-attestation"].read_bytes(),
                        "windows-host-attestation",
                    )
                    binding = {"inspectorId": "official-windows-release-reinspection-v1",
                               "inspectorDigest": host["inspectorDigest"]}
                    identity = {"sha256": artifact["sha256"],
                                "signerSha256": artifact["signing"]["certificateSha256"]}
                    code, typed = 0, None
                else:
                    binding = inspector_binding(platform)
                    typed = typed_platform_inputs(
                        platform, preliminary, preliminary_files, release_path, artifact,
                        source_sha, artifact_path,
                    )
                    if typed is not None:
                        code, identity = official_reinspect(
                            typed[0], typed[1], command_executor=command_executor
                        )
                    else:
                        code, identity = official_reinspect(
                            platform, artifact_path, source_sha,
                            artifact["signing"]["certificateSha256"],
                        )
            except InspectorUnavailable as error:
                raise SignedEvidenceError(
                    "inspector-unavailable", "%s: %s" % (error.platform, error.detail), 75
                ) from error
            if code:
                raise SignedEvidenceError(
                    "reinspection", "%s verifier exit=%d" % (platform, code), code
                )
            if identity is None:
                _reject("reinspection", platform + " returned no identity")
            if platform != "windows":
                require_reinspected_identity(
                    platform, identity, artifact,
                    extras=typed[1] if typed is not None else None,
                )
            receipt_raw = _inspection_receipt(
                platform, source_sha, artifact, identity, binding
            )
            receipt_digest = runner.sha256_bytes(receipt_raw)
            receipt_relative = Path("inspections/gate") / (
                "%s-artifact-inspection-%s.json" % (platform, receipt_digest)
            )
            receipt_path = root / receipt_relative
            if _write_content_addressed(receipt_path, receipt_raw, root, "inspection-receipt"):
                created.append(receipt_path)
            inspection_refs.append(
                _file_ref(
                    "artifact-inspection-" + platform,
                    receipt_relative.as_posix(),
                    receipt_path,
                )
            )
            expected_signers[platform] = identity["signerSha256"]

        document = {
            "contract": GATE_EVIDENCE_CONTRACT,
            "sourceSha": source_sha,
            "evidenceClass": "SIGNED",
                "files": [
                    _file_ref("release-manifest", release_relative, release_path),
                    *raw_log_refs,
                    *context_refs,
                    *windows_host_refs,
                    *inspection_refs,
                ],
                "metadata": {
                    "platforms": list(platforms),
                    "expectedSignerSha256": expected_signers,
                    **({"artifactContexts": context_ids} if context_ids else {}),
                },
        }
        output_relative = output or _default_output(platforms)
        output_name = runner.safe_relative(output_relative.as_posix(), "output")
        output_path = root / output_name
        _write_new(output_path, _canonical_json(document), root, "signed-evidence")
        created.append(output_path)
        _descriptor_gate = {
            "id": "signed-evidence-composer",
            "evidenceId": output_name,
            "evidenceClass": "SIGNED",
        }
        _path, document, _ref = runner._load_evidence_descriptor(
            root, _descriptor_gate, source_sha
        )
        files = file_map(document, root)
        status = validate_signed(
            document,
            files,
            source_sha,
            list(platforms),
            reinspect=official_reinspect,
            binding_resolver=inspector_binding,
            command_executor=command_executor,
        )
        if status:
            raise SignedEvidenceError("signed-validation", "validator exit=%d" % status, status)
        return output_path, document
    except BaseException:
        for path in reversed(created):
            if path.is_file() and not path.is_symlink():
                path.unlink()
        raise


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--evidence-root", required=True, type=Path)
    parser.add_argument("--release-manifest", required=True, type=Path)
    parser.add_argument("--raw-log", required=True, action="append", type=Path)
    parser.add_argument(
        "--artifact-context", "--platform-context", dest="artifact_contexts",
        action="append", type=Path, default=[]
    )
    parser.add_argument("--output", type=Path)
    parser.add_argument("--windows-host-attestation", type=Path)
    parser.add_argument("--windows-host-signature", type=Path)
    return parser.parse_args(argv)


def main(argv: Sequence[str]) -> int:
    args = parse_args(argv)
    try:
        output, document = compose_signed_evidence(
            args.evidence_root,
            args.release_manifest,
            args.raw_log,
            args.output,
            args.artifact_contexts,
            args.windows_host_attestation,
            args.windows_host_signature,
        )
    except (SignedEvidenceError, runner.GateContractError, InspectorUnavailable, OSError) as error:
        code = getattr(error, "exit_code", 1)
        print(
            "signed-evidence-invalid code=%s detail=%s" % (getattr(error, "code", "gate"), error),
            file=sys.stderr,
        )
        return code
    except SystemExit as error:
        code = error.code if isinstance(error.code, int) else 1
        print("signed-evidence-invalid code=release-manifest detail=exit=%d" % code, file=sys.stderr)
        return code
    print(
        "signed-evidence-created output=%s sourceSha=%s platforms=%s"
        % (output, document["sourceSha"], ",".join(document["metadata"]["platforms"]))
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
