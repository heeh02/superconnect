#!/usr/bin/env python3
"""Exact public CLI for manifest-bound Android Core ABI device collection."""

from __future__ import annotations

import argparse
import sys
from pathlib import Path
from typing import Sequence

from android_core_abi_apk import AndroidCoreAbiApkError
from android_core_abi_collector import (
    AndroidCoreAbiCollectorError,
    AwaitingAndroidCoreAbiDevice,
    collect_android_core_abi,
)
from core_abi_product_paths import ProductPathError
from mobile_core_abi_product_behavior import MobileProductBehaviorError


class UniqueStore(argparse.Action):
    def __call__(self, parser, namespace, values, option_string=None):
        if getattr(namespace, self.dest, None) is not None:
            parser.error(f"duplicate option: {option_string}")
        setattr(namespace, self.dest, values)


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--release-manifest", required=True, type=Path, action=UniqueStore)
    parser.add_argument("--target", required=True, action=UniqueStore)
    parser.add_argument("--output", required=True, type=Path, action=UniqueStore)
    return parser.parse_args(argv)


def main(argv: Sequence[str]) -> int:
    args = parse_args(argv)
    try:
        collect_android_core_abi(args.release_manifest, args.target, args.output)
    except AwaitingAndroidCoreAbiDevice as error:
        detail = f" detail={error.detail}" if error.detail else ""
        print(f"awaiting-device reason={error.code}{detail}", file=sys.stderr)
        return 75
    except (
        AndroidCoreAbiCollectorError,
        AndroidCoreAbiApkError,
        MobileProductBehaviorError,
        ProductPathError,
        OSError,
    ) as error:
        code = getattr(error, "code", "io")
        detail = getattr(error, "detail", str(error))
        print(f"android-core-abi-collector-invalid code={code} detail={detail}", file=sys.stderr)
        return 1
    return 0
