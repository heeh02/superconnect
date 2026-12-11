#!/usr/bin/env python3
"""Reinspect one Android Standard release APK with the pinned product verifier."""

from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path

from android_core_abi_apk import AndroidCoreAbiApkError
from android_standard_release_inspector import (
    AndroidReleaseArtifactError,
    OfficialAndroidArtifactVerifier,
    pinned_ripgrep_sha256,
)


ROOT = Path(__file__).resolve().parent.parent
ANDROID_BUILD_TOOLS_VERSION = "35.0.0"
ANDROID_NDK_VERSION = "27.2.12479018"
PUBLIC_IDENTITY_KEYS = (
    "sha256",
    "bundleId",
    "version",
    "build",
    "signerSha256",
    "capabilities",
    "productMarkers",
    "roles",
)


def _defaults() -> dict[str, Path]:
    android_home = Path(
        os.environ.get("ANDROID_HOME")
        or (Path.home() / "Library/Android/sdk")
    ).absolute()
    java_home = Path(
        os.environ.get("JAVA_HOME")
        or "/Applications/Android Studio.app/Contents/jbr/Contents/Home"
    ).absolute()
    build_tools = android_home / "build-tools" / ANDROID_BUILD_TOOLS_VERSION
    llvm_nm = (
        android_home
        / "ndk"
        / ANDROID_NDK_VERSION
        / "toolchains/llvm/prebuilt/darwin-x86_64/bin/llvm-nm"
    )
    ripgrep = Path(os.environ.get("SC_PINNED_RG") or "/pinned-ripgrep-required/rg")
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
        "java_home": java_home,
        "apksigner": build_tools / "apksigner",
        "aapt2": build_tools / "aapt2",
        "dexdump": build_tools / "dexdump",
        "llvm_nm": llvm_nm,
        "ripgrep": ripgrep,
        "composition_gate": ROOT / "tools/check-android-product-compositions.sh",
    }


def parse_args() -> argparse.Namespace:
    defaults = _defaults()
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--artifact", required=True, type=Path)
    parser.add_argument("--expected-signer-sha256", required=True)
    parser.add_argument("--android-home", type=Path, default=defaults["android_home"])
    parser.add_argument("--java-home", type=Path, default=defaults["java_home"])
    parser.add_argument("--apksigner", type=Path, default=defaults["apksigner"])
    parser.add_argument("--aapt2", type=Path, default=defaults["aapt2"])
    parser.add_argument("--dexdump", type=Path, default=defaults["dexdump"])
    parser.add_argument("--llvm-nm", type=Path, default=defaults["llvm_nm"])
    parser.add_argument("--ripgrep", type=Path, default=defaults["ripgrep"])
    parser.add_argument(
        "--composition-gate",
        type=Path,
        default=defaults["composition_gate"],
    )
    return parser.parse_args()


def public_identity(identity: dict[str, object]) -> dict[str, object]:
    result = {key: identity[key] for key in PUBLIC_IDENTITY_KEYS}
    result["versionCode"] = result["build"]
    return result


def main() -> int:
    args = parse_args()
    try:
        identity = public_identity(OfficialAndroidArtifactVerifier(
            android_home=args.android_home,
            java_home=args.java_home,
            apksigner=args.apksigner,
            aapt2=args.aapt2,
            dexdump=args.dexdump,
            llvm_nm=args.llvm_nm,
            ripgrep=args.ripgrep,
            expected_ripgrep_sha256=pinned_ripgrep_sha256(
                ROOT / "release/TOOLCHAINS.lock.json"
            ),
            composition_gate=args.composition_gate,
            expected_signer_sha256=args.expected_signer_sha256,
        ).inspect(args.artifact))
    except (AndroidReleaseArtifactError, AndroidCoreAbiApkError) as error:
        code = getattr(error, "code", "artifact")
        detail = getattr(error, "detail", str(error))
        print(
            "android-release-artifact-invalid code=%s detail=%s" % (code, detail),
            file=sys.stderr,
        )
        return 73 if code in {"android-sdk", "tool", "llvm-nm"} else 1
    except OSError as error:
        print("android-release-artifact-invalid code=io detail=%s" % error, file=os.sys.stderr)
        return 73
    print(json.dumps(identity, sort_keys=True, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
