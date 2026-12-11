"""Create-only publication helpers for release-manifest v3 binders."""

from __future__ import annotations

import os
import tempfile
from pathlib import Path

from release_manifest import reject


def write_new(path: Path, raw: bytes, *, prefix: str = ".release-v3.") -> None:
    if path.exists() or path.is_symlink() or path.parent.is_symlink():
        reject("output-exists", str(path), "release output must not exist")
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = ""
    try:
        with tempfile.NamedTemporaryFile(
            mode="wb", dir=path.parent, prefix=prefix, delete=False
        ) as output:
            temporary = output.name
            output.write(raw)
            output.flush()
            os.fsync(output.fileno())
        os.link(temporary, path)
    except FileExistsError:
        reject("output-exists", str(path), "release output appeared concurrently")
    finally:
        if temporary and Path(temporary).exists():
            Path(temporary).unlink()


def write_content_addressed(path: Path, raw: bytes) -> bool:
    if path.exists() or path.is_symlink():
        if path.is_symlink() or not path.is_file() or path.read_bytes() != raw:
            reject("receipt-conflict", str(path), "existing inspection receipt differs")
        return False
    write_new(path, raw, prefix=".release-inspection-v3.")
    return True
