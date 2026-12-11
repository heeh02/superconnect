#!/usr/bin/env python3
"""Validate a deterministic offline privacy/support static pack."""

from __future__ import annotations

import argparse
from pathlib import Path

from privacy_support_pack import PackError, manifest_sha256, validate_pack


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("pack", type=Path)
    readiness = parser.add_mutually_exclusive_group()
    readiness.add_argument("--require-offline-ready", action="store_true")
    readiness.add_argument("--require-ready", action="store_true")
    args = parser.parse_args()
    try:
        if args.require_ready:
            raise PackError("external-evidence-required")
        manifest = validate_pack(args.pack, require_offline_ready=args.require_offline_ready)
    except PackError as error:
        print("privacy_support_pack_invalid:" + error.code)
        return 1
    print("privacy_support_pack_ok status=%s contentSetSha256=%s manifestSha256=%s" % (
        manifest["status"], manifest["contentSetSha256"], manifest_sha256(args.pack)))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
