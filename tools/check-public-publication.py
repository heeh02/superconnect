#!/usr/bin/env python3
"""Re-fetch the configured public legal/support pack and match recorded bytes and headers."""

import json
from pathlib import Path

from storefront_publication import validate, verify_remote


ROOT = Path(__file__).resolve().parents[1]
EVIDENCE = ROOT / "release/publication/superconnect-geminihe-org-v1.json"
AUTHORITY = ROOT / "release/publication/website-approval.json"


def fail(code: str) -> None:
    raise SystemExit("public_publication:" + code)


def exact_keys(value: object, expected: set[str], owner: str) -> None:
    if not isinstance(value, dict) or set(value) != expected:
        fail(owner + "-keys")


def main() -> int:
    try:
        evidence = json.loads(EVIDENCE.read_text(encoding="utf-8"))
        authority = json.loads(AUTHORITY.read_text(encoding="utf-8"))
        validate(authority["publicPublication"], ROOT, exact_keys, fail)
        verify_remote(evidence)
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as error:
        raise SystemExit("public_publication:" + str(error)) from error
    print("public_publication:PASS:%d-resources:exact-bytes:no-transform" % len(evidence["files"]))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
