#!/usr/bin/env python3
"""Validate one offline Mac companion submission pack without publishing it."""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

from mac_harmony_companion_submission import SubmissionError, verify_submission


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--pack", required=True, type=Path)
    parser.add_argument("--expected-signer-sha256")
    parser.add_argument("--expected-source-sha")
    readiness = parser.add_mutually_exclusive_group()
    readiness.add_argument("--require-offline-ready", action="store_true")
    readiness.add_argument("--require-ready", action="store_true")
    args = parser.parse_args()
    try:
        status = verify_submission(
            args.pack,
            expected_signer_sha256=args.expected_signer_sha256,
            expected_source_sha=args.expected_source_sha,
            require_offline_ready=args.require_offline_ready,
            require_ready=args.require_ready,
        )
    except (SubmissionError, OSError) as error:
        if isinstance(error, SubmissionError):
            print("mac-harmony-companion-submission-invalid code=%s path=%s detail=%s" %
                  (error.code, error.path, error.detail), file=sys.stderr)
        else:
            print("mac-harmony-companion-submission-invalid code=io detail=%s" % error, file=sys.stderr)
        return 1
    print("mac-harmony-companion-submission-ok status=%s" % status)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
