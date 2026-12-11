#!/usr/bin/env python3
"""Collect exact native-member Core ABI evidence from a connected Harmony device."""

from __future__ import annotations

import argparse
import sys
from pathlib import Path
from typing import Sequence

from harmony_core_abi_collector import HarmonyCollectorError, collect_evidence
from harmony_release_archive import HarmonyReleaseArtifactError
from mobile_core_abi_product_behavior import MobileProductBehaviorError


OPTIONS = ("--release-manifest", "--target", "--output")


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--release-manifest", required=True, type=Path)
    parser.add_argument("--target", required=True)
    parser.add_argument("--output", required=True, type=Path)
    if list(argv) not in (["-h"], ["--help"]):
        seen = set()
        index = 0
        while index < len(argv):
            option = argv[index]
            if option not in OPTIONS or option in seen or index + 1 >= len(argv):
                parser.error("options must be exact, unique, and carry one value")
            seen.add(option)
            index += 2
    return parser.parse_args(argv)


def main(argv: Sequence[str]) -> int:
    args = parse_args(argv)
    try:
        document = collect_evidence(
            args.release_manifest, args.target, args.output
        )
    except HarmonyCollectorError as error:
        if error.awaiting:
            print("awaiting-device reason=%s" % error.code, file=sys.stderr)
            return 75
        print("harmony-core-abi-collect-failed code=%s" % error.code, file=sys.stderr)
        return 1
    except (HarmonyReleaseArtifactError, MobileProductBehaviorError) as error:
        print("harmony-core-abi-collect-failed code=%s" % error.code, file=sys.stderr)
        return 1
    print(
        "harmony-core-abi-evidence-valid release=%s artifacts=2 output=%s"
        % (document["releaseId"], args.output)
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
