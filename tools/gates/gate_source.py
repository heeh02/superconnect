"""Git/source integrity and external-path guards for formal gate runs."""

from __future__ import annotations

import hashlib
import os
import platform
import shutil
import stat
import subprocess
from pathlib import Path
from typing import Any, Sequence

from gate_contract import GateContractError, canonical_json, safe_relative, sha256_bytes

def git_output(root: Path, *args: str) -> str:
    return subprocess.check_output(
        ["git", "-C", str(root), *args], text=True, stderr=subprocess.STDOUT
    ).strip()


def git_blob(root: Path, source_sha: str, relative: Path) -> bytes:
    try:
        return subprocess.check_output(
            ["git", "-C", str(root), "show", f"{source_sha}:{relative.as_posix()}"],
            stderr=subprocess.STDOUT,
        )
    except subprocess.CalledProcessError as error:
        raise GateContractError("canonical-manifest-missing-at-source-sha") from error


def _git_bytes(root: Path, *args: str) -> bytes:
    return subprocess.check_output(
        ["git", "-C", str(root), *args], stderr=subprocess.STDOUT
    )


def _parse_tree_entries(raw: bytes, owner: str) -> dict[bytes, tuple[str, str]]:
    result: dict[bytes, tuple[str, str]] = {}
    for record in raw.split(b"\0"):
        if not record:
            continue
        try:
            header, path = record.split(b"\t", 1)
            mode, object_type, object_id = header.decode("ascii").split(" ")
        except (ValueError, UnicodeDecodeError) as error:
            raise GateContractError(owner + ":parse") from error
        if object_type not in {"blob", "commit"} or path in result:
            raise GateContractError(owner + ":entry")
        result[path] = (mode, object_id)
    return result


def _parse_index_entries(raw: bytes) -> dict[bytes, tuple[str, str]]:
    result: dict[bytes, tuple[str, str]] = {}
    for record in raw.split(b"\0"):
        if not record:
            continue
        try:
            header, path = record.split(b"\t", 1)
            mode, object_id, stage = header.decode("ascii").split(" ")
        except (ValueError, UnicodeDecodeError) as error:
            raise GateContractError("formal-index:parse") from error
        if stage != "0" or path in result:
            raise GateContractError("formal-index:unmerged-or-duplicate")
        result[path] = (mode, object_id)
    return result


def _git_object_digest(raw: bytes, algorithm: str) -> str:
    header = f"blob {len(raw)}\0".encode("ascii")
    if algorithm == "sha1":
        return hashlib.sha1(header + raw).hexdigest()
    if algorithm == "sha256":
        return hashlib.sha256(header + raw).hexdigest()
    raise GateContractError("formal-object-format-unsupported:" + algorithm)


def _tracked_attributes(
    root: Path, source_sha: str, paths: Sequence[bytes]
) -> dict[bytes, dict[str, str]]:
    names = ("text", "eol", "filter", "working-tree-encoding", "ident")
    completed = subprocess.run(
        [
            "git", "-C", str(root), "check-attr", "-z", "--stdin",
            "--source", source_sha, *names,
        ],
        input=b"".join(path + b"\0" for path in paths),
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        check=True,
    )
    fields = completed.stdout.split(b"\0")
    if fields and fields[-1] == b"":
        fields.pop()
    if len(fields) != len(paths) * len(names) * 3:
        raise GateContractError("formal-attributes:parse")
    result: dict[bytes, dict[str, str]] = {path: {} for path in paths}
    for offset in range(0, len(fields), 3):
        path, raw_name, raw_value = fields[offset : offset + 3]
        try:
            name = raw_name.decode("ascii")
            value = raw_value.decode("utf-8")
        except UnicodeDecodeError as error:
            raise GateContractError("formal-attributes:encoding") from error
        if path not in result or name not in names or name in result[path]:
            raise GateContractError("formal-attributes:entry")
        result[path][name] = value
    for attrs in result.values():
        if attrs.get("filter") not in {"unspecified", "unset"}:
            raise GateContractError("formal-external-clean-filter-forbidden")
        if attrs.get("working-tree-encoding") not in {"unspecified", "unset"}:
            raise GateContractError("formal-working-tree-encoding-forbidden")
        if attrs.get("ident") not in {"unspecified", "unset"}:
            raise GateContractError("formal-ident-filter-forbidden")
    return result


def verify_formal_tree(root: Path, source_sha: str) -> str:
    """Verify HEAD, index and every tracked worktree blob without trusting stat hints."""

    if git_output(root, "rev-parse", "HEAD") != source_sha:
        raise GateContractError("formal-head-moved")

    flags = _git_bytes(root, "ls-files", "-v", "-z")
    for record in flags.split(b"\0"):
        if not record:
            continue
        tag = chr(record[0])
        if tag == "S" or tag.islower():
            raise GateContractError("formal-index-hidden-change-flag")

    expected = _parse_tree_entries(
        _git_bytes(root, "ls-tree", "-r", "-z", "--full-tree", source_sha),
        "formal-source-tree",
    )
    indexed = _parse_index_entries(_git_bytes(root, "ls-files", "--stage", "-z"))
    if indexed != expected:
        raise GateContractError("formal-index-source-mismatch")
    if _git_bytes(root, "ls-files", "--others", "--exclude-standard", "-z"):
        raise GateContractError("formal-untracked-files")

    object_format = git_output(root, "rev-parse", "--show-object-format")
    attributes = _tracked_attributes(root, source_sha, list(expected))
    for raw_path, (mode, expected_id) in expected.items():
        path = root / os.fsdecode(raw_path)
        try:
            metadata = path.lstat()
        except FileNotFoundError as error:
            raise GateContractError("formal-tracked-path-missing") from error
        if mode == "120000":
            if not stat.S_ISLNK(metadata.st_mode):
                raise GateContractError("formal-tracked-path-type")
            content = os.fsencode(os.readlink(path))
        elif mode in {"100644", "100755"}:
            if not stat.S_ISREG(metadata.st_mode):
                raise GateContractError("formal-tracked-path-type")
            content = path.read_bytes()
        elif mode == "160000":
            # A gitlink's checked-out contents are not represented by the parent index. Until
            # recursive submodule verification is defined, formal execution must fail closed.
            raise GateContractError("formal-gitlink-unverifiable")
        else:
            raise GateContractError("formal-tracked-mode-unsupported:" + mode)
        actual_id = _git_object_digest(content, object_format)
        if actual_id != expected_id and mode in {"100644", "100755"}:
            # Use Git's built-in text/eol clean conversion only after rejecting external
            # filters, working-tree encodings and ident expansion above. This admits a
            # canonical CRLF checkout without trusting user-defined filter processes.
            relative = os.fsdecode(raw_path)
            actual_id = git_output(
                root, "hash-object", f"--path={relative}", "--", relative
            )
        if actual_id != expected_id:
            raise GateContractError("formal-worktree-source-mismatch")

    return sha256_bytes(
        canonical_json(
            [
                [os.fsdecode(path), mode, object_id]
                for path, (mode, object_id) in sorted(expected.items())
            ]
        )
    )


def is_within(child: Path, parent: Path) -> bool:
    try:
        child.resolve().relative_to(parent.resolve())
        return True
    except ValueError:
        return False


def ensure_no_symlink(path: Path, owner: str, *, require_exists: bool = True) -> None:
    # macOS exposes /var as a system symlink to /private/var, so rejecting every ancestor would
    # make all mktemp-backed formal evidence unusable. Reject the caller-controlled endpoint here;
    # resolve_external_file separately rejects every child component beneath an accepted root.
    if path.is_symlink():
        raise GateContractError(f"{owner}:symlink:{path}")
    if require_exists and not path.exists():
        raise GateContractError(f"{owner}:missing:{path}")


def validate_external_root(root: Path, candidate: Path, owner: str) -> Path:
    if not candidate.is_absolute():
        raise GateContractError(f"{owner}:must-be-absolute")
    ensure_no_symlink(candidate, owner)
    if not candidate.is_dir():
        raise GateContractError(f"{owner}:not-directory")
    resolved = candidate.resolve()
    if is_within(resolved, root):
        raise GateContractError(f"{owner}:inside-git-tree")
    return resolved


def resolve_external_file(base: Path, relative: str, owner: str) -> Path:
    safe = safe_relative(relative, owner)
    current = base
    for part in Path(safe).parts:
        current /= part
        if current.is_symlink():
            raise GateContractError(f"{owner}:symlink:{current}")
    candidate = current
    if not candidate.is_file():
        raise GateContractError(f"{owner}:not-file")
    resolved = candidate.resolve()
    if not is_within(resolved, base):
        raise GateContractError(f"{owner}:escaped-root")
    return resolved


def requirement_reason(root: Path, gate: dict[str, Any]) -> tuple[str, str] | None:
    requires = gate.get("requires", {})
    supported = requires.get("platforms")
    current = {"darwin": "darwin", "linux": "linux", "windows": "windows"}.get(
        platform.system().lower(), platform.system().lower()
    )
    if supported and current not in supported:
        return "platform-unavailable", f"platform {current} not in {','.join(supported)}"
    missing = [name for name in requires.get("commands", []) if shutil.which(name) is None]
    if missing:
        return "command-unavailable", "missing commands: " + ",".join(missing)
    missing_env = [name for name in requires.get("environment", []) if not os.environ.get(name)]
    if missing_env:
        return "environment-unavailable", "missing environment: " + ",".join(missing_env)
    missing_paths = []
    for value in requires.get("paths", []):
        path = Path(value)
        if not path.is_absolute():
            path = root / path
        if not path.exists():
            missing_paths.append(value)
    if missing_paths:
        return "path-unavailable", "missing paths: " + ",".join(missing_paths)
    return None
