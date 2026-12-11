#!/usr/bin/env python3
"""Verify one signed Harmony Standard HAP/App Pack with official SDK tools."""

from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path
from typing import Sequence

from harmony_release_archive import HarmonyReleaseArtifactError, OfficialLlvmNmSymbolInspector
from harmony_release_artifact import OfficialHapSignVerifier, inspect_harmony_release_artifact


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    deveco = Path(os.environ.get("SC_DEVECO_HOME", "/Applications/DevEco-Studio.app/Contents"))
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--artifact", required=True, type=Path)
    parser.add_argument("--expected-signer-sha256", required=True)
    parser.add_argument(
        "--java", type=Path,
        default=deveco / "jbr" / "Contents" / "Home" / "bin" / "java",
    )
    parser.add_argument(
        "--hap-sign-tool", type=Path,
        default=deveco / "sdk" / "default" / "openharmony" / "toolchains" / "lib"
        / "hap-sign-tool.jar",
    )
    parser.add_argument(
        "--llvm-nm", type=Path,
        default=deveco / "sdk" / "default" / "openharmony" / "native" / "llvm" / "bin"
        / "llvm-nm",
    )
    return parser.parse_args(argv)


def main(argv: Sequence[str]) -> int:
    args = parse_args(argv)
    try:
        identity = inspect_harmony_release_artifact(
            args.artifact,
            OfficialHapSignVerifier(
                args.java, args.hap_sign_tool, args.expected_signer_sha256
            ),
            OfficialLlvmNmSymbolInspector(args.llvm_nm),
        )
    except (HarmonyReleaseArtifactError, OSError) as error:
        code = error.code if isinstance(error, HarmonyReleaseArtifactError) else "io"
        detail = error.detail if isinstance(error, HarmonyReleaseArtifactError) else str(error)
        print("harmony_release_artifact_invalid code=%s detail=%s" % (code, detail), file=sys.stderr)
        return 1
    print(json.dumps(identity, ensure_ascii=False, sort_keys=True, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
