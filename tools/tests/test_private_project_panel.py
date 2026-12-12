#!/usr/bin/env python3
"""Production-path checks for the private Superconnect project panel."""

from __future__ import annotations

import base64
import hashlib
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from private_project_panel import (  # noqa: E402
    PLATFORMS,
    canonical,
    git_file_bytes,
    PANEL_FILES,
    PUBLIC_SITE_ROOT,
    PanelError,
    generate,
    validate_panel,
    validate_snapshot,
)


PNG = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
)


class PrivateProjectPanelTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-private-project-panel.")
        self.root = Path(self.temporary.name)
        self.snapshot = self.root / "snapshot.json"
        self.revision = subprocess.check_output(
            ["git", "rev-parse", "HEAD"], cwd=ROOT, text=True
        ).strip()
        self.snapshot.write_bytes(canonical(self.sample_snapshot()))
        self.actual = self.root / "actual.png"
        self.design = self.root / "design.png"
        self.actual.write_bytes(PNG)
        self.design.write_bytes(PNG)

    def sample_snapshot(self) -> dict:
        # Public tests bind real Git bytes without distributing operator snapshots.
        source = git_file_bytes(ROOT, self.revision, "LICENSE")
        record = {"status": "NOT_EXECUTED_CURRENT", "evidence": "sample"}
        return {
            "asOfDate": "2026-12-12", "scope": "HISTORICAL_AUDIT_SNAPSHOT",
            "sourceCommit": self.revision, "contract": "superconnect.private-project-snapshot.v1",
            "headline": {key: "example" for key in (
                "candidate", "currentStage", "dataFreshness", "historicalSuccessReference", "release"
            )},
            "sources": [{"id": "sample", "kind": "git", "path": "LICENSE",
                         "sha256": hashlib.sha256(source).hexdigest()}],
            "platforms": [{"id": name, "source": "local", "status": "SOURCE_BUILD_ONLY",
                           "earliestFailure": "unverified", "artifact": "unsigned sample",
                           "installed": "no device evidence"} for name in PLATFORMS],
            "directions": [dict(record, source=a, receiver=b, earliestFailure="unverified")
                           for a in PLATFORMS for b in PLATFORMS if a != b],
            "guiComparisons": [{"asset": name, "evidence": "sample", "label": name,
                                "summary": "test"} for name in ("actual-gui", "design-gui")],
            "stages": [dict(record, id="preview", label="preview", summary="test")],
            "apiConsumers": [dict(record, consumer="test", contract="session", summary="sample")],
            "timeline": [dict(record, date="2026-12-12", result="pending")],
            "dependencies": [{"label": "device", "owner": "platform",
                              "status": "NOT_AVAILABLE", "summary": "pending"}],
        }

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def assert_code(self, code: str, action) -> None:
        with self.assertRaises(PanelError) as caught:
            action()
        self.assertEqual(code, caught.exception.code)

    def generate(self, name: str = "panel") -> Path:
        output = self.root / name
        generate(self.snapshot, self.actual, self.design, output)
        return output

    def write_snapshot(self, name: str, transform) -> Path:
        value = json.loads(self.snapshot.read_text(encoding="utf-8"))
        transform(value)
        path = self.root / name
        path.write_text(
            json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
            encoding="utf-8",
        )
        return path

    def test_generate_and_validate_exact_private_panel(self) -> None:
        panel = self.generate()
        manifest = validate_panel(panel)
        self.assertEqual("PRIVATE_PREVIEW", manifest["status"])
        self.assertEqual(set(PANEL_FILES), {item["path"] for item in manifest["files"]})
        self.assertEqual(12, len(json.loads((panel / "data/snapshot.json").read_text())["directions"]))
        index = (panel / "index.html").read_text(encoding="utf-8")
        self.assertIn("noindex,nofollow,noarchive", index)
        self.assertNotIn("superconnect.geminihe.org/project", index)

    def test_snapshot_is_bound_to_immutable_source_commit(self) -> None:
        invalid = self.write_snapshot(
            "wrong-source.json",
            lambda value: value["sources"][0].__setitem__("sha256", "0" * 64),
        )
        self.assert_code("snapshot:source:drift", lambda: validate_snapshot(invalid))

    def test_external_handoff_requires_exact_explicit_file(self) -> None:
        handoff = self.root / "handoff.md"
        handoff.write_bytes(b"bounded integration handoff\n")
        digest = hashlib.sha256(handoff.read_bytes()).hexdigest()

        def external_source(value) -> None:
            value["sources"][0] = {
                "id": "integration-handoff",
                "kind": "external",
                "label": "bounded integration handoff fixture",
                "sha256": digest,
            }

        snapshot = self.write_snapshot("external.json", external_source)
        self.assert_code(
            "snapshot:source:external-missing",
            lambda: validate_snapshot(snapshot),
        )
        panel = self.root / "external-panel"
        generate(
            snapshot, self.actual, self.design, panel,
            {"integration-handoff": handoff},
        )
        validate_panel(panel, external_sources={"integration-handoff": handoff})
        handoff.write_bytes(b"changed handoff\n")
        self.assert_code(
            "snapshot:source:drift",
            lambda: validate_panel(panel, external_sources={"integration-handoff": handoff}),
        )

    def test_missing_direction_and_extra_output_file_are_rejected(self) -> None:
        invalid = self.write_snapshot("missing-direction.json", lambda value: value["directions"].pop())
        self.assert_code("snapshot:directions:identity", lambda: validate_snapshot(invalid))
        panel = self.generate("exact")
        (panel / "undeclared.txt").write_text("not declared\n", encoding="utf-8")
        self.assert_code("panel:exact-set", lambda: validate_panel(panel))

    def test_snapshot_separates_device_and_build_evidence(self) -> None:
        source = self.sample_snapshot()
        source["contract"] = "superconnect.private-project-snapshot.v2"
        for row in source["platforms"]:
            row["evidence"] = "sample"
            row["device"] = row.pop("installed")
            row["build"] = "built locally"
        source["dependencies"][0]["evidence"] = "sample"
        source["apiConsumers"][0]["api"] = "session"
        self.snapshot.write_bytes(canonical(source))
        checked = validate_snapshot(self.snapshot)
        self.assertEqual(self.revision, checked["sourceCommit"])
        self.assertEqual(12, len(checked["directions"]))
        for row in checked["platforms"]:
            self.assertEqual("built locally", row["build"])
            self.assertEqual("no device evidence", row["device"])
        self.assertTrue(all(row["status"] == "NOT_EXECUTED_CURRENT" for row in checked["directions"]))

    def test_v2_evidence_references_must_name_a_bound_source(self) -> None:
        def convert(value) -> None:
            value["contract"] = "superconnect.private-project-snapshot.v2"
            value["scope"] = "CURRENT_PROJECT_SNAPSHOT"
            evidence = value["sources"][0]["id"]
            for platform in value["platforms"]:
                platform["build"] = "fixture build"
                platform["device"] = platform.pop("installed")
                platform["evidence"] = evidence
            for dependency in value["dependencies"]:
                dependency["evidence"] = evidence
            for api in value["apiConsumers"]:
                api["api"] = "core/include/example.h"
            for owner in ("apiConsumers", "directions", "guiComparisons", "stages", "timeline"):
                for row in value[owner]:
                    row["evidence"] = evidence

        valid = self.write_snapshot("v2.json", convert)
        validate_snapshot(valid)
        invalid = self.write_snapshot("v2-invalid.json", convert)
        value = json.loads(invalid.read_text(encoding="utf-8"))
        value["platforms"][0]["evidence"] = "unbound"
        invalid.write_text(json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n")
        self.assert_code("snapshot:platform:evidence", lambda: validate_snapshot(invalid))

    def test_public_site_output_and_existing_output_are_rejected_before_writes(self) -> None:
        existing = self.root / "existing"
        existing.mkdir()
        self.assert_code(
            "output:unavailable",
            lambda: generate(self.snapshot, self.actual, self.design, existing),
        )
        public_target = PUBLIC_SITE_ROOT / "project-private-test-output"
        self.assertFalse(public_target.exists())
        self.assert_code(
            "output:unavailable",
            lambda: generate(self.snapshot, self.actual, self.design, public_target),
        )
        self.assertFalse(public_target.exists())


if __name__ == "__main__":
    unittest.main()
