#!/usr/bin/env python3
"""Ensure every imported repository-local release authority is SHA-bound."""

from __future__ import annotations

import ast
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from harmony_release_build.orchestrator import AUTHORITY_FILES  # noqa: E402


class HarmonyReleaseAuthorityGraphTests(unittest.TestCase):
    def test_transitive_local_python_imports_are_in_authority_manifest(self):
        authority = set(AUTHORITY_FILES)
        pending = ["tools/harmony_release_build/orchestrator.py"]
        visited = set()
        while pending:
            relative = pending.pop()
            if relative in visited:
                continue
            visited.add(relative)
            tree = ast.parse((ROOT / relative).read_text(encoding="utf-8"), filename=relative)
            for node in ast.walk(tree):
                modules = []
                if isinstance(node, ast.ImportFrom) and node.module:
                    modules.append(node.module)
                elif isinstance(node, ast.Import):
                    modules.extend(alias.name for alias in node.names)
                for module in modules:
                    candidate = "tools/" + module.replace(".", "/") + ".py"
                    package = "tools/" + module.replace(".", "/") + "/__init__.py"
                    if (ROOT / candidate).is_file():
                        pending.append(candidate)
                    elif (ROOT / package).is_file():
                        pending.append(package)
        missing = sorted(visited - authority)
        self.assertEqual([], missing, "unbound transitive authority: %s" % missing)

    def test_core_builder_runtime_helpers_are_explicitly_bound(self):
        source = (ROOT / "tools/build-core-ffi.sh").read_text(encoding="utf-8")
        for relative in (
            "tools/lib/rust-toolchain.sh", "tools/core_abi_manifest.py",
            "tools/core_ffi_build_inputs.py", "tools/core_ffi_receipt.py",
        ):
            self.assertIn(relative, AUTHORITY_FILES)
            self.assertIn(Path(relative).name, source)

    def test_independent_dossier_verifier_is_bound_and_invoked_by_formal_entrypoint(self):
        for relative in (
            "tools/harmony_release_build/receipt.py",
            "tools/verify-harmony-release-dossier.py",
        ):
            self.assertIn(relative, AUTHORITY_FILES)
        entrypoint = (ROOT / "harmony/build-app-store.sh").read_text(encoding="utf-8")
        self.assertIn('verify-harmony-release-dossier.py" --dossier "$OUTPUT_DIR"', entrypoint)

    def test_authority_set_is_unique_existing_and_includes_non_imported_shell_helpers(self):
        self.assertEqual(len(AUTHORITY_FILES), len(set(AUTHORITY_FILES)))
        self.assertTrue(all((ROOT / relative).is_file() for relative in AUTHORITY_FILES))
        for relative in (
            "harmony/build-app-store.sh",
            "tools/build-harmony-release.py",
            "tools/frame-harmony-release-secrets.py",
            "tools/verify-harmony-release-dossier.py",
            "tools/build-core-ffi.sh",
        ):
            self.assertIn(relative, AUTHORITY_FILES)


if __name__ == "__main__":
    unittest.main()
