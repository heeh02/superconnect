#!/usr/bin/env python3
"""Bind a release draft to one clean repository HEAD and real companion artifacts."""

from __future__ import annotations

import re
import subprocess
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Dict, NoReturn, Optional, Sequence

from release_manifest import ReleaseManifestError, hash_artifact, load_json


GIT_OBJECT_RE = re.compile(r"^[0-9a-f]{40}([0-9a-f]{24})?$")
CONTENT_ADDRESSED_NAMES = {
    "macos": re.compile(r"^artifacts/macos/superconnect-(free|vip)-([0-9a-f]{64})\.app$"),
    "harmonyos": re.compile(
        r"^artifacts/harmonyos/superconnect-(free|vip)-([0-9a-f]{64})\.(?:hap|app)$"
    ),
    "android": re.compile(r"^artifacts/android/superconnect-(free|vip)-([0-9a-f]{64})\.apk$"),
    "windows": re.compile(r"^artifacts/windows/superconnect-(free|vip)-([0-9a-f]{64})\.exe$"),
}
STANDARD_CONTENT_ADDRESSED_NAMES = {
    "macos": re.compile(r"^artifacts/macos/superconnect-standard-([0-9a-f]{64})\.app$"),
    "harmonyos": re.compile(
        r"^artifacts/harmonyos/superconnect-standard-([0-9a-f]{64})\.(?:hap|app)$"
    ),
}


class ReleaseSourceProvenanceError(Exception):
    def __init__(self, code: str, detail: str) -> None:
        super().__init__(detail)
        self.code = code
        self.detail = detail


def reject(code: str, detail: str) -> NoReturn:
    raise ReleaseSourceProvenanceError(code, detail)


@dataclass(frozen=True)
class _ReleaseSourceFixture:
    """Test-only repository fact injection; production CLIs expose no matching option."""

    git_sha: str
    clean: bool = True
    allow_fixture_companions: bool = True


def _git(repository_root: Path, arguments: Sequence[str], stage: str) -> str:
    try:
        result = subprocess.run(
            ["git", "-C", str(repository_root), *arguments],
            check=False,
            capture_output=True,
            text=True,
        )
    except OSError as error:
        reject(stage, str(error))
    if result.returncode != 0:
        reject(stage, "git could not establish release source provenance")
    return result.stdout.strip()


def _repository_state(repository_root: Path) -> _ReleaseSourceFixture:
    root = repository_root.resolve()
    top_level = _git(root, ("rev-parse", "--show-toplevel"), "source-repository")
    try:
        discovered = Path(top_level).resolve(strict=True)
    except OSError:
        reject("source-repository", "git returned an invalid repository root")
    if discovered != root:
        reject("source-repository", "release binder is not rooted at the canonical repository")
    git_sha = _git(root, ("rev-parse", "--verify", "HEAD"), "source-head")
    if not GIT_OBJECT_RE.fullmatch(git_sha):
        reject("source-head", "repository HEAD is not a full Git object id")
    status = _git(
        root,
        ("status", "--porcelain=v1", "--untracked-files=all"),
        "source-status",
    )
    return _ReleaseSourceFixture(
        git_sha=git_sha,
        clean=not bool(status),
        allow_fixture_companions=False,
    )


def _release(document: Any) -> Dict[str, Any]:
    if not isinstance(document, dict):
        reject("base-draft", "base draft must be a JSON object")
    release = document.get("release")
    if not isinstance(release, dict):
        reject("base-draft", "base draft release metadata is missing")
    return release


def _verify_companion_artifacts(
    base_path: Path, document: Dict[str, Any], binding_platform: str
) -> None:
    artifacts = document.get("artifacts")
    if not isinstance(artifacts, list) or not artifacts:
        reject("companion-artifact", "base draft has no companion artifact pair")
    companions = 0
    for index, raw in enumerate(artifacts):
        if not isinstance(raw, dict):
            reject("companion-artifact", "base artifact %d is not an object" % index)
        platform = raw.get("platform")
        if platform == binding_platform:
            continue
        pattern = CONTENT_ADDRESSED_NAMES.get(platform)
        edition = raw.get("edition")
        relative = raw.get("file")
        if pattern is None or not isinstance(relative, str):
            reject("companion-artifact", "base artifact %d has no supported physical shape" % index)
        match = pattern.fullmatch(relative)
        if match is None or match.group(1) != edition:
            reject(
                "companion-artifact",
                "base artifact %d is not a content-addressed platform artifact" % index,
            )
        candidate = base_path.parent / relative
        resolved = candidate.resolve()
        try:
            resolved.relative_to(base_path.parent.resolve())
        except ValueError:
            reject("companion-artifact", "base companion resolves outside the release set")
        try:
            kind, digest = hash_artifact(candidate)
        except ReleaseManifestError as error:
            reject(error.code, error.detail)
        expected_kind = "directory" if platform == "macos" else "file"
        if kind != expected_kind or digest != match.group(2):
            reject(
                "companion-artifact",
                "base companion bytes do not match their content-addressed identity",
            )
        companions += 1
    if companions < 2:
        reject("companion-artifact", "base draft requires a physical Free/VIP companion pair")


def verify_release_source(
    base_path: Path,
    binding_platform: str,
    repository_root: Path,
    *,
    _fixture: Optional[_ReleaseSourceFixture] = None,
) -> str:
    """Return the verified source commit or fail before any release artifact is copied."""

    state = _fixture if _fixture is not None else _repository_state(repository_root)
    if not GIT_OBJECT_RE.fullmatch(state.git_sha):
        reject("source-head", "source fixture did not provide a full Git object id")
    if not state.clean:
        reject("source-dirty", "release binders require a clean worktree, including untracked files")
    document = load_json(base_path, missing_code="base-draft-missing")
    release = _release(document)
    if release.get("dirty") is not False:
        reject("source-dirty", "base draft must declare dirty=false")
    if release.get("gitSha") != state.git_sha:
        reject("source-commit", "base draft gitSha differs from the repository HEAD")
    if not state.allow_fixture_companions:
        _verify_companion_artifacts(base_path, document, binding_platform)
    return state.git_sha


def verify_standard_release_source(
    base_path: Path,
    binding_platform: str,
    repository_root: Path,
    *,
    require_mac_companion: bool,
    _fixture: Optional[_ReleaseSourceFixture] = None,
) -> str:
    """Bind the paid Standard release to one clean HEAD and its physical Mac companion."""

    state = _fixture if _fixture is not None else _repository_state(repository_root)
    if not GIT_OBJECT_RE.fullmatch(state.git_sha):
        reject("source-head", "source fixture did not provide a full Git object id")
    if not state.clean:
        reject("source-dirty", "release binders require a clean worktree, including untracked files")
    document = load_json(base_path, missing_code="base-draft-missing")
    release = _release(document)
    if release.get("dirty") is not False:
        reject("source-dirty", "base draft must declare dirty=false")
    if release.get("gitSha") != state.git_sha:
        reject("source-commit", "base draft gitSha differs from the repository HEAD")
    artifacts = document.get("artifacts") if isinstance(document, dict) else None
    if not isinstance(artifacts, list):
        reject("companion-artifact", "standard base draft artifacts must be an array")
    if not require_mac_companion:
        if artifacts:
            reject("base-contains-platform", "Mac binding starts from an empty standard artifact set")
        return state.git_sha
    if len(artifacts) != 1 or not isinstance(artifacts[0], dict):
        reject("companion-artifact", "Harmony binding requires exactly one Mac Standard companion")
    artifact = artifacts[0]
    if (
        artifact.get("platform") != "macos"
        or artifact.get("edition") != "standard"
        or artifact.get("roles") != ["sender"]
        or artifact.get("productMarkers") != ["sc_mac_standard_composition_v1"]
    ):
        reject("companion-artifact", "base companion is not the Mac Standard sender")
    relative = artifact.get("file")
    pattern = STANDARD_CONTENT_ADDRESSED_NAMES["macos"]
    match = pattern.fullmatch(relative) if isinstance(relative, str) else None
    if match is None:
        reject("companion-artifact", "Mac companion is not content addressed")
    if not state.allow_fixture_companions:
        candidate = base_path.parent / relative
        try:
            resolved = candidate.resolve(strict=True)
            resolved.relative_to(base_path.parent.resolve())
            kind, digest = hash_artifact(candidate)
        except (OSError, ValueError):
            reject("companion-artifact", "Mac companion resolves outside the release set")
        except ReleaseManifestError as error:
            reject(error.code, error.detail)
        if kind != "directory" or digest != match.group(1):
            reject("companion-artifact", "Mac companion bytes do not match their content address")
    return state.git_sha


__all__ = [
    "ReleaseSourceProvenanceError",
    "verify_release_source",
    "verify_standard_release_source",
]
