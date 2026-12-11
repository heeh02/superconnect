#!/usr/bin/env python3
"""Install one verified Harmony debug-build receipt onto one explicit HDC target."""

from __future__ import annotations

import argparse
import sys
from pathlib import Path
from typing import Sequence


TOOLS = Path(__file__).resolve().parent
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))

from harmony_device_install import (  # noqa: E402
    InstallError,
    InstallRequest,
    install_harmony_device_debug,
)


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--build-receipt", required=True, type=Path)
    parser.add_argument("--target", required=True)
    parser.add_argument("--output-dir", required=True, type=Path)
    parser.add_argument(
        "--deveco", type=Path,
        default=Path("/Applications/DevEco-Studio.app/Contents"),
        help="explicit DevEco Contents root; HDC and all verifiers are derived from it",
    )
    parser.add_argument(
        "--allow-downgrade", action="store_true",
        help="explicitly add -d to hdc install and record the authorization",
    )
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    args = _parser().parse_args(argv)
    try:
        receipt = install_harmony_device_debug(
            TOOLS.parent,
            InstallRequest(
                build_receipt=args.build_receipt, target=args.target,
                output_dir=args.output_dir, deveco=args.deveco,
                allow_downgrade=args.allow_downgrade,
            ),
        )
    except InstallError as error:
        print("harmony_device_debug_install_invalid:" + str(error), file=sys.stderr)
        return 1
    target = receipt["target"]
    assert isinstance(target, dict)
    print(
        "harmony_device_debug_install_ok status=%s targetIdentitySha256=%s "
        "classification=%s"
        % (
            receipt["status"], target["identitySha256"],
            ",".join(receipt["classification"]),
        )
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
