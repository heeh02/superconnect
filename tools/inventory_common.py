"""Shared path and JSON utilities for the static test inventory."""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any, Iterable


STATIC_INVENTORY_NAMES = (
    "protocol-cases.txt",
    "commercial-tests.txt",
    "android-tests.txt",
    "harmony-tests.txt",
    "windows-tests.txt",
    "linux-tests.txt",
    "transport-tests.txt",
    "ipados-tests.txt",
    "general-tests.txt",
    "execution-edges.txt",
    "candidate-execution.txt",
)

TEST_EXTENSIONS = {
    ".bin",
    ".c",
    ".cc",
    ".cmake",
    ".cpp",
    ".ets",
    ".h",
    ".hpp",
    ".json",
    ".json5",
    ".kt",
    ".kts",
    ".mjs",
    ".plist",
    ".ps1",
    ".py",
    ".rb",
    ".rs",
    ".sh",
    ".swift",
    ".toml",
    ".ts",
    ".tsv",
    ".txt",
    ".xml",
    ".yaml",
    ".yml",
    ".zsh",
}


class InventoryError(RuntimeError):
    """A stable, user-facing static inventory failure."""


def relative(root: Path, path: Path) -> str:
    return path.relative_to(root).as_posix()


def is_test_file(path: Path) -> bool:
    return path.is_file() and (path.suffix in TEST_EXTENSIONS or path.name == "run")


def files_under(root: Path, path: str) -> set[str]:
    base = root / path
    if not base.exists():
        return set()
    return {relative(root, candidate) for candidate in base.rglob("*") if is_test_file(candidate)}


def matching(root: Path, directory: str, patterns: Iterable[str]) -> set[str]:
    base = root / directory
    values: set[str] = set()
    if not base.exists():
        return values
    for pattern in patterns:
        values.update(
            relative(root, candidate)
            for candidate in base.glob(pattern)
            if is_test_file(candidate)
        )
    return values


def load_json(root: Path, path: str) -> Any:
    source_path = root / path
    try:
        with source_path.open(encoding="utf-8") as source:
            return json.load(source)
    except (OSError, json.JSONDecodeError) as error:
        raise InventoryError(f"test_inventory_vector_unreadable:{path}:{error}") from error


def require_dict(value: Any, source: str) -> dict[str, Any]:
    if not isinstance(value, dict):
        raise InventoryError(f"test_inventory_vector_object_required:{source}")
    return value


def normalize_space(value: str) -> str:
    return " ".join(value.strip().split())


def canonical_text_bytes(path: Path, owner: str) -> bytes:
    """Return one cross-checkout byte identity for runnable text sources."""

    payload = path.read_bytes()
    if not payload:
        raise InventoryError(f"test_inventory_candidate_empty:{owner}")
    if b"\0" in payload:
        raise InventoryError(f"test_inventory_candidate_binary:{owner}")
    payload = payload.replace(b"\r\n", b"\n")
    if b"\r" in payload:
        raise InventoryError(f"test_inventory_candidate_lone_cr:{owner}")
    try:
        payload.decode("utf-8")
    except UnicodeError as error:
        raise InventoryError(f"test_inventory_candidate_non_utf8:{owner}") from error
    return payload


def shell_logical_lines(text: str) -> list[str]:
    result: list[str] = []
    pending = ""
    for raw in text.splitlines():
        stripped = raw.strip()
        if not stripped or stripped.startswith("#"):
            continue
        pending = f"{pending} {stripped}".strip() if pending else stripped
        if pending.endswith("\\"):
            pending = pending[:-1].rstrip()
            continue
        result.append(normalize_space(pending))
        pending = ""
    if pending:
        result.append(normalize_space(pending))
    return result
