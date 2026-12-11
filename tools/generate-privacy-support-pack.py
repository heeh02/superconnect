#!/usr/bin/env python3
"""Generate TEMPLATE or explicitly addressed OFFLINE_READY privacy/support static packs."""

from __future__ import annotations

import argparse
from pathlib import Path

from privacy_support_pack import (
    PackError,
    TEMPLATE_ROOT,
    generate_pack,
    manifest_sha256,
    validate_pack,
)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path)
    parser.add_argument("--base-url")
    parser.add_argument("--support-email")
    parser.add_argument("--license-origin")
    args = parser.parse_args()
    try:
        if args.output is None:
            if args.base_url is not None or args.support_email is not None or args.license_origin is not None:
                raise PackError("output-required-for-publication-inputs")
            manifest = validate_pack(TEMPLATE_ROOT)
            print("privacy_support_template_ok status=%s manifestSha256=%s" % (
                manifest["status"], manifest_sha256(TEMPLATE_ROOT)))
            return 0
        manifest = generate_pack(args.output, args.base_url, args.support_email, args.license_origin)
    except PackError as error:
        print("privacy_support_generate_invalid:" + error.code)
        return 1
    print("privacy_support_pack_generated status=%s output=%s contentSetSha256=%s" % (
        manifest["status"], args.output.resolve(), manifest["contentSetSha256"]))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
