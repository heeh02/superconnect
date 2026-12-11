#!/usr/bin/env python3
"""Validate typed external gate evidence through the repository's release/device/store checkers."""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path
from typing import Any, Optional, Sequence

import runner
from gate_orchestrator import typed_platform_inputs
from independent_review import IndependentReviewUnavailable, validate_independent_review
from signed_reinspection import (
    BindingResolver,
    InspectorUnavailable,
    Reinspector,
    SUPPORTED_REINSPECTION_COMBINATIONS,
    SUPPORTED_REINSPECTION_SET,
    inspector_binding,
    inspector_sources,
    official_reinspect,
    require_reinspected_identity,
    resolve_release_artifact,
)
from windows_signed_validation import WindowsHostUnavailable, validate as validate_windows_signed


ROOT = Path(__file__).resolve().parents[2]
INDEPENDENT_REVIEW_TRUST = (
    ROOT / "qa/gates/trust/independent-reviewers-v1.json"
)
WINDOWS_HOST_TRUST = ROOT / "qa/gates/trust/windows-hosts-v1.json"


def reject(code: str) -> None:
    raise runner.GateContractError("gate-evidence-validator:" + code)


def exact_metadata(value: Any, keys: set[str], owner: str) -> dict[str, Any]:
    return runner.require_exact_keys(value, keys, owner)


def run_checked(argv: Sequence[str]) -> int:
    try:
        completed = subprocess.run(list(argv), cwd=ROOT, check=False)
    except FileNotFoundError:
        return 73
    return completed.returncode


def file_map(document: dict[str, Any], evidence_root: Path) -> dict[str, Path]:
    result: dict[str, Path] = {}
    owners_by_path: dict[Path, str] = {}
    owners_by_inode: dict[tuple[int, int], str] = {}
    for index, raw in enumerate(document["files"]):
        owner = f"evidence.files[{index}]"
        ref = runner.require_exact_keys(raw, {"id", "path", "sha256"}, owner)
        identifier = runner.require_string(ref["id"], owner + ".id")
        if identifier in result:
            reject("duplicate-file-id:" + identifier)
        resolved = runner.resolve_external_file(
            evidence_root, ref["path"], owner + ".path"
        )
        previous = owners_by_path.get(resolved)
        if previous is not None:
            reject("duplicate-file-path:%s:%s" % (previous, identifier))
        metadata = resolved.stat()
        inode = (metadata.st_dev, metadata.st_ino)
        previous_inode = owners_by_inode.get(inode)
        if previous_inode is not None:
            reject("duplicate-file-inode:%s:%s" % (previous_inode, identifier))
        owners_by_path[resolved] = identifier
        owners_by_inode[inode] = identifier
        result[identifier] = resolved
    return result


def independent_review_or_block(
    kind: str, document: dict[str, Any], files: dict[str, Path]
) -> dict[str, str] | None:
    try:
        return validate_independent_review(document, files, INDEPENDENT_REVIEW_TRUST)
    except IndependentReviewUnavailable as error:
        print(
            "gate-evidence-%s-blocked reason=%s executionTrust=SELF_REPORTED"
            % (kind, error.reason),
            file=sys.stderr,
        )
        return None


def require_raw_log(files: dict[str, Path]) -> None:
    if not any(identifier.startswith("raw-log-") for identifier in files):
        reject("raw-log-required")


def load_release(path: Path, source_sha: str, expected_platforms: set[str]) -> dict[str, Any]:
    verifier = (
        ROOT / "tools/release_manifest_v3.py"
        if frozenset(expected_platforms) in SUPPORTED_REINSPECTION_COMBINATIONS
        or frozenset(expected_platforms) == frozenset({"macos", "windows"})
        else ROOT / "tools/release_manifest_v2.py"
    )
    code = run_checked(
        [sys.executable, str(verifier), "verify", str(path)]
    )
    if code:
        raise SystemExit(code)
    try:
        document = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError):
        reject("release-manifest-unreadable")
    if not isinstance(document, dict) or not isinstance(document.get("release"), dict):
        reject("release-manifest-shape")
    if document["release"].get("gitSha") != source_sha:
        reject("release-source-sha")
    artifacts = document.get("artifacts")
    if not isinstance(artifacts, list):
        reject("release-artifacts")
    actual_platforms = {
        artifact.get("platform") for artifact in artifacts if isinstance(artifact, dict)
    }
    if actual_platforms != expected_platforms:
        reject("release-platform-set")
    for index, artifact in enumerate(artifacts):
        signing = artifact.get("signing") if isinstance(artifact, dict) else None
        if not isinstance(signing, dict) or signing.get("verified") is not True:
            reject(f"release-signing-unverified:{index}")
        certificate = signing.get("certificateSha256")
        if not isinstance(certificate, str) or not runner.SHA256_RE.fullmatch(certificate):
            reject(f"release-signer-invalid:{index}")
    return document


def validate_signed(
    document: dict[str, Any], files: dict[str, Path], source_sha: str, platforms: list[str],
    *, reinspect: Optional[Reinspector] = None,
    binding_resolver: Optional[BindingResolver] = None,
    command_executor: Optional[Any] = None,
) -> int:
    if len(platforms) != len(set(platforms)):
        reject("signed-platform-duplicate")
    raw_metadata = document["metadata"]
    if not isinstance(raw_metadata, dict) or frozenset(raw_metadata) not in {
        frozenset({"platforms", "expectedSignerSha256"}),
        frozenset({"platforms", "expectedSignerSha256", "artifactContexts"}),
    }:
        reject("signed-metadata-keys")
    metadata = raw_metadata
    # These values are assertions carried inside the submitted bundle. They are useful for
    # consistency checks, but are not a trust root or external signer attestation.
    expected_signers = metadata["expectedSignerSha256"]
    if metadata["platforms"] != platforms or not isinstance(expected_signers, dict) \
            or set(expected_signers) != set(platforms):
        reject("signed-platform-metadata")
    for platform, digest in expected_signers.items():
        if not isinstance(digest, str) or not runner.SHA256_RE.fullmatch(digest):
            reject("signed-expected-signer:" + platform)
    release = files.get("release-manifest")
    if release is None:
        reject("signed-release-manifest-missing")
    require_raw_log(files)
    release_document = load_release(release, source_sha, set(platforms))
    by_platform = {
        artifact["platform"]: artifact for artifact in release_document["artifacts"]
    }
    artifact_paths = {
        platform: resolve_release_artifact(release, by_platform[platform], platform)
        for platform in platforms
    }
    windows_pair = frozenset(platforms) == frozenset({"macos", "windows"})
    supported = frozenset(platforms) in SUPPORTED_REINSPECTION_COMBINATIONS or windows_pair
    receipts = {}
    for platform in platforms:
        artifact = by_platform[platform]
        signer = artifact["signing"]["certificateSha256"]
        if signer != expected_signers[platform]:
            reject("signed-expected-signer-mismatch:" + platform)
        receipt_path = files.get("artifact-inspection-" + platform)
        if receipt_path is None:
            reject("signed-inspection-receipt-missing:" + platform)
        receipt = runner.load_json_bytes(
            receipt_path.read_bytes(), "signed.inspection." + platform
        )
        runner.require_exact_keys(
            receipt,
            {
                "contract", "platform", "sourceSha", "artifactSha256", "signerSha256",
                "inspectorId", "inspectorDigest", "status",
            },
            "signed.inspection." + platform,
        )
        if receipt["contract"] != {
            "name": "superconnect.artifact-inspection", "version": 1
        }:
            reject("signed-inspection-contract:" + platform)
        if (
            receipt["platform"] != platform
            or receipt["sourceSha"] != source_sha
            or receipt["artifactSha256"] != artifact["sha256"]
            or receipt["signerSha256"] != signer
            or receipt["status"] != "PASS"
            or not isinstance(receipt["inspectorId"], str)
            or not runner.ID_RE.fullmatch(receipt["inspectorId"])
            or not isinstance(receipt["inspectorDigest"], str)
            or not runner.SHA256_RE.fullmatch(receipt["inspectorDigest"])
        ):
            reject("signed-inspection-binding:" + platform)
        receipts[platform] = receipt
    if not supported:
        print(
            "gate-evidence-signed-blocked reason=platform-artifact-reinspection-not-wired "
            "executionTrust=SELF_REPORTED platforms=" + ",".join(platforms),
            file=sys.stderr,
        )
        return 75
    selected_binding = binding_resolver or inspector_binding
    selected_reinspection = reinspect or official_reinspect
    for platform in platforms:
        artifact = by_platform[platform]
        if windows_pair and platform == "windows":
            try:
                validate_windows_signed(
                    files, release, artifact_paths[platform], artifact, source_sha,
                    receipts[platform]["inspectorDigest"], WINDOWS_HOST_TRUST,
                )
                if receipts[platform]["inspectorId"] != "official-windows-release-reinspection-v1":
                    reject("signed-inspector-source-binding:windows")
            except (KeyError, ValueError, OSError):
                reject("windows-host-attestation-files")
            except WindowsHostUnavailable as error:
                print("gate-evidence-signed-blocked reason=%s" % error, file=sys.stderr)
                return 75
            continue
        try:
            binding = selected_binding(platform)
        except InspectorUnavailable as error:
            print(
                "gate-evidence-signed-blocked reason=platform-inspector-tool-unavailable "
                "platform=%s detail=%s" % (error.platform, error.detail),
                file=sys.stderr,
            )
            return 75
        receipt = receipts[platform]
        if (
            receipt["inspectorId"] != binding["inspectorId"]
            or receipt["inspectorDigest"] != binding["inspectorDigest"]
        ):
            reject("signed-inspector-source-binding:" + platform)
        typed = typed_platform_inputs(
            platform, document, files, release, artifact, source_sha, artifact_paths[platform],
        )
        if typed is not None:
            if selected_reinspection is official_reinspect:
                code, identity = selected_reinspection(
                    typed[0], typed[1], command_executor=command_executor
                )
            else:
                code, identity = selected_reinspection(typed[0], typed[1])
        else:
            code, identity = selected_reinspection(
                platform, artifact_paths[platform], source_sha,
                artifact["signing"]["certificateSha256"],
            )
        if code:
            return code
        if identity is None:
            reject("reinspection-output:" + platform)
        require_reinspected_identity(
            platform, identity, artifact, extras=typed[1] if typed is not None else None
        )
        try:
            rebound = selected_binding(platform)
        except InspectorUnavailable as error:
            print(
                "gate-evidence-signed-blocked reason=platform-inspector-changed "
                "platform=%s detail=%s" % (error.platform, error.detail),
                file=sys.stderr,
            )
            return 75
        if (
            rebound["inspectorId"] != binding["inspectorId"]
            or rebound["inspectorDigest"] != binding["inspectorDigest"]
        ):
            reject("signed-inspector-changed:" + platform)
    print(
        "gate-evidence-signed-valid executionTrust=PLATFORM_REINSPECTED platforms="
        + ",".join(platforms)
    )
    return 0


def validate_device(
    document: dict[str, Any], files: dict[str, Path], source_sha: str, platform: str,
    require_presented: bool,
) -> int:
    metadata = exact_metadata(
        document["metadata"], {"platform", "requirePresented"}, "device.metadata"
    )
    if metadata != {"platform": platform, "requirePresented": require_presented}:
        reject("device-metadata")
    release = files.get("release-manifest")
    evidence = files.get("device-evidence")
    if release is None or evidence is None:
        reject("device-required-file-missing")
    require_raw_log(files)
    load_release(release, source_sha, {"macos", platform})
    if platform == "android":
        argv = [
            sys.executable,
            str(ROOT / "tools/validate-android-device-evidence-v2.py"),
            str(evidence),
            "--release-manifest",
            str(release),
        ]
    else:
        argv = [
            sys.executable,
            str(ROOT / "tools/validate-device-evidence.py"),
            str(evidence),
            "--release-manifest",
            str(release),
            "--expected-platform",
            platform,
        ]
        if require_presented:
            argv.append("--require-presented")
        optical = (
            ("--optical-evidence", files.get("optical-presentation-evidence")),
            ("--optical-video", files.get("optical-camera-video")),
            ("--optical-observer-tool", files.get("optical-observer-tool")),
            ("--optical-observer-output", files.get("optical-observer-output")),
            ("--optical-time-sync-calibration", files.get("optical-time-sync-calibration")),
            ("--optical-reviewer-attestation", files.get("optical-reviewer-attestation")),
            ("--optical-reviewer-signature", files.get("optical-reviewer-signature")),
        )
        present = [item for item in optical if item[1] is not None]
        if present and (platform != "harmonyos" or len(present) != len(optical)):
            reject("device-optical-file-set")
        for flag, path in present:
            argv.extend((flag, str(path)))
    code = run_checked(argv)
    if code:
        return code
    review = independent_review_or_block("device", document, files)
    if review is None:
        return 75
    print(
        f"gate-evidence-device-valid platform={platform} "
        "executionTrust=INDEPENDENT_REVIEWED reviewerId=%s attestationSha256=%s"
        % (review["reviewerId"], review["attestationSha256"])
    )
    return 0


def validate_store(
    document: dict[str, Any], files: dict[str, Path], source_sha: str, platforms: list[str],
    evidence_root: Path,
) -> int:
    metadata = exact_metadata(document["metadata"], {"platforms"}, "store.metadata")
    if metadata["platforms"] != platforms:
        reject("store-platform-metadata")
    require_raw_log(files)
    for platform in platforms:
        release = files.get("release-manifest-" + platform)
        if release is None:
            reject("store-release-manifest-missing:" + platform)
        load_release(release, source_sha, {"macos", platform})
    code = run_checked(
        [
            sys.executable,
            str(ROOT / "tools/check-standard-storefronts.py"),
            "--evidence-root",
            str(evidence_root),
            "--require-ready",
        ]
    )
    if code:
        return code
    review = independent_review_or_block("store", document, files)
    if review is None:
        return 75
    print(
        "gate-evidence-store-valid executionTrust=INDEPENDENT_REVIEWED "
        "reviewerId=%s attestationSha256=%s platforms=%s"
        % (
            review["reviewerId"], review["attestationSha256"], ",".join(platforms)
        )
    )
    return 0


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kind", choices=("signed", "device", "store", "inspector-binding"))
    parser.add_argument("--bundle", type=Path)
    parser.add_argument("--evidence-root", type=Path)
    parser.add_argument("--source-sha")
    parser.add_argument("--platforms")
    parser.add_argument("--platform")
    parser.add_argument("--require-presented", action="store_true")
    return parser.parse_args(argv)


def main(argv: Sequence[str]) -> int:
    args = parse_args(argv)
    try:
        if args.kind == "inspector-binding":
            if (
                not args.platform or args.platforms is not None or args.bundle is not None
                or args.evidence_root is not None or args.source_sha is not None
                or args.require_presented
            ):
                reject("inspector-binding-arguments")
            print(
                json.dumps(
                    inspector_binding(args.platform), sort_keys=True, separators=(",", ":")
                )
            )
            return 0
        if args.bundle is None or args.evidence_root is None or args.source_sha is None:
            reject("evidence-arguments")
        if not runner.SHA1_RE.fullmatch(args.source_sha):
            reject("source-sha")
        evidence_root = runner.validate_external_root(ROOT, args.evidence_root, "evidence-root")
        runner.ensure_no_symlink(args.bundle, "evidence-bundle")
        try:
            evidence_id = args.bundle.resolve().relative_to(evidence_root).as_posix()
        except ValueError:
            reject("bundle-outside-evidence-root")
        expected_class = {"signed": "SIGNED", "device": "DEVICE", "store": "STORE"}[args.kind]
        fake_gate = {
            "id": "standalone-evidence-validator",
            "evidenceId": evidence_id,
            "evidenceClass": expected_class,
        }
        _path, document, _ref = runner._load_evidence_descriptor(
            evidence_root, fake_gate, args.source_sha
        )
        files = file_map(document, evidence_root)
        if args.kind == "signed":
            if args.platform is not None or not args.platforms:
                reject("signed-arguments")
            return validate_signed(document, files, args.source_sha, args.platforms.split(","))
        if args.kind == "device":
            if args.platforms is not None or not args.platform:
                reject("device-arguments")
            return validate_device(
                document, files, args.source_sha, args.platform, args.require_presented
            )
        if args.platform is not None or args.require_presented or not args.platforms:
            reject("store-arguments")
        return validate_store(
            document,
            files,
            args.source_sha,
            args.platforms.split(","),
            evidence_root,
        )
    except runner.GateContractError as error:
        print(str(error), file=sys.stderr)
        return 1
    except InspectorUnavailable as error:
        print(
            "gate-evidence-inspector-binding-blocked platform=%s detail=%s"
            % (error.platform, error.detail),
            file=sys.stderr,
        )
        return 75


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
