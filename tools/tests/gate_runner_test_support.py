#!/usr/bin/env python3
"""Fail-closed tests for the authoritative Superconnect gate runner v2."""

from __future__ import annotations

import contextlib
import copy
import hashlib
import importlib.util
import io
import json
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
RUNNER_PATH = ROOT / "tools/gates/runner.py"
SPEC = importlib.util.spec_from_file_location("superconnect_gate_runner", RUNNER_PATH)
assert SPEC and SPEC.loader
RUNNER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(RUNNER)

GATE_TOOLS = ROOT / "tools/gates"
sys.path.insert(0, str(GATE_TOOLS))
VALIDATOR_PATH = GATE_TOOLS / "validate_evidence.py"
VALIDATOR_SPEC = importlib.util.spec_from_file_location(
    "superconnect_gate_evidence_validator", VALIDATOR_PATH
)
assert VALIDATOR_SPEC and VALIDATOR_SPEC.loader
EVIDENCE_VALIDATOR = importlib.util.module_from_spec(VALIDATOR_SPEC)
VALIDATOR_SPEC.loader.exec_module(EVIDENCE_VALIDATOR)

sys.path.insert(0, str(ROOT / "tools"))
from release_manifest_v2 import create_manifest  # noqa: E402


def write_json(path: Path, value: object) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def command_gate(identifier: str, stage: str, code: int = 0, *, required: bool = True) -> dict:
    return {
        "id": identifier,
        "owner": "fixture-owner",
        "platform": "portable",
        "stage": stage,
        "required": required,
        "kind": "command",
        "argv": [sys.executable, "-c", f"raise SystemExit({code})"],
        "requires": {},
        "timeoutSeconds": 30,
    }


def evidence_gate(
    identifier: str,
    stage: str,
    code: int = 0,
    *,
    validator_id: str = "fixture-signed-validator",
) -> dict:
    return {
        "id": identifier,
        "owner": "fixture-owner",
        "platform": "fixture",
        "stage": stage,
        "required": True,
        "kind": "evidence",
        "evidenceId": f"signed/{identifier}.json",
        "evidenceClass": "SIGNED",
        "validatorId": validator_id,
        "validatorArgv": [sys.executable, "validator_fixture.py", str(code)],
        "requires": {},
        "timeoutSeconds": 30,
    }


def manifest(gates: list[dict] | None = None) -> dict:
    return {
        "schemaVersion": 2,
        "id": "fixture.release-gates.v2",
        "product": "standard",
        "stages": {
            "integration": {"dependsOn": []},
            "signed": {"dependsOn": ["integration"]},
            "store": {"dependsOn": ["signed"]},
        },
        "gates": gates or [
            command_gate("integration-pass", "integration"),
            command_gate("signed-pass", "signed"),
            command_gate("store-pass", "store"),
        ],
    }


class GateRunnerFixture(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-gate-runner-v2-")
        self.base = Path(self.temporary.name)
        self.repo = self.base / "repo"
        self.evidence = self.base / "evidence"
        self.outputs = self.base / "outputs"
        self.repo.mkdir()
        self.evidence.mkdir()
        self.outputs.mkdir()
        subprocess.run(["git", "init", "-q", str(self.repo)], check=True)
        subprocess.run(
            ["git", "-C", str(self.repo), "config", "user.email", "fixture@example.invalid"],
            check=True,
        )
        subprocess.run(
            ["git", "-C", str(self.repo), "config", "user.name", "Gate Fixture"],
            check=True,
        )
        self.output_index = 0

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def commit_manifest(self, value: dict) -> str:
        path = self.repo / RUNNER.CANONICAL_MANIFEST
        write_json(path, value)
        runner_copy = self.repo / "tools/gates/runner.py"
        runner_copy.parent.mkdir(parents=True, exist_ok=True)
        runner_copy.write_bytes(RUNNER_PATH.read_bytes())
        for module in sorted(GATE_TOOLS.glob("gate_*.py")):
            (runner_copy.parent / module.name).write_bytes(module.read_bytes())
        if any(
            gate.get("kind") == "evidence"
            and "tools/gates/validate_evidence.py" in gate.get("validatorArgv", [])
            for gate in value["gates"]
        ):
            (runner_copy.parent / "validate_evidence.py").write_text(
                "raise SystemExit(0)\n", encoding="utf-8"
            )
        (self.repo / "validator_fixture.py").write_text(
            "import sys\nraise SystemExit(int(sys.argv[1]))\n", encoding="utf-8"
        )
        subprocess.run(["git", "-C", str(self.repo), "add", "."], check=True)
        subprocess.run(
            ["git", "-C", str(self.repo), "commit", "-q", "-m", "fixture"], check=True
        )
        return subprocess.check_output(
            ["git", "-C", str(self.repo), "rev-parse", "HEAD"], text=True
        ).strip()

    def next_output(self) -> Path:
        self.output_index += 1
        return self.outputs / f"run-{self.output_index}"

    def call(self, *argv: str) -> tuple[int, str, str]:
        stdout = io.StringIO()
        stderr = io.StringIO()
        with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            code = RUNNER.main(list(argv), root=self.repo)
        return code, stdout.getvalue(), stderr.getvalue()

    def formal_args(self, source_sha: str, target: str, output: Path) -> list[str]:
        return [
            "formal",
            "--source-sha",
            source_sha,
            "--acceptance-target",
            target,
            "--evidence-root",
            str(self.evidence),
            "--output",
            str(output),
        ]

    def descriptor(
        self, gate_id: str, source_sha: str, *, status_field: bool = False,
        evidence_id: str | None = None,
    ) -> Path:
        payload = self.evidence / "payload.bin"
        payload.write_bytes(b"bound evidence payload\n")
        release = self.evidence / "release.json"
        write_json(
            release,
            {
                "artifacts": [
                    {
                        "sha256": "1" * 64,
                        "signing": {"certificateSha256": "2" * 64},
                    }
                ]
            },
        )
        value: dict[str, object] = {
            "contract": {"name": "superconnect.gate-evidence", "version": 1},
            "sourceSha": source_sha,
            "evidenceClass": "SIGNED",
            "files": [
                {
                    "id": "release-manifest",
                    "path": release.relative_to(self.evidence).as_posix(),
                    "sha256": hashlib.sha256(release.read_bytes()).hexdigest(),
                },
                {
                    "id": "raw-log-one",
                    "path": payload.relative_to(self.evidence).as_posix(),
                    "sha256": hashlib.sha256(payload.read_bytes()).hexdigest(),
                }
            ],
            "metadata": {},
        }
        if status_field:
            value["status"] = "PASS"
        path = self.evidence / (evidence_id or f"signed/{gate_id}.json")
        write_json(path, value)
        return path
