#!/usr/bin/env python3
"""Split gate-runner contract tests."""

import os

from gate_runner_test_support import *  # noqa: F403

class GateRunnerSourceGuardTests(GateRunnerFixture):  # noqa: F405
    def test_runner_bootstrap_does_not_write_helper_bytecode(self) -> None:
        self.commit_manifest(manifest())
        environment = os.environ.copy()
        environment.pop("PYTHONDONTWRITEBYTECODE", None)
        result = subprocess.run(
            [sys.executable, str(self.repo / "tools/gates/runner.py"), "list"],
            cwd=self.repo,
            env=environment,
            check=False,
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.repo / "tools/gates/__pycache__").exists())

    def test_formal_gate_subprocess_cannot_write_import_bytecode(self) -> None:
        (self.repo / "fixture_module.py").write_text("VALUE = 7\n", encoding="utf-8")
        (self.repo / "import_fixture.py").write_text(
            "import os\n"
            "import fixture_module\n"
            "assert os.environ.get('PYTHONDONTWRITEBYTECODE') == '1'\n"
            "assert fixture_module.VALUE == 7\n",
            encoding="utf-8",
        )
        source_sha = self.commit_manifest(
            manifest(
                [
                    {
                        **command_gate("integration-import", "integration"),
                        "argv": [sys.executable, "import_fixture.py"],
                    }
                ]
            )
        )
        output = self.next_output()
        code, _stdout, stderr = self.call(
            *self.formal_args(source_sha, "integration", output)
        )
        self.assertEqual(code, 0, stderr)
        self.assertFalse((self.repo / "__pycache__").exists())

    def test_formal_rejects_dirty_and_has_no_allow_dirty_escape(self) -> None:
        source_sha = self.commit_manifest(manifest())
        (self.repo / "dirty.txt").write_text("dirty\n", encoding="utf-8")
        output = self.next_output()
        code, _stdout, stderr = self.call(*self.formal_args(source_sha, "integration", output))
        self.assertEqual(64, code)
        self.assertIn("formal-worktree-dirty", stderr)
        self.assertFalse(output.exists())
        with contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit):
                RUNNER.build_parser().parse_args(
                    self.formal_args(source_sha, "integration", self.next_output()) + ["--allow-dirty"]
                )

    def test_formal_parser_rejects_custom_manifest_gate_and_stage_selection(self) -> None:
        source_sha = "a" * 40
        base = self.formal_args(source_sha, "integration", self.next_output())
        for forbidden in (["--manifest", "other.json"], ["--gate", "one"], ["--stage", "integration"]):
            with self.subTest(forbidden=forbidden), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit):
                    RUNNER.build_parser().parse_args(base + forbidden)

    def test_diagnostic_dirty_partial_can_never_be_acceptance_pass(self) -> None:
        source_sha = self.commit_manifest(manifest())
        (self.repo / "dirty.txt").write_text("dirty\n", encoding="utf-8")
        output = self.next_output()
        code, _stdout, _stderr = self.call(
            "diagnostic",
            "--source-sha",
            source_sha,
            "--gate",
            "integration-pass",
            "--allow-dirty",
            "--output",
            str(output),
        )
        self.assertEqual(0, code)
        result = json.loads((output / "result.json").read_text())
        self.assertFalse(result["authoritative"])
        self.assertEqual("PARTIAL", result["scope"])
        self.assertEqual("NOT_EXECUTED", result["acceptanceStatus"])
        self.assertEqual(["integration-pass"], result["selectedGateIds"])

    def test_diagnostic_complete_failure_returns_nonzero(self) -> None:
        source_sha = self.commit_manifest(
            manifest([command_gate("integration-fails", "integration", 9)])
        )
        output = self.next_output()
        code, _stdout, stderr = self.call(
            "diagnostic",
            "--source-sha",
            source_sha,
            "--gate",
            "integration-fails",
            "--output",
            str(output),
        )
        self.assertEqual(1, code, stderr)
        result = json.loads((output / "result.json").read_text())
        self.assertEqual("COMPLETE", result["runStatus"])
        self.assertEqual("FAIL", result["gates"][0]["status"])
        verified = RUNNER.verify_receipt(
            self.repo,
            output / "result.json",
            expected_target="diagnostic-selection",
        )
        self.assertEqual("FAIL", verified["acceptanceStatus"])

    def test_formal_rejects_assume_unchanged_manifest_before_blob_use(self) -> None:
        source_sha = self.commit_manifest(manifest())
        path = self.repo / RUNNER.CANONICAL_MANIFEST
        subprocess.run(
            ["git", "-C", str(self.repo), "update-index", "--assume-unchanged", str(path)],
            check=True,
        )
        path.write_text(path.read_text(encoding="utf-8") + "\n", encoding="utf-8")
        self.assertEqual("", RUNNER.git_output(self.repo, "status", "--porcelain=v1"))
        code, _stdout, stderr = self.call(
            *self.formal_args(source_sha, "integration", self.next_output())
        )
        self.assertEqual(64, code)
        self.assertIn("formal-index-hidden-change-flag", stderr)

    def test_formal_rejects_head_source_mismatch(self) -> None:
        self.commit_manifest(manifest())
        code, _stdout, stderr = self.call(
            *self.formal_args("a" * 40, "integration", self.next_output())
        )
        self.assertEqual(64, code)
        self.assertIn("gate-source-sha-mismatch", stderr)

    def test_formal_rejects_hidden_gate_executable_changes(self) -> None:
        script = self.repo / "gate.py"
        script.write_text("raise SystemExit(99)\n", encoding="utf-8")
        source_sha = self.commit_manifest(
            manifest(
                [
                    {
                        **command_gate("integration-script", "integration", 99),
                        "argv": [sys.executable, "gate.py"],
                    }
                ]
            )
        )
        for flag, clear_flag in (
            ("--assume-unchanged", "--no-assume-unchanged"),
            ("--skip-worktree", "--no-skip-worktree"),
        ):
            with self.subTest(flag=flag):
                subprocess.run(
                    ["git", "-C", str(self.repo), "update-index", flag, "gate.py"],
                    check=True,
                )
                script.write_text("raise SystemExit(0)\n", encoding="utf-8")
                self.assertEqual(
                    "", RUNNER.git_output(self.repo, "status", "--porcelain=v1")
                )
                code, _stdout, stderr = self.call(
                    *self.formal_args(source_sha, "integration", self.next_output())
                )
                self.assertEqual(64, code)
                self.assertIn("formal-index-hidden-change-flag", stderr)
                subprocess.run(
                    ["git", "-C", str(self.repo), "update-index", clear_flag, "gate.py"],
                    check=True,
                )
                script.write_text("raise SystemExit(99)\n", encoding="utf-8")

    def test_formal_detects_tracked_mutation_during_gate(self) -> None:
        (self.repo / "victim.txt").write_text("fixed\n", encoding="utf-8")
        (self.repo / "mutate.py").write_text(
            "from pathlib import Path\nPath('victim.txt').write_text('mutated\\n')\n",
            encoding="utf-8",
        )
        source_sha = self.commit_manifest(
            manifest(
                [
                    {
                        **command_gate("integration-mutator", "integration"),
                        "argv": [sys.executable, "mutate.py"],
                    }
                ]
            )
        )
        output = self.next_output()
        code, _stdout, stderr = self.call(
            *self.formal_args(source_sha, "integration", output)
        )
        self.assertEqual(64, code)
        self.assertIn("formal-worktree-source-mismatch", stderr)
        self.assertFalse((output / "result.json").exists())

    def test_formal_tree_accepts_canonical_crlf_checkout(self) -> None:
        (self.repo / ".gitattributes").write_text(
            "* text=auto\n*.bat text eol=crlf\n", encoding="utf-8"
        )
        batch = self.repo / "fixture.bat"
        batch.write_bytes(b"@echo off\necho fixture\n")
        source_sha = self.commit_manifest(
            manifest([command_gate("integration-pass", "integration")])
        )
        batch.write_bytes(b"@echo off\r\necho fixture\r\n")
        self.assertEqual(
            RUNNER.git_output(self.repo, "rev-parse", "HEAD:fixture.bat"),
            RUNNER.git_output(
                self.repo, "hash-object", "--path=fixture.bat", "--", "fixture.bat"
            ),
        )
        output = self.next_output()
        code, _stdout, stderr = self.call(
            *self.formal_args(source_sha, "integration", output)
        )
        self.assertEqual(0, code, stderr)
        RUNNER.verify_receipt(
            self.repo,
            output / "result.json",
            expected_target="integration",
        )


if __name__ == "__main__":
    unittest.main()  # noqa: F405
