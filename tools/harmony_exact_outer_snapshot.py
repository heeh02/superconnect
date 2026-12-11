#!/usr/bin/env python3
"""Single-fd private outer snapshots for exact Harmony package members."""

from __future__ import annotations

import hashlib
import os
from pathlib import Path
from typing import Any

from core_abi_product_paths import ArtifactState
from harmony_release_archive import HarmonyReleaseArtifactError, reject


def _same_identity(expected: Any, actual: os.stat_result) -> bool:
    return (
        expected.device == actual.st_dev
        and expected.inode == actual.st_ino
        and expected.mode == actual.st_mode
        and expected.size == actual.st_size
        and expected.modified_ns
        == getattr(actual, "st_mtime_ns", int(actual.st_mtime * 1_000_000_000))
        and expected.changed_ns
        == getattr(actual, "st_ctime_ns", int(actual.st_ctime * 1_000_000_000))
    )


def copy_exact_outer(state: ArtifactState, target: Path) -> Path:
    """Stream one captured outer fd into a private content-verified snapshot."""

    if state.kind != "file":
        reject("artifact-kind", "Harmony .hap/.app outer must be one regular file")
    flags = (
        os.O_RDONLY
        | getattr(os, "O_BINARY", 0)
        | getattr(os, "O_CLOEXEC", 0)
        | getattr(os, "O_NOFOLLOW", 0)
    )
    descriptor = -1
    digest, copied = hashlib.sha256(), 0
    try:
        descriptor = os.open(state.path, flags)
        if not _same_identity(state.identity, os.fstat(descriptor)):
            reject("artifact-mutated", "opened outer differs from captured artifact")
        with target.open("xb") as output:
            while True:
                chunk = os.read(descriptor, 1024 * 1024)
                if not chunk:
                    break
                output.write(chunk)
                digest.update(chunk)
                copied += len(chunk)
            output.flush()
            os.fsync(output.fileno())
        if not _same_identity(state.identity, os.fstat(descriptor)):
            reject("artifact-mutated", "outer changed during private snapshot")
    except HarmonyReleaseArtifactError:
        raise
    except OSError as error:
        reject("outer-snapshot", str(error))
    finally:
        if descriptor >= 0:
            os.close(descriptor)
    if copied != state.identity.size or digest.hexdigest() != state.sha256:
        reject("artifact-mutated", "private outer snapshot differs from captured artifact")
    try:
        target.chmod(0o400)
    except OSError as error:
        reject("outer-snapshot", str(error))
    return target
