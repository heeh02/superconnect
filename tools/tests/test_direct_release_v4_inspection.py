#!/usr/bin/env python3
"""Formal inspection and source identity tests for Direct v4."""

from __future__ import annotations

import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "tools"))

from release_manifest import ReleaseManifestError  # noqa: E402
from release_manifest_direct_v4 import (  # noqa: E402
    CommandNativeInspector,
    bind_manifest,
)
from tools.tests.direct_release_v4_fixture import (  # noqa: E402
    DirectReleaseFixture,
    SOURCE,
)


class DirectReleaseV4InspectionTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(
            prefix="sc-direct-v4-inspection-"
        )
        self.root = Path(self.temporary.name)
        self.fixture = DirectReleaseFixture(self.root)

    def tearDown(self) -> None:
        self.temporary.cleanup()

    @staticmethod
    def read(path: Path) -> dict:
        return json.loads(path.read_text(encoding="utf-8"))

    @staticmethod
    def rewrite_inspector_pin(receipt: Path, digest: str) -> None:
        value = DirectReleaseV4InspectionTests.read(receipt)
        value["inspector"]["implementationSha256"] = digest
        receipt.write_bytes(
            (
                json.dumps(
                    value,
                    ensure_ascii=False,
                    sort_keys=True,
                    separators=(",", ":"),
                )
                + "\n"
            ).encode()
        )

    def test_native_label_without_inspector_fails_closed(self) -> None:
        draft, artifact, receipt, output = self.fixture.inputs(
            "macos", "1", evidence="native"
        )
        with self.assertRaises(ReleaseManifestError) as raised:
            bind_manifest(
                draft,
                artifact,
                receipt,
                output,
                fixture=False,
                native_inspector=None,
                _source_fact=SOURCE,
            )
        self.assertEqual("native-inspector-required", raised.exception.code)
        self.assertFalse(output.exists())

    def test_draft_and_receipt_reject_obsolete_sidecar_before_inspection(self) -> None:
        for platform in ("macos", "android", "windows"):
            for index in (0, 2):
                with self.subTest(platform=platform, index=index):
                    args = self.fixture.inputs(platform, "1", evidence="native")
                    target = args[index]
                    item = self.read(target)
                    item["runtime"] = {}
                    target.write_bytes(self.fixture._canonical(item))
                    with self.assertRaises(ReleaseManifestError) as raised:
                        bind_manifest(
                            *args,
                            fixture=False,
                            native_inspector=object(),
                            _source_fact=SOURCE,
                        )
                    self.assertEqual("unknown-field", raised.exception.code)
                    self.assertFalse(args[3].exists())

    def test_altered_receipt_or_package_before_snapshot_is_rejected(self) -> None:
        executable = ROOT / "tools/tests/fixtures/direct_v4_native_inspector.py"
        digest = hashlib.sha256(executable.read_bytes()).hexdigest()
        for index, code in ((0, "inspection-receipt-hash"), (1, "artifact-hash")):
            with self.subTest(index=index):
                args = self.fixture.inputs("windows", "1", evidence="native")
                self.rewrite_inspector_pin(args[2], digest)

                class SwapBeforeSnapshot(CommandNativeInspector):
                    def verify(self, *inputs) -> None:
                        path = inputs[index]
                        path.write_bytes(path.read_bytes() + b" ")
                        super().verify(*inputs)

                with self.assertRaises(ReleaseManifestError) as raised:
                    bind_manifest(
                        *args,
                        fixture=False,
                        native_inspector=SwapBeforeSnapshot(executable, digest),
                        _source_fact=SOURCE,
                    )
                self.assertEqual(code, raised.exception.code)
                self.assertFalse(args[3].exists())

    def test_exit_zero_without_bound_result_is_not_inspection(self) -> None:
        draft, artifact, receipt, output = self.fixture.inputs(
            "windows", "1", evidence="native"
        )
        executable = self.root / "untrusted-inspector"
        executable.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        executable.chmod(0o700)
        digest = hashlib.sha256(executable.read_bytes()).hexdigest()
        self.rewrite_inspector_pin(receipt, digest)
        with self.assertRaises(ReleaseManifestError) as raised:
            bind_manifest(
                draft,
                artifact,
                receipt,
                output,
                fixture=False,
                native_inspector=CommandNativeInspector(executable, digest),
                _source_fact=SOURCE,
            )
        self.assertEqual("native-inspector-result", raised.exception.code)
        self.assertFalse(output.exists())

    def test_update_key_hash_must_match_decoded_ed25519_key(self) -> None:
        draft, artifact, receipt, output = self.fixture.inputs(
            "windows", "1", evidence="native"
        )
        for path in (draft, receipt):
            value = self.read(path)
            signing = (
                value["artifact"]["signing"] if path == draft else value["signing"]
            )
            signing["updateSignature"]["publicKeySha256"] = "6" * 64
            path.write_bytes(
                (
                    json.dumps(value, sort_keys=True, separators=(",", ":")) + "\n"
                ).encode()
                if path == receipt
                else (json.dumps(value, indent=2, sort_keys=True) + "\n").encode()
            )
        with self.assertRaises(ReleaseManifestError) as raised:
            bind_manifest(
                draft,
                artifact,
                receipt,
                output,
                fixture=False,
                native_inspector=object(),
                _source_fact=SOURCE,
            )
        self.assertEqual("update-signature", raised.exception.code)

    def test_pinned_inspector_validates_each_native_package_snapshot(self) -> None:
        executable = ROOT / "tools/tests/fixtures/direct_v4_native_inspector.py"
        digest = hashlib.sha256(executable.read_bytes()).hexdigest()
        for platform in ("macos", "windows", "android"):
            with self.subTest(platform=platform):
                args = self.fixture.inputs(platform, "1", evidence="native")
                self.rewrite_inspector_pin(args[2], digest)
                manifest = bind_manifest(
                    *args,
                    fixture=False,
                    native_inspector=CommandNativeInspector(executable, digest),
                    _source_fact=SOURCE,
                )
                self.assertEqual("native", manifest["evidenceClass"])
                self.assertEqual(platform, manifest["platform"]["name"])
                self.assertNotIn("runtime", manifest)
                self.assertTrue(args[3].is_file())

    def test_inspector_rejects_payload_from_wrong_platform_with_consistent_hashes(self) -> None:
        executable = ROOT / "tools/tests/fixtures/direct_v4_native_inspector.py"
        digest = hashlib.sha256(executable.read_bytes()).hexdigest()
        args = self.fixture.inputs(
            "android", "1", evidence="native",
            artifact_bytes=self.fixture._canonical({"platform": "windows", "build": "1"}),
        )
        self.rewrite_inspector_pin(args[2], digest)
        with self.assertRaises(ReleaseManifestError) as raised:
            bind_manifest(
                *args,
                fixture=False,
                native_inspector=CommandNativeInspector(executable, digest),
                _source_fact=SOURCE,
            )
        self.assertEqual("native-inspector-result", raised.exception.code)
        self.assertFalse(args[3].exists())

    def test_source_commit_and_tree_are_rechecked_after_inspector(self) -> None:
        class SuccessInspector:
            calls = 0

            def verify(self, *args, **kwargs) -> None:
                self.calls += 1

        changed = {**SOURCE, "gitSha": "3" * 40}
        facts = iter((SOURCE, SOURCE, changed))
        draft, artifact, receipt, output = self.fixture.inputs(
            "windows", "1", evidence="native"
        )
        inspector = SuccessInspector()
        with self.assertRaises(ReleaseManifestError) as raised:
            bind_manifest(
                draft,
                artifact,
                receipt,
                output,
                fixture=False,
                native_inspector=inspector,
                _source_fact=lambda: next(facts),
            )
        self.assertEqual("source-mutated", raised.exception.code)
        self.assertEqual(1, inspector.calls)
        self.assertFalse(output.exists())


if __name__ == "__main__":
    unittest.main()
