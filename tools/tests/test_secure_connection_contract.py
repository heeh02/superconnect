#!/usr/bin/env python3
"""Mutation tests for the secure-connection authority and adoption contract."""

from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
TOOLS = ROOT / "tools"
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))

from check_secure_connection_contract import CONTRACT, validate  # noqa: E402


class SecureConnectionContractTests(unittest.TestCase):
    def mutate(self, transform) -> Path:
        document = json.loads(CONTRACT.read_text(encoding="utf-8"))
        transform(document)
        temporary = tempfile.NamedTemporaryFile(
            mode="w",
            prefix="sc-secure-contract-",
            suffix=".json",
            delete=False,
            encoding="utf-8",
        )
        with temporary:
            json.dump(document, temporary)
        self.addCleanup(Path(temporary.name).unlink, missing_ok=True)
        return Path(temporary.name)

    def test_current_contract_binds_runtime_abi_and_five_platforms(self) -> None:
        validate()

    def test_missing_platform_is_rejected(self) -> None:
        path = self.mutate(lambda value: value["platformAdoption"].pop("windows"))
        with self.assertRaisesRegex(ValueError, "platform_set_invalid"):
            validate(contract_path=path)

    def test_reordered_lifecycle_is_rejected(self) -> None:
        def transform(value: dict) -> None:
            sequence = value["portableOwner"]["sequence"]
            sequence[4], sequence[5] = sequence[5], sequence[4]

        path = self.mutate(transform)
        with self.assertRaisesRegex(ValueError, "sequence_invalid"):
            validate(contract_path=path)

    def test_partial_adoption_requires_explicit_missing_work(self) -> None:
        def transform(value: dict) -> None:
            state = value["platformAdoption"]["macos"]
            state["implementationStatus"] = "PARTIAL"
            state.pop("missing", None)

        path = self.mutate(transform)
        with self.assertRaisesRegex(ValueError, "missing_work_absent:macos"):
            validate(contract_path=path)


if __name__ == "__main__":
    unittest.main()
