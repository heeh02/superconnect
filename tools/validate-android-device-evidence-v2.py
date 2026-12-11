#!/usr/bin/env python3
"""Validate collector-produced Android device evidence v2."""

from __future__ import annotations

import argparse
import sys
from pathlib import Path
from typing import Sequence

from android_device_evidence_v2 import AndroidEvidenceV2Error, load_document, validate_document


def main(argv: Sequence[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("evidence", type=Path)
    parser.add_argument("--release-manifest", required=True, type=Path)
    args = parser.parse_args(argv)
    try:
        document = load_document(args.evidence)
        validated = validate_document(document, args.release_manifest)
    except AndroidEvidenceV2Error as error:
        print(
            "android-device-evidence-v2-invalid code=%s path=%s detail=%s"
            % (error.code, error.path, error.detail),
            file=sys.stderr,
        )
        return 1
    print(
        "android-device-evidence-v2-valid release=%s artifact=%s"
        % (validated["releaseSet"]["id"], validated["releaseSet"]["artifact"]["name"])
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
