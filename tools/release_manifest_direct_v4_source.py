"""Bind formal Direct v4 inspection to one clean source checkout."""

from __future__ import annotations

import subprocess
from pathlib import Path
from typing import Any, Callable, Mapping, Optional

from release_manifest import reject
from release_manifest_direct_v4_contract import source as normalize_source


SourceProvider = Optional[Mapping[str, Any] | Callable[[], Mapping[str, Any]]]


def source_from_git(root: Path) -> dict[str, object]:
    def run(*args: str) -> str:
        result = subprocess.run(
            ["git", "-C", str(root), *args],
            capture_output=True,
            text=True,
            check=False,
        )
        if result.returncode != 0:
            reject(
                "source-repository",
                "$.source",
                "Git could not establish release source identity",
            )
        return result.stdout.strip()

    fact: dict[str, object] = {
        "gitSha": run("rev-parse", "HEAD"),
        "gitTree": run("rev-parse", "HEAD^{tree}"),
        "dirty": False,
        "checkout": "clean",
    }
    if run("status", "--porcelain=v1", "--untracked-files=all"):
        reject(
            "source-dirty",
            "$.source",
            "Direct manifest binding requires a clean source tree",
        )
    return fact


def current_source(root: Path, provider: SourceProvider) -> dict[str, Any]:
    value = provider() if callable(provider) else provider
    return normalize_source(value if value is not None else source_from_git(root))


def verify_with_source(
    inspector: Any,
    inspector_arguments: tuple[Any, ...],
    expected_source: Mapping[str, Any],
    source_root: Path,
    provider: SourceProvider,
) -> None:
    before = current_source(source_root, provider)
    if before != expected_source:
        reject(
            "source-commit",
            "$.source",
            "manifest source differs from the current clean checkout",
        )
    inspector.verify(*inspector_arguments)
    after = current_source(source_root, provider)
    if after != before:
        reject(
            "source-mutated",
            "$.source",
            "source Git commit, tree, or clean state changed during inspection",
        )
