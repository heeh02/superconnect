#!/usr/bin/env python3
"""Lexical-path and single-open snapshot primitives for product evidence."""

from __future__ import annotations

import hashlib
import json
import os
import stat
from dataclasses import dataclass
from pathlib import Path
from typing import Any, NoReturn, Sequence, Tuple

from release_manifest import ReleaseManifestError, hash_artifact


FILE_ATTRIBUTE_REPARSE_POINT = 0x00000400
MAX_MANIFEST_BYTES = 4 * 1024 * 1024
MAX_EVIDENCE_BYTES = 512 * 1024


class ProductPathError(Exception):
    def __init__(self, code: str, path: str, detail: str) -> None:
        super().__init__(f"{code}: {path}: {detail}")
        self.code = code
        self.path = path
        self.detail = detail


def reject(code: str, path: str, detail: str) -> NoReturn:
    raise ProductPathError(code, path, detail)


@dataclass(frozen=True)
class PathIdentity:
    device: int
    inode: int
    mode: int
    size: int
    modified_ns: int
    changed_ns: int


@dataclass(frozen=True)
class ComponentIdentity:
    path: Path
    identity: PathIdentity


@dataclass(frozen=True)
class ByteSnapshot:
    path: Path
    data: bytes
    sha256: str
    identity: PathIdentity
    components: Tuple[ComponentIdentity, ...]
    document: Any


@dataclass(frozen=True)
class ArtifactState:
    path: Path
    kind: str
    sha256: str
    identity: PathIdentity
    components: Tuple[ComponentIdentity, ...]


def _identity(value: os.stat_result) -> PathIdentity:
    return PathIdentity(
        value.st_dev,
        value.st_ino,
        value.st_mode,
        value.st_size,
        getattr(value, "st_mtime_ns", int(value.st_mtime * 1_000_000_000)),
        getattr(value, "st_ctime_ns", int(value.st_ctime * 1_000_000_000)),
    )


def _is_link_or_reparse(value: os.stat_result) -> bool:
    attributes = getattr(value, "st_file_attributes", 0)
    return stat.S_ISLNK(value.st_mode) or bool(attributes & FILE_ATTRIBUTE_REPARSE_POINT)


def _absolute_lexical(path: Path) -> Path:
    candidate = Path(path)
    return candidate if candidate.is_absolute() else Path.cwd() / candidate


def capture_components(path: Path, allow_missing_leaf: bool = False,
                       code: str = "path-link") -> Tuple[ComponentIdentity, ...]:
    candidate = _absolute_lexical(path)
    parts = candidate.parts
    if not parts:
        reject(code, "$path", "empty path")
    current = Path(parts[0])
    captured = []
    for index, part in enumerate(parts):
        if index:
            current = current / part
        try:
            value = current.lstat()
        except FileNotFoundError:
            if allow_missing_leaf and index == len(parts) - 1:
                return tuple(captured)
            reject("path-missing", "$path", f"path component does not exist: {current}")
        except OSError as error:
            reject(code, "$path", str(error))
        if _is_link_or_reparse(value):
            reject(code, "$path", f"symlink/reparse component is forbidden: {current}")
        if index < len(parts) - 1 and not stat.S_ISDIR(value.st_mode):
            reject("path-component", "$path", f"non-directory component: {current}")
        captured.append(ComponentIdentity(current, _identity(value)))
    return tuple(captured)


def verify_component_objects(
    components: Sequence[ComponentIdentity], code: str
) -> None:
    """Revalidate path objects without treating directory metadata churn as replacement."""
    for component in components:
        try:
            value = component.path.lstat()
        except OSError as error:
            reject(code, "$path", str(error))
        current = _identity(value)
        expected = component.identity
        same_object = (
            current.device == expected.device
            and current.inode == expected.inode
            and stat.S_IFMT(current.mode) == stat.S_IFMT(expected.mode)
        )
        if _is_link_or_reparse(value) or not same_object:
            reject(code, "$path", f"path object changed: {component.path}")


def _open_regular(path: Path, code: str) -> tuple[int, PathIdentity, Tuple[ComponentIdentity, ...]]:
    candidate = _absolute_lexical(path)
    components = capture_components(candidate, code=code)
    lexical = components[-1].identity
    if not stat.S_ISREG(lexical.mode):
        reject(code, "$path", "expected regular file")
    flags = os.O_RDONLY | getattr(os, "O_BINARY", 0) | getattr(os, "O_NOFOLLOW", 0)
    descriptor = None
    try:
        descriptor = os.open(candidate, flags)
        opened = _identity(os.fstat(descriptor))
    except OSError as error:
        if descriptor is not None:
            os.close(descriptor)
        reject(code, "$path", str(error))
    if opened != lexical:
        os.close(descriptor)
        reject(code, "$path", "opened object differs from lexical file")
    return descriptor, opened, components


def _unique_object(pairs):
    value = {}
    for key, item in pairs:
        if key in value:
            reject("duplicate-key", "$", f"duplicate JSON key: {key}")
        value[key] = item
    return value


def read_json_snapshot(path: Path, limit: int, missing_code: str) -> ByteSnapshot:
    descriptor, before, components = _open_regular(path, missing_code)
    data = bytearray()
    try:
        while True:
            chunk = os.read(descriptor, min(1024 * 1024, limit + 1 - len(data)))
            if not chunk:
                break
            data.extend(chunk)
            if len(data) > limit:
                reject("snapshot-size", "$", "JSON snapshot exceeds size limit")
        after = _identity(os.fstat(descriptor))
    except OSError as error:
        reject("snapshot-read", "$", str(error))
    finally:
        os.close(descriptor)
    if before != after or len(data) != before.size:
        reject("snapshot-mutated", "$", "file changed during single-open snapshot")
    verify_component_objects(components, "snapshot-mutated")
    raw = bytes(data)
    try:
        document = json.loads(raw.decode("utf-8"), object_pairs_hook=_unique_object)
    except ProductPathError:
        raise
    except (UnicodeError, json.JSONDecodeError) as error:
        reject("json-unreadable", "$", str(error))
    return ByteSnapshot(
        _absolute_lexical(path), raw, hashlib.sha256(raw).hexdigest(),
        before, components, document,
    )


def verify_byte_snapshot(snapshot: ByteSnapshot, code: str) -> None:
    verify_component_objects(snapshot.components, code)
    try:
        current = _identity(snapshot.path.lstat())
    except OSError as error:
        reject(code, "$path", str(error))
    if current != snapshot.identity:
        reject(code, "$path", "snapshot path identity changed")


def artifact_state(path: Path, code: str = "artifact-link") -> ArtifactState:
    candidate = _absolute_lexical(path)
    components = capture_components(candidate, code=code)
    before = components[-1].identity
    try:
        kind, digest = hash_artifact(candidate)
    except ReleaseManifestError as error:
        reject(code, "$.artifacts", f"{error.code}: {error.detail}")
    except OSError as error:
        reject(code, "$.artifacts", str(error))
    verify_component_objects(components, "artifact-mutated")
    try:
        after = _identity(candidate.lstat())
    except OSError as error:
        reject("artifact-mutated", "$.artifacts", str(error))
    if after != before:
        reject("artifact-mutated", "$.artifacts", "artifact identity changed during hash")
    return ArtifactState(candidate, kind, digest, before, components)


def verify_artifact_state(expected: ArtifactState) -> ArtifactState:
    actual = artifact_state(expected.path)
    expected_objects = tuple(
        (item.identity.device, item.identity.inode, stat.S_IFMT(item.identity.mode))
        for item in expected.components
    )
    actual_objects = tuple(
        (item.identity.device, item.identity.inode, stat.S_IFMT(item.identity.mode))
        for item in actual.components
    )
    if (
        actual.path != expected.path
        or actual.kind != expected.kind
        or actual.sha256 != expected.sha256
        or actual.identity != expected.identity
        or actual_objects != expected_objects
    ):
        reject("artifact-mutated", "$.artifacts", "artifact state changed")
    return actual


def lexical_contained_path(base: Path, relative: str, code: str) -> Path:
    lexical = _absolute_lexical(Path(base) / relative)
    components = capture_components(lexical, code=code)
    resolved_base = _absolute_lexical(base).resolve()
    resolved = lexical.resolve()
    try:
        resolved.relative_to(resolved_base)
    except ValueError:
        reject(code, "$.artifacts", "artifact resolves outside release set")
    verify_component_objects(components, code)
    return lexical
