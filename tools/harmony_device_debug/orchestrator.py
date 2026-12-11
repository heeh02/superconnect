"""Exact-source orchestration and machine receipts for Harmony device-debug HAPs."""
from __future__ import annotations
import hashlib
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Sequence

from harmony_device_debug.contracts import (
    BUILD_MODE,
    BUNDLE_ID,
    CLASSIFICATION,
    CORE_PROFILE,
    CORE_VARIANT,
    DEBUG_CAPABILITIES,
    DEBUG_ROLES,
    OUTPUT_HAP_PREFIX,
    PRIVATE_LOG_KEYS,
    PRODUCT_MARKER,
    SOURCE_BOUND_HELPERS,
    SOURCE_SHA,
    TARGET,
    BuildDependencies,
    BuildRequest,
    ToolPaths,
    directory,
    hash_file,
    load_json5,
    reject,
    source_product,
    tool_paths,
    validate_debug_profile,
)
from harmony_device_debug.prebuilt import (
    commercial_archive_evidence,
    core_receipt,
    pinned_rust_llvm_nm,
)
from harmony_device_debug.signing import OfficialDebugHapVerifier, OfficialDebugProfileVerifier
from harmony_device_debug.workspace import (
    publish_complete_output,
    select_signed_hap,
    stage_dependency_tree,
    verify_dependency_tree,
)


class SanitizedLog:
    def __init__(self, redactions: Sequence[str]) -> None:
        self.redactions = tuple(
            sorted({item for item in redactions if item}, key=len, reverse=True)
        )
        self.parts: list[str] = []

    def _clean(self, value: str) -> str:
        for secret in self.redactions:
            value = value.replace(secret, "<redacted>")
        lines = [
                "<private-signing-config-line-redacted>"
                if any(key in line for key in PRIVATE_LOG_KEYS)
                else line
            for line in value.splitlines()
        ]
        return "\n".join(lines)

    def record(self, phase: str, result: subprocess.CompletedProcess[str]) -> None:
        self.parts.append("phase=%s exit=%d" % (phase, result.returncode))
        if result.stdout:
            self.parts.append("stdout:\n" + self._clean(result.stdout))
        if result.stderr:
            self.parts.append("stderr:\n" + self._clean(result.stderr))

    def record_quiet(self, phase: str, result: subprocess.CompletedProcess[str]) -> None:
        self.parts.append("phase=%s exit=%d stdout=OMITTED" % (phase, result.returncode))
        if result.stderr:
            self.parts.append("stderr:\n" + self._clean(result.stderr))

    def marker(self, value: str) -> None:
        self.parts.append(value)

    def bytes(self) -> bytes:
        return ("\n".join(self.parts).rstrip() + "\n").encode("utf-8")


def _run(
    command: Sequence[str],
    *,
    cwd: Path,
    environment: dict[str, str],
    log: SanitizedLog,
    phase: str,
    timeout: int,
) -> subprocess.CompletedProcess[str]:
    try:
        result = subprocess.run(
            list(command), cwd=cwd, env=environment, check=False,
            capture_output=True, text=True, timeout=timeout,
        )
    except (OSError, subprocess.TimeoutExpired):
        reject(phase + "-failed")
    log.record(phase, result)
    if result.returncode != 0:
        reject(phase + "-failed")
    return result


def _run_quiet_output(
    command: Sequence[str],
    *,
    cwd: Path,
    environment: dict[str, str],
    log: SanitizedLog,
    phase: str,
    timeout: int,
) -> subprocess.CompletedProcess[str]:
    try:
        result = subprocess.run(
            list(command), cwd=cwd, env=environment, check=False,
            capture_output=True, text=True, timeout=timeout,
        )
    except (OSError, subprocess.TimeoutExpired):
        reject(phase + "-failed")
    log.record_quiet(phase, result)
    if result.returncode != 0:
        reject(phase + "-failed")
    return result


def _git(repo: Path, *arguments: str) -> str:
    try:
        result = subprocess.run(
            ["git", "-C", str(repo), *arguments],
            check=False,
            capture_output=True,
            text=True,
            env={
                "HOME": os.environ.get("HOME") or "/tmp",
                "LANG": "C",
                "LC_ALL": "C",
                "PATH": os.environ.get("PATH") or "/usr/bin:/bin:/usr/sbin:/sbin",
            },
        )
    except OSError:
        reject("git-failed")
    if result.returncode != 0:
        reject("git-failed")
    return result.stdout.rstrip("\r\n")


def _validate_source_tools(live_root: Path, worktree: Path) -> None:
    for relative in SOURCE_BOUND_HELPERS:
        live, fixed = live_root / relative, worktree / relative
        if not live.is_file() or not fixed.is_file() or hash_file(live) != hash_file(fixed):
            reject("source-tool-binding")


def _overlay_entry_profile(path: Path) -> None:
    document = load_json5(path, private=False, code="entry-profile-invalid")
    build = document.get("buildOption")
    native = build.get("externalNativeOptions") if isinstance(build, dict) else None
    if not isinstance(native, dict):
        reject("entry-profile-native-options")
    arguments = native.get("arguments")
    if not isinstance(arguments, str) or not arguments.strip():
        reject("entry-profile-native-arguments")
    if "SUPERCONNECT_CORE_ARCHIVE_MODE" in arguments:
        reject("entry-profile-core-mode-preexisting")
    native["arguments"] = (
        arguments.rstrip() + " -DSUPERCONNECT_CORE_ARCHIVE_MODE=verified-prebuilt"
    )
    path.write_bytes(json.dumps(document, indent=2).encode("utf-8") + b"\n")
    path.chmod(0o600)


def _expected_overlay_status(worktree: Path) -> None:
    actual = sorted(
        _git(worktree, "status", "--porcelain=v1", "--untracked-files=all").splitlines()
    )
    expected = sorted(
        [" M harmony/build-profile.json5", " M harmony/entry/build-profile.json5"]
    )
    if actual != expected:
        reject("temporary-overlay-scope")


def _environment(
    tools: ToolPaths, request: BuildRequest, worktree: Path, temporary_root: Path
) -> dict[str, str]:
    environment = {
        "HOME": os.environ.get("HOME") or "/tmp",
        "TMPDIR": str(temporary_root),
        "LANG": "C",
        "LC_ALL": "C",
        "PATH": str(tools.node.parent) + os.pathsep + (
            os.environ.get("PATH") or "/usr/bin:/bin:/usr/sbin:/sbin"
        ),
        "DEVECO_SDK_HOME": str(request.deveco / "sdk"),
        "JAVA_HOME": str(request.deveco / "jbr/Contents/Home"),
        "NODE_HOME": str(request.deveco / "tools/node"),
        "HVIGOR_USER_HOME": str(request.hvigor_user_home),
        "SC_CORE_FFI_OUTPUT_ROOT": str(worktree / ".build/core-ffi"),
        "SC_CORE_CARGO_TARGET_DIR": str(worktree / ".build/core-ffi-cargo-target"),
        "SC_COMMERCIAL_FFI_OUTPUT_ROOT": str(worktree / ".build/commercial-ffi"),
        "SC_COMMERCIAL_CARGO_TARGET_DIR": str(
            worktree / ".build/commercial-ffi-cargo-target"
        ),
        "PYTHONDONTWRITEBYTECODE": "1",
    }
    for name in ("RUSTUP_HOME", "CARGO_HOME"):
        if os.environ.get(name):
            environment[name] = os.environ[name]
    return environment


def _validate_identity(
    identity: dict[str, object], expected: dict[str, object], hap: Path, signer: str
) -> None:
    if identity.get("sha256") != hash_file(hap):
        reject("artifact-changed")
    if (
        identity.get("bundleId") != expected["bundleId"]
        or identity.get("version") != expected["version"]
        or identity.get("build") != expected["build"]
        or identity.get("versionCode") != expected["versionCode"]
        or identity.get("debug") is not True
        or identity.get("module") != expected["module"]
        or identity.get("capabilities") != list(DEBUG_CAPABILITIES)
        or identity.get("roles") != list(DEBUG_ROLES)
        or identity.get("productMarkers") != [PRODUCT_MARKER]
        or identity.get("coreAbiComposition") != "VERIFIED"
        or identity.get("signerSha256") != signer
    ):
        reject("artifact-identity-binding")


def build_harmony_device_debug(
    live_root: Path,
    request: BuildRequest,
    dependencies: BuildDependencies | None = None,
) -> dict[str, object]:
    live_root = live_root.absolute()
    request = BuildRequest(
        source_sha=request.source_sha,
        private_build_profile=request.private_build_profile.absolute(),
        output_dir=request.output_dir.absolute(),
        deveco=request.deveco.absolute(),
        hvigor_user_home=request.hvigor_user_home.absolute(),
    )
    if not SOURCE_SHA.fullmatch(request.source_sha):
        reject("source-sha")
    directory(live_root, "repository")
    directory(request.hvigor_user_home, "hvigor-user-home")
    tools = tool_paths(request.deveco)
    resolved = _git(live_root, "rev-parse", "--verify", request.source_sha + "^{commit}")
    if resolved != request.source_sha:
        reject("source-sha-not-exact")
    if request.output_dir.exists() or request.output_dir.is_symlink():
        reject("output-must-be-new")
    secure_root = Path(tempfile.mkdtemp(prefix="sc-harmony-device-debug-"))
    secure_root.chmod(0o700)
    worktree, worktree_added = secure_root / "source", False
    try:
        bootstrap = SanitizedLog((str(secure_root),))
        environment = _environment(tools, request, worktree, secure_root)
        _run(
            [
                "git", "-C", str(live_root), "worktree", "add", "--detach",
                str(worktree), request.source_sha,
            ],
            cwd=live_root, environment=environment, log=bootstrap,
            phase="detached-worktree", timeout=120,
        )
        worktree_added = True
        if (
            _git(worktree, "rev-parse", "HEAD") != request.source_sha
            or _git(worktree, "rev-parse", "--abbrev-ref", "HEAD") != "HEAD"
        ):
            reject("detached-source-binding")
        source_tree = _git(worktree, "rev-parse", "HEAD^{tree}")
        if _git(worktree, "status", "--porcelain=v1", "--untracked-files=all"):
            reject("source-not-clean")
        current_builder, fixed_builder = (
            live_root / "tools/build-harmony-device-debug.py",
            worktree / "tools/build-harmony-device-debug.py",
        )
        if hash_file(current_builder) != hash_file(fixed_builder):
            reject("source-builder-binding")
        dependencies = dependencies or BuildDependencies(enforce_source_tool_binding=True)
        if dependencies.enforce_source_tool_binding:
            _validate_source_tools(live_root, worktree)
        dependency_evidence = stage_dependency_tree(live_root, worktree)
        expected = source_product(worktree)
        signing = validate_debug_profile(
            worktree / "harmony/build-profile.json5", request.private_build_profile
        )
        profile_verifier = dependencies.profile_verifier or OfficialDebugProfileVerifier(
            tools.java, tools.provision_sign_tool
        )
        profile_evidence = profile_verifier.verify(
            signing.profile, BUNDLE_ID, signing.certificate_sha256
        )
        if profile_evidence != {
            "bundleId": BUNDLE_ID,
            "certificateSha256": signing.certificate_sha256,
            "profileType": "debug",
            "status": "OFFICIAL_VERIFY_PROFILE_PASS",
        }:
            reject("official-profile-verifier-failed")
        log = SanitizedLog(
            (str(secure_root), *signing.redactions, *getattr(profile_verifier, "private_redactions", ()))
        )
        log.parts.extend(bootstrap.parts)
        log.marker("official-profile=OFFICIAL_VERIFY_PROFILE_PASS")
        output_root = worktree / "harmony/entry/build/default/outputs"
        if output_root.exists() and any(output_root.rglob("*.hap")):
            reject("stale-artifact-before-build")
        _run(
            [
                str(worktree / "tools/build-core-ffi.sh"), "--target", TARGET,
                "--profile", CORE_PROFILE, "--variant", CORE_VARIANT,
            ],
            cwd=worktree, environment=environment, log=log,
            phase="core-build", timeout=1800,
        )
        if _git(worktree, "status", "--porcelain=v1", "--untracked-files=all"):
            reject("source-dirty-after-core")
        core_root = worktree / ".build/core-ffi" / TARGET / CORE_PROFILE
        archive = core_root / "libsuperconnect_core.a"
        manifest = core_root / "core-abi-manifest-v1.json"
        receipt_path = core_root / "core-ffi-receipt-v1.json"
        _run(
            [
                sys.executable, str(worktree / "tools/core_ffi_receipt.py"), "verify",
                "--archive", str(archive), "--abi-manifest", str(manifest),
                "--target", TARGET, "--profile", CORE_PROFILE, "--variant", CORE_VARIANT,
                "--receipt", str(receipt_path), "--require-clean",
            ],
            cwd=worktree, environment=environment, log=log,
            phase="core-receipt-verification", timeout=300,
        )
        core = core_receipt(
            receipt_path, archive, manifest,
            source_sha=request.source_sha, source_tree=source_tree,
        )
        _run(
            [
                str(worktree / "tools/build-commercial-ffi.sh"),
                "--target", TARGET, "--profile", CORE_PROFILE,
            ],
            cwd=worktree, environment=environment, log=log,
            phase="commercial-build", timeout=1800,
        )
        if _git(worktree, "status", "--porcelain=v1", "--untracked-files=all"):
            reject("source-dirty-after-commercial")
        commercial_archive = (
            worktree / ".build/commercial-ffi" / TARGET / CORE_PROFILE
            / "libsuperconnect_commercial.a"
        )
        commercial_nm = pinned_rust_llvm_nm(worktree, environment)
        symbol_result = _run_quiet_output(
            [str(commercial_nm), "-gj", "--defined-only", str(commercial_archive)],
            cwd=worktree, environment=environment, log=log,
            phase="commercial-symbol-verification", timeout=300,
        )
        log.marker("commercial-symbol-tool=PINNED_RUST_SYSROOT")
        commercial = commercial_archive_evidence(
            commercial_archive,
            source_sha=request.source_sha,
            source_tree=source_tree,
            symbols_stdout=symbol_result.stdout,
            cargo_manifest=worktree / "commercial/rust/Cargo.toml",
            cargo_lock=worktree / "commercial/rust/Cargo.lock",
            build_script=worktree / "tools/build-commercial-ffi.sh",
            public_header=worktree / "commercial/include/superconnect_commercial.h",
            rust_toolchain=worktree / "rust-toolchain.toml",
            symbol_tool=commercial_nm,
        )
        temporary_profile = worktree / "harmony/build-profile.json5"
        temporary_profile.write_bytes(signing.overlay_bytes)
        temporary_profile.chmod(0o600)
        _overlay_entry_profile(worktree / "harmony/entry/build-profile.json5")
        _expected_overlay_status(worktree)
        started_ns = time.time_ns()
        _run(
            [
                str(tools.hvigor), "--no-daemon", "clean", "assembleHap",
                "-p", "product=default", "-p", "buildMode=debug",
            ],
            cwd=worktree / "harmony", environment=environment, log=log,
            phase="hvigor-debug-hap", timeout=1800,
        )
        _expected_overlay_status(worktree)
        verify_dependency_tree(worktree, dependency_evidence)
        hap, hap_set = select_signed_hap(output_root)
        try:
            status = hap.lstat()
        except OSError:
            reject("debug-hap-file")
        if (
            hap.is_symlink() or not stat.S_ISREG(status.st_mode) or status.st_size < 1
            or status.st_mtime_ns + 2_000_000_000 < started_ns
        ):
            reject("old-or-unsafe-debug-hap")
        artifact_verifier = dependencies.artifact_verifier or OfficialDebugHapVerifier(
            tools.java, tools.hap_sign_tool, tools.llvm_nm, signing.profile_sha256
        )
        identity = artifact_verifier.verify(hap, signing.certificate_sha256)
        if not isinstance(identity, dict):
            reject("official-hap-verifier-failed")
        _validate_identity(identity, expected, hap, signing.certificate_sha256)
        artifact_sha256 = hash_file(hap)
        log.marker("official-hap=OFFICIAL_VERIFY_APP_PASS")
        log.marker("composition=STANDARD_CORE_ABI_PASS")
        artifact_name = OUTPUT_HAP_PREFIX + request.source_sha[:12] + ".hap"
        artifact_raw = hap.read_bytes()
        if hashlib.sha256(artifact_raw).hexdigest() != artifact_sha256:
            reject("artifact-changed")
        if hash_file(hap) != artifact_sha256:
            reject("artifact-changed")
        log_raw = log.bytes()
        receipt: dict[str, object] = {
            "contract": {
                "name": "superconnect.harmony-device-debug-build-receipt", "version": 1,
            },
            "classification": list(CLASSIFICATION),
            "source": {
                "gitSha": request.source_sha, "gitTree": source_tree, "dirty": False,
                "checkout": "DETACHED_EXACT_SHA",
            },
            "product": {
                "edition": "standard", "bundleId": expected["bundleId"],
                "version": expected["version"], "build": expected["build"],
                "versionCode": expected["versionCode"], "buildMode": BUILD_MODE,
                "moduleDebug": True, "module": "entry",
                "deviceTypes": ["phone", "tablet"], "roles": list(DEBUG_ROLES),
                "productMarkers": [PRODUCT_MARKER],
            },
            "dependencies": dependency_evidence,
            "core": core,
            "commercial": commercial,
            "signing": {
                "scheme": "HarmonyOS-debug",
                "certificateSha256": signing.certificate_sha256,
                "profileSha256": signing.profile_sha256,
                "profileStatus": "OFFICIAL_VERIFY_PROFILE_PASS",
                "artifactStatus": "OFFICIAL_VERIFY_APP_PASS",
            },
            "artifact": {
                "file": artifact_name, "sha256": artifact_sha256,
                "size": len(artifact_raw), "composition": "STANDARD_CORE_ABI_PASS",
                "hvigorOutputSet": hap_set,
            },
            "tools": {
                "builderSha256": hash_file(current_builder),
                "hvigorSha256": hash_file(tools.hvigor),
                "nodeSha256": hash_file(tools.node),
                "javaSha256": hash_file(tools.java),
                "provisionVerifierSha256": hash_file(tools.provision_sign_tool),
                "hapVerifierSha256": hash_file(tools.hap_sign_tool),
                "llvmNmSha256": hash_file(tools.llvm_nm),
                "commercialLlvmNmSha256": hash_file(commercial_nm),
            },
            "log": {
                "file": "build.raw.log", "sha256": hashlib.sha256(log_raw).hexdigest(),
                "privacy": "PRIVATE_VALUES_AND_PATHS_REDACTED",
            },
            "createdAtUtc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        }
        publish_complete_output(
            request.output_dir, artifact_name, artifact_raw, log_raw, receipt
        )
        return receipt
    finally:
        if worktree_added:
            subprocess.run(
                ["git", "-C", str(live_root), "worktree", "remove", "--force", str(worktree)],
                check=False, capture_output=True, text=True,
            )
        shutil.rmtree(secure_root, ignore_errors=True)
__all__ = ["build_harmony_device_debug"]
