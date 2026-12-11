#!/usr/bin/env python3
"""Generate and verify source, case, execution-edge, and runnable-test inventories."""

from __future__ import annotations

import argparse
import difflib
import hashlib
import json
import re
import sys
from pathlib import Path

from inventory_candidate_common import (
    authoritative_root_commands as _authoritative_root_commands,
    extract_output_token as _extract_output_token,
    is_command_line as _is_command_line,
    later_consumes_output as _later_consumes_output,
    later_executes_output as _later_executes_output,
    reachable_registrars as _reachable_registrars,
    runnable_platform_candidates as _runnable_platform_candidates,
    script_is_invoked as _script_is_invoked,
)
from inventory_common import (
    InventoryError,
    STATIC_INVENTORY_NAMES,
    canonical_text_bytes,
    normalize_space,
)
from inventory_discovery import protocol_cases, source_inventories
from inventory_execution import execution_edges


def _shell_candidate_evidence(
    candidate: str,
    kind: str,
    registrar_lines: dict[str, list[str]],
    roots: list[tuple[str, str]],
    kotlin_candidates: set[str],
    kotlin_main_candidates: set[str],
) -> list[str]:
    basename = Path(candidate).name
    stem = Path(candidate).stem
    evidence: list[str] = []

    if kind in {"android-script", "general-script"}:
        for authority, command in roots:
            if _script_is_invoked(command, candidate):
                evidence.append(f"{authority}:script-run")
        for registrar, lines in registrar_lines.items():
            if any(_script_is_invoked(line, candidate) for line in lines):
                evidence.append(f"{registrar}:script-run")
        return sorted(set(evidence))

    for registrar, lines in registrar_lines.items():
        matching = [line for line in lines if basename in line]
        if kind == "android-kotlin":
            for compile_line in matching:
                if not re.search(r"(?:KOTLINC|kotlinc)", compile_line, re.IGNORECASE):
                    continue
                class_name = f"{stem}Kt"
                explicit_main = any(
                    class_name in line
                    and re.search(r"(?:\$JAVA|\$\{JAVA\}|\bjava\b)", line, re.IGNORECASE)
                    and _is_command_line(line)
                    for line in lines
                )
                compiled_candidates = {
                    value for value in kotlin_candidates if Path(value).name in compile_line
                }
                compiled_mains = compiled_candidates & kotlin_main_candidates
                jar_output = re.search(
                    r"(?:^|\s)-d\s+(\"[^\"]+\.jar\"|'[^']+\.jar'|\S+\.jar)",
                    compile_line,
                )
                single_jar_main = False
                if jar_output and compiled_mains == {candidate}:
                    jar = jar_output.group(1).strip("\"'")
                    single_jar_main = any(
                        jar in line and "-jar" in line and _is_command_line(line)
                        for line in lines
                    )
                if explicit_main or single_jar_main:
                    evidence.append(f"{registrar}:kotlin-compile-run")
        elif kind == "harmony-node":
            for line in matching:
                if (
                    re.search(r'(?:^|\s)(?:"?\$\{?NODE\}?"?|node)(?:\s|$)', line)
                    and _is_command_line(line)
                ):
                    evidence.append(f"{registrar}:node-run")
            variables = {
                match.group(1)
                for line in matching
                if (match := re.match(
                    r"^(?:local\s+|export\s+|readonly\s+)?([A-Za-z_][A-Za-z0-9_]*)=",
                    line,
                ))
            }
            for variable in variables:
                if any(
                    re.search(r'(?:^|\s)(?:"?\$\{?NODE\}?"?|node)(?:\s|$)', line)
                    and re.search(
                        rf"\$(?:\{{{re.escape(variable)}\}}|{re.escape(variable)})(?![A-Za-z0-9_])",
                        line,
                    )
                    and _is_command_line(line)
                    for line in lines
                ):
                    evidence.append(f"{registrar}:node-variable-run:{variable}")
        elif kind in {"android-native", "harmony-native", "ipados-swift"}:
            for compile_line in matching:
                output = _extract_output_token(compile_line)
                native_fixture_load = Path(candidate).suffix == ".c"
                output_reaches_test = output and (
                    _later_consumes_output(lines, compile_line, output)
                    if native_fixture_load
                    else _later_executes_output(lines, compile_line, output)
                )
                if not output_reaches_test:
                    continue
                if kind == "ipados-swift":
                    mechanism = "swift-compile-run"
                elif native_fixture_load:
                    mechanism = "native-compile-load"
                else:
                    mechanism = "native-compile-run"
                evidence.append(f"{registrar}:{mechanism}")
    return sorted(set(evidence))


def _cmake_blocks(text: str, token: str) -> list[str]:
    blocks: list[str] = []
    start_re = re.compile(rf"\b{re.escape(token)}\s*\(")
    offset = 0
    while True:
        match = start_re.search(text, offset)
        if match is None:
            break
        depth = 0
        end = None
        for cursor in range(match.end() - 1, len(text)):
            if text[cursor] == "(":
                depth += 1
            elif text[cursor] == ")":
                depth -= 1
                if depth == 0:
                    end = cursor + 1
                    break
        if end is None:
            raise InventoryError(f"test_inventory_cmake_unclosed:{token}:{match.start()}")
        blocks.append(normalize_space(text[match.start():end]))
        offset = end
    return blocks


def _windows_candidate_evidence(
    root: Path,
    windows_candidates: set[str],
    roots: list[tuple[str, str]],
) -> dict[str, list[str]]:
    cmake = (root / "windows/CMakeLists.txt").read_text(encoding="utf-8")
    add_tests = _cmake_blocks(cmake, "add_test")
    add_executables = _cmake_blocks(cmake, "add_executable")
    composition_calls = _cmake_blocks(cmake, "add_superconnect_windows_composition_test")
    evidence: dict[str, list[str]] = {candidate: [] for candidate in windows_candidates}
    registered_files: set[str] = set()

    for candidate in windows_candidates:
        for authority, command in roots:
            if candidate in command:
                evidence[candidate].append(f"{authority}:direct-run")
                registered_files.add(candidate)

    for candidate in windows_candidates:
        basename = Path(candidate).name
        if any(basename in block for block in add_tests):
            evidence[candidate].append("windows/CMakeLists.txt:ctest-file")
            registered_files.add(candidate)

    for candidate in windows_candidates:
        path = Path(candidate)
        if path.suffix != ".cpp":
            continue
        stem = path.stem
        literal_targets = []
        for block in add_executables:
            if path.name not in block:
                continue
            target_match = re.match(
                r"\s*add_executable\s*\(\s*([A-Za-z0-9_.+-]+)", block
            )
            if target_match:
                literal_targets.append(target_match.group(1))
        target = (
            literal_targets[0]
            if literal_targets
            else f"superconnect_windows_{stem}"
        )
        built = bool(literal_targets)
        if not built and stem in {
            "capability_intent_v2_wire_tests",
            "capability_intent_profile_v2_wire_tests",
        }:
            codec = stem.removesuffix("_tests")
            built = codec in cmake and "tests/${codec}_tests.cpp" in cmake
        registered = any(
            literal_target in block
            for literal_target in literal_targets
            for block in add_tests
        ) if literal_targets else any(target in block for block in add_tests)
        if stem == "product_composition_tests":
            built = any(path.name in block for block in add_executables)
            registered = any(
                "superconnect_windows_standard_composition_tests" in block
                for block in composition_calls
            )
            target = "superconnect_windows_standard_composition_tests"
        if built and registered:
            evidence[candidate].append(f"windows/CMakeLists.txt:cmake-ctest:{target}")
            registered_files.add(candidate)

    changed = True
    while changed:
        changed = False
        for consumer in tuple(sorted(registered_files)):
            try:
                text = (root / consumer).read_text(encoding="utf-8")
            except (OSError, UnicodeDecodeError):
                continue
            for candidate in windows_candidates:
                if candidate in registered_files or Path(candidate).name not in text:
                    continue
                registered_files.add(candidate)
                evidence[candidate].append(f"{consumer}:registered-fixture-consumer")
                changed = True
    return {candidate: sorted(set(values)) for candidate, values in evidence.items()}


def candidate_execution_inventory(root: Path) -> list[str]:
    candidates = _runnable_platform_candidates(root)
    registrar_lines, roots = _reachable_registrars(root)
    general_tests = root / "tools/tests"
    if general_tests.exists():
        for path in general_tests.rglob("*"):
            if not path.is_file() or not (
                path.name.startswith("test_") and path.suffix == ".py"
                or path.name.startswith("check-") and path.suffix in {".sh", ".zsh", ".rb"}
            ):
                continue
            candidate = path.relative_to(root).as_posix()
            directly_reachable = any(candidate in command for _, command in roots)
            transitively_reachable = any(
                candidate in line and _is_command_line(line)
                for lines in registrar_lines.values()
                for line in lines
            )
            if directly_reachable or transitively_reachable:
                candidates[candidate] = "general-script"

    kotlin_candidates = {
        candidate for candidate, kind in candidates.items() if kind == "android-kotlin"
    }
    kotlin_main_candidates = {
        candidate
        for candidate in kotlin_candidates
        if re.search(
            r"^fun\s+main\s*\(",
            (root / candidate).read_text(encoding="utf-8"),
            re.MULTILINE,
        )
    }
    windows_candidates = {
        candidate for candidate, kind in candidates.items() if kind == "windows-ctest"
    }
    windows_evidence = _windows_candidate_evidence(root, windows_candidates, roots)
    evidence_by_candidate: dict[str, list[str]] = {}
    for candidate, kind in sorted(candidates.items()):
        if kind == "windows-ctest":
            evidence = windows_evidence[candidate]
        elif kind == "android-kotlin" and candidate not in kotlin_main_candidates:
            evidence = []
        else:
            evidence = _shell_candidate_evidence(
                candidate,
                kind,
                registrar_lines,
                roots,
                kotlin_candidates,
                kotlin_main_candidates,
            )
        evidence_by_candidate[candidate] = evidence

    for candidate in sorted(kotlin_candidates - kotlin_main_candidates):
        helper_source = (root / candidate).read_text(encoding="utf-8")
        symbols = set(
            re.findall(
                r"^(?:private\s+|internal\s+|public\s+)?(?:object|class|fun)\s+"
                r"([A-Za-z_][A-Za-z0-9_]*)",
                helper_source,
                re.MULTILINE,
            )
        )
        symbols.discard("main")
        if not symbols:
            raise InventoryError(f"test_inventory_kotlin_helper_symbol_missing:{candidate}")
        for consumer in sorted(kotlin_main_candidates):
            consumer_source = (root / consumer).read_text(encoding="utf-8")
            if (
                any(re.search(rf"\b{re.escape(symbol)}\b", consumer_source) for symbol in symbols)
                and evidence_by_candidate[consumer]
            ):
                evidence_by_candidate[candidate].append(
                    f"{consumer}:executed-kotlin-helper"
                )

    result: list[str] = []
    for candidate, kind in sorted(candidates.items()):
        payload = canonical_text_bytes(root / candidate, candidate)
        evidence = sorted(set(evidence_by_candidate[candidate]))
        if not evidence:
            raise InventoryError(f"test_inventory_candidate_unexecuted:{candidate}:{kind}")
        digest = hashlib.sha256(payload).hexdigest()
        result.append(
            f"{candidate}|kind={kind}|sha256={digest}|edges="
            + json.dumps(evidence, ensure_ascii=True, separators=(",", ":"))
        )
    return result


def generate_static(root: Path) -> dict[str, list[str]]:
    root = root.resolve()
    inventories = source_inventories(root)
    result = {"protocol-cases.txt": protocol_cases(root), **inventories}
    result["execution-edges.txt"] = execution_edges(root, result)
    result["candidate-execution.txt"] = candidate_execution_inventory(root)
    return result


def write_inventories(inventories: dict[str, list[str]], output: Path) -> None:
    output.mkdir(parents=True, exist_ok=True)
    for name in STATIC_INVENTORY_NAMES:
        values = inventories.get(name)
        if not values:
            raise InventoryError(f"test_inventory_empty_generated:{name}")
        (output / name).write_text(
            "".join(f"{value}\n" for value in values), encoding="utf-8"
        )


def verify_inventories(inventories: dict[str, list[str]], baselines: Path) -> bool:
    matches = True
    for name in STATIC_INVENTORY_NAMES:
        baseline = baselines / name
        expected = baseline.read_text(encoding="utf-8").splitlines() if baseline.is_file() else []
        actual = inventories[name]
        if expected == actual:
            continue
        matches = False
        print(f"test_inventory_static_mismatch:{name}", file=sys.stderr)
        for line in difflib.unified_diff(
            expected,
            actual,
            fromfile=str(baseline),
            tofile=f"generated/{name}",
            lineterm="",
        ):
            print(line, file=sys.stderr)
    return matches


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=("generate", "verify"))
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--baselines", type=Path)
    args = parser.parse_args(argv)
    if args.mode == "generate" and args.output is None:
        parser.error("generate requires --output")
    if args.mode == "verify" and args.baselines is None:
        parser.error("verify requires --baselines")
    try:
        inventories = generate_static(args.root)
        if args.mode == "generate":
            write_inventories(inventories, args.output)
            return 0
        return 0 if verify_inventories(inventories, args.baselines) else 1
    except InventoryError as error:
        print(str(error), file=sys.stderr)
        return 70


if __name__ == "__main__":
    raise SystemExit(main())
