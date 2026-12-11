#!/usr/bin/env python3
from __future__ import annotations

import importlib.util
import os
import tempfile
import unittest
from pathlib import Path
import subprocess


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "core_ffi_build_inputs", ROOT / "tools/core_ffi_build_inputs.py"
)
assert SPEC and SPEC.loader
BUILD_INPUTS = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(BUILD_INPUTS)


class CoreFfiBuildInputTests(unittest.TestCase):
    def git(self, root: Path, *arguments: str) -> None:
        subprocess.run(["git", "-C", str(root), *arguments], check=True, capture_output=True)

    def repository(self, directory: str, *, attributes: str = "") -> Path:
        root = Path(directory)
        self.git(root, "init", "-q")
        self.git(root, "config", "user.name", "Superconnect Fixture")
        self.git(root, "config", "user.email", "fixture@example.invalid")
        (root / ".gitattributes").write_text(attributes, encoding="utf-8")
        (root / "fixture.txt").write_text("canonical\n", encoding="utf-8")
        self.git(root, "add", ".gitattributes", "fixture.txt")
        self.git(root, "commit", "-q", "-m", "fixture")
        return root

    def identity(self, root: Path, *, require_clean: bool = True) -> str:
        return BUILD_INPUTS.build_input_identity(
            root,
            require_clean=require_clean,
            selection=(".gitattributes", "fixture.txt"),
            required={".gitattributes", "fixture.txt"},
        )

    def test_clean_identity_is_content_stable(self):
        with tempfile.TemporaryDirectory(prefix="sc-core-inputs-") as directory:
            root = self.repository(directory)
            first = self.identity(root)
            second = self.identity(root)
            self.assertRegex(first, r"^[0-9a-f]{64}$")
            self.assertEqual(first, second)

    def test_assume_unchanged_cannot_hide_dirty_build_input(self):
        with tempfile.TemporaryDirectory(prefix="sc-core-inputs-") as directory:
            root = self.repository(directory)
            self.git(root, "update-index", "--assume-unchanged", "fixture.txt")
            (root / "fixture.txt").write_text("hidden mutation\n", encoding="utf-8")
            with self.assertRaisesRegex(BUILD_INPUTS.BuildInputError, "source-index-hidden-paths"):
                self.identity(root)
            with self.assertRaisesRegex(
                BUILD_INPUTS.BuildInputError, "build-input-worktree-index-drift"
            ):
                self.identity(root, require_clean=False)

    def test_skip_worktree_flag_is_rejected_even_without_content_change(self):
        with tempfile.TemporaryDirectory(prefix="sc-core-inputs-") as directory:
            root = self.repository(directory)
            self.git(root, "update-index", "--skip-worktree", "fixture.txt")
            with self.assertRaisesRegex(BUILD_INPUTS.BuildInputError, "source-index-hidden-paths"):
                self.identity(root)

    def test_content_transform_attribute_is_rejected_before_hashing(self):
        with tempfile.TemporaryDirectory(prefix="sc-core-inputs-") as directory:
            root = self.repository(directory, attributes="fixture.txt filter=external\n")
            with self.assertRaisesRegex(
                BUILD_INPUTS.BuildInputError, "build-input-transform-attribute"
            ):
                self.identity(root)

    def test_formal_builder_rejects_ambient_rustflags_before_build(self):
        environment = os.environ.copy()
        environment["RUSTFLAGS"] = "--cfg sc_unreviewed_fixture"
        result = subprocess.run(
            [
                "bash", str(ROOT / "tools/build-core-ffi.sh"),
                "--target", "aarch64-apple-darwin",
                "--profile", "ffi-release",
                "--variant", "full",
            ],
            check=False,
            capture_output=True,
            text=True,
            env=environment,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("core_ffi_ambient_build_control_forbidden: RUSTFLAGS", result.stderr)

    def test_selection_cli_is_the_canonical_snapshot_input_list(self):
        result = subprocess.run(
            ["python3", str(ROOT / "tools/core_ffi_build_inputs.py"), "selection"],
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.stdout.splitlines(), list(BUILD_INPUTS.DEFAULT_SELECTION))
        self.assertEqual(len(result.stdout.splitlines()), len(set(result.stdout.splitlines())))

    def test_selection_cli_rejects_identity_only_options(self):
        result = subprocess.run(
            [
                "python3",
                str(ROOT / "tools/core_ffi_build_inputs.py"),
                "selection",
                "--require-clean",
            ],
            check=False,
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 2)
        self.assertIn("selection-does-not-accept-identity-options", result.stderr)


if __name__ == "__main__":
    unittest.main()
