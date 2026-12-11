#!/usr/bin/env python3
"""Verify local dossier consistency and optionally bind an external receipt digest."""

from __future__ import annotations

import argparse
import os
import sys
from pathlib import Path
from typing import Sequence

from harmony_release_build.receipt import ReceiptVerificationError, verify_release_dossier


class SafeArgumentParser(argparse.ArgumentParser):
    def error(self, _message: str) -> None:
        raise ReceiptVerificationError("arguments")


def parser() -> argparse.ArgumentParser:
    value = SafeArgumentParser(description=__doc__, allow_abbrev=False)
    value.add_argument("--dossier", required=True, type=Path)
    value.add_argument(
        "--expected-receipt-sha256",
        help="receipt SHA-256 obtained independently from this dossier",
    )
    return value


def main(argv: Sequence[str]) -> int:
    try:
        arguments = parser().parse_args(argv)
    except ReceiptVerificationError as error:
        print("harmony_release_dossier_invalid: %s" % error.code, file=sys.stderr)
        return 64
    except SystemExit as error:
        return int(error.code)
    dossier = Path(os.path.abspath(os.fspath(arguments.dossier)))
    try:
        summary = verify_release_dossier(
            dossier, expected_receipt_sha256=arguments.expected_receipt_sha256
        )
    except ReceiptVerificationError as error:
        print("harmony_release_dossier_invalid: %s" % error.code, file=sys.stderr)
        return 1
    except Exception:
        print("harmony_release_dossier_invalid: verifier-internal", file=sys.stderr)
        return 1
    print(
        "harmony_release_dossier_valid source=%s receiptSha256=%s artifactSha256=%s "
        "artifactBytes=%d logSha256=%s logBytes=%d assurance=%s classification=LOCAL_BOUND"
        % (
            summary.source_sha, summary.receipt_sha256, summary.artifact_sha256,
            summary.artifact_size, summary.log_sha256, summary.log_size, summary.assurance,
        )
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
