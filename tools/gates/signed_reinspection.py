"""Host-bound signed-artifact reinspection primitives."""

from __future__ import annotations

import hashlib
import os
import platform as host_platform
import subprocess
import sys
from pathlib import Path
from typing import Any, Callable, Optional, Union

import runner
from gate_contract import (
    IPadArtifactExtras,
    PlatformArtifactExtras,
    ReleaseArtifactContext,
)
from gate_orchestrator import require_reinspected_identity as _validate_reinspected_identity
from gate_ipados_signed_reinspection import official_platform_reinspect, resolved_rustup
from windows_inspector_sources import rows as source_rows, WINDOWS_SOURCES


ROOT = Path(__file__).resolve().parents[2]
SUPPORTED_REINSPECTION_SET = {"macos", "harmonyos", "android", "ipados"}
SUPPORTED_REINSPECTION_COMBINATIONS = frozenset(
    {
        frozenset({"macos", "harmonyos"}),
        frozenset({"macos", "android"}),
        frozenset({"macos", "ipados"}),
    }
)
INSPECTOR_IDS = {
    "macos": "official-mac-release-reinspection-v1",
    "harmonyos": "official-harmony-release-reinspection-v1",
    "android": "official-android-release-reinspection-v1",
    "ipados": "official-ipados-release-reinspection-v1",
    "windows": "official-windows-release-reinspection-v1",
}
ANDROID_BUILD_TOOLS_VERSION = "35.0.0"
ANDROID_NDK_VERSION = "27.2.12479018"
COMMON_SOURCES = (
    "tools/gates/validate_evidence.py",
    "tools/gates/signed_reinspection.py",
    "tools/gates/gate_contract.py",
    "tools/gates/gate_orchestrator.py",
    "tools/gates/gate_source.py",
    "tools/gates/gate_execution.py",
    "tools/gates/runner.py",
    "tools/gates/gate_ipados_signed_reinspection.py",
    "tools/gates/windows_host_attestation.py",
    "tools/gates/windows_inspector_sources.py",
    "tools/gates/windows_signed_validation.py",
    "tools/release_manifest.py",
    "tools/release_manifest_v2.py",
    "tools/release_manifest_v3.py",
    "tools/release_manifest_v3_artifacts.py",
    "tools/release_core_abi.py",
)
SOURCE_BUNDLES = {
    "macos": COMMON_SOURCES + (
        "tools/verify-mac-release-artifact.py",
        "tools/mac_release_manifest.py",
        "tools/release_source_provenance.py",
        "tools/check-mac-release-identities.sh",
        "tools/lib/check-mac-release-identities-impl.zsh",
        "tools/check-mac-core-abi-behavior.sh",
        "tools/core_abi_behavior_evidence.py",
        "tools/with-apple-toolchain.sh",
        "mac/app/product-identities.conf",
        "mac/Sources/superconnect-app/App/AppMain.swift",
        "mac/Sources/superconnect-app/App/MacCoreABIObserverCommand.swift",
        "mac/Sources/SuperconnectCoreFFI/MacCoreABIObserver.c",
        "qa/contracts/core-abi-behavior-v1.vector.json",
    ),
    "harmonyos": COMMON_SOURCES + (
        "tools/verify-harmony-release-artifact.py",
        "tools/harmony_release_artifact.py",
        "tools/harmony_release_archive.py",
        "tools/harmony_release_metadata.py",
        "tools/harmony_elf_dynamic.py",
        "tools/release_compatibility_abi.py",
    ),
    "android": COMMON_SOURCES + (
        "tools/verify-android-release-artifact.py",
        "tools/android_standard_release_inspector.py",
        "tools/android_core_abi_apk.py",
        "tools/core_abi_product_paths.py",
        "tools/android_dex_inspection.py",
        "tools/android_aapt2_xmltree.py",
        "tools/android_manifest_contract.py",
        "tools/check-android-product-compositions.sh",
        "tools/android-recovery-composition-contract.zsh",
        "tools/android-product-composition-helpers.zsh",
        "tools/check-android-admission-boundary.sh",
        "tools/check-android-wire-boundary.sh",
        "tools/check-android-manifest-flavors.sh",
        "android/build-apk.sh",
        "android/app/build.gradle.kts",
        "android/app/src/main/AndroidManifest.xml",
        "android/app/src/standard/AndroidManifest.xml",
        "release/TOOLCHAINS.lock.json",
    ),
    "ipados": COMMON_SOURCES + (
        "ipados/reinspect-app-store-artifact.sh",
        "tools/ipados_release_identity.py",
        "tools/ipados_release_manifest.py",
        "tools/ipados_release_manifest_v3.py",
        "tools/core_ffi_receipt.py",
        "tools/build-core-ffi.sh",
        "tools/with-rust-toolchain.sh",
        "tools/lib/rust-toolchain.sh",
        "tools/core_ffi_build_inputs.py",
        "tools/core_abi_manifest.py",
        "tools/core_abi_extract.py",
        "tools/core_abi_model.py", "tools/core_abi_normalize.py",
        "tools/core_ffi_archive_validator.py", "tools/core_ffi_manifest_validator.py",
        "tools/core_ffi_receipt_common.py",
        "tools/release_manifest_v3_base.py",
        "tools/release_manifest_v3_copy.py",
        "tools/release_manifest_v3_publish.py",
        "tools/release_source_provenance.py",
        "release/TOOLCHAINS.lock.json", "rust-toolchain.toml",
    ),
    "windows": COMMON_SOURCES + WINDOWS_SOURCES,
}
HARMONY_ROOT = Path("/Applications/DevEco-Studio.app/Contents")
HARMONY_TOOLS = {
    "java": HARMONY_ROOT / "jbr/Contents/Home/bin/java",
    "hap-sign-tool": HARMONY_ROOT
    / "sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar",
    "llvm-nm": HARMONY_ROOT
    / "sdk/default/openharmony/native/llvm/bin/llvm-nm",
}
LegacyReinspector = Callable[[str, Path, str, str], tuple[int, Optional[dict[str, Any]]]]
TypedReinspector = Callable[[ReleaseArtifactContext, PlatformArtifactExtras], tuple[int, Optional[dict[str, Any]]]]
Reinspector = Union[LegacyReinspector, TypedReinspector]
BindingResolver = Callable[[str], dict[str, Any]]


class InspectorUnavailable(RuntimeError):
    def __init__(self, platform: str, detail: str) -> None:
        super().__init__(detail)
        self.platform = platform
        self.detail = detail


def _android_paths() -> dict[str, Path]:
    android_home = Path(os.environ.get("ANDROID_HOME") or
                        (Path.home() / "Library/Android/sdk")).absolute()
    java_home = Path(os.environ.get("JAVA_HOME") or
                     "/Applications/Android Studio.app/Contents/jbr/Contents/Home").absolute()
    build_tools = android_home / "build-tools" / ANDROID_BUILD_TOOLS_VERSION
    ripgrep = Path(os.environ.get("SC_PINNED_RG") or "/pinned-ripgrep-required/rg").absolute()
    llvm_nm = (
        android_home
        / "ndk"
        / ANDROID_NDK_VERSION
        / "toolchains/llvm/prebuilt/darwin-x86_64/bin/llvm-nm"
    )
    if not llvm_nm.exists():
        candidates = sorted(
            (
                android_home
                / "ndk"
                / ANDROID_NDK_VERSION
                / "toolchains/llvm/prebuilt"
            ).glob("*/bin/llvm-nm")
        )
        if len(candidates) == 1:
            llvm_nm = candidates[0]
    return {
        "android_home": android_home,
        "android_jar": android_home / "platforms/android-35/android.jar",
        "java": java_home / "bin/java",
        "java_home": java_home,
        "apksigner": build_tools / "apksigner",
        "aapt2": build_tools / "aapt2",
        "dexdump": build_tools / "dexdump",
        "llvm_nm": llvm_nm,
        "ripgrep": ripgrep,
        "composition_gate": ROOT / "tools/check-android-product-compositions.sh",
    }


def inspection_environment(*paths: Path) -> dict[str, str]:
    """Allow only non-injection process state needed by official host tools."""
    directories = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    for path in paths:
        parent = str(Path(path).parent)
        if parent not in directories:
            directories.append(parent)
    return {
        "HOME": os.environ.get("HOME") or "/tmp",
        "TMPDIR": os.environ.get("TMPDIR") or "/tmp",
        "LANG": "C",
        "LC_ALL": "C",
        "PATH": os.pathsep.join(directories),
    }


def _hash_regular(
    platform: str, identifier: str, path: Path, *, executable: bool
) -> dict[str, Any]:
    if path.is_symlink() or not path.is_file():
        raise InspectorUnavailable(platform, "%s is not a regular file: %s" % (identifier, path))
    if executable and not os.access(path, os.X_OK):
        raise InspectorUnavailable(platform, "%s is not executable: %s" % (identifier, path))
    digest = hashlib.sha256()
    try:
        with path.open("rb") as source:
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(chunk)
        size = path.stat().st_size
    except OSError as error:
        raise InspectorUnavailable(platform, "%s unreadable: %s" % (identifier, error))
    return {
        "id": identifier,
        "path": str(path),
        "sha256": digest.hexdigest(),
        "size": size,
        "executable": executable,
    }


def _resolved_stapler() -> Path:
    xcrun = Path("/usr/bin/xcrun")
    _hash_regular("macos", "xcrun", xcrun, executable=True)
    try:
        completed = subprocess.run(
            [str(xcrun), "--find", "stapler"],
            check=False,
            capture_output=True,
            text=True,
            env=inspection_environment(xcrun),
        )
    except OSError as error:
        raise InspectorUnavailable("macos", "xcrun stapler lookup failed: %s" % error)
    output = completed.stdout.strip()
    if completed.returncode != 0 or completed.stderr.strip() or not output:
        raise InspectorUnavailable("macos", "xcrun could not resolve stapler")
    path = Path(output)
    if not path.is_absolute() or "\n" in output or "\r" in output:
        raise InspectorUnavailable("macos", "xcrun returned an invalid stapler path")
    return path


def _resolved_python3(platform: str = "macos") -> Path:
    launcher = Path("/usr/bin/python3")
    _hash_regular(platform, "python3-launcher", launcher, executable=True)
    try:
        completed = subprocess.run(
            [
                str(launcher),
                "-I",
                "-c",
                "from pathlib import Path; import sys; print(Path(sys.executable).resolve())",
            ],
            check=False,
            capture_output=True,
            text=True,
            env=inspection_environment(launcher),
        )
    except OSError as error:
        raise InspectorUnavailable(platform, "system Python resolution failed: %s" % error)
    output = completed.stdout.strip()
    if completed.returncode != 0 or completed.stderr.strip() or not output:
        raise InspectorUnavailable(platform, "system Python runtime could not be resolved")
    path = Path(output)
    if not path.is_absolute() or "\n" in output or "\r" in output:
        raise InspectorUnavailable(platform, "system Python returned an invalid runtime path")
    _hash_regular(platform, "python3-runtime", path, executable=True)
    return path


def _rustup_identity_rows(platform: str, rustup: Path) -> list[dict[str, Any]]:
    if rustup.is_symlink():
        target = os.readlink(rustup)
        if not target or any(token in target for token in ("\0", "\n", "\r")):
            raise InspectorUnavailable(platform, "rustup launcher target is invalid")
        encoded = target.encode("utf-8")
        return [
            {"id": "rustup-launcher", "path": str(rustup),
             "sha256": hashlib.sha256(encoded).hexdigest(), "size": len(encoded),
             "executable": False, "symlinkTarget": target},
            _hash_regular(platform, "rustup-resolved", rustup.resolve(), executable=True),
        ]
    return [_hash_regular(platform, "rustup", rustup, executable=True)]


def official_tool_identities(platform: str) -> list[dict[str, Any]]:
    if host_platform.system() != "Darwin":
        raise InspectorUnavailable(platform, "signed reinspection requires a Darwin host")
    python_runtime = _resolved_python3(platform)
    if platform == "macos":
        paths = (
            ("python3-launcher", Path("/usr/bin/python3"), True),
            ("python3-runtime", python_runtime, True),
            ("codesign", Path("/usr/bin/codesign"), True),
            ("spctl", Path("/usr/sbin/spctl"), True),
            ("xcrun", Path("/usr/bin/xcrun"), True),
            ("stapler", _resolved_stapler(), True),
            ("identity-checker", ROOT / "tools/check-mac-release-identities.sh", True),
        )
    elif platform == "harmonyos":
        paths = (
            ("python3-launcher", Path("/usr/bin/python3"), True),
            ("python3-runtime", python_runtime, True),
            ("java", HARMONY_TOOLS["java"], True),
            ("hap-sign-tool", HARMONY_TOOLS["hap-sign-tool"], False),
            ("llvm-nm", HARMONY_TOOLS["llvm-nm"], True),
        )
    elif platform == "android":
        android = _android_paths()
        paths = (
            ("python3-launcher", Path("/usr/bin/python3"), True),
            ("python3-runtime", python_runtime, True),
            ("java", android["java"], True),
            ("zsh", Path("/bin/zsh"), True),
            ("apksigner", android["apksigner"], True),
            ("aapt2", android["aapt2"], True),
            ("dexdump", android["dexdump"], True),
            ("llvm-nm", android["llvm_nm"], True),
            ("ripgrep", android["ripgrep"], True),
            ("android-jar", android["android_jar"], False),
        )
    elif platform == "ipados":
        rustup = resolved_rustup()
        paths = (
            ("python3-launcher", Path("/usr/bin/python3"), True), ("python3-runtime", python_runtime, True),
            *[(name, Path("/usr/bin/" + name), True) for name in ("codesign", "security", "lipo", "nm", "ditto", "plutil")],
            ("zsh", Path("/bin/zsh"), True),
            ("with-rust-toolchain", ROOT / "tools/with-rust-toolchain.sh", True),
            ("ipados-reinspector", ROOT / "ipados/reinspect-app-store-artifact.sh", True),
        )
    else:
        raise runner.GateContractError("signed-reinspection-platform:" + platform)
    rows = [
        _hash_regular(platform, identifier, path, executable=executable)
        for identifier, path, executable in paths
    ]
    if platform == "ipados":
        rows.extend(_rustup_identity_rows(platform, rustup))
    if platform in {"macos", "ipados"}:
        identifier = "identity-checker" if platform == "macos" else "ipados-reinspector"
        relative = (
            "tools/check-mac-release-identities.sh"
            if platform == "macos" else "ipados/reinspect-app-store-artifact.sh"
        )
        next(row for row in rows if row["id"] == identifier)["path"] = relative
    return rows


def inspector_binding(
    platform: str,
    *,
    tool_identity_provider: Callable[[str], list[dict[str, Any]]] = official_tool_identities,
) -> dict[str, Any]:
    if platform not in SOURCE_BUNDLES:
        raise runner.GateContractError("signed-reinspection-platform:" + platform)
    sources = []
    for relative in SOURCE_BUNDLES[platform]:
        path = ROOT / relative
        if path.is_symlink() or not path.is_file():
            raise runner.GateContractError("signed-inspector-source:" + relative)
        raw = path.read_bytes()
        sources.append({
            "path": relative,
            "sha256": hashlib.sha256(raw).hexdigest(),
            "size": len(raw),
        })
    payload = {
        "contract": {"name": "superconnect.inspector-source-bundle", "version": 1},
        "platform": platform,
        "inspectorId": INSPECTOR_IDS[platform],
        "sources": sources,
        "tools": tool_identity_provider(platform),
    }
    digest = hashlib.sha256(runner.canonical_json(payload)).hexdigest()
    return {**payload, "inspectorDigest": digest}


def inspector_sources(platform: str) -> list[dict[str, Any]]:
    return source_rows(ROOT, SOURCE_BUNDLES[platform], platform)


def resolve_release_artifact(
    release_path: Path, artifact: dict[str, Any], platform: str
) -> Path:
    relative = runner.safe_relative(
        artifact["file"], "signed.release-artifact-path." + platform
    )
    base = release_path.parent.resolve()
    current = release_path.parent
    for part in Path(relative).parts:
        current /= part
        if current.is_symlink():
            raise runner.GateContractError("signed-release-artifact-symlink:" + platform)
    resolved = current.resolve()
    if not runner.is_within(resolved, base):
        raise runner.GateContractError("signed-release-artifact-escaped:" + platform)
    kind = artifact["kind"]
    if (kind == "file" and not current.is_file()) or (
        kind == "directory" and not current.is_dir()
    ):
        raise runner.GateContractError("signed-release-artifact-kind:" + platform)
    return current.absolute()


def official_reinspect(
    platform: Union[str, ReleaseArtifactContext],
    artifact: Union[Path, PlatformArtifactExtras],
    source_sha: str = "",
    signer_sha256: str = "",
    *,
    command_executor: Optional[Callable[..., Any]] = None,
) -> tuple[int, Optional[dict[str, Any]]]:
    if isinstance(platform, ReleaseArtifactContext):
        return official_platform_reinspect(
            platform, artifact, command_executor=command_executor
        )
    python_runtime = _resolved_python3(platform)
    if platform == "android":
        android = _android_paths()
        argv = [
            str(python_runtime),
            str(ROOT / "tools/verify-android-release-artifact.py"),
            "--artifact",
            str(artifact),
            "--expected-signer-sha256",
            signer_sha256,
            "--android-home",
            str(android["android_home"]),
            "--java-home",
            str(android["java_home"]),
            "--apksigner",
            str(android["apksigner"]),
            "--aapt2",
            str(android["aapt2"]),
            "--dexdump",
            str(android["dexdump"]),
            "--llvm-nm",
            str(android["llvm_nm"]),
            "--ripgrep", str(android["ripgrep"]),
            "--composition-gate",
            str(android["composition_gate"]),
        ]
    else:
        script = ROOT / (
            "tools/verify-mac-release-artifact.py"
            if platform == "macos"
            else "tools/verify-harmony-release-artifact.py"
        )
        argv = [
            str(python_runtime),
            str(script),
            "--artifact",
            str(artifact),
            "--expected-signer-sha256",
            signer_sha256,
        ]
        if platform == "macos":
            argv.extend(("--source-sha", source_sha))
    completed = subprocess.run(
        argv,
        cwd=ROOT,
        check=False,
        capture_output=True,
        text=True,
        env=inspection_environment(Path("/usr/bin/python3"), python_runtime),
    )
    if completed.returncode != 0:
        for output in (completed.stdout, completed.stderr):
            if output.strip():
                print(output.rstrip(), file=sys.stderr)
        code = completed.returncode if completed.returncode in {1, 73, 75} else 1
        return code, None
    if completed.stderr.strip():
        raise runner.GateContractError("signed-reinspection-noisy:" + platform)
    identity = runner.load_json_bytes(
        completed.stdout.encode("utf-8"), "signed.reinspection." + platform
    )
    if not isinstance(identity, dict):
        raise runner.GateContractError("signed-reinspection-output:" + platform)
    return 0, identity


def require_reinspected_identity(
    platform: str, identity: dict[str, Any], artifact: dict[str, Any],
    *, extras: PlatformArtifactExtras | None = None,
) -> None:
    _validate_reinspected_identity(platform, identity, artifact, extras=extras)


__all__ = [
    "BindingResolver", "INSPECTOR_IDS", "InspectorUnavailable", "Reinspector",
    "SUPPORTED_REINSPECTION_COMBINATIONS", "SUPPORTED_REINSPECTION_SET",
    "inspection_environment", "inspector_binding", "inspector_sources",
    "official_reinspect", "official_tool_identities", "require_reinspected_identity", "resolve_release_artifact",
]
