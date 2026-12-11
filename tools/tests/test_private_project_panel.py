#!/usr/bin/env python3
"""Production-path checks for the private Superconnect project panel."""

from __future__ import annotations

import base64
import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))

from private_project_panel import (  # noqa: E402
    OWNER_ROOT,
    PANEL_FILES,
    PUBLIC_SITE_ROOT,
    PanelError,
    generate,
    validate_panel,
    validate_snapshot,
)


SNAPSHOT = OWNER_ROOT / "snapshot-audit-20260913.json"
CURRENT_SNAPSHOT = OWNER_ROOT / "snapshot-current-20261003.json"
PNG = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
)


class PrivateProjectPanelTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="sc-private-project-panel.")
        self.root = Path(self.temporary.name)
        self.actual = self.root / "actual.png"
        self.design = self.root / "design.png"
        self.actual.write_bytes(PNG)
        self.design.write_bytes(PNG)

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def assert_code(self, code: str, action) -> None:
        with self.assertRaises(PanelError) as caught:
            action()
        self.assertEqual(code, caught.exception.code)

    def generate(self, name: str = "panel") -> Path:
        output = self.root / name
        generate(SNAPSHOT, self.actual, self.design, output)
        return output

    def write_snapshot(self, name: str, transform) -> Path:
        value = json.loads(SNAPSHOT.read_text(encoding="utf-8"))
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

    def test_current_snapshot_separates_platform_evidence_layers(self) -> None:
        document = json.loads(CURRENT_SNAPSHOT.read_text(encoding="utf-8"))
        self.assertEqual("superconnect.private-project-snapshot.v2", document["contract"])
        self.assertEqual("34054bbb4973ce64504365564063a1a9b0a1915a", document["sourceCommit"])
        self.assertEqual(12, len(document["directions"]))
        for platform in document["platforms"]:
            self.assertEqual(
                {"artifact", "build", "device", "earliestFailure", "evidence", "id", "source", "status"},
                set(platform),
            )
        android_to_windows = next(
            item for item in document["directions"]
            if item["source"] == "android" and item["receiver"] == "windows"
        )
        self.assertEqual("NOT_EXECUTED_CURRENT", android_to_windows["status"])
        self.assertIn("32", android_to_windows["historicalResult"])
        self.assertTrue(all("api" in item for item in document["apiConsumers"]))
        harmony = next(item for item in document["platforms"] if item["id"] == "harmonyos")
        self.assertEqual("SOURCE_BUILD_ONLY", harmony["status"])
        self.assertIn("unsigned", harmony["artifact"])
        self.assertIn("Store", harmony["device"])
        windows = next(item for item in document["platforms"] if item["id"] == "windows")
        self.assertEqual("SOURCE_BUILD_ONLY", windows["status"])
        self.assertIn("Store", windows["device"])
        for pair in (("macos", "windows"), ("windows", "macos")):
            direction = next(item for item in document["directions"]
                             if (item["source"], item["receiver"]) == pair)
            self.assertEqual("NOT_EXECUTED_CURRENT", direction["status"])
        licensing = next(item for item in document["apiConsumers"] if item["contract"].startswith("SCAPI-009"))
        self.assertEqual("commercial-auth", licensing["evidence"])
        g2 = next(item for item in document["stages"] if item["id"] == "g2")
        self.assertIn("AppGallery listing / IAP IDs", g2["summary"])
        self.assertIn("submissionReady=false", g2["summary"])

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
            lambda: generate(SNAPSHOT, self.actual, self.design, existing),
        )
        public_target = PUBLIC_SITE_ROOT / "project-private-test-output"
        self.assertFalse(public_target.exists())
        self.assert_code(
            "output:unavailable",
            lambda: generate(SNAPSHOT, self.actual, self.design, public_target),
        )
        self.assertFalse(public_target.exists())


if __name__ == "__main__":
    unittest.main()
