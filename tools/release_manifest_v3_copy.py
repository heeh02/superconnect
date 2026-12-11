"""Content-addressed regular-file copying for release-manifest v3 binders."""

from __future__ import annotations

import os
import shutil
import tempfile
from pathlib import Path
from typing import Iterable, Tuple

from release_manifest import ReleaseManifestError, hash_artifact, reject


def _verify(path: Path, digest: str) -> None:
    try:
        kind, actual = hash_artifact(path)
    except ReleaseManifestError as error:
        reject(error.code, error.path, error.detail)
    if kind != "file" or actual != digest:
        reject("bound-artifact", str(path), "content-addressed file changed")


def copy_content_addressed_file(
    source: Path,
    parent: Path,
    *,
    platform: str,
    digest: str,
    suffixes: Iterable[str],
) -> Tuple[Path, bool]:
    source = source.absolute()
    suffix = source.suffix.lower()
    if source.is_symlink() or not source.is_file() or suffix not in set(suffixes):
        reject("artifact-format", str(source), "release artifact format is invalid")
    relative = Path("artifacts") / platform / ("superconnect-standard-%s%s" % (digest, suffix))
    destination = parent / relative
    destination.parent.mkdir(parents=True, exist_ok=True)
    if destination.exists() or destination.is_symlink():
        _verify(destination, digest)
        return relative, False
    temporary = ""
    try:
        with tempfile.NamedTemporaryFile(
            mode="wb", dir=destination.parent, prefix=".superconnect-standard.", delete=False
        ) as target:
            temporary = target.name
            with source.open("rb") as original:
                shutil.copyfileobj(original, target, length=1024 * 1024)
            target.flush()
            os.fsync(target.fileno())
        _verify(Path(temporary), digest)
        try:
            os.link(temporary, destination)
        except FileExistsError:
            _verify(destination, digest)
            return relative, False
        _verify(destination, digest)
        return relative, True
    finally:
        if temporary and Path(temporary).exists():
            Path(temporary).unlink()
