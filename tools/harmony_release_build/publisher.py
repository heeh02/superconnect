"""Directory-fd atomic publication with explicit durability quarantine semantics."""

from __future__ import annotations

import os
import secrets
from pathlib import Path

from harmony_release_build.contracts import blocked, canonical, reject
from harmony_release_build.securefs import open_parent, rename_no_replace


DOSSIER_FILES = (
    "build.sanitized.log", "release-build-receipt-v1.json",
)


def _write_new(parent: int, name: str, raw: bytes) -> None:
    descriptor = -1
    try:
        descriptor = os.open(
            name,
            os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0),
            0o600, dir_fd=parent,
        )
        view = memoryview(raw)
        while view:
            written = os.write(descriptor, view)
            if written < 1:
                reject("publish-write")
            view = view[written:]
        os.fsync(descriptor)
    except OSError:
        reject("publish-write")
    finally:
        if descriptor >= 0:
            os.close(descriptor)


def _cleanup_stage(parent: int, stage_name: str, stage: int, names: tuple[str, ...]) -> None:
    failed = False
    for name in names:
        try:
            os.unlink(name, dir_fd=stage)
        except FileNotFoundError:
            pass
        except OSError:
            failed = True
    try:
        os.close(stage)
        os.rmdir(stage_name, dir_fd=parent)
        os.fsync(parent)
    except OSError:
        failed = True
    if failed:
        blocked("publish-rollback-incomplete")


def publish_release_dossier(
    output: Path, artifact_name: str, artifact: bytes, log: bytes, receipt: dict
) -> None:
    if (
        not artifact_name or artifact_name in (".", "..")
        or Path(artifact_name).name != artifact_name or not artifact_name.endswith(".app")
    ):
        reject("artifact-name")
    parent, output_name = open_parent(output, private=True)
    stage_name = ".superconnect-harmony-release." + secrets.token_hex(8)
    stage_created = False
    try:
        os.mkdir(stage_name, 0o700, dir_fd=parent)
        stage_created = True
        stage = os.open(
            stage_name,
            os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0),
            dir_fd=parent,
        )
    except OSError:
        rollback_failed = False
        if stage_created:
            try:
                os.rmdir(stage_name, dir_fd=parent)
                os.fsync(parent)
            except OSError:
                rollback_failed = True
        os.close(parent)
        if rollback_failed:
            blocked("publish-stage-open-rollback-incomplete")
        reject("publish-stage")
    names = (artifact_name, *DOSSIER_FILES)
    renamed = False
    try:
        _write_new(stage, artifact_name, artifact)
        _write_new(stage, "build.sanitized.log", log)
        _write_new(stage, "release-build-receipt-v1.json", canonical(receipt))
        os.fsync(stage)
        rename_no_replace(parent, stage_name, parent, output_name)
        renamed = True
        try:
            os.fsync(parent)
        except OSError:
            quarantine = ".superconnect-harmony-release.quarantine." + secrets.token_hex(8)
            quarantined = False
            try:
                rename_no_replace(parent, output_name, parent, quarantine)
                os.fsync(parent)
                quarantined = True
            except Exception:
                quarantined = False
            blocked(
                "publish-rollback-incomplete-quarantined" if quarantined
                else "publish-rollback-incomplete-output-visible"
            )
    finally:
        try:
            if renamed:
                os.close(stage)
            else:
                _cleanup_stage(parent, stage_name, stage, names)
        finally:
            os.close(parent)
