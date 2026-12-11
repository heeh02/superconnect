"""Reachability and shell helpers for runnable test candidates."""

from __future__ import annotations

import re
from pathlib import Path

from inventory_common import (
    InventoryError,
    load_json as _load_json,
    relative as _relative,
    require_dict as _require_dict,
    shell_logical_lines as _shell_logical_lines,
)
from inventory_execution import (
    github_workflow_edges as _github_workflow_edges,
    shell_registrars as _shell_registrars,
)


def runnable_platform_candidates(root: Path) -> dict[str, str]:
    """Return runnable/custom-harness candidates and their registration mechanism."""
    candidates: dict[str, str] = {}

    def add_under(relative: str, platform: str, predicate) -> None:
        base = root / relative
        if not base.exists():
            return
        for path in base.rglob("*"):
            if path.is_file() and predicate(path):
                candidates[_relative(root, path)] = platform

    add_under(
        "android/app/src/testFixtures",
        "android-kotlin",
        lambda path: path.name.endswith("Check.kt"),
    )
    add_under(
        "android/protocol/src/testFixtures",
        "android-kotlin",
        lambda path: path.name.endswith("Check.kt"),
    )
    add_under(
        "android/core-wire/tests",
        "android-native",
        lambda path: path.suffix in {".c", ".cc", ".cpp"},
    )
    add_under(
        "android/tools/tests",
        "android-script",
        lambda path: path.name.startswith("check-") and path.suffix in {".sh", ".zsh"},
    )
    add_under("harmony/entry/src/test", "harmony-node", lambda path: path.suffix == ".mjs")
    add_under(
        "harmony/entry/src/test/cpp",
        "harmony-native",
        lambda path: path.suffix in {".cc", ".cpp"},
    )
    add_under("ipados/Tests", "ipados-swift", lambda path: path.suffix == ".swift")
    add_under(
        "windows/tests",
        "windows-ctest",
        lambda path: (
            path.suffix in {".cpp", ".cmake", ".ps1", ".py", ".mjs"}
            and not path.name.startswith("generated")
        ),
    )
    windows_release_entrypoint = root / "windows/build-store-msix.ps1"
    if windows_release_entrypoint.is_file():
        candidates[_relative(root, windows_release_entrypoint)] = "windows-ctest"
    if not candidates:
        raise InventoryError("test_inventory_runnable_candidate_set_empty")
    return candidates


def authoritative_root_commands(root: Path) -> list[tuple[str, str]]:
    commands: list[tuple[str, str]] = []
    for edge in _github_workflow_edges(root):
        fields = edge.split("|", 4)
        if len(fields) == 5:
            commands.append(("ci", fields[4]))
    for path in sorted((root / "qa/gates").glob("*.json")):
        relative = _relative(root, path)
        document = _require_dict(_load_json(root, relative), relative)
        gates = document.get("gates")
        if not isinstance(gates, list):
            continue
        for gate in gates:
            if not isinstance(gate, dict) or gate.get("kind") != "command":
                continue
            argv = gate.get("argv")
            if isinstance(argv, list) and all(isinstance(value, str) for value in argv):
                commands.append((f"gate:{gate.get('id', 'unknown')}", " ".join(argv)))
    if not commands:
        raise InventoryError("test_inventory_authoritative_root_commands_empty")
    return commands


def _registrar_catalog(root: Path) -> dict[str, Path]:
    paths: set[Path] = set(_shell_registrars(root))
    for base in (
        root / "tools",
        root / "android",
        root / "harmony",
        root / "ipados",
        root / "mac",
    ):
        if not base.exists():
            continue
        for path in base.rglob("*"):
            if path.is_file() and path.suffix in {".sh", ".zsh"}:
                paths.add(path)
    return {_relative(root, path): path for path in sorted(paths)}


def is_command_line(line: str) -> bool:
    if not line or line.startswith(("#", "echo ", "print ", "printf ")):
        return False
    pure_assignments = re.compile(
        r"^(?:(?:local|export|readonly)\s+)?"
        r"[A-Za-z_][A-Za-z0-9_]*=(?:\"[^\"]*\"|'[^']*'|\S+)"
        r"(?:\s+[A-Za-z_][A-Za-z0-9_]*=(?:\"[^\"]*\"|'[^']*'|\S+))*$"
    )
    return pure_assignments.match(line) is None


def reachable_registrars(root: Path) -> tuple[dict[str, list[str]], list[tuple[str, str]]]:
    catalog = _registrar_catalog(root)
    roots = authoritative_root_commands(root)
    reachable = {
        relative
        for relative in catalog
        if any(relative in command for _, command in roots)
    }
    changed = True
    while changed:
        changed = False
        for registrar in tuple(sorted(reachable)):
            lines = _shell_logical_lines(catalog[registrar].read_text(encoding="utf-8"))
            for line in lines:
                if not is_command_line(line):
                    continue
                for relative in catalog:
                    if relative not in reachable and relative in line:
                        reachable.add(relative)
                        changed = True
    return {
        relative: _shell_logical_lines(catalog[relative].read_text(encoding="utf-8"))
        for relative in sorted(reachable)
    }, roots


def extract_output_token(line: str) -> str | None:
    match = re.search(r"(?:^|\s)-o\s+(\"[^\"]+\"|'[^']+'|\S+)", line)
    return match.group(1).strip("\"'") if match else None


def later_consumes_output(lines: list[str], compile_line: str, output: str) -> bool:
    seen_compile = False
    for line in lines:
        if line == compile_line and not seen_compile:
            seen_compile = True
            continue
        if seen_compile and output in line and is_command_line(line):
            return True
    return False


def later_executes_output(lines: list[str], compile_line: str, output: str) -> bool:
    seen_compile = False
    quoted = re.escape(output)
    for line in lines:
        if line == compile_line and not seen_compile:
            seen_compile = True
            continue
        if not seen_compile or not is_command_line(line):
            continue
        if re.match(rf"^(?:if\s+)?[\"']?{quoted}[\"']?(?:\s|$)", line):
            return True
    return False


def script_is_invoked(line: str, candidate: str) -> bool:
    if not is_command_line(line):
        return False
    module = candidate.removesuffix(".py").replace("/", ".")
    unittest_module = (
        candidate.endswith(".py")
        and re.search(r"(?:python3?|/usr/bin/python3?)\s+-m\s+unittest\b", line) is not None
        and re.search(rf"\b{re.escape(module)}\b", line) is not None
    )
    if candidate not in line:
        return unittest_module
    escaped = re.escape(candidate)
    interpreter = re.search(
        rf"(?:^|\s)(?:bash|zsh|python3?|ruby)\s+(?:[^\s]+\s+)*[\"']?"
        rf"(?:\$(?:\{{[A-Za-z_][A-Za-z0-9_]*\}}|[A-Za-z_][A-Za-z0-9_]*)/)?"
        rf"{escaped}(?:[\"']|\s|$)",
        line,
    )
    direct = re.search(
        rf"(?:^|&&\s*|;\s*)[\"']?"
        rf"(?:\$(?:\{{[A-Za-z_][A-Za-z0-9_]*\}}|[A-Za-z_][A-Za-z0-9_]*)/)?"
        rf"{escaped}[\"']?(?:\s|$)",
        line,
    )
    return interpreter is not None or direct is not None or unittest_module
