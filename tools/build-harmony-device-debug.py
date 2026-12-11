#!/usr/bin/env python3
"""Build one exact-source signed Harmony HAP for private HDC debugging only.

No HDC target id is accepted. Every result is explicitly classified
``DEBUG_SIDELOAD_ONLY`` and ``NOT_STORE_EVIDENCE``.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path
from typing import Sequence


TOOLS = Path(__file__).resolve().parent
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))

from harmony_device_debug import (  # noqa: E402
    BuildDependencies,
    BuildRequest,
    DebugBuildError,
    build_harmony_device_debug,
)
from harmony_device_debug.contracts import CLASSIFICATION  # noqa: E402


def _parser(repo: Path) -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--source-sha", required=True)
    parser.add_argument("--private-build-profile", required=True, type=Path)
    parser.add_argument("--output-dir", required=True, type=Path)
    parser.add_argument(
        "--deveco",
        type=Path,
        default=Path("/Applications/DevEco-Studio.app/Contents"),
    )
    parser.add_argument(
        "--hvigor-user-home",
        type=Path,
        default=repo / ".build" / "hvigor-user-home-2",
    )
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    repo = TOOLS.parent
    args = _parser(repo).parse_args(argv)
    try:
        receipt = build_harmony_device_debug(
            repo,
            BuildRequest(
                source_sha=args.source_sha,
                private_build_profile=args.private_build_profile,
                output_dir=args.output_dir,
                deveco=args.deveco,
                hvigor_user_home=args.hvigor_user_home,
            ),
        )
    except DebugBuildError as error:
        print("harmony_device_debug_build_invalid:" + str(error), file=sys.stderr)
        return 1
    artifact = receipt["artifact"]
    assert isinstance(artifact, dict)
    print(
        "harmony_device_debug_build_ok sourceSha=%s artifact=%s classification=%s"
        % (args.source_sha, artifact["file"], ",".join(CLASSIFICATION))
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())


__all__ = [
    "BuildDependencies",
    "BuildRequest",
    "DebugBuildError",
    "build_harmony_device_debug",
    "main",
]
