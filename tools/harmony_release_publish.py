#!/usr/bin/env python3
"""No-replace publication for the one Harmony standard App Pack."""

from __future__ import annotations

import os
import sys
from pathlib import Path
from typing import NoReturn, Sequence


class PublishError(Exception):
    pass


def reject(detail: str) -> NoReturn:
    raise PublishError(detail)


def _identity(path: Path) -> tuple[int, int]:
    try:
        status = path.lstat()
    except OSError as error:
        reject(str(error))
    if path.is_symlink() or not path.is_file() or status.st_size < 1:
        reject("path must be a non-empty regular non-symlink file")
    return status.st_dev, status.st_ino


def publish(staged: Path, final: Path) -> str:
    staged = staged.absolute()
    final = final.absolute()
    staged_identity = _identity(staged)
    if staged.parent == final.parent:
        reject("staged output must live in a private child directory")
    if staged.parent.parent != final.parent:
        reject("staged and final outputs must share the release directory")
    if final.exists() or final.is_symlink():
        reject("final output already exists")
    try:
        os.link(staged, final, follow_symlinks=False)
    except OSError as error:
        reject(str(error))
    if _identity(final) != staged_identity:
        reject("published output identity differs from staged output")
    return "%d:%d" % staged_identity


def main(argv: Sequence[str]) -> int:
    if len(argv) != 3 or argv[0] != "publish":
        print("usage: harmony_release_publish.py publish STAGED FINAL", file=sys.stderr)
        return 64
    try:
        print(publish(Path(argv[1]), Path(argv[2])))
    except PublishError as error:
        print("harmony_release_publish_failed: %s" % error, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
