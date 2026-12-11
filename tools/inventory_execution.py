"""Map static inventory sources to shell, CMake, CI, gate, and Gradle execution."""

from __future__ import annotations

import json
import re
from pathlib import Path

from inventory_common import (
    InventoryError,
    load_json,
    normalize_space,
    relative,
    require_dict,
    shell_logical_lines,
)


def shell_registrars(root: Path) -> list[Path]:
    paths: set[Path] = set()
    tools = root / "tools"
    if tools.exists():
        for pattern in ("check-*", "gate-*"):
            paths.update(
                path
                for path in tools.glob(pattern)
                if path.is_file() and path.suffix in {".sh", ".zsh"}
            )
    gates = root / "tools/gates"
    if gates.exists():
        paths.update(
            path
            for path in gates.glob("run*")
            if path.is_file() and (path.suffix in {".sh", ".zsh"} or path.name == "run")
        )
    for relative_path in (
        "android/build-apk.sh",
        "harmony/build-app-store.sh",
        "ipados/build-app-store.sh",
        "ipados/build-wave-email-gui-tests.sh",
        "mac/test-core-active.sh",
    ):
        path = root / relative_path
        if path.is_file():
            paths.add(path)
    return sorted(paths)


def _shell_execution_edges(root: Path, candidates: set[str]) -> list[str]:
    edges: list[str] = []
    assignment = re.compile(
        r"^(?:local\s+|export\s+|readonly\s+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$"
    )
    for registrar in shell_registrars(root):
        registrar_relative = relative(root, registrar)
        try:
            logical_lines = shell_logical_lines(registrar.read_text(encoding="utf-8"))
        except (OSError, UnicodeDecodeError) as error:
            raise InventoryError(
                f"test_inventory_registrar_unreadable:{registrar_relative}:{error}"
            ) from error
        variable_targets: dict[str, set[str]] = {}
        for line in logical_lines:
            if line.startswith(("echo ", "print ", "printf ")):
                continue
            match = assignment.match(line)
            direct_targets = {
                candidate for candidate in candidates if _contains_path_token(line, candidate)
            }
            if match and direct_targets:
                variable_targets.setdefault(match.group(1), set()).update(direct_targets)
                for target in sorted(direct_targets):
                    edges.append(
                        f"shell-bind|{registrar_relative}|{match.group(1)}|{target}"
                    )
            elif direct_targets:
                for target in sorted(direct_targets):
                    edges.append(f"shell-exec|{registrar_relative}|{target}|{line}")
            if line.startswith("run_gate "):
                edges.append(f"shell-register|{registrar_relative}|{line}")
            if not match:
                for variable, targets in variable_targets.items():
                    if re.search(
                        rf"\$(?:\{{{re.escape(variable)}\}}|{re.escape(variable)})(?![A-Za-z0-9_])",
                        line,
                    ):
                        for target in sorted(targets):
                            edges.append(
                                f"shell-variable-exec|{registrar_relative}|{variable}|{target}|{line}"
                            )
    return edges


def _contains_path_token(line: str, candidate: str) -> bool:
    """Match one complete repository path without treating `.c` as a prefix of `.cpp`."""

    offset = 0
    while True:
        index = line.find(candidate, offset)
        if index < 0:
            return False
        end = index + len(candidate)
        before = line[index - 1] if index else ""
        after = line[end] if end < len(line) else ""
        left_is_path = bool(before) and before.isascii() and (
            before.isalnum() or before in "_.-"
        )
        right_is_path = bool(after) and after.isascii() and (
            after.isalnum() or after in "_./-"
        )
        if not left_is_path and not right_is_path:
            return True
        offset = index + 1


def _cmake_registration_edges(root: Path) -> list[str]:
    path = root / "windows/CMakeLists.txt"
    if not path.is_file():
        raise InventoryError("test_inventory_windows_cmake_missing")
    text = path.read_text(encoding="utf-8")
    edges: list[str] = []
    for token in ("add_test", "add_superconnect_windows_composition_test"):
        start_re = re.compile(rf"\b{re.escape(token)}\s*\(")
        offset = 0
        while True:
            match = start_re.search(text, offset)
            if match is None:
                break
            index = match.start()
            depth = 0
            end = None
            for cursor in range(match.end() - 1, len(text)):
                character = text[cursor]
                if character == "(":
                    depth += 1
                elif character == ")":
                    depth -= 1
                    if depth == 0:
                        end = cursor + 1
                        break
            if end is None:
                raise InventoryError(
                    f"test_inventory_windows_cmake_unclosed:{token}:{index}"
                )
            block = text[index:end]
            without_comments = " ".join(
                line.split("#", 1)[0] for line in block.splitlines()
            )
            edges.append(
                f"cmake-register|windows/CMakeLists.txt|{normalize_space(without_comments)}"
            )
            offset = end
    if not any(
        edge.startswith("cmake-register|windows/CMakeLists.txt|add_test") for edge in edges
    ):
        raise InventoryError("test_inventory_windows_add_test_registration_empty")
    return edges


def github_workflow_edges(root: Path) -> list[str]:
    edges: list[str] = []
    workflows = root / ".github/workflows"
    if not workflows.exists():
        raise InventoryError("test_inventory_workflows_missing")
    for path in sorted((*workflows.glob("*.yml"), *workflows.glob("*.yaml"))):
        path_relative = relative(root, path)
        lines = path.read_text(encoding="utf-8").splitlines()
        in_jobs = False
        job = "unknown-job"
        step = "unnamed-step"
        index = 0
        while index < len(lines):
            raw = lines[index]
            if raw == "jobs:":
                in_jobs = True
                index += 1
                continue
            if not in_jobs:
                index += 1
                continue
            job_match = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", raw)
            if job_match:
                job = job_match.group(1)
                step = "unnamed-step"
                index += 1
                continue
            step_match = re.match(r"^\s{6}- name:\s*(.+?)\s*$", raw)
            if step_match:
                step = step_match.group(1).strip('"\'')
                index += 1
                continue
            run_match = re.match(r"^(\s*)run:\s*(.*)$", raw)
            if run_match:
                indent = len(run_match.group(1))
                inline = run_match.group(2).strip()
                commands: list[str] = []
                if inline and inline not in {"|", ">", "|-", ">-"}:
                    commands.append(inline)
                else:
                    index += 1
                    while index < len(lines):
                        command_raw = lines[index]
                        if (
                            command_raw.strip()
                            and len(command_raw) - len(command_raw.lstrip()) <= indent
                        ):
                            index -= 1
                            break
                        command = command_raw.strip()
                        if command and not command.startswith("#"):
                            commands.append(command)
                        index += 1
                logical_commands: list[str] = []
                pending = ""
                for command in commands:
                    normalized = normalize_space(command)
                    pending = f"{pending} {normalized}".strip() if pending else normalized
                    if pending.endswith("\\") or pending.endswith("`"):
                        pending = pending[:-1].rstrip()
                        continue
                    logical_commands.append(pending)
                    pending = ""
                if pending:
                    logical_commands.append(pending)
                for command in logical_commands:
                    edges.append(f"ci-run|{path_relative}|{job}|{step}|{command}")
            index += 1
    if not edges:
        raise InventoryError("test_inventory_ci_run_registration_empty")
    return edges


def _gate_manifest_edges(root: Path) -> list[str]:
    edges: list[str] = []
    gates_dir = root / "qa/gates"
    for path in sorted(gates_dir.glob("*.json")):
        path_relative = relative(root, path)
        document = require_dict(load_json(root, path_relative), path_relative)
        stages = document.get("stages")
        if not isinstance(stages, dict) or not stages:
            raise InventoryError(f"test_inventory_gate_stages_required:{path_relative}")
        for stage_id, stage in sorted(stages.items()):
            stage_object = require_dict(stage, f"{path_relative}:stage:{stage_id}")
            dependencies = stage_object.get("dependsOn")
            if not isinstance(dependencies, list) or not all(
                isinstance(item, str) and item for item in dependencies
            ):
                raise InventoryError(
                    f"test_inventory_gate_dependencies_invalid:{path_relative}:{stage_id}"
                )
            edges.append(
                "gate-stage|"
                f"{path_relative}|{stage_id}|dependsOn="
                f"{json.dumps(dependencies, ensure_ascii=True, separators=(',', ':'))}"
            )
        gates = document.get("gates")
        if not isinstance(gates, list) or not gates:
            raise InventoryError(f"test_inventory_gates_required:{path_relative}")
        seen: set[str] = set()
        for gate in gates:
            gate_object = require_dict(gate, f"{path_relative}:gate")
            gate_id = gate_object.get("id")
            if not isinstance(gate_id, str) or not gate_id or gate_id in seen:
                raise InventoryError(
                    f"test_inventory_gate_id_invalid:{path_relative}:{gate_id}"
                )
            seen.add(gate_id)
            common = {
                "kind": gate_object.get("kind"),
                "owner": gate_object.get("owner"),
                "platform": gate_object.get("platform"),
                "required": gate_object.get("required"),
                "stage": gate_object.get("stage"),
            }
            edges.append(
                f"gate-register|{path_relative}|{gate_id}|"
                + json.dumps(common, ensure_ascii=True, sort_keys=True, separators=(",", ":"))
            )
            for field in ("argv", "validatorArgv"):
                if field not in gate_object:
                    continue
                argv = gate_object[field]
                if not isinstance(argv, list) or not argv or not all(
                    isinstance(item, str) and item for item in argv
                ):
                    raise InventoryError(
                        f"test_inventory_gate_argv_invalid:{path_relative}:{gate_id}:{field}"
                    )
                edges.append(
                    f"gate-exec|{path_relative}|{gate_id}|{field}="
                    + json.dumps(argv, ensure_ascii=True, separators=(",", ":"))
                )
    if not edges:
        raise InventoryError("test_inventory_gate_registration_empty")
    return edges


def _gradle_registration_edges(root: Path) -> list[str]:
    edges: list[str] = []
    android = root / "android"
    if not android.exists():
        return edges
    for path in sorted(android.rglob("*.gradle.kts")):
        path_relative = relative(root, path)
        for raw in path.read_text(encoding="utf-8").splitlines():
            line = normalize_space(raw)
            if not line or line.startswith("//"):
                continue
            if any(token in line for token in ("tasks.register", "commandLine(", "dependsOn(")):
                edges.append(f"gradle-register|{path_relative}|{line}")
    return edges


def execution_edges(root: Path, inventories: dict[str, list[str]]) -> list[str]:
    candidates = {value for values in inventories.values() for value in values}
    candidates.update(
        {
            "proto/auth-vectors.json",
            "proto/capability-intent-profile-v2-vectors.json",
            "proto/capability-intent-v2-vectors.json",
            "proto/media-recovery-v1.json",
            "proto/vectors-private.json",
            "proto/vectors.json",
            "shared/lifecycle/receiver-presentation-vectors.json",
            "shared/lifecycle/session-admission-vectors.json",
            "shared/lifecycle/udp-auxiliary-private-vectors.json",
        }
    )
    edges = (
        _shell_execution_edges(root, candidates)
        + _cmake_registration_edges(root)
        + github_workflow_edges(root)
        + _gate_manifest_edges(root)
        + _gradle_registration_edges(root)
    )
    if not edges:
        raise InventoryError("test_inventory_execution_edges_empty")
    return sorted(edges)
