"""Build the pinned external Direct Runtime SDK for native product consumers."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

TOOLS = Path(__file__).resolve().parent
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))
from commercial_runtime_sdk_config import validate_config_successor
from commercial_runtime_sdk_inspection import (
    inspect_package_set, validate_header_functions, validate_pin,
)

ROOT = TOOLS.parent
PIN = ROOT / "commercial/sdk/source-v2.json"
HEADER = ROOT / "commercial/sdk/include/commercial_sdk.h"
PACKAGE_SET = ROOT / "commercial/sdk/package-set-v2.json"
CONFIG_SUCCESSOR = ROOT / "commercial/sdk/config-successor-v2.json"
MAC_TARGETS = ("aarch64-apple-darwin", "x86_64-apple-darwin")
TARGETS = (*MAC_TARGETS, "aarch64-linux-android", "apple-universal")


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def output(command: list[str], **kwargs) -> str:
    return subprocess.check_output(command, text=True, **kwargs).strip()


def validate_source(source: Path, pin: dict, header: Path) -> None:
    actual = output(["git", "-C", str(source), "rev-parse", "HEAD"])
    if actual != pin["sourceGitSha"]:
        raise ValueError(f"source-sha: expected {pin['sourceGitSha']}, got {actual}")
    if "sourceTreeSha" in pin:
        actual_tree = output(["git", "-C", str(source), "rev-parse", "HEAD^{tree}"])
        if actual_tree != pin["sourceTreeSha"]:
            raise ValueError(
                f"source-tree-sha: expected {pin['sourceTreeSha']}, got {actual_tree}"
            )
    if output(["git", "-C", str(source), "status", "--porcelain", "--untracked-files=all"]):
        raise ValueError("source-not-clean")
    inputs = [
        (source / pin["headerPath"], pin["headerSha256"]),
        (header, pin["headerSha256"]),
        (source / "Cargo.lock", pin["cargoLockSha256"]),
    ]
    for path, expected in inputs:
        if sha256(path) != expected:
            raise ValueError(f"source-input-hash: {path.name}")
    if "requiredFunctions" in pin:
        validate_header_functions(header, pin)


def android_minimum_api() -> int:
    source = (ROOT / "android/core-wire/build.gradle.kts").read_text()
    match = re.search(r"(?m)^\s*minSdk\s*=\s*(\d+)", source)
    if match is None:
        raise ValueError("android-min-sdk-not-numeric")
    return int(match.group(1))


def android_environment(ndk: Path, expected_version: str) -> dict[str, str]:
    properties = dict(
        row.split("=", 1) for row in (ndk / "source.properties").read_text().splitlines()
        if "=" in row
    )
    revision = next((value.strip() for key, value in properties.items()
                     if key.strip() == "Pkg.Revision"), None)
    if revision != expected_version:
        raise ValueError(f"ndk-version: expected {expected_version}, got {revision}")
    host = "darwin-x86_64" if sys.platform == "darwin" else "linux-x86_64"
    binaries = ndk / "toolchains/llvm/prebuilt" / host / "bin"
    compiler = binaries / f"aarch64-linux-android{android_minimum_api()}-clang"
    archiver = binaries / "llvm-ar"
    if not compiler.is_file() or not archiver.is_file():
        raise ValueError("ndk-tool-missing")
    return {
        "CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER": str(compiler),
        "CC_aarch64_linux_android": str(compiler),
        "AR_aarch64_linux_android": str(archiver),
    }


def macos_environment() -> dict[str, str]:
    info = plistlib.loads((ROOT / "mac/app/Info.plist").read_bytes())
    return {"MACOSX_DEPLOYMENT_TARGET": info["LSMinimumSystemVersion"]}


def universal_metadata(components: list[dict], archive: Path) -> dict:
    arm, intel = components
    if tuple(item["target"] for item in components) != MAC_TARGETS:
        raise ValueError("universal-component-targets")
    for field in ("sourceGitSha", "abiVersion", "cargoLockSha256", "header", "macosDeploymentTarget"):
        if arm[field] != intel[field]:
            raise ValueError(f"universal-component-mismatch: {field}")
    receipt = dict(arm)
    receipt.update({
        "target": "apple-universal",
        "archive": {"path": "lib/libcommercial_sdk_ffi.a", "sha256": sha256(archive),
                    "size": archive.stat().st_size},
        "components": [{"target": item["target"], "archive": item["archive"]}
                       for item in components],
    })
    return receipt


def build_universal(source: Path, destination: Path) -> None:
    if sys.platform != "darwin":
        raise ValueError("universal-build-requires-macos")
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="sc-sdk-universal-", dir=destination.parent) as temporary:
        packages = [Path(temporary) / target for target in MAC_TARGETS]
        for target, package in zip(MAC_TARGETS, packages):
            build(source, target, package, None)
        components = [json.loads((package / "build.json").read_text()) for package in packages]
        archive = Path(temporary) / "libcommercial_sdk_ffi.a"
        subprocess.run(["/usr/bin/lipo", "-create", *[
            str(package / "lib/libcommercial_sdk_ffi.a") for package in packages
        ], "-output", str(archive)], check=True)
        for architecture in ("arm64", "x86_64"):
            subprocess.run(
                ["/usr/bin/lipo", str(archive), "-verify_arch", architecture],
                check=True,
            )
        receipt = universal_metadata(components, archive)
        (destination / "include").mkdir(parents=True, exist_ok=True)
        (destination / "lib").mkdir(parents=True, exist_ok=True)
        shutil.copyfile(HEADER, destination / "include/commercial_sdk.h")
        shutil.copyfile(archive, destination / "lib/libcommercial_sdk_ffi.a")
        (destination / "build.json").write_text(json.dumps(receipt, indent=2) + "\n")
    print(f"commercial-runtime-sdk-built: {destination}")


def build(source: Path, target: str, destination: Path, ndk: Path | None) -> None:
    if target == "apple-universal":
        build_universal(source, destination)
        return
    pin = validate_pin(json.loads(PIN.read_text()))
    validate_source(source, pin, HEADER)
    wrapper = str(ROOT / "tools/with-rust-toolchain.sh")
    installed = output([wrapper, "rustup", "target", "list", "--installed"]).splitlines()
    if target not in installed:
        raise ValueError(f"rust-target-not-installed: {target}")
    compiler = output([wrapper, "rustc", "-Vv"])
    cargo = output([wrapper, "cargo", "-V"])
    cache = Path(os.environ.get("SC_COMMERCIAL_RUNTIME_SDK_CARGO_TARGET_DIR",
                                ROOT / ".build/commercial-runtime-sdk-cargo")).resolve()
    environment = os.environ.copy()
    environment["CARGO_TARGET_DIR"] = str(cache)
    deployment_target = None
    if target.endswith("-apple-darwin"):
        environment.update(macos_environment())
        deployment_target = environment["MACOSX_DEPLOYMENT_TARGET"]
    native_tools = None
    if target == "aarch64-linux-android":
        if ndk is None:
            raise ValueError("android-ndk-required")
        toolchains = json.loads((ROOT / "release/TOOLCHAINS.lock.json").read_text())
        version = toolchains["components"]["androidNdk"]["package"].split(";", 1)[1]
        native_environment = android_environment(ndk, version)
        environment.update(native_environment)
        native_tools = {key: {"path": value, "sha256": sha256(Path(value))}
                        for key, value in native_environment.items()}
    command = [wrapper, "cargo", "build", "--locked", "--release", "-p", pin["package"]]
    host = next(row.removeprefix("host: ") for row in compiler.splitlines()
                if row.startswith("host: "))
    if target != host:
        command.extend(["--target", target])
    subprocess.run(command, cwd=source, env=environment, check=True)
    validate_source(source, pin, HEADER)
    archive = cache / ("release" if target == host else f"{target}/release")
    archive /= "libcommercial_sdk_ffi.a"
    if not archive.is_file() or archive.stat().st_size == 0:
        raise ValueError("sdk-archive-missing")
    (destination / "include").mkdir(parents=True, exist_ok=True)
    (destination / "lib").mkdir(parents=True, exist_ok=True)
    shutil.copyfile(HEADER, destination / "include/commercial_sdk.h")
    shutil.copyfile(archive, destination / "lib/libcommercial_sdk_ffi.a")
    receipt = {
        "contract": "superconnect.commercial-runtime-sdk-build.v1",
        "sourceGitSha": pin["sourceGitSha"], "abiVersion": pin["abiVersion"],
        "target": target, "rustc": compiler, "cargo": cargo,
        "macosDeploymentTarget": deployment_target,
        "androidMinSdk": android_minimum_api() if target == "aarch64-linux-android" else None,
        "cargoLockSha256": pin["cargoLockSha256"], "nativeTools": native_tools,
        "archive": {"path": "lib/libcommercial_sdk_ffi.a", "sha256": sha256(archive),
                    "size": archive.stat().st_size},
        "header": {"path": "include/commercial_sdk.h", "sha256": sha256(HEADER)},
    }
    (destination / "build.json").write_text(json.dumps(receipt, indent=2) + "\n")
    print(f"commercial-runtime-sdk-built: {destination}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path)
    parser.add_argument("--target", choices=TARGETS)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--ndk", type=Path)
    parser.add_argument("--inspect-root", type=Path)
    parser.add_argument("--package-id", action="append")
    parser.add_argument("--symbol-tool", type=Path)
    parser.add_argument("--receipt", type=Path)
    args = parser.parse_args()
    try:
        if args.inspect_root:
            if args.source or args.target or args.output or args.ndk or not args.symbol_tool:
                parser.error("inspection requires --inspect-root and --symbol-tool only")
            pin = validate_pin(json.loads(PIN.read_text()))
            if sha256(HEADER) != pin["headerSha256"]:
                raise ValueError("checked-in-header-hash")
            validate_header_functions(HEADER, pin)
            package_set = json.loads(PACKAGE_SET.read_text())
            config_successor = json.loads(CONFIG_SUCCESSOR.read_text())
            config_summary = validate_config_successor(config_successor, pin, package_set)
            receipt = inspect_package_set(
                args.inspect_root.resolve(), pin, package_set, args.symbol_tool,
                set(args.package_id) if args.package_id else None,
            )
            receipt["packageSetSha256"] = sha256(PACKAGE_SET)
            receipt["configSuccessorSha256"] = sha256(CONFIG_SUCCESSOR)
            receipt["configSummary"] = config_summary
            if args.receipt:
                args.receipt.parent.mkdir(parents=True, exist_ok=True)
                args.receipt.write_text(json.dumps(receipt, indent=2) + "\n")
            identifiers = ",".join(item["id"] for item in receipt["packages"])
            print(f"commercial-runtime-sdk-package:PASS:{receipt['sourceGitSha']}:{identifiers}")
        else:
            if not args.source or not args.target or not args.output or args.package_id \
                    or args.symbol_tool or args.receipt:
                parser.error("build requires --source, --target and --output")
            build(args.source.resolve(), args.target, args.output.resolve(),
                  args.ndk.resolve() if args.ndk else None)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"commercial-runtime-sdk-error: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
