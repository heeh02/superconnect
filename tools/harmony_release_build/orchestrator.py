"""Clean-HEAD, local-bound Harmony AppGallery release build orchestration."""

from __future__ import annotations

import hashlib
import os
import shutil
import stat
import subprocess
import tempfile
import time
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable, Mapping, Protocol, Sequence

from harmony_device_debug.orchestrator import _core_receipt, _overlay_entry_profile
from harmony_release_build.contracts import (
    BUNDLE_ID, CLASSIFICATION, CORE_PROFILE, CORE_VARIANT, TARGET,
    SHA1, SHA256, BuildRequest, ReleaseBuildBlocked, SanitizedLog, ToolPaths,
    hash_file, reject, tools,
)
from harmony_release_build.authority import AUTHORITY_FILES
from harmony_release_build.postverify import verify_release_artifact
from harmony_release_artifact import HarmonyReleaseArtifactError
from harmony_release_build.publisher import publish_release_dossier
from harmony_release_build.toolchain import (
    rust_environment as _rust_environment,
    tool_evidence as _tool_evidence,
)
from harmony_release_build.workspace import (
    MaterialSnapshot, archive_clean_commit, checkout_clean_commit, remove_secret_copies, require_clean_source,
    close_material, snapshot_material, stage_dependencies, verify_dependencies, verify_original_material,
    sanitize_raw_log, verify_material_snapshot, verify_source_snapshot,
    wipe_material_snapshot, wipe_secret_file,
)
from harmony_release_profile_generator import (
    MutablePkcs12Verifier, ReleaseOverlayError, ReleaseOverlayRequest,
    generate_ephemeral_overlay,
)
from harmony_release_build.secretio import SecretPair
from harmony_release_signing_profile import (
    OfficialPkcs12Verifier, OfficialProfileVerifier, ProfileVerifier, SigningProfileError,
)


class ArtifactVerifier(Protocol):
    def verify(
        self, artifact: Path, tools: ToolPaths, *, expected_leaf: str,
        expected_profile_sha256: str, expected_profile_semantic_sha256: str,
        certificate: Path, now: int,
    ) -> dict[str, Any]:
        ...


@dataclass(frozen=True)
class BuildDependencies:
    profile_verifier: ProfileVerifier | None = None
    pkcs12_verifier: MutablePkcs12Verifier | None = None
    artifact_verifier: ArtifactVerifier | None = None
    after_snapshot: Callable[[Path, dict[str, Any]], None] | None = None
    now: int | None = None
    clock: Callable[[], int] | None = None


def _authority_manifest(snapshot: Path) -> dict[str, str]:
    result = {}
    for relative in AUTHORITY_FILES:
        fixed = snapshot / relative
        result[relative] = hash_file(fixed)
    return result


def _run(
    command: Sequence[str], *, cwd: Path, environment: Mapping[str, str],
    log: SanitizedLog, phase: str, timeout: int,
    raw_root: Path, secrets: SecretPair,
) -> None:
    stdout_path, stderr_path = (
        raw_root / (phase + ".stdout.raw"), raw_root / (phase + ".stderr.raw")
    )
    try:
        with stdout_path.open("xb") as stdout_file, stderr_path.open("xb") as stderr_file:
            os.fchmod(stdout_file.fileno(), 0o600)
            os.fchmod(stderr_file.fileno(), 0o600)
            result = subprocess.run(
                list(command), cwd=cwd, env=dict(environment), check=False,
                stdout=stdout_file, stderr=stderr_file, stdin=subprocess.DEVNULL,
                timeout=timeout, close_fds=True,
            )
        stdout = sanitize_raw_log(
            stdout_path, (secrets.store, secrets.key), (str(raw_root.parent),)
        )
        stderr = sanitize_raw_log(
            stderr_path, (secrets.store, secrets.key), (str(raw_root.parent),)
        )
    except (OSError, subprocess.TimeoutExpired):
        if stdout_path.exists():
            wipe_secret_file(stdout_path)
        if stderr_path.exists():
            wipe_secret_file(stderr_path)
        reject(phase + "-failed")
    log.record(phase, result.returncode, stdout, stderr)
    if result.returncode != 0:
        reject(phase + "-failed")


def _copy_core(live: Path, snapshot: Path, source: dict[str, str]) -> dict[str, Any]:
    core_root = live / ".build/core-ffi" / TARGET / CORE_PROFILE
    archive = core_root / "libsuperconnect_core.a"
    manifest = core_root / "core-abi-manifest-v1.json"
    receipt = core_root / "core-ffi-receipt-v1.json"
    evidence = _core_receipt(
        receipt, archive, manifest,
        source_sha=source["gitSha"], source_tree=source["gitTree"],
    )
    destination = snapshot / ".build/core-ffi" / TARGET / CORE_PROFILE
    destination.mkdir(mode=0o700, parents=True)
    for path in (archive, manifest, receipt):
        target = destination / path.name
        shutil.copy2(path, target, follow_symlinks=False)
        if hash_file(target) != hash_file(path):
            reject("core-snapshot-copy")
    return evidence


def _artifact_candidate(root: Path) -> Path:
    candidates = sorted((root / "harmony/build/outputs/default").glob("*.app"))
    if len(candidates) != 1:
        reject("release-app-count")
    path = candidates[0]
    try:
        status = path.lstat()
    except OSError:
        reject("release-app-file")
    if path.is_symlink() or not stat.S_ISREG(status.st_mode) or status.st_size < 1:
        reject("release-app-file")
    return path


def _material_public(
    certificate: MaterialSnapshot, provision: MaterialSnapshot,
    overlay: dict[str, Any], expected_leaf: str,
) -> dict[str, Any]:
    return {
        "certificateLeafSha256": expected_leaf,
        "certificateRawSha256": certificate.raw_sha256,
        "provisionSha256": provision.raw_sha256,
        "provisionSemanticSha256": overlay["profileSemantic"]["sha256"],
        "pkcs12CertificateLeafSha256": overlay["certificateSha256"],
        "certificateSize": certificate.size,
        "provisionSize": provision.size,
        "status": "SNAPSHOTTED_AND_MATCHED",
    }


def _public_dependencies(value: dict[str, Any]) -> dict[str, Any]:
    return {key: item for key, item in value.items() if key != "stagedHvigorHome"}


def _real_artifact_verifier(
    artifact: Path, paths: ToolPaths, **kwargs: Any
) -> dict[str, Any]:
    return verify_release_artifact(artifact, paths, **kwargs)


def _validation_epoch(dependencies: BuildDependencies) -> int:
    if dependencies.now is not None and dependencies.clock is not None:
        reject("release-clock-contract")
    if dependencies.now is not None:
        value = dependencies.now
    elif dependencies.clock is not None:
        value = dependencies.clock()
    else:
        value = int(time.time())
    if isinstance(value, bool) or not isinstance(value, int) or value < 1:
        reject("release-clock-contract")
    return value


def _require_profile_valid_at_completion(semantic: dict[str, Any], epoch: int) -> None:
    fields = semantic.get("fields")
    before = fields.get("notBefore") if isinstance(fields, dict) else None
    after = fields.get("notAfter") if isinstance(fields, dict) else None
    if (
        isinstance(before, bool) or not isinstance(before, int)
        or isinstance(after, bool) or not isinstance(after, int)
        or not before <= epoch < after
    ):
        reject("release-profile-expired-during-build")


def build_harmony_release(
    repository: Path,
    request: BuildRequest,
    secrets: SecretPair,
    *,
    environment: Mapping[str, str] | None = None,
    dependencies: BuildDependencies | None = None,
) -> dict[str, Any]:
    dependencies = dependencies or BuildDependencies()
    repository = repository.absolute()
    if (
        not SHA1.fullmatch(request.source_sha)
        or not SHA256.fullmatch(request.expected_leaf_sha256)
        or not request.alias.strip() or request.alias != request.alias.strip()
        or "debug" in request.alias.lower()
        or not request.output_dir.is_absolute()
        or not request.deveco.is_absolute()
        or not request.dependency_cache.is_absolute()
        or not request.hvigor_cache.is_absolute()
    ):
        reject("release-request")
    source = require_clean_source(repository, request.source_sha)
    tool_paths = tools(request.deveco)
    rustup_raw = shutil.which("rustup", path=(environment or os.environ).get("PATH"))
    if not rustup_raw:
        reject("rustup-missing")
    rustup = Path(rustup_raw)
    try:
        rustup_result = subprocess.run(
            [str(rustup), "show", "home"], check=False, capture_output=True, text=True,
            stdin=subprocess.DEVNULL, close_fds=True,
            env={"HOME": "/tmp", "LANG": "C", "LC_ALL": "C",
                 "PATH": str(rustup.parent) + ":/usr/bin:/bin:/usr/sbin:/sbin"},
        )
    except OSError:
        reject("rustup-home")
    rustup_home = Path(rustup_result.stdout.strip())
    if rustup_result.returncode != 0 or not rustup_home.is_dir() or rustup_home.is_symlink():
        reject("rustup-home")
    tool_evidence = _tool_evidence(tool_paths, rustup)
    secure = Path(tempfile.mkdtemp(prefix="sc-harmony-release-build-")).resolve()
    secure.chmod(0o700)
    for name in ("home", "tmp", "materials"):
        (secure / name).mkdir(mode=0o700)
    snapshot = secure / "source"
    overlay_path: Path | None = None
    store_snapshot: MaterialSnapshot | None = None
    material_handles: list[MaterialSnapshot] = []
    published = False
    try:
        source_manifest = archive_clean_commit(
            repository, source["gitSha"], source["gitTree"], snapshot
        )
        authority = _authority_manifest(snapshot)
        core_checkout = secure / "core-source"
        core_source = checkout_clean_commit(
            repository, source["gitSha"], source["gitTree"], core_checkout
        )
        certificate = snapshot_material(
            request.certificate, secure / "materials/release.cer", ".cer", False
        )
        material_handles.append(certificate)
        provision = snapshot_material(
            request.provision, secure / "materials/release.p7b", ".p7b", True
        )
        material_handles.append(provision)
        store_snapshot = snapshot_material(
            request.store, secure / "materials/release.p12", ".p12", True
        )
        material_handles.append(store_snapshot)
        if dependencies.after_snapshot:
            dependencies.after_snapshot(snapshot, source_manifest)
        dependency_evidence = stage_dependencies(
            request.dependency_cache, request.hvigor_cache, snapshot, secure
        )
        log = SanitizedLog((str(secure),))
        build_environment = _rust_environment(tool_paths, secure, rustup, rustup_home)
        _run(
            [str(core_checkout / "tools/build-core-ffi.sh"), "--target", TARGET,
             "--profile", CORE_PROFILE, "--variant", CORE_VARIANT],
            cwd=core_checkout, environment=build_environment, log=log,
            phase="core-build", timeout=1800,
            raw_root=secure / "tmp", secrets=secrets,
        )
        require_clean_source(repository, request.source_sha)
        if require_clean_source(core_checkout, request.source_sha) != core_source:
            reject("core-source-changed")
        core = _copy_core(core_checkout, snapshot, source)
        _overlay_entry_profile(snapshot / "harmony/entry/build-profile.json5")
        entry_profile_sha256 = hash_file(snapshot / "harmony/entry/build-profile.json5")
        profile_verifier = dependencies.profile_verifier or OfficialProfileVerifier(
            tool_paths.java, tool_paths.provision_sign_tool
        )
        pkcs_verifier = dependencies.pkcs12_verifier or OfficialPkcs12Verifier(tool_paths.java)
        preflight_epoch = _validation_epoch(dependencies)
        try:
            overlay = generate_ephemeral_overlay(
                snapshot / "harmony/build-profile.json5", secure,
                ReleaseOverlayRequest(
                    certificate=certificate.snapshot, profile=provision.snapshot,
                    store=store_snapshot.snapshot, alias=request.alias,
                    expected_leaf_sha256=request.expected_leaf_sha256,
                ),
                store_password=secrets.store, key_password=secrets.key,
                profile_verifier=profile_verifier, pkcs12_verifier=pkcs_verifier,
                now=preflight_epoch,
            )
        except ReleaseOverlayError:
            reject("release-overlay-preflight")
        overlay_path = overlay["path"]
        active_profile = snapshot / "harmony/build-profile.json5"
        os.replace(overlay_path, active_profile)
        overlay_path = active_profile
        active_profile.chmod(0o600)
        hvigor_environment = dict(build_environment)
        hvigor_environment["HVIGOR_USER_HOME"] = str(dependency_evidence["stagedHvigorHome"])
        try:
            _run(
                [str(tool_paths.hvigor), "--no-daemon", "--mode", "project",
                 "--node-home", str(tool_paths.node.parent.parent), "-p", "product=default",
                 "-p", "buildMode=release", "clean", "assembleApp"],
                cwd=snapshot / "harmony", environment=hvigor_environment, log=log,
                phase="hvigor-release-app", timeout=1800,
                raw_root=secure / "tmp", secrets=secrets,
            )
        finally:
            wipe_secret_file(overlay_path)
            overlay_path = None
            wipe_secret_file(snapshot / "harmony/build-profile.json5")
        remove_secret_copies(secure, (secrets.store, secrets.key), ())
        verify_source_snapshot(snapshot, source_manifest)
        if hash_file(snapshot / "harmony/entry/build-profile.json5") != entry_profile_sha256:
            reject("entry-build-profile-changed")
        core["entryBuildProfileSha256"] = entry_profile_sha256
        verify_dependencies(request.dependency_cache, request.hvigor_cache, snapshot, dependency_evidence)
        artifact = _artifact_candidate(snapshot)
        completion_epoch = _validation_epoch(dependencies)
        if completion_epoch < preflight_epoch:
            reject("release-clock-regressed")
        _require_profile_valid_at_completion(overlay["profileSemantic"], completion_epoch)
        verifier_arguments = {
            "expected_leaf": request.expected_leaf_sha256,
            "expected_profile_sha256": provision.raw_sha256,
            "expected_profile_semantic_sha256": overlay["profileSemantic"]["sha256"],
            "certificate": certificate.snapshot, "now": completion_epoch,
        }
        try:
            if dependencies.artifact_verifier:
                identity = dependencies.artifact_verifier.verify(
                    artifact, tool_paths, **verifier_arguments
                )
            else:
                identity = _real_artifact_verifier(artifact, tool_paths, **verifier_arguments)
        except (HarmonyReleaseArtifactError, SigningProfileError):
            reject("release-artifact-postverify")
        for material in (certificate, provision, store_snapshot):
            verify_material_snapshot(material)
            verify_original_material(material)
        if _tool_evidence(tool_paths, rustup) != tool_evidence:
            reject("release-tool-changed")
        require_clean_source(repository, request.source_sha)
        if _authority_manifest(snapshot) != authority:
            reject("source-authority-changed")
        artifact_raw = artifact.read_bytes()
        artifact_sha = hashlib.sha256(artifact_raw).hexdigest()
        if artifact_sha != identity.get("sha256"):
            reject("artifact-read-binding")
        log.marker("classification=LOCAL_BOUND")
        log.marker("embedded-profile=HASH_AND_SEMANTIC_BOUND")
        log_raw = log.bytes()
        material_public = _material_public(
            certificate, provision, overlay, request.expected_leaf_sha256
        )
        receipt = {
            "contract": {"name": "superconnect.harmony-release-build-receipt", "version": 1},
            "classification": CLASSIFICATION,
            "source": {
                **source, "dirty": False,
                "archiveSha256": source_manifest["archiveSha256"],
                "sourceManifestSha256": source_manifest["manifestSha256"],
                "sourceFileCount": source_manifest["fileCount"],
                "authorityFiles": authority,
            },
            "dependencies": _public_dependencies(dependency_evidence),
            "tools": {
                "status": "LOCAL_HASH_BOUND_EXTERNAL_DEVECO",
                "evidence": tool_evidence,
            },
            "core": core,
            "materials": material_public,
            "profileValidation": {
                "preflightEpoch": preflight_epoch,
                "completionEpoch": completion_epoch,
                "status": "VALID_AT_BUILD_COMPLETION",
            },
            "artifact": {
                "file": "superconnect-standard-%s.app" % source["gitSha"][:12],
                "sha256": artifact_sha, "size": len(artifact_raw),
                "signerSha256": identity["signerSha256"],
                "embeddedProfileSha256": identity["embeddedProfileSha256"],
                "embeddedProfileSemanticSha256": identity["embeddedProfileSemanticSha256"],
                "identity": identity,
            },
            "logSha256": hashlib.sha256(log_raw).hexdigest(),
            "createdAtUtc": datetime.now(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z"),
        }
        wipe_material_snapshot(store_snapshot)
        store_snapshot = None
        remove_secret_copies(secure, (secrets.store, secrets.key), ())
        close_failed = False
        for material in material_handles:
            try:
                close_material(material)
            except ReleaseBuildBlocked:
                close_failed = True
        material_handles.clear()
        if close_failed:
            raise ReleaseBuildBlocked("material-parent-close")
        output = request.output_dir
        artifact_name = receipt["artifact"]["file"]
        try:
            shutil.rmtree(secure)
        except OSError:
            raise ReleaseBuildBlocked("secure-workspace-cleanup")
        publish_release_dossier(output, artifact_name, artifact_raw, log_raw, receipt)
        published = True
        return receipt
    finally:
        cleanup_blocked: str | None = None
        if overlay_path is not None:
            try:
                wipe_secret_file(overlay_path)
            except ReleaseBuildBlocked as error:
                cleanup_blocked = error.code
        if store_snapshot is not None:
            try:
                wipe_material_snapshot(store_snapshot)
            except ReleaseBuildBlocked as error:
                cleanup_blocked = cleanup_blocked or error.code
        close_failed = False
        for material in material_handles:
            try:
                close_material(material)
            except ReleaseBuildBlocked:
                close_failed = True
        material_handles.clear()
        if secure.exists() and not published:
            if cleanup_blocked is None:
                try:
                    remove_secret_copies(
                        secure, (secrets.store, secrets.key), (), fail_on_found=False
                    )
                except ReleaseBuildBlocked as error:
                    cleanup_blocked = error.code
            try:
                shutil.rmtree(secure)
            except OSError:
                raise ReleaseBuildBlocked("secure-workspace-rollback")
        if close_failed:
            raise ReleaseBuildBlocked("material-parent-close")
        if cleanup_blocked is not None:
            raise ReleaseBuildBlocked(cleanup_blocked)
