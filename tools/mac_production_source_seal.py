#!/usr/bin/env python3
"""Generate the complete Mac Swift production-source seal used by the closure gate."""

from __future__ import annotations

import hashlib
from pathlib import Path
from typing import Mapping


def source_seal(values: Mapping[str, bytes]) -> str:
    payload = b"".join(
        name.encode() + b"\0" + values[name] + b"\0" for name in sorted(values)
    )
    return hashlib.sha256(payload).hexdigest()


def production_source_seal(root: Path) -> tuple[dict[str, bytes], str]:
    source_root = root / "mac/Sources"
    values = {
        str(path.relative_to(root)): path.read_bytes()
        for path in source_root.rglob("*.swift")
    }
    return values, source_seal(values)


def main() -> int:
    root = Path(__file__).resolve().parent.parent
    print(production_source_seal(root)[1])
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
